# Changelog

Each entry names the API version the release pins; a release that moves the pin to a new API version says "breaking" at the top.

## 0.1.0 (unreleased)

API version `2026-10-01`.

- First version: the models and API classes generated from the API's OpenAPI document with openapi-pascal (commit `0bb7281`), and `TTrackberryClient` on top with the token, the pinned `Trackberry-Version`, retries, automatic idempotency keys, `ETrackberryError` and its subclasses, `TTrackberryPager` for paged lists, `TTrackberryWebhook.Verify` and `IsSandbox`.
- Not available yet: `upload_document` and `replace_document` (`multipart/form-data` bodies, which the generator does not support).
