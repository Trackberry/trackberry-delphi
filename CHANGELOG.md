# Changelog

Each entry names the API version the release pins; a release that moves the pin to a new API version says "breaking" at the top.

## 0.1.0 (2026-12-06)

API version `2026-10-01`.

- First version: the models and API classes generated from the API's OpenAPI document with openapi-pascal (the commit in `openapi-pascal.version`), and `TTrackberryClient` on top with the token, the pinned `Trackberry-Version`, retries, automatic idempotency keys, `ETrackberryError` and its subclasses, `TTrackberryPager` for paged lists, `TTrackberryWebhook.Verify` and `IsSandbox`.
- Baseline: Delphi 10 Seattle and later, Free Pascal 3.2.2. Tested with Free Pascal 3.2.2 on Linux and Windows in CI (no compiler warning or hint allowed) and with Delphi 13 Community Edition on Windows before a release.
- Typed models: lists of objects are `TObjectList<T>` (owned by their parent), string enums are enumerated types with an unknown member plus a `<Property>Text` that keeps unlisted values, and dates are `TDateTime`/`TDate` with `<Property>Text` and `<Property>IsValid`.
- One generated unit per section of the API reference (`Trackberry.Api.Shipments`, ...); the runtime units are `Trackberry.Runtime.*`.
- `TNetHttpTransport` (`System.Net.HttpClient`) is the default transport on Delphi outside Windows, so FireMonkey and cross-platform programs work out of the box.
- Packages: `packages/delphi/TrackberryClient.dpk` (runtime-only, Windows, Delphi 10.4 and later), `packages/lazarus/trackberry.lpk`, Boss and Delphinus (compiler 30, Delphi 10 Seattle). `tools/DelphiCheck` compiles every Delphi-compilable unit in one build. `examples/VclDemo` is a VCL window that loads shipments on a worker thread.
- Not available yet: `upload_document` and `replace_document` (`multipart/form-data` bodies, which the generator does not support).
