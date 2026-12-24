# Trackberry for Delphi and Free Pascal

The official client for the [Trackberry API](https://trackberry.com/learn/docs), for Delphi 10 Seattle and later and Free Pascal 3.2.2: shipments, tracking, documents, packing lists, free time and ERP exports, with retries, idempotency keys, typed errors, paging and webhook verification built in.

The models and one API unit and class per section of the API reference are generated from the API's OpenAPI document (`openapi/openapi.json`) with [openapi-pascal](https://github.com/Trackberry/openapi-pascal). A thin hand-written layer on top (`Trackberry.Client`, `Trackberry.Webhooks`, `Trackberry.ErpSync`) sets the token, pins the API version, retries, and turns errors into exceptions. Method names are the operation names of the API reference: `list_shipments` is `ListShipments`, `record_erp_export` is `RecordErpExport`.

## Installation

Every route puts the same three folders on your compiler's unit search path (the library has no other dependencies):

```
src
src/runtime
src/generated
```

### GitHub release or git submodule

Download `trackberry-delphi-X.Y.Z.zip` from the [releases page](https://github.com/Trackberry/trackberry-delphi/releases) and unzip it, or add the repository as a submodule (`git submodule add https://github.com/Trackberry/trackberry-delphi libs/trackberry-delphi`, then check out a release tag). Then add the three folders:

- **Delphi 10 Seattle or later**: Project, Options, Delphi Compiler, Search path (or Tools, Options, Language, Delphi, Library, Library path for every project).
- **Free Pascal 3.2.2**: compile with `-MDELPHIUNICODE -Fusrc -Fusrc/runtime -Fusrc/generated` (the folders relative to where you unpacked the library).

### Delphi package (Windows)

`packages/delphi/TrackberryClient.dpk` (with `TrackberryClient.dproj`) is a runtime-only package that requires `rtl` and nothing else. Open the `.dproj` in Delphi 10.4 Sydney or later (it uses `{$LIBSUFFIX AUTO}`, so the file is named for the compiler, for example `TrackberryClient370.bpl` with Delphi 13), build it for Win32 and/or Win64, and add the `src`, `src/runtime` and `src/generated` folders to your project's search path (or add the three folders to the library path once). It contains every unit except `Trackberry.Runtime.Http.FpHttp`, which is Free Pascal only. `Trackberry.Runtime.Http.WinHttp` is Windows only (it stops the compile on any other target), so the package targets Win32 and Win64. On Delphi 10 Seattle to 10.3 Rio, skip the package and put the three source folders on the search path; the units themselves compile from Seattle. For macOS, iOS, Android and Linux (FireMonkey or console) skip the package too and put the three source folders on the search path: `DefaultTransport` then uses `Trackberry.Runtime.Http.NetHttp` (see Compilers and platforms).

### Boss

With [Boss](https://github.com/HashLoad/boss):

```sh
boss install github.com/Trackberry/trackberry-delphi
```

`boss.json` sets `mainsrc` to `src/`, and Boss walks that folder recursively, so all three folders reach the search path. Boss installs the latest tag; pin one with `boss install github.com/Trackberry/trackberry-delphi:0.1.0`.

### Delphinus

In the Delphi IDE, open Delphinus (Tools, Delphinus) and install "Trackberry API client" (Delphinus finds it through the badge below). `Delphinus.Install.json` copies `src` and adds the three folders to the search and browsing paths of the Win32 and Win64 platforms; there is no design-time package to compile.

[![Delphinus-Support](https://img.shields.io/badge/Delphinus-Support-blue)](https://github.com/Memnarch/Delphinus/wiki/Delphinus-Support)

### Lazarus

Open `packages/lazarus/trackberry.lpk` in Lazarus (Package, Open Package File) and add the package to your project's requirements, or build it from the command line with `lazbuild packages/lazarus/trackberry.lpk`. It depends on FCL only, not the LCL. Add `trackberry` under Project, Project Inspector, Required Packages, and the package's output folder (the compiled units) is on your project's unit path.

### Compilers and platforms

- **Delphi 10 Seattle or later, Windows**: HTTPS goes through WinHTTP and the operating system's certificates, no extra DLLs.
- **Delphi 10 Seattle or later, macOS, iOS, Android and Linux (FireMonkey and cross-platform)**: `DefaultTransport` returns `TNetHttpTransport` (unit `Trackberry.Runtime.Http.NetHttp`), built on `System.Net.HttpClient`, so TLS, certificates and proxy settings come from the platform. It also works on Windows if you create it yourself (`Options.Transport := TNetHttpTransport.Create`, with `Trackberry.Runtime.Http.NetHttp` in your `uses`; you then free it). Its connect and response timeouts need Delphi 10.1 Berlin or later; on Seattle the platform default applies.
- **Free Pascal 3.2.2**: on Windows HTTPS goes through WinHTTP. On Linux and macOS it uses `fphttpclient` with OpenSSL 3 (`libssl.so.3` / `libcrypto.so.3`, package `libssl3` on current distributions; on macOS `brew install openssl@3`), loaded at run time. Certificates and host names are verified against the system store.

Tested with Free Pascal 3.2.2 on Linux and Windows in CI, with every compiler warning and hint treated as a failure. Delphi is not in CI: before each release the library is compiled with Delphi 13 Community Edition on Windows (see Development, "Delphi compile check"), and the sources follow the dialect rules both compilers accept.

The library uses generics (`TObjectList<T>`, `TArray<T>`) but no anonymous methods, inline variables or record methods, so the same sources build with Delphi 10 Seattle and Free Pascal 3.2.2. RTL units are named with their scope on Delphi and without it on Free Pascal (`{$IFDEF FPC} SysUtils {$ELSE} System.SysUtils {$ENDIF}` in a `uses` clause), and the runtime units are called `Trackberry.Runtime.*` so they cannot clash with another SDK's runtime in the same project.

## Quick start

```pascal
uses
  SysUtils, Trackberry.Models, Trackberry.Api.Shipments, Trackberry.Client;

var
  Client: TTrackberryClient;
  Page: TListShipmentsResponse;
  I: Integer;
begin
  Client := TTrackberryClient.Create('tb_...');  // '' reads TRACKBERRY_API_TOKEN
  try
    Page := Client.Shipments.ListShipments;
    try
      for I := 0 to Page.Data.Count - 1 do
        WriteLn(Page.Data[I].Id, ' ', Page.Data[I].Reference);
    finally
      Page.Free;
    end;
  finally
    Client.Free;
  end;
end;
```

The client has one property per section of the API reference: `Shipments`, `ShipmentActions`, `Documents`, `Companies`, `AlertsAndChecks`, `FreeTime`, `PackingLines`, `Webhooks` and so on, each a generated `TTrackberry<Section>Api`. The generated code is split the same way: one unit per section, `Trackberry.Api.<Section>` (`Trackberry.Api.Shipments` holds `TTrackberryShipmentsApi` and the `Params` classes of its operations), next to the one models unit `Trackberry.Models`. Put in your `uses` clause the units of the sections you call, plus `Trackberry.Models`. Rules for the generated methods:

- Path parameters and required query parameters are positional. Optional ones are properties of a `T<Operation>Params` object you create, set and free yourself (pass nothing, or `nil`, for none). A property is sent only when you set it.
- A request body is the model instance; you keep ownership of it.
- The result is a model instance you free, a `TJsonNode` when the response has no named shape, nothing for a 204, and `TBytes` for a file download.
- A null in a response is `<Property>IsNull`, and absence is `Has<Property>`.
- A list of objects is a `TObjectList<TFoo>` that its parent owns (free the page, not the list); a list of scalars is a `TArray<string>`, `TArray<Int64>`, ...

### Enums and dates

A string enum is a Pascal enumerated type with an unknown member first, plus the raw text next to it, so a value the library does not know yet is neither lost nor an error:

```pascal
if Shipment.Status = ssArrived then
  WriteLn('arrived');
if Shipment.Status = ssUnknown then
  WriteLn('a status this version does not know: ', Shipment.StatusText);
Shipment.Status := ssInTransit;            // also sets StatusText to 'in_transit'
WriteLn(ShipmentStatusToText(ssArrived));  // 'arrived'
```

Query parameters of an enum type take the enum (`Params.Archived := lsaAny`) and are left out while they are the unknown member.

A `date-time` property is a `TDateTime` in UTC and a `date` a `TDate`; each comes with `<Property>Text` (the text as the API sent it) and `<Property>IsValid`:

```pascal
if Shipment.EtaIsValid then
  WriteLn('ETA ', DateTimeToStr(Shipment.Eta), ' UTC')
else
  WriteLn('ETA not readable: ', Shipment.EtaText);
Shipment.Eta := EncodeDate(2026, 12, 24) + EncodeTime(8, 0, 0, 0);  // ToJson writes 2026-12-24T08:00:00Z
```

A text that is not an ISO 8601 date keeps its text, reads as 0 with `IsValid` False, and is written back unchanged. `FormatIso8601` and `TryParseIso8601` (unit `Trackberry.Runtime.Types`) convert for your own code.

### Reserving a shipment for the ERP

If the import runs in more than one place, reserve the shipment before you read its consignment. Only the caller that gets an answer enters it. The others get an `ETrackberryInvalidRequestError`: `already_reserved` while somebody has it, `already_exported` once the import is recorded. Do not enter the shipment on any error.

```pascal
Body := TReserveShipmentForErpRequest.Create;
Params := TReserveShipmentForErpParams.Create;
try
  Body.Holder := 'OFFICE-PC-2';         // shown to people, and to whoever tries next
  Params.IdempotencyKey := AttemptKey;  // a new GUID for this attempt, stored before the call
  Reservation := Client.ShipmentActions.ReserveShipmentForErp(ShipmentId, Body, Params);
  try
    ReservationId := Reservation.Id;
  finally
    Reservation.Free;
  end;
finally
  Params.Free;
  Body.Free;
end;
```

Then:

1. Read the consignment. `ReservationIsNull` must be False and `Reservation.Id` yours, and its review status and exported date say whether to create a record in the ERP or update one.
2. Read it again just before saving. Do not save when the reservation is not yours any more (a person can release it in Trackberry), when somebody else recorded an export, or when the figures version changed.
3. Save in the ERP and record the export with `Body.ReservationId` set, which ends the reservation. If the export's answer still has a reservation, somebody else is entering the shipment too.

When the ERP does not have the shipment after all, call `ReleaseErpReservation(ShipmentId, ReservationId)`. When you do not know whether the ERP saved it, keep the reservation until somebody has looked: it does not run out.

Make a new idempotency key for each attempt, store it before the call, and send it again only to repeat a call whose answer was lost, for example after a crash. Without it, the next run is refused with `already_reserved` by its own reservation. Never build the key from the shipment: two computers with the same key would both get an answer. When a repeat is refused with `reservation_ended`, look in the ERP before you reserve again with a new key.

### Examples

[`examples/ErpPolling.dpr`](examples/ErpPolling.dpr) is an ERP import loop as a program: it lists the shipments ready for the ERP, reads each one as an ERP consignment, and records the export. [`examples/ErpWorker`](examples/ErpWorker) is the same loop as a worker you can copy, with every case of it (a pending export after a crash, changes after import, validation errors, a dates poll, shipments that wait for confirmation) and offline tests; start there for a real integration. Neither reserves shipments: run one copy, or add the reservation. [`examples/VclDemo`](examples/VclDemo) is a small VCL window (Delphi only, not built in CI) that loads the shipments on a worker thread and shows reference, status and ETA; open `VclDemo.dproj` in Delphi.

`upload_document` and `replace_document` take `multipart/form-data`, which the generator does not support yet, so they have no method here. Every other operation does.

### Options

```pascal
var
  Options: TTrackberryOptions;
  Client: TTrackberryClient;
begin
  Options := TTrackberryOptions.Create;
  try
    Options.ApiToken := 'tb_...';            // default: TRACKBERRY_API_TOKEN
    Options.ApiVersion := '2026-10-01';      // default: TrackberryApiVersion; '' sends none
    Options.MaxRetries := 3;                 // default 3; 0 turns retries off
    Options.MaxRetryDelayMs := 30000;        // default 30 seconds
    Options.TimeoutMs := 100000;             // per try, default 100 seconds
    Options.BaseUrl := 'https://trackberry.com/api/v1';
    Client := TTrackberryClient.CreateWithOptions(Options);
  finally
    Options.Free;  // the client copied what it needs
  end;
  ...
```

`Options.Transport` replaces the HTTP layer (a proxy, custom TLS settings, tests): any `THttpTransport` from `Trackberry.Runtime.Http`. The client does not free a transport you give it; without one it makes the default (WinHTTP, `fphttpclient`, or `System.Net.HttpClient` on Delphi outside Windows) and frees it with the client.

The token is trimmed (a token read from a file often ends in a newline) and must not contain spaces or control characters. The client keeps it in one private field and sends it only as `Authorization: Bearer`; it never appears in `Client.Options`, in exception messages, or in the `User-Agent`.

A client is not verified for concurrent use: use one per thread unless your transport is thread-safe.

## API version

Every request carries `Trackberry-Version`: by default `TrackberryApiVersion`, the version this release was generated from. Answers keep the shape the library was built for even after your organization's pin moves forward in settings. Set `Options.ApiVersion` to send another, or to `''` to get the organization's pinned version. A generated `Params` object's `TrackberryVersion` overrides it for one call.

## Errors

An answer outside 2xx raises an `ETrackberryError`, after any retries. It carries `StatusCode`, `ErrorType`, `Code`, `Message`, `Param`, `RequestId` (the `X-Request-Id` to quote to support), `RetryAfterMs` (-1 when the answer had no `Retry-After`), `ResponseBody` and `Headers`. Branch on `Code`, show the message to people. Codes the library does not know yet arrive as they are. Fields the answer did not carry are `''`.

| Exception | When |
| --- | --- |
| `ETrackberryAuthenticationError` | 401: missing, malformed, revoked or expired token |
| `ETrackberryPermissionError` | 403: a read token writing (`insufficient_scope`), billing |
| `ETrackberryNotFoundError` | 404: no such object in the token's organization |
| `ETrackberryInvalidRequestError` | 400, 409, 422: the request cannot be done as sent; `Param` names the culprit |
| `ETrackberryIdempotencyError` | an `ETrackberryInvalidRequestError` about the `Idempotency-Key` (see below) |
| `ETrackberryRateLimitError` | 429 once the retries are spent; wait `RetryAfterMs` |
| `ETrackberryError` | anything else, a 5xx included |

They are all descendants of `EApiError` from `Trackberry.Runtime.Client`. When the body is not the API's error body (a proxy's error page), the status picks the class.

```pascal
try
  Recorded := Client.ShipmentActions.RecordErpExport(Id, Body);
  Recorded.Free;
except
  on E: ETrackberryInvalidRequestError do
    if E.Code = 'unknown_figures_version' then
      WriteLn('The figures changed while importing: import again on the next poll.')
    else
      raise;
  on E: ETrackberryNotFoundError do
    WriteLn(E.ErrorMessage, ' (request ', E.RequestId, ')');
end;
```

Free Pascal stores `Exception.Message` as an `AnsiString`, which loses characters outside the system code page. `E.ErrorMessage` holds the same text as a `UnicodeString` on both compilers: show that one to people.

A network failure after the retries surfaces as `EHttpTransportError` (from `Trackberry.Runtime.Http`; `IsTimeout` tells a timeout apart), a try that took longer than `TimeoutMs` included.

## Retries and idempotency

The client retries on 429, 502, 503, 504, a connection failure or timeout, and a 409 `idempotency_key_in_progress` (the first request with that key is still running). It waits as long as `Retry-After` says when the answer has it, and otherwise backs off exponentially with full jitter (a random wait up to 0.5 s, 1 s, then 2 s, capped at `MaxRetryDelayMs`). Three retries by default. A `Retry-After` longer than `MaxRetryDelayMs` is not waited for: the exception is raised with `RetryAfterMs` set.

A `GET` is always retried. A write is retried only when it carries an `Idempotency-Key`, which makes the retry safe: the API answers a repeat with the first answer instead of doing the write twice. So the client gives every write a random UUID key, the same one for all its retries, unless you pass your own in the call's `Params`:

```pascal
// One key per operation, made ONCE when the job is created and stored with it (here a field of
// the job). Every retry of that job, also after a restart, passes the same key.
procedure TNoteJob.Send(Client: TTrackberryClient);
var
  Body: TAppendShipmentNoteRequest;
  Params: TAppendShipmentNoteParams;
  Notes: TShipmentNotes;
begin
  Body := TAppendShipmentNoteRequest.Create;
  Params := TAppendShipmentNoteParams.Create;
  try
    Body.Text := Text;
    Params.IdempotencyKey := Key;  // Key was set when the job was created, e.g. from a new GUID
    Notes := Client.ShipmentNotes.AppendShipmentNote(ShipmentId, Body, Params);
    Notes.Free;
  finally
    Params.Free;
    Body.Free;
  end;
end;
```

Do not make up a key for `RecordErpExport` from the shipment and the figures version (`export-<id>-<version>`). The API keeps the first answer to a key for 24 hours, errors included, so such a key would keep replaying `erp_not_ready` after a person confirmed the shipment, and would replay an old success when the figures go from A to B and back to A. `RecordErpExport` is safe to repeat as it is (an exported shipment answers the same), and the client already gives every call a key of its own for its own retries.

Two operations handle the key their own way (shared by the organization's tokens, no `Idempotent-Replayed` header) and get no automatic key (`upload_document` does too, but has no method here yet): `TrackShipment` (the key is a required argument; an empty one raises `EArgumentException`) and `SimulateShipmentEvent`. Two more keep the key on the delivery they make, for 30 days: `SendWebhookTestEvent` and `RedeliverWebhookDelivery`. They do get an automatic key, which only makes their own retries safe. `SimulateShipmentEvent` without a key is sent once. A key reused with a different request raises an `ETrackberryIdempotencyError` with code `idempotency_key_reused`; an answer too large to keep raises one with code `idempotency_response_too_large` and the object's URL in `E.Location`.

## Paging

Free Pascal 3.2.2 has no anonymous methods, so paging is a plain loop with a `TTrackberryPager` that does the bookkeeping: it remembers the last item's id (a tariff's `key`) as the cursor, says whether another page follows, and stops a list that cannot make progress (`has_more` with no item, or a page ending on the same item twice) with an `ETrackberryPagingError` rather than looping forever.

```pascal
Pager := TTrackberryPager.Create;
Params := TListCompaniesParams.Create;
try
  Params.Q := 'fruit';
  repeat
    if Pager.HasCursor then
      Params.StartingAfter := Pager.Cursor;
    Page := Client.Companies.ListCompanies(Params);
    try
      for I := 0 to Page.Data.Count - 1 do
        WriteLn(Page.Data[I].Name);
      More := Pager.Advance(Page);  // call it before freeing the page
    finally
      Page.Free;
    end;
  until not More;
finally
  Params.Free;
  Pager.Free;
end;
```

`Advance` has one overload for every operation that takes `starting_after`: shipments, pending shipments, messages, share links, import reports, companies, alerts, checks, warehouses, closures, labels, automation runs, carrier free times, free time rules and tariffs, held emails, products, purchase orders, expected shipments and webhook deliveries. Leave the loop early with `Break`; only the pages you read are fetched. One pager per list you walk.

## Keeping articles and customers in sync

`TTrackberryErpSync` (unit `Trackberry.ErpSync`) keeps Trackberry's products and companies in step with an ERP. One call per record looks it up by its ERP key, creates it when it is missing and sends only the fields that differ when it is there, so you can run it on every export of the ERP: a second run with the same data sends nothing. All requests go through your `TTrackberryClient`, so retries, the automatic `Idempotency-Key` and the typed errors apply.

```pascal
uses
  SysUtils, Trackberry.Client, Trackberry.ErpSync, Trackberry.Runtime.Types;

var
  Sync: TTrackberryErpSync;
  Article: TErpProduct;
  Customer: TErpCompany;
  Product: TErpProductSyncResult;
  Company: TErpCompanySyncResults;
begin
  Sync := TTrackberryErpSync.Create(Client);  // the client is yours to free
  try
    Article := TErpProduct.Create;
    Customer := TErpCompany.Create;
    try
      Article.Sku := 'AVO-4';
      Article.Description := 'Hass avocado, 4 kg box';
      Article.ErpArticleNumber := '11049';
      Article.ErpSubArticleNumber := '21';
      Article.Produce := 'avocado';  // the English name in lower case
      Article.Variety := 'Hass';
      Article.PackFormat := '4 kg';
      Article.OriginCountry := 'PE';  // the ISO code, not "Peru"

      Product := Sync.SyncProduct(Article);  // raises on a failure
      try
        case Product.Outcome of
          esoCreated: WriteLn('created ', Product.Product.Id);
          esoUpdated: WriteLn('updated ', Product.Product.Id);
          esoUnchanged: WriteLn('already in step');
        end;
      finally
        Product.Free;
      end;

      Customer.ErpCode := 'C-1001';
      Customer.Name := 'Acme Produce';
      Customer.Country := 'ES';
      SetLength(Customer.Aliases, 1);
      Customer.Aliases[0] := 'Acme Produce S.L.';

      Company := Sync.SyncCompanies([Customer]);  // one result per item, failures included
      try
        if Company[0].Outcome = esoFailed then
          WriteLn(Company[0].Key, ': ', ErrorMessage(Company[0].Error));
      finally
        Company.Free;
      end;
    finally
      Article.Free;
      Customer.Free;
    end;
  finally
    Sync.Free;
  end;
end;
```

Inputs are trimmed, runs of whitespace (a no-break space included) inside them are collapsed to one space, as the API does, and an empty or whitespace-only string counts as null. Products are found by the ERP article and sub-article numbers when the item has both (strings), then by `Sku` when the numbers find nothing and a `Sku` is set, else by `Sku` alone; one number without the other is invalid. Companies are found by `Role` (default `ercCustomer`; use `ercSupplier` for suppliers) and `ErpCode`; an ERP code is unique in the organization and matches any of a company's codes. The lookup never filters on status, so a discontinued product is found too. When a lookup matches more than one record the sync does not guess: it writes nothing and raises `ETrackberryAmbiguousLookupError`, whose `Ids` name the matches.

What a sync does:

- A missing product is created (a missing `Sku` is a local `ETrackberryValidationError`); with ERP numbers all five attributes and `Organic` are sent, nulls included, because the API requires them. A missing product with `Discontinued := True` is not created and comes back `esoUnchanged` with no product. If the create answers `product_exists` (a product exists under that `Sku`, for instance one made by another process), the sync looks the `Sku` up and carries on with the product it finds, if there is exactly one; otherwise the item fails with that error.
- An existing product gets a PATCH with only the differing fields. An empty `Sku`, `Description` or `Unit_` leaves the stored value alone. With ERP numbers, the five attributes and `Organic` are authoritative: an empty one clears the stored value (without them, empty leaves it alone), and when the PATCH gives ERP numbers to a product that has none, or other ones, all five attributes and `Organic` are sent with them, as the API requires. ERP numbers, `Produce` and `OriginCountry` compare without regard to case. Send the forms the API stores, or every run reports `esoUpdated`: `Produce` as the English lower-case name, `OriginCountry` as the ISO code (`PE`, not `Peru`; `UK` is stored as `GB`), `PackFormat` as the API returns it (the server compares packs by weight, so `6000 g` equals `6 kg`, but this helper compares the text). `Discontinued` flags the product, and `False` reinstates a discontinued one.
- A missing company is created with the role you gave, then its aliases are added. When the role lookup finds nothing, the code is looked up once more without a role: a company found that way (a supplier, a company with no roles, your own company) is neither created nor changed, and the item fails with `ETrackberryErpConflictError`, which names it. An existing company gets its `Name` and `Country` patched when they differ, never its roles and never its `ErpCode` (the lookup ignores case and the API keeps the stored spelling). Aliases are only ever added: one that equals the name or an alias the company has, after lower-casing and dropping everything but Unicode letters and digits, is skipped, (a decomposed spelling, with a combining accent, is not folded into the composed one: it costs one no-op alias request and stays `esoUnchanged`), and an alias counts as a change (`esoUpdated`) only when the company's aliases grew, because the API folds legal-form spellings (`S.L.` and `Sociedad Limitada`) and answers unchanged.
- A company Trackberry already knows from documents, but without this ERP code, is not found by the code, so the create fails with `company_exists`, whose message names the existing company. Set its ERP code once, in Trackberry or with `Client.Companies.UpdateCompany`, and later runs find it.

`SyncProduct` and `SyncCompany` raise on any failure. `SyncProducts` and `SyncCompanies` process the items one after the other and return one result per item in order. They record the failure on the item (`esoFailed`, the exception in `Error`) and go on for the errors about that item: a 4xx from the client other than 401, 403 and 429, `ETrackberryValidationError`, `ETrackberryAmbiguousLookupError` and `ETrackberryErpConflictError`. A result that failed on a write still carries the product or company found or written. They abort the batch, free the results so far and raise, for an authentication (401), permission (403) or rate-limit (429) error, a 5xx, a transport error or timeout left after the client's retries, a malformed answer (JSON error) and a programming error such as a nil item. Running again is safe: the helpers only send what differs. `Item` and `Key` of a result map it back to the input.

Memory: you own the items and the client. A result owns its `Product` or `Company` and its `Error`, so free the result (or the list the batch calls return, which owns its results). A result's `Item` is a reference to your item, valid for as long as you keep the item.

## Webhooks

Verify a delivery before acting on it, with the raw body exactly as received:

```pascal
uses
  Trackberry.Webhooks;

var
  Event: TTrackberryWebhookEvent;
begin
  try
    Event := TTrackberryWebhook.Verify(Body, WebhookId, WebhookTimestamp, WebhookSignature, 'whsec_...');
  except
    on ETrackberryWebhookError do
    begin
      // answer 400
      Exit;
    end;
  end;
  try
    if Event.HasTest and Event.Test then
      Exit;  // a test delivery from settings: its data is made up, do not act on it
    if Event.EventType = 'shipment.erp_ready' then
      WriteLn(Event.Data.Find('object').Find('id').AsString, ' is ready');
  finally
    Event.Free;
  end;
end;
```

`Verify` checks the Standard Webhooks signature (`webhook-id`, `webhook-timestamp`, `webhook-signature`; HMAC-SHA256 keyed with the secret after `whsec_`, several `v1,` signatures separated by spaces, compared in constant time) and refuses a timestamp more than 5 minutes from now (an optional last argument changes the tolerance, in seconds). Overloads take the body as a `string` or as `TBytes`, and the three header values separately or as a `THttpHeaders` (names are matched case-insensitively). It returns the event: `Id` (use it to drop duplicate deliveries), `EventType`, `ApiVersion`, `CreatedAt` (when `HasCreatedAt`), `Livemode` and `Test` (when `HasLivemode` / `HasTest`), `Json` (the whole event) and `Data`. `TTrackberryWebhook.Sign` makes a valid signature for tests of your own endpoint.

The API description has no named models for webhook events, so `Data` is a `TJsonNode`; the generated models can read the objects inside it (`TShipment.FromJson(Event.Data.Find('object'))`). A webhook speaks the API version your organization is pinned to, not the library's: read it defensively.

## Sandbox

```pascal
if Client.IsSandbox then
  WriteLn('This token belongs to a sandbox organization.');
```

`IsSandbox` reads `sandbox` from `get_organization` once and remembers it (a failed call is not remembered). In a sandbox, `Client.ErpSandbox.SimulateShipmentEvent` makes things happen to a shipment (a new ETA, a corrected packing list) so you can see what your integration does; webhook events from a sandbox have `Livemode` false and come with a `Trackberry-Sandbox: true` header.

## Files

`DownloadDocumentFile` and `DownloadClaimPack` return the file's bytes (`TBytes`).

## Development

```
openapi/openapi.json     the spec snapshot the client is generated from
openapi-pascal.version   the openapi-pascal commit the generator and the runtime come from
bin/regenerate           the only way src/generated and src/runtime change
src/runtime/             Trackberry.Runtime.* units: JSON, HTTP, retries, hashing (vendored, never edited by hand)
src/generated/           Trackberry.Models and Trackberry.Api.<Section> (generated, never edited by hand)
src/                     Trackberry.Client, Trackberry.Webhooks and Trackberry.ErpSync (hand-written)
tests/                   unit tests with a fake transport, and the Prism smoke tests
examples/                ErpPolling and ErpWorker (compiled in CI) and VclDemo (Delphi only)
packages/                the Lazarus (.lpk) and Delphi (.dpk) packages
tools/DelphiCheck/       a program that compiles every Delphi-compilable unit, for the release check
prism/                   the pinned Prism mock server
```

Dialect rules for hand-written library code (from openapi-pascal's `CONTRACT.md`): `{$MODE DELPHIUNICODE}` on Free Pascal; generics are fine; no anonymous methods, inline variables or record methods; RTL units in a conditional `uses` clause (`{$IFDEF FPC} SysUtils {$ELSE} System.SysUtils {$ENDIF}`); text for exceptions through `ErrorText` and `ErrorMessage` and numbers through `Int64ToText` (unit `Trackberry.Runtime.Types`), since Free Pascal's `Exception.Create`, `IntToStr` and `FormatDateTime` use `AnsiString`; and ASCII-only source files (write other characters as `#$00E9`). The Delphi-only examples (`examples/VclDemo`) may use anonymous methods.

```sh
scripts/test.sh            # needs Free Pascal 3.2.2; compiles with heaptrc and fails on a leak, a warning or a hint

# The smoke tests, against a mock of the spec that answers with its examples (Node 22 or later):
npm ci --prefix prism --ignore-scripts
node prism/node_modules/@stoplight/prism-cli/dist/index.js mock --host 127.0.0.1 --port 4010 openapi/openapi.json &
TRACKBERRY_BASE_URL=http://127.0.0.1:4010 scripts/test.sh
```

### Delphi compile check

CI cannot compile Delphi code. Before each release, open `tools/DelphiCheck/DelphiCheck.dproj` in Delphi 13 Community Edition (or any Delphi from 10 Seattle) on Windows and build it for Win32 and Win64 (Project, Build, once per platform; or `msbuild DelphiCheck.dproj /t:Build /p:Config=Release /p:Platform=Win64` from a RAD Studio command prompt). The program does nothing when run: it lists every unit of `src`, `src/runtime` (except the Free Pascal only `Trackberry.Runtime.Http.FpHttp`) and `src/generated` in its `uses` clause, so one build compiles all of them. Expect no errors and no warnings. Then build `packages/delphi/TrackberryClient.dproj` and `examples/VclDemo/VclDemo.dproj` the same way.

### Regenerating

```sh
bin/regenerate
```

clones [openapi-pascal](https://github.com/Trackberry/openapi-pascal) at the commit in `openapi-pascal.version` (or uses `OPENAPI_PASCAL_DIR=/path/to/checkout`, which must be at that commit), writes its runtime into `src/runtime` under the `Trackberry.Runtime` namespace (`openapi-pascal runtime --namespace Trackberry.Runtime`), and regenerates `src/generated` from `openapi/openapi.json` (`--unit-prefix Trackberry --runtime-namespace Trackberry.Runtime`). It needs git and Ruby (CI uses 4.0). CI runs it and fails on any difference, so never edit those two folders by hand. A spec change arrives as a pull request that updates `openapi/`, runs `bin/regenerate`, and commits the result; moving to a newer generator is a change of `openapi-pascal.version` the same way.

## Releasing

Versions follow [semantic versioning](https://semver.org/); tags are `vX.Y.Z`. To release:

1. Bump the version in `TrackberrySdkVersion` (`src/Trackberry.Client.pas`), `boss.json`, `packages/lazarus/trackberry.lpk` (Major, Minor, Release) and, if it has a `version` field, `Delphinus.Info.json`. Add a `## X.Y.Z` section at the top of `CHANGELOG.md`.
2. Run `scripts/check-version.sh`: it fails when any of them disagree. CI runs it on every push. Run the Delphi compile check above.
3. Merge to `main`.
4. Tag the merge commit and push the tag: `git tag vX.Y.Z && git push origin vX.Y.Z`.

The tag runs the release workflow: the full CI (Linux and Windows, Prism smoke tests, the regenerate check), then `scripts/check-version.sh vX.Y.Z`, then a GitHub release with `trackberry-delphi-X.Y.Z.zip` (`src`, `examples`, `packages`, `tools`, `boss.json`, the Delphinus files, README, LICENSE and CHANGELOG) and that version's CHANGELOG section as the notes. Boss and Delphinus read the tag from GitHub, so there is no registry step.

## Licence

MIT, see [LICENSE](LICENSE).
