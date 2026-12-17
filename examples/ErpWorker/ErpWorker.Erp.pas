{$IFDEF FPC}{$MODE DELPHIUNICODE}{$H+}{$ENDIF}
unit ErpWorker.Erp;

{ The one part of the worker you replace: what the worker needs from your ERP. TErp is the
  contract, TErpRecord is what the worker keeps in the ERP for one shipment, and ErpWorker.DemoErp
  is an implementation that keeps the records in a JSON file so the example runs with nothing
  installed. Write your own descendant of TErp that talks to your ERP's database or API.

  Memory: every record and every list these methods return is the caller's to free. A record
  you pass in stays the caller's; the methods that take one (UpdateRecord, UpdateDates,
  MarkRecorded) also refresh that copy, so it matches what is stored afterwards.

  Each method that writes (CreateRecord, UpdateRecord, MarkRecorded) must be ONE transaction in
  your ERP: the worker relies on a record never existing half-written. }

interface

uses
  {$IFDEF FPC}SysUtils, Generics.Collections{$ELSE}System.SysUtils, System.Generics.Collections{$ENDIF},
  Trackberry.Models;

type
  { One line of a record, the ERP's copy of a pallet line of the consignment. PackingLineId is
    what ties them together: it is stable while the line exists. }
  TErpLine = class
  public
    PackingLineId: string;
    ArticleCode: string;
    SubArticleCode: string;
    BoxCount: Int64;
  end;

  { What the ERP holds for one shipment. Recorded is False from the moment the record is
    written until Trackberry has been told (and said yes): a record found with Recorded = False
    means the last run stopped in between. }
  TErpRecord = class
  public
    ShipmentId: string;
    ErpReference: string;
    FiguresVersion: string;
    { The supplier's ERP code, from the consignment (it is part of figures_version). }
    SupplierCode: string;
    Recorded: Boolean;
    { Calendar dates at the port (YYYY-MM-DD), '' when not known, and the UN/LOCODEs. }
    Eta: string;
    Etd: string;
    OriginPort: string;
    DestinationPort: string;
    Lines: TObjectList<TErpLine>;
    constructor Create;
    destructor Destroy; override;
    { Copies every field and line of Source into this record. }
    procedure Assign(Source: TErpRecord);
    function Clone: TErpRecord;
  end;

  { One reason a shipment cannot be imported, as erp_import_failed takes it. PackingLineId = ''
    is an error about the whole shipment. With HasArticleCodes, both article codes are sent as
    they were read, and an empty one becomes an explicit JSON null: that is how Trackberry shows
    which half of a code is missing. }
  TErpError = class
  public
    Code: TErpImportErrorCode;
    Text: string;
    PackingLineId: string;
    HasArticleCodes: Boolean;
    ArticleCode: string;
    SubArticleCode: string;
    constructor Create(ACode: TErpImportErrorCode; const AText: string);
  end;

  TErp = class
  public
    { The record of a shipment, or nil. }
    function Find(const ShipmentId: string): TErpRecord; virtual; abstract;
    { Every reason the shipment cannot be imported; an empty list when it can. Create nothing
      when this is not empty: a shipment is imported whole or not at all. }
    function Validate(Shipment: TShipment; Consignment: TErpConsignment): TObjectList<TErpError>; virtual; abstract;
    { Writes the shipment id, the consignment's figures_version, its lines and Recorded = False
      in one transaction, and answers the record with the ERP's reference filled in. }
    function CreateRecord(Shipment: TShipment; Consignment: TErpConsignment): TErpRecord; virtual; abstract;
    { The same for a record that exists: lines are matched by packing_line_id (those in both are
      updated, those gone are removed, new ones are added), the figures_version is the new one,
      Recorded = False. Think about what changed after goods receipt: when people in the
      warehouse already counted the boxes, show them the changed quantities instead of
      overwriting what they entered. }
    procedure UpdateRecord(ARecord: TErpRecord; Shipment: TShipment; Consignment: TErpConsignment); virtual; abstract;
    { Brings the dates and port codes in step with the shipment and says whether anything was
      different. Writes nothing when it was not. }
    function UpdateDates(ARecord: TErpRecord; Shipment: TShipment): Boolean; virtual; abstract;
    { Trackberry has recorded the export: Recorded = True. }
    procedure MarkRecorded(ARecord: TErpRecord); virtual; abstract;
  end;

{ The calendar date (YYYY-MM-DD) at a place, for a UTC moment and the place's timezone as the API
  gives it: a fixed offset such as +01:00 or -05:30. An empty or unreadable timezone counts as
  UTC. An ETA of 23:30 UTC is already the next day in Valencia in winter. Never use the
  machine's own timezone for this: it is not the port's. }
function PortDate(Utc: TDateTime; const Timezone: string): string;

implementation

uses
  Trackberry.Runtime.Types;

constructor TErpRecord.Create;
begin
  inherited Create;
  Lines := TObjectList<TErpLine>.Create(True);
end;

destructor TErpRecord.Destroy;
begin
  Lines.Free;
  inherited Destroy;
end;

procedure TErpRecord.Assign(Source: TErpRecord);
var
  I: Integer;
  Line: TErpLine;
begin
  ShipmentId := Source.ShipmentId;
  ErpReference := Source.ErpReference;
  FiguresVersion := Source.FiguresVersion;
  SupplierCode := Source.SupplierCode;
  Recorded := Source.Recorded;
  Eta := Source.Eta;
  Etd := Source.Etd;
  OriginPort := Source.OriginPort;
  DestinationPort := Source.DestinationPort;
  Lines.Clear;
  for I := 0 to Source.Lines.Count - 1 do
  begin
    Line := TErpLine.Create;
    Lines.Add(Line);
    Line.PackingLineId := Source.Lines[I].PackingLineId;
    Line.ArticleCode := Source.Lines[I].ArticleCode;
    Line.SubArticleCode := Source.Lines[I].SubArticleCode;
    Line.BoxCount := Source.Lines[I].BoxCount;
  end;
end;

function TErpRecord.Clone: TErpRecord;
begin
  Result := TErpRecord.Create;
  try
    Result.Assign(Self);
  except
    Result.Free;
    raise;
  end;
end;

constructor TErpError.Create(ACode: TErpImportErrorCode; const AText: string);
begin
  inherited Create;
  Code := ACode;
  Text := AText;
end;

function IsDigit(C: Char): Boolean;
begin
  Result := (C >= '0') and (C <= '9');
end;

{ "+01:00" -> 60, "-05:30" -> -330; anything else -> 0. }
function OffsetMinutes(const Timezone: string): Integer;
var
  Sign: Integer;
begin
  Result := 0;
  if (Length(Timezone) <> 6) or (Timezone[4] <> ':') then
    Exit;
  // real offsets run from -12:00 to +14:00; anything else is not trusted
  if Timezone[1] = '+' then
    Sign := 1
  else if Timezone[1] = '-' then
    Sign := -1
  else
    Exit;
  if not (IsDigit(Timezone[2]) and IsDigit(Timezone[3]) and IsDigit(Timezone[5]) and IsDigit(Timezone[6])) then
    Exit;
  if (TextToInt(Copy(Timezone, 2, 2)) > 14) or (TextToInt(Copy(Timezone, 5, 2)) > 59) then
    Exit;
  Result := Sign * (TextToInt(Copy(Timezone, 2, 2)) * 60 + TextToInt(Copy(Timezone, 5, 2)));
end;

function PortDate(Utc: TDateTime; const Timezone: string): string;
const
  MillisPerDay = 86400000;
var
  Millis: Int64;
begin
  // Whole milliseconds, so that a time on the dot of midnight is not read as the second before it
  // by a TDateTime's rounding error.
  Millis := Round((Utc + OffsetMinutes(Timezone) / (24 * 60)) * MillisPerDay);
  Result := FormatIsoDate(Millis div MillisPerDay);
end;

end.
