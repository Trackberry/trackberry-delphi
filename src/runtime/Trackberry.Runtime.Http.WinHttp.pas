{$IFDEF FPC}{$MODE DELPHIUNICODE}{$H+}{$ENDIF}
{$Q-}{$R-}
unit Trackberry.Runtime.Http.WinHttp;

{ Windows transport on top of winhttp.dll (HTTPS through the operating system,
  no OpenSSL). Redirects are not followed. The request body is sent in one
  piece; the response body is read completely into memory. }

{$IFNDEF MSWINDOWS}
  {$MESSAGE ERROR 'Trackberry.Runtime.Http.WinHttp is for Windows only'}
{$ENDIF}

interface

uses
{$IFDEF FPC}
  Windows, SysUtils, Classes,
{$ELSE}
  Winapi.Windows, System.SysUtils, System.Classes,
{$ENDIF}
  Trackberry.Runtime.Http;

type
  TWinHttpTransport = class(THttpTransport)
  private
    FSession: Pointer;
    FProxyUrl: string;
    procedure OpenSession;
  public
    constructor Create;
    destructor Destroy; override;
    procedure Execute(Request: THttpRequest; Response: THttpResponse); override;
    { Explicit proxy ('host:port' or 'http://host:port'), used for every request.
      Empty (default) = the system's automatic proxy settings (WPAD, PAC, IE/system
      settings). Set before the first request. }
    property ProxyUrl: string read FProxyUrl write FProxyUrl;
  end;

implementation

uses
  Trackberry.Runtime.Types, Trackberry.Runtime.Json;

const
  WINHTTP_ACCESS_TYPE_DEFAULT_PROXY = 0;
  WINHTTP_ACCESS_TYPE_NAMED_PROXY = 3;
  WINHTTP_ACCESS_TYPE_AUTOMATIC_PROXY = 4; // Windows 8.1 and later
  WINHTTP_OPTION_SECURE_PROTOCOLS = 84;
  WINHTTP_FLAG_SECURE_PROTOCOL_TLS1_2 = $00000800;
  WINHTTP_FLAG_SECURE_PROTOCOL_TLS1_3 = $00002000;
  ERROR_INVALID_PARAMETER_CODE = 87;
  WINHTTP_FLAG_SECURE = $00800000;
  WINHTTP_ADDREQ_FLAG_ADD = $20000000;
  WINHTTP_ADDREQ_FLAG_REPLACE = $80000000;
  WINHTTP_QUERY_STATUS_CODE = 19;
  WINHTTP_QUERY_RAW_HEADERS_CRLF = 22;
  WINHTTP_QUERY_FLAG_NUMBER = $20000000;
  WINHTTP_OPTION_REDIRECT_POLICY = 88;
  WINHTTP_OPTION_REDIRECT_POLICY_NEVER = 0;
  ERROR_WINHTTP_TIMEOUT = 12002;
  ERROR_INSUFFICIENT_BUFFER_CODE = 122;
  INTERNET_DEFAULT_HTTP_PORT = 80;
  INTERNET_DEFAULT_HTTPS_PORT = 443;

function WinHttpOpen(pwszUserAgent: PWideChar; dwAccessType: Cardinal;
  pwszProxyName, pwszProxyBypass: PWideChar; dwFlags: Cardinal): Pointer;
  stdcall; external 'winhttp.dll' name 'WinHttpOpen';
function WinHttpConnect(hSession: Pointer; pswzServerName: PWideChar;
  nServerPort: Word; dwReserved: Cardinal): Pointer;
  stdcall; external 'winhttp.dll' name 'WinHttpConnect';
function WinHttpOpenRequest(hConnect: Pointer; pwszVerb, pwszObjectName, pwszVersion,
  pwszReferrer: PWideChar; ppwszAcceptTypes: Pointer; dwFlags: Cardinal): Pointer;
  stdcall; external 'winhttp.dll' name 'WinHttpOpenRequest';
function WinHttpAddRequestHeaders(hRequest: Pointer; pwszHeaders: PWideChar;
  dwHeadersLength: Cardinal; dwModifiers: Cardinal): LongBool;
  stdcall; external 'winhttp.dll' name 'WinHttpAddRequestHeaders';
function WinHttpSendRequest(hRequest: Pointer; pwszHeaders: PWideChar;
  dwHeadersLength: Cardinal; lpOptional: Pointer; dwOptionalLength: Cardinal;
  dwTotalLength: Cardinal; dwContext: NativeUInt): LongBool;
  stdcall; external 'winhttp.dll' name 'WinHttpSendRequest';
function WinHttpReceiveResponse(hRequest: Pointer; lpReserved: Pointer): LongBool;
  stdcall; external 'winhttp.dll' name 'WinHttpReceiveResponse';
function WinHttpQueryHeaders(hRequest: Pointer; dwInfoLevel: Cardinal;
  pwszName: PWideChar; lpBuffer: Pointer; var lpdwBufferLength: Cardinal;
  lpdwIndex: Pointer): LongBool;
  stdcall; external 'winhttp.dll' name 'WinHttpQueryHeaders';
function WinHttpQueryDataAvailable(hRequest: Pointer;
  var lpdwNumberOfBytesAvailable: Cardinal): LongBool;
  stdcall; external 'winhttp.dll' name 'WinHttpQueryDataAvailable';
function WinHttpReadData(hRequest: Pointer; lpBuffer: Pointer;
  dwNumberOfBytesToRead: Cardinal; var lpdwNumberOfBytesRead: Cardinal): LongBool;
  stdcall; external 'winhttp.dll' name 'WinHttpReadData';
function WinHttpSetTimeouts(hInternet: Pointer; nResolveTimeout, nConnectTimeout,
  nSendTimeout, nReceiveTimeout: Integer): LongBool;
  stdcall; external 'winhttp.dll' name 'WinHttpSetTimeouts';
function WinHttpSetOption(hInternet: Pointer; dwOption: Cardinal;
  lpBuffer: Pointer; dwBufferLength: Cardinal): LongBool;
  stdcall; external 'winhttp.dll' name 'WinHttpSetOption';
function WinHttpCloseHandle(hInternet: Pointer): LongBool;
  stdcall; external 'winhttp.dll' name 'WinHttpCloseHandle';

procedure RaiseLastWinHttpError(const What: string);
var
  Code: Cardinal;
begin
  Code := GetLastError;
  raise EHttpTransportError.CreateTransport(
    'WinHTTP ' + What + ' failed (error ' + Int64ToText(Code) + ')', Code = ERROR_WINHTTP_TIMEOUT);
end;

{ Splits an absolute http(s) URL into host, port, path (with query) and scheme. }
procedure SplitUrl(const Url: string; out Secure: Boolean; out Host: string;
  out Port: Integer; out PathAndQuery: string);
var
  Rest, HostPort: string;
  P, Q: Integer;
begin
  if Copy(Url, 1, 8) = 'https://' then
  begin
    Secure := True;
    Rest := Copy(Url, 9, MaxInt);
    Port := INTERNET_DEFAULT_HTTPS_PORT;
  end
  else if Copy(Url, 1, 7) = 'http://' then
  begin
    Secure := False;
    Rest := Copy(Url, 8, MaxInt);
    Port := INTERNET_DEFAULT_HTTP_PORT;
  end
  else
    raise EHttpTransportError.CreateTransport('Unsupported URL (need http:// or https://): ' + Url, False);
  P := Pos('#', Rest);
  if P > 0 then
    Rest := Copy(Rest, 1, P - 1);
  P := 1;
  while (P <= Length(Rest)) and (Rest[P] <> '/') and (Rest[P] <> '?') do
    Inc(P);
  HostPort := Copy(Rest, 1, P - 1);
  PathAndQuery := Copy(Rest, P, MaxInt);
  if (PathAndQuery = '') or (PathAndQuery[1] = '?') then
    PathAndQuery := '/' + PathAndQuery;
  Q := Pos('@', HostPort);
  if Q > 0 then
    HostPort := Copy(HostPort, Q + 1, MaxInt);
  if (HostPort <> '') and (HostPort[1] = '[') then
  begin
    Q := Pos(']', HostPort);
    if Q = 0 then
      raise EHttpTransportError.CreateTransport('Invalid URL host: ' + Url, False);
    Host := Copy(HostPort, 2, Q - 2);
    if Copy(HostPort, Q + 1, 1) = ':' then
      Port := TextToIntDef(Copy(HostPort, Q + 2, MaxInt), Port);
  end
  else
  begin
    Q := Pos(':', HostPort);
    if Q > 0 then
    begin
      Host := Copy(HostPort, 1, Q - 1);
      Port := TextToIntDef(Copy(HostPort, Q + 1, MaxInt), Port);
    end
    else
      Host := HostPort;
  end;
  if Host = '' then
    raise EHttpTransportError.CreateTransport('Invalid URL host: ' + Url, False);
end;

{ Opens the WinHTTP session: automatic proxy detection (falling back to the default
  proxy on systems older than Windows 8.1, where that access type is rejected), or
  the named proxy; then TLS 1.2 and 1.3 only (TLS 1.2 only when the system does not
  know the 1.3 flag). }
procedure TWinHttpTransport.OpenSession;
var
  Proxy: string;
  Protocols: Cardinal;
begin
  if FProxyUrl <> '' then
  begin
    Proxy := FProxyUrl;
    if Copy(Proxy, 1, 7) = 'http://' then
      Proxy := Copy(Proxy, 8, MaxInt)
    else if Copy(Proxy, 1, 8) = 'https://' then
      Proxy := Copy(Proxy, 9, MaxInt);
    while (Proxy <> '') and (Proxy[Length(Proxy)] = '/') do
      SetLength(Proxy, Length(Proxy) - 1);
    FSession := WinHttpOpen(nil, WINHTTP_ACCESS_TYPE_NAMED_PROXY, PWideChar(Proxy), nil, 0);
  end
  else
  begin
    FSession := WinHttpOpen(nil, WINHTTP_ACCESS_TYPE_AUTOMATIC_PROXY, nil, nil, 0);
    if (FSession = nil) and (GetLastError = ERROR_INVALID_PARAMETER_CODE) then
      FSession := WinHttpOpen(nil, WINHTTP_ACCESS_TYPE_DEFAULT_PROXY, nil, nil, 0);
  end;
  if FSession = nil then
    RaiseLastWinHttpError('WinHttpOpen');
  Protocols := WINHTTP_FLAG_SECURE_PROTOCOL_TLS1_2 or WINHTTP_FLAG_SECURE_PROTOCOL_TLS1_3;
  if not WinHttpSetOption(FSession, WINHTTP_OPTION_SECURE_PROTOCOLS, @Protocols, SizeOf(Protocols)) then
  begin
    Protocols := WINHTTP_FLAG_SECURE_PROTOCOL_TLS1_2;
    WinHttpSetOption(FSession, WINHTTP_OPTION_SECURE_PROTOCOLS, @Protocols, SizeOf(Protocols));
  end;
end;

constructor TWinHttpTransport.Create;
begin
  inherited Create;
  FSession := nil;
end;

destructor TWinHttpTransport.Destroy;
begin
  if FSession <> nil then
    WinHttpCloseHandle(FSession);
  inherited Destroy;
end;

procedure TWinHttpTransport.Execute(Request: THttpRequest; Response: THttpResponse);
var
  Connect, Req: Pointer;
  Secure: Boolean;
  Host, PathAndQuery, Line, Raw, HeaderLine, Name, Combined: string;
  Port, I, J, P: Integer;
  Flags: Cardinal;
  Status, StatusSize, Size, Avail, Got: Cardinal;
  Policy: Cardinal;
  BodyLen, BodyCap: Integer;
  Written: array of string; // UnicodeString storage (TStringList is AnsiString under FPC)
  WrittenCount: Integer;
  Seen: Boolean;
  Buf: array of WideChar;
  LineStart, LineEnd: Integer;
begin
  SplitUrl(Request.Url, Secure, Host, Port, PathAndQuery);
  if FSession = nil then
    OpenSession;
  Connect := nil;
  Req := nil;
  try
    Connect := WinHttpConnect(FSession, PWideChar(Host), Port, 0);
    if Connect = nil then
      RaiseLastWinHttpError('WinHttpConnect');
    Flags := 0;
    if Secure then
      Flags := WINHTTP_FLAG_SECURE;
    Req := WinHttpOpenRequest(Connect, PWideChar(UpperCase(Request.Method)),
      PWideChar(PathAndQuery), nil, nil, nil, Flags);
    if Req = nil then
      RaiseLastWinHttpError('WinHttpOpenRequest');
    Policy := WINHTTP_OPTION_REDIRECT_POLICY_NEVER;
    WinHttpSetOption(Req, WINHTTP_OPTION_REDIRECT_POLICY, @Policy, SizeOf(Policy));
    if Request.TimeoutMs > 0 then
      WinHttpSetTimeouts(Req, Request.TimeoutMs, Request.TimeoutMs,
        Request.TimeoutMs, Request.TimeoutMs);

    // One header line per distinct name; repeated names are joined with ", ".
    Written := nil;
    WrittenCount := 0;
    begin
      for I := 0 to Request.Headers.Count - 1 do
      begin
        Name := AsciiLowerCase(Request.Headers.Names(I));
        Seen := False;
        for J := 0 to WrittenCount - 1 do
          if Written[J] = Name then
            Seen := True;
        if Seen then
          Continue;
        SetLength(Written, WrittenCount + 1);
        Written[WrittenCount] := Name;
        Inc(WrittenCount);
        Combined := Request.Headers.Values(I);
        for J := I + 1 to Request.Headers.Count - 1 do
          if AsciiLowerCase(Request.Headers.Names(J)) = Name then
            Combined := Combined + ', ' + Request.Headers.Values(J);
        Line := Request.Headers.Names(I) + ': ' + Combined;
        if not WinHttpAddRequestHeaders(Req, PWideChar(Line), $FFFFFFFF,
          WINHTTP_ADDREQ_FLAG_ADD or WINHTTP_ADDREQ_FLAG_REPLACE) then
          RaiseLastWinHttpError('WinHttpAddRequestHeaders');
      end;
    end;

    if Length(Request.Body) > 0 then
    begin
      if not WinHttpSendRequest(Req, nil, 0, @Request.Body[0], Length(Request.Body),
        Length(Request.Body), 0) then
        RaiseLastWinHttpError('WinHttpSendRequest');
    end
    else if not WinHttpSendRequest(Req, nil, 0, nil, 0, 0, 0) then
      RaiseLastWinHttpError('WinHttpSendRequest');

    if not WinHttpReceiveResponse(Req, nil) then
      RaiseLastWinHttpError('WinHttpReceiveResponse');

    Status := 0;
    StatusSize := SizeOf(Status);
    if not WinHttpQueryHeaders(Req, WINHTTP_QUERY_STATUS_CODE or WINHTTP_QUERY_FLAG_NUMBER,
      nil, @Status, StatusSize, nil) then
      RaiseLastWinHttpError('WinHttpQueryHeaders(status)');
    Response.StatusCode := Status;

    // raw headers: status line, then "Name: Value" lines separated by CRLF
    Size := 0;
    WinHttpQueryHeaders(Req, WINHTTP_QUERY_RAW_HEADERS_CRLF, nil, nil, Size, nil);
    if (GetLastError = ERROR_INSUFFICIENT_BUFFER_CODE) and (Size > 0) then
    begin
      SetLength(Buf, Size div SizeOf(WideChar) + 1);
      FillChar(Buf[0], Length(Buf) * SizeOf(WideChar), 0);
      if WinHttpQueryHeaders(Req, WINHTTP_QUERY_RAW_HEADERS_CRLF, nil, @Buf[0], Size, nil) then
      begin
        Raw := PWideChar(@Buf[0]);
        Response.Headers.Clear;
        // split on CRLF / LF by hand: TStringList.Text would store AnsiString under FPC.
        // The first line is the status line.
        LineStart := 1;
        I := 0;
        while LineStart <= Length(Raw) do
        begin
          LineEnd := LineStart;
          while (LineEnd <= Length(Raw)) and (Raw[LineEnd] <> #13) and (Raw[LineEnd] <> #10) do
            Inc(LineEnd);
          HeaderLine := Copy(Raw, LineStart, LineEnd - LineStart);
          LineStart := LineEnd + 1;
          if (LineEnd <= Length(Raw)) and (Raw[LineEnd] = #13) and
            (LineStart <= Length(Raw)) and (Raw[LineStart] = #10) then
            Inc(LineStart);
          if I > 0 then
          begin
            P := Pos(':', HeaderLine);
            if (P > 1) and (HeaderLine[1] <> ' ') and (HeaderLine[1] <> #9) then
              Response.Headers.Add(Trim(Copy(HeaderLine, 1, P - 1)),
                Trim(Copy(HeaderLine, P + 1, MaxInt)));
          end;
          Inc(I);
        end;
      end;
    end;

    BodyLen := 0;
    BodyCap := 0;
    Response.Body := nil;
    repeat
      Avail := 0;
      if not WinHttpQueryDataAvailable(Req, Avail) then
        RaiseLastWinHttpError('WinHttpQueryDataAvailable');
      if Avail = 0 then
        Break;
      if BodyLen + Integer(Avail) > BodyCap then
      begin
        BodyCap := (BodyLen + Integer(Avail)) * 2;
        SetLength(Response.Body, BodyCap);
      end;
      Got := 0;
      if not WinHttpReadData(Req, @Response.Body[BodyLen], Avail, Got) then
        RaiseLastWinHttpError('WinHttpReadData');
      Inc(BodyLen, Got);
    until False;
    SetLength(Response.Body, BodyLen);
  finally
    if Req <> nil then
      WinHttpCloseHandle(Req);
    if Connect <> nil then
      WinHttpCloseHandle(Connect);
  end;
end;

end.
