{$IFDEF FPC}{$MODE DELPHIUNICODE}{$H+}{$ENDIF}
unit TestPaging;

{ TTrackberryPager: the cursor of every paged list, the guards, and a whole loop through the client. }

interface

procedure RunPagingTests;

implementation

uses
  {$IFDEF FPC}SysUtils{$ELSE}System.SysUtils{$ENDIF}, Trackberry.Runtime.Json, Trackberry.Models,
  Trackberry.Api.FreeTime, Trackberry.Api.Shipments, Trackberry.Client, TestHarness, TestSupport;

const
  TwoItems = '{"object":"list","data":[{"id":"x_1"},{"id":"x_2"}],"has_more":true}';
  TwoKeys = '{"object":"list","data":[{"key":"k1"},{"key":"k2"}],"has_more":true}';
  LastPage = '{"object":"list","data":[{"id":"x_1"},{"id":"x_2"}],"has_more":false}';

function CursorShipments(const Json: string; out More: Boolean): string;
var
  Node: TJsonNode;
  Page: TListShipmentsResponse;
  Pager: TTrackberryPager;
begin
  Node := TJsonNode.Parse(Json);
  Page := TListShipmentsResponse.FromJson(Node);
  Pager := TTrackberryPager.Create;
  try
    More := Pager.Advance(Page);
    Result := Pager.Cursor;
  finally
    Pager.Free;
    Page.Free;
    Node.Free;
  end;
end;

function CursorPendingShipments(const Json: string; out More: Boolean): string;
var
  Node: TJsonNode;
  Page: TListPendingShipmentsResponse;
  Pager: TTrackberryPager;
begin
  Node := TJsonNode.Parse(Json);
  Page := TListPendingShipmentsResponse.FromJson(Node);
  Pager := TTrackberryPager.Create;
  try
    More := Pager.Advance(Page);
    Result := Pager.Cursor;
  finally
    Pager.Free;
    Page.Free;
    Node.Free;
  end;
end;

function CursorShipmentMessages(const Json: string; out More: Boolean): string;
var
  Node: TJsonNode;
  Page: TListShipmentMessagesResponse;
  Pager: TTrackberryPager;
begin
  Node := TJsonNode.Parse(Json);
  Page := TListShipmentMessagesResponse.FromJson(Node);
  Pager := TTrackberryPager.Create;
  try
    More := Pager.Advance(Page);
    Result := Pager.Cursor;
  finally
    Pager.Free;
    Page.Free;
    Node.Free;
  end;
end;

function CursorShipmentShareLinks(const Json: string; out More: Boolean): string;
var
  Node: TJsonNode;
  Page: TListShipmentShareLinksResponse;
  Pager: TTrackberryPager;
begin
  Node := TJsonNode.Parse(Json);
  Page := TListShipmentShareLinksResponse.FromJson(Node);
  Pager := TTrackberryPager.Create;
  try
    More := Pager.Advance(Page);
    Result := Pager.Cursor;
  finally
    Pager.Free;
    Page.Free;
    Node.Free;
  end;
end;

function CursorErpImportReports(const Json: string; out More: Boolean): string;
var
  Node: TJsonNode;
  Page: TListErpImportReportsResponse;
  Pager: TTrackberryPager;
begin
  Node := TJsonNode.Parse(Json);
  Page := TListErpImportReportsResponse.FromJson(Node);
  Pager := TTrackberryPager.Create;
  try
    More := Pager.Advance(Page);
    Result := Pager.Cursor;
  finally
    Pager.Free;
    Page.Free;
    Node.Free;
  end;
end;

function CursorCompanies(const Json: string; out More: Boolean): string;
var
  Node: TJsonNode;
  Page: TListCompaniesResponse;
  Pager: TTrackberryPager;
begin
  Node := TJsonNode.Parse(Json);
  Page := TListCompaniesResponse.FromJson(Node);
  Pager := TTrackberryPager.Create;
  try
    More := Pager.Advance(Page);
    Result := Pager.Cursor;
  finally
    Pager.Free;
    Page.Free;
    Node.Free;
  end;
end;

function CursorAlerts(const Json: string; out More: Boolean): string;
var
  Node: TJsonNode;
  Page: TListAlertsResponse;
  Pager: TTrackberryPager;
begin
  Node := TJsonNode.Parse(Json);
  Page := TListAlertsResponse.FromJson(Node);
  Pager := TTrackberryPager.Create;
  try
    More := Pager.Advance(Page);
    Result := Pager.Cursor;
  finally
    Pager.Free;
    Page.Free;
    Node.Free;
  end;
end;

function CursorChecks(const Json: string; out More: Boolean): string;
var
  Node: TJsonNode;
  Page: TListChecksResponse;
  Pager: TTrackberryPager;
begin
  Node := TJsonNode.Parse(Json);
  Page := TListChecksResponse.FromJson(Node);
  Pager := TTrackberryPager.Create;
  try
    More := Pager.Advance(Page);
    Result := Pager.Cursor;
  finally
    Pager.Free;
    Page.Free;
    Node.Free;
  end;
end;

function CursorWarehouses(const Json: string; out More: Boolean): string;
var
  Node: TJsonNode;
  Page: TListWarehousesResponse;
  Pager: TTrackberryPager;
begin
  Node := TJsonNode.Parse(Json);
  Page := TListWarehousesResponse.FromJson(Node);
  Pager := TTrackberryPager.Create;
  try
    More := Pager.Advance(Page);
    Result := Pager.Cursor;
  finally
    Pager.Free;
    Page.Free;
    Node.Free;
  end;
end;

function CursorWarehouseClosures(const Json: string; out More: Boolean): string;
var
  Node: TJsonNode;
  Page: TListWarehouseClosuresResponse;
  Pager: TTrackberryPager;
begin
  Node := TJsonNode.Parse(Json);
  Page := TListWarehouseClosuresResponse.FromJson(Node);
  Pager := TTrackberryPager.Create;
  try
    More := Pager.Advance(Page);
    Result := Pager.Cursor;
  finally
    Pager.Free;
    Page.Free;
    Node.Free;
  end;
end;

function CursorLabels(const Json: string; out More: Boolean): string;
var
  Node: TJsonNode;
  Page: TListLabelsResponse;
  Pager: TTrackberryPager;
begin
  Node := TJsonNode.Parse(Json);
  Page := TListLabelsResponse.FromJson(Node);
  Pager := TTrackberryPager.Create;
  try
    More := Pager.Advance(Page);
    Result := Pager.Cursor;
  finally
    Pager.Free;
    Page.Free;
    Node.Free;
  end;
end;

function CursorAutomationRuns(const Json: string; out More: Boolean): string;
var
  Node: TJsonNode;
  Page: TListAutomationRunsResponse;
  Pager: TTrackberryPager;
begin
  Node := TJsonNode.Parse(Json);
  Page := TListAutomationRunsResponse.FromJson(Node);
  Pager := TTrackberryPager.Create;
  try
    More := Pager.Advance(Page);
    Result := Pager.Cursor;
  finally
    Pager.Free;
    Page.Free;
    Node.Free;
  end;
end;

function CursorCarrierFreeTimes(const Json: string; out More: Boolean): string;
var
  Node: TJsonNode;
  Page: TListCarrierFreeTimesResponse;
  Pager: TTrackberryPager;
begin
  Node := TJsonNode.Parse(Json);
  Page := TListCarrierFreeTimesResponse.FromJson(Node);
  Pager := TTrackberryPager.Create;
  try
    More := Pager.Advance(Page);
    Result := Pager.Cursor;
  finally
    Pager.Free;
    Page.Free;
    Node.Free;
  end;
end;

function CursorFreeTimeRules(const Json: string; out More: Boolean): string;
var
  Node: TJsonNode;
  Page: TListFreeTimeRulesResponse;
  Pager: TTrackberryPager;
begin
  Node := TJsonNode.Parse(Json);
  Page := TListFreeTimeRulesResponse.FromJson(Node);
  Pager := TTrackberryPager.Create;
  try
    More := Pager.Advance(Page);
    Result := Pager.Cursor;
  finally
    Pager.Free;
    Page.Free;
    Node.Free;
  end;
end;

function CursorFreeTimeTariffs(const Json: string; out More: Boolean): string;
var
  Node: TJsonNode;
  Page: TListFreeTimeTariffsResponse;
  Pager: TTrackberryPager;
begin
  Node := TJsonNode.Parse(Json);
  Page := TListFreeTimeTariffsResponse.FromJson(Node);
  Pager := TTrackberryPager.Create;
  try
    More := Pager.Advance(Page);
    Result := Pager.Cursor;
  finally
    Pager.Free;
    Page.Free;
    Node.Free;
  end;
end;

function CursorHeldEmails(const Json: string; out More: Boolean): string;
var
  Node: TJsonNode;
  Page: TListHeldEmailsResponse;
  Pager: TTrackberryPager;
begin
  Node := TJsonNode.Parse(Json);
  Page := TListHeldEmailsResponse.FromJson(Node);
  Pager := TTrackberryPager.Create;
  try
    More := Pager.Advance(Page);
    Result := Pager.Cursor;
  finally
    Pager.Free;
    Page.Free;
    Node.Free;
  end;
end;

function CursorProducts(const Json: string; out More: Boolean): string;
var
  Node: TJsonNode;
  Page: TListProductsResponse;
  Pager: TTrackberryPager;
begin
  Node := TJsonNode.Parse(Json);
  Page := TListProductsResponse.FromJson(Node);
  Pager := TTrackberryPager.Create;
  try
    More := Pager.Advance(Page);
    Result := Pager.Cursor;
  finally
    Pager.Free;
    Page.Free;
    Node.Free;
  end;
end;

function CursorPurchaseOrders(const Json: string; out More: Boolean): string;
var
  Node: TJsonNode;
  Page: TListPurchaseOrdersResponse;
  Pager: TTrackberryPager;
begin
  Node := TJsonNode.Parse(Json);
  Page := TListPurchaseOrdersResponse.FromJson(Node);
  Pager := TTrackberryPager.Create;
  try
    More := Pager.Advance(Page);
    Result := Pager.Cursor;
  finally
    Pager.Free;
    Page.Free;
    Node.Free;
  end;
end;

function CursorExpectedShipments(const Json: string; out More: Boolean): string;
var
  Node: TJsonNode;
  Page: TListExpectedShipmentsResponse;
  Pager: TTrackberryPager;
begin
  Node := TJsonNode.Parse(Json);
  Page := TListExpectedShipmentsResponse.FromJson(Node);
  Pager := TTrackberryPager.Create;
  try
    More := Pager.Advance(Page);
    Result := Pager.Cursor;
  finally
    Pager.Free;
    Page.Free;
    Node.Free;
  end;
end;

function CursorWebhookDeliveries(const Json: string; out More: Boolean): string;
var
  Node: TJsonNode;
  Page: TListWebhookDeliveriesResponse;
  Pager: TTrackberryPager;
begin
  Node := TJsonNode.Parse(Json);
  Page := TListWebhookDeliveriesResponse.FromJson(Node);
  Pager := TTrackberryPager.Create;
  try
    More := Pager.Advance(Page);
    Result := Pager.Cursor;
  finally
    Pager.Free;
    Page.Free;
    Node.Free;
  end;
end;

procedure TestEveryListType;
var
  More: Boolean;
  Last: string;
begin
  CheckEqualStr('x_2', CursorShipments(TwoItems, More), 'Shipments: the last id');
  Check(More, 'Shipments: has_more');
  Last := CursorShipments(LastPage, More);
  Check(not More and (Last = ''), 'Shipments: the last page');
  CheckEqualStr('x_2', CursorPendingShipments(TwoItems, More), 'PendingShipments: the last id');
  Check(More, 'PendingShipments: has_more');
  Last := CursorPendingShipments(LastPage, More);
  Check(not More and (Last = ''), 'PendingShipments: the last page');
  CheckEqualStr('x_2', CursorShipmentMessages(TwoItems, More), 'ShipmentMessages: the last id');
  Check(More, 'ShipmentMessages: has_more');
  Last := CursorShipmentMessages(LastPage, More);
  Check(not More and (Last = ''), 'ShipmentMessages: the last page');
  CheckEqualStr('x_2', CursorShipmentShareLinks(TwoItems, More), 'ShipmentShareLinks: the last id');
  Check(More, 'ShipmentShareLinks: has_more');
  Last := CursorShipmentShareLinks(LastPage, More);
  Check(not More and (Last = ''), 'ShipmentShareLinks: the last page');
  CheckEqualStr('x_2', CursorErpImportReports(TwoItems, More), 'ErpImportReports: the last id');
  Check(More, 'ErpImportReports: has_more');
  Last := CursorErpImportReports(LastPage, More);
  Check(not More and (Last = ''), 'ErpImportReports: the last page');
  CheckEqualStr('x_2', CursorCompanies(TwoItems, More), 'Companies: the last id');
  Check(More, 'Companies: has_more');
  Last := CursorCompanies(LastPage, More);
  Check(not More and (Last = ''), 'Companies: the last page');
  CheckEqualStr('x_2', CursorAlerts(TwoItems, More), 'Alerts: the last id');
  Check(More, 'Alerts: has_more');
  Last := CursorAlerts(LastPage, More);
  Check(not More and (Last = ''), 'Alerts: the last page');
  CheckEqualStr('x_2', CursorChecks(TwoItems, More), 'Checks: the last id');
  Check(More, 'Checks: has_more');
  Last := CursorChecks(LastPage, More);
  Check(not More and (Last = ''), 'Checks: the last page');
  CheckEqualStr('x_2', CursorWarehouses(TwoItems, More), 'Warehouses: the last id');
  Check(More, 'Warehouses: has_more');
  Last := CursorWarehouses(LastPage, More);
  Check(not More and (Last = ''), 'Warehouses: the last page');
  CheckEqualStr('x_2', CursorWarehouseClosures(TwoItems, More), 'WarehouseClosures: the last id');
  Check(More, 'WarehouseClosures: has_more');
  Last := CursorWarehouseClosures(LastPage, More);
  Check(not More and (Last = ''), 'WarehouseClosures: the last page');
  CheckEqualStr('x_2', CursorLabels(TwoItems, More), 'Labels: the last id');
  Check(More, 'Labels: has_more');
  Last := CursorLabels(LastPage, More);
  Check(not More and (Last = ''), 'Labels: the last page');
  CheckEqualStr('x_2', CursorAutomationRuns(TwoItems, More), 'AutomationRuns: the last id');
  Check(More, 'AutomationRuns: has_more');
  Last := CursorAutomationRuns(LastPage, More);
  Check(not More and (Last = ''), 'AutomationRuns: the last page');
  CheckEqualStr('x_2', CursorCarrierFreeTimes(TwoItems, More), 'CarrierFreeTimes: the last id');
  Check(More, 'CarrierFreeTimes: has_more');
  Last := CursorCarrierFreeTimes(LastPage, More);
  Check(not More and (Last = ''), 'CarrierFreeTimes: the last page');
  CheckEqualStr('x_2', CursorFreeTimeRules(TwoItems, More), 'FreeTimeRules: the last id');
  Check(More, 'FreeTimeRules: has_more');
  Last := CursorFreeTimeRules(LastPage, More);
  Check(not More and (Last = ''), 'FreeTimeRules: the last page');
  CheckEqualStr('k2', CursorFreeTimeTariffs(TwoKeys, More), 'FreeTimeTariffs: the last key');
  Check(More, 'FreeTimeTariffs: has_more');
  Last := CursorFreeTimeTariffs(LastPage, More);
  Check(not More and (Last = ''), 'FreeTimeTariffs: the last page');
  CheckEqualStr('x_2', CursorHeldEmails(TwoItems, More), 'HeldEmails: the last id');
  Check(More, 'HeldEmails: has_more');
  Last := CursorHeldEmails(LastPage, More);
  Check(not More and (Last = ''), 'HeldEmails: the last page');
  CheckEqualStr('x_2', CursorProducts(TwoItems, More), 'Products: the last id');
  Check(More, 'Products: has_more');
  Last := CursorProducts(LastPage, More);
  Check(not More and (Last = ''), 'Products: the last page');
  CheckEqualStr('x_2', CursorPurchaseOrders(TwoItems, More), 'PurchaseOrders: the last id');
  Check(More, 'PurchaseOrders: has_more');
  Last := CursorPurchaseOrders(LastPage, More);
  Check(not More and (Last = ''), 'PurchaseOrders: the last page');
  CheckEqualStr('x_2', CursorExpectedShipments(TwoItems, More), 'ExpectedShipments: the last id');
  Check(More, 'ExpectedShipments: has_more');
  Last := CursorExpectedShipments(LastPage, More);
  Check(not More and (Last = ''), 'ExpectedShipments: the last page');
  CheckEqualStr('x_2', CursorWebhookDeliveries(TwoItems, More), 'WebhookDeliveries: the last id');
  Check(More, 'WebhookDeliveries: has_more');
  Last := CursorWebhookDeliveries(LastPage, More);
  Check(not More and (Last = ''), 'WebhookDeliveries: the last page');
end;

procedure TestPagerGuards;
var
  Pager: TTrackberryPager;
  Node: TJsonNode;
  Page: TListShipmentsResponse;
  Failed: Boolean;
begin
  Pager := TTrackberryPager.Create;
  try
    Check(not Pager.HasCursor, 'no cursor yet');
    // has_more with no items
    Node := TJsonNode.Parse('{"object":"list","data":[],"has_more":true}');
    Page := TListShipmentsResponse.FromJson(Node);
    Failed := False;
    try
      try
        Pager.Advance(Page);
      except
        on ETrackberryPagingError do
          Failed := True;
      end;
      Check(Failed, 'has_more with no item raises');
    finally
      Page.Free;
      Node.Free;
    end;

    // a page without a data member at all
    Node := TJsonNode.Parse('{"object":"list","has_more":false}');
    Page := TListShipmentsResponse.FromJson(Node);
    try
      Check(not Pager.Advance(Page), 'no data, no more');
    finally
      Page.Free;
      Node.Free;
    end;

    // the same last item twice
    Node := TJsonNode.Parse(TwoItems);
    Page := TListShipmentsResponse.FromJson(Node);
    try
      Check(Pager.Advance(Page), 'first time');
      CheckEqualStr('x_2', Pager.Cursor, 'cursor');
      Check(Pager.HasCursor, 'has a cursor');
      Failed := False;
      try
        Pager.Advance(Page);
      except
        on ETrackberryPagingError do
          Failed := True;
      end;
      Check(Failed, 'a page ending on the same item again raises instead of looping');
    finally
      Page.Free;
      Node.Free;
    end;
  finally
    Pager.Free;
  end;
end;

function PageJson(const FirstId, SecondId: string; More: Boolean): string;
begin
  Result := '{"object":"list","data":[{"object":"shipment","id":"' + FirstId + '"}';
  if SecondId <> '' then
    Result := Result + ',{"object":"shipment","id":"' + SecondId + '"}';
  Result := Result + '],"has_more":';
  if More then
    Result := Result + 'true}'
  else
    Result := Result + 'false}';
end;

procedure TestLoopThroughTheClient;
var
  Fake: TFakeTransport;
  Client: TTestClient;
  Pager: TTrackberryPager;
  Params: TListShipmentsParams;
  Page: TListShipmentsResponse;
  Statuses: TArray<string>;
  Ids: string;
  More: Boolean;
  I: Integer;
begin
  Fake := TFakeTransport.Create;
  try
    Fake.Reply(200, PageJson('shp_6', 'shp_5', True));
    Fake.Reply(200, PageJson('shp_4', 'shp_3', True));
    Fake.Reply(200, PageJson('shp_2', '', False));
    Client := NewTestClient(Fake);
    Pager := TTrackberryPager.Create;
    Params := TListShipmentsParams.Create;
    try
      Statuses := nil;
      SetLength(Statuses, 1);
      Statuses[0] := 'ready';
      Params.ErpStatus := Statuses;
      Params.Limit := 2;
      Ids := '';
      repeat
        if Pager.HasCursor then
          Params.StartingAfter := Pager.Cursor;
        Page := Client.Shipments.ListShipments(Params);
        try
          for I := 0 to Page.Data.Count - 1 do
            Ids := Ids + Page.Data[I].Id + ' ';
          More := Pager.Advance(Page);
        finally
          Page.Free;
        end;
      until not More;
      CheckEqualStr('shp_6 shp_5 shp_4 shp_3 shp_2 ', Ids, 'every item, in order');
      CheckEqualInt(3, Fake.SeenCount, 'three pages');
      CheckEqualStr('/shipments?erp_status=ready&limit=2', Fake.Seen[0].Path, 'first page has no cursor');
      CheckEqualStr('/shipments?erp_status=ready&limit=2&starting_after=shp_5', Fake.Seen[1].Path, 'second page starts after the last id');
      CheckEqualStr('/shipments?erp_status=ready&limit=2&starting_after=shp_3', Fake.Seen[2].Path, 'third page');
      Check(not Pager.HasCursor, 'no cursor after the last page');
    finally
      Params.Free;
      Pager.Free;
      Client.Free;
    end;
  finally
    Fake.Free;
  end;
end;

procedure TestTariffsPageByKey;
var
  Fake: TFakeTransport;
  Client: TTestClient;
  Pager: TTrackberryPager;
  Params: TListFreeTimeTariffsParams;
  Page: TListFreeTimeTariffsResponse;
  More: Boolean;
begin
  Fake := TFakeTransport.Create;
  try
    Fake.Reply(200, TwoKeys);
    Fake.Reply(200, '{"object":"list","data":[{"key":"k3"}],"has_more":false}');
    Client := NewTestClient(Fake);
    Pager := TTrackberryPager.Create;
    Params := TListFreeTimeTariffsParams.Create;
    try
      repeat
        if Pager.HasCursor then
          Params.StartingAfter := Pager.Cursor;
        Page := Client.FreeTime.ListFreeTimeTariffs(Params);
        try
          More := Pager.Advance(Page);
        finally
          Page.Free;
        end;
      until not More;
      CheckEqualInt(2, Fake.SeenCount, 'two pages');
      Check(Pos('starting_after=k2', Fake.Seen[1].Path) > 0, 'the cursor is the last key: ' + Fake.Seen[1].Path);
    finally
      Params.Free;
      Pager.Free;
      Client.Free;
    end;
  finally
    Fake.Free;
  end;
end;

procedure RunPagingTests;
begin
  RunTest('paging: the cursor of every paged list', TestEveryListType);
  RunTest('paging: guards', TestPagerGuards);
  RunTest('paging: a loop through the client', TestLoopThroughTheClient);
  RunTest('paging: tariffs page by key', TestTariffsPageByKey);
end;

end.
