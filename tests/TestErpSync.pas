{$IFDEF FPC}{$MODE DELPHIUNICODE}{$H+}{$ENDIF}
unit TestErpSync;

{ TTrackberryErpSync (products and companies) against a fake transport: the lookups, what is
  created, the patches (bodies asserted), the outcomes, the failures and the batch. No network. }

interface

procedure RunErpSyncTests;

implementation

uses
  {$IFDEF FPC}SysUtils, Generics.Collections{$ELSE}System.SysUtils, System.Generics.Collections{$ENDIF},
  Trackberry.Runtime.Http, Trackberry.Models, Trackberry.Client, Trackberry.ErpSync,
  Trackberry.Runtime.Types, TestHarness, TestSupport;

const
  EmptyList = '{"object":"list","data":[],"has_more":false}';
  AvocadoJson = '{"object":"product","id":"prd_1","sku":"AVO-4","description":"Hass avocado, 4 kg box",' +
    '"unit":"box","erp_article_number":"11049","erp_sub_article_number":"21","produce":"avocado",' +
    '"variety":"Hass","calibre":null,"pack_format":"4 kg","origin_country":"PE","organic":null,' +
    '"discontinued_at":null}';
  AvocadoDiscontinuedJson = '{"object":"product","id":"prd_1","sku":"AVO-4","description":"Hass avocado, 4 kg box",' +
    '"unit":"box","erp_article_number":"11049","erp_sub_article_number":"21","produce":"avocado",' +
    '"variety":"Hass","calibre":null,"pack_format":"4 kg","origin_country":"PE","organic":null,' +
    '"discontinued_at":"2026-11-01T00:00:00Z"}';
  LetterAvocadoJson = '{"object":"product","id":"prd_1","sku":"AVO-4","description":"Hass avocado, 4 kg box","unit":"box","erp_article_number":"AB11049",' +
    '"erp_sub_article_number":"x21","produce":"avocado","variety":"Hass","calibre":null,' +
    '"pack_format":"4 kg","origin_country":"PE","organic":null,"discontinued_at":null}';
  BareAvocadoJson = '{"object":"product","id":"prd_3","sku":"AVO-4","description":"Hass avocado, 4 kg box",' +
    '"unit":"box","erp_article_number":null,"erp_sub_article_number":null,"produce":null,' +
    '"variety":null,"calibre":null,"pack_format":null,"origin_country":null,"organic":null,' +
    '"discontinued_at":null}';
  OtherAvocadoJson = '{"object":"product","id":"prd_2","sku":"AVO-4","erp_article_number":"11049",' +
    '"erp_sub_article_number":"21","discontinued_at":"2026-11-01T00:00:00Z"}';
  AcmeJson = '{"object":"company","id":"cmp_1","name":"Acme Produce","roles":["customer"],"country":"ES",' +
    '"erp_code":"C-1001","aliases":["Acme Produce S.L."]}';
  AcmeTwoAliasesJson = '{"object":"company","id":"cmp_1","name":"Acme Produce","roles":["customer"],"country":"ES",' +
    '"erp_code":"C-1001","aliases":["Acme Produce S.L.","Acme"]}';
  SupplierJson = '{"object":"company","id":"cmp_7","name":"Example Fruit","roles":["supplier"],"erp_code":"C-1001","aliases":[]}';
  GrowersJson = '{"object":"company","id":"cmp_5","name":"Sample Growers Pe\u00f1a","roles":["customer"],' +
    '"erp_code":"C-3000","aliases":[]}';
  OtherCodeJson = '{"object":"company","id":"cmp_3","name":"Acme Produce","roles":["customer"],"country":"ES",' +
    '"erp_code":"C-2000","erp_codes":[{"code":"C-2000"},{"code":"C-1001"}],"aliases":[]}';
  UnauthorizedBody = '{"error":{"type":"authentication_error","code":"invalid_token","message":"Bad token","param":null}}';
  ServerErrorBody = '{"error":{"type":"api_error","code":"internal_error","message":"Down","param":null}}';
  ProductExistsBody = '{"error":{"type":"invalid_request_error","code":"product_exists","message":"A product with this SKU exists (prd_9)","param":"sku"}}';
  CompanyExistsBody = '{"error":{"type":"invalid_request_error","code":"company_exists","message":"A company with this name exists (cmp_9)","param":"name"}}';
  BadRequestBody = '{"error":{"type":"invalid_request_error","code":"invalid_parameter","message":"produce names no produce","param":"produce"}}';

function ListOf(const Item: string): string;
begin
  Result := '{"object":"list","data":[' + Item + '],"has_more":false}';
end;

type
  { A fake transport, a client on it and the sync under test. }
  TRig = class
  public
    Fake: TFakeTransport;
    Client: TTestClient;
    Sync: TTrackberryErpSync;
    constructor Create;
    destructor Destroy; override;
  end;

constructor TRig.Create;
begin
  inherited Create;
  Fake := TFakeTransport.Create;
  Client := NewTestClient(Fake);
  Sync := TTrackberryErpSync.Create(Client);
end;

destructor TRig.Destroy;
begin
  Sync.Free;
  Client.Free;
  Fake.Free;
  inherited Destroy;
end;

{ The article of the examples: product 11049 / 21, as the ERP would send it. }
function AvocadoItem: TErpProduct;
begin
  Result := TErpProduct.Create;
  Result.Sku := 'AVO-4';
  Result.Description := 'Hass avocado, 4 kg box';
  Result.Unit_ := 'box';
  Result.ErpArticleNumber := '11049';
  Result.ErpSubArticleNumber := '21';
  Result.Produce := 'avocado';
  Result.Variety := 'Hass';
  Result.PackFormat := '4 kg';
  Result.OriginCountry := 'PE';
end;

function AcmeItem: TErpCompany;
begin
  Result := TErpCompany.Create;
  Result.ErpCode := 'C-1001';
  Result.Name := 'Acme Produce';
  Result.Country := 'ES';
end;

{ ---- products ---- }

procedure TestProductCreated;
var
  Rig: TRig;
  Item: TErpProduct;
  R: TErpProductSyncResult;
begin
  Rig := TRig.Create;
  Item := AvocadoItem;
  try
    Rig.Fake.Reply(200, EmptyList);
    Rig.Fake.Reply(200, EmptyList);
    Rig.Fake.Reply(201, AvocadoJson);
    R := Rig.Sync.SyncProduct(Item);
    try
      Check(R.Outcome = esoCreated, 'created');
      Check(R.Item = Item, 'the result points back at the item');
      CheckEqualStr('11049/21', R.Key, 'key');
      CheckEqualStr('prd_1', R.Product.Id, 'product returned');
      CheckEqualInt(3, Rig.Fake.SeenCount, 'a lookup by the pair, one by the SKU, and a create');
      CheckEqualStr('GET', Rig.Fake.Seen[0].Method, 'lookup method');
      CheckEqualStr('/products?erp_article_number=11049&erp_sub_article_number=21&limit=2',
        Rig.Fake.Seen[0].Path, 'lookup by the ERP pair, no status filter');
      CheckEqualStr('/products?sku=AVO-4&limit=2', Rig.Fake.Seen[1].Path, 'the SKU is looked up before a create');
      CheckEqualStr('POST', Rig.Fake.Seen[2].Method, 'create method');
      CheckEqualStr('/products', Rig.Fake.Seen[2].Path, 'create path');
      CheckEqualStr('{"sku":"AVO-4","description":"Hass avocado, 4 kg box","unit":"box",' +
        '"erp_article_number":"11049","erp_sub_article_number":"21","produce":"avocado",' +
        '"variety":"Hass","calibre":null,"pack_format":"4 kg","origin_country":"PE","organic":null}',
        Rig.Fake.Seen[2].Body, 'all five attributes and organic are sent, nulls included');
      Check(Rig.Fake.Seen[2].Headers.Has('Idempotency-Key'), 'the create goes through the client: idempotency key');
    finally
      R.Free;
    end;
  finally
    Item.Free;
    Rig.Free;
  end;
end;

procedure TestProductLookupBySku;
var
  Rig: TRig;
  Item: TErpProduct;
  R: TErpProductSyncResult;
begin
  Rig := TRig.Create;
  Item := TErpProduct.Create;
  try
    Item.Sku := 'AVO-4';
    Item.Description := 'Hass avocado, 4 kg box';
    Rig.Fake.Reply(200, EmptyList);
    Rig.Fake.Reply(201, AvocadoJson);
    R := Rig.Sync.SyncProduct(Item);
    try
      Check(R.Outcome = esoCreated, 'created');
      CheckEqualStr('AVO-4', R.Key, 'key is the sku');
      CheckEqualStr('/products?sku=AVO-4&limit=2', Rig.Fake.Seen[0].Path, 'lookup by sku');
      CheckEqualStr('{"sku":"AVO-4","description":"Hass avocado, 4 kg box"}', Rig.Fake.Seen[1].Body,
        'without ERP numbers only the attributes that have a value are sent');
    finally
      R.Free;
    end;
  finally
    Item.Free;
    Rig.Free;
  end;
end;

procedure TestProductUpdated;
var
  Rig: TRig;
  Item: TErpProduct;
  R: TErpProductSyncResult;
begin
  Rig := TRig.Create;
  Item := AvocadoItem;
  try
    Item.Description := 'Hass avocado, 4 kg carton';
    Item.Variety := 'Fuerte';
    Item.Calibre := '16';
    Item.Organic := eobTrue;
    Item.PackFormat := '';     // authoritative with ERP numbers: clears the stored pack
    Rig.Fake.Reply(200, ListOf(AvocadoJson));
    Rig.Fake.Reply(200, AvocadoJson);
    R := Rig.Sync.SyncProduct(Item);
    try
      Check(R.Outcome = esoUpdated, 'updated');
      CheckEqualInt(2, Rig.Fake.SeenCount, 'a lookup and a patch');
      CheckEqualStr('PATCH', Rig.Fake.Seen[1].Method, 'patch method');
      CheckEqualStr('/products/prd_1', Rig.Fake.Seen[1].Path, 'patch path');
      CheckEqualStr('{"description":"Hass avocado, 4 kg carton","variety":"Fuerte","calibre":"16",' +
        '"pack_format":null,"organic":true}', Rig.Fake.Seen[1].Body,
        'only the fields that differ are sent');
    finally
      R.Free;
    end;
  finally
    Item.Free;
    Rig.Free;
  end;
end;

procedure TestProductUnchanged;
var
  Rig: TRig;
  Item: TErpProduct;
  R: TErpProductSyncResult;
begin
  Rig := TRig.Create;
  Item := AvocadoItem;
  try
    // case aside is not a difference: ERP numbers, produce and origin country
    Item.ErpArticleNumber := 'ab11049';
    Item.ErpSubArticleNumber := 'X21';
    Item.Produce := 'Avocado';
    Item.OriginCountry := 'pe';
    Rig.Fake.Reply(200, ListOf(LetterAvocadoJson));
    R := Rig.Sync.SyncProduct(Item);
    try
      Check(R.Outcome = esoUnchanged, 'unchanged');
      CheckEqualInt(1, Rig.Fake.SeenCount, 'no patch was sent');
      CheckEqualStr('prd_1', R.Product.Id, 'the looked-up product is returned');
    finally
      R.Free;
    end;
  finally
    Item.Free;
    Rig.Free;
  end;
end;

procedure TestProductEmptyLeavesAsIsWithoutErpNumbers;
var
  Rig: TRig;
  Item: TErpProduct;
  R: TErpProductSyncResult;
begin
  Rig := TRig.Create;
  Item := TErpProduct.Create;
  try
    Item.Sku := 'AVO-4';
    Rig.Fake.Reply(200, ListOf(AvocadoJson));
    R := Rig.Sync.SyncProduct(Item);
    try
      Check(R.Outcome = esoUnchanged, 'empty attributes without ERP numbers leave the product alone');
      CheckEqualInt(1, Rig.Fake.SeenCount, 'no patch');
    finally
      R.Free;
    end;
  finally
    Item.Free;
    Rig.Free;
  end;
end;

procedure TestProductDiscontinued;
var
  Rig: TRig;
  Item: TErpProduct;
  R: TErpProductSyncResult;
begin
  Rig := TRig.Create;
  Item := AvocadoItem;
  try
    Item.Discontinued := True;
    Rig.Fake.Reply(200, ListOf(AvocadoJson));
    Rig.Fake.Reply(200, AvocadoDiscontinuedJson);
    R := Rig.Sync.SyncProduct(Item);
    try
      Check(R.Outcome = esoUpdated, 'updated');
      CheckEqualStr('{"discontinued":true}', Rig.Fake.Seen[1].Body, 'the patch carries discontinued: true');
      Check(R.Product.HasDiscontinuedAt and (not R.Product.DiscontinuedAtIsNull), 'the patched product comes back');
    finally
      R.Free;
    end;
  finally
    Item.Free;
    Rig.Free;
  end;
end;

procedure TestProductReinstated;
var
  Rig: TRig;
  Item: TErpProduct;
  R: TErpProductSyncResult;
begin
  Rig := TRig.Create;
  Item := AvocadoItem;
  try
    Rig.Fake.Reply(200, ListOf(AvocadoDiscontinuedJson));
    Rig.Fake.Reply(200, AvocadoJson);
    R := Rig.Sync.SyncProduct(Item);
    try
      Check(R.Outcome = esoUpdated, 'updated');
      CheckEqualStr('{"discontinued":false}', Rig.Fake.Seen[1].Body, 'a discontinued product the ERP carries again is reinstated');
    finally
      R.Free;
    end;
  finally
    Item.Free;
    Rig.Free;
  end;
end;

procedure TestProductDiscontinuedAndAbsent;
var
  Rig: TRig;
  Item: TErpProduct;
  R: TErpProductSyncResult;
begin
  Rig := TRig.Create;
  Item := AvocadoItem;
  try
    Item.Discontinued := True;
    Rig.Fake.Reply(200, EmptyList);
    R := Rig.Sync.SyncProduct(Item);
    try
      Check(R.Outcome = esoUnchanged, 'unchanged');
      Check(R.Product = nil, 'no product');
      CheckEqualInt(2, Rig.Fake.SeenCount, 'only the two lookups: nothing is created');
    finally
      R.Free;
    end;
  finally
    Item.Free;
    Rig.Free;
  end;
end;

procedure TestProductAmbiguous;
var
  Rig: TRig;
  Item: TErpProduct;
  Raised: Boolean;
  Ids: string;
begin
  Rig := TRig.Create;
  Item := AvocadoItem;
  try
    Rig.Fake.Reply(200, '{"object":"list","data":[' + AvocadoJson + ',' + OtherAvocadoJson + '],"has_more":false}');
    Raised := False;
    try
      Rig.Sync.SyncProduct(Item).Free;
    except
      on E: ETrackberryAmbiguousLookupError do
      begin
        Raised := True;
        Ids := E.Ids[0] + ',' + E.Ids[1];
        Check(Pos('prd_1', ErrorMessage(E)) > 0, 'the message names the matches');
      end;
    end;
    Check(Raised, 'ETrackberryAmbiguousLookupError raised');
    CheckEqualStr('prd_1,prd_2', Ids, 'both ids named');
    CheckEqualInt(1, Rig.Fake.SeenCount, 'no write');
  finally
    Item.Free;
    Rig.Free;
  end;
end;

procedure TestProductAmbiguousByHasMore;
var
  Rig: TRig;
  Item: TErpProduct;
  Results: TErpProductSyncResults;
begin
  Rig := TRig.Create;
  Item := AvocadoItem;
  try
    Rig.Fake.Reply(200, '{"object":"list","data":[' + AvocadoJson + '],"has_more":true}');
    Results := Rig.Sync.SyncProducts([Item]);
    try
      Check(Results[0].Outcome = esoFailed, 'has_more is ambiguous too');
      Check(Results[0].Error is ETrackberryAmbiguousLookupError, 'ambiguity error');
      CheckEqualInt(1, Rig.Fake.SeenCount, 'no write');
    finally
      Results.Free;
    end;
  finally
    Item.Free;
    Rig.Free;
  end;
end;

procedure TestProductValidation;
var
  Rig: TRig;
  Item: TErpProduct;
  Results: TErpProductSyncResults;
  Raised: Boolean;
begin
  Rig := TRig.Create;
  Item := TErpProduct.Create;
  try
    Item.ErpArticleNumber := '11049';   // without the sub-article, and no sku
    Raised := False;
    try
      Rig.Sync.SyncProduct(Item).Free;
    except
      on ETrackberryValidationError do
        Raised := True;
    end;
    Check(Raised, 'one ERP number without the other is invalid');
    Item.ErpArticleNumber := '';
    Results := Rig.Sync.SyncProducts([Item]);
    try
      Check(Results[0].Outcome = esoFailed, 'no key at all: failed');
      Check(Results[0].Error is ETrackberryValidationError, 'validation error');
    finally
      Results.Free;
    end;
    CheckEqualInt(0, Rig.Fake.SeenCount, 'validation sends nothing');
  finally
    Item.Free;
    Rig.Free;
  end;
end;

procedure TestProductCreateNeedsSku;
var
  Rig: TRig;
  Item: TErpProduct;
  Results: TErpProductSyncResults;
begin
  Rig := TRig.Create;
  Item := AvocadoItem;
  try
    Item.Sku := ' ';
    Rig.Fake.Reply(200, EmptyList);
    Results := Rig.Sync.SyncProducts([Item]);
    try
      Check(Results[0].Outcome = esoFailed, 'a create without a sku fails');
      Check(Results[0].Error is ETrackberryValidationError, 'validation error');
      CheckEqualInt(1, Rig.Fake.SeenCount, 'only the lookup was sent');
    finally
      Results.Free;
    end;
  finally
    Item.Free;
    Rig.Free;
  end;
end;

procedure TestProductBatchContinuesPastFailure;
var
  Rig: TRig;
  A, B, C: TErpProduct;
  Results: TErpProductSyncResults;
begin
  Rig := TRig.Create;
  A := TErpProduct.Create;
  B := TErpProduct.Create;
  C := TErpProduct.Create;
  try
    A.Sku := 'A-1';
    B.Sku := 'B-2';
    B.Produce := 'nothing';
    C.Sku := 'C-3';
    Rig.Fake.Reply(200, EmptyList);        // A lookup
    Rig.Fake.Reply(201, AvocadoJson);      // A create
    Rig.Fake.Reply(200, EmptyList);        // B lookup
    Rig.Fake.Reply(400, BadRequestBody);   // B create
    Rig.Fake.Reply(200, EmptyList);        // C lookup
    Rig.Fake.Reply(201, AvocadoJson);      // C create
    Results := Rig.Sync.SyncProducts([A, B, C]);
    try
      CheckEqualInt(3, Results.Count, 'one result per item');
      Check(Results[0].Outcome = esoCreated, 'first created');
      Check(Results[1].Outcome = esoFailed, 'second failed');
      Check(Results[1].Error is ETrackberryInvalidRequestError, 'typed API error');
      CheckEqualStr('invalid_parameter', Results[1].ErrorCode, 'error code');
      Check(Results[1].Product = nil, 'no product for the failure');
      Check(Results[1].Item = B, 'the item maps back');
      Check(Results[2].Outcome = esoCreated, 'the next item is still processed');
      CheckEqualInt(6, Rig.Fake.SeenCount, 'six requests');
    finally
      Results.Free;
    end;
  finally
    A.Free;
    B.Free;
    C.Free;
    Rig.Free;
  end;
end;

procedure TestProductExistsRelookup;
var
  Rig: TRig;
  Item: TErpProduct;
  R: TErpProductSyncResult;
begin
  Rig := TRig.Create;
  Item := AvocadoItem;
  try
    Rig.Fake.Reply(200, EmptyList);
    Rig.Fake.Reply(200, EmptyList);
    Rig.Fake.Reply(400, ProductExistsBody);
    Rig.Fake.Reply(200, ListOf(AvocadoJson));
    R := Rig.Sync.SyncProduct(Item);
    try
      Check(R.Outcome = esoUnchanged, 'the product that exists is found and in step');
      CheckEqualStr('prd_1', R.Product.Id, 'product');
      CheckEqualInt(4, Rig.Fake.SeenCount, 'pair, sku, create, sku again');
      CheckEqualStr('/products?sku=AVO-4&limit=2', Rig.Fake.Seen[3].Path, 'product_exists looks the SKU up');
    finally
      R.Free;
    end;
  finally
    Item.Free;
    Rig.Free;
  end;
end;

procedure TestProductExistsRelookupFindsNothing;
var
  Rig: TRig;
  Item: TErpProduct;
  Results: TErpProductSyncResults;
begin
  Rig := TRig.Create;
  Item := AvocadoItem;
  try
    Rig.Fake.Reply(200, EmptyList);
    Rig.Fake.Reply(200, EmptyList);
    Rig.Fake.Reply(400, ProductExistsBody);
    Rig.Fake.Reply(200, EmptyList);
    Results := Rig.Sync.SyncProducts([Item]);
    try
      Check(Results[0].Outcome = esoFailed, 'failed');
      CheckEqualStr('product_exists', Results[0].ErrorCode, 'with the original error');
      CheckEqualInt(4, Rig.Fake.SeenCount, 'one more lookup, no retry of the create');
    finally
      Results.Free;
    end;
  finally
    Item.Free;
    Rig.Free;
  end;
end;

procedure TestProductSingleRaisesApiError;
var
  Rig: TRig;
  Item: TErpProduct;
  Code: string;
begin
  Rig := TRig.Create;
  Item := AvocadoItem;
  try
    Rig.Fake.Reply(200, EmptyList);
    Rig.Fake.Reply(200, EmptyList);
    Rig.Fake.Reply(400, BadRequestBody);
    Code := '';
    try
      Rig.Sync.SyncProduct(Item).Free;
    except
      on E: ETrackberryInvalidRequestError do
        Code := E.Code;
    end;
    CheckEqualStr('invalid_parameter', Code, 'the single call raises the client error');
  finally
    Item.Free;
    Rig.Free;
  end;
end;

{ ---- companies ---- }

procedure TestCompanyCreatedWithAliases;
var
  Rig: TRig;
  Item: TErpCompany;
  R: TErpCompanySyncResult;
begin
  Rig := TRig.Create;
  Item := AcmeItem;
  try
    SetLength(Item.Aliases, 3);
    Item.Aliases[0] := 'ACME PRODUCE';       // the name itself, normalized
    Item.Aliases[1] := 'Acme Produce S.L.';
    Item.Aliases[2] := 'acme-produce sl';    // the same alias as the one before
    Rig.Fake.Reply(200, EmptyList);
    Rig.Fake.Reply(200, EmptyList);
    Rig.Fake.Reply(201, '{"object":"company","id":"cmp_1","name":"Acme Produce","roles":["customer"],"country":"ES","erp_code":"C-1001","aliases":[]}');
    Rig.Fake.Reply(200, AcmeJson);
    R := Rig.Sync.SyncCompany(Item);
    try
      Check(R.Outcome = esoCreated, 'created');
      CheckEqualStr('C-1001', R.Key, 'key');
      CheckEqualInt(4, Rig.Fake.SeenCount, 'role lookup, code lookup, create, one alias');
      CheckEqualStr('/companies?role=customer&erp_code=C-1001&limit=2', Rig.Fake.Seen[0].Path, 'lookup query');
      CheckEqualStr('/companies?erp_code=C-1001&limit=2', Rig.Fake.Seen[1].Path, 'code-only lookup before a create');
      CheckEqualStr('POST', Rig.Fake.Seen[2].Method, 'create');
      CheckEqualStr('{"name":"Acme Produce","roles":["customer"],"country":"ES","erp_code":"C-1001"}',
        Rig.Fake.Seen[2].Body, 'create body');
      CheckEqualStr('/companies/cmp_1/aliases', Rig.Fake.Seen[3].Path, 'alias path');
      CheckEqualStr('{"name":"Acme Produce S.L."}', Rig.Fake.Seen[3].Body, 'alias body');
      CheckEqualInt(1, Length(R.Company.Aliases), 'the company from the last write is returned');
    finally
      R.Free;
    end;
  finally
    Item.Free;
    Rig.Free;
  end;
end;

procedure TestCompanySupplierRole;
var
  Rig: TRig;
  Item: TErpCompany;
  R: TErpCompanySyncResult;
begin
  Rig := TRig.Create;
  Item := AcmeItem;
  try
    Item.Role := ercSupplier;
    Rig.Fake.Reply(200, EmptyList);
    Rig.Fake.Reply(200, EmptyList);
    Rig.Fake.Reply(201, AcmeJson);
    R := Rig.Sync.SyncCompany(Item);
    try
      CheckEqualStr('/companies?role=supplier&erp_code=C-1001&limit=2', Rig.Fake.Seen[0].Path, 'lookup role');
      CheckEqualStr('{"name":"Acme Produce","roles":["supplier"],"country":"ES","erp_code":"C-1001"}',
        Rig.Fake.Seen[2].Body, 'create body');
    finally
      R.Free;
    end;
  finally
    Item.Free;
    Rig.Free;
  end;
end;

procedure TestCompanyUpdated;
var
  Rig: TRig;
  Item: TErpCompany;
  R: TErpCompanySyncResult;
begin
  Rig := TRig.Create;
  Item := AcmeItem;
  try
    Item.Name := 'Acme Produce Iberia';
    Item.Country := 'PT';
    Rig.Fake.Reply(200, ListOf(AcmeJson));
    Rig.Fake.Reply(200, AcmeJson);
    R := Rig.Sync.SyncCompany(Item);
    try
      Check(R.Outcome = esoUpdated, 'updated');
      CheckEqualInt(2, Rig.Fake.SeenCount, 'lookup and patch');
      CheckEqualStr('PATCH', Rig.Fake.Seen[1].Method, 'patch');
      CheckEqualStr('/companies/cmp_1', Rig.Fake.Seen[1].Path, 'patch path');
      CheckEqualStr('{"name":"Acme Produce Iberia","country":"PT"}', Rig.Fake.Seen[1].Body,
        'name and country only, never roles');
    finally
      R.Free;
    end;
  finally
    Item.Free;
    Rig.Free;
  end;
end;

procedure TestProductExistsRelookupAuthAborts;
var
  Rig: TRig;
  Item: TErpProduct;
  Results: TErpProductSyncResults;
  Raised: Boolean;
begin
  Rig := TRig.Create;
  Item := AvocadoItem;
  try
    Rig.Fake.Reply(200, EmptyList);
    Rig.Fake.Reply(200, EmptyList);
    Rig.Fake.Reply(400, ProductExistsBody);
    Rig.Fake.Reply(401, UnauthorizedBody);
    Raised := False;
    Results := nil;
    try
      Results := Rig.Sync.SyncProducts([Item]);
    except
      on ETrackberryAuthenticationError do
        Raised := True;
    end;
    Results.Free;
    Check(Raised, 'a 401 on the re-lookup aborts the batch instead of becoming product_exists');
    CheckEqualInt(4, Rig.Fake.SeenCount, 'nothing after the re-lookup');
  finally
    Item.Free;
    Rig.Free;
  end;
end;

procedure TestBatchAbortsOnPermissionAndRateLimit;
var
  Rig: TRig;
  A: TErpProduct;
  Results: TErpProductSyncResults;
  Denied, Limited: Boolean;
begin
  A := TErpProduct.Create;
  try
    A.Sku := 'A-1';
    Rig := TRig.Create;
    try
      Rig.Fake.Reply(403, '{"error":{"type":"permission_error","code":"insufficient_scope","message":"Read only","param":null}}');
      Denied := False;
      Results := nil;
      try
        Results := Rig.Sync.SyncProducts([A, A]);
      except
        on ETrackberryPermissionError do
          Denied := True;
      end;
      Results.Free;
      Check(Denied, 'a 403 aborts the batch');
      CheckEqualInt(1, Rig.Fake.SeenCount, 'the second item is not tried');
    finally
      Rig.Free;
    end;
    Rig := TRig.Create;
    try
      Rig.Fake.Reply(429, '{"error":{"type":"rate_limit_error","code":"rate_limited","message":"Slow down","param":null}}');
      Limited := False;
      Results := nil;
      try
        Results := Rig.Sync.SyncProducts([A, A]);
      except
        on ETrackberryRateLimitError do
          Limited := True;
      end;
      Results.Free;
      Check(Limited, 'a 429 left after the retries aborts the batch');
    finally
      Rig.Free;
    end;
  finally
    A.Free;
  end;
end;

procedure TestCompanyExistsRelookupConflict;
var
  Rig: TRig;
  Item: TErpCompany;
  Results: TErpCompanySyncResults;
begin
  Rig := TRig.Create;
  Item := AcmeItem;
  try
    Rig.Fake.Reply(200, EmptyList);        // role lookup
    Rig.Fake.Reply(200, EmptyList);        // code lookup
    Rig.Fake.Reply(400, CompanyExistsBody);
    Rig.Fake.Reply(200, EmptyList);        // role lookup again
    Rig.Fake.Reply(200, ListOf(SupplierJson));   // code lookup again: another role
    Results := Rig.Sync.SyncCompanies([Item]);
    try
      Check(Results[0].Outcome = esoFailed, 'failed');
      Check(Results[0].Error is ETrackberryErpConflictError, 'the conflict, not company_exists');
      CheckEqualInt(5, Rig.Fake.SeenCount, 'no write after the create');
    finally
      Results.Free;
    end;
  finally
    Item.Free;
    Rig.Free;
  end;
end;

procedure TestCompanyTrimmedAndSquished;
var
  Rig: TRig;
  Item: TErpCompany;
  R: TErpCompanySyncResult;
begin
  Rig := TRig.Create;
  Item := TErpCompany.Create;
  try
    Item.ErpCode := '  C-1001'#$00A0;
    Item.Name := ' Acme   Produce '#9;
    Item.Country := ' ES ';
    SetLength(Item.Aliases, 2);
    Item.Aliases[0] := '  ';
    Item.Aliases[1] := ' Acme  Produce   S.L. ';
    Rig.Fake.Reply(200, ListOf(AcmeJson));
    R := Rig.Sync.SyncCompany(Item);
    try
      Check(R.Outcome = esoUnchanged, 'padding and doubled spaces are not differences');
      CheckEqualStr('C-1001', R.Key, 'trimmed key');
      CheckEqualStr('/companies?role=customer&erp_code=C-1001&limit=2', Rig.Fake.Seen[0].Path, 'trimmed lookup');
      CheckEqualInt(1, Rig.Fake.SeenCount, 'no write');
    finally
      R.Free;
    end;
  finally
    Item.Free;
    Rig.Free;
  end;
end;

procedure TestProductSquished;
var
  Rig: TRig;
  Item: TErpProduct;
  R: TErpProductSyncResult;
begin
  Rig := TRig.Create;
  Item := AvocadoItem;
  try
    Item.Description := 'Hass  avocado,'#$00A0'4 kg   box';
    Item.Unit_ := ' box ';
    Rig.Fake.Reply(200, ListOf(AvocadoJson));
    R := Rig.Sync.SyncProduct(Item);
    try
      Check(R.Outcome = esoUnchanged, 'doubled spaces and a no-break space are not a difference');
      CheckEqualInt(1, Rig.Fake.SeenCount, 'no patch');
    finally
      R.Free;
    end;
  finally
    Item.Free;
    Rig.Free;
  end;
end;

procedure TestAmbiguousMessages;
var
  Rig: TRig;
  Item: TErpProduct;
  Results: TErpProductSyncResults;
  Company: TErpCompany;
  CR: TErpCompanySyncResults;
begin
  Rig := TRig.Create;
  Item := AvocadoItem;
  Company := AcmeItem;
  try
    Rig.Fake.Reply(200, EmptyList);
    Rig.Fake.Reply(200, '{"object":"list","data":[' + AvocadoJson + ',' + OtherAvocadoJson + '],"has_more":false}');
    Results := Rig.Sync.SyncProducts([Item]);
    try
      Check(Pos('SKU AVO-4', ErrorMessage(Results[0].Error)) > 0, 'the SKU fallback says it matched by SKU');
    finally
      Results.Free;
    end;
    Rig.Fake.Reply(200, EmptyList);
    Rig.Fake.Reply(200, '{"object":"list","data":[' + AcmeJson + ',' + SupplierJson + '],"has_more":false}');
    CR := Rig.Sync.SyncCompanies([Company]);
    try
      Check(Pos('More than one company matches the ERP code', ErrorMessage(CR[0].Error)) > 0,
        'the code-only lookup names no role');
    finally
      CR.Free;
    end;
  finally
    Item.Free;
    Company.Free;
    Rig.Free;
  end;
end;

procedure TestCompanyNewAliasCounts;
var
  Rig: TRig;
  Item: TErpCompany;
  R: TErpCompanySyncResult;
begin
  Rig := TRig.Create;
  Item := AcmeItem;
  try
    SetLength(Item.Aliases, 2);
    Item.Aliases[0] := 'Acme';
    Item.Aliases[1] := '   ';   // blank aliases are dropped
    Rig.Fake.Reply(200, ListOf(AcmeJson));
    Rig.Fake.Reply(200, AcmeTwoAliasesJson);
    R := Rig.Sync.SyncCompany(Item);
    try
      Check(R.Outcome = esoUpdated, 'an alias that was added counts');
      CheckEqualInt(2, Rig.Fake.SeenCount, 'lookup and one alias, no patch');
      CheckEqualStr('{"name":"Acme"}', Rig.Fake.Seen[1].Body, 'alias added');
      CheckEqualInt(2, Length(R.Company.Aliases), 'the company from the last write');
    finally
      R.Free;
    end;
  finally
    Item.Free;
    Rig.Free;
  end;
end;

procedure TestCompanyErpCodeCaseOnlyIsUnchanged;
var
  Rig: TRig;
  Item: TErpCompany;
  R: TErpCompanySyncResult;
begin
  Rig := TRig.Create;
  Item := AcmeItem;
  try
    Item.ErpCode := 'c-1001';
    Rig.Fake.Reply(200, ListOf(AcmeJson));
    R := Rig.Sync.SyncCompany(Item);
    try
      Check(R.Outcome = esoUnchanged, 'a code that differs in case only changes nothing');
      CheckEqualInt(1, Rig.Fake.SeenCount, 'no patch');
    finally
      R.Free;
    end;
  finally
    Item.Free;
    Rig.Free;
  end;
end;

procedure TestCompanyAliasNotGrownIsUnchanged;
var
  Rig: TRig;
  Item: TErpCompany;
  R: TErpCompanySyncResult;
begin
  Rig := TRig.Create;
  Item := AcmeItem;
  try
    SetLength(Item.Aliases, 1);
    Item.Aliases[0] := 'Acme Produce Sociedad Limitada';   // the API folds it into S.L.
    Rig.Fake.Reply(200, ListOf(AcmeJson));
    Rig.Fake.Reply(200, AcmeJson);
    R := Rig.Sync.SyncCompany(Item);
    try
      CheckEqualInt(2, Rig.Fake.SeenCount, 'the alias was sent');
      Check(R.Outcome = esoUnchanged, 'but the aliases did not grow, so nothing changed');
    finally
      R.Free;
    end;
  finally
    Item.Free;
    Rig.Free;
  end;
end;

procedure TestCompanyAliasNonAsciiCase;
var
  Rig: TRig;
  Item: TErpCompany;
  R: TErpCompanySyncResult;
begin
  Rig := TRig.Create;
  Item := TErpCompany.Create;
  try
    Item.ErpCode := 'C-3000';
    Item.Name := 'Sample Growers Pe'#$00F1'a';
    SetLength(Item.Aliases, 1);
    Item.Aliases[0] := 'SAMPLE GROWERS PE'#$00D1'A';
    Rig.Fake.Reply(200, ListOf(GrowersJson));
    R := Rig.Sync.SyncCompany(Item);
    try
      Check(R.Outcome = esoUnchanged, 'the same name in another case is not a new alias');
      CheckEqualInt(1, Rig.Fake.SeenCount, 'no alias POST');
    finally
      R.Free;
    end;
  finally
    Item.Free;
    Rig.Free;
  end;
end;

procedure TestNormalizeAlias;
begin
  CheckEqualStr('acmeproducesl', NormalizeAlias(' ACME Produce, S.L. '), 'ascii');
  CheckEqualStr('pe'#$00F1'a9', NormalizeAlias('Pe'#$00F1'a-9'), 'non-ASCII, exact');
  CheckEqualStr('pe'#$00F1'a9', NormalizeAlias('PE'#$00D1'A 9'), 'non-ASCII, another case');
  CheckEqualStr('', NormalizeAlias(' .-/ '), 'only punctuation');
end;

procedure TestCompanyCodeOnlyFallbackConflict;
var
  Rig: TRig;
  Item: TErpCompany;
  Results: TErpCompanySyncResults;
begin
  Rig := TRig.Create;
  Item := AcmeItem;
  try
    Rig.Fake.Reply(200, EmptyList);
    Rig.Fake.Reply(200, ListOf(SupplierJson));
    Results := Rig.Sync.SyncCompanies([Item]);
    try
      Check(Results[0].Outcome = esoFailed, 'failed');
      Check(Results[0].Error is ETrackberryErpConflictError, 'conflict error');
      CheckEqualStr('cmp_7', ETrackberryErpConflictError(Results[0].Error).CompanyId, 'names the company');
      CheckEqualInt(2, Rig.Fake.SeenCount, 'role lookup, then code lookup, no write');
      CheckEqualStr('/companies?erp_code=C-1001&limit=2', Rig.Fake.Seen[1].Path, 'code-only lookup');
    finally
      Results.Free;
    end;
  finally
    Item.Free;
    Rig.Free;
  end;
end;

procedure TestCompanyNonDefaultCodeMatch;
var
  Rig: TRig;
  Item: TErpCompany;
  R: TErpCompanySyncResult;
begin
  Rig := TRig.Create;
  Item := AcmeItem;
  try
    Rig.Fake.Reply(200, ListOf(OtherCodeJson));
    R := Rig.Sync.SyncCompany(Item);
    try
      Check(R.Outcome = esoUnchanged, 'a company found by another of its codes is left alone');
      CheckEqualInt(1, Rig.Fake.SeenCount, 'no erp_code patch');
    finally
      R.Free;
    end;
  finally
    Item.Free;
    Rig.Free;
  end;
end;

procedure TestCompanyAliasFailureAfterUpdate;
var
  Rig: TRig;
  Item: TErpCompany;
  Results: TErpCompanySyncResults;
begin
  Rig := TRig.Create;
  Item := AcmeItem;
  try
    Item.Name := 'Acme Produce Iberia';
    SetLength(Item.Aliases, 1);
    Item.Aliases[0] := 'Acme';
    Rig.Fake.Reply(200, ListOf(AcmeJson));
    Rig.Fake.Reply(200, '{"object":"company","id":"cmp_1","name":"Acme Produce Iberia","aliases":[]}');
    Rig.Fake.Reply(400, BadRequestBody);
    Results := Rig.Sync.SyncCompanies([Item]);
    try
      Check(Results[0].Outcome = esoFailed, 'failed');
      Check(Results[0].Company <> nil, 'the updated company is carried');
      CheckEqualStr('Acme Produce Iberia', Results[0].Company.Name, 'as updated');
    finally
      Results.Free;
    end;
  finally
    Item.Free;
    Rig.Free;
  end;
end;

procedure TestProductSkuFallbackPatch;
var
  Rig: TRig;
  Item: TErpProduct;
  R: TErpProductSyncResult;
begin
  Rig := TRig.Create;
  Item := AvocadoItem;
  try
    Rig.Fake.Reply(200, EmptyList);
    Rig.Fake.Reply(200, ListOf(BareAvocadoJson));
    Rig.Fake.Reply(200, AvocadoJson);
    R := Rig.Sync.SyncProduct(Item);
    try
      Check(R.Outcome = esoUpdated, 'updated');
      CheckEqualInt(3, Rig.Fake.SeenCount, 'pair, sku, patch');
      CheckEqualStr('/products/prd_3', Rig.Fake.Seen[2].Path, 'the product found by SKU is patched');
      CheckEqualStr('{"erp_article_number":"11049","erp_sub_article_number":"21","produce":"avocado",' +
        '"variety":"Hass","calibre":null,"pack_format":"4 kg","origin_country":"PE","organic":null}',
        Rig.Fake.Seen[2].Body, 'the numbers go with all five attributes and organic');
    finally
      R.Free;
    end;
  finally
    Item.Free;
    Rig.Free;
  end;
end;

procedure TestProductTrimmed;
var
  Rig: TRig;
  Item: TErpProduct;
  R: TErpProductSyncResult;
begin
  Rig := TRig.Create;
  Item := AvocadoItem;
  try
    Item.Sku := '  AVO-4 ';
    Item.ErpArticleNumber := ' 11049 ';
    Item.ErpSubArticleNumber := #9'21';
    Item.Description := '   ';
    Item.Produce := ' avocado ';
    Rig.Fake.Reply(200, ListOf(AvocadoJson));
    R := Rig.Sync.SyncProduct(Item);
    try
      Check(R.Outcome = esoUnchanged, 'padding is not a difference');
      CheckEqualStr('11049/21', R.Key, 'trimmed key');
      CheckEqualStr('/products?erp_article_number=11049&erp_sub_article_number=21&limit=2',
        Rig.Fake.Seen[0].Path, 'trimmed lookup');
      CheckEqualInt(1, Rig.Fake.SeenCount, 'no write');
    finally
      R.Free;
    end;
  finally
    Item.Free;
    Rig.Free;
  end;
end;

procedure TestProductPatchFailureCarriesProduct;
var
  Rig: TRig;
  Item: TErpProduct;
  Results: TErpProductSyncResults;
begin
  Rig := TRig.Create;
  Item := AvocadoItem;
  try
    Item.Variety := 'Fuerte';
    Rig.Fake.Reply(200, ListOf(AvocadoJson));
    Rig.Fake.Reply(400, BadRequestBody);
    Results := Rig.Sync.SyncProducts([Item]);
    try
      Check(Results[0].Outcome = esoFailed, 'failed');
      Check(Results[0].Product <> nil, 'the product that was found is carried');
      CheckEqualStr('prd_1', Results[0].Product.Id, 'its id');
    finally
      Results.Free;
    end;
  finally
    Item.Free;
    Rig.Free;
  end;
end;

procedure TestBatchAbortsOnAuthenticationError;
var
  Rig: TRig;
  A, B: TErpProduct;
  Results: TErpProductSyncResults;
  Raised: Boolean;
begin
  Rig := TRig.Create;
  A := TErpProduct.Create;
  B := TErpProduct.Create;
  try
    A.Sku := 'A-1';
    B.Sku := 'B-2';
    Rig.Fake.Reply(401, UnauthorizedBody);
    Raised := False;
    Results := nil;
    try
      Results := Rig.Sync.SyncProducts([A, B]);
    except
      on ETrackberryAuthenticationError do
        Raised := True;
    end;
    Results.Free;
    Check(Raised, 'a 401 aborts the batch');
    CheckEqualInt(1, Rig.Fake.SeenCount, 'the second item is not tried');
  finally
    A.Free;
    B.Free;
    Rig.Free;
  end;
end;

procedure TestBatchAbortsOnServerError;
var
  Rig: TRig;
  A: TErpProduct;
  Results: TErpProductSyncResults;
  Raised: Boolean;
begin
  Rig := TRig.Create;
  A := TErpProduct.Create;
  try
    A.Sku := 'A-1';
    Rig.Fake.Reply(500, ServerErrorBody);
    Raised := False;
    Results := nil;
    try
      Results := Rig.Sync.SyncProducts([A, A]);
    except
      on ETrackberryError do
        Raised := True;
    end;
    Results.Free;
    Check(Raised, 'a 5xx aborts the batch');
    CheckEqualInt(1, Rig.Fake.SeenCount, 'the second item is not tried');
  finally
    A.Free;
    Rig.Free;
  end;
end;

procedure TestBatchAbortsOnTransportError;
var
  Rig: TRig;
  A: TErpCompany;
  Results: TErpCompanySyncResults;
  Raised: Boolean;
begin
  Rig := TRig.Create;
  A := AcmeItem;
  try
    Rig.Fake.Fail;
    Raised := False;
    Results := nil;
    try
      Results := Rig.Sync.SyncCompanies([A, A]);
    except
      on EHttpTransportError do
        Raised := True;
    end;
    Results.Free;
    Check(Raised, 'a transport failure aborts the batch');
  finally
    A.Free;
    Rig.Free;
  end;
end;

procedure TestBatchNilItemAborts;
var
  Rig: TRig;
  Results: TErpProductSyncResults;
  Raised: Boolean;
begin
  Rig := TRig.Create;
  try
    Raised := False;
    Results := nil;
    try
      Results := Rig.Sync.SyncProducts([nil]);
    except
      on EArgumentException do
        Raised := True;
    end;
    Results.Free;
    Check(Raised, 'a nil item is a programming error');
  finally
    Rig.Free;
  end;
end;

procedure TestListOverloads;
var
  Rig: TRig;
  Products: TObjectList<TErpProduct>;
  Companies: TObjectList<TErpCompany>;
  PR: TErpProductSyncResults;
  CR: TErpCompanySyncResults;
begin
  Rig := TRig.Create;
  Products := TObjectList<TErpProduct>.Create(True);
  Companies := TObjectList<TErpCompany>.Create(True);
  try
    Products.Add(AvocadoItem);
    Products.Add(AvocadoItem);
    Rig.Fake.Reply(200, ListOf(AvocadoJson));
    PR := Rig.Sync.SyncProducts(Products);
    try
      CheckEqualInt(2, PR.Count, 'one result per item');
      Check(PR[0].Item = Products[0], 'the first maps back');
      Check(PR[1].Item = Products[1], 'the second maps back');
      Check(PR[1].Outcome = esoUnchanged, 'processed');
    finally
      PR.Free;
    end;
    Companies.Add(AcmeItem);
    Rig.Fake.Reply(200, ListOf(AcmeJson));
    CR := Rig.Sync.SyncCompanies(Companies);
    try
      CheckEqualInt(1, CR.Count, 'one result');
      Check(CR[0].Outcome = esoUnchanged, 'processed');
    finally
      CR.Free;
    end;
  finally
    Products.Free;
    Companies.Free;
    Rig.Free;
  end;
end;

procedure TestCompanyUnchanged;
var
  Rig: TRig;
  Item: TErpCompany;
  R: TErpCompanySyncResult;
begin
  Rig := TRig.Create;
  Item := AcmeItem;
  try
    SetLength(Item.Aliases, 1);
    Item.Aliases[0] := 'ACME PRODUCE SL';   // already there, normalized
    Item.Country := 'es';
    Rig.Fake.Reply(200, ListOf(AcmeJson));
    R := Rig.Sync.SyncCompany(Item);
    try
      Check(R.Outcome = esoUnchanged, 'unchanged');
      CheckEqualInt(1, Rig.Fake.SeenCount, 'no request but the lookup');
      CheckEqualStr('cmp_1', R.Company.Id, 'the company is returned');
    finally
      R.Free;
    end;
  finally
    Item.Free;
    Rig.Free;
  end;
end;

procedure TestCompanyAmbiguous;
var
  Rig: TRig;
  Item: TErpCompany;
  Results: TErpCompanySyncResults;
begin
  Rig := TRig.Create;
  Item := AcmeItem;
  try
    Rig.Fake.Reply(200, '{"object":"list","data":[' + AcmeJson + ',' +
      '{"object":"company","id":"cmp_2","name":"Acme Two","erp_code":"C-1001"}],"has_more":false}');
    Results := Rig.Sync.SyncCompanies([Item]);
    try
      Check(Results[0].Outcome = esoFailed, 'failed');
      Check(Results[0].Error is ETrackberryAmbiguousLookupError, 'ambiguity error');
      CheckEqualStr('cmp_1', ETrackberryAmbiguousLookupError(Results[0].Error).Ids[0], 'first id named');
      CheckEqualStr('cmp_2', ETrackberryAmbiguousLookupError(Results[0].Error).Ids[1], 'second id named');
      CheckEqualInt(1, Rig.Fake.SeenCount, 'no write');
    finally
      Results.Free;
    end;
  finally
    Item.Free;
    Rig.Free;
  end;
end;

procedure TestCompanyValidation;
var
  Rig: TRig;
  Item: TErpCompany;
  Results: TErpCompanySyncResults;
begin
  Rig := TRig.Create;
  Item := TErpCompany.Create;
  try
    Item.Name := 'Acme Produce';
    Results := Rig.Sync.SyncCompanies([Item]);
    try
      Check(Results[0].Outcome = esoFailed, 'a blank ERP code fails');
      Check(Results[0].Error is ETrackberryValidationError, 'validation error');
    finally
      Results.Free;
    end;
    CheckEqualInt(0, Rig.Fake.SeenCount, 'nothing sent');
  finally
    Item.Free;
    Rig.Free;
  end;
end;

procedure TestCompanyExistsRelookup;
var
  Rig: TRig;
  Item: TErpCompany;
  R: TErpCompanySyncResult;
begin
  Rig := TRig.Create;
  Item := AcmeItem;
  try
    Rig.Fake.Reply(200, EmptyList);
    Rig.Fake.Reply(200, EmptyList);
    Rig.Fake.Reply(400, CompanyExistsBody);
    Rig.Fake.Reply(200, ListOf(AcmeJson));
    R := Rig.Sync.SyncCompany(Item);
    try
      Check(R.Outcome = esoUnchanged, 'found on the second lookup and in step');
      CheckEqualInt(4, Rig.Fake.SeenCount, 'two lookups, create, lookup');
    finally
      R.Free;
    end;
  finally
    Item.Free;
    Rig.Free;
  end;
end;

procedure TestCompanyAliasFailureCarriesCompany;
var
  Rig: TRig;
  Item: TErpCompany;
  Results: TErpCompanySyncResults;
begin
  Rig := TRig.Create;
  Item := AcmeItem;
  try
    SetLength(Item.Aliases, 1);
    Item.Aliases[0] := 'Acme';
    Rig.Fake.Reply(200, EmptyList);
    Rig.Fake.Reply(200, EmptyList);
    Rig.Fake.Reply(201, AcmeJson);
    Rig.Fake.Reply(400, BadRequestBody);
    Results := Rig.Sync.SyncCompanies([Item]);
    try
      Check(Results[0].Outcome = esoFailed, 'failed');
      Check(Results[0].Error is ETrackberryInvalidRequestError, 'the alias error');
      Check(Results[0].Company <> nil, 'the created company is still carried');
      CheckEqualStr('cmp_1', Results[0].Company.Id, 'its id');
    finally
      Results.Free;
    end;
  finally
    Item.Free;
    Rig.Free;
  end;
end;

procedure RunErpSyncTests;
begin
  RunTest('erp sync: product created', TestProductCreated);
  RunTest('erp sync: product lookup by sku', TestProductLookupBySku);
  RunTest('erp sync: product updated, only the differences', TestProductUpdated);
  RunTest('erp sync: product unchanged, case aside', TestProductUnchanged);
  RunTest('erp sync: empty attributes leave a sku-only product alone', TestProductEmptyLeavesAsIsWithoutErpNumbers);
  RunTest('erp sync: product discontinued', TestProductDiscontinued);
  RunTest('erp sync: product reinstated', TestProductReinstated);
  RunTest('erp sync: discontinued and absent creates nothing', TestProductDiscontinuedAndAbsent);
  RunTest('erp sync: product lookup ambiguous', TestProductAmbiguous);
  RunTest('erp sync: product lookup with has_more is ambiguous', TestProductAmbiguousByHasMore);
  RunTest('erp sync: product validation', TestProductValidation);
  RunTest('erp sync: create needs a sku', TestProductCreateNeedsSku);
  RunTest('erp sync: batch continues past a failure', TestProductBatchContinuesPastFailure);
  RunTest('erp sync: product_exists looks up again', TestProductExistsRelookup);
  RunTest('erp sync: product_exists with nothing found fails with the original error', TestProductExistsRelookupFindsNothing);
  RunTest('erp sync: the single call raises the API error', TestProductSingleRaisesApiError);
  RunTest('erp sync: company created with role and aliases', TestCompanyCreatedWithAliases);
  RunTest('erp sync: supplier role', TestCompanySupplierRole);
  RunTest('erp sync: company updated', TestCompanyUpdated);
  RunTest('erp sync: a 401 on the product_exists re-lookup aborts the batch', TestProductExistsRelookupAuthAborts);
  RunTest('erp sync: batch aborts on a 403 and a 429', TestBatchAbortsOnPermissionAndRateLimit);
  RunTest('erp sync: company_exists then a conflict', TestCompanyExistsRelookupConflict);
  RunTest('erp sync: company input trimmed and squished', TestCompanyTrimmedAndSquished);
  RunTest('erp sync: product input squished', TestProductSquished);
  RunTest('erp sync: ambiguity messages', TestAmbiguousMessages);
  RunTest('erp sync: a new alias counts as a change', TestCompanyNewAliasCounts);
  RunTest('erp sync: erp code case only is unchanged', TestCompanyErpCodeCaseOnlyIsUnchanged);
  RunTest('erp sync: an alias that did not grow is unchanged', TestCompanyAliasNotGrownIsUnchanged);
  RunTest('erp sync: non-ASCII alias case', TestCompanyAliasNonAsciiCase);
  RunTest('erp sync: NormalizeAlias', TestNormalizeAlias);
  RunTest('erp sync: code-only fallback finds a company without the role', TestCompanyCodeOnlyFallbackConflict);
  RunTest('erp sync: company found by a non-default code', TestCompanyNonDefaultCodeMatch);
  RunTest('erp sync: alias failure after an update', TestCompanyAliasFailureAfterUpdate);
  RunTest('erp sync: SKU fallback sends the numbers with all attributes', TestProductSkuFallbackPatch);
  RunTest('erp sync: inputs are trimmed', TestProductTrimmed);
  RunTest('erp sync: a failed patch carries the product', TestProductPatchFailureCarriesProduct);
  RunTest('erp sync: batch aborts on a 401', TestBatchAbortsOnAuthenticationError);
  RunTest('erp sync: batch aborts on a 5xx', TestBatchAbortsOnServerError);
  RunTest('erp sync: batch aborts on a transport error', TestBatchAbortsOnTransportError);
  RunTest('erp sync: batch aborts on a nil item', TestBatchNilItemAborts);
  RunTest('erp sync: TObjectList overloads', TestListOverloads);
  RunTest('erp sync: company unchanged', TestCompanyUnchanged);
  RunTest('erp sync: company ambiguous', TestCompanyAmbiguous);
  RunTest('erp sync: company validation', TestCompanyValidation);
  RunTest('erp sync: company_exists looks up again', TestCompanyExistsRelookup);
  RunTest('erp sync: alias failure carries the company', TestCompanyAliasFailureCarriesCompany);
end;

end.
