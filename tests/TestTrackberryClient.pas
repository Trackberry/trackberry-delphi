{$IFDEF FPC}{$MODE DELPHIUNICODE}{$H+}{$ENDIF}
unit TestTrackberryClient;

{ TTrackberryClient against a fake transport: headers, idempotency keys, retries, errors,
  token handling, IsSandbox and file downloads. No network. }

interface

procedure RunClientTests;

implementation

uses
  {$IFDEF FPC}SysUtils{$ELSE}System.SysUtils{$ENDIF}, Trackberry.Runtime.Http,
  Trackberry.Runtime.Client, Trackberry.Models, Trackberry.Api.Documents,
  Trackberry.Api.EmailsAndClaimPacks, Trackberry.Api.ErpSandbox, Trackberry.Api.Organization,
  Trackberry.Api.ShipmentActions, Trackberry.Api.Shipments, Trackberry.Client, TestHarness,
  TestSupport, Trackberry.Runtime.Types;

const
  OrgJson = '{"object":"organization","id":"org_1","sandbox":false}';
  SandboxOrgJson = '{"object":"organization","id":"org_2","sandbox":true}';
  InProgressBody = '{"error":{"type":"invalid_request_error","code":"idempotency_key_in_progress","message":"Still running","param":"Idempotency-Key"}}';

type
  { What an exception carried, copied out before it is freed. }
  TCaught = class
  public
    Raised: Boolean;
    ClassNameText: string;
    Status: Integer;
    ErrorType, Code, Param, RequestId, Msg, ErrorMessage, ResponseBody, Location, Custom: string;
    RetryAfterMs: Int64;
    Requests: Integer;
  end;

function Caught: TCaught;
begin
  Result := TCaught.Create;
end;

procedure Record_(Target: TCaught; E: Exception);
begin
  Target.Raised := True;
  Target.ClassNameText := string(E.ClassName);
  Target.Msg := ErrorMessage(E);
  if E is ETrackberryError then
  begin
    Target.Status := ETrackberryError(E).StatusCode;
    Target.ErrorType := ETrackberryError(E).ErrorType;
    Target.Code := ETrackberryError(E).Code;
    Target.Param := ETrackberryError(E).Param;
    Target.RequestId := ETrackberryError(E).RequestId;
    Target.ErrorMessage := ETrackberryError(E).ErrorMessage;
    Target.ResponseBody := ETrackberryError(E).ResponseBody;
    Target.Location := ETrackberryError(E).Location;
    Target.Custom := ETrackberryError(E).Header('X-Custom');
    Target.RetryAfterMs := ETrackberryError(E).RetryAfterMs;
  end;
end;

{ GET /shipments/shp_1 against a client whose fake answers with the given status and body. }
function GetShipmentError(Status: Integer; const Body: string; Setup: Boolean): TCaught;
var
  Fake: TFakeTransport;
  Client: TTestClient;
  Reply: TReply;
begin
  Result := Caught;
  Fake := TFakeTransport.Create;
  try
    Reply := Fake.Reply(Status, Body);
    if Setup then
    begin
      Reply.Headers.Add('X-Request-Id', 'req_abc');
      Reply.Headers.Add('X-Custom', 'yes');
      Reply.Headers.Add('Location', 'https://example.test/obj');
    end;
    Client := NewTestClient(Fake);
    try
      try
        Client.Shipments.GetShipment('shp_1').Free;
      except
        on E: Exception do
          Record_(Result, E);
      end;
    finally
      Client.Free;
    end;
    Result.Requests := Fake.SeenCount;
  finally
    Fake.Free;
  end;
end;

{ ---- headers ---- }

procedure TestGetHeaders;
var
  Fake: TFakeTransport;
  Client: TTestClient;
begin
  Fake := TFakeTransport.Create;
  try
    Fake.Reply(200, OrgJson);
    Client := NewTestClient(Fake);
    try
      Client.Organization.GetOrganization.Free;
      CheckEqualInt(1, Fake.SeenCount, 'one request');
      CheckEqualStr('GET', Fake.Seen[0].Method, 'method');
      CheckEqualStr('/organization', Fake.Seen[0].Path, 'path below the base URL');
      CheckEqualStr('Bearer ' + TestToken, Fake.Seen[0].Headers.Value('Authorization'), 'bearer token');
      CheckEqualStr('2026-10-01', Fake.Seen[0].Headers.Value('Trackberry-Version'), 'pinned API version');
      CheckEqualStr(TrackberryApiVersion, Fake.Seen[0].Headers.Value('Trackberry-Version'), 'version is the spec constant');
      CheckEqualStr('trackberry-delphi/' + TrackberrySdkVersion, Fake.Seen[0].Headers.Value('User-Agent'), 'user agent');
      CheckEqualStr('application/json', Fake.Seen[0].Headers.Value('Accept'), 'accept');
      Check(not Fake.Seen[0].Headers.Has('Idempotency-Key'), 'no idempotency key on a GET');
    finally
      Client.Free;
    end;
  finally
    Fake.Free;
  end;
end;

procedure TestVersionOptions;
var
  Fake: TFakeTransport;
  Options: TTrackberryOptions;
  Client: TTestClient;
  Params: TGetOrganizationParams;
begin
  Fake := TFakeTransport.Create;
  try
    Fake.Reply(200, OrgJson);
    // an empty ApiVersion sends no header
    Options := TestOptions(Fake);
    Options.ApiVersion := '';
    Client := TTestClient.CreateWithOptions(Options);
    Options.Free;
    try
      Client.Organization.GetOrganization.Free;
      Check(not Fake.Seen[0].Headers.Has('Trackberry-Version'), 'no version header when ApiVersion is empty');
    finally
      Client.Free;
    end;

    // another pin
    Options := TestOptions(Fake);
    Options.ApiVersion := '2026-01-01';
    Client := TTestClient.CreateWithOptions(Options);
    Options.Free;
    try
      Client.Organization.GetOrganization.Free;
      CheckEqualStr('2026-01-01', Fake.Seen[1].Headers.Value('Trackberry-Version'), 'configured version');
      // a call's own TrackberryVersion wins
      Params := TGetOrganizationParams.Create;
      try
        Params.TrackberryVersion := '2025-05-05';
        Client.Organization.GetOrganization(Params).Free;
      finally
        Params.Free;
      end;
      CheckEqualStr('2025-05-05', Fake.Seen[2].Headers.Value('Trackberry-Version'), 'per-call version wins');
    finally
      Client.Free;
    end;
  finally
    Fake.Free;
  end;
end;

procedure TestBaseUrlWithPath;
var
  Fake: TFakeTransport;
  Options: TTrackberryOptions;
  Client: TTestClient;
  Body: TTrackShipmentRequest;
begin
  Fake := TFakeTransport.Create;
  try
    Fake.Reply(200, '{}');
    Options := TestOptions(Fake);
    Options.BaseUrl := 'https://proxy.example.test/trackberry/api/v1/';
    Client := TTestClient.CreateWithOptions(Options);
    Options.Free;
    Body := TTrackShipmentRequest.Create;
    try
      Client.Shipments.TrackShipment('key-1', Body).Free;
      CheckEqualStr('https://proxy.example.test/trackberry/api/v1/shipments', Fake.Seen[0].Url, 'trailing slash dropped');
      Check(Fake.Seen[0].Headers.Has('Idempotency-Key'), 'the key the caller passed is sent');
      CheckEqualStr('key-1', Fake.Seen[0].Headers.Value('Idempotency-Key'), 'POST /shipments under a base path keeps the caller key');
    finally
      Body.Free;
      Client.Free;
    end;
  finally
    Fake.Free;
  end;
end;

{ ---- idempotency keys ---- }

function RecordExport(Client: TTestClient; Params: TRecordErpExportParams): Boolean;
var
  Body: TRecordErpExportRequest;
  Res: TErpExport;
begin
  Result := False;
  Body := TRecordErpExportRequest.Create;
  try
    Body.FiguresVersion := 'fv_1';
    Res := Client.ShipmentActions.RecordErpExport('shp_1', Body, Params);
    Res.Free;
    Result := True;
  finally
    Body.Free;
  end;
end;

procedure TestAutomaticIdempotencyKey;
var
  Fake: TFakeTransport;
  Client: TTestClient;
  Key: string;
begin
  Fake := TFakeTransport.Create;
  try
    Fake.Reply(200, '{"object":"erp_export"}');
    Client := NewTestClient(Fake);
    try
      Check(RecordExport(Client, nil), 'write succeeds');
      Check(RecordExport(Client, nil), 'second write succeeds');
      CheckEqualStr('POST', Fake.Seen[0].Method, 'POST');
      CheckEqualStr('/shipments/shp_1/erp_export', Fake.Seen[0].Path, 'path');
      Key := Fake.Seen[0].Headers.Value('Idempotency-Key');
      CheckEqualInt(36, Length(Key), 'uuid length');
      CheckEqualStr('4', Copy(Key, 15, 1), 'uuid version 4');
      Check(Key <> Fake.Seen[1].Headers.Value('Idempotency-Key'), 'a new key per call');
      CheckEqualStr('application/json', Fake.Seen[0].Headers.Value('Content-Type'), 'json body');
      Check(Pos('fv_1', Fake.Seen[0].Body) > 0, 'body sent');
    finally
      Client.Free;
    end;
  finally
    Fake.Free;
  end;
end;

procedure TestOwnIdempotencyKey;
var
  Fake: TFakeTransport;
  Client: TTestClient;
  Params: TRecordErpExportParams;
begin
  Fake := TFakeTransport.Create;
  try
    Fake.Reply(200, '{}');
    Client := NewTestClient(Fake);
    Params := TRecordErpExportParams.Create;
    try
      Params.IdempotencyKey := 'export-shp_1-fv_1';
      RecordExport(Client, Params);
      CheckEqualStr('export-shp_1-fv_1', Fake.Seen[0].Headers.Value('Idempotency-Key'), 'the caller key is kept');
    finally
      Params.Free;
      Client.Free;
    end;
  finally
    Fake.Free;
  end;
end;

procedure TestOwnKeyOperationsGetNoAutomaticKey;
var
  Fake: TFakeTransport;
  Client: TTestClient;
  Track: TTrackShipmentRequest;
  Sim: TSimulateShipmentEventRequest;
begin
  Fake := TFakeTransport.Create;
  try
    Fake.Reply(200, '{}');
    Client := NewTestClient(Fake);
    Track := TTrackShipmentRequest.Create;
    Sim := TSimulateShipmentEventRequest.Create;
    try
      Client.Shipments.TrackShipment('given-key', Track).Free;
      CheckEqualStr('/shipments', Fake.Seen[0].Path, 'track_shipment path');
      CheckEqualStr('given-key', Fake.Seen[0].Headers.Value('Idempotency-Key'), 'track_shipment sends only its own key');

      Client.ErpSandbox.SimulateShipmentEvent('shp_1', Sim).Free;
      CheckEqualStr('/shipments/shp_1/simulations', Fake.Seen[1].Path, 'simulate path');
      Check(not Fake.Seen[1].Headers.Has('Idempotency-Key'), 'no automatic key on simulate_shipment_event');
    finally
      Sim.Free;
      Track.Free;
      Client.Free;
    end;
  finally
    Fake.Free;
  end;
end;

procedure TestKeyClassification;
begin
  Check(not TakesAutomaticIdempotencyKey('GET', '/shipments'), 'GET');
  Check(not TakesAutomaticIdempotencyKey('HEAD', '/shipments'), 'HEAD');
  Check(not TakesAutomaticIdempotencyKey('POST', '/shipments'), 'POST /shipments');
  Check(not TakesAutomaticIdempotencyKey('POST', '/shipments/'), 'POST /shipments/');
  Check(not TakesAutomaticIdempotencyKey('POST', '/documents'), 'POST /documents');
  Check(not TakesAutomaticIdempotencyKey('POST', '/shipments/shp_1/simulations'), 'simulations');
  Check(TakesAutomaticIdempotencyKey('POST', '/documents/doc_1/replacement'), 'replacement gets one');
  Check(TakesAutomaticIdempotencyKey('POST', '/shipments/shp_1/erp_export'), 'erp_export');
  Check(TakesAutomaticIdempotencyKey('POST', '/shipments/shp_1/labels'), 'labels');
  Check(TakesAutomaticIdempotencyKey('POST', '/shipments/shp_1/x/simulations'), 'two segments is another path');
  Check(TakesAutomaticIdempotencyKey('POST', '/shipments//simulations'), 'an empty segment is another path');
  Check(TakesAutomaticIdempotencyKey('PATCH', '/shipments/shp_1'), 'PATCH');
  Check(TakesAutomaticIdempotencyKey('DELETE', '/labels/lbl_1'), 'DELETE');
  Check(TakesAutomaticIdempotencyKey('PUT', '/shipments'), 'only POST is exempt');
  Check(TakesAutomaticIdempotencyKey('POST', '/webhook_endpoints/we_1/test_events'), 'webhook test event');
  Check(IsFileDownload('GET', '/documents/doc_1/file'), 'document file');
  Check(IsFileDownload('GET', '/claim_packs/cpk_1/file'), 'claim pack file');
  Check(not IsFileDownload('GET', '/documents/doc_1/data'), 'document data');
  Check(not IsFileDownload('GET', '/documents/doc_1'), 'document');
  Check(not IsFileDownload('POST', '/documents/doc_1/file'), 'POST');
  Check(not IsFileDownload('GET', '/shipments/shp_1/file'), 'shipments have no file');
end;

procedure TestFileDownloadAccept;
var
  Fake: TFakeTransport;
  Client: TTestClient;
  Bytes: TBytes;
begin
  Fake := TFakeTransport.Create;
  try
    Fake.Reply(200, 'PDFBYTES');
    Client := NewTestClient(Fake);
    try
      Bytes := Client.Documents.DownloadDocumentFile('doc_1');
      CheckEqualStr('/documents/doc_1/file', Fake.Seen[0].Path, 'path');
      CheckEqualStr('application/octet-stream, application/json', Fake.Seen[0].Headers.Value('Accept'), 'accept for a file');
      CheckEqualInt(8, Length(Bytes), 'bytes returned');
      Client.EmailsAndClaimPacks.DownloadClaimPack('cpk_1');
      CheckEqualStr('application/octet-stream, application/json', Fake.Seen[1].Headers.Value('Accept'), 'accept for a claim pack');
    finally
      Client.Free;
    end;
  finally
    Fake.Free;
  end;
end;

{ ---- retries ---- }

procedure TestKeyKeptAcrossRetries;
var
  Fake: TFakeTransport;
  Client: TTestClient;
begin
  Fake := TFakeTransport.Create;
  try
    Fake.Reply(503, '');
    Fake.Reply(502, '');
    Fake.Reply(200, '{}');
    Client := NewTestClient(Fake);
    try
      Check(RecordExport(Client, nil), 'succeeds after two retries');
      CheckEqualInt(3, Fake.SeenCount, 'three requests');
      Check(Fake.Seen[0].Headers.Value('Idempotency-Key') <> '', 'has a key');
      CheckEqualStr(Fake.Seen[0].Headers.Value('Idempotency-Key'), Fake.Seen[1].Headers.Value('Idempotency-Key'), 'same key on retry 1');
      CheckEqualStr(Fake.Seen[0].Headers.Value('Idempotency-Key'), Fake.Seen[2].Headers.Value('Idempotency-Key'), 'same key on retry 2');
      CheckEqualStr(Fake.Seen[0].Body, Fake.Seen[2].Body, 'same body on retry');
      CheckEqualInt(2, Client.SleepCount, 'two waits');
      CheckEqualInt(250, Client.Sleeps[0], 'full jitter, attempt 0: 0.5 * 500');
      CheckEqualInt(500, Client.Sleeps[1], 'full jitter, attempt 1: 0.5 * 1000');
    finally
      Client.Free;
    end;
  finally
    Fake.Free;
  end;
end;

procedure TestWriteWithoutKeyIsNotRetried;
var
  Fake: TFakeTransport;
  Client: TTestClient;
  Sim: TSimulateShipmentEventRequest;
  Failed: Boolean;
begin
  Fake := TFakeTransport.Create;
  try
    Fake.Reply(503, '');
    Fake.Reply(200, '{}');
    Client := NewTestClient(Fake);
    Sim := TSimulateShipmentEventRequest.Create;
    Failed := False;
    try
      try
        Client.ErpSandbox.SimulateShipmentEvent('shp_1', Sim).Free;
      except
        on ETrackberryError do
          Failed := True;
      end;
      Check(Failed, 'the 503 is raised');
      CheckEqualInt(1, Fake.SeenCount, 'sent once: no key, no retry');
    finally
      Sim.Free;
      Client.Free;
    end;
  finally
    Fake.Free;
  end;
end;

procedure TestEveryRetryableStatus;
var
  Statuses: array[0..3] of Integer;
  I: Integer;
  Fake: TFakeTransport;
  Client: TTestClient;
begin
  Statuses[0] := 429;
  Statuses[1] := 502;
  Statuses[2] := 503;
  Statuses[3] := 504;
  for I := 0 to 3 do
  begin
    Fake := TFakeTransport.Create;
    try
      Fake.Reply(Statuses[I], '');
      Fake.Reply(200, OrgJson);
      Client := NewTestClient(Fake);
      try
        Client.Organization.GetOrganization.Free;
        CheckEqualInt(2, Fake.SeenCount, 'GET retried on ' + Int64ToText(Statuses[I]));
      finally
        Client.Free;
      end;
    finally
      Fake.Free;
    end;
  end;
end;

procedure TestNotRetried;
var
  Caught_: TCaught;
begin
  // 500, 400, 404 are final
  Caught_ := GetShipmentError(500, '', False);
  try
    CheckEqualInt(500, Caught_.Status, '500 raised');
    CheckEqualInt(1, Caught_.Requests, 'a 500 is not retried');
  finally
    Caught_.Free;
  end;
end;

procedure TestRetriesExhausted;
var
  Fake: TFakeTransport;
  Client: TTestClient;
  Result_: TCaught;
begin
  Fake := TFakeTransport.Create;
  Result_ := Caught;
  try
    Fake.Reply(503, '{"error":{"type":"api_error","code":"unavailable","message":"Try later","param":null}}');
    Client := NewTestClient(Fake);
    try
      try
        Client.Shipments.GetShipment('shp_1').Free;
      except
        on E: Exception do
          Record_(Result_, E);
      end;
      CheckEqualInt(4, Fake.SeenCount, '1 try + 3 retries');
      CheckEqualInt(3, Client.SleepCount, 'three waits');
      CheckEqualInt(1000, Client.Sleeps[2], 'attempt 2: 0.5 * 2000');
      CheckEqualStr('ETrackberryError', Result_.ClassNameText, 'a 503 is a plain ETrackberryError');
      CheckEqualInt(503, Result_.Status, 'status');
      CheckEqualStr('unavailable', Result_.Code, 'code');
    finally
      Client.Free;
    end;
  finally
    Result_.Free;
    Fake.Free;
  end;
end;

procedure TestMaxRetriesZero;
var
  Fake: TFakeTransport;
  Options: TTrackberryOptions;
  Client: TTestClient;
  Failed: Boolean;
begin
  Fake := TFakeTransport.Create;
  try
    Fake.Reply(503, '');
    Options := TestOptions(Fake);
    Options.MaxRetries := 0;
    Client := TTestClient.CreateWithOptions(Options);
    Options.Free;
    Failed := False;
    try
      try
        Client.Shipments.GetShipment('shp_1').Free;
      except
        on ETrackberryError do
          Failed := True;
      end;
      Check(Failed, 'raised');
      CheckEqualInt(1, Fake.SeenCount, 'no retries');
    finally
      Client.Free;
    end;
  finally
    Fake.Free;
  end;
end;

procedure TestRetryAfterHonored;
var
  Fake: TFakeTransport;
  Client: TTestClient;
begin
  Fake := TFakeTransport.Create;
  try
    Fake.Reply(429, '{"error":{"type":"rate_limit_error","code":"rate_limited","message":"Slow down","param":null}}').Headers.Add('Retry-After', '2');
    Fake.Reply(200, OrgJson);
    Client := NewTestClient(Fake);
    try
      Client.Organization.GetOrganization.Free;
      CheckEqualInt(1, Client.SleepCount, 'one wait');
      CheckEqualInt(2000, Client.Sleeps[0], 'Retry-After seconds, not jitter');
    finally
      Client.Free;
    end;
  finally
    Fake.Free;
  end;
end;

procedure TestRetryAfterTooLongIsRaised;
var
  Fake: TFakeTransport;
  Client: TTestClient;
  Result_: TCaught;
begin
  Fake := TFakeTransport.Create;
  Result_ := Caught;
  try
    Fake.Reply(429, '{"error":{"type":"rate_limit_error","code":"rate_limited","message":"Slow down","param":null}}').Headers.Add('Retry-After', '120');
    Client := NewTestClient(Fake);
    try
      try
        Client.Organization.GetOrganization.Free;
      except
        on E: Exception do
          Record_(Result_, E);
      end;
      CheckEqualInt(1, Fake.SeenCount, 'not waited for');
      CheckEqualInt(0, Client.SleepCount, 'no sleep');
      CheckEqualStr('ETrackberryRateLimitError', Result_.ClassNameText, 'rate limit error');
      CheckEqualInt(120000, Result_.RetryAfterMs, 'RetryAfterMs set');
    finally
      Client.Free;
    end;
  finally
    Result_.Free;
    Fake.Free;
  end;
end;

procedure TestIdempotencyInProgressIsRetried;
var
  Fake: TFakeTransport;
  Client: TTestClient;
begin
  Fake := TFakeTransport.Create;
  try
    Fake.Reply(409, InProgressBody);
    Fake.Reply(200, '{}');
    Client := NewTestClient(Fake);
    try
      Check(RecordExport(Client, nil), 'succeeds on the second try');
      CheckEqualInt(2, Fake.SeenCount, 'retried once');
      CheckEqualStr(Fake.Seen[0].Headers.Value('Idempotency-Key'), Fake.Seen[1].Headers.Value('Idempotency-Key'), 'same key');
    finally
      Client.Free;
    end;
  finally
    Fake.Free;
  end;
end;

procedure TestIdempotencyInProgressExhausted;
var
  Fake: TFakeTransport;
  Client: TTestClient;
  Result_: TCaught;
begin
  Fake := TFakeTransport.Create;
  Result_ := Caught;
  try
    Fake.Reply(409, InProgressBody);
    Client := NewTestClient(Fake);
    try
      try
        RecordExport(Client, nil);
      except
        on E: Exception do
          Record_(Result_, E);
      end;
      CheckEqualInt(4, Fake.SeenCount, 'retried three times');
      CheckEqualStr('ETrackberryIdempotencyError', Result_.ClassNameText, 'an idempotency error in the end');
      CheckEqualStr('idempotency_key_in_progress', Result_.Code, 'code');
    finally
      Client.Free;
    end;
  finally
    Result_.Free;
    Fake.Free;
  end;
end;

procedure TestOther409IsNotRetried;
var
  Fake: TFakeTransport;
  Client: TTestClient;
  Result_: TCaught;
begin
  Fake := TFakeTransport.Create;
  Result_ := Caught;
  try
    Fake.Reply(409, '{"error":{"type":"invalid_request_error","code":"unknown_figures_version","message":"Changed","param":"figures_version"}}');
    Client := NewTestClient(Fake);
    try
      try
        RecordExport(Client, nil);
      except
        on E: Exception do
          Record_(Result_, E);
      end;
      CheckEqualInt(1, Fake.SeenCount, 'not retried');
      CheckEqualStr('ETrackberryInvalidRequestError', Result_.ClassNameText, 'invalid request');
      CheckEqualStr('unknown_figures_version', Result_.Code, 'code');
      CheckEqualStr('figures_version', Result_.Param, 'param');
    finally
      Client.Free;
    end;
  finally
    Result_.Free;
    Fake.Free;
  end;
end;

procedure TestTransportFailureIsRetriedOnGet;
var
  Fake: TFakeTransport;
  Client: TTestClient;
begin
  Fake := TFakeTransport.Create;
  try
    Fake.Fail;
    Fake.Fail;
    Fake.Reply(200, OrgJson);
    Client := NewTestClient(Fake);
    try
      Client.Organization.GetOrganization.Free;
      CheckEqualInt(3, Fake.SeenCount, 'two failures retried');
    finally
      Client.Free;
    end;
  finally
    Fake.Free;
  end;
end;

procedure TestTransportFailureWithoutKeyIsRaised;
var
  Fake: TFakeTransport;
  Client: TTestClient;
  Sim: TSimulateShipmentEventRequest;
  Failed: Boolean;
begin
  Fake := TFakeTransport.Create;
  try
    Fake.Fail;
    Fake.Reply(200, '{}');
    Client := NewTestClient(Fake);
    Sim := TSimulateShipmentEventRequest.Create;
    Failed := False;
    try
      try
        Client.ErpSandbox.SimulateShipmentEvent('shp_1', Sim).Free;
      except
        on EHttpTransportError do
          Failed := True;
      end;
      Check(Failed, 'the transport error surfaces');
      CheckEqualInt(1, Fake.SeenCount, 'not retried without a key');
    finally
      Sim.Free;
      Client.Free;
    end;
  finally
    Fake.Free;
  end;
end;

{ ---- errors ---- }

procedure TestErrorMapping;
var
  C: TCaught;
begin
  C := GetShipmentError(401, '{"error":{"type":"authentication_error","code":"invalid_token","message":"Bad token","param":null}}', True);
  try
    CheckEqualStr('ETrackberryAuthenticationError', C.ClassNameText, '401');
    CheckEqualInt(401, C.Status, '401 status');
    CheckEqualStr('authentication_error', C.ErrorType, 'type');
    CheckEqualStr('invalid_token', C.Code, 'code');
    CheckEqualStr('Bad token', C.ErrorMessage, 'message');
    CheckEqualStr('', C.Param, 'null param is empty');
    CheckEqualStr('req_abc', C.RequestId, 'request id from X-Request-Id');
    CheckEqualStr('yes', C.Custom, 'headers kept');
    CheckEqualStr('https://example.test/obj', C.Location, 'location');
    Check(Pos('invalid_token', C.ResponseBody) > 0, 'body kept');
    CheckEqualInt(-1, C.RetryAfterMs, 'no Retry-After');
  finally
    C.Free;
  end;

  C := GetShipmentError(403, '{"error":{"type":"permission_error","code":"insufficient_scope","message":"Read token","param":null}}', False);
  try
    CheckEqualStr('ETrackberryPermissionError', C.ClassNameText, '403');
    CheckEqualStr('insufficient_scope', C.Code, '403 code');
  finally
    C.Free;
  end;

  C := GetShipmentError(404, NotFoundBody, False);
  try
    CheckEqualStr('ETrackberryNotFoundError', C.ClassNameText, '404');
    CheckEqualStr('resource_missing', C.Code, '404 code');
    CheckEqualStr('No such shipment', C.ErrorMessage, '404 message');
  finally
    C.Free;
  end;

  C := GetShipmentError(400, '{"error":{"type":"invalid_request_error","code":"parameter_invalid","message":"Bad limit","param":"limit"}}', False);
  try
    CheckEqualStr('ETrackberryInvalidRequestError', C.ClassNameText, '400');
    CheckEqualStr('limit', C.Param, 'param names the culprit');
  finally
    C.Free;
  end;

  C := GetShipmentError(400, '{"error":{"type":"invalid_request_error","code":"idempotency_key_reused","message":"Reused","param":"Idempotency-Key"}}', False);
  try
    CheckEqualStr('ETrackberryIdempotencyError', C.ClassNameText, 'idempotency_key_reused');
  finally
    C.Free;
  end;

  C := GetShipmentError(409, '{"error":{"type":"invalid_request_error","code":"idempotency_response_too_large","message":"Too large","param":null}}', True);
  try
    CheckEqualStr('ETrackberryIdempotencyError', C.ClassNameText, 'idempotency_response_too_large');
    CheckEqualStr('https://example.test/obj', C.Location, 'Location with idempotency_response_too_large');
  finally
    C.Free;
  end;

  C := GetShipmentError(422, '{"error":{"type":"invalid_request_error","code":"unprocessable","message":"No","param":null}}', False);
  try
    CheckEqualStr('ETrackberryInvalidRequestError', C.ClassNameText, '422');
  finally
    C.Free;
  end;
end;

procedure TestRateLimitError;
var
  Fake: TFakeTransport;
  Options: TTrackberryOptions;
  Client: TTestClient;
  Result_: TCaught;
begin
  Fake := TFakeTransport.Create;
  Result_ := Caught;
  try
    Fake.Reply(429, '{"error":{"type":"rate_limit_error","code":"rate_limited","message":"Slow down","param":null}}').Headers.Add('Retry-After', '7');
    Options := TestOptions(Fake);
    Options.MaxRetries := 0;
    Client := TTestClient.CreateWithOptions(Options);
    Options.Free;
    try
      try
        Client.Organization.GetOrganization.Free;
      except
        on E: Exception do
          Record_(Result_, E);
      end;
      CheckEqualStr('ETrackberryRateLimitError', Result_.ClassNameText, '429');
      CheckEqualInt(7000, Result_.RetryAfterMs, 'RetryAfterMs');
    finally
      Client.Free;
    end;
  finally
    Result_.Free;
    Fake.Free;
  end;
end;

procedure TestErrorsWithoutTheApiBody;
var
  C: TCaught;
begin
  // a proxy's HTML page: the status decides
  C := GetShipmentError(404, '<html>nope</html>', False);
  try
    CheckEqualStr('ETrackberryNotFoundError', C.ClassNameText, 'proxy 404 by status');
    CheckEqualStr('', C.ErrorType, 'no type');
    CheckEqualStr('', C.Code, 'no code');
    CheckEqualStr('The API answered 404', C.ErrorMessage, 'default message');
    CheckEqualStr('<html>nope</html>', C.ResponseBody, 'raw body kept');
  finally
    C.Free;
  end;

  C := GetShipmentError(401, '', False);
  try
    CheckEqualStr('ETrackberryAuthenticationError', C.ClassNameText, 'empty 401');
  finally
    C.Free;
  end;

  C := GetShipmentError(403, 'Forbidden', False);
  try
    CheckEqualStr('ETrackberryPermissionError', C.ClassNameText, 'proxy 403');
  finally
    C.Free;
  end;

  C := GetShipmentError(400, '{"unexpected":true}', False);
  try
    CheckEqualStr('ETrackberryInvalidRequestError', C.ClassNameText, 'JSON without error member, 400');
    CheckEqualStr('', C.Code, 'no code');
  finally
    C.Free;
  end;

  // error members of the wrong kind are ignored, not fatal
  C := GetShipmentError(404, '{"error":{"type":5,"code":["x"],"message":null,"param":{}}}', False);
  try
    CheckEqualStr('ETrackberryNotFoundError', C.ClassNameText, 'wrong member kinds');
    CheckEqualStr('The API answered 404', C.ErrorMessage, 'message falls back');
  finally
    C.Free;
  end;

  C := GetShipmentError(500, '{"error":"just text"}', False);
  try
    CheckEqualStr('ETrackberryError', C.ClassNameText, 'error as a string, 500');
  finally
    C.Free;
  end;

  C := GetShipmentError(302, '', False);
  try
    CheckEqualStr('ETrackberryError', C.ClassNameText, 'a redirect is a plain error');
  finally
    C.Free;
  end;
end;

procedure TestErrorKeepsUnicodeMessage;
var
  C: TCaught;
begin
  C := GetShipmentError(404, '{"error":{"type":"not_found_error","code":"x","message":"Envio ' + #$00E1 + ' ' + #$4E2D + '","param":null}}', False);
  try
    CheckEqualStr('Envio ' + #$00E1 + ' ' + #$4E2D, C.ErrorMessage, 'ErrorMessage keeps non-ANSI text');
  finally
    C.Free;
  end;
end;

{ ---- token and options ---- }

function ClientFails(Options: TTrackberryOptions): Boolean;
var
  Client: TTestClient;
begin
  Result := False;
  try
    Client := TTestClient.CreateWithOptions(Options);
    Client.Free;
  except
    on EArgumentException do
      Result := True;
  end;
end;

procedure TestTokenResolution;
begin
  CheckEqualStr('tb_a', ResolveApiToken('tb_a', 'tb_env'), 'given wins');
  CheckEqualStr('tb_env', ResolveApiToken('', 'tb_env'), 'environment');
  CheckEqualStr('tb_a', ResolveApiToken('  tb_a' + #13#10, ''), 'given token trimmed');
  CheckEqualStr('tb_env', ResolveApiToken('', 'tb_env'#10), 'environment token trimmed');
  CheckEqualStr('tb_env', ResolveApiToken('   ', 'tb_env'), 'blank given falls to the environment');
end;

procedure TestTokenRejected;
var
  Fake: TFakeTransport;
  Options: TTrackberryOptions;
  Samples: array[0..4] of string;
  I: Integer;
  Msg: string;
begin
  Samples[0] := 'tb_a b';
  Samples[1] := 'tb_a' + #9 + 'b';
  Samples[2] := 'tb_a' + #0 + 'b';
  Samples[3] := 'tb_a' + #13#10 + 'X-Evil: 1';
  Samples[4] := 'tb_a' + #$00A0 + 'b';
  Fake := TFakeTransport.Create;
  try
    for I := 0 to 4 do
    begin
      Options := TestOptions(Fake);
      try
        Options.ApiToken := Samples[I];
        Check(ClientFails(Options), 'token with whitespace or control characters rejected, sample ' + Int64ToText(I));
      finally
        Options.Free;
      end;
    end;
    // the message never echoes the token
    Options := TestOptions(Fake);
    try
      Options.ApiToken := 'tb_secret value';
      try
        TTestClient.CreateWithOptions(Options).Free;
        Msg := '';
      except
        on E: EArgumentException do
          Msg := ErrorMessage(E);
      end;
      Check(Msg <> '', 'raised');
      Check(Pos('secret', Msg) = 0, 'the message does not contain the token');
    finally
      Options.Free;
    end;
  finally
    Fake.Free;
  end;
end;

procedure TestTokenMissing;
var
  Fake: TFakeTransport;
  Options: TTrackberryOptions;
begin
  if Trim(GetEnvironmentVariable(TrackberryTokenEnvironmentVariable)) <> '' then
  begin
    Skip('TRACKBERRY_API_TOKEN is set (scripts/test.sh runs this test without it)');
    Exit;
  end;
  Fake := TFakeTransport.Create;
  Options := TestOptions(Fake);
  try
    Options.ApiToken := '';
    Check(ClientFails(Options), 'no token and no environment variable: EArgumentException');
  finally
    Options.Free;
    Fake.Free;
  end;
end;

procedure TestTokenFromEnvironment;
var
  Fake: TFakeTransport;
  Options: TTrackberryOptions;
  Client: TTestClient;
  FromEnv: string;
begin
  FromEnv := Trim(GetEnvironmentVariable(TrackberryTokenEnvironmentVariable));
  if FromEnv = '' then
  begin
    Skip('TRACKBERRY_API_TOKEN is not set (scripts/test.sh runs this test with it)');
    Exit;
  end;
  Fake := TFakeTransport.Create;
  try
    Fake.Reply(200, OrgJson);
    Options := TestOptions(Fake);
    Options.ApiToken := '';
    Client := TTestClient.CreateWithOptions(Options);
    Options.Free;
    try
      Client.Organization.GetOrganization.Free;
      CheckEqualStr('Bearer ' + FromEnv, Fake.Seen[0].Headers.Value('Authorization'), 'token read from the environment');
    finally
      Client.Free;
    end;
  finally
    Fake.Free;
  end;
end;

procedure TestEmptyIdempotencyKeyIsRejected;
var
  Fake: TFakeTransport;
  Client: TTestClient;
  Track: TTrackShipmentRequest;
  Params: TRecordErpExportParams;
  Raised1, Raised2: Boolean;
begin
  Fake := TFakeTransport.Create;
  Client := NewTestClient(Fake);
  Track := TTrackShipmentRequest.Create;
  Params := TRecordErpExportParams.Create;
  Raised1 := False;
  Raised2 := False;
  try
    Fake.Reply(200, '{}');
    try
      Client.Shipments.TrackShipment('', Track).Free;
    except
      on EArgumentException do
        Raised1 := True;
    end;
    Params.IdempotencyKey := '';
    try
      RecordExport(Client, Params);
    except
      on EArgumentException do
        Raised2 := True;
    end;
    Check(Raised1, 'TrackShipment with an empty key raises');
    Check(Raised2, 'an empty key in Params raises');
    CheckEqualInt(0, Fake.SeenCount, 'nothing was sent');
  finally
    Params.Free;
    Track.Free;
    Client.Free;
    Fake.Free;
  end;
end;

procedure TestApiVersionValidation;
var
  Fake: TFakeTransport;
  Options: TTrackberryOptions;
begin
  Fake := TFakeTransport.Create;
  Options := TestOptions(Fake);
  try
    Options.ApiVersion := '2026-10-01' + #13#10 + 'X-Evil: 1';
    Check(ClientFails(Options), 'CR/LF in ApiVersion');
    Options.ApiVersion := '2026-' + #7 + '10-01';
    Check(ClientFails(Options), 'control character in ApiVersion');
  finally
    Options.Free;
    Fake.Free;
  end;
end;

procedure TestTokenTrimmedOnTheWire;
var
  Fake: TFakeTransport;
  Options: TTrackberryOptions;
  Client: TTestClient;
begin
  Fake := TFakeTransport.Create;
  try
    Fake.Reply(200, OrgJson);
    Options := TestOptions(Fake);
    Options.ApiToken := TestToken + #10;
    Client := TTestClient.CreateWithOptions(Options);
    Options.Free;
    try
      Client.Organization.GetOrganization.Free;
      CheckEqualStr('Bearer ' + TestToken, Fake.Seen[0].Headers.Value('Authorization'), 'trailing newline trimmed');
    finally
      Client.Free;
    end;
  finally
    Fake.Free;
  end;
end;

procedure TestTokenNotInClientOptions;
var
  Fake: TFakeTransport;
  Client: TTestClient;
begin
  Fake := TFakeTransport.Create;
  try
    Client := NewTestClient(Fake);
    try
      // the public Options is the runtime's TApiClientOptions: URL, retries, timeout, user agent
      CheckEqualStr(TestBaseUrl, Client.Options.BaseUrl, 'base url');
      Check(Pos(TestToken, Client.Options.UserAgent) = 0, 'token not in the user agent');
      CheckEqualStr(TrackberryUserAgent, Client.Options.UserAgent, 'user agent option');
      CheckEqualInt(3, Client.Options.MaxRetries, 'default retries');
      CheckEqualInt(30000, Client.Options.MaxRetryDelayMs, 'default max delay');
      CheckEqualInt(100000, Client.Options.TimeoutMs, 'default timeout');
    finally
      Client.Free;
    end;
  finally
    Fake.Free;
  end;
end;

procedure TestOptionValidation;
var
  Fake: TFakeTransport;
  Options: TTrackberryOptions;
begin
  Fake := TFakeTransport.Create;
  try
    Options := TestOptions(Fake);
    try
      Options.BaseUrl := 'ftp://example.test';
      Check(ClientFails(Options), 'ftp base url');
      Options.BaseUrl := 'trackberry.com/api/v1';
      Check(ClientFails(Options), 'relative base url');
      Options.BaseUrl := '';
      Check(ClientFails(Options), 'empty base url');
      Options.BaseUrl := TestBaseUrl;
      Options.MaxRetries := -1;
      Check(ClientFails(Options), 'negative retries');
      Options.MaxRetries := 3;
      Options.MaxRetryDelayMs := -1;
      Check(ClientFails(Options), 'negative max delay');
      Options.MaxRetryDelayMs := 30000;
      Options.TimeoutMs := 0;
      Check(ClientFails(Options), 'zero timeout');
    finally
      Options.Free;
    end;
    CheckEqualStr(TrackberryDefaultBaseUrl, 'https://trackberry.com/api/v1', 'default base url');
  finally
    Fake.Free;
  end;
end;

procedure TestDefaultTransportIsOwned;
var
  Options: TTrackberryOptions;
  Client: TTrackberryClient;
begin
  // no Transport given: the client makes the default one and frees it (heaptrc checks)
  Options := TTrackberryOptions.Create;
  try
    Options.ApiToken := TestToken;
    Client := TTrackberryClient.CreateWithOptions(Options);
    Client.Free;
    CheckEqualStr('https://trackberry.com/api/v1', Options.BaseUrl, 'default base url in options');
    CheckEqualStr(TrackberryApiVersion, Options.ApiVersion, 'default api version in options');
    CheckEqualInt(3, Options.MaxRetries, 'default max retries');
  finally
    Options.Free;
  end;
  Client := TTrackberryClient.Create(TestToken);
  Client.Free;
end;

{ ---- sandbox ---- }

procedure TestIsSandboxCaches;
var
  Fake: TFakeTransport;
  Client: TTestClient;
begin
  Fake := TFakeTransport.Create;
  try
    Fake.Reply(200, SandboxOrgJson);
    Client := NewTestClient(Fake);
    try
      Check(Client.IsSandbox, 'sandbox organization');
      Check(Client.IsSandbox, 'still sandbox');
      CheckEqualInt(1, Fake.SeenCount, 'get_organization asked once');
      CheckEqualStr('/organization', Fake.Seen[0].Path, 'path');
    finally
      Client.Free;
    end;
  finally
    Fake.Free;
  end;

  Fake := TFakeTransport.Create;
  try
    Fake.Reply(200, OrgJson);
    Client := NewTestClient(Fake);
    try
      Check(not Client.IsSandbox, 'live organization');
      Check(not Client.IsSandbox, 'still live');
      CheckEqualInt(1, Fake.SeenCount, 'live is cached too');
    finally
      Client.Free;
    end;
  finally
    Fake.Free;
  end;
end;

procedure TestIsSandboxErrorIsNotCached;
var
  Fake: TFakeTransport;
  Options: TTrackberryOptions;
  Client: TTestClient;
  Failed: Boolean;
begin
  Fake := TFakeTransport.Create;
  try
    Fake.Reply(401, '');
    Fake.Reply(200, SandboxOrgJson);
    Options := TestOptions(Fake);
    Options.MaxRetries := 0;
    Client := TTestClient.CreateWithOptions(Options);
    Options.Free;
    Failed := False;
    try
      try
        Client.IsSandbox;
      except
        on ETrackberryAuthenticationError do
          Failed := True;
      end;
      Check(Failed, 'error surfaces');
      Check(Client.IsSandbox, 'asked again after a failure');
    finally
      Client.Free;
    end;
  finally
    Fake.Free;
  end;
end;

{ ---- generated calls ---- }

procedure TestListQuery;
var
  Fake: TFakeTransport;
  Client: TTestClient;
  Params: TListShipmentsParams;
  Statuses: TArray<string>;
  Page: TListShipmentsResponse;
begin
  Fake := TFakeTransport.Create;
  try
    Fake.Reply(200, '{"object":"list","data":[{"object":"shipment","id":"shp_9"}],"has_more":false}');
    Client := NewTestClient(Fake);
    Params := TListShipmentsParams.Create;
    try
      Statuses := nil;
      SetLength(Statuses, 2);
      Statuses[0] := 'ready';
      Statuses[1] := 'changed_since_export';
      Params.ErpStatus := Statuses;
      Params.UpdatedAfter := '2026-12-01T00:00:00Z';
      Params.Limit := 100;
      Page := Client.Shipments.ListShipments(Params);
      try
        CheckEqualInt(1, Page.Data.Count, 'one shipment');
        CheckEqualStr('shp_9', Page.Data[0].Id, 'id');
        Check(not Page.HasMore, 'no more');
      finally
        Page.Free;
      end;
      CheckEqualStr('/shipments?updated_after=2026-12-01T00%3A00%3A00Z&erp_status=ready%2Cchanged_since_export&limit=100',
        Fake.Seen[0].Path, 'query string');
    finally
      Params.Free;
      Client.Free;
    end;
  finally
    Fake.Free;
  end;
end;

procedure TestTypedShipment;
var
  Fake: TFakeTransport;
  Client: TTestClient;
  Params: TListShipmentsParams;
  Page: TListShipmentsResponse;
  Shipment: TShipment;
begin
  Fake := TFakeTransport.Create;
  try
    Fake.Reply(200, '{"object":"list","data":[' +
      '{"object":"shipment","id":"shp_1","reference":"R-1","status":"in_transit",' +
      '"eta":"2026-12-20T10:30:00Z"},' +
      '{"object":"shipment","id":"shp_2","status":"teleporting","eta":"someday"}],' +
      '"has_more":false}');
    Client := NewTestClient(Fake);
    Params := TListShipmentsParams.Create;
    try
      // an enum parameter is written as its text, and left out when unknown
      Params.Archived := lsaAny;
      Page := Client.Shipments.ListShipments(Params);
      try
        CheckEqualInt(2, Page.Data.Count, 'two shipments');
        Shipment := Page.Data[0];
        Check(Shipment.Status = ssInTransit, 'enum status');
        CheckEqualStr('in_transit', Shipment.StatusText, 'enum text');
        Check(Shipment.EtaIsValid, 'eta is a valid date');
        CheckEqualStr('2026-12-20T10:30:00Z', FormatIso8601(Shipment.Eta), 'eta as TDateTime (UTC)');
        // values the SDK does not know: the unknown member, the text kept, the date invalid
        Shipment := Page.Data[1];
        Check(Shipment.Status = ssUnknown, 'unlisted status reads as unknown');
        CheckEqualStr('teleporting', Shipment.StatusText, 'unlisted status text kept');
        Check(not Shipment.EtaIsValid, 'bad date is not valid');
        CheckEqualStr('someday', Shipment.EtaText, 'bad date text kept');
        Check(Page.Data.OwnsObjects, 'the list owns its shipments');
        // setting the typed value updates the text the API gets
        Shipment.Status := ssArrived;
        CheckEqualStr('arrived', Shipment.StatusText, 'enum setter writes the text');
        Shipment.Eta := EncodeDate(2026, 12, 24) + EncodeTime(8, 0, 0, 0);
        CheckEqualStr('2026-12-24T08:00:00Z', Shipment.EtaText, 'date setter writes the text');
        Check(Shipment.EtaIsValid, 'a date set in code is valid');
      finally
        Page.Free;
      end;
      CheckEqualStr('/shipments?archived=any', Fake.Seen[0].Path, 'enum query value');
      // the unknown member is left out of the query
      Fake.Reply(200, '{"object":"list","data":[],"has_more":false}');
      Params.Archived := lsaUnknown;
      Client.Shipments.ListShipments(Params).Free;
      CheckEqualStr('/shipments', Fake.Seen[1].Path, 'unknown enum is omitted');
    finally
      Params.Free;
      Client.Free;
    end;
  finally
    Fake.Free;
  end;
end;

procedure TestTransportNotOwnedWhenGiven;
var
  Fake: TFakeTransport;
  Client: TTestClient;
begin
  Fake := TFakeTransport.Create;
  try
    Client := NewTestClient(Fake);
    Client.Free;
    // the fake is still alive (the client did not free it); freeing it below would crash otherwise
    CheckEqualInt(0, Fake.SeenCount, 'untouched');
  finally
    Fake.Free;
  end;
end;

procedure RunClientTests;
begin
  RunTest('client: GET headers', TestGetHeaders);
  RunTest('client: ApiVersion options and per-call override', TestVersionOptions);
  RunTest('client: base URL with a path', TestBaseUrlWithPath);
  RunTest('client: automatic Idempotency-Key on writes', TestAutomaticIdempotencyKey);
  RunTest('client: the caller Idempotency-Key is kept', TestOwnIdempotencyKey);
  RunTest('client: track/simulate get no automatic key', TestOwnKeyOperationsGetNoAutomaticKey);
  RunTest('client: key classification table', TestKeyClassification);
  RunTest('client: file download Accept', TestFileDownloadAccept);
  RunTest('retry: same key and body across retries, jittered waits', TestKeyKeptAcrossRetries);
  RunTest('retry: a write without a key is sent once', TestWriteWithoutKeyIsNotRetried);
  RunTest('retry: 429/502/503/504 on a GET', TestEveryRetryableStatus);
  RunTest('retry: a 500 is final', TestNotRetried);
  RunTest('retry: exhausted retries raise the error', TestRetriesExhausted);
  RunTest('retry: MaxRetries 0', TestMaxRetriesZero);
  RunTest('retry: Retry-After is honored', TestRetryAfterHonored);
  RunTest('retry: Retry-After beyond MaxRetryDelayMs is raised', TestRetryAfterTooLongIsRaised);
  RunTest('retry: 409 idempotency_key_in_progress is retried', TestIdempotencyInProgressIsRetried);
  RunTest('retry: 409 idempotency_key_in_progress exhausted', TestIdempotencyInProgressExhausted);
  RunTest('retry: another 409 is final', TestOther409IsNotRetried);
  RunTest('retry: transport failure retried on a GET', TestTransportFailureIsRetriedOnGet);
  RunTest('retry: transport failure without a key is raised', TestTransportFailureWithoutKeyIsRaised);
  RunTest('errors: status and code mapping', TestErrorMapping);
  RunTest('errors: rate limit with Retry-After', TestRateLimitError);
  RunTest('errors: bodies that are not the API error body', TestErrorsWithoutTheApiBody);
  RunTest('errors: ErrorMessage keeps non-ANSI text', TestErrorKeepsUnicodeMessage);
  RunTest('token: resolution and trimming', TestTokenResolution);
  RunTest('token: whitespace and control characters rejected', TestTokenRejected);
  RunTest('token: missing', TestTokenMissing);
  RunTest('token: from the environment', TestTokenFromEnvironment);
  RunTest('errors: an empty Idempotency-Key is rejected', TestEmptyIdempotencyKeyIsRejected);
  RunTest('options: ApiVersion validation', TestApiVersionValidation);
  RunTest('token: trimmed on the wire', TestTokenTrimmedOnTheWire);
  RunTest('token: not in the public options', TestTokenNotInClientOptions);
  RunTest('options: validation', TestOptionValidation);
  RunTest('options: default transport is owned', TestDefaultTransportIsOwned);
  RunTest('options: a given transport is not owned', TestTransportNotOwnedWhenGiven);
  RunTest('sandbox: IsSandbox is asked once', TestIsSandboxCaches);
  RunTest('sandbox: a failure is not cached', TestIsSandboxErrorIsNotCached);
  RunTest('generated: list query string', TestListQuery);
  RunTest('generated: enums, dates and owned lists', TestTypedShipment);
end;

end.
