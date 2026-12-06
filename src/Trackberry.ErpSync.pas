{$IFDEF FPC}{$MODE DELPHIUNICODE}{$H+}{$ENDIF}
unit Trackberry.ErpSync;

{ Helpers that keep Trackberry's articles (products) and customers (companies) in step with an
  ERP: one call looks the record up by its ERP key, creates it when it is missing, and sends only
  what differs when it is there. Run it as often as you like: a second run with the same data
  sends nothing.

  Every request goes through the TTrackberryClient you pass in, so retries, the automatic
  Idempotency-Key on writes, the Trackberry-Version header and the typed errors apply as
  everywhere else. Nothing here is generated; the generated units are untouched.

  Memory:
    - The client is not owned: keep it alive as long as the TTrackberryErpSync.
    - An input item (TErpProduct, TErpCompany) stays yours. A result keeps a reference to it
      (Item) and does not free it, so keep the item alive as long as you read Item.
    - A result owns its Product or Company and its Error: free the result and they go with it.
    - SyncProducts and SyncCompanies return a TObjectList that owns its results: free the list.
      A TTrackberryErpSync never frees anything you passed in.

  Inputs: every string is trimmed before it is compared or sent, and an empty or whitespace-only
  string stands for JSON null ("no value"). Where a field is documented as "leave as is" for
  null, an empty string leaves it alone.

  Send the forms the API stores, or a run reports esoUpdated although nothing changes:
  Produce as the English name in lower case (pear), OriginCountry as the ISO alpha-2 code (PE,
  not Peru; UK is stored as GB). The API compares PackFormat by weight ("6000 g" equals
  "6 kg") and folds legal-form spellings of an alias ("S.L." and "Sociedad Limitada").

  Hand-written. The dialect rules are those of the other hand-written units: no anonymous
  methods, inline variables or record methods. }

interface

uses
  {$IFDEF FPC}SysUtils, Generics.Collections{$ELSE}System.SysUtils, System.Generics.Collections{$ENDIF},
  Trackberry.Runtime.Json, Trackberry.Runtime.Client,
  Trackberry.Runtime.Types, Trackberry.Models, Trackberry.Api.Companies,
  Trackberry.Api.ProductsAndOrders, Trackberry.Client;

type
  { What a sync did with one record. esoFailed only appears in the lists SyncProducts and
    SyncCompanies return; SyncProduct and SyncCompany raise instead. }
  TErpSyncOutcome = (esoCreated, esoUpdated, esoUnchanged, esoFailed);

  { A yes/no/null value: the product's organic flag. eobNull is JSON null (either). }
  TErpOptionalBool = (eobNull, eobFalse, eobTrue);

  { What a company is to the organization. }
  TErpCompanyRole = (ercSupplier, ercForwarder, ercCustomer);

  { The input is not good enough to send, so nothing was sent (a product with neither a SKU nor
    both ERP numbers, one ERP number without the other, a missing SKU or name on a create, a
    blank ERP code). }
  ETrackberryValidationError = class(EArgumentException);

  { A lookup by ERP key found more than one record (or said has_more), so the sync does not
    guess which one is meant and writes nothing. Ids names the matches it saw (two or more, or
    one when the list also said has_more). }
  ETrackberryAmbiguousLookupError = class(Exception)
  public
    Ids: TArray<string>;
    constructor CreateAmbiguous(const What, Key: string; const AIds: TArray<string>);
  end;

  { The ERP code belongs to a company that does not have the role asked for (a supplier, a
    company with no roles, the organization's own company). The sync neither creates nor changes
    anything: give that company the role in Trackberry, or fix the code. CompanyId names it. }
  ETrackberryErpConflictError = class(Exception)
  public
    CompanyId: string;
    constructor CreateConflict(const ErpCode, ACompanyId, RoleName: string);
  end;

  { One ERP article to sync (a product). Create it, set the fields, free it yourself.
    ErpArticleNumber and ErpSubArticleNumber are strings and go together; with both the
    product is looked up by them (then by Sku when that finds nothing and a Sku is set), and
    they, with the five attributes below, are authoritative: an empty attribute means "any
    value" and clears the stored one. Without them the product is looked up by Sku and an empty
    attribute is left as is. When the numbers are given to a product that has none, or other
    ones, the five attributes and Organic are all sent, as the API requires.
    Send Produce as the English name in lower case (pear) and OriginCountry as the ISO alpha-2
    code (PE, not Peru): the API stores them that way, and a text written otherwise compares as
    different on every run, so every run would report esoUpdated. Produce, OriginCountry and
    the ERP numbers compare without regard to case; PackFormat is compared by weight by the API
    but as text here, so send the form the API returns. }
  TErpProduct = class
  public
    Sku: string;
    Description: string;
    Unit_: string;
    ErpArticleNumber: string;
    ErpSubArticleNumber: string;
    Produce: string;
    Variety: string;
    Calibre: string;
    PackFormat: string;
    OriginCountry: string;
    Organic: TErpOptionalBool;
    { True for an article the ERP no longer carries: an existing product is flagged
      discontinued, a missing one is not created. False reinstates a discontinued one. }
    Discontinued: Boolean;
    constructor Create;
  end;

  { One ERP customer to sync (a company). ErpCode is required; Name is required when the
    company has to be created. Aliases are other spellings of the name; they are only ever
    added, never removed, and a spelling the company has (compared without case, spaces or
    punctuation, and with legal forms folded by the API) is not added again. Country is a
    two-letter code (UK is stored as GB). Role defaults to ercCustomer; use ercSupplier for
    suppliers.
    A company Trackberry already knows from documents, but without this ERP code, is not found
    by the code, so the create fails with company_exists (the message names that company):
    set its ERP code once in Trackberry (or with Client.Companies.UpdateCompany) and later runs find it. }
  TErpCompany = class
  public
    ErpCode: string;
    Name: string;
    Country: string;
    Aliases: TArray<string>;
    Role: TErpCompanyRole;
    constructor Create;
  end;

  { What happened to one product. Owns Product and Error. }
  TErpProductSyncResult = class
  private
    FItem: TErpProduct;
    FKey: string;
  public
    Outcome: TErpSyncOutcome;
    { The product as the API has it after the sync (the looked-up one for esoUnchanged). When
      a write failed after the lookup found the product, the product as it was found. nil when
      no product exists or was found: a failure before that, or a discontinued article that was
      absent. Owned by the result. }
    Product: TProduct;
    { Why it failed (esoFailed only): an ETrackberryError or subclass, an
      ETrackberryValidationError, an ETrackberryAmbiguousLookupError or an
      ETrackberryErpConflictError. Owned by the result. }
    Error: Exception;
    constructor Create(AItem: TErpProduct);
    destructor Destroy; override;
    { The input item, so a caller can map a result back; not owned. }
    property Item: TErpProduct read FItem;
    { The item's key as text: the ERP numbers (article/sub-article) or the SKU. }
    property Key: string read FKey;
    { The API error code (for example product_exists) when Error is an ETrackberryError, else ''. }
    function ErrorCode: string;
  end;

  { What happened to one company. Owns Company and Error. }
  TErpCompanySyncResult = class
  private
    FItem: TErpCompany;
    FKey: string;
  public
    Outcome: TErpSyncOutcome;
    { The company after the sync. When a write failed, the company as it was after the last
      write that worked (or as found). Owned by the result. }
    Company: TCompany;
    { As in TErpProductSyncResult. Owned by the result. }
    Error: Exception;
    constructor Create(AItem: TErpCompany);
    destructor Destroy; override;
    property Item: TErpCompany read FItem;
    { The item's ERP code. }
    property Key: string read FKey;
    function ErrorCode: string;
  end;

  TErpProductSyncResults = TObjectList<TErpProductSyncResult>;
  TErpCompanySyncResults = TObjectList<TErpCompanySyncResult>;

  { Batch error policy (SyncProducts, SyncCompanies). Recorded on the item as esoFailed, and
    the run goes on: the client's typed errors about the item (400, 404, 409, 422 and the
    like: the 4xx errors other than 401, 403 and 429), ETrackberryValidationError,
    ETrackberryAmbiguousLookupError and ETrackberryErpConflictError. Raised, aborting the run
    (the results so far are freed): ETrackberryAuthenticationError (401),
    ETrackberryPermissionError (403), ETrackberryRateLimitError (429, left after the client's
    retries), a 5xx left after the retries, transport errors and timeouts left after the
    retries, JSON errors from a malformed answer, and programming errors (a nil item). Running again is safe: the helpers only send what differs. }
  TTrackberryErpSync = class
  private
    FClient: TTrackberryClient;
    function FindProduct(Item: TErpProduct; BySku: Boolean): TProduct;
    function FindCompany(Item: TErpCompany; WithRole: Boolean): TCompany;
    function LocateProduct(Item: TErpProduct): TProduct;
    function LocateCompany(Item: TErpCompany): TCompany;
    procedure SyncProductInto(Item: TErpProduct; Result: TErpProductSyncResult);
    procedure SyncCompanyInto(Item: TErpCompany; Result: TErpCompanySyncResult);
    procedure UpdateProductFrom(Item: TErpProduct; Found: TProduct; Result: TErpProductSyncResult);
    procedure UpdateCompanyFrom(Item: TErpCompany; Found: TCompany; Result: TErpCompanySyncResult);
    procedure AddAliases(Item: TErpCompany; Result: TErpCompanySyncResult);
  public
    { The client is not owned. }
    constructor Create(AClient: TTrackberryClient);

    { Brings one product in step with the item. The result is yours to free; its Outcome is
      esoCreated, esoUpdated or esoUnchanged. Anything that goes wrong is raised: an
      ETrackberryValidationError before any request, an ETrackberryAmbiguousLookupError when
      a lookup finds more than one product, or the client's ETrackberryError.
      The product is looked up by the ERP numbers when it has both, else by Sku; when the
      numbers find nothing and a Sku is set, by Sku before anything is created. When the create
      answers product_exists (a product exists under that SKU already), the Sku is looked up
      once more and the product found is synced. }
    function SyncProduct(Item: TErpProduct): TErpProductSyncResult;

    { SyncProduct for every item, in order, one after the other. Returns one result per item
      (free the list: it owns them). Errors follow the batch error policy above. The items stay
      yours. }
    function SyncProducts(const Items: array of TErpProduct): TErpProductSyncResults; overload;
    function SyncProducts(Items: TObjectList<TErpProduct>): TErpProductSyncResults; overload;

    { Brings one company in step with the item (Role defaults to customer): looks it up by Role
      and ErpCode (the code is unique in the organization and matches any of the company's
      codes), creates it with that role when missing, patches the name and the country when
      they differ (never the roles, never the ERP code: the lookup ignores case), then adds the
      aliases it does not have yet. When the role lookup finds nothing, the code is looked up
      once more without a role: a company found that way has another role, and the sync raises
      ETrackberryErpConflictError rather than create or change it. Raises like SyncProduct. When
      adding an alias fails after the company was written, the call raises and the result with
      the company is lost: use SyncCompanies to keep it. }
    function SyncCompany(Item: TErpCompany): TErpCompanySyncResult;

    { SyncCompany for every item, as SyncProducts. A result that failed on a write still
      carries the company. }
    function SyncCompanies(const Items: array of TErpCompany): TErpCompanySyncResults; overload;
    function SyncCompanies(Items: TObjectList<TErpCompany>): TErpCompanySyncResults; overload;
  end;

{ The alias form two spellings are compared in: lower case, with everything but letters and
  digits removed. Unicode aware without the RTL's string manager (on Free Pascal the Character
  unit has its own tables), so a name written with a capital or a small n with tilde compares
  equal. }
function NormalizeAlias(const S: string): string;

implementation

uses
  {$IFDEF FPC}Character{$ELSE}System.Character{$ENDIF};

const
  { Two is enough to tell one match from several. }
  LookupLimit = 2;

{ ---- exceptions and results ---- }

constructor ETrackberryAmbiguousLookupError.CreateAmbiguous(const What, Key: string;
  const AIds: TArray<string>);
begin
  inherited Create(ErrorText('More than one ' + What + ' matches ' + Key + ' (' +
    JoinValues(AIds, ', ') + '), so nothing was written.'));
  Ids := AIds;
end;

constructor ETrackberryErpConflictError.CreateConflict(const ErpCode, ACompanyId, RoleName: string);
begin
  inherited Create(ErrorText('The ERP code ' + ErpCode + ' belongs to company ' + ACompanyId +
    ', which is not a ' + RoleName + ', so nothing was written.'));
  CompanyId := ACompanyId;
end;

constructor TErpProduct.Create;
begin
  inherited Create;
  Organic := eobNull;
  Discontinued := False;
end;

constructor TErpCompany.Create;
begin
  inherited Create;
  Role := ercCustomer;
end;

function IsSpaceChar(C: Char): Boolean;
begin
  Result := (Ord(C) <= 32) or (Ord(C) = $A0) or ((Ord(C) >= $2000) and (Ord(C) <= $200A)) or
    (Ord(C) = $202F) or (Ord(C) = $205F) or (Ord(C) = $3000);
end;

{ Trims the text and collapses every run of whitespace (a no-break space included) to one
  space, as the API does with a SKU, a description, a unit and a company name. }
function Squish(const S: string): string;
var
  I, N: Integer;
  Pending: Boolean;
begin
  Result := '';
  SetLength(Result, Length(S));
  N := 0;
  Pending := False;
  for I := 1 to Length(S) do
    if IsSpaceChar(S[I]) then
      Pending := N > 0
    else
    begin
      if Pending then
      begin
        Inc(N);
        Result[N] := ' ';
        Pending := False;
      end;
      Inc(N);
      Result[N] := S[I];
    end;
  SetLength(Result, N);
end;

function ProductKey(Item: TErpProduct): string;
begin
  if (Squish(Item.ErpArticleNumber) <> '') or (Squish(Item.ErpSubArticleNumber) <> '') then
    Result := Squish(Item.ErpArticleNumber) + '/' + Squish(Item.ErpSubArticleNumber)
  else
    Result := Squish(Item.Sku);
end;

constructor TErpProductSyncResult.Create(AItem: TErpProduct);
begin
  inherited Create;
  FItem := AItem;
  if AItem <> nil then
    FKey := ProductKey(AItem);
  Outcome := esoUnchanged;
end;

destructor TErpProductSyncResult.Destroy;
begin
  Product.Free;
  Error.Free;
  inherited Destroy;
end;

function ErrorCodeOf(E: Exception): string;
begin
  if E is ETrackberryError then
    Result := ETrackberryError(E).Code
  else
    Result := '';
end;

function TErpProductSyncResult.ErrorCode: string;
begin
  Result := ErrorCodeOf(Error);
end;

constructor TErpCompanySyncResult.Create(AItem: TErpCompany);
begin
  inherited Create;
  FItem := AItem;
  if AItem <> nil then
    FKey := Squish(AItem.ErpCode);
  Outcome := esoUnchanged;
end;

destructor TErpCompanySyncResult.Destroy;
begin
  Company.Free;
  Error.Free;
  inherited Destroy;
end;

function TErpCompanySyncResult.ErrorCode: string;
begin
  Result := ErrorCodeOf(Error);
end;

{ ---- helpers ---- }

function Blank(const S: string): Boolean;
begin
  Result := Squish(S) = '';
end;

function CharLower(C: Char): Char;
begin
  Result := {$IFDEF FPC}TCharacter.ToLower(C){$ELSE}C.ToLower{$ENDIF};
end;

function CharIsLetterOrDigit(C: Char): Boolean;
begin
  Result := {$IFDEF FPC}TCharacter.IsLetterOrDigit(C){$ELSE}C.IsLetterOrDigit{$ENDIF};
end;

{ Lower case, character by character. SysUtils.LowerCase needs a widestring manager for
  anything beyond ASCII on Free Pascal (and raises without one); the Character unit does not. }
function FoldCase(const S: string): string;
var
  I: Integer;
begin
  Result := S;
  for I := 1 to Length(Result) do
    Result[I] := CharLower(Result[I]);
end;

function SameFolded(const A, B: string): Boolean;
begin
  Result := FoldCase(A) = FoldCase(B);
end;

{ A stored string that the API may have as null: null reads as ''. }
function Stored(const Value: string; IsNull: Boolean): string;
begin
  if IsNull then
    Result := ''
  else
    Result := Value;
end;

function NormalizeAlias(const S: string): string;
var
  I, N: Integer;
  C: Char;
begin
  Result := '';
  SetLength(Result, Length(S));
  N := 0;
  for I := 1 to Length(S) do
  begin
    C := S[I];
    // surrogates (letters beyond the BMP) are kept as they are, without case folding
    if CharIsLetterOrDigit(C) or ((Ord(C) >= $D800) and (Ord(C) <= $DFFF)) then
    begin
      Inc(N);
      Result[N] := CharLower(C);
    end;
  end;
  SetLength(Result, N);
end;

function IndexOfText(const List: TArray<string>; const Value: string): Integer;
var
  I: Integer;
begin
  Result := -1;
  for I := 0 to Length(List) - 1 do
    if List[I] = Value then
    begin
      Result := I;
      Exit;
    end;
end;

procedure AppendText(var List: TArray<string>; const Value: string);
begin
  SetLength(List, Length(List) + 1);
  List[Length(List) - 1] := Value;
end;

{ A copy of the item with every string trimmed. The caller frees it. }
function TrimmedProduct(Item: TErpProduct): TErpProduct;
begin
  Result := TErpProduct.Create;
  Result.Sku := Squish(Item.Sku);
  Result.Description := Squish(Item.Description);
  Result.Unit_ := Squish(Item.Unit_);
  Result.ErpArticleNumber := Squish(Item.ErpArticleNumber);
  Result.ErpSubArticleNumber := Squish(Item.ErpSubArticleNumber);
  Result.Produce := Squish(Item.Produce);
  Result.Variety := Squish(Item.Variety);
  Result.Calibre := Squish(Item.Calibre);
  Result.PackFormat := Squish(Item.PackFormat);
  Result.OriginCountry := Squish(Item.OriginCountry);
  Result.Organic := Item.Organic;
  Result.Discontinued := Item.Discontinued;
end;

{ A copy with every string trimmed and the blank aliases dropped. The caller frees it. }
function TrimmedCompany(Item: TErpCompany): TErpCompany;
var
  I: Integer;
begin
  Result := TErpCompany.Create;
  Result.ErpCode := Squish(Item.ErpCode);
  Result.Name := Squish(Item.Name);
  Result.Country := Squish(Item.Country);
  Result.Role := Item.Role;
  for I := 0 to Length(Item.Aliases) - 1 do
    if not Blank(Item.Aliases[I]) then
      AppendText(Result.Aliases, Squish(Item.Aliases[I]));
end;

function HasErpPair(Item: TErpProduct): Boolean;
begin
  Result := (not Blank(Item.ErpArticleNumber)) and (not Blank(Item.ErpSubArticleNumber));
end;

procedure ValidateProduct(Item: TErpProduct);
begin
  if Blank(Item.ErpArticleNumber) <> Blank(Item.ErpSubArticleNumber) then
    raise ETrackberryValidationError.Create(
      'A product needs both ErpArticleNumber and ErpSubArticleNumber, or neither.');
  if (not HasErpPair(Item)) and Blank(Item.Sku) then
    raise ETrackberryValidationError.Create(
      'A product needs the ERP article and sub-article numbers or a SKU.');
end;

function RoleText(Role: TErpCompanyRole): string;
begin
  case Role of
    ercSupplier: Result := 'supplier';
    ercForwarder: Result := 'forwarder';
  else
    Result := 'customer';
  end;
end;

function RoleFilter(Role: TErpCompanyRole): TListCompaniesRole;
begin
  case Role of
    ercSupplier: Result := lcrSupplier;
    ercForwarder: Result := lcrForwarder;
  else
    Result := lcrCustomer;
  end;
end;

{ Whether a batch records the exception on the item and goes on (see the batch error policy):
  the errors about the item. Authentication, permission and rate-limit errors, transport and
  JSON errors and programming errors are not, so they abort the run. }
function IsRecordable(E: Exception): Boolean;
begin
  if E is ETrackberryError then
    Result := (ETrackberryError(E).StatusCode >= 400) and (ETrackberryError(E).StatusCode < 500) and
      not ((E is ETrackberryAuthenticationError) or (E is ETrackberryPermissionError) or
      (E is ETrackberryRateLimitError))
  else
    Result := (E is ETrackberryValidationError) or (E is ETrackberryAmbiguousLookupError) or
      (E is ETrackberryErpConflictError);
end;

{ ---- client ---- }

constructor TTrackberryErpSync.Create(AClient: TTrackberryClient);
begin
  inherited Create;
  if AClient = nil then
    raise EArgumentException.Create('The client is nil.');
  FClient := AClient;
end;

{ The one product the item's key finds (the caller frees it), or nil when there is none: by
  the SKU, or else by the ERP numbers. Raises ETrackberryAmbiguousLookupError for more than
  one. No status filter: a discontinued product is found too. }
function TTrackberryErpSync.FindProduct(Item: TErpProduct; BySku: Boolean): TProduct;
var
  Params: TListProductsParams;
  Page: TListProductsResponse;
  Ids: TArray<string>;
  Count, I: Integer;
begin
  Result := nil;
  Params := TListProductsParams.Create;
  try
    if BySku then
      Params.Sku := Item.Sku
    else
    begin
      Params.ErpArticleNumber := Item.ErpArticleNumber;
      Params.ErpSubArticleNumber := Item.ErpSubArticleNumber;
    end;
    Params.Limit := LookupLimit;
    Page := FClient.ProductsAndOrders.ListProducts(Params);
  finally
    Params.Free;
  end;
  try
    Count := 0;
    if Page.Data <> nil then
      Count := Page.Data.Count;
    if (Count > 1) or Page.HasMore then
    begin
      Ids := nil;
      SetLength(Ids, Count);
      for I := 0 to Count - 1 do
        Ids[I] := Page.Data[I].Id;
      if BySku then
        raise ETrackberryAmbiguousLookupError.CreateAmbiguous('product', 'the SKU ' + Item.Sku, Ids)
      else
        raise ETrackberryAmbiguousLookupError.CreateAmbiguous('product',
          'the ERP numbers ' + ProductKey(Item), Ids);
    end;
    if Count = 1 then
    begin
      // take the one product out of the page, which would free it with the list
      Page.Data.OwnsObjects := False;
      Result := Page.Data[0];
    end;
  finally
    Page.Free;
  end;
end;

{ The lookup of a sync: the ERP numbers when the item has both, then the SKU when the numbers
  found nothing, else the SKU alone. }
function TTrackberryErpSync.LocateProduct(Item: TErpProduct): TProduct;
begin
  Result := nil;
  if HasErpPair(Item) then
    Result := FindProduct(Item, False);
  if (Result = nil) and (not Blank(Item.Sku)) then
    Result := FindProduct(Item, True);
end;

function TTrackberryErpSync.FindCompany(Item: TErpCompany; WithRole: Boolean): TCompany;
var
  Params: TListCompaniesParams;
  Page: TListCompaniesResponse;
  Ids: TArray<string>;
  Count, I: Integer;
begin
  Result := nil;
  Params := TListCompaniesParams.Create;
  try
    if WithRole then
      Params.Role := RoleFilter(Item.Role);
    Params.ErpCode := Item.ErpCode;
    Params.Limit := LookupLimit;
    Page := FClient.Companies.ListCompanies(Params);
  finally
    Params.Free;
  end;
  try
    Count := 0;
    if Page.Data <> nil then
      Count := Page.Data.Count;
    if (Count > 1) or Page.HasMore then
    begin
      Ids := nil;
      SetLength(Ids, Count);
      for I := 0 to Count - 1 do
        Ids[I] := Page.Data[I].Id;
      if WithRole then
        raise ETrackberryAmbiguousLookupError.CreateAmbiguous(RoleText(Item.Role),
          'the ERP code ' + Item.ErpCode, Ids)
      else
        raise ETrackberryAmbiguousLookupError.CreateAmbiguous('company',
          'the ERP code ' + Item.ErpCode, Ids);
    end;
    if Count = 1 then
    begin
      Page.Data.OwnsObjects := False;
      Result := Page.Data[0];
    end;
  finally
    Page.Free;
  end;
end;

{ The company of the item's role and code, or nil when there is none and the code is free.
  Raises ETrackberryErpConflictError when the code belongs to a company without the role. }
function TTrackberryErpSync.LocateCompany(Item: TErpCompany): TCompany;
var
  Other: TCompany;
  OtherId: string;
begin
  Result := FindCompany(Item, True);
  if Result <> nil then
    Exit;
  Other := FindCompany(Item, False);
  if Other = nil then
    Exit;
  OtherId := Other.Id;
  Other.Free;
  raise ETrackberryErpConflictError.CreateConflict(Item.ErpCode, OtherId, RoleText(Item.Role));
end;

{ ---- products ---- }

function OrganicOf(Product: TProduct): TErpOptionalBool;
begin
  if (not Product.HasOrganic) or Product.OrganicIsNull then
    Result := eobNull
  else if Product.Organic then
    Result := eobTrue
  else
    Result := eobFalse;
end;

{ The body of a create: the five attributes and organic are all sent when the item carries ERP
  numbers (null included, the API requires them); otherwise only the ones that have a value. }
function BuildCreateProduct(Item: TErpProduct): TCreateProductRequest;
var
  Pair: Boolean;
begin
  Pair := HasErpPair(Item);
  Result := TCreateProductRequest.Create;
  try
    Result.Sku := Item.Sku;
    if Item.Description <> '' then
      Result.Description := Item.Description;
    if Item.Unit_ <> '' then
      Result.Unit_ := Item.Unit_;
    if Pair then
    begin
      Result.ErpArticleNumber := TJsonNode.NewString(Item.ErpArticleNumber);
      Result.ErpSubArticleNumber := TJsonNode.NewString(Item.ErpSubArticleNumber);
    end;
    if Pair or (Item.Produce <> '') then
    begin
      if Item.Produce = '' then
        Result.ProduceIsNull := True
      else
        Result.Produce := Item.Produce;
    end;
    if Pair or (Item.Variety <> '') then
    begin
      if Item.Variety = '' then
        Result.VarietyIsNull := True
      else
        Result.Variety := Item.Variety;
    end;
    if Pair or (Item.Calibre <> '') then
    begin
      if Item.Calibre = '' then
        Result.CalibreIsNull := True
      else
        Result.Calibre := Item.Calibre;
    end;
    if Pair or (Item.PackFormat <> '') then
    begin
      if Item.PackFormat = '' then
        Result.PackFormatIsNull := True
      else
        Result.PackFormat := Item.PackFormat;
    end;
    if Pair or (Item.OriginCountry <> '') then
    begin
      if Item.OriginCountry = '' then
        Result.OriginCountryIsNull := True
      else
        Result.OriginCountry := Item.OriginCountry;
    end;
    if Pair or (Item.Organic <> eobNull) then
    begin
      if Item.Organic = eobNull then
        Result.OrganicIsNull := True
      else
        Result.Organic := Item.Organic = eobTrue;
    end;
  except
    Result.Free;
    raise;
  end;
end;

{ Whether an attribute goes into a patch: with ERP numbers it is authoritative (sent when it
  differs, and always when the numbers themselves are sent, as the API wants all of them
  then); without, only a value that differs is sent and an empty one leaves it alone. }
function SendAttribute(Pair, NumbersSent, Empty, Differs: Boolean): Boolean;
begin
  if Pair then
    Result := NumbersSent or Differs
  else
    Result := (not Empty) and Differs;
end;

{ The body of a patch holding only what differs, or nil when nothing does. }
function BuildProductPatch(Item: TErpProduct; Found: TProduct): TUpdateProductRequest;
var
  Pair, Dirty, WasDiscontinued, NumbersSent: Boolean;
  Have: TErpOptionalBool;
begin
  Pair := HasErpPair(Item);
  Dirty := False;
  NumbersSent := False;
  Result := TUpdateProductRequest.Create;
  try
    // sku, description, unit: empty leaves as is, otherwise exact
    if (Item.Sku <> '') and (Item.Sku <> Found.Sku) then
    begin
      Result.Sku := Item.Sku;
      Dirty := True;
    end;
    if (Item.Description <> '') and
      (Item.Description <> Stored(Found.Description, Found.DescriptionIsNull)) then
    begin
      Result.Description := Item.Description;
      Dirty := True;
    end;
    if (Item.Unit_ <> '') and (Item.Unit_ <> Stored(Found.Unit_, Found.Unit_IsNull)) then
    begin
      Result.Unit_ := Item.Unit_;
      Dirty := True;
    end;

    if Pair then
    begin
      // the API wants the two numbers together; case aside they are the same number
      if (not SameFolded(Item.ErpArticleNumber,
          Stored(Found.ErpArticleNumber, Found.ErpArticleNumberIsNull))) or
        (not SameFolded(Item.ErpSubArticleNumber,
          Stored(Found.ErpSubArticleNumber, Found.ErpSubArticleNumberIsNull))) then
      begin
        Result.ErpArticleNumber := TJsonNode.NewString(Item.ErpArticleNumber);
        Result.ErpSubArticleNumber := TJsonNode.NewString(Item.ErpSubArticleNumber);
        NumbersSent := True;
        Dirty := True;
      end;
    end;

    if SendAttribute(Pair, NumbersSent, Item.Produce = '',
      not SameFolded(Item.Produce, Stored(Found.Produce, Found.ProduceIsNull))) then
    begin
      if Item.Produce = '' then
        Result.ProduceIsNull := True
      else
        Result.Produce := Item.Produce;
      Dirty := True;
    end;
    if SendAttribute(Pair, NumbersSent, Item.Variety = '',
      Item.Variety <> Stored(Found.Variety, Found.VarietyIsNull)) then
    begin
      if Item.Variety = '' then
        Result.VarietyIsNull := True
      else
        Result.Variety := Item.Variety;
      Dirty := True;
    end;
    if SendAttribute(Pair, NumbersSent, Item.Calibre = '',
      Item.Calibre <> Stored(Found.Calibre, Found.CalibreIsNull)) then
    begin
      if Item.Calibre = '' then
        Result.CalibreIsNull := True
      else
        Result.Calibre := Item.Calibre;
      Dirty := True;
    end;
    if SendAttribute(Pair, NumbersSent, Item.PackFormat = '',
      Item.PackFormat <> Stored(Found.PackFormat, Found.PackFormatIsNull)) then
    begin
      if Item.PackFormat = '' then
        Result.PackFormatIsNull := True
      else
        Result.PackFormat := Item.PackFormat;
      Dirty := True;
    end;
    if SendAttribute(Pair, NumbersSent, Item.OriginCountry = '',
      not SameFolded(Item.OriginCountry, Stored(Found.OriginCountry, Found.OriginCountryIsNull))) then
    begin
      if Item.OriginCountry = '' then
        Result.OriginCountryIsNull := True
      else
        Result.OriginCountry := Item.OriginCountry;
      Dirty := True;
    end;
    Have := OrganicOf(Found);
    if SendAttribute(Pair, NumbersSent, Item.Organic = eobNull, Item.Organic <> Have) then
    begin
      if Item.Organic = eobNull then
        Result.OrganicIsNull := True
      else
        Result.Organic := Item.Organic = eobTrue;
      Dirty := True;
    end;

    WasDiscontinued := Found.HasDiscontinuedAt and (not Found.DiscontinuedAtIsNull);
    if Item.Discontinued and (not WasDiscontinued) then
    begin
      Result.Discontinued := True;
      Dirty := True;
    end
    else if (not Item.Discontinued) and WasDiscontinued then
    begin
      Result.Discontinued := False;
      Dirty := True;
    end;

    if not Dirty then
      FreeAndNil(Result);
  except
    Result.Free;
    raise;
  end;
end;

{ The "present" path: Found is owned by Result from here on, and stays there when the patch
  fails. }
procedure TTrackberryErpSync.UpdateProductFrom(Item: TErpProduct; Found: TProduct;
  Result: TErpProductSyncResult);
var
  Patch: TUpdateProductRequest;
  Updated: TProduct;
begin
  Result.Product := Found;
  Patch := BuildProductPatch(Item, Found);
  if Patch = nil then
  begin
    Result.Outcome := esoUnchanged;
    Exit;
  end;
  try
    Updated := FClient.ProductsAndOrders.UpdateProduct(Found.Id, Patch);
  finally
    Patch.Free;
  end;
  Result.Product := Updated;
  Found.Free;
  Result.Outcome := esoUpdated;
end;

procedure TTrackberryErpSync.SyncProductInto(Item: TErpProduct; Result: TErpProductSyncResult);
var
  Work: TErpProduct;
  Found: TProduct;
  Body: TCreateProductRequest;
  Original: Exception;
begin
  if Item = nil then
    raise EArgumentException.Create('The product item is nil.');
  Work := TrimmedProduct(Item);
  try
    ValidateProduct(Work);
    Found := LocateProduct(Work);
    if Found = nil then
    begin
      if Work.Discontinued then
      begin
        // nothing to retire, and a create has no discontinued field
        Result.Outcome := esoUnchanged;
        Exit;
      end;
      if Work.Sku = '' then
        raise ETrackberryValidationError.Create('A SKU is required to create a product.');
      Body := BuildCreateProduct(Work);
      Original := nil;
      try
        try
          Result.Product := FClient.ProductsAndOrders.CreateProduct(Body);
        except
          on E: ETrackberryError do
          begin
            if E.Code <> 'product_exists' then
              raise;
            // a product exists under this SKU: keep the error, look it up, and only fall
            // back on the error when that does not settle it
            Original := Exception(AcquireExceptionObject);
          end;
        end;
      finally
        Body.Free;
      end;
      if Original = nil then
      begin
        Result.Outcome := esoCreated;
        Exit;
      end;
      try
        try
          Found := FindProduct(Work, True);
        except
          on E: Exception do
          begin
            // what a batch would record about the item leaves the original error in charge;
            // an authentication, rate-limit, server or transport error is raised as it is
            if not IsRecordable(E) then
              raise;
            Found := nil;
          end;
        end;
      except
        Original.Free;
        raise;
      end;
      if Found = nil then
        raise Original;
      Original.Free;
    end;
    UpdateProductFrom(Work, Found, Result);
  finally
    Work.Free;
  end;
end;

function TTrackberryErpSync.SyncProduct(Item: TErpProduct): TErpProductSyncResult;
begin
  Result := TErpProductSyncResult.Create(Item);
  try
    SyncProductInto(Item, Result);
  except
    Result.Free;
    raise;
  end;
end;

function TTrackberryErpSync.SyncProducts(const Items: array of TErpProduct): TErpProductSyncResults;
var
  I: Integer;
  One: TErpProductSyncResult;
begin
  Result := TErpProductSyncResults.Create(True);
  try
    for I := 0 to Length(Items) - 1 do
    begin
      One := TErpProductSyncResult.Create(Items[I]);
      Result.Add(One);
      try
        SyncProductInto(Items[I], One);
      except
        on E: Exception do
        begin
          if not IsRecordable(E) then
            raise;
          One.Outcome := esoFailed;
          One.Error := Exception(AcquireExceptionObject);
        end;
      end;
    end;
  except
    Result.Free;
    raise;
  end;
end;

function TTrackberryErpSync.SyncProducts(Items: TObjectList<TErpProduct>): TErpProductSyncResults;
var
  Plain: array of TErpProduct;
  I: Integer;
begin
  Plain := nil;
  SetLength(Plain, Items.Count);
  for I := 0 to Items.Count - 1 do
    Plain[I] := Items[I];
  Result := SyncProducts(Plain);
end;

{ ---- companies ---- }

{ The "present" path: Found is owned by Result from here on, and stays there when the patch
  fails. The ERP code is never patched: the lookup ignores case and the API keeps the stored
  spelling. }
procedure TTrackberryErpSync.UpdateCompanyFrom(Item: TErpCompany; Found: TCompany;
  Result: TErpCompanySyncResult);
var
  Patch: TUpdateCompanyRequest;
  Updated: TCompany;
  Dirty: Boolean;
begin
  Result.Company := Found;
  Dirty := False;
  Patch := TUpdateCompanyRequest.Create;
  try
    if (Item.Name <> '') and (Item.Name <> Found.Name) then
    begin
      Patch.Name := Item.Name;
      Dirty := True;
    end;
    if (Item.Country <> '') and
      (not SameFolded(Item.Country, Stored(Found.Country, Found.CountryIsNull))) then
    begin
      Patch.Country := Item.Country;
      Dirty := True;
    end;
    if Dirty then
    begin
      Updated := FClient.Companies.UpdateCompany(Found.Id, Patch);
      Result.Company := Updated;
      Found.Free;
      Result.Outcome := esoUpdated;
    end
    else
      Result.Outcome := esoUnchanged;
  finally
    Patch.Free;
  end;
end;

{ Adds the aliases the company does not have, comparing in the normalized form. Each add
  replaces Result.Company with the company the API returns, and counts as a change only when
  the company's aliases grew (the API folds legal-form spellings and answers 200 unchanged). }
procedure TTrackberryErpSync.AddAliases(Item: TErpCompany; Result: TErpCompanySyncResult);
var
  Known: TArray<string>;
  Body: TAddCompanyAliasRequest;
  Updated: TCompany;
  I, Before: Integer;
  Wanted: string;
begin
  Known := nil;
  AppendText(Known, NormalizeAlias(Result.Company.Name));
  for I := 0 to Length(Result.Company.Aliases) - 1 do
    AppendText(Known, NormalizeAlias(Result.Company.Aliases[I]));
  for I := 0 to Length(Item.Aliases) - 1 do
  begin
    Wanted := NormalizeAlias(Item.Aliases[I]);
    if (Wanted = '') or (IndexOfText(Known, Wanted) >= 0) then
      Continue;
    Before := Length(Result.Company.Aliases);
    Body := TAddCompanyAliasRequest.Create;
    try
      Body.Name := Item.Aliases[I];
      Updated := FClient.Companies.AddCompanyAlias(Result.Company.Id, Body);
    finally
      Body.Free;
    end;
    Result.Company.Free;
    Result.Company := Updated;
    AppendText(Known, Wanted);
    if (Length(Updated.Aliases) > Before) and (Result.Outcome = esoUnchanged) then
      Result.Outcome := esoUpdated;
  end;
end;

procedure TTrackberryErpSync.SyncCompanyInto(Item: TErpCompany; Result: TErpCompanySyncResult);
var
  Work: TErpCompany;
  Found: TCompany;
  Body: TCreateCompanyRequest;
  Roles: TArray<string>;
  Original: Exception;
  Made: Boolean;
begin
  if Item = nil then
    raise EArgumentException.Create('The company item is nil.');
  Work := TrimmedCompany(Item);
  try
    if Work.ErpCode = '' then
      raise ETrackberryValidationError.Create('A company needs an ErpCode.');
    Found := LocateCompany(Work);
    Made := False;
    if Found = nil then
    begin
      if Work.Name = '' then
        raise ETrackberryValidationError.Create('A name is required to create a company.');
      Body := TCreateCompanyRequest.Create;
      Original := nil;
      try
        Body.Name := Work.Name;
        Roles := nil;
        SetLength(Roles, 1);
        Roles[0] := RoleText(Work.Role);
        Body.Roles := Roles;
        Body.ErpCode := Work.ErpCode;
        if Work.Country <> '' then
          Body.Country := Work.Country;
        try
          Result.Company := FClient.Companies.CreateCompany(Body);
        except
          on E: ETrackberryError do
          begin
            if E.Code <> 'company_exists' then
              raise;
            // the name or an alias belongs to a company without this ERP code: keep the
            // error, look once more, and fall back on it when that does not settle it
            Original := Exception(AcquireExceptionObject);
          end;
        end;
      finally
        Body.Free;
      end;
      if Original = nil then
      begin
        Made := True;
        Result.Outcome := esoCreated;
      end
      else
      begin
        try
          try
            Found := LocateCompany(Work);
          except
            on E: Exception do
            begin
              // as for products; a conflict is raised too, it says more than company_exists
              if (not IsRecordable(E)) or (E is ETrackberryErpConflictError) then
                raise;
              Found := nil;
            end;
          end;
        except
          Original.Free;
          raise;
        end;
        if Found = nil then
          raise Original;
        Original.Free;
      end;
    end;
    if not Made then
      UpdateCompanyFrom(Work, Found, Result);
    AddAliases(Work, Result);
  finally
    Work.Free;
  end;
end;

function TTrackberryErpSync.SyncCompany(Item: TErpCompany): TErpCompanySyncResult;
begin
  Result := TErpCompanySyncResult.Create(Item);
  try
    SyncCompanyInto(Item, Result);
  except
    Result.Free;
    raise;
  end;
end;

function TTrackberryErpSync.SyncCompanies(const Items: array of TErpCompany): TErpCompanySyncResults;
var
  I: Integer;
  One: TErpCompanySyncResult;
begin
  Result := TErpCompanySyncResults.Create(True);
  try
    for I := 0 to Length(Items) - 1 do
    begin
      One := TErpCompanySyncResult.Create(Items[I]);
      Result.Add(One);
      try
        SyncCompanyInto(Items[I], One);
      except
        on E: Exception do
        begin
          if not IsRecordable(E) then
            raise;
          One.Outcome := esoFailed;
          One.Error := Exception(AcquireExceptionObject);
        end;
      end;
    end;
  except
    Result.Free;
    raise;
  end;
end;

function TTrackberryErpSync.SyncCompanies(Items: TObjectList<TErpCompany>): TErpCompanySyncResults;
var
  Plain: array of TErpCompany;
  I: Integer;
begin
  Plain := nil;
  SetLength(Plain, Items.Count);
  for I := 0 to Items.Count - 1 do
    Plain[I] := Items[I];
  Result := SyncCompanies(Plain);
end;

end.
