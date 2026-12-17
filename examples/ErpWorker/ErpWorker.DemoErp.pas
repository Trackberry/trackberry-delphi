{$IFDEF FPC}{$MODE DELPHIUNICODE}{$H+}{$ENDIF}
unit ErpWorker.DemoErp;

{ A stand-in ERP so the example runs with nothing installed: the records live in a JSON file,
  rewritten in one step after every change (so each write is one transaction: a crash leaves the
  file as it was or as it will be, never half of a record). Not for production: it reads the
  whole file again on every call, keeps everything in memory and allows one process at a time.

  Its rules: a shipment whose supplier has no ERP code is unknown_supplier, a line with no
  article_code is unknown_article, and the ERP references run DEMO-0001, DEMO-0002, ... }

interface

uses
  {$IFDEF FPC}SysUtils, Generics.Collections{$ELSE}System.SysUtils, System.Generics.Collections{$ENDIF},
  Trackberry.Models, ErpWorker.Erp;

type
  TDemoErp = class(TErp)
  private
    FPath: string;
    FRecords: TObjectList<TErpRecord>;
    FNext: Integer;
    function Stored(const ShipmentId: string): TErpRecord;
    procedure Fill(Target: TErpRecord; Shipment: TShipment; Consignment: TErpConsignment);
    function FillDates(Target: TErpRecord; Shipment: TShipment): Boolean;
    procedure Load;
    procedure Reload;
    procedure Save;
  public
    { Path is the JSON file; it is created on the first write. }
    constructor Create(const APath: string);
    destructor Destroy; override;
    function Find(const ShipmentId: string): TErpRecord; override;
    function Validate(Shipment: TShipment; Consignment: TErpConsignment): TObjectList<TErpError>; override;
    function CreateRecord(Shipment: TShipment; Consignment: TErpConsignment): TErpRecord; override;
    procedure UpdateRecord(ARecord: TErpRecord; Shipment: TShipment; Consignment: TErpConsignment); override;
    function UpdateDates(ARecord: TErpRecord; Shipment: TShipment): Boolean; override;
    procedure MarkRecorded(ARecord: TErpRecord); override;
    function RecordCount: Integer;
  end;

implementation

uses
  Trackberry.Runtime.Json, Trackberry.Runtime.Types, ErpWorker.Files;

constructor TDemoErp.Create(const APath: string);
begin
  inherited Create;
  FPath := APath;
  FRecords := TObjectList<TErpRecord>.Create(True);
  Reload;  // fails now, not on the first shipment, when the file cannot be used
end;

destructor TDemoErp.Destroy;
begin
  FRecords.Free;
  inherited Destroy;
end;

function TDemoErp.RecordCount: Integer;
begin
  Reload;
  Result := FRecords.Count;
end;

function TDemoErp.Stored(const ShipmentId: string): TErpRecord;
var
  I: Integer;
begin
  Result := nil;
  for I := 0 to FRecords.Count - 1 do
    if FRecords[I].ShipmentId = ShipmentId then
    begin
      Result := FRecords[I];
      Exit;
    end;
end;

function TDemoErp.Find(const ShipmentId: string): TErpRecord;
var
  Found: TErpRecord;
begin
  Reload;
  Found := Stored(ShipmentId);
  if Found = nil then
    Result := nil
  else
    Result := Found.Clone;
end;

{ The shipment is not needed by these rules (the consignment has the supplier and the lines); a
  real ERP may look at its header. }
{$IFDEF FPC}{$PUSH}{$HINTS OFF}{$ENDIF}
function TDemoErp.Validate(Shipment: TShipment; Consignment: TErpConsignment): TObjectList<TErpError>;
var
  I: Integer;
  Line: TErpConsignmentLine;
  Error: TErpError;
begin
  Result := TObjectList<TErpError>.Create(True);
  try
    if (Consignment.Supplier = nil) or (Consignment.Supplier.ErpCode = '') then
      Result.Add(TErpError.Create(eiecUnknownSupplier, 'The supplier has no ERP code in the demo ERP'));
    for I := 0 to Consignment.Lines.Count - 1 do
      if Consignment.Lines[I] is TErpConsignmentLine then
      begin
        Line := TErpConsignmentLine(Consignment.Lines[I]);
        if (not Line.HasBoxCount) or Line.BoxCountIsNull then
        begin
          // never store 0 for a quantity that is missing
          Error := TErpError.Create(eiecInvalidValue, 'The line has no box count');
          Result.Add(Error);
          Error.PackingLineId := Line.PackingLineId;
        end;
        if Line.ArticleCode = '' then
        begin
          Error := TErpError.Create(eiecUnknownArticle, 'The demo ERP has no article for this line');
          Result.Add(Error);
          Error.PackingLineId := Line.PackingLineId;
          // Both codes exactly as Trackberry gave them: a null stays a null.
          Error.HasArticleCodes := True;
          Error.ArticleCode := Line.ArticleCode;
          Error.SubArticleCode := Line.SubArticleCode;
        end;
      end;
  except
    Result.Free;
    raise;
  end;
end;
{$IFDEF FPC}{$POP}{$ENDIF}

{ ETA and ETD as the calendar date at the port, from the UTC time and the port's timezone. }
function TDemoErp.FillDates(Target: TErpRecord; Shipment: TShipment): Boolean;
var
  Eta, Etd, Origin, Destination: string;
begin
  Eta := '';
  Etd := '';
  Origin := '';
  Destination := '';
  if (Shipment.Destination <> nil) then
  begin
    Destination := Shipment.Destination.Code;
    if Shipment.EffectiveEtaIsValid then
      Eta := PortDate(Shipment.EffectiveEta, Shipment.Destination.Timezone);
  end;
  if (Shipment.Origin <> nil) then
  begin
    Origin := Shipment.Origin.Code;
    if Shipment.EtdIsValid then
      Etd := PortDate(Shipment.Etd, Shipment.Origin.Timezone);
  end;
  Result := (Target.Eta <> Eta) or (Target.Etd <> Etd) or (Target.OriginPort <> Origin) or
    (Target.DestinationPort <> Destination);
  Target.Eta := Eta;
  Target.Etd := Etd;
  Target.OriginPort := Origin;
  Target.DestinationPort := Destination;
end;

{ The shared part of create and update: figures, lines (matched by packing_line_id), dates. }
procedure TDemoErp.Fill(Target: TErpRecord; Shipment: TShipment; Consignment: TErpConsignment);
var
  I, J: Integer;
  Row: TErpConsignmentLine;
  Line: TErpLine;
  Present: Boolean;
begin
  Target.ShipmentId := Shipment.Id;
  Target.FiguresVersion := Consignment.FiguresVersion;
  // The supplier is the consignment's, not the listed shipment's: figures_version covers it, and
  // the listed shipment can be minutes old.
  if Consignment.Supplier <> nil then
    Target.SupplierCode := Consignment.Supplier.ErpCode
  else
    Target.SupplierCode := '';
  Target.Recorded := False;
  FillDates(Target, Shipment);
  // lines that are gone
  for I := Target.Lines.Count - 1 downto 0 do
  begin
    Present := False;
    for J := 0 to Consignment.Lines.Count - 1 do
      if (Consignment.Lines[J] is TErpConsignmentLine) and
        (TErpConsignmentLine(Consignment.Lines[J]).PackingLineId = Target.Lines[I].PackingLineId) then
        Present := True;
    if not Present then
      Target.Lines.Delete(I);
  end;
  // lines in both are updated, new ones added
  for J := 0 to Consignment.Lines.Count - 1 do
    if Consignment.Lines[J] is TErpConsignmentLine then
    begin
      Row := TErpConsignmentLine(Consignment.Lines[J]);
      Line := nil;
      for I := 0 to Target.Lines.Count - 1 do
        if Target.Lines[I].PackingLineId = Row.PackingLineId then
          Line := Target.Lines[I];
      if Line = nil then
      begin
        Line := TErpLine.Create;
        Target.Lines.Add(Line);
        Line.PackingLineId := Row.PackingLineId;
      end;
      Line.ArticleCode := Row.ArticleCode;
      Line.SubArticleCode := Row.SubArticleCode;
      Line.BoxCount := Row.BoxCount;
    end;
end;

function TDemoErp.CreateRecord(Shipment: TShipment; Consignment: TErpConsignment): TErpRecord;
var
  Created: TErpRecord;
  Number: string;
begin
  Reload;
  Created := TErpRecord.Create;
  FRecords.Add(Created);
  Fill(Created, Shipment, Consignment);
  Number := Int64ToText(FNext);
  while Length(Number) < 4 do
    Number := '0' + Number;
  Created.ErpReference := 'DEMO-' + Number;
  Inc(FNext);
  Save;
  Result := Created.Clone;
end;

procedure TDemoErp.UpdateRecord(ARecord: TErpRecord; Shipment: TShipment; Consignment: TErpConsignment);
var
  Current: TErpRecord;
begin
  Reload;
  Current := Stored(ARecord.ShipmentId);
  if Current = nil then
    raise EArgumentException.Create(ErrorText('No record for ' + ARecord.ShipmentId));
  Fill(Current, Shipment, Consignment);
  Save;
  ARecord.Assign(Current);
end;

function TDemoErp.UpdateDates(ARecord: TErpRecord; Shipment: TShipment): Boolean;
var
  Current: TErpRecord;
begin
  Reload;
  Current := Stored(ARecord.ShipmentId);
  Result := (Current <> nil) and FillDates(Current, Shipment);
  if Result then
  begin
    Save;
    ARecord.Assign(Current);
  end;
end;

procedure TDemoErp.MarkRecorded(ARecord: TErpRecord);
var
  Current: TErpRecord;
begin
  Reload;
  Current := Stored(ARecord.ShipmentId);
  if Current = nil then
    raise EArgumentException.Create(ErrorText('No record for ' + ARecord.ShipmentId));
  Current.Recorded := True;
  Save;
  ARecord.Assign(Current);
end;

procedure TDemoErp.Save;
var
  Root, List, Item, Lines, Row: TJsonNode;
  I, J: Integer;
begin
  Root := TJsonNode.NewObject;
  try
    Root.Put('next', TJsonNode.NewInt64(FNext));
    List := Root.Put('records', TJsonNode.NewArray);
    for I := 0 to FRecords.Count - 1 do
    begin
      Item := List.Add(TJsonNode.NewObject);
      Item.Put('shipment_id', TJsonNode.NewString(FRecords[I].ShipmentId));
      Item.Put('erp_reference', TJsonNode.NewString(FRecords[I].ErpReference));
      Item.Put('figures_version', TJsonNode.NewString(FRecords[I].FiguresVersion));
      Item.Put('supplier_code', TJsonNode.NewString(FRecords[I].SupplierCode));
      Item.Put('recorded', TJsonNode.NewBoolean(FRecords[I].Recorded));
      Item.Put('eta', TJsonNode.NewString(FRecords[I].Eta));
      Item.Put('etd', TJsonNode.NewString(FRecords[I].Etd));
      Item.Put('origin_port', TJsonNode.NewString(FRecords[I].OriginPort));
      Item.Put('destination_port', TJsonNode.NewString(FRecords[I].DestinationPort));
      Lines := Item.Put('lines', TJsonNode.NewArray);
      for J := 0 to FRecords[I].Lines.Count - 1 do
      begin
        Row := Lines.Add(TJsonNode.NewObject);
        Row.Put('packing_line_id', TJsonNode.NewString(FRecords[I].Lines[J].PackingLineId));
        Row.Put('article_code', TJsonNode.NewString(FRecords[I].Lines[J].ArticleCode));
        Row.Put('sub_article_code', TJsonNode.NewString(FRecords[I].Lines[J].SubArticleCode));
        Row.Put('box_count', TJsonNode.NewInt64(FRecords[I].Lines[J].BoxCount));
      end;
    end;
    WriteTextFileAtomic(FPath, Root.ToJson);
  finally
    Root.Free;
  end;
end;

{ Memory always mirrors the file: every call starts by reading it again. So when a write fails
  half-way, the changes that were only in memory are gone with the next call, and the ERP never
  holds a record the file does not. }
procedure TDemoErp.Reload;
begin
  FRecords.Clear;
  FNext := 1;
  if WorkerFileExists(FPath) then
    try
      Load;
    except
      on E: Exception do
        RaiseBadFile(FPath, E);
    end;
end;

function Str(Node: TJsonNode; const Name: string): string;
begin
  Result := RequireMember(Node, Name, jkString).AsString;
end;

{ The number in DEMO-0007, or 0 for a reference of another shape. }
function ReferenceNumber(const Reference: string): Integer;
var
  I: Integer;
begin
  Result := 0;
  if Copy(Reference, 1, 5) <> 'DEMO-' then
    Exit;
  for I := 6 to Length(Reference) do
    if (Reference[I] < '0') or (Reference[I] > '9') or (Result > 100000000) then
    begin
      Result := 0;
      Exit;
    end
    else
      Result := Result * 10 + Ord(Reference[I]) - Ord('0');
end;

procedure TDemoErp.Load;
var
  Root, List, Item, Rows, Row: TJsonNode;
  Loaded: TErpRecord;
  Line: TErpLine;
  I, J, Highest: Integer;
begin
  Root := TJsonNode.Parse(ReadTextFile(FPath));
  try
    FNext := Integer(RequireMember(Root, 'next', jkNumber).AsInt64);
    Highest := 0;
    List := RequireMember(Root, 'records', jkArray);
    for I := 0 to List.Count - 1 do
    begin
      Item := List.Items(I);
      Loaded := TErpRecord.Create;
      FRecords.Add(Loaded);
      Loaded.ShipmentId := Str(Item, 'shipment_id');
      if Loaded.ShipmentId = '' then
        raise EJsonError.Create(ErrorText('a record has an empty shipment_id'));
      for J := 0 to FRecords.Count - 2 do
        if FRecords[J].ShipmentId = Loaded.ShipmentId then
          raise EJsonError.Create(ErrorText('shipment_id ' + Loaded.ShipmentId + ' appears twice'));
      Loaded.ErpReference := Str(Item, 'erp_reference');
      if ReferenceNumber(Loaded.ErpReference) > Highest then
        Highest := ReferenceNumber(Loaded.ErpReference);
      Loaded.FiguresVersion := Str(Item, 'figures_version');
      Loaded.SupplierCode := Str(Item, 'supplier_code');
      Loaded.Recorded := RequireMember(Item, 'recorded', jkBoolean).AsBoolean;
      Loaded.Eta := Str(Item, 'eta');
      Loaded.Etd := Str(Item, 'etd');
      Loaded.OriginPort := Str(Item, 'origin_port');
      Loaded.DestinationPort := Str(Item, 'destination_port');
      Rows := RequireMember(Item, 'lines', jkArray);
      for J := 0 to Rows.Count - 1 do
      begin
        Row := Rows.Items(J);
        Line := TErpLine.Create;
        Loaded.Lines.Add(Line);
        Line.PackingLineId := Str(Row, 'packing_line_id');
        Line.ArticleCode := Str(Row, 'article_code');
        Line.SubArticleCode := Str(Row, 'sub_article_code');
        Line.BoxCount := RequireMember(Row, 'box_count', jkNumber).AsInt64;
      end;
    end;
    if FNext <= Highest then
      raise EJsonError.Create(ErrorText('next is ' + Int64ToText(FNext) + ' but DEMO-' +
        Int64ToText(Highest) + ' is already in use'));
  finally
    Root.Free;
  end;
end;

end.
