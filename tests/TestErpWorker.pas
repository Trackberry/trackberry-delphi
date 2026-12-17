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
  {$IFDEF FPC}SysUtils{$ELSE}System.SysUtils, System.IOUtils{$ENDIF},
  Trackberry.Runtime.Json, Trackberry.Runtime.Types, Trackberry.Models, Trackberry.Client,
  ErpWorker.Erp, ErpWorker.DemoErp, ErpWorker.State, ErpWorker.Sync, TestHarness, TestSupport;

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

  { A demo ERP that fails on demand, the way an integrator's database can. }
  TFailingErp = class(TDemoErp)
  public
    FailCreate: Boolean;
    FailMark: Boolean;
    FailDates: Boolean;
    function CreateRecord(Shipment: TShipment; Consignment: TErpConsignment): TErpRecord; override;
    function UpdateDates(ARecord: TErpRecord; Shipment: TShipment): Boolean; override;
    procedure MarkRecorded(ARecord: TErpRecord); override;
  end;

  TTestClock = class(TClock)
  public
    Value: TDateTime;
    function Now: TDateTime; override;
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

function TFailingErp.CreateRecord(Shipment: TShipment; Consignment: TErpConsignment): TErpRecord;
begin
  if FailCreate then
  begin
    FailCreate := False;  // once: the next shipment must still import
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
    Int64ToText(Round(Frac(SysUtils.Now) * 86400000)) + '-' + Int64ToText(GFolders);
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

procedure TestServerErrorKeepsTheCursor;
var
  Rig: TRig;
  Before, I: Integer;
begin
  Rig := TRig.Create;
  try
    Rig.State.WorkCursor := StartTime;
    Rig.Advance(10);
    Rig.Fake.Reply(200, PageJson(Shipment1('2026-12-01T10:02:00Z') + ',' +
      ShipmentJson('shp_2', '2026-12-01T10:03:00Z', '2026-12-20T10:00:00Z'), False));
    Rig.Fake.Reply(200, ConsignmentJson('shp_1', 'ready', 'fv_1', 'S-1', GoodLines));
    Rig.Fake.Reply(200, ExportJson('exported'));
    // the client tries a 503 four times; the last answer repeats
    for I := 1 to 4 do
      Rig.Fake.Reply(503, ServerErrorBody);
    Check(not Rig.Worker.WorkPoll, 'the pass was cut short');
    CheckEqualInt(7, Rig.Fake.SeenCount, 'list, shp_1 (2), shp_2 four tries');
    CheckEqualFloat(StartTime, Rig.State.WorkCursor, 'the cursor did not move');
    Check(Rig.State.IsSeen('shp_1', '2026-12-01T10:02:00Z'), 'the finished shipment is remembered');
    Check(Contains(Rig.Worker.Messages, 'request'), 'the error is logged with its request id field');

    // Next pass, as a new run: the state is read from the disk. The same list; shp_1 is skipped,
    // shp_2 is done
    Rig.Restart;
    Rig.Fake.Reply(200, PageJson(Shipment1('2026-12-01T10:02:00Z') + ',' +
      ShipmentJson('shp_2', '2026-12-01T10:03:00Z', '2026-12-20T10:00:00Z'), False));
    Rig.Fake.Reply(200, ConsignmentJson('shp_2', 'ready', 'fv_1', 'S-1', GoodLines));
    Rig.Fake.Reply(200, ExportJson('exported'));
    Before := Rig.Fake.SeenCount;
    Rig.Advance(5);
    Check(Rig.Worker.WorkPoll, 'the next pass finished');
    CheckEqualInt(3, Rig.Fake.SeenCount - Before, 'a list and shp_2 only');
    CheckEqualInt(2, Rig.Erp.RecordCount, 'both shipments were imported once');
    CheckEqualFloat(StartTime + 15 / (24 * 60), Rig.State.WorkCursor, 'the cursor moved');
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
    Rig.Fake.Reply(200, ExportJson('exported'));
    Check(Rig.Worker.WorkPoll, 'the later pass finished');
    CheckEqualInt(5, Rig.Fake.SeenCount, 'list and export');
    CheckEqualInt(2, ExportCount(Rig), 'two exports of the same version');
    R := Rig.Erp.Find('shp_1');
    try
      Check(R.Recorded, 'recorded now');
    finally
      R.Free;
    end;
    // 13: an Idempotency-Key is never reused for the second export of the same version
    Check(Rig.Fake.Seen[2].Headers.Has('Idempotency-Key'), 'the first export has a key');
    Check(Rig.Fake.Seen[4].Headers.Has('Idempotency-Key'), 'the second export has a key');
    Check(Rig.Fake.Seen[2].Headers.Value('Idempotency-Key') <> Rig.Fake.Seen[4].Headers.Value('Idempotency-Key'),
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
    CheckEqualFloat(StartTime, Rig.State.WorkCursor, 'the cursor is held');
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
  I, Reads: Integer;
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
    CheckEqualFloat(StartTime, Rig.State.WorkCursor, 'the cursor kept its previous value');
    Check(Contains(Rig.Worker.Messages, 'shp_1 failed'), 'the failure is logged with the id');
    Rig.Restart;
    Rig.Advance(5);
    Rig.Fake.Reply(200, PageJson(Shipment1('2026-12-01T10:02:00Z') + ',' +
      ShipmentJson('shp_2', '2026-12-01T10:03:00Z', '2026-12-20T10:00:00Z'), False));
    Rig.Fake.Reply(200, ConsignmentJson('shp_1', 'ready', 'fv_1', 'S-1', GoodLines));
    Rig.Fake.Reply(200, ExportJson('exported'));
    Check(Rig.Worker.WorkPoll, 'the next pass finished');
    Reads := 0;
    for I := 4 to Rig.Fake.SeenCount - 1 do
      if Contains(Rig.Fake.Seen[I].Path, 'shp_2') then
        Inc(Reads);
    CheckEqualInt(0, Reads, 'only the first shipment is retried');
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
    Rig.Erp.FailCreate := True;  // fails for the first shipment only
    Rig.Fake.Reply(200, PageJson(Shipment1('2026-12-01T09:58:00Z') + ',' +
      ShipmentJson('shp_2', '2026-12-01T09:58:00Z', '2026-12-20T10:00:00Z'), False));
    Rig.Fake.Reply(200, ConsignmentJson('shp_1', 'ready', 'fv_1', 'S-1', GoodLines));
    Rig.Fake.Reply(200, ConsignmentJson('shp_2', 'ready', 'fv_1', 'S-1', GoodLines));
    Rig.Fake.Reply(200, ExportJson('exported'));
    Check(not Rig.Worker.WorkPoll, 'a failed shipment makes a failed pass');
    Check(Contains(Rig.Worker.Messages, 'the ERP or this machine failed'), 'logged as the ERP failing, not the network');
    Check(Contains(Rig.Worker.Messages, 'disk full'), 'with its message');
    CheckEqualInt(1, Rig.Erp.RecordCount, 'the second shipment was imported');
    Check(Rig.State.IsWaiting('shp_1'), 'the first is kept for the next pass');
    Rig.Restart;
    Rig.Advance(5);
    Rig.Fake.Reply(200, PageJson(Shipment1('2026-12-01T09:58:00Z') + ',' +
      ShipmentJson('shp_2', '2026-12-01T09:58:00Z', '2026-12-20T10:00:00Z'), False));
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
begin
  with TRig.Create do
  try
    State.WorkCursor := StartTime;
    Advance(10);
    Fake.Reply(200, PageJson(Shipment1('2026-12-01T10:02:00Z'), False));
    Fake.Reply(200, ConsignmentJson('shp_1', 'ready', 'fv_1', 'S-1', GoodLines));
    Fake.Reply(400, UnknownVersionBody);
    Check(not Worker.WorkPoll, 'a retry is a failed pass');
    CheckEqualFloat(StartTime, State.WorkCursor, 'the cursor is held');
    Check(State.IsWaiting('shp_1'), 'and the shipment is kept');
  finally
    Free;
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
  RunTest('erp worker: a server error keeps the cursor', TestServerErrorKeepsTheCursor);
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
end;

end.
