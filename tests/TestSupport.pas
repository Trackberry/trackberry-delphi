{$IFDEF FPC}{$MODE DELPHIUNICODE}{$H+}{$ENDIF}
unit TestSupport;

{ A fake transport that replays scripted answers and records what it was asked, and a client
  that does not sleep. }

interface

uses
  {$IFDEF FPC}SysUtils{$ELSE}System.SysUtils{$ENDIF},
  {$IFDEF FPC}Contnrs{$ELSE}System.Contnrs{$ENDIF}, Trackberry.Runtime.Json,
  Trackberry.Runtime.Http, Trackberry.Client;

const
  TestToken = 'tb_0000000000000000000000000000000000000000';
  TestBaseUrl = 'https://api.example.test/api/v1';

type
  TReply = class
  public
    Status: Integer;
    Body: string;
    Headers: THttpHeaders;
    TransportFailure: Boolean;
    constructor Create;
    destructor Destroy; override;
  end;

  TSeenRequest = class
  public
    Method: string;
    Url: string;
    Body: string;
    Headers: THttpHeaders;
    constructor Create;
    destructor Destroy; override;
    { The path and query below TestBaseUrl. }
    function Path: string;
  end;

  { Replays the scripted replies in order; the last one repeats once the script runs out. }
  TFakeTransport = class(THttpTransport)
  private
    FScript: TObjectList;
    FSeen: TObjectList;
    FNext: Integer;
    function GetSeen(I: Integer): TSeenRequest;
  public
    constructor Create;
    destructor Destroy; override;
    { Adds a reply; add headers to the result when the test needs them. }
    function Reply(Status: Integer; const Body: string): TReply;
    function Fail: TReply;
    procedure Execute(Request: THttpRequest; Response: THttpResponse); override;
    function SeenCount: Integer;
    property Seen[I: Integer]: TSeenRequest read GetSeen;
  end;

  { A client that records its sleeps instead of sleeping; jitter is fixed at 0.5. }
  TTestClient = class(TTrackberryClient)
  private
    FSleepCount: Integer;
    FSleeps: array of Integer;
    function GetSleeps(I: Integer): Integer;
  protected
    procedure Sleep(Ms: Integer); override;
    function Random: Double; override;
  public
    function SleepCount: Integer;
    property Sleeps[I: Integer]: Integer read GetSleeps;
  end;

{ Options pointing at the fake transport with the test token. The caller frees them. }
function TestOptions(Fake: TFakeTransport): TTrackberryOptions;
{ A client on the fake transport with the default options. }
function NewTestClient(Fake: TFakeTransport): TTestClient;

const
  NotFoundBody = '{"error":{"type":"not_found_error","code":"resource_missing","message":"No such shipment","param":null}}';

implementation

constructor TReply.Create;
begin
  inherited Create;
  Headers := THttpHeaders.Create;
end;

destructor TReply.Destroy;
begin
  Headers.Free;
  inherited Destroy;
end;

constructor TSeenRequest.Create;
begin
  inherited Create;
  Headers := THttpHeaders.Create;
end;

destructor TSeenRequest.Destroy;
begin
  Headers.Free;
  inherited Destroy;
end;

function TSeenRequest.Path: string;
begin
  Result := Copy(Url, Length(TestBaseUrl) + 1, MaxInt);
end;

constructor TFakeTransport.Create;
begin
  inherited Create;
  FScript := TObjectList.Create(True);
  FSeen := TObjectList.Create(True);
end;

destructor TFakeTransport.Destroy;
begin
  FScript.Free;
  FSeen.Free;
  inherited Destroy;
end;

function TFakeTransport.Reply(Status: Integer; const Body: string): TReply;
begin
  Result := TReply.Create;
  Result.Status := Status;
  Result.Body := Body;
  FScript.Add(Result);
end;

function TFakeTransport.Fail: TReply;
begin
  Result := Reply(0, '');
  Result.TransportFailure := True;
end;

function TFakeTransport.GetSeen(I: Integer): TSeenRequest;
begin
  Result := TSeenRequest(FSeen[I]);
end;

function TFakeTransport.SeenCount: Integer;
begin
  Result := FSeen.Count;
end;

procedure TFakeTransport.Execute(Request: THttpRequest; Response: THttpResponse);
var
  Seen: TSeenRequest;
  R: TReply;
  Index, I: Integer;
begin
  Seen := TSeenRequest.Create;
  Seen.Method := Request.Method;
  Seen.Url := Request.Url;
  Seen.Body := Utf8BytesToString(Request.Body);
  Seen.Headers.Assign(Request.Headers);
  FSeen.Add(Seen);
  if FScript.Count = 0 then
    raise EHttpTransportError.CreateTransport('no reply scripted', False);
  Index := FNext;
  if Index >= FScript.Count then
    Index := FScript.Count - 1
  else
    Inc(FNext);
  R := TReply(FScript[Index]);
  if R.TransportFailure then
    raise EHttpTransportError.CreateTransport('connection reset', False);
  Response.StatusCode := R.Status;
  Response.Body := StringToUtf8Bytes(R.Body);
  for I := 0 to R.Headers.Count - 1 do
    Response.Headers.Add(R.Headers.Names(I), R.Headers.Values(I));
end;

procedure TTestClient.Sleep(Ms: Integer);
begin
  if FSleepCount = Length(FSleeps) then
    SetLength(FSleeps, FSleepCount * 2 + 4);
  FSleeps[FSleepCount] := Ms;
  Inc(FSleepCount);
end;

function TTestClient.Random: Double;
begin
  Result := 0.5;
end;

function TTestClient.SleepCount: Integer;
begin
  Result := FSleepCount;
end;

function TTestClient.GetSleeps(I: Integer): Integer;
begin
  Result := FSleeps[I];
end;

function TestOptions(Fake: TFakeTransport): TTrackberryOptions;
begin
  Result := TTrackberryOptions.Create;
  Result.ApiToken := TestToken;
  Result.BaseUrl := TestBaseUrl;
  Result.Transport := Fake;
end;

function NewTestClient(Fake: TFakeTransport): TTestClient;
var
  Options: TTrackberryOptions;
begin
  Options := TestOptions(Fake);
  try
    Result := TTestClient.CreateWithOptions(Options);
  finally
    Options.Free;
  end;
end;

end.
