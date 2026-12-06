{$IFDEF FPC}{$MODE DELPHIUNICODE}{$H+}{$ENDIF}
{$Q-}{$R-}
unit Trackberry.Runtime.Client;

{ Base class for generated API clients: request building, retries with
  full-jitter backoff, error mapping. Plus the query-string builder. }

interface

uses
{$IFDEF FPC}
  SysUtils, Classes,
{$ELSE}
  System.SysUtils, System.Classes,
{$ENDIF}
  Trackberry.Runtime.Types, Trackberry.Runtime.Json, Trackberry.Runtime.Http;

type
  TApiClientOptions = class
  public
    BaseUrl: string;           // no trailing slash
    MaxRetries: Integer;       // default 3
    MaxRetryDelayMs: Integer;  // default 30000
    TimeoutMs: Integer;        // default 100000
    UserAgent: string;
    constructor Create;
  end;

  EApiError = class(Exception)
  public
    StatusCode: Integer;
    ResponseBody: string;
    Headers: THttpHeaders;     // owned copy
    RetryAfterMs: Int64;       // -1 when absent
    constructor CreateApi(AStatusCode: Integer; const AResponseBody: string;
      AHeaders: THttpHeaders; ARetryAfterMs: Int64);
    destructor Destroy; override;
  end;

  TApiClientBase = class
  private
    FOptions: TApiClientOptions;
    FTransport: THttpTransport;
    FOwnsTransport: Boolean;
    function BackoffMs(Attempt: Integer): Integer;
  protected
    procedure PrepareRequest(Request: THttpRequest); virtual;
    function IsRetryable(Request: THttpRequest; Response: THttpResponse): Boolean; virtual;
    function CanRetryRequest(Request: THttpRequest): Boolean; virtual;
    function CreateError(Request: THttpRequest; Response: THttpResponse): EApiError; virtual;
    procedure Sleep(Ms: Integer); virtual;
    function Random: Double; virtual;
    function UtcNow: TDateTime; virtual;
  public
    constructor Create(Options: TApiClientOptions; Transport: THttpTransport; OwnsTransport: Boolean);
    destructor Destroy; override;
    function Send(const Method, PathAndQuery: string; Body: TJsonNode; Extra: THttpHeaders): THttpResponse;
    function SendJson(const Method, PathAndQuery: string; Body: TJsonNode; Extra: THttpHeaders): TJsonNode;
    property Options: TApiClientOptions read FOptions;
  end;

  TQueryBuilder = class
  private
    FParts: TArray<string>;  // percent-encoded 'name=value' pairs
    FCount: Integer;
  public
    procedure Add(const Name, Value: string);
    procedure AddInt64(const Name: string; Value: Int64);
    procedure AddBoolean(const Name: string; Value: Boolean);
    { Form style with explode=true: one 'name=value' pair per item. }
    procedure AddArray(const Name: string; const Values: TArray<string>);
    { '' when nothing was added, else '?a=1&b=2' (pure ASCII). }
    function ToQueryString: string;
  end;

{ Percent-encodes the UTF-8 bytes of S, keeping only RFC 3986 unreserved
  characters (A-Z a-z 0-9 - . _ ~). }
function EncodePathSegment(const S: string): string;

{ Parses a Retry-After header value (delta seconds or an HTTP date) into
  milliseconds from Now; -1 when absent or unparseable. }
function ParseRetryAfterMs(const Value: string; Now: TDateTime): Int64;

implementation

{$IFDEF MSWINDOWS}
uses
{$IFDEF FPC}
  Windows;
{$ELSE}
  Winapi.Windows;
{$ENDIF}
{$ENDIF}

{ ---- encoding ---- }

function EncodePathSegment(const S: string): string;
const
  Hex: string = '0123456789ABCDEF';
var
  B: TBytes;
  I: Integer;
  C: Byte;
begin
  // '.' and '..' alone are dot segments a server or proxy would resolve away
  if S = '.' then
  begin
    Result := '%2E';
    Exit;
  end;
  if S = '..' then
  begin
    Result := '%2E%2E';
    Exit;
  end;
  B := StringToUtf8Bytes(S);
  Result := '';
  for I := 0 to Length(B) - 1 do
  begin
    C := B[I];
    if ((C >= Ord('A')) and (C <= Ord('Z'))) or ((C >= Ord('a')) and (C <= Ord('z'))) or
      ((C >= Ord('0')) and (C <= Ord('9'))) or (C = Ord('-')) or (C = Ord('.')) or
      (C = Ord('_')) or (C = Ord('~')) then
      Result := Result + Char(C)
    else
      Result := Result + '%' + Hex[1 + (C shr 4)] + Hex[1 + (C and $F)];
  end;
end;

{ ---- Retry-After ---- }

function ParseRetryAfterMs(const Value: string; Now: TDateTime): Int64;
const
  Months = 'JanFebMarAprMayJunJulAugSepOctNovDec';
var
  S: string;
  I, P, Y, Mo, D, H, Mi, Sec: Integer;
  AllDigits: Boolean;
  Secs: Int64;
  Target, DatePart, TimePart: TDateTime;
  Parts: TArray<string>;
  T: string;
  PartCount: Integer;
begin
  Result := -1;
  S := Trim(Value);
  if S = '' then
    Exit;
  AllDigits := True;
  for I := 1 to Length(S) do
    if (S[I] < '0') or (S[I] > '9') then
      AllDigits := False;
  if AllDigits then
  begin
    if Length(S) > 12 then
      Secs := 999999999999
    else
      Secs := TextToInt64(S);
    Result := Secs * 1000;
    Exit;
  end;
  // IMF-fixdate: "Sun, 06 Nov 1994 08:49:37 GMT"
  P := Pos(',', S);
  if P > 0 then
    S := Trim(Copy(S, P + 1, MaxInt));
  // split on spaces, dropping empty pieces
  Parts := nil;
  SetLength(Parts, Length(S));
  PartCount := 0;
  P := 1;
  while P <= Length(S) do
  begin
    if S[P] = ' ' then
      Inc(P)
    else
    begin
      I := P;
      while (P <= Length(S)) and (S[P] <> ' ') do
        Inc(P);
      Parts[PartCount] := Copy(S, I, P - I);
      Inc(PartCount);
    end;
  end;
  if PartCount < 4 then
    Exit;
  D := TextToIntDef(Parts[0], -1);
  Mo := Pos(AsciiLowerCase(Copy(Parts[1], 1, 3)), AsciiLowerCase(Months));
  if (Mo < 1) or ((Mo - 1) mod 3 <> 0) then
    Exit;
  Mo := (Mo - 1) div 3 + 1;
  Y := TextToIntDef(Parts[2], -1);
  T := Parts[3];
  if (Length(T) <> 8) or (T[3] <> ':') or (T[6] <> ':') then
    Exit;
  H := TextToIntDef(Copy(T, 1, 2), -1);
  Mi := TextToIntDef(Copy(T, 4, 2), -1);
  Sec := TextToIntDef(Copy(T, 7, 2), -1);
  if (D < 1) or (Y < 1) or (H < 0) or (Mi < 0) or (Sec < 0) then
    Exit;
  if not TryEncodeDate(Y, Mo, D, DatePart) then
    Exit;
  if not TryEncodeTime(H, Mi, Sec, 0, TimePart) then
    Exit;
  Target := DatePart + TimePart;
  if Target <= Now then
    Result := 0
  else
    Result := Round((Target - Now) * 86400000.0);
end;

{ ---- options / error ---- }

constructor TApiClientOptions.Create;
begin
  inherited Create;
  MaxRetries := 3;
  MaxRetryDelayMs := 30000;
  TimeoutMs := 100000;
end;

constructor EApiError.CreateApi(AStatusCode: Integer; const AResponseBody: string;
  AHeaders: THttpHeaders; ARetryAfterMs: Int64);
var
  Msg: string;
begin
  Msg := 'HTTP ' + Int64ToText(AStatusCode);
  if AResponseBody <> '' then
    Msg := Msg + ': ' + Copy(AResponseBody, 1, 300);
  inherited Create(ErrorText(Msg));
  StatusCode := AStatusCode;
  ResponseBody := AResponseBody;
  RetryAfterMs := ARetryAfterMs;
  Headers := THttpHeaders.Create;
  if AHeaders <> nil then
    Headers.Assign(AHeaders);
end;

destructor EApiError.Destroy;
begin
  Headers.Free;
  inherited Destroy;
end;

{ ---- client ---- }

constructor TApiClientBase.Create(Options: TApiClientOptions; Transport: THttpTransport;
  OwnsTransport: Boolean);
begin
  inherited Create;
  FOptions := Options;
  FTransport := Transport;
  FOwnsTransport := OwnsTransport;
end;

destructor TApiClientBase.Destroy;
begin
  if FOwnsTransport then
    FTransport.Free;
  inherited Destroy;
end;

{ Hook for SDK layers; the base class does nothing with the request. }
{$IFDEF FPC}{$PUSH}{$HINTS OFF}{$ENDIF}
procedure TApiClientBase.PrepareRequest(Request: THttpRequest);
begin
end;
{$IFDEF FPC}{$POP}{$ENDIF}

{ The default looks at the response only; overrides may look at the request. }
{$IFDEF FPC}{$PUSH}{$HINTS OFF}{$ENDIF}
function TApiClientBase.IsRetryable(Request: THttpRequest; Response: THttpResponse): Boolean;
begin
  Result := (Response.StatusCode = 429) or (Response.StatusCode = 502) or
    (Response.StatusCode = 503) or (Response.StatusCode = 504);
end;
{$IFDEF FPC}{$POP}{$ENDIF}

function TApiClientBase.CanRetryRequest(Request: THttpRequest): Boolean;
var
  M: string;
begin
  M := UpperCase(Request.Method);
  Result := (M = 'GET') or (M = 'HEAD') or Request.Headers.Has('Idempotency-Key');
end;

{ The default looks at the response only; overrides may look at the request. }
{$IFDEF FPC}{$PUSH}{$HINTS OFF}{$ENDIF}
function TApiClientBase.CreateError(Request: THttpRequest; Response: THttpResponse): EApiError;
begin
  Result := EApiError.CreateApi(Response.StatusCode, Response.BodyText, Response.Headers,
    ParseRetryAfterMs(Response.Headers.Value('Retry-After'), UtcNow));
end;
{$IFDEF FPC}{$POP}{$ENDIF}

procedure TApiClientBase.Sleep(Ms: Integer);
begin
  if Ms <= 0 then
    Exit;
{$IFDEF MSWINDOWS}
{$IFDEF FPC}
  Windows.Sleep(Ms);
{$ELSE}
  Winapi.Windows.Sleep(Ms);
{$ENDIF}
{$ELSE}
{$IFDEF FPC}
  SysUtils.Sleep(Ms);
{$ELSE}
  System.SysUtils.Sleep(Ms);
{$ENDIF}
{$ENDIF}
end;

function TApiClientBase.Random: Double;
begin
  Result := System.Random;
end;

function TApiClientBase.UtcNow: TDateTime;
begin
  Result := Trackberry.Runtime.Types.UtcNow;
end;

function TApiClientBase.BackoffMs(Attempt: Integer): Integer;
var
  Cap: Double;
  I: Integer;
begin
  Cap := 500;
  for I := 1 to Attempt do
  begin
    Cap := Cap * 2;
    if Cap >= FOptions.MaxRetryDelayMs then
      Break;
  end;
  if Cap > FOptions.MaxRetryDelayMs then
    Cap := FOptions.MaxRetryDelayMs;
  Result := Trunc(Random * Cap);
end;

function TApiClientBase.Send(const Method, PathAndQuery: string; Body: TJsonNode;
  Extra: THttpHeaders): THttpResponse;
var
  Req: THttpRequest;
  Resp: THttpResponse;
  Attempt, DelayMs: Integer;
  RetryAfter: Int64;
  Err: EApiError;
  CanRetry, TransportFailed: Boolean;
  I: Integer;
begin
  Req := THttpRequest.Create;
  try
    Req.Method := UpperCase(Method);
    Req.Url := FOptions.BaseUrl + PathAndQuery;
    Req.TimeoutMs := FOptions.TimeoutMs;
    // default Accept only when the caller (generated code for binary/text results) set none
    if (Extra = nil) or not Extra.Has('Accept') then
      Req.Headers.Add('Accept', 'application/json');
    if FOptions.UserAgent <> '' then
      Req.Headers.Add('User-Agent', FOptions.UserAgent);
    if Body <> nil then
    begin
      // buffered once so every retry resends the same bytes
      Req.Body := StringToUtf8Bytes(Body.ToJson);
      Req.Headers.Add('Content-Type', 'application/json');
    end;
    if Extra <> nil then
    begin
      // an Extra name replaces the default of the same name; repeated names in Extra stay
      for I := 0 to Extra.Count - 1 do
        Req.Headers.Remove(Extra.Names(I));
      for I := 0 to Extra.Count - 1 do
        Req.Headers.Add(Extra.Names(I), Extra.Values(I));
    end;
    PrepareRequest(Req);
    CanRetry := CanRetryRequest(Req);

    Attempt := 0;
    while True do
    begin
      Resp := THttpResponse.Create;
      TransportFailed := False;
      try
        FTransport.Execute(Req, Resp);
      except
        on E: EHttpTransportError do
        begin
          Resp.Free;
          Resp := nil;
          if CanRetry and (Attempt < FOptions.MaxRetries) then
            TransportFailed := True
          else
            raise;
        end;
        on E: Exception do
        begin
          Resp.Free;
          raise;
        end;
      end;

      if TransportFailed then
      begin
        Sleep(BackoffMs(Attempt));
        Inc(Attempt);
        Continue;
      end;

      if (Resp.StatusCode >= 200) and (Resp.StatusCode < 300) then
      begin
        Result := Resp;
        Exit;
      end;

      if CanRetry and (Attempt < FOptions.MaxRetries) and IsRetryable(Req, Resp) then
      begin
        RetryAfter := ParseRetryAfterMs(Resp.Headers.Value('Retry-After'), UtcNow);
        if RetryAfter > FOptions.MaxRetryDelayMs then
        begin
          // the server asks for more patience than we allow: stop here
          Err := CreateError(Req, Resp);
          Resp.Free;
          raise Err;
        end;
        if RetryAfter >= 0 then
          DelayMs := Integer(RetryAfter)
        else
          DelayMs := BackoffMs(Attempt);
        Resp.Free;
        Sleep(DelayMs);
        Inc(Attempt);
        Continue;
      end;

      Err := CreateError(Req, Resp);
      Resp.Free;
      raise Err;
    end;
  finally
    Req.Free;
  end;
end;

function TApiClientBase.SendJson(const Method, PathAndQuery: string; Body: TJsonNode;
  Extra: THttpHeaders): TJsonNode;
var
  Resp: THttpResponse;
  Text: string;
begin
  Resp := Send(Method, PathAndQuery, Body, Extra);
  try
    if (Resp.StatusCode = 204) or (Length(Resp.Body) = 0) then
    begin
      Result := nil;
      Exit;
    end;
    Text := Resp.BodyText;
    if Trim(Text) = '' then
      Result := nil
    else
      Result := TJsonNode.Parse(Text);
  finally
    Resp.Free;
  end;
end;

{ ---- TQueryBuilder ---- }

procedure TQueryBuilder.Add(const Name, Value: string);
begin
  if FCount = Length(FParts) then
    SetLength(FParts, FCount * 2 + 4);
  FParts[FCount] := EncodePathSegment(Name) + '=' + EncodePathSegment(Value);
  Inc(FCount);
end;

procedure TQueryBuilder.AddInt64(const Name: string; Value: Int64);
begin
  Add(Name, Int64ToText(Value));
end;

procedure TQueryBuilder.AddBoolean(const Name: string; Value: Boolean);
begin
  Add(Name, BooleanToText(Value));
end;

procedure TQueryBuilder.AddArray(const Name: string; const Values: TArray<string>);
var
  I: Integer;
begin
  for I := 0 to Length(Values) - 1 do
    Add(Name, Values[I]);
end;

function TQueryBuilder.ToQueryString: string;
var
  I: Integer;
begin
  if FCount = 0 then
  begin
    Result := '';
    Exit;
  end;
  Result := '?';
  for I := 0 to FCount - 1 do
  begin
    if I > 0 then
      Result := Result + '&';
    Result := Result + FParts[I];
  end;
end;

end.
