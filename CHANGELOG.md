# Changelog

Each entry names the API version the release pins; a release that moves the pin to a new API version says "breaking" at the top.

## 0.3.0 (2026-12-26)

API version `2026-10-01`.

- ERP reservations: `ReserveShipmentForErp` sets a shipment aside before you enter it in the ERP, so that a second computer does not enter it too, and `ReleaseErpReservation` gives it back. `TRecordErpExportRequest` takes a `ReservationId`, which ends the reservation, and `TErpConsignment` and `TErpExport` have `Reservation`, the one that is open (`ReservationIsNull` when there is none). Reserving is optional.
- Also regenerated from the API as it is now: a warehouse's receiving hours, time zone, delivery instructions, transit times and unloading mode, `empty_return` on the free time summary and `audience` on share links.
- `examples/ErpWorker`: a reference ERP sync worker to copy (not part of the library). It runs the work poll and the dates poll against an ERP sandbox with a demo ERP kept in a JSON file, and covers a pending export after a crash, changes after import, validation errors reported in one call, shipments that wait for confirmation, and per-shipment failures that do not stop the rest. Tests in `tests/TestErpWorker.pas`.
- Fix: `examples/ErpPolling.dpr` and the README passed a self-made `Idempotency-Key` (`export-<id>-<figures version>`) to `RecordErpExport`. Trackberry keeps the first answer to a key for 24 hours, errors included, so such a key replays an old `erp_not_ready` or an old success. The example now passes none (the client gives each call its own key for its retries), and the README says to make one key per operation and keep it with the job.

## 0.2.0 (2026-12-06)

API version `2026-10-01`.

- `TTrackberryErpSync` (unit `Trackberry.ErpSync`): ERP sync helpers on top of `TTrackberryClient`. `SyncProduct` and `SyncProducts` bring a product in step with an ERP article (looked up by the ERP article and sub-article numbers, then by SKU), `SyncCompany` and `SyncCompanies` do the same for a customer or supplier (looked up by role and ERP code, then by code alone to catch a company with another role, with aliases added). Each looks the record up, creates it when missing, patches only what differs (never a company's roles or ERP code) and reports `esoCreated`, `esoUpdated`, `esoUnchanged` or `esoFailed`. Inputs are trimmed. An ambiguous lookup raises `ETrackberryAmbiguousLookupError` and a code that belongs to a company with another role raises `ETrackberryErpConflictError`; neither writes anything. The batch calls record validation, ambiguity and conflict errors and the 4xx errors about an item (other than 401, 403 and 429) on the item and go on; they abort on 401, 403, 429, 5xx, transport and JSON errors and on programming errors such as a nil item. Whitespace in inputs is trimmed and collapsed.

## 0.1.0 (2026-12-06)

API version `2026-10-01`.

- First version: the models and API classes generated from the API's OpenAPI document with openapi-pascal (the commit in `openapi-pascal.version`), and `TTrackberryClient` on top with the token, the pinned `Trackberry-Version`, retries, automatic idempotency keys, `ETrackberryError` and its subclasses, `TTrackberryPager` for paged lists, `TTrackberryWebhook.Verify` and `IsSandbox`.
- Baseline: Delphi 10 Seattle and later, Free Pascal 3.2.2. Tested with Free Pascal 3.2.2 on Linux and Windows in CI (no compiler warning or hint allowed) and with Delphi 13 Community Edition on Windows before a release.
- Typed models: lists of objects are `TObjectList<T>` (owned by their parent), string enums are enumerated types with an unknown member plus a `<Property>Text` that keeps unlisted values, and dates are `TDateTime`/`TDate` with `<Property>Text` and `<Property>IsValid`.
- One generated unit per section of the API reference (`Trackberry.Api.Shipments`, ...); the runtime units are `Trackberry.Runtime.*`.
- `TNetHttpTransport` (`System.Net.HttpClient`) is the default transport on Delphi outside Windows, so FireMonkey and cross-platform programs work out of the box.
- Packages: `packages/delphi/TrackberryClient.dpk` (runtime-only, Windows, Delphi 10.4 and later), `packages/lazarus/trackberry.lpk`, Boss and Delphinus (compiler 30, Delphi 10 Seattle). `tools/DelphiCheck` compiles every Delphi-compilable unit in one build. `examples/VclDemo` is a VCL window that loads shipments on a worker thread.
- Not available yet: `upload_document` and `replace_document` (`multipart/form-data` bodies, which the generator does not support).
