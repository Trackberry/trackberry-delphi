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

  Strings stand for JSON null in the input items: '' means "no value". Where a field is
  documented as "leave as is" for null, an empty string leaves it alone.

  Hand-written. The dialect rules are those of the other hand-written units: no anonymous
  methods, inline variables or record methods. }

interface

uses
  {$IFDEF FPC}SysUtils, Generics.Collections{$ELSE}System.SysUtils, System.Generics.Collections{$ENDIF},
  Trackberry.Runtime.Json, Trackberry.Runtime.Http, Trackberry.Runtime.Client,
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
    guess which one is meant and writes nothing. Ids names the matches (at least two; a list
    that said has_more may have more than it names). }
  ETrackberryAmbiguousLookupError = class(Exception)
  public
    Ids: TArray<string>;
    constructor CreateAmbiguous(const What, Key: string; const AIds: TArray<string>);
  end;

  { One ERP article to sync (a product). Create it, set the fields, free it yourself.
    ErpArticleNumber and ErpSubArticleNumber are strings and go together; with both the
    product is looked up by them and they, with the five attributes below, are authoritative:
    an empty attribute means "any value" and clears the stored one. Without them the product is
    looked up by Sku and an empty attribute is left as is.
    Send Produce as the English name in lower case (pear) and OriginCountry as the ISO alpha-2
    code (PE, not Peru): the API stores them that way, and a text written otherwise compares as
    different on every run, so every run would report esoUpdated. }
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
    added, never removed. Role defaults to ercCustomer; use ercSupplier for suppliers. }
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
    { The product as the API has it after the sync (the looked-up one for esoUnchanged). nil
      when nothing exists: a failure before a product was found, or a discontinued article
      that was absent. Owned by the result. }
    Product: TProduct;
    { Why it failed (esoFailed only): an ETrackberryError or subclass, an
      ETrackberryValidationError, an ETrackberryAmbiguousLookupError or an
      EHttpTransportError. Owned by the result. }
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
    { The company after the sync. For a failed alias it is the company as it was after the last
      write that worked (created or updated). Owned by the result. }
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

  TTrackberryErpSync = class
  private
    FClient: TTrackberryClient;
    function FindProduct(Item: TErpProduct): TProduct;
    function FindCompany(Item: TErpCompany): TCompany;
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
      the lookup finds more than one product, or the client's ETrackberryError. }
    function SyncProduct(Item: TErpProduct): TErpProductSyncResult;

    { SyncProduct for every item, in order, one after the other. Returns one result per item
      (free the list: it owns them). A validation error, an ambiguous lookup, an API error or a
      transport failure on one item makes that result esoFailed (see Error) and the run goes on
      with the next. Other exceptions (a programming error) abort the run and are raised, with
      the results so far freed. The items stay yours. }
    function SyncProducts(const Items: array of TErpProduct): TErpProductSyncResults; overload;
    function SyncProducts(Items: TObjectList<TErpProduct>): TErpProductSyncResults; overload;

    { Brings one company in step with the item (Role defaults to customer): looks it up by Role
      and ErpCode, creates it with that role when missing, patches the name, the country and the
      case of the ERP code when they differ (never the roles), then adds the aliases it does not
      have yet. Raises like SyncProduct. When adding an alias fails after the company was
      written, the call raises and the result with the company is lost: use SyncCompanies to
      keep it. }
    function SyncCompany(Item: TErpCompany): TErpCompanySyncResult;

    { SyncCompany for every item, as SyncProducts. A result that failed on an alias still
      carries the company. }
    function SyncCompanies(const Items: array of TErpCompany): TErpCompanySyncResults; overload;
    function SyncCompanies(Items: TObjectList<TErpCompany>): TErpCompanySyncResults; overload;
  end;

{ The alias form two spellings are compared in: lower case, with everything but letters and
  digits removed (ASCII punctuation and spaces; characters beyond ASCII are kept). }
function NormalizeAlias(const S: string): string;

implementation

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

function ProductKey(Item: TErpProduct): string;
begin
  if (Trim(Item.ErpArticleNumber) <> '') or (Trim(Item.ErpSubArticleNumber) <> '') then
    Result := Item.ErpArticleNumber + '/' + Item.ErpSubArticleNumber
  else
    Result := Item.Sku;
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
    FKey := AItem.ErpCode;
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
  Result := Trim(S) = '';
end;

function SameLower(const A, B: string): Boolean;
begin
  Result := LowerCase(A) = LowerCase(B);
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
  Lower: string;
  I, N: Integer;
  C: Char;
begin
  Lower := LowerCase(S);
  Result := '';
  SetLength(Result, Length(Lower));
  N := 0;
  for I := 1 to Length(Lower) do
  begin
    C := Lower[I];
    if ((C >= 'a') and (C <= 'z')) or ((C >= '0') and (C <= '9')) or (Ord(C) >= 128) then
    begin
      Inc(N);
      Result[N] := C;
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

function HasErpPair(Item: TErpProduct): Boolean;
begin
  Result := (not Blank(Item.ErpArticleNumber)) and (not Blank(Item.ErpSubArticleNumber));
end;

procedure ValidateProduct(Item: TErpProduct);
begin
  if Item = nil then
    raise ETrackberryValidationError.Create('The product item is nil.');
  if Blank(Item.ErpArticleNumber) <> Blank(Item.ErpSubArticleNumber) then
    raise ETrackberryValidationError.Create(
      'A product needs both ErpArticleNumber and ErpSubArticleNumber, or neither.');
  if (not HasErpPair(Item)) and Blank(Item.Sku) then
    raise ETrackberryValidationError.Create(
      'A product needs the ERP article and sub-article numbers or a SKU.');
end;

procedure ValidateCompany(Item: TErpCompany);
begin
  if Item = nil then
    raise ETrackberryValidationError.Create('The company item is nil.');
  if Blank(Item.ErpCode) then
    raise ETrackberryValidationError.Create('A company needs an ErpCode.');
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

{ Whether the exception is one a batch records on the item and goes on from. }
function IsRecordable(E: Exception): Boolean;
begin
  Result := (E is EApiError) or (E is ETrackberryValidationError) or
    (E is ETrackberryAmbiguousLookupError) or (E is EHttpTransportError);
end;

{ ---- client ---- }

constructor TTrackberryErpSync.Create(AClient: TTrackberryClient);
begin
  inherited Create;
  if AClient = nil then
    raise EArgumentException.Create('The client is nil.');
  FClient := AClient;
end;

{ The one product the item's key finds (the caller frees it), or nil when there is none.
  Raises ETrackberryAmbiguousLookupError for more than one. No status filter: a discontinued
  product is found too. }
function TTrackberryErpSync.FindProduct(Item: TErpProduct): TProduct;
var
  Params: TListProductsParams;
  Page: TListProductsResponse;
  Ids: TArray<string>;
  Count, I: Integer;
begin
  Result := nil;
  Params := TListProductsParams.Create;
  try
    if HasErpPair(Item) then
    begin
      Params.ErpArticleNumber := Item.ErpArticleNumber;
      Params.ErpSubArticleNumber := Item.ErpSubArticleNumber;
    end
    else
      Params.Sku := Item.Sku;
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
      raise ETrackberryAmbiguousLookupError.CreateAmbiguous('product', ProductKey(Item), Ids);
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

function TTrackberryErpSync.FindCompany(Item: TErpCompany): TCompany;
var
  Params: TListCompaniesParams;
  Page: TListCompaniesResponse;
  Ids: TArray<string>;
  Count, I: Integer;
begin
  Result := nil;
  Params := TListCompaniesParams.Create;
  try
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
      raise ETrackberryAmbiguousLookupError.CreateAmbiguous(RoleText(Item.Role), Item.ErpCode, Ids);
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
      if Item.Produce = '' then Result.ProduceIsNull := True else Result.Produce := Item.Produce;
    if Pair or (Item.Variety <> '') then
      if Item.Variety = '' then Result.VarietyIsNull := True else Result.Variety := Item.Variety;
    if Pair or (Item.Calibre <> '') then
      if Item.Calibre = '' then Result.CalibreIsNull := True else Result.Calibre := Item.Calibre;
    if Pair or (Item.PackFormat <> '') then
      if Item.PackFormat = '' then Result.PackFormatIsNull := True else Result.PackFormat := Item.PackFormat;
    if Pair or (Item.OriginCountry <> '') then
      if Item.OriginCountry = '' then
        Result.OriginCountryIsNull := True
      else
        Result.OriginCountry := Item.OriginCountry;
    if Pair or (Item.Organic <> eobNull) then
      if Item.Organic = eobNull then
        Result.OrganicIsNull := True
      else
        Result.Organic := Item.Organic = eobTrue;
  except
    Result.Free;
    raise;
  end;
end;

{ The body of a patch holding only what differs, or nil when nothing does. }
function BuildProductPatch(Item: TErpProduct; Found: TProduct): TUpdateProductRequest;
var
  Pair, Dirty, WasDiscontinued: Boolean;
  Have: TErpOptionalBool;
begin
  Pair := HasErpPair(Item);
  Dirty := False;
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
      if (not SameLower(Item.ErpArticleNumber,
          Stored(Found.ErpArticleNumber, Found.ErpArticleNumberIsNull))) or
        (not SameLower(Item.ErpSubArticleNumber,
          Stored(Found.ErpSubArticleNumber, Found.ErpSubArticleNumberIsNull))) then
      begin
        Result.ErpArticleNumber := TJsonNode.NewString(Item.ErpArticleNumber);
        Result.ErpSubArticleNumber := TJsonNode.NewString(Item.ErpSubArticleNumber);
        Dirty := True;
      end;
    end;

    // the attributes: authoritative with ERP numbers (empty clears), else empty leaves as is
    if (Pair or (Item.Produce <> '')) and
      (not SameLower(Item.Produce, Stored(Found.Produce, Found.ProduceIsNull))) then
    begin
      if Item.Produce = '' then Result.ProduceIsNull := True else Result.Produce := Item.Produce;
      Dirty := True;
    end;
    if (Pair or (Item.Variety <> '')) and
      (Item.Variety <> Stored(Found.Variety, Found.VarietyIsNull)) then
    begin
      if Item.Variety = '' then Result.VarietyIsNull := True else Result.Variety := Item.Variety;
      Dirty := True;
    end;
    if (Pair or (Item.Calibre <> '')) and
      (Item.Calibre <> Stored(Found.Calibre, Found.CalibreIsNull)) then
    begin
      if Item.Calibre = '' then Result.CalibreIsNull := True else Result.Calibre := Item.Calibre;
      Dirty := True;
    end;
    if (Pair or (Item.PackFormat <> '')) and
      (Item.PackFormat <> Stored(Found.PackFormat, Found.PackFormatIsNull)) then
    begin
      if Item.PackFormat = '' then
        Result.PackFormatIsNull := True
      else
        Result.PackFormat := Item.PackFormat;
      Dirty := True;
    end;
    if (Pair or (Item.OriginCountry <> '')) and
      (not SameLower(Item.OriginCountry, Stored(Found.OriginCountry, Found.OriginCountryIsNull))) then
    begin
      if Item.OriginCountry = '' then
        Result.OriginCountryIsNull := True
      else
        Result.OriginCountry := Item.OriginCountry;
      Dirty := True;
    end;
    Have := OrganicOf(Found);
    if (Pair or (Item.Organic <> eobNull)) and (Item.Organic <> Have) then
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

{ The "present" path: Found is owned by Result from here on. }
procedure TTrackberryErpSync.UpdateProductFrom(Item: TErpProduct; Found: TProduct;
  Result: TErpProductSyncResult);
var
  Patch: TUpdateProductRequest;
begin
  Result.Product := Found;
  Patch := BuildProductPatch(Item, Found);
  if Patch = nil then
  begin
    Result.Outcome := esoUnchanged;
    Exit;
  end;
  try
    Result.Product := FClient.ProductsAndOrders.UpdateProduct(Found.Id, Patch);
  finally
    Patch.Free;
  end;
  Found.Free;
  Result.Outcome := esoUpdated;
end;

procedure TTrackberryErpSync.SyncProductInto(Item: TErpProduct; Result: TErpProductSyncResult);
var
  Found: TProduct;
  Body: TCreateProductRequest;
  Original: Exception;
begin
  ValidateProduct(Item);
  Found := FindProduct(Item);
  if Found = nil then
  begin
    if Item.Discontinued then
    begin
      // nothing to retire, and a create has no discontinued field
      Result.Outcome := esoUnchanged;
      Exit;
    end;
    if Blank(Item.Sku) then
      raise ETrackberryValidationError.Create('A SKU is required to create a product.');
    Body := BuildCreateProduct(Item);
    Original := nil;
    try
      try
        Result.Product := FClient.ProductsAndOrders.CreateProduct(Body);
      except
        on E: ETrackberryError do
        begin
          if E.Code <> 'product_exists' then
            raise;
          // a retried POST whose first try landed, or a product made meanwhile: keep the
          // error, look once more, and only fall back on it when that does not settle it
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
        Found := FindProduct(Item);
      except
        on ETrackberryError do
          Found := nil;
        on ETrackberryAmbiguousLookupError do
          Found := nil;
      end;
    except
      Original.Free;
      raise;
    end;
    if Found = nil then
      raise Original;
    Original.Free;
  end;
  UpdateProductFrom(Item, Found, Result);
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

{ The "present" path: Found is owned by Result from here on. }
procedure TTrackberryErpSync.UpdateCompanyFrom(Item: TErpCompany; Found: TCompany;
  Result: TErpCompanySyncResult);
var
  Patch: TUpdateCompanyRequest;
  Dirty: Boolean;
begin
  Result.Company := Found;
  Dirty := False;
  Patch := TUpdateCompanyRequest.Create;
  try
    if (not Blank(Item.Name)) and (Item.Name <> Found.Name) then
    begin
      Patch.Name := Item.Name;
      Dirty := True;
    end;
    if (not Blank(Item.Country)) and
      (not SameLower(Item.Country, Stored(Found.Country, Found.CountryIsNull))) then
    begin
      Patch.Country := Item.Country;
      Dirty := True;
    end;
    // the lookup ignores case, so the stored code may differ in case only; a company found by
    // another of its codes keeps its default code
    if (Item.ErpCode <> Stored(Found.ErpCode, Found.ErpCodeIsNull)) and
      SameLower(Item.ErpCode, Stored(Found.ErpCode, Found.ErpCodeIsNull)) then
    begin
      Patch.ErpCode := Item.ErpCode;
      Dirty := True;
    end;
    if Dirty then
    begin
      Result.Company := FClient.Companies.UpdateCompany(Found.Id, Patch);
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
  replaces Result.Company with the company the API returns. }
procedure TTrackberryErpSync.AddAliases(Item: TErpCompany; Result: TErpCompanySyncResult);
var
  Known: TArray<string>;
  Body: TAddCompanyAliasRequest;
  Updated: TCompany;
  I: Integer;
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
    if Result.Outcome = esoUnchanged then
      Result.Outcome := esoUpdated;
  end;
end;

procedure TTrackberryErpSync.SyncCompanyInto(Item: TErpCompany; Result: TErpCompanySyncResult);
var
  Found: TCompany;
  Body: TCreateCompanyRequest;
  Roles: TArray<string>;
  Original: Exception;
  Made: Boolean;
begin
  ValidateCompany(Item);
  Found := FindCompany(Item);
  Made := False;
  if Found = nil then
  begin
    if Blank(Item.Name) then
      raise ETrackberryValidationError.Create('A name is required to create a company.');
    Body := TCreateCompanyRequest.Create;
    Original := nil;
    try
      Body.Name := Item.Name;
      Roles := nil;
      SetLength(Roles, 1);
      Roles[0] := RoleText(Item.Role);
      Body.Roles := Roles;
      Body.ErpCode := Item.ErpCode;
      if not Blank(Item.Country) then
        Body.Country := Item.Country;
      try
        Result.Company := FClient.Companies.CreateCompany(Body);
      except
        on E: ETrackberryError do
        begin
          if E.Code <> 'company_exists' then
            raise;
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
          Found := FindCompany(Item);
        except
          on ETrackberryError do
            Found := nil;
          on ETrackberryAmbiguousLookupError do
            Found := nil;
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
    UpdateCompanyFrom(Item, Found, Result);
  AddAliases(Item, Result);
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
