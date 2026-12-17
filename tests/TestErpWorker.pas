{$IFDEF FPC}{$MODE DELPHIUNICODE}{$H+}{$ENDIF}
unit TestErpWorker;

{ The reference ERP worker (examples/ErpWorker) against a fake transport: the work poll with
  every outcome (import, pending export after a crash, change after import, validation errors,
  not ready, the overlap and the cursor), the dates poll and the errors. The demo ERP and the
  state file live in a temporary folder. The fake replays its answers in order, so every test
  scripts the requests in the order the worker makes them. No network. }

interface

procedure RunErpWorkerTests;

implementation

uses
  {$IFDEF FPC}SysUtils, Generics.Collections{$ELSE}System.SysUtils, System.IOUtils, System.Generics.Collections{$ENDIF},
  Trackberry.Runtime.Json, Trackberry.Runtime.Types, Trackberry.Models, Trackberry.Client,
  ErpWorker.Files, ErpWorker.Erp, ErpWorker.DemoErp, ErpWorker.State, ErpWorker.Sync, TestHarness, TestSupport;

const
  NotReadyBody = '{"error":{"type":"invalid_request_error","code":"erp_not_ready","message":"Needs review","param":null}}';
  UnknownVersionBody = '{"error":{"type":"invalid_request_error","code":"unknown_figures_version","message":"Unknown version","param":"figures_version"}}';
  InvalidLineBody = '{"error":{"type":"invalid_request_error","code":"invalid_packing_line","message":"Not a line","param":"errors[0].packing_line_id"}}';
  UnauthorizedBody = '{"error":{"type":"authentication_error","code":"invalid_token","message":"Bad token","param":null}}';
  ServerErrorBody = '{"error":{"type":"api_error","code":"unavailable","message":"Down","param":null}}';
  RateLimitBody = '{"error":{"type":"rate_limit_error","code":"rate_limited","message":"Slow down","param":null}}';
  ForbiddenBody = '{"error":{"type":"permission_error","code":"insufficient_scope","message":"Read token","param":null}}';
  ReportBody = '{"object":"erp_import_report","id":"eir_1","shipment_id":"shp_1"}';

var
  GFolders: Integer;

type
  { Collects the log instead of printing it. }
  TQuietWorker = class(TErpWorker)
  protected
    procedure Log(const Msg: string); override;
  public
    Messages: string;
  end;

  TTestClock = class(TClock)
  public
    Value: TDateTime;
    function Now: TDateTime; override;
  end;

  { A demo ERP that fails on demand, the way an integrator's database can. }
  TFailingErp = class(TDemoErp)
  public
    { How many of the next CreateRecord calls raise before writing anything. }
    FailCreate: Integer;
    FailMark: Boolean;
    FailDates: Boolean;
    { When set, Validate answers this many errors, each with a 600 character text. }
    ManyErrors: Integer;
    { When set, every Find moves this clock on by a minute: time passes during a pass. }
    Clock: TTestClock;
    function Find(const ShipmentId: string): TErpRecord; override;
    function Validate(Shipment: TShipment; Consignment: TErpConsignment): TObjectList<TErpError>; override;
    function CreateRecord(Shipment: TShipment; Consignment: TErpConsignment): TErpRecord; override;
    function UpdateDates(ARecord: TErpRecord; Shipment: TShipment): Boolean; override;
    procedure MarkRecorded(ARecord: TErpRecord); override;
  end;

  { A fake transport, a client on it, the demo ERP, the state and the worker. }
  TRig = class
  public
    Folder: string;
    Fake: TFakeTransport;
    Client: TTestClient;
    Erp: TFailingErp;
    State: TWorkerState;
    Clock: TTestClock;
    Worker: TQuietWorker;
    constructor Create;
    destructor Destroy; override;
    function ErpFile: string;
    function StateFile: string;
    { Starts the demo ERP and the state again from their files, as a new run would. }
    procedure Restart;
    procedure Advance(Minutes: Integer);
  end;

procedure TQuietWorker.Log(const Msg: string);
begin
  Messages := Messages + Msg + #10;
end;

function TFailingErp.Find(const ShipmentId: string): TErpRecord;
begin
  if Clock <> nil then
    Clock.Value := Clock.Value + 1 / (24 * 60);
  Result := inherited Find(ShipmentId);
end;

function TFailingErp.Validate(Shipment: TShipment; Consignment: TErpConsignment): TObjectList<TErpError>;
var
  I: Integer;
  Error: TErpError;
  Text: string;
begin
  if ManyErrors = 0 then
  begin
    Result := inherited Validate(Shipment, Consignment);
    Exit;
  end;
  Text := '';
  for I := 1 to 600 do
    Text := Text + 'x';
  Result := TObjectList<TErpError>.Create(True);
  for I := 1 to ManyErrors do
  begin
    Error := TErpError.Create(eiecOther, Text);
    Result.Add(Error);
  end;
end;

function TFailingErp.CreateRecord(Shipment: TShipment; Consignment: TErpConsignment): TErpRecord;
begin
  if FailCreate > 0 then
  begin
    Dec(FailCreate);
    raise Exception.Create(ErrorText('disk full'));
  end;
  Result := inherited CreateRecord(Shipment, Consignment);
end;

function TFailingErp.UpdateDates(ARecord: TErpRecord; Shipment: TShipment): Boolean;
begin
  if FailDates then
    raise Exception.Create(ErrorText('database is locked'));
  Result := inherited UpdateDates(ARecord, Shipment);
end;

procedure TFailingErp.MarkRecorded(ARecord: TErpRecord);
begin
  if FailMark then
    raise Exception.Create(ErrorText('process killed'));
  inherited MarkRecorded(ARecord);
end;

function TTestClock.Now: TDateTime;
begin
  Result := Value;
end;

function StartTime: TDateTime;
begin
  Result := EncodeDate(2026, 12, 1) + EncodeTime(10, 0, 0, 0);
end;

constructor TRig.Create;
var
  Base: string;
begin
  inherited Create;
  Inc(GFolders);
  {$IFDEF FPC}
  Base := UnicodeString(GetTempDir(True));
  {$ELSE}
  Base := TPath.GetTempPath;
  {$ENDIF}
  Folder := IncludeTrailingPathDelimiter(Base) + 'erpworker-test-' +
    Int64ToText(Round(Frac(Now) * 86400000)) + '-' + Int64ToText(GFolders);
  ForceDirectories(Folder);
  Fake := TFakeTransport.Create;
  Client := NewTestClient(Fake);
  Clock := TTestClock.Create;
  Clock.Value := StartTime;
  Erp := TFailingErp.Create(ErpFile);
  State := TWorkerState.Create(StateFile);
  Worker := TQuietWorker.Create(Client, Erp, State, Clock);
end;

destructor TRig.Destroy;
begin
  Worker.Free;
  State.Free;
  Erp.Free;
  Clock.Free;
  Client.Free;
  Fake.Free;
  DeleteFile(ErpFile);
  DeleteFile(ErpFile + '.tmp');
  DeleteFile(StateFile);
  DeleteFile(StateFile + '.tmp');
  RemoveDir(Folder);
  inherited Destroy;
end;

function TRig.ErpFile: string;
begin
  Result := IncludeTrailingPathDelimiter(Folder) + 'erp.json';
end;

function TRig.StateFile: string;
begin
  Result := IncludeTrailingPathDelimiter(Folder) + 'state.json';
end;

procedure TRig.Restart;
begin
  Worker.Free;
  State.Free;
  Erp.Free;
  Erp := TFailingErp.Create(ErpFile);
  State := TWorkerState.Create(StateFile);
  Worker := TQuietWorker.Create(Client, Erp, State, Clock);
end;

procedure TRig.Advance(Minutes: Integer);
begin
  Clock.Value := Clock.Value + Minutes / (24 * 60);
end;

{ ---- JSON the API would send ---- }

function ShipmentJson(const Id, UpdatedAt, Eta: string): string;
begin
  Result := '{"object":"shipment","id":"' + Id + '","updated_at":"' + UpdatedAt + '",' +
    '"etd":"2026-12-01T10:00:00Z","effective_eta":"' + Eta + '",' +
    '"origin":{"code":"ESVLC","timezone":"+01:00"},' +
    '"destination":{"code":"NLRTM","timezone":"+01:00"}}';
end;

function Shipment1(const UpdatedAt: string): string;
begin
  Result := ShipmentJson('shp_1', UpdatedAt, '2026-12-20T10:00:00Z');
end;

function PageJson(const Items: string; HasMore: Boolean): string;
begin
  if HasMore then
    Result := '{"object":"list","data":[' + Items + '],"has_more":true}'
  else
    Result := '{"object":"list","data":[' + Items + '],"has_more":false}';
end;

function LineJson(const Id, Article, Sub: string; Boxes: Integer): string;
  function Code(const Value: string): string;
  begin
    if Value = '' then
      Result := 'null'
    else
      Result := '"' + Value + '"';
  end;
begin
  Result := '{"object":"erp_consignment_line","packing_line_id":"' + Id + '","article_code":' +
    Code(Article) + ',"sub_article_code":' + Code(Sub) + ',"box_count":' + Int64ToText(Boxes) + '}';
end;

function ConsignmentJson(const Id, Status, Version, SupplierCode, Lines: string): string;
var
  Supplier: string;
begin
  if SupplierCode = '' then
    Supplier := '{"id":"cmp_1","name":"Example Fruit","erp_code":null}'
  else
    Supplier := '{"id":"cmp_1","name":"Example Fruit","erp_code":"' + SupplierCode + '"}';
  Result := '{"object":"erp_consignment","shipment_id":"' + Id + '","review_status":"' + Status +
    '","figures_version":"' + Version + '","supplier":' + Supplier +
    ',"grouping":"pallet_lines","lines":[' + Lines + ']}';
end;

function GoodLines: string;
begin
  Result := LineJson('pl_1', 'A1', 'S1', 10) + ',' + LineJson('pl_2', 'A2', 'S2', 5);
end;

function ExportJson(const Status: string): string;
begin
  Result := '{"object":"erp_export","shipment_id":"shp_1","erp_reference":"DEMO-0001",' +
    '"exported_at":"2026-12-01T10:01:00Z","review_status":"' + Status + '"}';
end;

{ ---- helpers ---- }

function Contains(const Text, Part: string): Boolean;
begin
  Result := Pos(Part, Text) > 0;
end;

function CountOf(const Text, Part: string): Integer;
var
  I: Integer;
begin
  Result := 0;
  for I := 1 to Length(Text) - Length(Part) + 1 do
    if Copy(Text, I, Length(Part)) = Part then
      Inc(Result);
end;

function ExportCount(Rig: TRig): Integer;
var
  I: Integer;
begin
  Result := 0;
  for I := 0 to Rig.Fake.SeenCount - 1 do
    if (Rig.Fake.Seen[I].Method = 'POST') and Contains(Rig.Fake.Seen[I].Path, '/erp_export') then
      Inc(Result);
end;

function ConsignmentReads(Rig: TRig): Integer;
var
  I: Integer;
begin
  Result := 0;
  for I := 0 to Rig.Fake.SeenCount - 1 do
    if Contains(Rig.Fake.Seen[I].Path, '/erp_consignment') then
      Inc(Result);
end;

{ Writes a record into the demo ERP the way an earlier run would have. }
procedure Seed(Rig: TRig; const ShipmentSource, ConsignmentSource: string; Recorded: Boolean);
var
  ShipmentNode, ConsignmentNode: TJsonNode;
  S: TShipment;
  C: TErpConsignment;
  R: TErpRecord;
begin
  ShipmentNode := TJsonNode.Parse(ShipmentSource);
  ConsignmentNode := TJsonNode.Parse(ConsignmentSource);
  S := TShipment.FromJson(ShipmentNode);
  C := TErpConsignment.FromJson(ConsignmentNode);
  try
    R := Rig.Erp.CreateRecord(S, C);
    try
      if Recorded then
        Rig.Erp.MarkRecorded(R);
    finally
      R.Free;
    end;
  finally
    C.Free;
    S.Free;
    ConsignmentNode.Free;
    ShipmentNode.Free;
  end;
end;

{ ---- the work poll ---- }

procedure TestReadyShipmentIsImported;
var
  Rig: TRig;
  R: TErpRecord;
begin
  Rig := TRig.Create;
  try
    Rig.Fake.Reply(200, PageJson(Shipment1('2026-12-01T09:59:00Z'), False));
    Rig.Fake.Reply(200, ConsignmentJson('shp_1', 'ready', 'fv_1', 'S-1', GoodLines));
    Rig.Fake.Reply(200, ExportJson('exported'));
    Check(Rig.Worker.WorkPoll, 'the pass finished');
    CheckEqualInt(3, Rig.Fake.SeenCount, 'list, consignment, export');
    Check(Contains(Rig.Fake.Seen[0].Path, 'erp_status=ready%2Cchanged_since_export'), 'asks for ready and changed_since_export');
    Check(Contains(Rig.Fake.Seen[0].Path, 'limit=100'), 'a page of 100');
    CheckEqualStr('/shipments/shp_1/erp_consignment?grouping=pallet_lines', Rig.Fake.Seen[1].Path,
      'the consignment is read with the view the worker parses');
    CheckEqualStr('POST', Rig.Fake.Seen[2].Method, 'export method');
    CheckEqualStr('/shipments/shp_1/erp_export', Rig.Fake.Seen[2].Path, 'export path');
    CheckEqualStr('{"figures_version":"fv_1","erp_reference":"DEMO-0001"}', Rig.Fake.Seen[2].Body,
      'the version that was read and the ERP reference');
    CheckEqualInt(1, Rig.Erp.RecordCount, 'one record');
    R := Rig.Erp.Find('shp_1');
    try
      Check(R <> nil, 'the record exists');
      Check(R.Recorded, 'it is recorded');
      CheckEqualInt(2, R.Lines.Count, 'two lines');
      CheckEqualStr('2026-12-20', R.Eta, 'the ETA as the date at the port');
    finally
      R.Free;
    end;
    Check(Rig.State.IsSeen('shp_1', '2026-12-01T09:59:00Z'), 'the shipment is marked as seen');
    CheckEqualFloat(StartTime, Rig.State.WorkCursor, 'the cursor is the start of the pass');
  finally
    Rig.Free;
  end;
end;

procedure TestPendingExportAfterCrash;
var
  Rig: TRig;
  R: TErpRecord;
begin
  Rig := TRig.Create;
  try
    // The last run wrote the record and stopped before telling Trackberry.
    Seed(Rig, Shipment1('2026-12-01T09:00:00Z'), ConsignmentJson('shp_1', 'ready', 'fv_old', 'S-1', GoodLines), False);
    Rig.Fake.Reply(200, PageJson(Shipment1('2026-12-01T09:00:00Z'), False));
    Rig.Fake.Reply(200, ExportJson('exported'));
    Check(Rig.Worker.WorkPoll, 'the pass finished');
    CheckEqualInt(2, Rig.Fake.SeenCount, 'only the list and the export');
    CheckEqualInt(0, ConsignmentReads(Rig), 'the consignment is not read');
    CheckEqualStr('{"figures_version":"fv_old","erp_reference":"DEMO-0001"}', Rig.Fake.Seen[1].Body,
      'the stored version is sent');
    CheckEqualInt(1, Rig.Erp.RecordCount, 'no second record');
    R := Rig.Erp.Find('shp_1');
    try
      Check(R.Recorded, 'recorded now');
    finally
      R.Free;
    end;
  finally
    Rig.Free;
  end;
end;

procedure PendingExportAnswered(const Status: Integer; const Body, Label_: string);
var
  Rig: TRig;
  R: TErpRecord;
begin
  Rig := TRig.Create;
  try
    Seed(Rig, Shipment1('2026-12-01T09:00:00Z'), ConsignmentJson('shp_1', 'ready', 'fv_old', 'S-1', GoodLines), False);
    Rig.Fake.Reply(200, PageJson(Shipment1('2026-12-01T09:00:00Z'), False));
    Rig.Fake.Reply(Status, Body);
    Rig.Fake.Reply(200, ConsignmentJson('shp_1', 'changed_since_export', 'fv_new', 'S-1',
      LineJson('pl_1', 'A1', 'S1', 12) + ',' + LineJson('pl_2', 'A2', 'S2', 5)));
    Rig.Fake.Reply(200, ExportJson('exported'));
    Check(Rig.Worker.WorkPoll, Label_ + ': the pass finished');
    CheckEqualInt(4, Rig.Fake.SeenCount, Label_ + ': list, export, consignment, export');
    CheckEqualStr('{"figures_version":"fv_new","erp_reference":"DEMO-0001"}', Rig.Fake.Seen[3].Body,
      Label_ + ': the new version is exported');
    CheckEqualInt(1, Rig.Erp.RecordCount, Label_ + ': still one record');
    R := Rig.Erp.Find('shp_1');
    try
      CheckEqualStr('fv_new', R.FiguresVersion, Label_ + ': the record has the new version');
      CheckEqualInt(12, R.Lines[0].BoxCount, Label_ + ': the line was updated');
      Check(R.Recorded, Label_ + ': recorded');
    finally
      R.Free;
    end;
  finally
    Rig.Free;
  end;
end;

procedure TestPendingExportChanged;
begin
  PendingExportAnswered(200, ExportJson('changed_since_export'), 'changed_since_export');
end;

procedure TestPendingExportUnknownVersion;
begin
  PendingExportAnswered(400, UnknownVersionBody, 'unknown_figures_version');
end;

procedure TestChangedSinceExportUpdatesLines;
var
  Rig: TRig;
  R: TErpRecord;
begin
  Rig := TRig.Create;
  try
    Seed(Rig, Shipment1('2026-12-01T09:00:00Z'), ConsignmentJson('shp_1', 'ready', 'fv_1', 'S-1', GoodLines), True);
    Rig.Fake.Reply(200, PageJson(Shipment1('2026-12-01T09:30:00Z'), False));
    // pl_1 has more boxes, pl_2 is gone, pl_3 is new
    Rig.Fake.Reply(200, ConsignmentJson('shp_1', 'changed_since_export', 'fv_2', 'S-1',
      LineJson('pl_1', 'A1', 'S1', 12) + ',' + LineJson('pl_3', 'A3', 'S3', 7)));
    Rig.Fake.Reply(200, ExportJson('exported'));
    Check(Rig.Worker.WorkPoll, 'the pass finished');
    CheckEqualInt(1, Rig.Erp.RecordCount, 'the record was updated, not duplicated');
    R := Rig.Erp.Find('shp_1');
    try
      CheckEqualInt(2, R.Lines.Count, 'pl_2 removed, pl_3 added');
      CheckEqualStr('pl_1', R.Lines[0].PackingLineId, 'pl_1 stays first');
      CheckEqualInt(12, R.Lines[0].BoxCount, 'pl_1 updated');
      CheckEqualStr('pl_3', R.Lines[1].PackingLineId, 'pl_3 added');
      CheckEqualInt(7, R.Lines[1].BoxCount, 'with its boxes');
      CheckEqualStr('fv_2', R.FiguresVersion, 'the new version');
      Check(R.Recorded, 'recorded again');
    finally
      R.Free;
    end;
    CheckEqualStr('{"figures_version":"fv_2","erp_reference":"DEMO-0001"}', Rig.Fake.Seen[2].Body,
      'the new version is exported');
  finally
    Rig.Free;
  end;
end;

procedure TestChangedSinceExportWithoutRecord;
var
  Rig: TRig;
begin
  Rig := TRig.Create;
  try
    Rig.Fake.Reply(200, PageJson(Shipment1('2026-12-01T09:30:00Z'), False));
    Rig.Fake.Reply(200, ConsignmentJson('shp_1', 'changed_since_export', 'fv_2', 'S-1', GoodLines));
    Check(Rig.Worker.WorkPoll, 'the pass finished');
    CheckEqualInt(2, Rig.Fake.SeenCount, 'a list and a read, nothing else');
    CheckEqualInt(0, Rig.Erp.RecordCount, 'nothing created');
    CheckEqualInt(0, ExportCount(Rig), 'nothing exported');
    Check(Contains(Rig.Worker.Messages, 'check it by hand'), 'a warning for a person');
  finally
    Rig.Free;
  end;
end;

procedure TestValidationErrorsAreReportedTogether;
var
  Rig: TRig;
  Body: string;
begin
  Rig := TRig.Create;
  try
    Rig.Fake.Reply(200, PageJson(Shipment1('2026-12-01T09:30:00Z'), False));
    Rig.Fake.Reply(200, ConsignmentJson('shp_1', 'ready', 'fv_1', '',
      LineJson('pl_1', '', '', 10) + ',' + LineJson('pl_2', 'A2', 'S2', 5) + ',' +
      LineJson('pl_3', '', 'S3', 3)));
    Rig.Fake.Reply(201, ReportBody);
    Check(Rig.Worker.WorkPoll, 'the pass finished');
    CheckEqualInt(3, Rig.Fake.SeenCount, 'list, consignment, one report');
    CheckEqualStr('/shipments/shp_1/erp_import_failed', Rig.Fake.Seen[2].Path, 'the report');
    Body := Rig.Fake.Seen[2].Body;
    CheckEqualInt(3, CountOf(Body, '"code":"unknown_'), 'every error is in the one call');
    Check(Contains(Body, '"code":"unknown_supplier"'), 'the supplier');
    Check(Contains(Body, '"packing_line_id":"pl_1","article_code":null,"sub_article_code":null'),
      'both codes are explicit nulls');
    Check(Contains(Body, '"packing_line_id":"pl_3","article_code":null,"sub_article_code":"S3"'),
      'a code that was there is sent as read');
    Check(not Contains(Body, 'pl_2'), 'the good line is not reported');
    CheckEqualInt(0, Rig.Erp.RecordCount, 'nothing created');
    CheckEqualInt(0, ExportCount(Rig), 'nothing exported');
  finally
    Rig.Free;
  end;
end;

procedure TestOverlapAndSeen;
var
  Rig: TRig;
  Before: Integer;
begin
  Rig := TRig.Create;
  try
    // First run: no cursor, so no updated_after
    Rig.Fake.Reply(200, PageJson(Shipment1('2026-12-01T09:59:00Z'), False));
    Rig.Fake.Reply(200, ConsignmentJson('shp_1', 'ready', 'fv_1', 'S-1', GoodLines));
    Rig.Fake.Reply(200, ExportJson('exported'));
    Check(Rig.Worker.WorkPoll, 'first pass');
    Check(not Contains(Rig.Fake.Seen[0].Path, 'updated_after'), 'no updated_after on the first run');
    CheckEqualFloat(StartTime, Rig.State.DatesCursor, 'the dates cursor is set before the work poll');

    // Second pass, ten minutes later: shp_1 as before (skipped), shp_2 new
    Rig.Advance(10);
    Rig.Fake.Reply(200, PageJson(Shipment1('2026-12-01T09:59:00Z') + ',' +
      ShipmentJson('shp_2', '2026-12-01T10:05:00Z', '2026-12-20T10:00:00Z'), False));
    Rig.Fake.Reply(200, ConsignmentJson('shp_2', 'ready', 'fv_9', 'S-1', GoodLines));
    Rig.Fake.Reply(200, ExportJson('exported'));
    Before := Rig.Fake.SeenCount;
    Check(Rig.Worker.WorkPoll, 'second pass');
    CheckEqualInt(3, Rig.Fake.SeenCount - Before, 'a list, and a read and an export for shp_2 only');
    Check(Contains(Rig.Fake.Seen[Before].Path, 'updated_after=2026-12-01T09%3A55%3A00Z'),
      'updated_after is the cursor minus 5 minutes');
    CheckEqualStr('/shipments/shp_2/erp_consignment?grouping=pallet_lines', Rig.Fake.Seen[Before + 1].Path,
      'shp_2 was read');

    // Third pass: shp_1 with a new updated_at is processed again
    Rig.Advance(10);
    Rig.Fake.Reply(200, PageJson(Shipment1('2026-12-01T10:18:00Z'), False));
    Rig.Fake.Reply(200, ConsignmentJson('shp_1', 'changed_since_export', 'fv_2', 'S-1', GoodLines));
    Rig.Fake.Reply(200, ExportJson('exported'));
    Before := Rig.Fake.SeenCount;
    Check(Rig.Worker.WorkPoll, 'third pass');
    CheckEqualInt(3, Rig.Fake.SeenCount - Before, 'the same id with a new updated_at is processed');

    // The cursor and the seen entries survive a restart
    Rig.Restart;
    CheckEqualFloat(StartTime + 20 / (24 * 60), Rig.State.WorkCursor, 'the work cursor was saved');
    CheckEqualFloat(StartTime, Rig.State.DatesCursor, 'the dates cursor was saved');
    Check(Rig.State.IsSeen('shp_1', '2026-12-01T10:18:00Z'), 'seen was saved');
    Check(not Rig.State.IsSeen('shp_2', '2026-12-01T10:05:00Z'), 'an entry older than the cursor minus 5 minutes was dropped');
    Check(not Rig.State.IsSeen('shp_1', '2026-12-01T09:59:00Z'), 'an older updated_at is not seen');
  finally
    Rig.Free;
  end;
end;

procedure TestTwoPages;
var
  Rig: TRig;
begin
  Rig := TRig.Create;
  try
    Rig.Fake.Reply(200, PageJson(ShipmentJson('shp_1', '2026-12-01T09:00:00Z', '2026-12-20T10:00:00Z') + ',' +
      ShipmentJson('shp_2', '2026-12-01T09:00:00Z', '2026-12-20T10:00:00Z'), True));
    Rig.Fake.Reply(200, ConsignmentJson('shp_1', 'ready', 'fv_1', 'S-1', GoodLines));
    Rig.Fake.Reply(200, ExportJson('exported'));
    Rig.Fake.Reply(200, ConsignmentJson('shp_2', 'ready', 'fv_1', 'S-1', GoodLines));
    Rig.Fake.Reply(200, ExportJson('exported'));
    Rig.Fake.Reply(200, PageJson(ShipmentJson('shp_3', '2026-12-01T09:00:00Z', '2026-12-20T10:00:00Z'), False));
    Rig.Fake.Reply(200, ConsignmentJson('shp_3', 'ready', 'fv_1', 'S-1', GoodLines));
    Rig.Fake.Reply(200, ExportJson('exported'));
    Check(Rig.Worker.WorkPoll, 'the pass finished');
    CheckEqualInt(3, Rig.Erp.RecordCount, 'the shipments of both pages were imported');
    Check(Contains(Rig.Fake.Seen[5].Path, 'starting_after=shp_2'), 'the second page continues after the last id');
  finally
    Rig.Free;
  end;
end;

procedure TestServerErrorDoesNotHoldTheCursor;
var
  Rig: TRig;
  Before, I: Integer;
begin
  Rig := TRig.Create;
  try
    Rig.State.WorkCursor := StartTime;
    Rig.Advance(10);
    Rig.Fake.Reply(200, PageJson(Shipment1('2026-12-01T10:08:00Z') + ',' +
      ShipmentJson('shp_2', '2026-12-01T10:09:00Z', '2026-12-20T10:00:00Z'), False));
    Rig.Fake.Reply(200, ConsignmentJson('shp_1', 'ready', 'fv_1', 'S-1', GoodLines));
    Rig.Fake.Reply(200, ExportJson('exported'));
    // the client tries a 503 four times; the last answer repeats
    for I := 1 to 4 do
      Rig.Fake.Reply(503, ServerErrorBody);
    Check(not Rig.Worker.WorkPoll, 'a failed shipment makes a failed pass');
    CheckEqualInt(7, Rig.Fake.SeenCount, 'list, shp_1 (2), shp_2 four tries');
    CheckEqualFloat(StartTime + 10 / (24 * 60), Rig.State.WorkCursor, 'the cursor moved: shp_2 is kept in the waiting list');
    Check(Rig.State.IsSeen('shp_1', '2026-12-01T10:08:00Z'), 'the finished shipment is remembered');
    Check(Rig.State.IsWaiting('shp_2'), 'the failed one is kept by id');
    Check(Contains(Rig.Worker.Messages, 'request'), 'the error is logged with its request id field');

    // Next pass, as a new run: the state is read from the disk. The list holds both again; shp_1
    // is skipped as seen, shp_2 is left to the waiting phase, which reads it by id.
    Rig.Restart;
    Rig.Advance(5);
    Rig.Fake.Reply(200, PageJson(Shipment1('2026-12-01T10:08:00Z') + ',' +
      ShipmentJson('shp_2', '2026-12-01T10:09:00Z', '2026-12-20T10:00:00Z'), False));
    Rig.Fake.Reply(200, ShipmentJson('shp_2', '2026-12-01T10:09:00Z', '2026-12-20T10:00:00Z'));
    Rig.Fake.Reply(200, ConsignmentJson('shp_2', 'ready', 'fv_1', 'S-1', GoodLines));
    Rig.Fake.Reply(200, ExportJson('exported'));
    Before := Rig.Fake.SeenCount;
    Check(Rig.Worker.WorkPoll, 'the next pass finished');
    CheckEqualInt(4, Rig.Fake.SeenCount - Before, 'a list, then shp_2 by id, its consignment and its export');
    CheckEqualInt(2, Rig.Erp.RecordCount, 'both shipments were imported once');
    Check(not Rig.State.IsWaiting('shp_2'), 'nothing waits any more');
  finally
    Rig.Free;
  end;
end;

procedure TestNotReadyWaitsAndComesBack;
var
  Rig: TRig;
  R: TErpRecord;
begin
  Rig := TRig.Create;
  try
    Rig.Fake.Reply(200, PageJson(Shipment1('2026-12-01T09:59:00Z'), False));
    Rig.Fake.Reply(200, ConsignmentJson('shp_1', 'ready', 'fv_1', 'S-1', GoodLines));
    Rig.Fake.Reply(400, NotReadyBody);
    Check(Rig.Worker.WorkPoll, 'the pass finished');
    CheckEqualFloat(StartTime, Rig.State.WorkCursor, 'a shipment that waits does not hold the cursor');
    Check(not Rig.State.IsSeen('shp_1', '2026-12-01T09:59:00Z'), 'and is not marked as seen');
    R := Rig.Erp.Find('shp_1');
    try
      Check(not R.Recorded, 'the record stays pending');
    finally
      R.Free;
    end;

    // An admin confirms it: it is listed again with a new updated_at; only the export is sent.
    Rig.Restart;
    Rig.Advance(10);
    Rig.Fake.Reply(200, PageJson(Shipment1('2026-12-01T10:08:00Z'), False));
    Rig.Fake.Reply(200, Shipment1('2026-12-01T10:08:00Z'));
    Rig.Fake.Reply(200, ExportJson('exported'));
    Check(Rig.Worker.WorkPoll, 'the later pass finished');
    // the list shows shp_1 again with a new updated_at, but it is waiting: read by id instead
    CheckEqualInt(6, Rig.Fake.SeenCount, 'list, the shipment by id and the export');
    CheckEqualInt(2, ExportCount(Rig), 'two exports of the same version');
    R := Rig.Erp.Find('shp_1');
    try
      Check(R.Recorded, 'recorded now');
    finally
      R.Free;
    end;
    // 13: an Idempotency-Key is never reused for the second export of the same version
    Check(Rig.Fake.Seen[2].Headers.Has('Idempotency-Key'), 'the first export has a key');
    Check(Rig.Fake.Seen[5].Headers.Has('Idempotency-Key'), 'the second export has a key');
    Check(Rig.Fake.Seen[2].Headers.Value('Idempotency-Key') <> Rig.Fake.Seen[5].Headers.Value('Idempotency-Key'),
      'the keys differ');
  finally
    Rig.Free;
  end;
end;

procedure TestAuthenticationErrorStopsTheWorker;
var
  Rig: TRig;
  Stopped: Boolean;
begin
  Rig := TRig.Create;
  try
    Rig.Fake.Reply(401, UnauthorizedBody);
    Stopped := False;
    try
      Rig.Worker.WorkPoll;
    except
      on E: ETrackberryAuthenticationError do
        Stopped := True;
    end;
    Check(Stopped, 'a 401 is raised, not retried or swallowed');
    CheckEqualInt(1, Rig.Fake.SeenCount, 'one request');
    CheckEqualFloat(0, Rig.State.WorkCursor, 'the cursor did not move');
  finally
    Rig.Free;
  end;
end;

procedure TestOtherClientErrorsAreRetriedNextPass;
var
  Rig: TRig;
begin
  Rig := TRig.Create;
  try
    Rig.State.WorkCursor := StartTime;
    Rig.Advance(10);
    Rig.Fake.Reply(200, PageJson(Shipment1('2026-12-01T10:02:00Z'), False));
    Rig.Fake.Reply(200, ConsignmentJson('shp_1', 'ready', 'fv_1', '', LineJson('pl_1', '', '', 10)));
    Rig.Fake.Reply(400, InvalidLineBody);
    Check(not Rig.Worker.WorkPoll, 'a shipment to retry is a failed pass');
    CheckEqualFloat(StartTime + 10 / (24 * 60), Rig.State.WorkCursor, 'the cursor moves: the shipment is kept by id');
    Check(Rig.State.IsWaiting('shp_1'), 'kept by id');
    Check(not Rig.State.IsSeen('shp_1', '2026-12-01T10:02:00Z'), 'the shipment is not marked as seen');
    Check(Contains(Rig.Worker.Messages, 'invalid_packing_line'), 'the code is logged');
    Check(Contains(Rig.Worker.Messages, 'errors[0].packing_line_id'), 'and the param');
  finally
    Rig.Free;
  end;
end;

procedure TestDeletedShipmentIsLeftToAPerson;
var
  Rig: TRig;
begin
  Rig := TRig.Create;
  try
    Seed(Rig, Shipment1('2026-12-01T09:00:00Z'), ConsignmentJson('shp_1', 'ready', 'fv_1', 'S-1', GoodLines), False);
    Rig.Fake.Reply(200, PageJson(Shipment1('2026-12-01T09:58:00Z'), False));
    Rig.Fake.Reply(404, NotFoundBody);
    Check(Rig.Worker.WorkPoll, 'the pass finished');
    CheckEqualInt(1, Rig.Erp.RecordCount, 'the ERP record is not deleted');
    Check(Contains(Rig.Worker.Messages, 'check it by hand'), 'a person is told');
    Check(Rig.State.IsSeen('shp_1', '2026-12-01T09:58:00Z'), 'it is not tried again');
  finally
    Rig.Free;
  end;
end;

{ ---- the dates poll ---- }

procedure TestDatesPoll;
var
  Rig: TRig;
  R: TErpRecord;
  Before: Integer;
begin
  Rig := TRig.Create;
  try
    // import with an ETA of 23:30 UTC, which is already the next day at +01:00
    Rig.Fake.Reply(200, PageJson(ShipmentJson('shp_1', '2026-12-01T09:59:00Z', '2026-12-20T23:30:00Z'), False));
    Rig.Fake.Reply(200, ConsignmentJson('shp_1', 'ready', 'fv_1', 'S-1', GoodLines));
    Rig.Fake.Reply(200, ExportJson('exported'));
    Check(Rig.Worker.WorkPoll, 'the work pass finished');
    R := Rig.Erp.Find('shp_1');
    try
      CheckEqualStr('2026-12-21', R.Eta, 'the date at the port crosses midnight');
    finally
      R.Free;
    end;

    // the carrier moves the ETA
    Rig.Advance(30);
    Rig.Fake.Reply(200, PageJson(ShipmentJson('shp_1', '2026-12-01T10:20:00Z', '2026-12-22T10:00:00Z') + ',' +
      ShipmentJson('shp_9', '2026-12-01T10:20:00Z', '2026-12-22T10:00:00Z'), False));
    Before := Rig.Fake.SeenCount;
    Check(Rig.Worker.DatesPoll, 'the dates pass finished');
    Check(Contains(Rig.Fake.Seen[Before].Path, 'erp_status=exported'), 'lists the exported ones');
    Check(Contains(Rig.Fake.Seen[Before].Path, 'updated_after=2026-12-01T09%3A55%3A00Z'),
      'from the first cursor minus 5 minutes');
    R := Rig.Erp.Find('shp_1');
    try
      CheckEqualStr('2026-12-22', R.Eta, 'the changed ETA was written');
    finally
      R.Free;
    end;
    CheckEqualInt(1, Rig.Erp.RecordCount, 'a shipment the worker never imported is ignored');
    CheckEqualFloat(StartTime + 30 / (24 * 60), Rig.State.DatesCursor, 'the cursor moved');

    // the same ETA again does nothing
    Rig.Advance(30);
    Rig.Fake.Reply(200, PageJson(ShipmentJson('shp_1', '2026-12-01T10:50:00Z', '2026-12-22T10:00:00Z'), False));
    Rig.Worker.Messages := '';
    Check(Rig.Worker.DatesPoll, 'the second dates pass finished');
    Check(not Contains(Rig.Worker.Messages, 'dates updated'), 'nothing changed, nothing written');

    CheckEqualInt(1, ConsignmentReads(Rig), 'no read besides the import');
    CheckEqualInt(1, ExportCount(Rig), 'the dates poll never calls erp_export');
  finally
    Rig.Free;
  end;
end;

procedure TestPortDate;
var
  Utc: TDateTime;
begin
  Utc := EncodeDate(2026, 12, 21) + EncodeTime(2, 0, 0, 0);
  CheckEqualStr('2026-12-21', PortDate(Utc, '+01:00'), 'a positive offset');
  CheckEqualStr('2026-12-20', PortDate(Utc, '-05:00'), 'a negative offset crosses midnight backwards');
  CheckEqualStr('2026-12-21', PortDate(Utc, '+05:30'), 'half an hour');
  CheckEqualStr('2026-12-21', PortDate(Utc + 20 / 24, '+01:00'), 'just before midnight');
  CheckEqualStr('2026-12-22', PortDate(Utc + 20 / 24, '+02:00'), 'exactly midnight is the next day');
  CheckEqualStr('2026-12-21', PortDate(Utc, ''), 'no timezone is UTC');
  CheckEqualStr('2026-12-21', PortDate(Utc, 'Europe/Madrid'), 'an unreadable timezone is UTC');
  CheckEqualStr('2026-12-21', PortDate(Utc, '-5'), 'a malformed offset is UTC');
end;

{ ---- the files ---- }

procedure TestFilesAreReplacedAndReloaded;
var
  Rig: TRig;
  Again: TDemoErp;
  R: TErpRecord;
begin
  Rig := TRig.Create;
  try
    Seed(Rig, Shipment1('2026-12-01T09:00:00Z'), ConsignmentJson('shp_1', 'ready', 'fv_1', 'S-1', GoodLines), True);
    Rig.State.MarkSeen('shp_1', '2026-12-01T09:00:00Z');
    Rig.State.Save;
    Rig.State.MarkSeen('shp_2', '2026-12-01T09:01:00Z');
    Rig.State.Save;  // replaces a file that exists
    Check(not FileExists(Rig.StateFile + '.tmp'), 'no temporary file is left behind');
    Check(not FileExists(Rig.ErpFile + '.tmp'), 'nor for the ERP file');
    Rig.Restart;
    Check(Rig.State.IsSeen('shp_2', '2026-12-01T09:01:00Z'), 'the state was replaced, not kept as it was');
    CheckEqualInt(2, Rig.State.SeenCount, 'both entries');
    Again := TDemoErp.Create(Rig.ErpFile);
    try
      R := Again.Find('shp_1');
      try
        Check(R <> nil, 'the record is read back');
        CheckEqualStr('DEMO-0001', R.ErpReference, 'with its reference');
        CheckEqualInt(2, R.Lines.Count, 'and its lines');
        Check(R.Recorded, 'and its flag');
      finally
        R.Free;
      end;
    finally
      Again.Free;
    end;
  finally
    Rig.Free;
  end;
end;

procedure TestStateForgetsOldEntries;
var
  Rig: TRig;
begin
  Rig := TRig.Create;
  try
    Rig.State.MarkSeen('shp_1', '2026-12-01T09:00:00Z');
    Rig.State.MarkSeen('shp_2', '2026-12-01T10:00:00Z');
    Rig.State.Forget(EncodeDate(2026, 12, 1) + EncodeTime(9, 30, 0, 0));
    Check(not Rig.State.IsSeen('shp_1', '2026-12-01T09:00:00Z'), 'the old entry is dropped');
    Check(Rig.State.IsSeen('shp_2', '2026-12-01T10:00:00Z'), 'the recent one stays');
  finally
    Rig.Free;
  end;
end;

{ ---- waiting shipments, failures that must not spread (amendment) ---- }

procedure TestConfirmedShipmentIsFoundWithoutBeingListed;
var
  Rig: TRig;
  R: TErpRecord;
begin
  Rig := TRig.Create;
  try
    Seed(Rig, Shipment1('2026-12-01T09:00:00Z'), ConsignmentJson('shp_1', 'ready', 'fv_1', 'S-1', GoodLines), True);
    Rig.Fake.Reply(200, PageJson(Shipment1('2026-12-01T09:58:00Z'), False));
    Rig.Fake.Reply(200, ConsignmentJson('shp_1', 'changed_since_export', 'fv_2', 'S-1', GoodLines));
    Rig.Fake.Reply(400, NotReadyBody);
    Check(Rig.Worker.WorkPoll, 'waiting is not a failure');
    Rig.Restart;
    Check(Rig.State.IsWaiting('shp_1'), 'the shipment is kept by id, on the disk');
    // The admin confirms; the server does not touch updated_at, so the list is empty.
    Rig.Advance(10);
    Rig.Fake.Reply(200, PageJson('', False));
    Rig.Fake.Reply(200, Shipment1('2026-12-01T09:58:00Z'));
    Rig.Fake.Reply(200, ExportJson('exported'));
    Check(Rig.Worker.WorkPoll, 'the second pass finished');
    CheckEqualStr('/shipments/shp_1', Rig.Fake.Seen[4].Path, 'it is fetched by id');
    CheckEqualStr('/shipments/shp_1/erp_export', Rig.Fake.Seen[5].Path, 'and exported');
    CheckEqualStr('{"figures_version":"fv_2","erp_reference":"DEMO-0001"}', Rig.Fake.Seen[5].Body, 'with the stored version');
    Check(not Rig.State.IsWaiting('shp_1'), 'done: removed from the waiting set');
    R := Rig.Erp.Find('shp_1');
    try
      Check(R.Recorded, 'recorded');
    finally
      R.Free;
    end;
  finally
    Rig.Free;
  end;
end;

procedure TestOneFailingShipmentDoesNotBlockTheOthers;
var
  Rig: TRig;
begin
  Rig := TRig.Create;
  try
    Rig.State.WorkCursor := StartTime;
    Rig.State.Save;
    Rig.Advance(10);
    Rig.Fake.Reply(200, PageJson(Shipment1('2026-12-01T10:02:00Z') + ',' +
      ShipmentJson('shp_2', '2026-12-01T10:03:00Z', '2026-12-20T10:00:00Z'), False));
    Rig.Fake.Reply(500, ServerErrorBody);   // not retried by the client
    Rig.Fake.Reply(200, ConsignmentJson('shp_2', 'ready', 'fv_1', 'S-1', GoodLines));
    Rig.Fake.Reply(200, ExportJson('exported'));
    Check(not Rig.Worker.WorkPoll, 'a failed shipment makes a failed pass');
    CheckEqualInt(1, Rig.Erp.RecordCount, 'the second shipment was imported');
    CheckEqualFloat(StartTime + 10 / (24 * 60), Rig.State.WorkCursor, 'the cursor ADVANCED: the failed one is kept by id');
    Check(Contains(Rig.Worker.Messages, 'shp_1 failed'), 'the failure is logged with the id');
    Rig.Restart;
    Check(Rig.State.IsWaiting('shp_1'), 'it is in the waiting list on the disk');
    Rig.Advance(5);
    // the next pass lists nothing; shp_1 is retried by id
    Rig.Fake.Reply(200, PageJson('', False));
    Rig.Fake.Reply(200, Shipment1('2026-12-01T10:02:00Z'));
    Rig.Fake.Reply(200, ConsignmentJson('shp_1', 'ready', 'fv_1', 'S-1', GoodLines));
    Rig.Fake.Reply(200, ExportJson('exported'));
    Check(Rig.Worker.WorkPoll, 'the next pass finished');
    CheckEqualInt(8, Rig.Fake.SeenCount, 'a list and the first shipment only');
    CheckEqualInt(2, Rig.Erp.RecordCount, 'both are imported now');
    Check(not Rig.State.IsWaiting('shp_1'), 'and nothing is waiting');
  finally
    Rig.Free;
  end;
end;

procedure TestApiDownEndsThePass;
var
  Rig: TRig;
begin
  Rig := TRig.Create;
  try
    Rig.State.WorkCursor := StartTime;
    Rig.Advance(10);
    Rig.Fake.Reply(200, PageJson(Shipment1('2026-12-01T10:01:00Z') + ',' +
      ShipmentJson('shp_2', '2026-12-01T10:02:00Z', '2026-12-20T10:00:00Z') + ',' +
      ShipmentJson('shp_3', '2026-12-01T10:03:00Z', '2026-12-20T10:00:00Z') + ',' +
      ShipmentJson('shp_4', '2026-12-01T10:04:00Z', '2026-12-20T10:00:00Z'), False));
    Rig.Fake.Reply(500, ServerErrorBody);
    Check(not Rig.Worker.WorkPoll, 'the pass ended');
    CheckEqualInt(4, Rig.Fake.SeenCount, 'the list and three failures, the fourth shipment is not tried');
    CheckEqualFloat(StartTime, Rig.State.WorkCursor, 'the cursor did not move');
    Rig.Restart;
    Check(Rig.State.IsWaiting('shp_1') and Rig.State.IsWaiting('shp_2') and Rig.State.IsWaiting('shp_3'),
      'all three failures were kept before the pass ended, on the disk');
    Check(not Rig.State.IsWaiting('shp_4'), 'the fourth was never tried');
  finally
    Rig.Free;
  end;
end;

procedure TestRateLimitEndsThePass;
var
  Rig: TRig;
  I: Integer;
begin
  Rig := TRig.Create;
  try
    Rig.State.WorkCursor := StartTime;
    Rig.Advance(10);
    Rig.Fake.Reply(200, PageJson(Shipment1('2026-12-01T10:01:00Z') + ',' +
      ShipmentJson('shp_2', '2026-12-01T10:02:00Z', '2026-12-20T10:00:00Z'), False));
    for I := 1 to 4 do
      Rig.Fake.Reply(429, RateLimitBody);
    Check(not Rig.Worker.WorkPoll, 'the pass ended');
    CheckEqualInt(5, Rig.Fake.SeenCount, 'the list, then one shipment tried four times; the next is not tried');
    CheckEqualFloat(StartTime, Rig.State.WorkCursor, 'the cursor did not move');
  finally
    Rig.Free;
  end;
end;

procedure TestErpFailureDoesNotKillTheWorker;
var
  Rig: TRig;
begin
  Rig := TRig.Create;
  try
    Rig.Erp.FailCreate := 1;  // the first shipment only
    Rig.Fake.Reply(200, PageJson(Shipment1('2026-12-01T09:58:00Z') + ',' +
      ShipmentJson('shp_2', '2026-12-01T09:58:00Z', '2026-12-20T10:00:00Z'), False));
    Rig.Fake.Reply(200, ConsignmentJson('shp_1', 'ready', 'fv_1', 'S-1', GoodLines));
    Rig.Fake.Reply(200, ConsignmentJson('shp_2', 'ready', 'fv_1', 'S-1', GoodLines));
    Rig.Fake.Reply(200, ExportJson('exported'));
    Check(not Rig.Worker.WorkPoll, 'a failed shipment makes a failed pass');
    Check(Contains(Rig.Worker.Messages, 'the ERP failed'), 'logged as the ERP failing, not the network');
    Check(Contains(Rig.Worker.Messages, 'disk full'), 'with its message');
    CheckEqualInt(1, Rig.Erp.RecordCount, 'the second shipment was imported');
    Check(Rig.State.IsWaiting('shp_1'), 'the first is kept for the next pass');
    Rig.Restart;
    Rig.Advance(5);
    Rig.Fake.Reply(200, PageJson(Shipment1('2026-12-01T09:58:00Z') + ',' +
      ShipmentJson('shp_2', '2026-12-01T09:58:00Z', '2026-12-20T10:00:00Z'), False));
    Rig.Fake.Reply(200, Shipment1('2026-12-01T09:58:00Z'));
    Rig.Fake.Reply(200, ConsignmentJson('shp_1', 'ready', 'fv_1', 'S-1', GoodLines));
    Rig.Fake.Reply(200, ExportJson('exported'));
    Check(Rig.Worker.WorkPoll, 'the next pass finished');
    CheckEqualInt(2, Rig.Erp.RecordCount, 'both were imported');
  finally
    Rig.Free;
  end;
end;

procedure TokenErrorInTheMiddle(Status: Integer; const Body: string; Expected401: Boolean);
var
  Rig: TRig;
  Stopped: Boolean;
  R: TErpRecord;
begin
  Rig := TRig.Create;
  try
    Rig.Fake.Reply(200, PageJson(Shipment1('2026-12-01T09:58:00Z'), False));
    Rig.Fake.Reply(200, ConsignmentJson('shp_1', 'ready', 'fv_1', 'S-1', GoodLines));
    Rig.Fake.Reply(Status, Body);
    Stopped := False;
    try
      Rig.Worker.WorkPoll;
    except
      on E: ETrackberryAuthenticationError do
        Stopped := Expected401;
      on E: ETrackberryPermissionError do
        Stopped := not Expected401;
    end;
    Check(Stopped, 'the error stops the worker');
    CheckEqualInt(1, Rig.Erp.RecordCount, 'the record exists');
    Rig.Restart;
    Check(Rig.State.IsWaiting('shp_1'), 'and its id is in the waiting set, on the disk');
    R := Rig.Erp.Find('shp_1');
    try
      Check(not R.Recorded, 'pending');
    finally
      R.Free;
    end;
  finally
    Rig.Free;
  end;
end;

procedure TestTokenErrorsInTheMiddleStopTheWorker;
begin
  TokenErrorInTheMiddle(401, UnauthorizedBody, True);
  TokenErrorInTheMiddle(403, ForbiddenBody, False);
end;

procedure TestChangedAfterCreateIsHandledLater;
var
  Rig: TRig;
  R: TErpRecord;
begin
  Rig := TRig.Create;
  try
    Rig.Fake.Reply(200, PageJson(Shipment1('2026-12-01T09:58:00Z'), False));
    Rig.Fake.Reply(200, ConsignmentJson('shp_1', 'ready', 'fv_1', 'S-1', GoodLines));
    Rig.Fake.Reply(200, ExportJson('changed_since_export'));
    Check(Rig.Worker.WorkPoll, 'waiting is not a failure');
    Check(not Rig.State.IsSeen('shp_1', '2026-12-01T09:58:00Z'), 'not done');
    Rig.Restart;
    Check(Rig.State.IsWaiting('shp_1'), 'waiting, on the disk');
    Rig.Advance(10);
    Rig.Fake.Reply(200, PageJson('', False));
    Rig.Fake.Reply(200, Shipment1('2026-12-01T09:58:00Z'));
    Rig.Fake.Reply(200, ConsignmentJson('shp_1', 'changed_since_export', 'fv_2', 'S-1', GoodLines));
    Rig.Fake.Reply(200, ExportJson('exported'));
    Check(Rig.Worker.WorkPoll, 'the later pass finished');
    R := Rig.Erp.Find('shp_1');
    try
      CheckEqualStr('fv_2', R.FiguresVersion, 'updated to the new version');
    finally
      R.Free;
    end;
    Check(not Rig.State.IsWaiting('shp_1'), 'done');
  finally
    Rig.Free;
  end;
end;

procedure TestUnknownVersionAfterCreateIsRetried;
var
  Rig: TRig;
begin
  Rig := TRig.Create;
  try
    Rig.State.WorkCursor := StartTime;
    Rig.Advance(10);
    Rig.Fake.Reply(200, PageJson(Shipment1('2026-12-01T10:02:00Z'), False));
    Rig.Fake.Reply(200, ConsignmentJson('shp_1', 'ready', 'fv_1', 'S-1', GoodLines));
    Rig.Fake.Reply(400, UnknownVersionBody);
    Check(not Rig.Worker.WorkPoll, 'a retry is a failed pass');
    Check(Rig.State.IsWaiting('shp_1'), 'the shipment is kept by id');
  finally
    Rig.Free;
  end;
end;

procedure TestCrashBeforeMarkRecorded;
var
  Rig: TRig;
  R: TErpRecord;
begin
  Rig := TRig.Create;
  try
    Rig.Erp.FailMark := True;
    Rig.Fake.Reply(200, PageJson(Shipment1('2026-12-01T09:58:00Z'), False));
    Rig.Fake.Reply(200, ConsignmentJson('shp_1', 'ready', 'fv_1', 'S-1', GoodLines));
    Rig.Fake.Reply(200, ExportJson('exported'));   // Trackberry recorded it, then the process died
    Check(not Rig.Worker.WorkPoll, 'the pass failed');
    Rig.Restart;
    Rig.Advance(5);
    Rig.Fake.Reply(200, PageJson(Shipment1('2026-12-01T09:58:00Z'), False));
    Rig.Fake.Reply(200, Shipment1('2026-12-01T09:58:00Z'));
    Rig.Fake.Reply(200, ExportJson('exported'));   // the same answer again: erp_export is safe to repeat
    Check(Rig.Worker.WorkPoll, 'the next pass finished');
    CheckEqualInt(1, ConsignmentReads(Rig), 'the consignment was not read again');
    CheckEqualInt(1, Rig.Erp.RecordCount, 'one ERP record');
    R := Rig.Erp.Find('shp_1');
    try
      Check(R.Recorded, 'marked now');
    finally
      R.Free;
    end;
  finally
    Rig.Free;
  end;
end;

procedure TestGoneWaitingShipment;
var
  Rig: TRig;
begin
  Rig := TRig.Create;
  try
    Seed(Rig, Shipment1('2026-12-01T09:00:00Z'), ConsignmentJson('shp_1', 'ready', 'fv_1', 'S-1', GoodLines), False);
    Rig.State.AddWaiting('shp_1');
    Rig.State.Save;
    Rig.Restart;
    // a 404 that is not the API's (a proxy page) proves nothing
    Rig.Fake.Reply(200, PageJson('', False));
    Rig.Fake.Reply(404, '<html>Not found</html>');
    Check(not Rig.Worker.WorkPoll, 'an unreadable 404 is a retry');
    Check(Rig.State.IsWaiting('shp_1'), 'still waiting');
    Rig.Fake.Reply(200, PageJson('', False));
    Rig.Fake.Reply(404, NotFoundBody);
    Check(Rig.Worker.WorkPoll, 'a 404 resource_missing is done');
    Check(not Rig.State.IsWaiting('shp_1'), 'removed from the waiting set');
    CheckEqualInt(1, Rig.Erp.RecordCount, 'the ERP record is not deleted');
    Check(Contains(Rig.Worker.Messages, 'check it by hand'), 'a person is told');
  finally
    Rig.Free;
  end;
end;

procedure TestFailedDatesPassKeepsItsCursor;
var
  Rig: TRig;
begin
  Rig := TRig.Create;
  try
    Seed(Rig, Shipment1('2026-12-01T09:00:00Z'), ConsignmentJson('shp_1', 'ready', 'fv_1', 'S-1', GoodLines), True);
    Rig.State.DatesCursor := StartTime;
    Rig.Advance(30);
    Rig.Erp.FailDates := True;
    Rig.Fake.Reply(200, PageJson(ShipmentJson('shp_1', '2026-12-01T10:20:00Z', '2026-12-22T10:00:00Z') + ',' +
      ShipmentJson('shp_2', '2026-12-01T10:20:00Z', '2026-12-22T10:00:00Z'), False));
    Check(not Rig.Worker.DatesPoll, 'the pass failed');
    CheckEqualFloat(StartTime, Rig.State.DatesCursor, 'the cursor is kept');
    Check(Contains(Rig.Worker.Messages, 'database is locked'), 'the ERP error is logged');
    Rig.Erp.FailDates := False;
    Rig.Fake.Reply(200, PageJson(ShipmentJson('shp_1', '2026-12-01T10:20:00Z', '2026-12-22T10:00:00Z'), False));
    Check(Rig.Worker.DatesPoll, 'the next pass worked');
    CheckEqualFloat(StartTime + 30 / (24 * 60), Rig.State.DatesCursor, 'and the cursor moved');
  finally
    Rig.Free;
  end;
end;

procedure TestMissingBoxCountIsInvalid;
var
  Rig: TRig;
begin
  Rig := TRig.Create;
  try
    Rig.Fake.Reply(200, PageJson(Shipment1('2026-12-01T09:58:00Z'), False));
    Rig.Fake.Reply(200, ConsignmentJson('shp_1', 'ready', 'fv_1', 'S-1',
      '{"object":"erp_consignment_line","packing_line_id":"pl_1","article_code":"A1","sub_article_code":"S1","box_count":null}'));
    Rig.Fake.Reply(201, ReportBody);
    Check(Rig.Worker.WorkPoll, 'reported errors are not a failure');
    Check(Contains(Rig.Fake.Seen[2].Body, '"code":"invalid_value"'), 'invalid_value');
    Check(Contains(Rig.Fake.Seen[2].Body, '"packing_line_id":"pl_1"'), 'on the line');
    CheckEqualInt(0, Rig.Erp.RecordCount, 'nothing stored as 0');
  finally
    Rig.Free;
  end;
end;

{ ---- second round: ordering, starvation, files, stopping, mutations ---- }

var
  GStopAfter: Integer;
  GStopCalls: Integer;

function StopAfterSome: Boolean;
begin
  Inc(GStopCalls);
  Result := GStopCalls > GStopAfter;
end;

procedure Bad(Rig: TRig; const Id: string);
begin
  Rig.State.AddWaiting(Id);
end;

procedure TestAlwaysFailingShipmentNeverHoldsTheCursor;
var
  Rig: TRig;
  Pass: Integer;
begin
  Rig := TRig.Create;
  try
    Rig.Fake.Reply(200, PageJson(Shipment1('2026-12-01T09:58:00Z'), False));
    Rig.Fake.Reply(500, ServerErrorBody);
    for Pass := 1 to 5 do
    begin
      if Pass > 1 then
      begin
        Rig.Restart;
        Rig.Advance(5);
        Rig.Fake.Reply(200, PageJson('', False));
        Rig.Fake.Reply(500, ServerErrorBody);
      end;
      Check(not Rig.Worker.WorkPoll, 'pass ' + Int64ToText(Pass) + ' reports the failure');
      CheckEqualFloat(StartTime + (Pass - 1) * 5 / (24 * 60), Rig.State.WorkCursor,
        'pass ' + Int64ToText(Pass) + ': the cursor still advances');
      Check(Rig.State.IsWaiting('shp_1'), 'pass ' + Int64ToText(Pass) + ': kept by id');
    end;
  finally
    Rig.Free;
  end;
end;

procedure TestFailedShipmentsGoToTheEnd;
var
  Rig: TRig;
  Ids: TArray<string>;
begin
  Rig := TRig.Create;
  try
    Bad(Rig, 'shp_a');
    Bad(Rig, 'shp_b');
    Bad(Rig, 'shp_c');
    Rig.State.Save;
    Rig.Fake.Reply(200, PageJson('', False));
    Rig.Fake.Reply(500, ServerErrorBody);
    Rig.Fake.Reply(500, ServerErrorBody);
    Rig.Fake.Reply(500, ServerErrorBody);
    Check(not Rig.Worker.WorkPoll, 'three failures end the pass');
    Rig.Restart;
    Ids := Rig.State.WaitingIds;
    CheckEqualInt(3, Length(Ids), 'all three kept');
    CheckEqualStr('shp_a', Ids[0], 'the order survives a restart and a full rotation');
    Rig.State.MoveWaitingToEnd('shp_a');
    Rig.State.Save;
    Rig.Restart;
    Ids := Rig.State.WaitingIds;
    CheckEqualStr('shp_b', Ids[0], 'a failed shipment moves to the end');
    CheckEqualStr('shp_a', Ids[2], 'and the end is saved');
  finally
    Rig.Free;
  end;
end;

procedure TestHealthyShipmentAfterBadOnesIsImported;
var
  Rig: TRig;
  Before: Integer;
begin
  Rig := TRig.Create;
  try
    Bad(Rig, 'shp_b1');
    Bad(Rig, 'shp_b2');
    Bad(Rig, 'shp_b3');
    Bad(Rig, 'shp_1');
    Rig.State.Save;
    Rig.Fake.Reply(200, PageJson('', False));
    Rig.Fake.Reply(500, ServerErrorBody);
    Rig.Fake.Reply(500, ServerErrorBody);
    Rig.Fake.Reply(500, ServerErrorBody);
    Check(not Rig.Worker.WorkPoll, 'the first pass ends after three failures');
    Rig.Restart;
    Rig.Advance(5);
    Before := Rig.Fake.SeenCount;
    Rig.Fake.Reply(200, PageJson('', False));
    Rig.Fake.Reply(200, Shipment1('2026-12-01T09:58:00Z'));
    Rig.Fake.Reply(200, ConsignmentJson('shp_1', 'ready', 'fv_1', 'S-1', GoodLines));
    Rig.Fake.Reply(200, ExportJson('exported'));
    Rig.Worker.WorkPoll;
    CheckEqualStr('/shipments/shp_1', Rig.Fake.Seen[Before + 1].Path, 'the healthy shipment is the first one looked at: the failed ones went to the end');
    CheckEqualInt(1, Rig.Erp.RecordCount, 'the healthy shipment is imported by the second pass');
  finally
    Rig.Free;
  end;
end;

procedure TestHealthyShipmentListedWithBadOnesIsImported;
var
  Rig: TRig;
  Bads: string;
begin
  Rig := TRig.Create;
  try
    Bads := ShipmentJson('shp_b1', '2026-12-01T09:50:00Z', '2026-12-20T10:00:00Z') + ',' +
      ShipmentJson('shp_b2', '2026-12-01T09:51:00Z', '2026-12-20T10:00:00Z') + ',' +
      ShipmentJson('shp_b3', '2026-12-01T09:52:00Z', '2026-12-20T10:00:00Z') + ',';
    Rig.Fake.Reply(200, PageJson(Bads + Shipment1('2026-12-01T09:58:00Z'), False));
    Rig.Fake.Reply(500, ServerErrorBody);
    Rig.Fake.Reply(500, ServerErrorBody);
    Rig.Fake.Reply(500, ServerErrorBody);
    Check(not Rig.Worker.WorkPoll, 'a first run: three failures end the pass');
    CheckEqualFloat(0, Rig.State.WorkCursor, 'with no cursor yet');
    Rig.Restart;
    Rig.Advance(5);
    Rig.Fake.Reply(200, PageJson(Bads + Shipment1('2026-12-01T09:58:00Z'), False));
    Rig.Fake.Reply(200, ConsignmentJson('shp_1', 'ready', 'fv_1', 'S-1', GoodLines));
    Rig.Fake.Reply(200, ExportJson('exported'));
    Rig.Fake.Reply(500, ServerErrorBody);
    Rig.Worker.WorkPoll;
    CheckEqualInt(1, Rig.Erp.RecordCount, 'the listed bad ones are left to the waiting phase: the healthy one is imported');
  finally
    Rig.Free;
  end;
end;

procedure TestFirstDoneThenRateLimitIsNotReadAgain;
var
  Rig: TRig;
  Before, I: Integer;
begin
  Rig := TRig.Create;
  try
    Rig.Fake.Reply(200, PageJson(Shipment1('2026-12-01T09:58:00Z') + ',' +
      ShipmentJson('shp_2', '2026-12-01T09:59:00Z', '2026-12-20T10:00:00Z'), False));
    Rig.Fake.Reply(200, ConsignmentJson('shp_1', 'ready', 'fv_1', 'S-1', GoodLines));
    Rig.Fake.Reply(200, ExportJson('exported'));
    for I := 1 to 4 do
      Rig.Fake.Reply(429, RateLimitBody);
    Check(not Rig.Worker.WorkPoll, 'the pass ended on the 429');
    Rig.Restart;  // what the next run knows is what is on the disk
    Rig.Fake.Reply(200, PageJson(Shipment1('2026-12-01T09:58:00Z') + ',' +
      ShipmentJson('shp_2', '2026-12-01T09:59:00Z', '2026-12-20T10:00:00Z'), False));
    Rig.Fake.Reply(200, ConsignmentJson('shp_2', 'ready', 'fv_1', 'S-1', GoodLines));
    Rig.Fake.Reply(200, ExportJson('exported'));
    Before := Rig.Fake.SeenCount;
    Rig.Advance(5);
    Check(Rig.Worker.WorkPoll, 'the next pass finished');
    for I := Before to Rig.Fake.SeenCount - 1 do
      Check(not Contains(Rig.Fake.Seen[I].Path, 'shp_1'), 'shp_1 is not read again');
    CheckEqualInt(2, Rig.Erp.RecordCount, 'both are imported');
  finally
    Rig.Free;
  end;
end;

procedure TestStrikesStartOverAfterASuccess;
var
  Rig: TRig;
  Items: string;
  I: Integer;
begin
  Rig := TRig.Create;
  try
    Items := '';
    for I := 1 to 6 do
    begin
      if I > 1 then
        Items := Items + ',';
      Items := Items + ShipmentJson('shp_' + Int64ToText(I), '2026-12-01T09:5' + Int64ToText(I) + ':00Z', '2026-12-20T10:00:00Z');
    end;
    Rig.Fake.Reply(200, PageJson(Items, False));
    Rig.Fake.Reply(500, ServerErrorBody);                                                 // shp_1 fails
    Rig.Fake.Reply(200, ConsignmentJson('shp_2', 'ready', 'fv_1', 'S-1', GoodLines));
    Rig.Fake.Reply(200, ExportJson('exported'));
    Rig.Fake.Reply(500, ServerErrorBody);                                                 // shp_3 fails
    Rig.Fake.Reply(200, ConsignmentJson('shp_4', 'ready', 'fv_1', 'S-1', GoodLines));
    Rig.Fake.Reply(200, ExportJson('exported'));
    Rig.Fake.Reply(500, ServerErrorBody);                                                 // shp_5 fails
    Rig.Fake.Reply(200, ConsignmentJson('shp_6', 'ready', 'fv_1', 'S-1', GoodLines));
    Rig.Fake.Reply(200, ExportJson('exported'));
    Check(not Rig.Worker.WorkPoll, 'three failures, but not in a row');
    CheckEqualInt(6, ConsignmentReads(Rig), 'every shipment was tried');
    Check(not Contains(Rig.Worker.Messages, 'Work pass stopped'), 'the pass was not ended');
    CheckEqualInt(3, Rig.Erp.RecordCount, 'the three healthy ones were imported');
  finally
    Rig.Free;
  end;
end;

procedure TestErpFailuresAreNotTrackberryBeingDown;
var
  Rig: TRig;
  I: Integer;
  Items: string;
begin
  Rig := TRig.Create;
  try
    Rig.Erp.FailCreate := 3;
    Items := '';
    for I := 1 to 4 do
    begin
      if I > 1 then
        Items := Items + ',';
      Items := Items + ShipmentJson('shp_' + Int64ToText(I), '2026-12-01T09:5' + Int64ToText(I) + ':00Z', '2026-12-20T10:00:00Z');
    end;
    Rig.Fake.Reply(200, PageJson(Items, False));
    for I := 1 to 4 do
      Rig.Fake.Reply(200, ConsignmentJson('shp_' + Int64ToText(I), 'ready', 'fv_1', 'S-1', GoodLines));
    Rig.Fake.Reply(200, ExportJson('exported'));
    Check(not Rig.Worker.WorkPoll, 'three shipments failed');
    Check(not Contains(Rig.Worker.Messages, 'Work pass stopped'), 'but the ERP failing is not Trackberry being down');
    CheckEqualInt(1, Rig.Erp.RecordCount, 'the fourth was imported');
  finally
    Rig.Free;
  end;
end;

function Letters(Count: Integer): string;
var
  I: Integer;
begin
  Result := '';
  for I := 1 to Count do
    Result := Result + 'x';
end;

procedure TestErrorAndMessageCaps;
var
  Rig: TRig;
  Body: string;
begin
  Rig := TRig.Create;
  try
    Rig.Erp.ManyErrors := 501;
    Rig.Fake.Reply(200, PageJson(Shipment1('2026-12-01T09:58:00Z'), False));
    Rig.Fake.Reply(200, ConsignmentJson('shp_1', 'ready', 'fv_1', 'S-1', GoodLines));
    Rig.Fake.Reply(201, ReportBody);
    Check(Rig.Worker.WorkPoll, 'reported errors are not a failure');
    Body := Rig.Fake.Seen[2].Body;
    CheckEqualInt(500, CountOf(Body, '"code":"other"'), 'at most 500 errors are sent');
    CheckEqualInt(500, CountOf(Body, '"message":"'), 'one message each');
    Check(Contains(Body, '"message":"' + Letters(500) + '"'), 'a message is cut to 500 characters');
    Check(Contains(Rig.Worker.Messages, 'leaving out 1'), 'the log says how many were left out');
  finally
    Rig.Free;
  end;
end;

procedure TestSupplierCodeComesFromTheConsignment;
var
  Rig: TRig;
  R: TErpRecord;
begin
  Rig := TRig.Create;
  try
    // the listed shipment says nothing about the supplier: the consignment's code is stored
    Rig.Fake.Reply(200, PageJson(Shipment1('2026-12-01T09:58:00Z'), False));
    Rig.Fake.Reply(200, ConsignmentJson('shp_1', 'ready', 'fv_1', 'S-1', GoodLines));
    Rig.Fake.Reply(200, ExportJson('exported'));
    Rig.Worker.WorkPoll;
    R := Rig.Erp.Find('shp_1');
    try
      CheckEqualStr('S-1', R.SupplierCode, 'stored on create');
    finally
      R.Free;
    end;
    Rig.Restart;
    Rig.Advance(5);
    Rig.Fake.Reply(200, PageJson(Shipment1('2026-12-01T10:02:00Z'), False));
    Rig.Fake.Reply(200, ConsignmentJson('shp_1', 'changed_since_export', 'fv_2', 'S-2', GoodLines));
    Rig.Fake.Reply(200, ExportJson('exported'));
    Rig.Worker.WorkPoll;
    R := Rig.Erp.Find('shp_1');
    try
      CheckEqualStr('S-2', R.SupplierCode, 'and on update');
    finally
      R.Free;
    end;
  finally
    Rig.Free;
  end;
end;

procedure TestCursorsAreTakenBeforeThePass;
var
  Rig: TRig;
  Before: TDateTime;
begin
  Rig := TRig.Create;
  try
    Rig.Erp.Clock := Rig.Clock;  // a minute passes at every ERP lookup
    Rig.Fake.Reply(200, PageJson(Shipment1('2026-12-01T09:58:00Z'), False));
    Rig.Fake.Reply(200, ConsignmentJson('shp_1', 'ready', 'fv_1', 'S-1', GoodLines));
    Rig.Fake.Reply(200, ExportJson('exported'));
    Check(Rig.Worker.WorkPoll, 'the pass finished');
    Check(Rig.Clock.Value > StartTime, 'time passed during the pass');
    CheckEqualFloat(StartTime, Rig.State.WorkCursor, 'the work cursor is the time before the first request');
    CheckEqualFloat(StartTime, Rig.State.DatesCursor, 'the first dates cursor was set before the work poll');
    Before := Rig.Clock.Value;
    Rig.Fake.Reply(200, PageJson(ShipmentJson('shp_1', '2026-12-01T10:20:00Z', '2026-12-22T10:00:00Z'), False));
    Check(Rig.Worker.DatesPoll, 'the dates pass finished');
    CheckEqualFloat(Before, Rig.State.DatesCursor, 'the dates cursor is the time before the pass');
  finally
    Rig.Free;
  end;
end;

procedure BlockWrites(Rig: TRig);
begin
  // a directory where the temporary file would go: every real write fails
  CreateDir(Rig.ErpFile + '.tmp');
end;

procedure UnblockWrites(Rig: TRig);
begin
  RemoveDir(Rig.ErpFile + '.tmp');
end;

function RaisesOnWrite(Rig: TRig; Which: Integer): Boolean;
var
  S: TShipment;
  C: TErpConsignment;
  SN, CN: TJsonNode;
  R: TErpRecord;
begin
  Result := False;
  SN := TJsonNode.Parse(ShipmentJson('shp_1', '2026-12-01T09:58:00Z', '2026-12-22T10:00:00Z'));
  CN := TJsonNode.Parse(ConsignmentJson('shp_1', 'ready', 'fv_1', 'S-1', GoodLines));
  S := TShipment.FromJson(SN);
  C := TErpConsignment.FromJson(CN);
  try
    BlockWrites(Rig);
    try
      try
        R := Rig.Erp.Find('shp_1');
        try
          case Which of
            0: Rig.Erp.CreateRecord(S, C).Free;
            1: Rig.Erp.UpdateRecord(R, S, C);
            2: Rig.Erp.UpdateDates(R, S);
            3: Rig.Erp.MarkRecorded(R);
          end;
        finally
          R.Free;
        end;
      except
        on E: Exception do
          Result := True;
      end;
    finally
      UnblockWrites(Rig);
    end;
  finally
    C.Free;
    S.Free;
    CN.Free;
    SN.Free;
  end;
end;

procedure TestFailedSaveLeavesMemoryAndDiskAlike;
var
  Rig: TRig;
  Again: TDemoErp;
  R: TErpRecord;
  Which: Integer;
begin
  Rig := TRig.Create;
  try
    // create: the record must not exist, here or after a restart
    Check(RaisesOnWrite(Rig, 0), 'a create whose save fails raises');
    CheckEqualInt(0, Rig.Erp.RecordCount, 'and the same instance does not hold the record');
    Again := TDemoErp.Create(Rig.ErpFile);
    try
      CheckEqualInt(0, Again.RecordCount, 'nor does a restarted ERP');
    finally
      Again.Free;
    end;

    // the others, on a record that exists (pending, ETA 2026-12-20)
    Seed(Rig, Shipment1('2026-12-01T09:00:00Z'), ConsignmentJson('shp_1', 'ready', 'fv_old', 'S-0', GoodLines), False);
    for Which := 1 to 3 do
    begin
      Check(RaisesOnWrite(Rig, Which), 'a write whose save fails raises (' + Int64ToText(Which) + ')');
      R := Rig.Erp.Find('shp_1');
      try
        CheckEqualStr('fv_old', R.FiguresVersion, 'the same instance still holds the old version');
        CheckEqualStr('2026-12-20', R.Eta, 'and the old ETA');
        Check(not R.Recorded, 'and is still pending');
        CheckEqualStr('S-0', R.SupplierCode, 'and the old supplier');
      finally
        R.Free;
      end;
      Again := TDemoErp.Create(Rig.ErpFile);
      try
        R := Again.Find('shp_1');
        try
          CheckEqualStr('fv_old', R.FiguresVersion, 'a restart sees the old version too');
          CheckEqualStr('2026-12-20', R.Eta, 'and the old ETA');
          Check(not R.Recorded, 'and pending');
        finally
          R.Free;
        end;
      finally
        Again.Free;
      end;
    end;
  finally
    Rig.Free;
  end;
end;

procedure TestUpdateDatesIsSaved;
var
  Rig: TRig;
  Again: TDemoErp;
  R: TErpRecord;
  S: TShipment;
  SN: TJsonNode;
begin
  Rig := TRig.Create;
  try
    Seed(Rig, Shipment1('2026-12-01T09:00:00Z'), ConsignmentJson('shp_1', 'ready', 'fv_1', 'S-1', GoodLines), True);
    SN := TJsonNode.Parse(ShipmentJson('shp_1', '2026-12-01T09:58:00Z', '2026-12-22T10:00:00Z'));
    S := TShipment.FromJson(SN);
    R := Rig.Erp.Find('shp_1');
    try
      Check(Rig.Erp.UpdateDates(R, S), 'the dates changed');
      Check(not Rig.Erp.UpdateDates(R, S), 'the same dates change nothing');
    finally
      R.Free;
      S.Free;
      SN.Free;
    end;
    Again := TDemoErp.Create(Rig.ErpFile);
    try
      R := Again.Find('shp_1');
      try
        CheckEqualStr('2026-12-22', R.Eta, 'a restarted ERP has the new ETA');
      finally
        R.Free;
      end;
    finally
      Again.Free;
    end;
  finally
    Rig.Free;
  end;
end;

procedure TestRealSaveFailureInAPass;
var
  Rig: TRig;
begin
  Rig := TRig.Create;
  try
    BlockWrites(Rig);
    try
      Rig.Fake.Reply(200, PageJson(Shipment1('2026-12-01T09:58:00Z'), False));
      Rig.Fake.Reply(200, ConsignmentJson('shp_1', 'ready', 'fv_1', 'S-1', GoodLines));
      Check(not Rig.Worker.WorkPoll, 'the shipment failed');
      Check(Contains(Rig.Worker.Messages, 'the ERP failed'), 'logged as the ERP');
      CheckEqualInt(0, ExportCount(Rig), 'and nothing was exported to Trackberry');
    finally
      UnblockWrites(Rig);
    end;
    CheckEqualInt(0, Rig.Erp.RecordCount, 'no record');
    Rig.Restart;
    Check(Rig.State.IsWaiting('shp_1'), 'the shipment is kept');
  finally
    Rig.Free;
  end;
end;

function StateRaises(Rig: TRig; const Text: string): Boolean;
var
  Again: TWorkerState;
begin
  WriteTextFileAtomic(Rig.StateFile, Text);
  Result := False;
  try
    Again := TWorkerState.Create(Rig.StateFile);
    Again.Free;
  except
    on E: EWorkerFileError do
      Result := Contains(ErrorMessage(E), 'state.json');
  end;
end;

function ErpWith(const Next, IdA, RefA, IdB, RefB: string): string;
  function Rec(const Id, Ref: string): string;
  begin
    Result := '{"shipment_id":"' + Id + '","erp_reference":"' + Ref + '","figures_version":"fv_1",' +
      '"supplier_code":"S-1","recorded":true,"eta":"2026-12-20","etd":"2026-12-01",' +
      '"origin_port":"ESVLC","destination_port":"NLRTM","lines":[]}';
  end;
begin
  Result := '{' + Next + ',"records":[' + Rec(IdA, RefA) + ',' + Rec(IdB, RefB) + ']}';
end;

function ErpRaises(Rig: TRig; const Text: string): Boolean;
var
  Again: TDemoErp;
begin
  WriteTextFileAtomic(Rig.ErpFile, Text);
  Result := False;
  try
    Again := TDemoErp.Create(Rig.ErpFile);
    Again.Free;
  except
    on E: EWorkerFileError do
      Result := Contains(ErrorMessage(E), 'erp.json');
  end;
end;

procedure TestDamagedFilesStopTheWorker;
var
  Rig: TRig;
  Fresh: TWorkerState;
  FreshErp: TDemoErp;
begin
  Rig := TRig.Create;
  try
    Check(StateRaises(Rig, ''), 'an empty state file');
    Check(StateRaises(Rig, '[]'), 'an array');
    Check(StateRaises(Rig, 'null'), 'null');
    Check(StateRaises(Rig, '{}'), 'an empty object');
    Check(StateRaises(Rig, '{"work_cursor":"yesterday","dates_cursor":null,"seen":{},"waiting":[]}'), 'a bad cursor');
    Check(StateRaises(Rig, '{"work_cursor":null,"dates_cursor":null,"seen":{}}'), 'a missing key');
    Check(StateRaises(Rig, '{"work_cursor":null,"dates_cur'), 'a truncated file');
    Check(ErpRaises(Rig, ''), 'an empty ERP file');
    Check(ErpRaises(Rig, '[]'), 'an array');
    Check(ErpRaises(Rig, '{}'), 'an empty object');
    Check(ErpRaises(Rig, '{"next":1,"records":[{}]}'), 'a record with nothing in it');
    Check(ErpRaises(Rig, ErpWith('"next":3', 'shp_1', 'DEMO-0001', 'shp_1', 'DEMO-0002')), 'a duplicate shipment_id');
    Check(ErpRaises(Rig, ErpWith('"next":3', '', 'DEMO-0001', 'shp_2', 'DEMO-0002')), 'an empty shipment_id');
    Check(ErpRaises(Rig, ErpWith('"next":2', 'shp_1', 'DEMO-0001', 'shp_2', 'DEMO-0002')), 'next not above every number in use');
    Check(StateRaises(Rig, '{"work_cursor":null,"dates_cursor":null,"seen":{"shp_1":"soon"},"waiting":[]}'), 'a seen value that is not a date');
    DeleteFile(Rig.StateFile);
    DeleteFile(Rig.ErpFile);
    Fresh := TWorkerState.Create(Rig.StateFile);
    FreshErp := TDemoErp.Create(Rig.ErpFile);
    try
      CheckEqualInt(0, FreshErp.RecordCount, 'a missing file is a first run');
      CheckEqualInt(0, Fresh.SeenCount, 'for the state too');
    finally
      FreshErp.Free;
      Fresh.Free;
    end;
  finally
    Rig.Free;
  end;
end;

procedure TestStopRequested;
var
  Rig: TRig;
begin
  Rig := TRig.Create;
  try
    Rig.Worker.StopCheck := StopAfterSome;
    GStopAfter := 2;  // the start of the pass and the first shipment
    GStopCalls := 0;
    Rig.Fake.Reply(200, PageJson(Shipment1('2026-12-01T09:58:00Z') + ',' +
      ShipmentJson('shp_2', '2026-12-01T09:59:00Z', '2026-12-20T10:00:00Z'), False));
    Rig.Fake.Reply(200, ConsignmentJson('shp_1', 'ready', 'fv_1', 'S-1', GoodLines));
    Rig.Fake.Reply(200, ExportJson('exported'));
    Check(Rig.Worker.WorkPoll, 'a stopped pass is not a failure');
    CheckEqualInt(1, Rig.Erp.RecordCount, 'the shipment in hand was finished');
    CheckEqualInt(1, ConsignmentReads(Rig), 'the next one was not started');
    CheckEqualFloat(0, Rig.State.WorkCursor, 'the cursor is left alone');
    Check(Rig.State.IsSeen('shp_1', '2026-12-01T09:58:00Z'), 'what was done is kept');
    // asked before the first poll: nothing happens at all
    GStopCalls := 100;
    CheckEqualInt(3, Rig.Fake.SeenCount, 'baseline');
    Check(Rig.Worker.WorkPoll, 'stopped before it starts');
    Check(Rig.Worker.DatesPoll, 'also for the dates poll');
    CheckEqualInt(3, Rig.Fake.SeenCount, 'no request was made');
  finally
    Rig.Free;
  end;
end;

procedure TestArchivedWaitingShipment;
var
  Rig: TRig;
  Archived: string;
begin
  Archived := '{"object":"shipment","id":"shp_1","archived":true,"updated_at":"2026-12-01T09:58:00Z"}';
  // with an ERP record: flagged for a person
  Rig := TRig.Create;
  try
    Seed(Rig, Shipment1('2026-12-01T09:00:00Z'), ConsignmentJson('shp_1', 'ready', 'fv_1', 'S-1', GoodLines), False);
    Rig.State.AddWaiting('shp_1');
    Rig.State.Save;
    Rig.Fake.Reply(200, PageJson('', False));
    Rig.Fake.Reply(200, Archived);
    Check(Rig.Worker.WorkPoll, 'finished');
    CheckEqualInt(2, Rig.Fake.SeenCount, 'nothing was read or exported for it');
    Check(Contains(Rig.Worker.Messages, 'archived'), 'logged');
    Check(Contains(Rig.Worker.Messages, 'check it by hand'), 'and the ERP record is flagged');
    Check(not Rig.State.IsWaiting('shp_1'), 'done');
  finally
    Rig.Free;
  end;
  // without one
  Rig := TRig.Create;
  try
    Rig.State.AddWaiting('shp_1');
    Rig.State.Save;
    Rig.Fake.Reply(200, PageJson('', False));
    Rig.Fake.Reply(200, Archived);
    Check(Rig.Worker.WorkPoll, 'finished');
    CheckEqualInt(0, Rig.Erp.RecordCount, 'nothing created');
    Check(not Rig.State.IsWaiting('shp_1'), 'done');
  finally
    Rig.Free;
  end;
end;

procedure TestExportedWithoutRecordIsWarnedAbout;
var
  Rig: TRig;
begin
  Rig := TRig.Create;
  try
    Rig.State.AddWaiting('shp_1');
    Rig.State.Save;
    Rig.Fake.Reply(200, PageJson('', False));
    Rig.Fake.Reply(200, Shipment1('2026-12-01T09:58:00Z'));
    Rig.Fake.Reply(200, ConsignmentJson('shp_1', 'exported', 'fv_1', 'S-1', GoodLines));
    Check(Rig.Worker.WorkPoll, 'finished');
    Check(Contains(Rig.Worker.Messages, 'exported in Trackberry but the ERP has no record'), 'a warning, never silent');
    Check(not Rig.State.IsWaiting('shp_1'), 'done');
    CheckEqualInt(0, Rig.Erp.RecordCount, 'nothing created');
  finally
    Rig.Free;
  end;
end;

procedure TestValidateFollowsTheConsignmentSupplier;
var
  Rig: TRig;
begin
  Rig := TRig.Create;
  try
    // a listed shipment that is minutes old cannot give the supplier code: the consignment does
    Rig.Fake.Reply(200, PageJson(Shipment1('2026-12-01T09:58:00Z'), False));
    Rig.Fake.Reply(200, ConsignmentJson('shp_1', 'ready', 'fv_1', '', GoodLines));
    Rig.Fake.Reply(201, ReportBody);
    Rig.Worker.WorkPoll;
    Check(Contains(Rig.Fake.Seen[2].Body, 'unknown_supplier'), 'no supplier code on the consignment');
    Check(not Contains(Rig.Fake.Seen[2].Body, 'packing_line_id'), 'an error about the whole shipment carries no line');
    Check(not Contains(Rig.Fake.Seen[2].Body, 'article_code'), 'and no article codes');
  finally
    Rig.Free;
  end;
end;

procedure TestOffsetsOutsideTheRangeAreUtc;
var
  Utc: TDateTime;
begin
  Utc := EncodeDate(2026, 12, 21) + EncodeTime(23, 30, 0, 0);
  CheckEqualStr('2026-12-21', PortDate(Utc, '+99:99'), 'a huge offset is UTC');
  CheckEqualStr('2026-12-21', PortDate(Utc, '+14:60'), 'minutes over 59 are UTC');
  CheckEqualStr('2026-12-22', PortDate(Utc, '+14:00'), 'the largest real offset');
end;

procedure RunErpWorkerTests;
begin
  RunTest('erp worker: a ready shipment is created and exported', TestReadyShipmentIsImported);
  RunTest('erp worker: a pending export after a crash only exports', TestPendingExportAfterCrash);
  RunTest('erp worker: a pending export answered changed_since_export is read again', TestPendingExportChanged);
  RunTest('erp worker: a pending export answered unknown_figures_version is read again', TestPendingExportUnknownVersion);
  RunTest('erp worker: changed_since_export updates lines by packing_line_id', TestChangedSinceExportUpdatesLines);
  RunTest('erp worker: changed_since_export without a record creates nothing', TestChangedSinceExportWithoutRecord);
  RunTest('erp worker: validation errors are reported together', TestValidationErrorsAreReportedTogether);
  RunTest('erp worker: the overlap, the cursor and seen', TestOverlapAndSeen);
  RunTest('erp worker: two pages', TestTwoPages);
  RunTest('erp worker: a server error does not hold the cursor', TestServerErrorDoesNotHoldTheCursor);
  RunTest('erp worker: not ready waits and comes back, keys are never reused', TestNotReadyWaitsAndComesBack);
  RunTest('erp worker: a 401 stops the worker', TestAuthenticationErrorStopsTheWorker);
  RunTest('erp worker: another 400 is retried next pass', TestOtherClientErrorsAreRetriedNextPass);
  RunTest('erp worker: a deleted shipment is left to a person', TestDeletedShipmentIsLeftToAPerson);
  RunTest('erp worker: the dates poll', TestDatesPoll);
  RunTest('erp worker: the date at the port', TestPortDate);
  RunTest('erp worker: files are replaced and read back', TestFilesAreReplacedAndReloaded);
  RunTest('erp worker: the state forgets old entries', TestStateForgetsOldEntries);
  RunTest('erp worker: a confirmed shipment is found without being listed', TestConfirmedShipmentIsFoundWithoutBeingListed);
  RunTest('erp worker: one failing shipment does not block the others', TestOneFailingShipmentDoesNotBlockTheOthers);
  RunTest('erp worker: three server errors in a row end the pass', TestApiDownEndsThePass);
  RunTest('erp worker: a 429 ends the pass', TestRateLimitEndsThePass);
  RunTest('erp worker: an ERP failure does not kill the worker', TestErpFailureDoesNotKillTheWorker);
  RunTest('erp worker: a 401 or 403 in the middle stops the worker', TestTokenErrorsInTheMiddleStopTheWorker);
  RunTest('erp worker: changed_since_export after a create is handled later', TestChangedAfterCreateIsHandledLater);
  RunTest('erp worker: unknown_figures_version after a create is retried', TestUnknownVersionAfterCreateIsRetried);
  RunTest('erp worker: a crash before MarkRecorded is repaired', TestCrashBeforeMarkRecorded);
  RunTest('erp worker: a gone waiting shipment is left to a person', TestGoneWaitingShipment);
  RunTest('erp worker: a failed dates pass keeps its cursor', TestFailedDatesPassKeepsItsCursor);
  RunTest('erp worker: a missing box count is reported', TestMissingBoxCountIsInvalid);
  RunTest('erp worker: an always failing shipment never holds the cursor', TestAlwaysFailingShipmentNeverHoldsTheCursor);
  RunTest('erp worker: failed shipments go to the end of the waiting list', TestFailedShipmentsGoToTheEnd);
  RunTest('erp worker: a healthy waiting shipment is imported after bad ones', TestHealthyShipmentAfterBadOnesIsImported);
  RunTest('erp worker: a healthy listed shipment is imported beside bad ones', TestHealthyShipmentListedWithBadOnesIsImported);
  RunTest('erp worker: a shipment done before a 429 is not read again', TestFirstDoneThenRateLimitIsNotReadAgain);
  RunTest('erp worker: failure counts start over after a success', TestStrikesStartOverAfterASuccess);
  RunTest('erp worker: ERP failures are not Trackberry being down', TestErpFailuresAreNotTrackberryBeingDown);
  RunTest('erp worker: 500 errors and 500 characters at most', TestErrorAndMessageCaps);
  RunTest('erp worker: the supplier code comes from the consignment', TestSupplierCodeComesFromTheConsignment);
  RunTest('erp worker: the cursors are taken before the pass', TestCursorsAreTakenBeforeThePass);
  RunTest('erp worker: a failed save leaves memory and disk alike', TestFailedSaveLeavesMemoryAndDiskAlike);
  RunTest('erp worker: UpdateDates is saved', TestUpdateDatesIsSaved);
  RunTest('erp worker: a real save failure inside a pass', TestRealSaveFailureInAPass);
  RunTest('erp worker: damaged files stop the worker', TestDamagedFilesStopTheWorker);
  RunTest('erp worker: a requested stop ends the pass', TestStopRequested);
  RunTest('erp worker: an archived waiting shipment is not imported', TestArchivedWaitingShipment);
  RunTest('erp worker: exported in Trackberry without an ERP record is warned about', TestExportedWithoutRecordIsWarnedAbout);
  RunTest('erp worker: no supplier is an error about the shipment', TestValidateFollowsTheConsignmentSupplier);
  RunTest('erp worker: offsets outside the range are UTC', TestOffsetsOutsideTheRangeAreUtc);
end;

end.
