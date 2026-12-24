{$IFDEF FPC}{$MODE DELPHIUNICODE}{$H+}{$ENDIF}
unit TestSmoke;

{ The client against a Prism mock of openapi/openapi.json, which answers with the spec's own
  examples and refuses a request the spec does not allow: it checks that the client sends what
  the spec asks (headers included) and reads back what it promises. Runs only when
  TRACKBERRY_BASE_URL points at the mock (scripts/test.sh and CI start one). }

interface

procedure RunSmokeTests;

implementation

uses
  {$IFDEF FPC}SysUtils{$ELSE}System.SysUtils{$ENDIF}, Trackberry.Runtime.Http, Trackberry.Models,
  Trackberry.Api.Documents, Trackberry.Api.Organization, Trackberry.Api.ShipmentActions,
  Trackberry.Api.Shipments, Trackberry.Client, TestHarness;

type
  { Asks Prism for the documented 404 on shp_404, then hands over to the real transport. }
  TPreferTransport = class(THttpTransport)
  private
    FInner: THttpTransport;
  public
    constructor Create;
    destructor Destroy; override;
    procedure Execute(Request: THttpRequest; Response: THttpResponse); override;
  end;

constructor TPreferTransport.Create;
begin
  inherited Create;
  FInner := DefaultTransport;
end;

destructor TPreferTransport.Destroy;
begin
  FInner.Free;
  inherited Destroy;
end;

procedure TPreferTransport.Execute(Request: THttpRequest; Response: THttpResponse);
var
  Url: string;
begin
  Url := Request.Url;
  if Copy(Url, Length(Url) - Length('/shp_404') + 1, MaxInt) = '/shp_404' then
    Request.Headers.SetValue('Prefer', 'code=404');
  FInner.Execute(Request, Response);
end;

function BaseUrl: string;
begin
  Result := GetEnvironmentVariable('TRACKBERRY_BASE_URL');
end;

function NewClient(Transport: THttpTransport): TTrackberryClient;
var
  Options: TTrackberryOptions;
begin
  Options := TTrackberryOptions.Create;
  try
    Options.ApiToken := 'tb_0000000000000000000000000000000000000000';
    Options.BaseUrl := BaseUrl;
    Options.MaxRetries := 0;
    Options.Transport := Transport;
    Result := TTrackberryClient.CreateWithOptions(Options);
  finally
    Options.Free;
  end;
end;

procedure TestListShipments;
var
  Transport: TPreferTransport;
  Client: TTrackberryClient;
  Params: TListShipmentsParams;
  Page, Next: TListShipmentsResponse;
  Statuses: TArray<string>;
  FirstId: string;
begin
  if BaseUrl = '' then
  begin
    Skip('TRACKBERRY_BASE_URL is not set: start the Prism mock (see README) to run the smoke tests.');
    Exit;
  end;
  Transport := TPreferTransport.Create;
  Client := NewClient(Transport);
  Params := TListShipmentsParams.Create;
  try
    Statuses := nil;
    SetLength(Statuses, 2);
    Statuses[0] := 'ready';
    Statuses[1] := 'changed_since_export';
    Params.ErpStatus := Statuses;
    Params.UpdatedAfter := '2026-12-01T00:00:00Z';
    Params.Limit := 50;
    Page := Client.Shipments.ListShipments(Params);
    try
      Check(Page.Data.Count > 0, 'the mock answers with a page');
      FirstId := Page.Data[0].Id;
      Check(Copy(FirstId, 1, 4) = 'shp_', 'a shipment id: ' + FirstId);
    finally
      Page.Free;
    end;
    // the mock checks the cursor's shape too
    Params.StartingAfter := FirstId;
    Next := Client.Shipments.ListShipments(Params);
    try
      Check(Next.Data <> nil, 'the next page parses');
    finally
      Next.Free;
    end;
  finally
    Params.Free;
    Client.Free;
    Transport.Free;
  end;
end;

procedure TestErpConsignment;
var
  Transport: TPreferTransport;
  Client: TTrackberryClient;
  Consignment: TErpConsignment;
begin
  if BaseUrl = '' then
  begin
    Skip('TRACKBERRY_BASE_URL is not set');
    Exit;
  end;
  Transport := TPreferTransport.Create;
  Client := NewClient(Transport);
  try
    Consignment := Client.Shipments.GetErpConsignment('shp_812');
    try
      Check(Consignment.FiguresVersion <> '', 'figures version');
      Check(Consignment.Lines.Count > 0, 'lines');
      Check(Consignment.Lines[0] is TErpConsignmentLine, 'the first row is a line');
    finally
      Consignment.Free;
    end;
  finally
    Client.Free;
    Transport.Free;
  end;
end;

procedure TestRecordErpExport;
var
  Transport: TPreferTransport;
  Client: TTrackberryClient;
  Body: TRecordErpExportRequest;
  Res: TErpExport;
begin
  if BaseUrl = '' then
  begin
    Skip('TRACKBERRY_BASE_URL is not set');
    Exit;
  end;
  Transport := TPreferTransport.Create;
  Client := NewClient(Transport);
  Body := TRecordErpExportRequest.Create;
  try
    Body.FiguresVersion := 'fv_example';
    Body.ReservationId := 'erv_31';
    Res := Client.ShipmentActions.RecordErpExport('shp_812', Body);
    try
      Check(Res.ReviewStatus <> '', 'review status');
    finally
      Res.Free;
    end;
  finally
    Body.Free;
    Client.Free;
    Transport.Free;
  end;
end;

procedure TestErpReservation;
var
  Transport: TPreferTransport;
  Client: TTrackberryClient;
  Body: TReserveShipmentForErpRequest;
  Reserved, Released: TErpReservation;
begin
  if BaseUrl = '' then
  begin
    Skip('TRACKBERRY_BASE_URL is not set');
    Exit;
  end;
  Transport := TPreferTransport.Create;
  Client := NewClient(Transport);
  Body := TReserveShipmentForErpRequest.Create;
  try
    Body.Holder := 'OFFICE-PC-2';
    Reserved := Client.ShipmentActions.ReserveShipmentForErp('shp_812', Body);
    try
      Check(Reserved.Id = 'erv_31', 'reservation id');
      Check(Reserved.Holder = 'OFFICE-PC-2', 'holder');
      Check(Reserved.ReleasedAtIsNull, 'the reservation is open');
      Released := Client.ShipmentActions.ReleaseErpReservation('shp_812', Reserved.Id);
      try
        Check(Released.ReleaseReason = errrReleased, 'release reason');
      finally
        Released.Free;
      end;
    finally
      Reserved.Free;
    end;
  finally
    Body.Free;
    Client.Free;
    Transport.Free;
  end;
end;

procedure TestDownloadFile;
var
  Transport: TPreferTransport;
  Client: TTrackberryClient;
  Bytes: TBytes;
begin
  if BaseUrl = '' then
  begin
    Skip('TRACKBERRY_BASE_URL is not set');
    Exit;
  end;
  Transport := TPreferTransport.Create;
  Client := NewClient(Transport);
  try
    Bytes := Client.Documents.DownloadDocumentFile('doc_1');
    Check(Length(Bytes) > 0, 'the file has bytes');
  finally
    Client.Free;
    Transport.Free;
  end;
end;

procedure TestOrganization;
var
  Transport: TPreferTransport;
  Client: TTrackberryClient;
  Org: TOrganization;
  Sandbox: Boolean;
begin
  if BaseUrl = '' then
  begin
    Skip('TRACKBERRY_BASE_URL is not set');
    Exit;
  end;
  Transport := TPreferTransport.Create;
  Client := NewClient(Transport);
  try
    Org := Client.Organization.GetOrganization;
    try
      Check(Copy(Org.Id, 1, 4) = 'org_', 'organization id: ' + Org.Id);
      Sandbox := Org.Sandbox;
    finally
      Org.Free;
    end;
    Check(Client.IsSandbox = Sandbox, 'IsSandbox agrees with get_organization');
  finally
    Client.Free;
    Transport.Free;
  end;
end;

procedure TestNotFound;
var
  Transport: TPreferTransport;
  Client: TTrackberryClient;
  Raised: Boolean;
  Code, RequestId, Msg: string;
begin
  if BaseUrl = '' then
  begin
    Skip('TRACKBERRY_BASE_URL is not set');
    Exit;
  end;
  Transport := TPreferTransport.Create;
  Client := NewClient(Transport);
  Raised := False;
  try
    try
      Client.Shipments.GetShipment('shp_404').Free;
    except
      on E: ETrackberryNotFoundError do
      begin
        Raised := True;
        Code := E.Code;
        RequestId := E.RequestId;
        Msg := E.ErrorMessage;
      end;
    end;
    Check(Raised, 'a 404 is an ETrackberryNotFoundError');
    CheckEqualStr('resource_missing', Code, 'code');
    Check(Msg <> '', 'message');
    Check(RequestId <> '', 'request id');
  finally
    Client.Free;
    Transport.Free;
  end;
end;

procedure TestPagerAgainstTheMock;
var
  Transport: TPreferTransport;
  Client: TTrackberryClient;
  Pager: TTrackberryPager;
  Page: TListShipmentsResponse;
begin
  if BaseUrl = '' then
  begin
    Skip('TRACKBERRY_BASE_URL is not set');
    Exit;
  end;
  Transport := TPreferTransport.Create;
  Client := NewClient(Transport);
  Pager := TTrackberryPager.Create;
  try
    // the mock answers the same example page, with has_more, forever: one step is enough
    Page := Client.Shipments.ListShipments;
    try
      Check(Pager.Advance(Page), 'the example page has more');
      Check(Copy(Pager.Cursor, 1, 4) = 'shp_', 'cursor is the last shipment id');
    finally
      Page.Free;
    end;
  finally
    Pager.Free;
    Client.Free;
    Transport.Free;
  end;
end;

procedure RunSmokeTests;
begin
  RunTest('smoke: list shipments by erp_status and updated_after', TestListShipments);
  RunTest('smoke: read an ERP consignment', TestErpConsignment);
  RunTest('smoke: record an ERP export', TestRecordErpExport);
  RunTest('smoke: reserve a shipment for the ERP and release it', TestErpReservation);
  RunTest('smoke: download a file', TestDownloadFile);
  RunTest('smoke: read the organization and IsSandbox', TestOrganization);
  RunTest('smoke: a 404 is a typed exception', TestNotFound);
  RunTest('smoke: the pager reads the example page', TestPagerAgainstTheMock);
end;

end.
