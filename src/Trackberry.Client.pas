{$IFDEF FPC}{$MODE DELPHIUNICODE}{$H+}{$ENDIF}
unit Trackberry.Client;

{ The entry point to the Trackberry API for Delphi 10 Seattle and later and Free Pascal 3.2.2.

  TTrackberryClient has one property per section of the API reference (Shipments,
  ShipmentActions, Documents, ...), each the generated TTrackberry<Section>Api class (unit Trackberry.Api.<Section>), with the
  token, the pinned API version, retries, automatic idempotency keys and typed errors applied
  to every call. A call returns the generated model (you free it) and raises an
  ETrackberryError (or a subclass) for any answer outside 2xx, once the retries are spent.

  Hand-written; the generated units are in src/generated. }

interface

uses
  {$IFDEF FPC}SysUtils{$ELSE}System.SysUtils{$ENDIF},
  Trackberry.Runtime.Json, Trackberry.Runtime.Hash, Trackberry.Runtime.Http,
  Trackberry.Runtime.Client, Trackberry.Runtime.Types, Trackberry.Models,
  Trackberry.Api.AlertsAndChecks, Trackberry.Api.Automations, Trackberry.Api.BiFeeds,
  Trackberry.Api.Companies, Trackberry.Api.CustomerLinks, Trackberry.Api.Documents,
  Trackberry.Api.Emails, Trackberry.Api.EmailsAndClaimPacks, Trackberry.Api.ErpSandbox,
  Trackberry.Api.FreeTime, Trackberry.Api.Labels, Trackberry.Api.Organization,
  Trackberry.Api.PackingLines, Trackberry.Api.PreAllocations,
  Trackberry.Api.ProductsAndOrders, Trackberry.Api.SavedViews,
  Trackberry.Api.ShipmentActions, Trackberry.Api.ShipmentNotes, Trackberry.Api.Shipments,
  Trackberry.Api.Specification, Trackberry.Api.Warehouse, Trackberry.Api.Webhooks;

const
  { This SDK's version, sent in the User-Agent. }
  TrackberrySdkVersion = '0.2.0';
  { The environment variable read when no token is passed. }
  TrackberryTokenEnvironmentVariable = 'TRACKBERRY_API_TOKEN';
  TrackberryDefaultBaseUrl = 'https://trackberry.com/api/v1';
  { The User-Agent every request carries, so the request log can tell SDK traffic apart. }
  TrackberryUserAgent = 'trackberry-delphi/' + TrackberrySdkVersion;

type
  { An answer outside 2xx from the API, after any retries. Branch on Code, show Message to
    people. Strings the answer did not carry are ''. The subclasses follow ErrorType:
    ETrackberryAuthenticationError (401), ETrackberryPermissionError (403),
    ETrackberryNotFoundError (404), ETrackberryInvalidRequestError (400, 409, 422; and its
    ETrackberryIdempotencyError), ETrackberryRateLimitError (429). Anything else, a 5xx
    included, is a plain ETrackberryError.
    StatusCode, ResponseBody, Headers (an owned copy) and RetryAfterMs (-1 when the answer had
    no Retry-After) are inherited from EApiError. }
  ETrackberryError = class(EApiError)
  public
    { The broad class of the error, e.g. invalid_request_error; '' when the body is not the
      API's error body (a proxy's error page). }
    ErrorType: string;
    { The error code, e.g. not_found or idempotency_key_reused. A plain string: codes this
      SDK does not know yet arrive as they are. }
    Code: string;
    { The parameter or header the error is about, when there is one. }
    Param: string;
    { The request's id (X-Request-Id), to quote to support. }
    RequestId: string;
    { The API's message as a UnicodeString. Message holds the same text, but Free Pascal stores
      Exception.Message as an AnsiString, which loses characters outside the system code page;
      show ErrorMessage to people. }
    ErrorMessage: string;
    constructor CreateTrackberry(AStatusCode: Integer; const AMessage, AErrorType, ACode,
      AParam, ARequestId: string; ARetryAfterMs: Int64; const AResponseBody: string;
      AHeaders: THttpHeaders);
    { The Location header, set with idempotency_response_too_large (read the object there). }
    function Location: string;
    { The first value of a response header, or ''. }
    function Header(const Name: string): string;
  end;

  { 401: the token is missing, malformed, revoked or expired. }
  ETrackberryAuthenticationError = class(ETrackberryError);
  { 403: the token may not do this (a read token writing: insufficient_scope; a billing block). }
  ETrackberryPermissionError = class(ETrackberryError);
  { 404: no such object in the token's organization. }
  ETrackberryNotFoundError = class(ETrackberryError);
  { 400, 409 and the like: the request cannot be done as sent; Param names the culprit. }
  ETrackberryInvalidRequestError = class(ETrackberryError);
  { An Idempotency-Key problem: idempotency_key_reused (400), idempotency_response_too_large
    (409, read the object at Location), idempotency_key_required, or
    idempotency_key_in_progress once the retries are spent. }
  ETrackberryIdempotencyError = class(ETrackberryInvalidRequestError);
  { 429 after the retries: wait RetryAfterMs before trying again. }
  ETrackberryRateLimitError = class(ETrackberryError);

  { A paged list that cannot be continued (has_more with no item to continue after, or a page
    that ends on the same item twice). }
  ETrackberryPagingError = class(Exception);

  { Settings for a TTrackberryClient. The client copies what it needs; it does not keep this
    object (nor the token), so free it whenever you like after creating the client. }
  TTrackberryOptions = class
  public
    { The API token (tb_...), sent as Authorization: Bearer. When empty, the client reads
      TRACKBERRY_API_TOKEN. Surrounding whitespace is trimmed. }
    ApiToken: string;
    { The API's base URL, default https://trackberry.com/api/v1. }
    BaseUrl: string;
    { The Trackberry-Version header sent on every request: by default the API version this SDK
      was generated from (TrackberryApiVersion), so answers keep the shape the SDK was built
      for even after the organization's pin moves. Set it to '' to send none and get the
      organization's pinned version. A generated call's TrackberryVersion parameter still wins
      for that call. }
    ApiVersion: string;
    { How many times a failed request is retried (429, 502, 503, 504, a connection failure or
      timeout, and a 409 idempotency_key_in_progress). Default 3; 0 turns retries off. A GET is
      always retried; a write only when it carries an Idempotency-Key. }
    MaxRetries: Integer;
    { The longest wait between two tries in milliseconds (default 30000). A Retry-After longer
      than this is not waited for: the error is raised with RetryAfterMs set instead. }
    MaxRetryDelayMs: Integer;
    { How long one try may take, in milliseconds (default 100000). }
    TimeoutMs: Integer;
    { The transport requests go through, for a proxy, custom TLS settings or tests. The client
      does not free it. Default (nil): DefaultTransport (WinHTTP on Windows, fphttpclient on
      Free Pascal elsewhere, System.Net.HttpClient on Delphi elsewhere), which the client owns and frees. }
    Transport: THttpTransport;
    constructor Create;
  end;

  TTrackberryClient = class(TApiClientBase)
  private
    FOwnedOptions: TApiClientOptions;
    FToken: string;
    FApiVersion: string;
    FSandbox: Integer;  // 0 not asked yet, 1 live, 2 sandbox
    FAlertsAndChecks: TTrackberryAlertsAndChecksApi;
    FAutomations: TTrackberryAutomationsApi;
    FBiFeeds: TTrackberryBiFeedsApi;
    FCompanies: TTrackberryCompaniesApi;
    FCustomerLinks: TTrackberryCustomerLinksApi;
    FDocuments: TTrackberryDocumentsApi;
    FErpSandbox: TTrackberryErpSandboxApi;
    FEmails: TTrackberryEmailsApi;
    FEmailsAndClaimPacks: TTrackberryEmailsAndClaimPacksApi;
    FFreeTime: TTrackberryFreeTimeApi;
    FLabels: TTrackberryLabelsApi;
    FOrganization: TTrackberryOrganizationApi;
    FPackingLines: TTrackberryPackingLinesApi;
    FPreAllocations: TTrackberryPreAllocationsApi;
    FProductsAndOrders: TTrackberryProductsAndOrdersApi;
    FSavedViews: TTrackberrySavedViewsApi;
    FShipmentActions: TTrackberryShipmentActionsApi;
    FShipmentNotes: TTrackberryShipmentNotesApi;
    FShipments: TTrackberryShipmentsApi;
    FSpecification: TTrackberrySpecificationApi;
    FWarehouse: TTrackberryWarehouseApi;
    FWebhooks: TTrackberryWebhooksApi;
    procedure CreateApis;
  protected
    procedure PrepareRequest(Request: THttpRequest); override;
    function IsRetryable(Request: THttpRequest; Response: THttpResponse): Boolean; override;
    function CreateError(Request: THttpRequest; Response: THttpResponse): EApiError; override;
  public
    { A client with the given token ('' reads TRACKBERRY_API_TOKEN) and the default options.
      Raises EArgumentException when there is no token or it contains spaces or control
      characters. }
    constructor Create(const AApiToken: string); reintroduce;
    { A client with the given options (copied; the caller keeps Options and may free it). }
    constructor CreateWithOptions(Options: TTrackberryOptions);
    destructor Destroy; override;

    { Whether the token belongs to a sandbox organization (sandbox from get_organization).
      Asked once, then remembered. }
    function IsSandbox: Boolean;

    { Monitoring alerts and document checks. }
    property AlertsAndChecks: TTrackberryAlertsAndChecksApi read FAlertsAndChecks;
    { Automations and their runs. }
    property Automations: TTrackberryAutomationsApi read FAutomations;
    { The flat BI feeds. }
    property BiFeeds: TTrackberryBiFeedsApi read FBiFeeds;
    { Suppliers, forwarders and customers. }
    property Companies: TTrackberryCompaniesApi read FCompanies;
    { Customer tracking links. }
    property CustomerLinks: TTrackberryCustomerLinksApi read FCustomerLinks;
    { Documents: read, download, file. }
    property Documents: TTrackberryDocumentsApi read FDocuments;
    { An ERP sandbox's simulations. }
    property ErpSandbox: TTrackberryErpSandboxApi read FErpSandbox;
    { A shipment's emails and the held ones. }
    property Emails: TTrackberryEmailsApi read FEmails;
    { Emails to third parties and claim packs. }
    property EmailsAndClaimPacks: TTrackberryEmailsAndClaimPacksApi read FEmailsAndClaimPacks;
    { Demurrage and detention free time. }
    property FreeTime: TTrackberryFreeTimeApi read FFreeTime;
    { Labels. }
    property Labels: TTrackberryLabelsApi read FLabels;
    { The token's organization. }
    property Organization: TTrackberryOrganizationApi read FOrganization;
    { Packing lines. }
    property PackingLines: TTrackberryPackingLinesApi read FPackingLines;
    { Boxes set aside for customers. }
    property PreAllocations: TTrackberryPreAllocationsApi read FPreAllocations;
    { Products, purchase orders and expected shipments. }
    property ProductsAndOrders: TTrackberryProductsAndOrdersApi read FProductsAndOrders;
    { Saved views. }
    property SavedViews: TTrackberrySavedViewsApi read FSavedViews;
    { Writes on a shipment: labels, archive, ERP confirmation and export, tracking, ... }
    property ShipmentActions: TTrackberryShipmentActionsApi read FShipmentActions;
    { A shipment's notes. }
    property ShipmentNotes: TTrackberryShipmentNotesApi read FShipmentNotes;
    { Shipments and what hangs off them, the ERP consignment included. }
    property Shipments: TTrackberryShipmentsApi read FShipments;
    { The OpenAPI document. }
    property Specification: TTrackberrySpecificationApi read FSpecification;
    { Warehouses, closures and delivery days. }
    property Warehouse: TTrackberryWarehouseApi read FWarehouse;
    { Webhook endpoints and deliveries. }
    property Webhooks: TTrackberryWebhooksApi read FWebhooks;
  end;

  { Walks a paged list (has_more + data). Keep one pager per list you walk; for each page call
    Advance with the page before freeing it. It records the last item's id (a tariff's key) as
    the cursor and says whether another page follows. Use Cursor as the next call's
    StartingAfter:

      Pager := TTrackberryPager.Create;
      Params := TListShipmentsParams.Create;
      try
        repeat
          if Pager.HasCursor then
            Params.StartingAfter := Pager.Cursor;
          Page := Client.Shipments.ListShipments(Params);
          try
            for I := 0 to Page.Data.Count - 1 do
              Process(Page.Data[I]);
            More := Pager.Advance(Page);
          finally
            Page.Free;
          end;
        until not More;
      finally
        Params.Free;
        Pager.Free;
      end;

    One Advance overload per paged operation. Advance raises ETrackberryPagingError when a page
    says has_more but has no item to continue after, or ends on an item it already ended on
    (rather than looping forever). }
  TTrackberryPager = class
  private
    FCursor: string;
    function Step(HasMore: Boolean; ItemCount: Integer; const LastKey: string): Boolean;
  public
    { The id to pass as StartingAfter for the next page; '' before the first page and after the last. }
    property Cursor: string read FCursor;
    function HasCursor: Boolean;
    { list_shipments }
    function Advance(Page: TListShipmentsResponse): Boolean; overload;
    { list_pending_shipments }
    function Advance(Page: TListPendingShipmentsResponse): Boolean; overload;
    { list_shipment_messages }
    function Advance(Page: TListShipmentMessagesResponse): Boolean; overload;
    { list_shipment_share_links }
    function Advance(Page: TListShipmentShareLinksResponse): Boolean; overload;
    { list_erp_import_reports }
    function Advance(Page: TListErpImportReportsResponse): Boolean; overload;
    { list_companies }
    function Advance(Page: TListCompaniesResponse): Boolean; overload;
    { list_alerts }
    function Advance(Page: TListAlertsResponse): Boolean; overload;
    { list_checks }
    function Advance(Page: TListChecksResponse): Boolean; overload;
    { list_warehouses }
    function Advance(Page: TListWarehousesResponse): Boolean; overload;
    { list_warehouse_closures }
    function Advance(Page: TListWarehouseClosuresResponse): Boolean; overload;
    { list_labels }
    function Advance(Page: TListLabelsResponse): Boolean; overload;
    { list_automation_runs }
    function Advance(Page: TListAutomationRunsResponse): Boolean; overload;
    { list_carrier_free_times }
    function Advance(Page: TListCarrierFreeTimesResponse): Boolean; overload;
    { list_free_time_rules }
    function Advance(Page: TListFreeTimeRulesResponse): Boolean; overload;
    { list_free_time_tariffs (paged by key) }
    function Advance(Page: TListFreeTimeTariffsResponse): Boolean; overload;
    { list_held_emails }
    function Advance(Page: TListHeldEmailsResponse): Boolean; overload;
    { list_products }
    function Advance(Page: TListProductsResponse): Boolean; overload;
    { list_purchase_orders }
    function Advance(Page: TListPurchaseOrdersResponse): Boolean; overload;
    { list_expected_shipments }
    function Advance(Page: TListExpectedShipmentsResponse): Boolean; overload;
    { list_webhook_deliveries }
    function Advance(Page: TListWebhookDeliveriesResponse): Boolean; overload;
  end;

{ Whether the SDK gives a write on this method and path (relative to the base URL, e.g.
  /shipments/shp_1) an automatic Idempotency-Key: every write except POST /shipments,
  POST /documents and POST /shipments/<id>/simulations, which keep the key their own way. }
function TakesAutomaticIdempotencyKey(const Method, Path: string): Boolean;

{ The token to use: the given one, else the one from the environment, trimmed (a token read from
  a file or a secrets store often ends in a newline). Raises EArgumentException when there is
  none or it holds spaces or control characters. }
function ResolveApiToken(const Given, FromEnvironment: string): string;

{ Whether this is a file download (GET /documents/<id>/file, GET /claim_packs/<id>/file). }
function IsFileDownload(const Method, Path: string): Boolean;

implementation

{ ---- request classification ---- }

function IsWriteMethod(const Method: string): Boolean;
var
  M: string;
begin
  M := UpperCase(Method);
  Result := (M <> 'GET') and (M <> 'HEAD');
end;

{ True for /<First>/<one segment>/<Last>, with an optional trailing slash already cut. }
function IsThreeSegmentPath(const Path, First, Last: string): Boolean;
var
  Lead, Tail, Mid: string;
begin
  Lead := '/' + First + '/';
  Tail := '/' + Last;
  Result := False;
  if Length(Path) <= Length(Lead) + Length(Tail) then
    Exit;
  if Copy(Path, 1, Length(Lead)) <> Lead then
    Exit;
  if Copy(Path, Length(Path) - Length(Tail) + 1, Length(Tail)) <> Tail then
    Exit;
  Mid := Copy(Path, Length(Lead) + 1, Length(Path) - Length(Lead) - Length(Tail));
  Result := (Mid <> '') and (Pos('/', Mid) = 0);
end;

function CutTrailingSlash(const Path: string): string;
begin
  Result := Path;
  if (Length(Result) > 1) and (Result[Length(Result)] = '/') then
    SetLength(Result, Length(Result) - 1);
end;

function TakesAutomaticIdempotencyKey(const Method, Path: string): Boolean;
var
  P: string;
begin
  Result := IsWriteMethod(Method);
  if not Result then
    Exit;
  if UpperCase(Method) = 'POST' then
  begin
    // track_shipment, upload_document and simulate_shipment_event keep their own handling of
    // Idempotency-Key (shared by the organization's tokens, no Idempotent-Replayed header):
    // the SDK never makes one up for them. send_webhook_test_event and
    // redeliver_webhook_delivery also keep their key their own way, but a random key per call
    // there only makes that call's retries safe, so they get one.
    P := CutTrailingSlash(Path);
    if (P = '/shipments') or (P = '/documents') or IsThreeSegmentPath(P, 'shipments', 'simulations') then
      Result := False;
  end;
end;

function IsFileDownload(const Method, Path: string): Boolean;
var
  P: string;
begin
  Result := False;
  if UpperCase(Method) <> 'GET' then
    Exit;
  P := CutTrailingSlash(Path);
  Result := IsThreeSegmentPath(P, 'documents', 'file') or IsThreeSegmentPath(P, 'claim_packs', 'file');
end;

{ The request's path below the base URL, without the query. }
function RelativePath(const Url, BaseUrl: string): string;
var
  I: Integer;
begin
  Result := Url;
  if (BaseUrl <> '') and (Copy(Result, 1, Length(BaseUrl)) = BaseUrl) then
    Result := Copy(Result, Length(BaseUrl) + 1, MaxInt);
  I := Pos('?', Result);
  if I > 0 then
    Result := Copy(Result, 1, I - 1);
  I := Pos('#', Result);
  if I > 0 then
    Result := Copy(Result, 1, I - 1);
  if Result = '' then
    Result := '/';
end;

{ ---- error body ---- }

function StringMember(Node: TJsonNode; const Name: string): string;
var
  Child: TJsonNode;
begin
  Result := '';
  Child := Node.Find(Name);
  if (Child <> nil) and (Child.Kind = jkString) then
    Result := Child.AsString;
end;

// Reads the body { "error": { type, code, message, param } } leniently: whatever is missing or
// not a string stays empty. A body that is not JSON (an HTML page from a proxy) gives all empty.
procedure ParseErrorBody(const Body: string; out ErrType, Code, Msg, Param: string);
var
  Root, Err: TJsonNode;
begin
  ErrType := '';
  Code := '';
  Msg := '';
  Param := '';
  if Trim(Body) = '' then
    Exit;
  try
    Root := TJsonNode.Parse(Body);
  except
    on EJsonError do
      Exit;
  end;
  try
    if Root.Kind = jkObject then
    begin
      Err := Root.Find('error');
      if (Err <> nil) and (Err.Kind = jkObject) then
      begin
        ErrType := StringMember(Err, 'type');
        Code := StringMember(Err, 'code');
        Msg := StringMember(Err, 'message');
        Param := StringMember(Err, 'param');
      end;
    end;
  finally
    Root.Free;
  end;
end;

{ When the body is not the API's (a proxy, a load balancer), the status decides. }
function ErrorTypeForStatus(Status: Integer): string;
begin
  case Status of
    401: Result := 'authentication_error';
    403: Result := 'permission_error';
    404: Result := 'not_found_error';
    429: Result := 'rate_limit_error';
    400, 409, 422: Result := 'invalid_request_error';
  else
    Result := '';
  end;
end;

{ ---- ETrackberryError ---- }

constructor ETrackberryError.CreateTrackberry(AStatusCode: Integer; const AMessage, AErrorType,
  ACode, AParam, ARequestId: string; ARetryAfterMs: Int64; const AResponseBody: string;
  AHeaders: THttpHeaders);
begin
  inherited CreateApi(AStatusCode, AResponseBody, AHeaders, ARetryAfterMs);
  Message := Trackberry.Runtime.Types.ErrorText(AMessage);
  ErrorMessage := AMessage;
  ErrorType := AErrorType;
  Code := ACode;
  Param := AParam;
  RequestId := ARequestId;
end;

function ETrackberryError.Location: string;
begin
  Result := Header('Location');
end;

function ETrackberryError.Header(const Name: string): string;
begin
  if Headers <> nil then
    Result := Headers.Value(Name)
  else
    Result := '';
end;

{ ---- options ---- }

constructor TTrackberryOptions.Create;
begin
  inherited Create;
  BaseUrl := TrackberryDefaultBaseUrl;
  ApiVersion := TrackberryApiVersion;
  MaxRetries := 3;
  MaxRetryDelayMs := 30000;
  TimeoutMs := 100000;
end;

{ ---- client ---- }

function IsBlankOrControl(C: Char): Boolean;
begin
  Result := (Ord(C) <= 32) or ((Ord(C) >= 127) and (Ord(C) <= 160)) or
    ((Ord(C) >= $2000) and (Ord(C) <= $200B)) or (Ord(C) = $2028) or (Ord(C) = $2029) or
    (Ord(C) = $202F) or (Ord(C) = $205F) or (Ord(C) = $3000) or (Ord(C) = $FEFF);
end;

function ResolveApiToken(const Given, FromEnvironment: string): string;
var
  I: Integer;
begin
  Result := Trim(Given);
  if Result = '' then
    Result := Trim(FromEnvironment);
  if Result = '' then
    raise EArgumentException.Create('No API token: pass one, or set ' +
      TrackberryTokenEnvironmentVariable + '.');
  for I := 1 to Length(Result) do
    if IsBlankOrControl(Result[I]) then
      raise EArgumentException.Create('The API token contains spaces or control characters.');
end;

function NormalizeBaseUrl(const Url: string): string;
var
  Lower: string;
begin
  Result := Trim(Url);
  while (Length(Result) > 0) and (Result[Length(Result)] = '/') do
    SetLength(Result, Length(Result) - 1);
  Lower := AsciiLowerCase(Result);
  if not ((Copy(Lower, 1, 8) = 'https://') or (Copy(Lower, 1, 7) = 'http://')) or
    (Length(Result) <= 8) then
    raise EArgumentException.Create('BaseUrl must be an absolute http or https URL.');
end;

constructor TTrackberryClient.Create(const AApiToken: string);
var
  Options: TTrackberryOptions;
begin
  Options := TTrackberryOptions.Create;
  try
    Options.ApiToken := AApiToken;
    CreateWithOptions(Options);
  finally
    Options.Free;
  end;
end;

constructor TTrackberryClient.CreateWithOptions(Options: TTrackberryOptions);
var
  Token, BaseUrl, Version: string;
  I: Integer;
  Opts: TApiClientOptions;
  Transport: THttpTransport;
  Owns: Boolean;
begin
  if Options = nil then
    raise EArgumentException.Create('Options is nil.');
  Token := ResolveApiToken(Options.ApiToken,
    GetEnvironmentVariable(TrackberryTokenEnvironmentVariable));
  BaseUrl := NormalizeBaseUrl(Options.BaseUrl);
  Version := Trim(Options.ApiVersion);
  for I := 1 to Length(Version) do
    if (Ord(Version[I]) < 32) or (Ord(Version[I]) = 127) then
      raise EArgumentException.Create('ApiVersion contains control characters.');
  if Options.MaxRetries < 0 then
    raise EArgumentException.Create('MaxRetries cannot be negative.');
  if Options.MaxRetryDelayMs < 0 then
    raise EArgumentException.Create('MaxRetryDelayMs cannot be negative.');
  if Options.TimeoutMs <= 0 then
    raise EArgumentException.Create('TimeoutMs must be positive.');

  Opts := TApiClientOptions.Create;
  try
    Opts.BaseUrl := BaseUrl;
    Opts.MaxRetries := Options.MaxRetries;
    Opts.MaxRetryDelayMs := Options.MaxRetryDelayMs;
    Opts.TimeoutMs := Options.TimeoutMs;
    Opts.UserAgent := TrackberryUserAgent;
    Transport := Options.Transport;
    Owns := Transport = nil;
    if Owns then
      Transport := DefaultTransport;
    inherited Create(Opts, Transport, Owns);
  except
    Opts.Free;
    raise;
  end;
  FOwnedOptions := Opts;
  FToken := Token;
  FApiVersion := Version;
  CreateApis;
end;

procedure TTrackberryClient.CreateApis;
begin
  FAlertsAndChecks := TTrackberryAlertsAndChecksApi.Create(Self);
  FAutomations := TTrackberryAutomationsApi.Create(Self);
  FBiFeeds := TTrackberryBiFeedsApi.Create(Self);
  FCompanies := TTrackberryCompaniesApi.Create(Self);
  FCustomerLinks := TTrackberryCustomerLinksApi.Create(Self);
  FDocuments := TTrackberryDocumentsApi.Create(Self);
  FErpSandbox := TTrackberryErpSandboxApi.Create(Self);
  FEmails := TTrackberryEmailsApi.Create(Self);
  FEmailsAndClaimPacks := TTrackberryEmailsAndClaimPacksApi.Create(Self);
  FFreeTime := TTrackberryFreeTimeApi.Create(Self);
  FLabels := TTrackberryLabelsApi.Create(Self);
  FOrganization := TTrackberryOrganizationApi.Create(Self);
  FPackingLines := TTrackberryPackingLinesApi.Create(Self);
  FPreAllocations := TTrackberryPreAllocationsApi.Create(Self);
  FProductsAndOrders := TTrackberryProductsAndOrdersApi.Create(Self);
  FSavedViews := TTrackberrySavedViewsApi.Create(Self);
  FShipmentActions := TTrackberryShipmentActionsApi.Create(Self);
  FShipmentNotes := TTrackberryShipmentNotesApi.Create(Self);
  FShipments := TTrackberryShipmentsApi.Create(Self);
  FSpecification := TTrackberrySpecificationApi.Create(Self);
  FWarehouse := TTrackberryWarehouseApi.Create(Self);
  FWebhooks := TTrackberryWebhooksApi.Create(Self);
end;

destructor TTrackberryClient.Destroy;
begin
  FAlertsAndChecks.Free;
  FAutomations.Free;
  FBiFeeds.Free;
  FCompanies.Free;
  FCustomerLinks.Free;
  FDocuments.Free;
  FErpSandbox.Free;
  FEmails.Free;
  FEmailsAndClaimPacks.Free;
  FFreeTime.Free;
  FLabels.Free;
  FOrganization.Free;
  FPackingLines.Free;
  FPreAllocations.Free;
  FProductsAndOrders.Free;
  FSavedViews.Free;
  FShipmentActions.Free;
  FShipmentNotes.Free;
  FShipments.Free;
  FSpecification.Free;
  FWarehouse.Free;
  FWebhooks.Free;
  FOwnedOptions.Free;
  inherited Destroy;
end;

procedure TTrackberryClient.PrepareRequest(Request: THttpRequest);
var
  Path: string;
begin
  inherited PrepareRequest(Request);
  Path := RelativePath(Request.Url, Options.BaseUrl);

  if Request.Headers.Value('Authorization') = '' then
    Request.Headers.SetValue('Authorization', 'Bearer ' + FToken);

  if (FApiVersion <> '') and (Request.Headers.Value('Trackberry-Version') = '') then
    Request.Headers.SetValue('Trackberry-Version', FApiVersion);

  Request.Headers.SetValue('User-Agent', TrackberryUserAgent);

  // An explicitly empty key (a caller passing '') would send a blank header the API rejects.
  if Request.Headers.Has('Idempotency-Key') and (Request.Headers.Value('Idempotency-Key') = '') then
    raise EArgumentException.Create('The Idempotency-Key is empty: pass a key or none.');

  // One key per call, kept across the retries (PrepareRequest runs once, before the first try).
  if TakesAutomaticIdempotencyKey(Request.Method, Path) and
    (Request.Headers.Value('Idempotency-Key') = '') then
    Request.Headers.SetValue('Idempotency-Key', NewUuidV4);

  // The generated client asks a file download for the file only. The API ignores Accept
  // there, a proxy may not.
  if IsFileDownload(Request.Method, Path) then
    Request.Headers.SetValue('Accept', 'application/octet-stream, application/json');
end;

function TTrackberryClient.IsRetryable(Request: THttpRequest; Response: THttpResponse): Boolean;
var
  ErrType, Code, Msg, Param: string;
begin
  Result := inherited IsRetryable(Request, Response);
  if (not Result) and (Response.StatusCode = 409) then
  begin
    // the first request with this Idempotency-Key is still running
    ParseErrorBody(Response.BodyText, ErrType, Code, Msg, Param);
    Result := Code = 'idempotency_key_in_progress';
  end;
end;

{ The request is not needed: the answer alone decides the error. }
{$IFDEF FPC}{$PUSH}{$HINTS OFF}{$ENDIF}
function TTrackberryClient.CreateError(Request: THttpRequest; Response: THttpResponse): EApiError;
var
  ErrType, Code, Msg, Param, Kind, RequestId, Body: string;
  Status: Integer;
  RetryAfter: Int64;
begin
  Status := Response.StatusCode;
  Body := Response.BodyText;
  ParseErrorBody(Body, ErrType, Code, Msg, Param);
  if Msg = '' then
    Msg := 'The API answered ' + Int64ToText(Status);
  RequestId := Response.Headers.Value('X-Request-Id');
  RetryAfter := ParseRetryAfterMs(Response.Headers.Value('Retry-After'), UtcNow);
  Kind := ErrType;
  if Kind = '' then
    Kind := ErrorTypeForStatus(Status);

  if Kind = 'authentication_error' then
    Result := ETrackberryAuthenticationError.CreateTrackberry(Status, Msg, ErrType, Code, Param,
      RequestId, RetryAfter, Body, Response.Headers)
  else if Kind = 'permission_error' then
    Result := ETrackberryPermissionError.CreateTrackberry(Status, Msg, ErrType, Code, Param,
      RequestId, RetryAfter, Body, Response.Headers)
  else if Kind = 'not_found_error' then
    Result := ETrackberryNotFoundError.CreateTrackberry(Status, Msg, ErrType, Code, Param,
      RequestId, RetryAfter, Body, Response.Headers)
  else if Kind = 'rate_limit_error' then
    Result := ETrackberryRateLimitError.CreateTrackberry(Status, Msg, ErrType, Code, Param,
      RequestId, RetryAfter, Body, Response.Headers)
  else if Kind = 'invalid_request_error' then
  begin
    if Copy(Code, 1, Length('idempotency_')) = 'idempotency_' then
      Result := ETrackberryIdempotencyError.CreateTrackberry(Status, Msg, ErrType, Code, Param,
        RequestId, RetryAfter, Body, Response.Headers)
    else
      Result := ETrackberryInvalidRequestError.CreateTrackberry(Status, Msg, ErrType, Code, Param,
        RequestId, RetryAfter, Body, Response.Headers);
  end
  else
    Result := ETrackberryError.CreateTrackberry(Status, Msg, ErrType, Code, Param, RequestId,
      RetryAfter, Body, Response.Headers);
end;
{$IFDEF FPC}{$POP}{$ENDIF}

function TTrackberryClient.IsSandbox: Boolean;
var
  Org: TOrganization;
begin
  if FSandbox = 0 then
  begin
    Org := FOrganization.GetOrganization;
    try
      if Org = nil then
        raise ETrackberryError.CreateTrackberry(0, 'get_organization answered with no organization.',
          '', '', '', '', -1, '', nil);
      if Org.Sandbox then
        FSandbox := 2
      else
        FSandbox := 1;
    finally
      Org.Free;
    end;
  end;
  Result := FSandbox = 2;
end;

{ ---- pager ---- }

function TTrackberryPager.HasCursor: Boolean;
begin
  Result := FCursor <> '';
end;

function TTrackberryPager.Step(HasMore: Boolean; ItemCount: Integer; const LastKey: string): Boolean;
begin
  Result := HasMore;
  if not HasMore then
  begin
    FCursor := '';
    Exit;
  end;
  if (ItemCount = 0) or (LastKey = '') then
    raise ETrackberryPagingError.Create('A list said has_more with no item to continue after.');
  // a cursor that does not move would fetch the same page forever
  if LastKey = FCursor then
    raise ETrackberryPagingError.Create(Trackberry.Runtime.Types.ErrorText(
      'A list ended a page on ' + LastKey + ' again; stopping rather than looping.'));
  FCursor := LastKey;
end;

function TTrackberryPager.Advance(Page: TListShipmentsResponse): Boolean;
begin
  if (Page.Data <> nil) and (Page.Data.Count > 0) then
    Result := Step(Page.HasMore, Page.Data.Count, Page.Data[Page.Data.Count - 1].Id)
  else
    Result := Step(Page.HasMore, 0, '');
end;

function TTrackberryPager.Advance(Page: TListPendingShipmentsResponse): Boolean;
begin
  if (Page.Data <> nil) and (Page.Data.Count > 0) then
    Result := Step(Page.HasMore, Page.Data.Count, Page.Data[Page.Data.Count - 1].Id)
  else
    Result := Step(Page.HasMore, 0, '');
end;

function TTrackberryPager.Advance(Page: TListShipmentMessagesResponse): Boolean;
begin
  if (Page.Data <> nil) and (Page.Data.Count > 0) then
    Result := Step(Page.HasMore, Page.Data.Count, Page.Data[Page.Data.Count - 1].Id)
  else
    Result := Step(Page.HasMore, 0, '');
end;

function TTrackberryPager.Advance(Page: TListShipmentShareLinksResponse): Boolean;
begin
  if (Page.Data <> nil) and (Page.Data.Count > 0) then
    Result := Step(Page.HasMore, Page.Data.Count, Page.Data[Page.Data.Count - 1].Id)
  else
    Result := Step(Page.HasMore, 0, '');
end;

function TTrackberryPager.Advance(Page: TListErpImportReportsResponse): Boolean;
begin
  if (Page.Data <> nil) and (Page.Data.Count > 0) then
    Result := Step(Page.HasMore, Page.Data.Count, Page.Data[Page.Data.Count - 1].Id)
  else
    Result := Step(Page.HasMore, 0, '');
end;

function TTrackberryPager.Advance(Page: TListCompaniesResponse): Boolean;
begin
  if (Page.Data <> nil) and (Page.Data.Count > 0) then
    Result := Step(Page.HasMore, Page.Data.Count, Page.Data[Page.Data.Count - 1].Id)
  else
    Result := Step(Page.HasMore, 0, '');
end;

function TTrackberryPager.Advance(Page: TListAlertsResponse): Boolean;
begin
  if (Page.Data <> nil) and (Page.Data.Count > 0) then
    Result := Step(Page.HasMore, Page.Data.Count, Page.Data[Page.Data.Count - 1].Id)
  else
    Result := Step(Page.HasMore, 0, '');
end;

function TTrackberryPager.Advance(Page: TListChecksResponse): Boolean;
begin
  if (Page.Data <> nil) and (Page.Data.Count > 0) then
    Result := Step(Page.HasMore, Page.Data.Count, Page.Data[Page.Data.Count - 1].Id)
  else
    Result := Step(Page.HasMore, 0, '');
end;

function TTrackberryPager.Advance(Page: TListWarehousesResponse): Boolean;
begin
  if (Page.Data <> nil) and (Page.Data.Count > 0) then
    Result := Step(Page.HasMore, Page.Data.Count, Page.Data[Page.Data.Count - 1].Id)
  else
    Result := Step(Page.HasMore, 0, '');
end;

function TTrackberryPager.Advance(Page: TListWarehouseClosuresResponse): Boolean;
begin
  if (Page.Data <> nil) and (Page.Data.Count > 0) then
    Result := Step(Page.HasMore, Page.Data.Count, Page.Data[Page.Data.Count - 1].Id)
  else
    Result := Step(Page.HasMore, 0, '');
end;

function TTrackberryPager.Advance(Page: TListLabelsResponse): Boolean;
begin
  if (Page.Data <> nil) and (Page.Data.Count > 0) then
    Result := Step(Page.HasMore, Page.Data.Count, Page.Data[Page.Data.Count - 1].Id)
  else
    Result := Step(Page.HasMore, 0, '');
end;

function TTrackberryPager.Advance(Page: TListAutomationRunsResponse): Boolean;
begin
  if (Page.Data <> nil) and (Page.Data.Count > 0) then
    Result := Step(Page.HasMore, Page.Data.Count, Page.Data[Page.Data.Count - 1].Id)
  else
    Result := Step(Page.HasMore, 0, '');
end;

function TTrackberryPager.Advance(Page: TListCarrierFreeTimesResponse): Boolean;
begin
  if (Page.Data <> nil) and (Page.Data.Count > 0) then
    Result := Step(Page.HasMore, Page.Data.Count, Page.Data[Page.Data.Count - 1].Id)
  else
    Result := Step(Page.HasMore, 0, '');
end;

function TTrackberryPager.Advance(Page: TListFreeTimeRulesResponse): Boolean;
begin
  if (Page.Data <> nil) and (Page.Data.Count > 0) then
    Result := Step(Page.HasMore, Page.Data.Count, Page.Data[Page.Data.Count - 1].Id)
  else
    Result := Step(Page.HasMore, 0, '');
end;

function TTrackberryPager.Advance(Page: TListFreeTimeTariffsResponse): Boolean;
begin
  // tariffs are paged by key, not id
  if (Page.Data <> nil) and (Page.Data.Count > 0) then
    Result := Step(Page.HasMore, Page.Data.Count, Page.Data[Page.Data.Count - 1].Key)
  else
    Result := Step(Page.HasMore, 0, '');
end;

function TTrackberryPager.Advance(Page: TListHeldEmailsResponse): Boolean;
begin
  if (Page.Data <> nil) and (Page.Data.Count > 0) then
    Result := Step(Page.HasMore, Page.Data.Count, Page.Data[Page.Data.Count - 1].Id)
  else
    Result := Step(Page.HasMore, 0, '');
end;

function TTrackberryPager.Advance(Page: TListProductsResponse): Boolean;
begin
  if (Page.Data <> nil) and (Page.Data.Count > 0) then
    Result := Step(Page.HasMore, Page.Data.Count, Page.Data[Page.Data.Count - 1].Id)
  else
    Result := Step(Page.HasMore, 0, '');
end;

function TTrackberryPager.Advance(Page: TListPurchaseOrdersResponse): Boolean;
begin
  if (Page.Data <> nil) and (Page.Data.Count > 0) then
    Result := Step(Page.HasMore, Page.Data.Count, Page.Data[Page.Data.Count - 1].Id)
  else
    Result := Step(Page.HasMore, 0, '');
end;

function TTrackberryPager.Advance(Page: TListExpectedShipmentsResponse): Boolean;
begin
  if (Page.Data <> nil) and (Page.Data.Count > 0) then
    Result := Step(Page.HasMore, Page.Data.Count, Page.Data[Page.Data.Count - 1].Id)
  else
    Result := Step(Page.HasMore, 0, '');
end;

function TTrackberryPager.Advance(Page: TListWebhookDeliveriesResponse): Boolean;
begin
  if (Page.Data <> nil) and (Page.Data.Count > 0) then
    Result := Step(Page.HasMore, Page.Data.Count, Page.Data[Page.Data.Count - 1].Id)
  else
    Result := Step(Page.HasMore, 0, '');
end;

end.
