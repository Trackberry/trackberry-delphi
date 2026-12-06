{$IFDEF FPC}{$MODE DELPHIUNICODE}{$H+}{$ENDIF}
{$Q-}{$R-}
unit Trackberry.Runtime.Http.NetHttp;

{ Delphi transport on top of System.Net.HttpClient (THTTPClient): TLS through the
  operating system on Windows, macOS, iOS, Android and Linux, so FireMonkey apps
  work without OpenSSL. Same contract as the WinHTTP transport: no exception for an
  HTTP status code, EHttpTransportError for connection, DNS, TLS and timeout
  failures, redirects are not followed, the request body is sent in one piece and the
  response body is read completely into memory.

  Delphi only. Written against the System.Net.HttpClient of Delphi 10 Seattle; the
  connect and response timeouts need THTTPClient.ConnectionTimeout and
  ResponseTimeout, which this unit uses from Delphi 10.1 Berlin on (CompilerVersion
  31): on Seattle TimeoutMs is ignored and the platform default applies.
  IsTimeout of EHttpTransportError is best effort here: THTTPClient has no
  timeout exception class, so it is set when the message says "timed out" or
  "timeout", or carries "(12002)", the Windows error code ERROR_WINHTTP_TIMEOUT. }

{$IFDEF FPC}
  {$MESSAGE ERROR 'Trackberry.Runtime.Http.NetHttp is for Delphi only'}
{$ENDIF}

interface

uses
  Trackberry.Runtime.Http;

type
  { System.Net.HttpClient declares THTTPRequest and THTTPResponse too, and Delphi
    identifiers are case-insensitive: once the implementation uses that unit, the
    bare names mean its classes. These aliases keep ours reachable there; a unit of
    yours that uses both Trackberry.Runtime.Http and System.Net.HttpClient can use them too. }
  TTransportRequest = THttpRequest;
  TTransportResponse = THttpResponse;

  TNetHttpTransport = class(THttpTransport)
  private
    FProxyUrl: string;
  public
    procedure Execute(Request: TTransportRequest; Response: TTransportResponse); override;
    { Explicit proxy ('host:port' or 'http://host:port'), used for every request.
      Empty (default) = the platform's own proxy settings. }
    property ProxyUrl: string read FProxyUrl write FProxyUrl;
  end;

implementation

uses
  System.SysUtils, System.Classes, System.Net.URLClient, System.Net.HttpClient,
  Trackberry.Runtime.Types;

{$IF CompilerVersion < 31}
{ Fallback for Delphi versions without TProxySettings.Create(URL) (before Berlin).
  Splits 'host:port' (after an optional http:// or https://) into host and port. }
procedure SplitProxy(const Url: string; out Host: string; out Port: Integer);
var
  Rest: string;
  P: Integer;
begin
  Rest := Url;
  if AsciiLowerCase(Copy(Rest, 1, 7)) = 'http://' then
    Rest := Copy(Rest, 8, MaxInt)
  else if AsciiLowerCase(Copy(Rest, 1, 8)) = 'https://' then
    Rest := Copy(Rest, 9, MaxInt);
  P := Pos('/', Rest);
  if P > 0 then
    Rest := Copy(Rest, 1, P - 1);
  Port := 8080;
  P := Pos(':', Rest);
  if P > 0 then
  begin
    Port := TextToIntDef(Copy(Rest, P + 1, MaxInt), Port);
    Rest := Copy(Rest, 1, P - 1);
  end;
  Host := Rest;
end;
{$IFEND}

{ One header per distinct name; repeated names are joined with ", " (as the WinHTTP
  transport does). }
function RequestHeaders(Source: THttpHeaders): TNetHeaders;
var
  I, J, Count: Integer;
  Name, Combined: string;
  Seen: Boolean;
  Written: TArray<string>;
begin
  Result := nil;
  Written := nil;
  Count := 0;
  for I := 0 to Source.Count - 1 do
  begin
    Name := AsciiLowerCase(Source.Names(I));
    Seen := False;
    for J := 0 to Count - 1 do
      if Written[J] = Name then
        Seen := True;
    if Seen then
      Continue;
    SetLength(Written, Count + 1);
    Written[Count] := Name;
    Combined := Source.Values(I);
    for J := I + 1 to Source.Count - 1 do
      if AsciiLowerCase(Source.Names(J)) = Name then
        Combined := Combined + ', ' + Source.Values(J);
    SetLength(Result, Count + 1);
    Result[Count] := TNameValuePair.Create(Source.Names(I), Combined);
    Inc(Count);
  end;
end;

function LooksLikeTimeout(const Msg: string): Boolean;
var
  Lower: string;
begin
  Lower := LowerCase(Msg);
  Result := (Pos('timed out', Lower) > 0) or (Pos('timeout', Lower) > 0) or
    (Pos('time out', Lower) > 0) or (Pos('(12002)', Lower) > 0);
end;

procedure TNetHttpTransport.Execute(Request: TTransportRequest; Response: TTransportResponse);
var
  Client: THTTPClient;
  Req: IHTTPRequest;
  Resp: IHTTPResponse;
  Source: TBytesStream;
  Sink: TBytesStream;
  Headers: TNetHeaders;
  Pair: TNameValuePair;
{$IF CompilerVersion < 31}
  ProxyHost: string;
  ProxyPort: Integer;
{$IFEND}
begin
  Source := nil;
  Sink := TBytesStream.Create;
  try
    Client := THTTPClient.Create;
    try
      Client.HandleRedirects := False;
      Client.AllowCookies := False;
{$IF CompilerVersion >= 31}
      if Request.TimeoutMs > 0 then
      begin
        Client.ConnectionTimeout := Request.TimeoutMs;
        Client.ResponseTimeout := Request.TimeoutMs;
      end;
{$IFEND}
      if FProxyUrl <> '' then
      begin
{$IF CompilerVersion >= 31}
        if Pos('://', FProxyUrl) > 0 then
          Client.ProxySettings := TProxySettings.Create(FProxyUrl)
        else
          Client.ProxySettings := TProxySettings.Create('http://' + FProxyUrl);
{$ELSE}
        SplitProxy(FProxyUrl, ProxyHost, ProxyPort);
        Client.ProxySettings := TProxySettings.Create(ProxyHost, ProxyPort);
{$IFEND}
      end;
      try
        Req := Client.GetRequest(UpperCase(Request.Method), Request.Url);
        if Length(Request.Body) > 0 then
        begin
          Source := TBytesStream.Create(Request.Body);
          Req.SourceStream := Source;
        end;
        Headers := RequestHeaders(Request.Headers);
        Resp := Client.Execute(Req, Sink, Headers);
      except
        on E: ENetException do
          raise EHttpTransportError.CreateTransport(E.ClassName + ': ' + ErrorMessage(E),
            LooksLikeTimeout(E.Message));
      end;
      Response.StatusCode := Resp.StatusCode;
      Response.Headers.Clear;
      for Pair in Resp.Headers do
        if Pair.Name <> '' then
          Response.Headers.Add(Pair.Name, Pair.Value);
      Response.Body := Copy(Sink.Bytes, 0, Sink.Size);
    finally
      // the interfaces go before the client and the stream they refer to
      Resp := nil;
      Req := nil;
      Client.Free;
    end;
  finally
    Source.Free;
    Sink.Free;
  end;
end;

end.
