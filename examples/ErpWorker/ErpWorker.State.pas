{$IFDEF FPC}{$MODE DELPHIUNICODE}{$H+}{$ENDIF}
unit ErpWorker.State;

{ What the worker remembers between runs, in a JSON file of its own (not the ERP's records):

    work_cursor   when the last complete work pass started (null before the first one)
    dates_cursor  the same for the dates pass
    seen          shipment id -> the updated_at that was last processed
    waiting       (an ordered list) ids of shipments that are not finished: the ERP has (or may
                  have) a record that Trackberry has not accepted yet, or the last try failed

  The cursors say where to start listing; seen says which of the listed shipments are already
  done. Both are needed: the lists overlap on purpose (see ErpWorker.Sync), and a shipment is
  skipped only when its updated_at is the one in seen, never by id alone, so a shipment that
  changed again is processed again.

  Why waiting. The server does not change a shipment's updated_at when an admin confirms its
  figures, or when a blocking check clears without a status change, so such a shipment may never
  be listed again. The worker adds an id here just before it writes to the ERP, and removes it
  when the shipment is done; every work pass looks at every id here, listed or not. The same
  entry covers a crash anywhere between writing the ERP record and hearing back.

  One process at a time per state file. Save writes the file in one step (ErpWorker.Files). }

interface

uses
  {$IFDEF FPC}SysUtils, Generics.Collections{$ELSE}System.SysUtils, System.Generics.Collections{$ENDIF};

type
  { The updated_at last processed for one shipment (not used for the waiting ids). }
  TSeenEntry = class
  public
    ShipmentId: string;
    UpdatedAt: string;
  end;

  TWorkerState = class
  private
    FPath: string;
    FSeen: TObjectList<TSeenEntry>;  // sorted by shipment id, so a lookup is a binary search
    FWaiting: TObjectList<TSeenEntry>;  // only the ids, in the order they will be looked at
    function IndexOfId(List: TObjectList<TSeenEntry>; const ShipmentId: string; out Index: Integer): Boolean;
    function WaitingIndex(const ShipmentId: string): Integer;
    procedure Load;
  public
    { Both cursors are UTC; 0 means "none yet". }
    WorkCursor: TDateTime;
    DatesCursor: TDateTime;
    { Loads the file when it exists. A file that exists but is not what Save wrote (empty,
      truncated, wrong content) raises EWorkerFileError naming it: better to stop than to start
      over, and let the next write destroy it. }
    constructor Create(const APath: string);
    destructor Destroy; override;
    function IsSeen(const ShipmentId, UpdatedAt: string): Boolean;
    procedure MarkSeen(const ShipmentId, UpdatedAt: string);
    { Drops the entries whose updated_at is before Before: no list can return them any more. }
    procedure Forget(Before: TDateTime);
    { Shipments to look at in every work pass until they are done. }
    procedure AddWaiting(const ShipmentId: string);
    procedure RemoveWaiting(const ShipmentId: string);
    function IsWaiting(const ShipmentId: string): Boolean;
    { A shipment that failed goes to the end, so a few that always fail cannot keep the others
      from being looked at. }
    procedure MoveWaitingToEnd(const ShipmentId: string);
    function WaitingIds: TArray<string>;
    function SeenCount: Integer;
    procedure Save;
  end;

implementation

uses
  Trackberry.Runtime.Json, Trackberry.Runtime.Types, ErpWorker.Files;

function CursorToJson(Value: TDateTime): TJsonNode;
begin
  if Value = 0 then
    Result := TJsonNode.NewNull
  else
    Result := TJsonNode.NewString(FormatIso8601(Value));
end;

{ null (none yet) or an ISO 8601 text; anything else is a damaged file. }
function CursorFromJson(Root: TJsonNode; const Name: string): TDateTime;
var
  Member: TJsonNode;
begin
  Result := 0;
  Member := Root.Find(Name);
  if Member = nil then
    raise EJsonError.Create(ErrorText('"' + Name + '" is missing'));
  if Member.Kind = jkNull then
    Exit;
  if (Member.Kind <> jkString) or not TryParseIso8601(Member.AsString, Result) then
    raise EJsonError.Create(ErrorText('"' + Name + '" is not a date'));
end;

constructor TWorkerState.Create(const APath: string);
begin
  inherited Create;
  FPath := APath;
  FSeen := TObjectList<TSeenEntry>.Create(True);
  FWaiting := TObjectList<TSeenEntry>.Create(True);
  // Only a missing file is a first run.
  if WorkerFileExists(FPath) then
    try
      Load;
    except
      on E: Exception do
        RaiseBadFile(FPath, E);  // the destructor frees the lists
    end;
end;

procedure TWorkerState.Load;
var
  Root, Seen, Waiting: TJsonNode;
  I: Integer;
  Stamp: TDateTime;
begin
  Root := TJsonNode.Parse(ReadTextFile(FPath));
  try
    if Root.Kind <> jkObject then
      raise EJsonError.Create(ErrorText('an object was expected'));
    WorkCursor := CursorFromJson(Root, 'work_cursor');
    DatesCursor := CursorFromJson(Root, 'dates_cursor');
    Seen := RequireMember(Root, 'seen', jkObject);
    Waiting := RequireMember(Root, 'waiting', jkArray);
    for I := 0 to Seen.Count - 1 do
      if (Seen.Items(I).Kind <> jkString) or not TryParseIso8601(Seen.Items(I).AsString, Stamp) then
        raise EJsonError.Create(ErrorText('"seen" holds something that is not a date'))
      else
        MarkSeen(Seen.Names(I), Seen.Items(I).AsString);
    for I := 0 to Waiting.Count - 1 do
      if Waiting.Items(I).Kind <> jkString then
        raise EJsonError.Create(ErrorText('"waiting" holds something that is not an id'))
      else
        AddWaiting(Waiting.Items(I).AsString);
  finally
    Root.Free;
  end;
end;

destructor TWorkerState.Destroy;
begin
  FWaiting.Free;
  FSeen.Free;
  inherited Destroy;
end;

{ Index is where the id is, or where it would be inserted to keep the list sorted. }
function TWorkerState.IndexOfId(List: TObjectList<TSeenEntry>; const ShipmentId: string;
  out Index: Integer): Boolean;
var
  Low, High, Middle: Integer;
begin
  Low := 0;
  High := List.Count - 1;
  while Low <= High do
  begin
    Middle := (Low + High) div 2;
    if List[Middle].ShipmentId = ShipmentId then
    begin
      Index := Middle;
      Result := True;
      Exit;
    end;
    if List[Middle].ShipmentId < ShipmentId then
      Low := Middle + 1
    else
      High := Middle - 1;
  end;
  Index := Low;
  Result := False;
end;

function TWorkerState.IsSeen(const ShipmentId, UpdatedAt: string): Boolean;
var
  Index: Integer;
begin
  Result := IndexOfId(FSeen, ShipmentId, Index) and (FSeen[Index].UpdatedAt = UpdatedAt);
end;

procedure TWorkerState.MarkSeen(const ShipmentId, UpdatedAt: string);
var
  Index: Integer;
  Entry: TSeenEntry;
begin
  if IndexOfId(FSeen, ShipmentId, Index) then
    FSeen[Index].UpdatedAt := UpdatedAt
  else
  begin
    Entry := TSeenEntry.Create;
    Entry.ShipmentId := ShipmentId;
    Entry.UpdatedAt := UpdatedAt;
    FSeen.Insert(Index, Entry);
  end;
end;

procedure TWorkerState.Forget(Before: TDateTime);
var
  I: Integer;
  Stamp: TDateTime;
begin
  for I := FSeen.Count - 1 downto 0 do
    if TryParseIso8601(FSeen[I].UpdatedAt, Stamp) and (Stamp < Before) then
      FSeen.Delete(I);
end;

{ The waiting list keeps its order, so it is searched from the start (it is short). }
function TWorkerState.WaitingIndex(const ShipmentId: string): Integer;
var
  I: Integer;
begin
  Result := -1;
  for I := 0 to FWaiting.Count - 1 do
    if FWaiting[I].ShipmentId = ShipmentId then
    begin
      Result := I;
      Exit;
    end;
end;

procedure TWorkerState.AddWaiting(const ShipmentId: string);
var
  Entry: TSeenEntry;
begin
  if WaitingIndex(ShipmentId) < 0 then
  begin
    Entry := TSeenEntry.Create;
    Entry.ShipmentId := ShipmentId;
    FWaiting.Add(Entry);
  end;
end;

procedure TWorkerState.RemoveWaiting(const ShipmentId: string);
var
  Index: Integer;
begin
  Index := WaitingIndex(ShipmentId);
  if Index >= 0 then
    FWaiting.Delete(Index);
end;

function TWorkerState.IsWaiting(const ShipmentId: string): Boolean;
begin
  Result := WaitingIndex(ShipmentId) >= 0;
end;

procedure TWorkerState.MoveWaitingToEnd(const ShipmentId: string);
begin
  RemoveWaiting(ShipmentId);
  AddWaiting(ShipmentId);
end;

function TWorkerState.WaitingIds: TArray<string>;
var
  I: Integer;
begin
  Result := nil;
  SetLength(Result, FWaiting.Count);
  for I := 0 to FWaiting.Count - 1 do
    Result[I] := FWaiting[I].ShipmentId;
end;

function TWorkerState.SeenCount: Integer;
begin
  Result := FSeen.Count;
end;

procedure TWorkerState.Save;
var
  Root, Seen, Waiting: TJsonNode;
  I: Integer;
begin
  Root := TJsonNode.NewObject;
  try
    Root.Put('work_cursor', CursorToJson(WorkCursor));
    Root.Put('dates_cursor', CursorToJson(DatesCursor));
    Seen := Root.Put('seen', TJsonNode.NewObject);
    for I := 0 to FSeen.Count - 1 do
      Seen.Put(FSeen[I].ShipmentId, TJsonNode.NewString(FSeen[I].UpdatedAt));
    Waiting := Root.Put('waiting', TJsonNode.NewArray);
    for I := 0 to FWaiting.Count - 1 do
      Waiting.Add(TJsonNode.NewString(FWaiting[I].ShipmentId));
    WriteTextFileAtomic(FPath, Root.ToJson);
  finally
    Root.Free;
  end;
end;

end.
