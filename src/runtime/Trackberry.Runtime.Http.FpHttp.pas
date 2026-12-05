{$IFDEF FPC}{$MODE DELPHIUNICODE}{$H+}{$ENDIF}
{$Q-}{$R-}
unit Trackberry.Runtime.Http.FpHttp;

{ Free Pascal transport on top of fphttpclient. HTTPS goes through OpenSSL
  (3.x or 1.1, loaded at run time).

  Certificates are verified: the chain must lead to a CA in the system store
  (or CaFile/CaPath) and the host name must match. fphttpclient in FPC 3.2.2
  does neither on its own, so this unit installs its own socket handler that
  turns peer verification and host name checking on, and fails closed: when the
  verification cannot be set up, an https request raises EHttpTransportError
  instead of connecting unverified. Redirects are not followed.

  FPC 3.2.2's openssl unit only knows library names up to OpenSSL 1.1; this
  unit teaches it libssl.so.3 / libssl.3.dylib before the first use (not on
  Windows: there FPC's own names apply, see README). }

{$IFNDEF FPC}
  {$MESSAGE ERROR 'Trackberry.Runtime.Http.FpHttp is for Free Pascal only'}
{$ENDIF}

{ Same condition as FPC 3.2.2's openssl.pas uses for DLLVersions (not Windows, not OS/2). }
{$IF NOT DEFINED(WINDOWS) AND NOT DEFINED(OS2)}{$DEFINE OPENAPI_PATCH_SSL_NAMES}{$ENDIF}

interface

uses
  SysUtils, Classes, ssockets, Trackberry.Runtime.Http;

type
  TFpHttpTransport = class(THttpTransport)
  private
    FCaFile: string;
    FCaPath: string;
    FInsecureSkipVerify: Boolean;
    procedure GetHandler(Sender: TObject; const UseSSL: Boolean; out AHandler: TSocketHandler);
  public
    procedure Execute(Request: THttpRequest; Response: THttpResponse); override;
    { PEM file with trusted CA certificates; empty = the system store. }
    property CaFile: string read FCaFile write FCaFile;
    { Directory of hashed CA certificates (c_rehash layout); empty = the system store. }
    property CaPath: string read FCaPath write FCaPath;
    { True turns certificate and host name verification off. Tests only. }
    property InsecureSkipVerify: Boolean read FInsecureSkipVerify write FInsecureSkipVerify;
  end;

var
  { Directory holding libssl.3.dylib and libcrypto.3.dylib (macOS only). When empty,
    the Homebrew and MacPorts locations are probed. Set before the first HTTPS request. }
  OpenSslLibDir: string = '';

implementation

uses
  fphttpclient, sslsockets, opensslsockets, openssl, fpopenssl, ctypes, dynlibs,
  Trackberry.Runtime.Types, Trackberry.Runtime.Json;

{ fphttpclient works with AnsiString; carry exact UTF-8 bytes through it so the
  result does not depend on the system code page. }
function ToWire(const S: string): AnsiString;
var
  B: TBytes;
begin
  B := StringToUtf8Bytes(S);
  Result := '';
  SetLength(Result, Length(B));
  if Length(B) > 0 then
    Move(B[0], Result[1], Length(B));
end;

function FromWire(const S: AnsiString): string;
var
  B: TBytes;
begin
  B := nil;
  SetLength(B, Length(S));
  if Length(S) > 0 then
    Move(S[1], B[0], Length(S));
  Result := Utf8BytesToString(B);
end;

{ ---- OpenSSL library discovery ---- }

{$IFDEF OPENAPI_PATCH_SSL_NAMES}
var
  LibrariesPrepared: Boolean = False;
  LibrariesLock: TRTLCriticalSection;

{ Teaches FPC's openssl unit about OpenSSL 3 (it probes library names up to 1.1 only)
  and, on macOS, about the Homebrew/MacPorts directories (dlopen does not search them). }
procedure PrepareLibraryNames;
var
  I: Integer;
  Old: array[1..19] of AnsiString;
{$IFDEF DARWIN}
  Dirs: array of string;
  D: string;
{$ENDIF}
begin
  // always under the lock: no unlocked fast path (the cost is nothing next to a handshake)
  EnterCriticalSection(LibrariesLock);
  try
    if LibrariesPrepared then
      Exit;
    // DLLVersions is tried in order ('' = libssl.so / libssl.dylib first); put .3 right
    // after '', dropping the last (0.9.1) entry to keep the fixed array size.
    if string(DLLVersions[2]) <> '.3' then
    begin
      for I := 1 to 19 do
        Old[I] := DLLVersions[I];
      for I := 3 to 19 do
        DLLVersions[I] := Old[I - 1];
      DLLVersions[2] := AnsiString('.3');
    end;
{$IFDEF DARWIN}
    Dirs := nil;
    SetLength(Dirs, 7);
    Dirs[0] := OpenSslLibDir;
    Dirs[1] := '/opt/homebrew/opt/openssl@3/lib';
    Dirs[2] := '/usr/local/opt/openssl@3/lib';
    Dirs[3] := '/opt/local/libexec/openssl3/lib';
    Dirs[4] := '/opt/homebrew/opt/openssl@1.1/lib';
    Dirs[5] := '/usr/local/opt/openssl@1.1/lib';
    Dirs[6] := '/opt/local/libexec/openssl11/lib';
    for I := 0 to High(Dirs) do
    begin
      D := Dirs[I];
      if D = '' then
        Continue;
      // an absolute prefix makes sure we load this directory's library and not an unrelated
      // libssl.dylib on the path (OpenSSL 4, LibreSSL). The openssl unit appends the version
      // ('.3', then '.1.1') and '.dylib' itself.
      if (FileExists(D + '/libssl.3.dylib') and FileExists(D + '/libcrypto.3.dylib'))
        or (FileExists(D + '/libssl.1.1.dylib') and FileExists(D + '/libcrypto.1.1.dylib')) then
      begin
        DLLSSLName := ToWire(D + '/libssl');
        DLLUtilName := ToWire(D + '/libcrypto');
        Break;
      end;
    end;
{$ENDIF}
    // set last: another thread that sees the flag may use the names at once
    LibrariesPrepared := True;
  finally
    LeaveCriticalSection(LibrariesLock);
  end;
end;
{$ENDIF}

procedure EnsureOpenSsl;
begin
{$IFDEF OPENAPI_PATCH_SSL_NAMES}
  PrepareLibraryNames;
{$ENDIF}
  if not IsSSLloaded then
    if not InitSSLInterface then
      raise EHttpTransportError.CreateTransport(
        'TLS unavailable: could not load the OpenSSL libraries (need libssl/libcrypto 3.x or 1.1)', False);
end;

{ ---- verifying socket handler ---- }

type
  TSslGet0Param = function(ssl: Pointer): Pointer; cdecl;
  TSslGetSslCtx = function(ssl: Pointer): Pointer; cdecl;
  TCtxSetDefaultVerifyPaths = function(ctx: Pointer): cint; cdecl;
  TCtxLoadVerifyLocations = function(ctx: Pointer; CAfile, CApath: PAnsiChar): cint; cdecl;
  TParamSet1Host = function(param: Pointer; name: PAnsiChar; namelen: csize_t): cint; cdecl;
  TParamSet1IpAsc = function(param: Pointer; ipasc: PAnsiChar): cint; cdecl;
  TParamSetHostflags = procedure(param: Pointer; flags: cuint); cdecl;
  TVerifyErrorString = function(n: clong): PAnsiChar; cdecl;

const
  X509_CHECK_FLAG_NO_PARTIAL_WILDCARDS = 4;

type
  TVerifyingSslHandler = class(TOpenSSLSocketHandler)
  private
    FCaFile: AnsiString;
    FCaPath: AnsiString;
    FSkipVerify: Boolean;
    function VerifyFailure(const Prefix: string): string;
  protected
    function InitContext(NeedCertificate: Boolean): Boolean; override;
  public
    function Connect: Boolean; override;
  end;

procedure FailTls(const Msg: string);
begin
  raise EHttpTransportError.CreateTransport(Msg, False);
end;

{ True for "1.2.3.4" and for anything with a colon made of hex digits (IPv6). }
function LooksLikeIpLiteral(const Host: AnsiString): Boolean;
var
  I: Integer;
  HasColon: Boolean;
begin
  Result := Length(Host) > 0;
  HasColon := Pos(':', Host) > 0;
  for I := 1 to Length(Host) do
    if HasColon then
    begin
      if not (Host[I] in ['0'..'9', '.', ':', 'a'..'f', 'A'..'F']) then
        Result := False;
    end
    else if not (Host[I] in ['0'..'9', '.']) then
      Result := False;
end;

function FirstExistingFile(const Names: array of string): string;
var
  I: Integer;
begin
  for I := 0 to High(Names) do
    if FileExists(Names[I]) then
    begin
      Result := Names[I];
      Exit;
    end;
  Result := '';
end;

function TVerifyingSslHandler.VerifyFailure(const Prefix: string): string;
var
  R: Integer;
  F: TVerifyErrorString;
  P: PAnsiChar;
  Detail: string;
begin
  Result := Prefix;
  Detail := '';
  if SSL <> nil then
  begin
    R := SSL.VerifyResult;
    if R <> 0 then
    begin
      Detail := 'certificate verify failed (code ' + Int64ToText(R) + ')';
      F := TVerifyErrorString(GetProcAddress(SSLUtilHandle, 'X509_verify_cert_error_string'));
      if Assigned(F) then
      begin
        P := F(R);
        if P <> nil then
          Detail := 'certificate verify failed: ' + string(AnsiString(P));
      end;
    end;
  end;
  if (Detail = '') and (Length(SSLLastErrorString) > 0) then
    Detail := string(SSLLastErrorString);
  if Detail <> '' then
    Result := Result + ': ' + Detail;
end;

function TVerifyingSslHandler.InitContext(NeedCertificate: Boolean): Boolean;
var
  Ctx, Param: Pointer;
  GetParam: TSslGet0Param;
  GetCtx: TSslGetSslCtx;
  DefPaths: TCtxSetDefaultVerifyPaths;
  LoadLoc: TCtxLoadVerifyLocations;
  SetHost: TParamSet1Host;
  SetIp: TParamSet1IpAsc;
  SetFlags: TParamSetHostflags;
  Host, Fallback: AnsiString;
  FallbackFile: string;
  FileArg, PathArg: PAnsiChar;
begin
  Result := inherited InitContext(NeedCertificate);
  if (not Result) or FSkipVerify then
    Exit;
  // from here on verification must be fully configured or the connection is refused
  if (SSL = nil) or (SSL.SSL = nil) then
    FailTls('TLS setup failed: no SSL object');
  if not (Socket is TInetSocket) then
    FailTls('TLS setup failed: cannot determine the host name to verify');
  Host := (Socket as TInetSocket).Host;
  GetParam := TSslGet0Param(GetProcAddress(SSLLibHandle, 'SSL_get0_param'));
  GetCtx := TSslGetSslCtx(GetProcAddress(SSLLibHandle, 'SSL_get_SSL_CTX'));
  DefPaths := TCtxSetDefaultVerifyPaths(GetProcAddress(SSLLibHandle, 'SSL_CTX_set_default_verify_paths'));
  LoadLoc := TCtxLoadVerifyLocations(GetProcAddress(SSLLibHandle, 'SSL_CTX_load_verify_locations'));
  SetHost := TParamSet1Host(GetProcAddress(SSLUtilHandle, 'X509_VERIFY_PARAM_set1_host'));
  SetIp := TParamSet1IpAsc(GetProcAddress(SSLUtilHandle, 'X509_VERIFY_PARAM_set1_ip_asc'));
  SetFlags := TParamSetHostflags(GetProcAddress(SSLUtilHandle, 'X509_VERIFY_PARAM_set_hostflags'));
  if (not Assigned(GetParam)) or (not Assigned(GetCtx)) or (not Assigned(DefPaths))
    or (not Assigned(LoadLoc)) or (not Assigned(SetHost)) or (not Assigned(SetIp))
    or (not Assigned(SetFlags)) then
    FailTls('TLS verification unavailable: this OpenSSL library lacks host name checking (need 1.1.0 or later)');
  Ctx := GetCtx(SSL.SSL);
  Param := GetParam(SSL.SSL);
  if (Ctx = nil) or (Param = nil) then
    FailTls('TLS setup failed: no verification parameters');
  // trust store
  if (Length(FCaFile) > 0) or (Length(FCaPath) > 0) then
  begin
    // OpenSSL 3 rejects an empty string for either argument: pass nil for the one not set
    // (PAnsiChar('') is a non-nil pointer to a NUL in FPC)
    FileArg := nil;
    PathArg := nil;
    if Length(FCaFile) > 0 then
      FileArg := PAnsiChar(FCaFile);
    if Length(FCaPath) > 0 then
      PathArg := PAnsiChar(FCaPath);
    if LoadLoc(Ctx, FileArg, PathArg) <> 1 then
      FailTls('TLS setup failed: cannot load the CA certificates from CaFile/CaPath');
  end
  else
  begin
    if DefPaths(Ctx) <> 1 then
      FailTls('TLS setup failed: cannot load the default CA store');
    // common bundle locations that OpenSSL's compiled-in default paths may miss
    FallbackFile := FirstExistingFile(['/etc/ssl/cert.pem', '/etc/ssl/certs/ca-certificates.crt',
      '/etc/pki/tls/certs/ca-bundle.crt', '/etc/ssl/ca-bundle.pem']);
    if FallbackFile <> '' then
    begin
      Fallback := ToWire(FallbackFile);
      LoadLoc(Ctx, PAnsiChar(Fallback), nil);
    end;
  end;
  // the host name (or IP) the certificate must match
  SetFlags(Param, X509_CHECK_FLAG_NO_PARTIAL_WILDCARDS);
  if LooksLikeIpLiteral(Host) then
  begin
    if SetIp(Param, PAnsiChar(Host)) <> 1 then
      FailTls('TLS setup failed: cannot set the IP address to verify');
  end
  else if SetHost(Param, PAnsiChar(Host), 0) <> 1 then
    FailTls('TLS setup failed: cannot set the host name to verify');
end;

function TVerifyingSslHandler.Connect: Boolean;
begin
  Result := inherited Connect;
  if not Result then
    FailTls(VerifyFailure('TLS handshake failed'));
  // belt and braces: the handshake already fails on a bad chain (peer verification is
  // on), but never hand back a connection whose verification result is not OK
  if (not FSkipVerify) and ((SSL = nil) or (SSL.VerifyResult <> 0)) then
    FailTls(VerifyFailure('TLS certificate rejected'));
end;

{ ---- transport ---- }

{ The event type fixes this signature; Sender is of no use here. }
{$PUSH}{$HINTS OFF}
procedure TFpHttpTransport.GetHandler(Sender: TObject; const UseSSL: Boolean;
  out AHandler: TSocketHandler);
var
  H: TVerifyingSslHandler;
begin
  if not UseSSL then
  begin
    AHandler := TSocketHandler.Create;
    Exit;
  end;
  EnsureOpenSsl;
  H := TVerifyingSslHandler.Create;
  H.FSkipVerify := FInsecureSkipVerify;
  H.FCaFile := ToWire(FCaFile);
  H.FCaPath := ToWire(FCaPath);
  H.VerifyPeerCert := not FInsecureSkipVerify;
  AHandler := H;
end;
{$POP}

procedure TFpHttpTransport.Execute(Request: THttpRequest; Response: THttpResponse);
var
  Client: TFPHTTPClient;
  ReqBody: TBytesStream;
  RespBody: TBytesStream;
  I, P: Integer;
  Line, Msg, LowMsg: string;
begin
  Client := TFPHTTPClient.Create(nil);
  RespBody := TBytesStream.Create;
  ReqBody := nil;
  try
    try
      Client.OnGetSocketHandler := GetHandler;
      Client.AllowRedirect := False;
      Client.KeepConnection := False;
      if Request.TimeoutMs > 0 then
      begin
        Client.ConnectTimeout := Request.TimeoutMs;
        Client.IOTimeout := Request.TimeoutMs;
      end;
      for I := 0 to Request.Headers.Count - 1 do
        Client.RequestHeaders.Add(ToWire(Request.Headers.Names(I) + ': ' + Request.Headers.Values(I)));
      if Length(Request.Body) > 0 then
      begin
        ReqBody := TBytesStream.Create(Request.Body);
        Client.RequestBody := ReqBody;
      end;
      Client.HTTPMethod(ToWire(Request.Method), ToWire(Request.Url), RespBody, []);
      Response.StatusCode := Client.ResponseStatusCode;
      Response.Headers.Clear;
      // the first line is the status line
      for I := 1 to Client.ResponseHeaders.Count - 1 do
      begin
        Line := FromWire(Client.ResponseHeaders[I]);
        P := Pos(':', Line);
        if (P > 1) and (Line[1] <> ' ') and (Line[1] <> #9) then
          Response.Headers.Add(Trim(Copy(Line, 1, P - 1)), Trim(Copy(Line, P + 1, MaxInt)));
      end;
      Response.Body := Copy(RespBody.Bytes, 0, RespBody.Size);
    except
      on E: EHttpTransportError do
        raise;
      on E: EAbort do
        raise;
      on E: Exception do
      begin
        Msg := ErrorMessage(E);
        LowMsg := LowerCase(Msg);
        raise EHttpTransportError.CreateTransport(string(E.ClassName) + ': ' + Msg,
          (Pos('timed out', LowMsg) > 0) or (Pos('timeout', LowMsg) > 0));
      end;
    end;
  finally
    Client.RequestBody := nil;
    ReqBody.Free;
    RespBody.Free;
    Client.Free;
  end;
end;

{$IFDEF OPENAPI_PATCH_SSL_NAMES}
initialization
  InitCriticalSection(LibrariesLock);

finalization
  DoneCriticalSection(LibrariesLock);
{$ENDIF}

end.
