{$IFDEF FPC}{$MODE DELPHIUNICODE}{$H+}{$ENDIF}
unit ErpWorker.Sync;

{ The sync loop between Trackberry and an ERP, as two polls:

  WorkPoll   imports what is ready (and re-imports what changed after an import), one shipment
             at a time, and tells Trackberry with erp_export, or with erp_import_failed when
             the ERP cannot take it.
  DatesPoll  keeps the ETA, ETD and port codes of what was already imported current. It never
             exports anything.

  Everything the ERP does goes through TErp (ErpWorker.Erp); everything about "which shipments
  are still to do" is in TWorkerState (ErpWorker.State). Time comes from a TClock so tests
  control it.

  Why the polls overlap. A list asks for updated_after = cursor - 5 minutes, not the cursor: a
  shipment saved a moment before the last pass started can become visible a moment later, and
  asking for exactly the cursor would miss it. The overlap lists some shipments twice, which is
  harmless because a shipment is skipped only when its updated_at is the one already processed.

  The cursor moves whenever a whole pass finished, so a pass that failed half-way never loses a
  shipment: the next pass lists it again, and the ones already done are skipped. A pass that was
  cut short (the list failed, a 429, Trackberry down, a stop was asked for) leaves it where it was.

  The list is not enough, though. The server does not change a shipment's updated_at when an
  admin confirms its figures, so a shipment that is waiting for that would never be listed
  again. Every shipment the worker starts on goes into the state's waiting list (just before it
  writes to the ERP) and leaves it only when it is done; every work pass looks at the whole list,
  listed or not, by id. A shipment that failed moves to the end of the list, and a listed shipment
  that is already in it is left to that phase, so shipments that always fail cannot keep the
  healthy ones from being looked at.

  One shipment never blocks the others: whatever goes wrong with it (an error from Trackberry, or
  from your TErp, whichever exception type it is) is logged and it is tried again next pass. Only a 401 or 403 stops the worker,
  and a failed list, a 429, or three shipments in a row failing because Trackberry is down end
  the pass early, with the cursor where it was.

  Memory: the client, the ERP, the state and the clock are yours; the worker frees none of them. }

interface

uses
  {$IFDEF FPC}SysUtils, Generics.Collections{$ELSE}System.SysUtils, System.Generics.Collections{$ENDIF},
  Trackberry.Models, Trackberry.Client, ErpWorker.Erp, ErpWorker.State;

type
  { The time source: UTC. Tests replace it. }
  TClock = class
  public
    function Now: TDateTime; virtual;
  end;

  { What one shipment came to in a work pass.
      soDone     finished (imported, reported, or nothing to do): remember it as seen.
      soWaiting  Trackberry is not ready for it yet, or it changed again while we imported it.
                 It is kept in the waiting list and read again by id every pass.
      soRetry    something is off that may fix itself (the figures moved while we worked, a
                 400 from the API): kept in the waiting list too, moved to its end. The pass
                 is then not clean, but the cursor still advances. }
  TShipmentOutcome = (soDone, soWaiting, soRetry);

  { How erp_export ended, as far as the worker cares. }
  TExportResult = (xrExported, xrChangedSinceExport, xrNotReady, xrUnknownVersion);

  TShipmentHandler = procedure(Shipment: TShipment) of object;

  { Several shipments in a row failed because Trackberry did not answer: stop the pass. }
  EApiDown = class(Exception);

  { A stop was asked for: the pass ends where it is, its cursor untouched. }
  EStopRequested = class(Exception);

  { Whether the program was asked to stop (Ctrl+C, SIGTERM). Called before each shipment. }
  TStopCheck = function: Boolean;

  TErpWorker = class
  private
    FClient: TTrackberryClient;
    FErp: TErp;
    FState: TWorkerState;
    FClock: TClock;
    FRetry: Boolean;
    FDatesRetry: Boolean;
    FStrikes: Integer;
    FDown: Boolean;
    FStopCheck: TStopCheck;
    FSafeErp: TErp;
    FProcessed: TArray<string>;
    procedure EnsureDatesCursor;
    procedure CheckStop;
    procedure Walk(const Statuses: array of string; HasAfter: Boolean; After: TDateTime;
      Handler: TShipmentHandler);
    procedure HandleWork(Shipment: TShipment);
    procedure Handle(const Id: string; Shipment: TShipment);
    procedure FlagRecord(const Id: string);
    function WasProcessed(const Id: string): Boolean;
    procedure HandleDates(Shipment: TShipment);
    function Guarded(const Id: string; Shipment: TShipment; out UpdatedAt: string): TShipmentOutcome;
    function ProcessSafely(const Id: string; Shipment: TShipment; out UpdatedAt: string): TShipmentOutcome;
    function ProcessShipment(Shipment: TShipment): TShipmentOutcome;
    function Import(Shipment: TShipment; Consignment: TErpConsignment;
      ARecord: TErpRecord): TShipmentOutcome;
    function ReportErrors(const ShipmentId: string; Errors: TObjectList<TErpError>): TShipmentOutcome;
    function ExportRecord(ARecord: TErpRecord): TExportResult;
  protected
    { One line of progress; the default writes to the console. }
    procedure Log(const Msg: string); virtual;
  public
    constructor Create(AClient: TTrackberryClient; AErp: TErp; AState: TWorkerState; AClock: TClock);
    destructor Destroy; override;
    { Optional: asked before each shipment; True ends the pass (cursor unchanged, no failure). }
    property StopCheck: TStopCheck read FStopCheck write FStopCheck;
    { Lists what is ready or changed since export, processes it, then looks at every shipment
      still waiting. True when the pass finished (or was stopped on request) and no shipment
      failed (a shipment that waits for Trackberry, or whose errors were reported, is not a
      failure). False when the pass was cut short (a failed list, 429, Trackberry down) or some
      shipment failed: it is tried again by the next pass. A 401 or 403 is raised: retrying cannot fix a token. }
    function WorkPoll: Boolean;
    { Lists what was already exported and refreshes its dates. Same result and errors; an
      exception from the ERP for one shipment holds the cursor and goes on with the next. }
    function DatesPoll: Boolean;
  end;

{ What may pass by itself: rate limits, server errors, no connection. }
function IsTransient(E: Exception): Boolean;

{ The API's error as one log line: status, code, param and the request id to quote to support. }
function DescribeApiError(E: ETrackberryError): string;

implementation

uses
  Trackberry.Runtime.Http, Trackberry.Runtime.Json, Trackberry.Runtime.Types, Trackberry.Api.Shipments,
  Trackberry.Api.ShipmentActions;

const
  { How far before the cursor a list starts (see the unit comment): 5 minutes. }
  Overlap = 5 / (24 * 60);
  PageSize = 100;
  { erp_import_failed takes 1 to 500 errors, each message up to 500 characters. }
  MaxErrors = 500;
  MaxMessage = 500;
  { Failures in a row, each from Trackberry not answering, after which the pass ends. }
  MaxStrikes = 3;

type
  { An exception of the ERP, whatever its type (a database error, an HTTP timeout of the ERP's own
    client...). The worker only ever sees this one from the ERP, so it can never take an ERP
    failure for a stop request or for Trackberry not answering. }
  EErpFailure = class(Exception);

  { Passes every call to the integrator's TErp and turns what it raises into EErpFailure. }
  TSafeErp = class(TErp)
  private
    FInner: TErp;
    procedure Fail(E: Exception);
  public
    constructor Create(AInner: TErp);
    function Find(const ShipmentId: string): TErpRecord; override;
    function Validate(Shipment: TShipment; Consignment: TErpConsignment): TObjectList<TErpError>; override;
    function CreateRecord(Shipment: TShipment; Consignment: TErpConsignment): TErpRecord; override;
    procedure UpdateRecord(ARecord: TErpRecord; Shipment: TShipment; Consignment: TErpConsignment); override;
    function UpdateDates(ARecord: TErpRecord; Shipment: TShipment): Boolean; override;
    procedure MarkRecorded(ARecord: TErpRecord); override;
  end;

constructor TSafeErp.Create(AInner: TErp);
begin
  inherited Create;
  FInner := AInner;
end;

procedure TSafeErp.Fail(E: Exception);
begin
  raise EErpFailure.Create(ErrorText(string(E.ClassName) + ': ' + ErrorMessage(E)));
end;

function TSafeErp.Find(const ShipmentId: string): TErpRecord;
begin
  Result := nil;
  try
    Result := FInner.Find(ShipmentId);
  except
    on E: Exception do
      Fail(E);
  end;
end;

function TSafeErp.Validate(Shipment: TShipment; Consignment: TErpConsignment): TObjectList<TErpError>;
begin
  Result := nil;
  try
    Result := FInner.Validate(Shipment, Consignment);
  except
    on E: Exception do
      Fail(E);
  end;
end;

function TSafeErp.CreateRecord(Shipment: TShipment; Consignment: TErpConsignment): TErpRecord;
begin
  Result := nil;
  try
    Result := FInner.CreateRecord(Shipment, Consignment);
  except
    on E: Exception do
      Fail(E);
  end;
end;

procedure TSafeErp.UpdateRecord(ARecord: TErpRecord; Shipment: TShipment; Consignment: TErpConsignment);
begin
  try
    FInner.UpdateRecord(ARecord, Shipment, Consignment);
  except
    on E: Exception do
      Fail(E);
  end;
end;

function TSafeErp.UpdateDates(ARecord: TErpRecord; Shipment: TShipment): Boolean;
begin
  Result := False;
  try
    Result := FInner.UpdateDates(ARecord, Shipment);
  except
    on E: Exception do
      Fail(E);
  end;
end;

procedure TSafeErp.MarkRecorded(ARecord: TErpRecord);
begin
  try
    FInner.MarkRecorded(ARecord);
  except
    on E: Exception do
      Fail(E);
  end;
end;

function TClock.Now: TDateTime;
begin
  Result := UtcNow;
end;

function DescribeApiError(E: ETrackberryError): string;
begin
  Result := 'HTTP ' + Int64ToText(E.StatusCode) + ' ' + E.Code + ' (param "' + E.Param +
    '", request ' + E.RequestId + '): ' + E.ErrorMessage;
end;

constructor TErpWorker.Create(AClient: TTrackberryClient; AErp: TErp; AState: TWorkerState;
  AClock: TClock);
begin
  inherited Create;
  FClient := AClient;
  FSafeErp := TSafeErp.Create(AErp);
  FErp := FSafeErp;
  FState := AState;
  FClock := AClock;
end;

destructor TErpWorker.Destroy;
begin
  FSafeErp.Free;
  inherited Destroy;
end;

procedure TErpWorker.CheckStop;
begin
  if Assigned(FStopCheck) and FStopCheck() then
    raise EStopRequested.Create(ErrorText('stop requested'));
end;

procedure TErpWorker.Log(const Msg: string);
begin
  WriteLn(FormatIso8601(FClock.Now), ' ', Msg);
  Flush(Output);  // so the log shows up under a service or a redirect
end;

{ Nothing was imported by this worker before its first run, so the dates poll starts there. It
  is set before the work poll runs, and saved, so a crash in the first pass does not lose it. }
procedure TErpWorker.EnsureDatesCursor;
begin
  if FState.DatesCursor = 0 then
  begin
    FState.DatesCursor := FClock.Now;
    FState.Save;
  end;
end;

{ Lists every page of the shipments at these ERP statuses and hands each one to Handler. }
procedure TErpWorker.Walk(const Statuses: array of string; HasAfter: Boolean; After: TDateTime;
  Handler: TShipmentHandler);
var
  Pager: TTrackberryPager;
  Params: TListShipmentsParams;
  Page: TListShipmentsResponse;
  Filter: TArray<string>;
  I: Integer;
  More: Boolean;
begin
  Filter := nil;
  SetLength(Filter, Length(Statuses));
  for I := 0 to High(Statuses) do
    Filter[I] := Statuses[I];
  Pager := TTrackberryPager.Create;
  Params := TListShipmentsParams.Create;
  try
    Params.ErpStatus := Filter;
    Params.Limit := PageSize;
    // No cursor yet means the first run: send no updated_after, so everything waiting comes.
    if HasAfter then
      Params.UpdatedAfter := FormatIso8601(After - Overlap);
    repeat
      if Pager.HasCursor then
        Params.StartingAfter := Pager.Cursor;
      Page := FClient.Shipments.ListShipments(Params);
      try
        for I := 0 to Page.Data.Count - 1 do
          Handler(Page.Data[I]);
        More := Pager.Advance(Page);
      finally
        Page.Free;
      end;
    until not More;
  finally
    Params.Free;
    Pager.Free;
  end;
end;

function IsTransient(E: Exception): Boolean;
begin
  Result := (E is EHttpTransportError) or (E is ETrackberryRateLimitError) or
    ((E is ETrackberryError) and (ETrackberryError(E).StatusCode >= 500));
end;

{ Who failed, in words: an ERP or disk error must not read as network trouble. }
function WhoFailed(E: Exception): string;
begin
  if E is ETrackberryError then
    Result := 'Trackberry answered ' + DescribeApiError(ETrackberryError(E))
  else if E is EHttpTransportError then
    Result := 'no answer from Trackberry (network): ' + ErrorMessage(E)
  else if E is EJsonError then
    Result := 'Trackberry sent an answer that cannot be read: ' + ErrorMessage(E)
  else if E is EErpFailure then
    Result := 'the ERP failed: ' + ErrorMessage(E)
  else
    Result := 'this machine failed (a disk or program error, not Trackberry): ' + string(E.ClassName) + ': ' + ErrorMessage(E);
end;

function TErpWorker.WasProcessed(const Id: string): Boolean;
var
  I: Integer;
begin
  Result := False;
  for I := 0 to High(FProcessed) do
    if FProcessed[I] = Id then
      Result := True;
end;

function TErpWorker.WorkPoll: Boolean;
var
  Started: TDateTime;
  Ids: TArray<string>;
  I: Integer;
begin
  Result := True;
  if Assigned(FStopCheck) and FStopCheck() then
    Exit;
  // Both taken before the first request: whatever changes while we work is listed by the next
  // pass (and the dates cursor is there before anything is imported).
  EnsureDatesCursor;
  Started := FClock.Now;
  FRetry := False;
  FDown := False;
  FStrikes := 0;
  FProcessed := nil;
  try
    Walk(['ready', 'changed_since_export'], FState.WorkCursor <> 0, FState.WorkCursor, HandleWork);
    // Then the shipments that wait for something the list will not show (see the unit comment).
    Ids := FState.WaitingIds;
    for I := 0 to High(Ids) do
      if not WasProcessed(Ids[I]) then
      begin
        CheckStop;
        Handle(Ids[I], nil);
      end;
  except
    on E: EStopRequested do
    begin
      Log('Work pass stopped on request, cursor unchanged');
      Exit;
    end;
    on E: EApiDown do
    begin
      Log('Work pass stopped, cursor unchanged: ' + ErrorMessage(E));
      Result := False;
      Exit;
    end;
    on E: Exception do
    begin
      if not IsTransient(E) then
        raise;
      Log('Work pass stopped, cursor unchanged: ' + WhoFailed(E));
      Result := False;
      Exit;
    end;
  end;
  // The pass finished: the cursor moves even when some shipment failed. That one is in the waiting
  // list (saved before this point), and is looked at by id in every later pass.
  FState.WorkCursor := Started;
  // Entries older than the next list can reach can never be listed again.
  FState.Forget(Started - Overlap);
  FState.Save;
  if FRetry then
    Log('Work pass finished, but some shipments failed and are kept to be tried again');
  Result := not FRetry;
end;

function TErpWorker.DatesPoll: Boolean;
var
  Started: TDateTime;
begin
  Result := True;
  if Assigned(FStopCheck) and FStopCheck() then
    Exit;
  EnsureDatesCursor;
  Started := FClock.Now;
  FDatesRetry := False;
  try
    Walk(['exported'], True, FState.DatesCursor, HandleDates);
  except
    on E: EStopRequested do
    begin
      Log('Dates pass stopped on request, cursor unchanged');
      Exit;
    end;
    on E: Exception do
    begin
      if not IsTransient(E) then
        raise;
      Log('Dates pass stopped, cursor unchanged: ' + WhoFailed(E));
      Result := False;
      Exit;
    end;
  end;
  // No waiting list here: a shipment the ERP failed on keeps the cursor, so it is listed again.
  if FDatesRetry then
    Log('Dates pass finished, but some shipments failed: cursor unchanged')
  else
  begin
    FState.DatesCursor := Started;
    FState.Save;
  end;
  Result := not FDatesRetry;
end;

procedure TErpWorker.HandleWork(Shipment: TShipment);
begin
  CheckStop;
  // A shipment in the waiting list is read by id in the next phase: three bad ones listed
  // together must not keep the older ones from being looked at.
  if FState.IsWaiting(Shipment.Id) then
    Exit;
  // Skip only when this very version of the shipment was processed: never by id alone.
  if FState.IsSeen(Shipment.Id, Shipment.UpdatedAtText) then
    Exit;
  Handle(Shipment.Id, Shipment);
end;

{ One shipment of a work pass, listed (Shipment given) or fetched by id (nil). }
procedure TErpWorker.Handle(const Id: string; Shipment: TShipment);
var
  Outcome: TShipmentOutcome;
  UpdatedAt: string;
begin
  SetLength(FProcessed, Length(FProcessed) + 1);
  FProcessed[High(FProcessed)] := Id;
  Outcome := Guarded(Id, Shipment, UpdatedAt);
  case Outcome of
    soDone:
      begin
        FState.RemoveWaiting(Id);
        if UpdatedAt <> '' then
          FState.MarkSeen(Id, UpdatedAt);
      end;
    soWaiting:
      FState.AddWaiting(Id);
    soRetry:
      begin
        // To the end of the waiting list: the shipments behind it get their turn first.
        FState.AddWaiting(Id);
        FState.MoveWaitingToEnd(Id);
        FRetry := True;
      end;
  end;
  // After each shipment, so a crash loses little, and before the pass can be cut short below.
  FState.Save;
  if FDown then
    raise EApiDown.Create(ErrorText(Int64ToText(MaxStrikes) + ' shipments in a row failed because Trackberry did not answer'));
end;

procedure TErpWorker.HandleDates(Shipment: TShipment);
var
  ARecord: TErpRecord;
begin
  CheckStop;
  try
    ARecord := FErp.Find(Shipment.Id);
    if ARecord = nil then
      Exit;  // not imported by us
    try
      if FErp.UpdateDates(ARecord, Shipment) then
        Log(Shipment.Id + ': dates updated (ETA ' + ARecord.Eta + ', ETD ' + ARecord.Etd + ')');
    finally
      ARecord.Free;
    end;
  except
    on E: Exception do
    begin
      // The ERP failed on this one: keep the cursor so the next pass lists it again, and go on.
      Log(Shipment.Id + ' dates not updated, will be tried again: ' + WhoFailed(E));
      FDatesRetry := True;
    end;
  end;
end;

{ Flags nothing in the ERP (it never deletes), but tells a person when a shipment that is gone from
  Trackberry still has an ERP record. }
procedure TErpWorker.FlagRecord(const Id: string);
var
  ARecord: TErpRecord;
begin
  ARecord := FErp.Find(Id);
  if ARecord <> nil then
  begin
    try
      Log(Id + ' still has ERP record ' + ARecord.ErpReference + ': check it by hand');
    finally
      ARecord.Free;
    end;
  end;
end;

{ Whatever goes wrong with one shipment ends in soRetry, except what cannot be fixed by
  waiting (401, 403: raised, the worker stops) or what hits every shipment (429: raised, the
  pass ends). Trackberry not answering three shipments in a row ends the pass too (FDown: Handle
  raises once it has kept the third one). Only 5xx, timeouts and network failures count; an
  error of the ERP or of this machine does not. }
function TErpWorker.Guarded(const Id: string; Shipment: TShipment; out UpdatedAt: string): TShipmentOutcome;
begin
  UpdatedAt := '';
  try
    Result := ProcessSafely(Id, Shipment, UpdatedAt);
    FStrikes := 0;
  except
    on E: ETrackberryAuthenticationError do
      raise;
    on E: ETrackberryPermissionError do
      raise;
    on E: ETrackberryRateLimitError do
      raise;
    on E: Exception do
    begin
      Log(Id + ' failed, will be tried again: ' + WhoFailed(E));
      Result := soRetry;
      if IsTransient(E) then
      begin
        Inc(FStrikes);
        if FStrikes >= MaxStrikes then
          FDown := True;
      end
      else
        FStrikes := 0;
    end;
  end;
end;

{ The errors of one shipment that are about that shipment only: log them and go on. }
function TErpWorker.ProcessSafely(const Id: string; Shipment: TShipment; out UpdatedAt: string): TShipmentOutcome;
var
  Loaded: TShipment;
begin
  Loaded := nil;
  try
    try
      if Shipment = nil then
      begin
        Loaded := FClient.Shipments.GetShipment(Id);
        Shipment := Loaded;
      end;
      UpdatedAt := Shipment.UpdatedAtText;
      if (Loaded <> nil) and Loaded.Archived then
      begin
        // Lists leave archived shipments out, a read by id does not. Nothing is imported,
        // updated or exported for it.
        Log(Id + ' is archived in Trackberry: not imported, check it by hand');
        FlagRecord(Id);
        Result := soDone;
        Exit;
      end;
      Result := ProcessShipment(Shipment);
    except
      on E: ETrackberryNotFoundError do
      begin
        if E.Code = 'resource_missing' then
        begin
          // Deleted or merged into another shipment. Never delete the ERP's record on that: a
          // person decides.
          Log(Id + ' no longer exists in Trackberry: ' + DescribeApiError(E));
          FlagRecord(Id);
          Result := soDone;
        end
        else
        begin
          // a 404 that is not the API's (a proxy page): nothing says the shipment is gone
          Log(Id + ' will be tried again: ' + DescribeApiError(E));
          Result := soRetry;
        end;
      end;
      on E: ETrackberryError do
      begin
        if (E.StatusCode < 400) or (E.StatusCode >= 500) or (E is ETrackberryAuthenticationError) or
          (E is ETrackberryPermissionError) or (E is ETrackberryRateLimitError) then
          raise;
        Log(Id + ' will be tried again: ' + DescribeApiError(E));
        Result := soRetry;
      end;
    end;
  finally
    Loaded.Free;
  end;
end;

function TErpWorker.ProcessShipment(Shipment: TShipment): TShipmentOutcome;
var
  ARecord: TErpRecord;
  Params: TGetErpConsignmentParams;
  Consignment: TErpConsignment;
begin
  Result := soDone;
  ARecord := FErp.Find(Shipment.Id);
  try
    if (ARecord <> nil) and not ARecord.Recorded then
    begin
      // The last run stopped between writing the record and telling Trackberry. Tell it now,
      // with the version that was stored: the figures we imported, not whatever they are today.
      case ExportRecord(ARecord) of
        xrExported:
          Exit;
        xrNotReady:
          begin
            Result := soWaiting;
            Exit;
          end;
      end;
      // changed or unknown version: read the consignment again and update the record below
    end;
    Params := TGetErpConsignmentParams.Create;
    try
      // The view this worker parses: one row per pallet line (TErpConsignmentLine).
      Params.Grouping := ecgPalletLines;
      Consignment := FClient.Shipments.GetErpConsignment(Shipment.Id, Params);
    finally
      Params.Free;
    end;
    try
      Result := Import(Shipment, Consignment, ARecord);
    finally
      Consignment.Free;
    end;
  finally
    ARecord.Free;
  end;
end;

function TErpWorker.Import(Shipment: TShipment; Consignment: TErpConsignment;
  ARecord: TErpRecord): TShipmentOutcome;
var
  Errors: TObjectList<TErpError>;
  Created: TErpRecord;
  Target: TErpRecord;
begin
  Result := soDone;
  // It moved on since the list (exported by someone else, or held back again).
  if (Consignment.ReviewStatus <> 'ready') and (Consignment.ReviewStatus <> 'changed_since_export') then
  begin
    if (Consignment.ReviewStatus = 'exported') and (ARecord = nil) then
      Log('Warning: ' + Shipment.Id + ' is exported in Trackberry but the ERP has no record of it: ' +
        'check it by hand');
    Exit;
  end;
  if (ARecord = nil) and (Consignment.ReviewStatus = 'changed_since_export') then
  begin
    // Trackberry says the ERP has it and the ERP does not. Creating it could make a duplicate.
    Log('Warning: ' + Shipment.Id + ' is changed_since_export but the ERP has no record of it: ' +
      'check it by hand, nothing was created');
    Exit;
  end;

  Errors := FErp.Validate(Shipment, Consignment);
  try
    if Errors.Count > 0 then
    begin
      // All the errors in one call (a new report replaces the last one), and create nothing:
      // a shipment is imported whole or not at all.
      Result := ReportErrors(Shipment.Id, Errors);
      Exit;
    end;
  finally
    Errors.Free;
  end;

  // Before the first write to the ERP: from here on a crash leaves a record that only this set
  // makes the next pass look at.
  FState.AddWaiting(Shipment.Id);
  FState.Save;
  Created := nil;
  try
    if ARecord <> nil then
    begin
      FErp.UpdateRecord(ARecord, Shipment, Consignment);
      Target := ARecord;
    end
    else
    begin
      Created := FErp.CreateRecord(Shipment, Consignment);
      Target := Created;
    end;
    case ExportRecord(Target) of
      xrExported:
        Result := soDone;
      xrChangedSinceExport:
        Result := soWaiting;  // corrected while importing: read again by id next pass
      xrNotReady:
        Result := soWaiting;  // read again by id until it is ready; the record stays Recorded = False
      xrUnknownVersion:
        Result := soRetry;
    end;
  finally
    Created.Free;
  end;
end;

function TErpWorker.ReportErrors(const ShipmentId: string;
  Errors: TObjectList<TErpError>): TShipmentOutcome;
var
  Body: TReportErpImportFailedRequest;
  Item: TReportErpImportFailedRequestErrors;
  Report: TErpImportReport;
  Source: TErpError;
  I, Count: Integer;
begin
  Count := Errors.Count;
  if Count > MaxErrors then
  begin
    Log('Warning: ' + ShipmentId + ' has ' + Int64ToText(Count) + ' errors: sending the first ' +
      Int64ToText(MaxErrors) + ', leaving out ' + Int64ToText(Count - MaxErrors));
    Count := MaxErrors;
  end;
  Body := TReportErpImportFailedRequest.Create;
  try
    Body.Errors := TObjectList<TReportErpImportFailedRequestErrors>.Create(True);
    for I := 0 to Count - 1 do
    begin
      Source := Errors[I];
      Item := TReportErpImportFailedRequestErrors.Create;
      Body.Errors.Add(Item);
      Item.Code := Source.Code;
      Item.Message_ := Copy(Source.Text, 1, MaxMessage);
      if Source.PackingLineId <> '' then
        Item.PackingLineId := Source.PackingLineId;
      if Source.HasArticleCodes then
      begin
        // As read: an explicit null says "this one is missing", which leaving the key out does not.
        if Source.ArticleCode = '' then
          Item.ArticleCodeIsNull := True
        else
          Item.ArticleCode := Source.ArticleCode;
        if Source.SubArticleCode = '' then
          Item.SubArticleCodeIsNull := True
        else
          Item.SubArticleCode := Source.SubArticleCode;
      end;
    end;
    // 400 invalid_packing_line or already_exported: the figures or the status moved while we
    // validated. That is an API error, which ProcessSafely turns into a retry.
    Report := FClient.ShipmentActions.ReportErpImportFailed(ShipmentId, Body);
    Report.Free;
  finally
    Body.Free;
  end;
  Log(ShipmentId + ' cannot be imported: reported ' + Int64ToText(Count) + ' error(s)');
  Result := soDone;
end;

{ Tells Trackberry the ERP has the record, with the figures_version that was imported.

  No Idempotency-Key of our own here, on purpose. A key built from the shipment and version
  ("export-<id>-<version>") looks tidy but Trackberry keeps the first answer to a key for 24
  hours, errors included: it would keep replaying erp_not_ready after an admin confirmed the
  shipment, and replay an old success when the figures go A, B, A. erp_export is safe to repeat
  anyway (an exported shipment answers the same), and the client gives every call its own key
  for its own retries. }
function TErpWorker.ExportRecord(ARecord: TErpRecord): TExportResult;
var
  Body: TRecordErpExportRequest;
  Done: TErpExport;
begin
  Result := xrUnknownVersion;
  // The request requires a version: a record without one cannot be exported as it is.
  if ARecord.FiguresVersion = '' then
    Exit;
  Body := TRecordErpExportRequest.Create;
  try
    Body.FiguresVersion := ARecord.FiguresVersion;
    if ARecord.ErpReference <> '' then
      Body.ErpReference := ARecord.ErpReference;
    try
      Done := FClient.ShipmentActions.RecordErpExport(ARecord.ShipmentId, Body);
      try
        // Any 200 means Trackberry recorded it, even when the figures have changed since.
        FErp.MarkRecorded(ARecord);
        if Done.ReviewStatus = 'changed_since_export' then
          Result := xrChangedSinceExport
        else
          Result := xrExported;
      finally
        Done.Free;
      end;
    except
      on E: ETrackberryInvalidRequestError do
      begin
        if E.Code = 'erp_not_ready' then
          Result := xrNotReady
        else if (E.Code = 'unknown_figures_version') or (E.Code = 'figures_version_required') then
          Result := xrUnknownVersion
        else
          raise;
      end;
    end;
  finally
    Body.Free;
  end;
end;

end.
