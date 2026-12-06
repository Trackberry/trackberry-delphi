{$IFDEF FPC}{$MODE DELPHIUNICODE}{$H+}{$ENDIF}
{$Q-}{$R-}
unit Trackberry.Runtime.Http;

{ HTTP message types and the transport abstraction. }

interface

uses
{$IFDEF FPC}
  SysUtils, Classes,
{$ELSE}
  System.SysUtils, System.Classes,
{$ENDIF}
  Trackberry.Runtime.Types, Trackberry.Runtime.Json;

type
  { Case-insensitive (ASCII) header names, several values per name allowed,
    insertion order kept. }
  THttpHeaders = class
  private
    // UnicodeString storage on purpose: TStringList is AnsiString under FPC and would
    // turn non-ANSI characters into '?'. The arrays may be longer than FCount.
    FNames: array of string;
    FValues: array of string;
    FCount: Integer;
    procedure DeleteAt(Index: Integer);
    procedure Validate(const Name, Value: string);
    function IndexOfFirst(const Name: string): Integer;
  public
    constructor Create;
    destructor Destroy; override;
    procedure Add(const Name, Value: string);
    procedure SetValue(const Name, Value: string);
    function Value(const Name: string): string;
    function Has(const Name: string): Boolean;
    procedure Remove(const Name: string);
    function Count: Integer;
    function Names(I: Integer): string;
    function Values(I: Integer): string;
    procedure Clear;
    procedure Assign(Source: THttpHeaders);
  end;

  THttpRequest = class
  public
    Method: string;
    Url: string;
    Headers: THttpHeaders;
    Body: TBytes;
    TimeoutMs: Integer;
    constructor Create;
    destructor Destroy; override;
  end;

  THttpResponse = class
  public
    StatusCode: Integer;
    Headers: THttpHeaders;
    Body: TBytes;
    constructor Create;
    destructor Destroy; override;
    function BodyText: string;
  end;

  EHttpTransportError = class(Exception)
  public
    IsTimeout: Boolean;
    constructor CreateTransport(const Msg: string; AIsTimeout: Boolean);
  end;

  THttpTransport = class
  public
    { Fills Response (status, headers, body). Never raises for HTTP status
      codes, only EHttpTransportError for connection, DNS, TLS or timeout
      failures. }
    procedure Execute(Request: THttpRequest; Response: THttpResponse); virtual; abstract;
  end;

{ WinHTTP on Windows, fphttpclient on Free Pascal elsewhere, System.Net.HttpClient on
  Delphi for macOS, iOS, Android and Linux; the caller owns the result. }
function DefaultTransport: THttpTransport;

{ ASCII-only lower-casing (locale independent), used for header names. }
function AsciiLowerCase(const S: string): string;

implementation

{$IFDEF MSWINDOWS}
uses
  Trackberry.Runtime.Http.WinHttp;
{$ELSE}
{$IFDEF FPC}
uses
  Trackberry.Runtime.Http.FpHttp;
{$ELSE}
uses
  Trackberry.Runtime.Http.NetHttp;
{$ENDIF}
{$ENDIF}

function AsciiLowerCase(const S: string): string;
var
  I: Integer;
begin
  Result := S;
  for I := 1 to Length(Result) do
    if (Result[I] >= 'A') and (Result[I] <= 'Z') then
      Result[I] := Char(Ord(Result[I]) + 32);
end;

{ THttpHeaders }

constructor THttpHeaders.Create;
begin
  inherited Create;
  FCount := 0;
end;

destructor THttpHeaders.Destroy;
begin
  inherited Destroy;
end;

procedure THttpHeaders.DeleteAt(Index: Integer);
var
  I: Integer;
begin
  for I := Index to FCount - 2 do
  begin
    FNames[I] := FNames[I + 1];
    FValues[I] := FValues[I + 1];
  end;
  FNames[FCount - 1] := '';
  FValues[FCount - 1] := '';
  Dec(FCount);
end;

function THttpHeaders.IndexOfFirst(const Name: string): Integer;
var
  I: Integer;
  L: string;
begin
  L := AsciiLowerCase(Name);
  for I := 0 to FCount - 1 do
    if AsciiLowerCase(FNames[I]) = L then
    begin
      Result := I;
      Exit;
    end;
  Result := -1;
end;

procedure THttpHeaders.Validate(const Name, Value: string);
var
  I: Integer;
begin
  // refuse request splitting: no line breaks (or NUL) in a name or value, no ':' or
  // empty name
  if Name = '' then
    raise EArgumentException.Create('HTTP header name is empty');
  for I := 1 to Length(Name) do
    if (Name[I] = #13) or (Name[I] = #10) or (Name[I] = #0) or (Name[I] = ':') then
      raise EArgumentException.Create('Invalid character in HTTP header name');
  for I := 1 to Length(Value) do
    if (Value[I] = #13) or (Value[I] = #10) or (Value[I] = #0) then
      raise EArgumentException.Create('Invalid character in HTTP header value (CR, LF or NUL)');
end;

procedure THttpHeaders.Add(const Name, Value: string);
begin
  Validate(Name, Value);
  if FCount = Length(FNames) then
  begin
    SetLength(FNames, FCount * 2 + 4);
    SetLength(FValues, FCount * 2 + 4);
  end;
  FNames[FCount] := Name;
  FValues[FCount] := Value;
  Inc(FCount);
end;

procedure THttpHeaders.SetValue(const Name, Value: string);
begin
  Validate(Name, Value); // before anything is removed
  Remove(Name);
  Add(Name, Value);
end;

function THttpHeaders.Value(const Name: string): string;
var
  I: Integer;
begin
  I := IndexOfFirst(Name);
  if I < 0 then
    Result := ''
  else
    Result := FValues[I];
end;

function THttpHeaders.Has(const Name: string): Boolean;
begin
  Result := IndexOfFirst(Name) >= 0;
end;

procedure THttpHeaders.Remove(const Name: string);
var
  I: Integer;
  L: string;
begin
  L := AsciiLowerCase(Name);
  for I := FCount - 1 downto 0 do
    if AsciiLowerCase(FNames[I]) = L then
      DeleteAt(I);
end;

function THttpHeaders.Count: Integer;
begin
  Result := FCount;
end;

function THttpHeaders.Names(I: Integer): string;
begin
  if (I < 0) or (I >= FCount) then
    raise ERangeError.Create('HTTP header index out of range');
  Result := FNames[I];
end;

function THttpHeaders.Values(I: Integer): string;
begin
  if (I < 0) or (I >= FCount) then
    raise ERangeError.Create('HTTP header index out of range');
  Result := FValues[I];
end;

procedure THttpHeaders.Clear;
begin
  FNames := nil;
  FValues := nil;
  FCount := 0;
end;

procedure THttpHeaders.Assign(Source: THttpHeaders);
var
  I: Integer;
begin
  Clear;
  for I := 0 to Source.Count - 1 do
    Add(Source.Names(I), Source.Values(I));
end;

{ THttpRequest / THttpResponse }

constructor THttpRequest.Create;
begin
  inherited Create;
  Headers := THttpHeaders.Create;
  TimeoutMs := 100000;
end;

destructor THttpRequest.Destroy;
begin
  Headers.Free;
  inherited Destroy;
end;

constructor THttpResponse.Create;
begin
  inherited Create;
  Headers := THttpHeaders.Create;
end;

destructor THttpResponse.Destroy;
begin
  Headers.Free;
  inherited Destroy;
end;

function THttpResponse.BodyText: string;
begin
  Result := Utf8BytesToString(Body);
end;

constructor EHttpTransportError.CreateTransport(const Msg: string; AIsTimeout: Boolean);
begin
  inherited Create(ErrorText(Msg));
  IsTimeout := AIsTimeout;
end;

function DefaultTransport: THttpTransport;
begin
{$IFDEF MSWINDOWS}
  Result := TWinHttpTransport.Create;
{$ELSE}
{$IFDEF FPC}
  Result := TFpHttpTransport.Create;
{$ELSE}
  Result := TNetHttpTransport.Create;
{$ENDIF}
{$ENDIF}
end;

end.
