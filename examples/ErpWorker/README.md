# ERP sync worker

A reference ERP integration for Trackberry, to read and copy. It keeps an ERP in step with Trackberry's ERP sandbox and shows every case of the loop, not just the happy path. It is an example, not part of the library: nothing here is public API.

- `ErpWorker.Sync.pas`: the worker (`TErpWorker`): the work poll and the dates poll. Read this one top to bottom.
- `ErpWorker.Erp.pas`: `TErp`, the only part you replace, and `TErpRecord`, what the ERP holds for a shipment.
- `ErpWorker.DemoErp.pas`: a `TErp` that keeps its records in a JSON file, so the example runs with nothing installed.
- `ErpWorker.State.pas`, `ErpWorker.Files.pas`: the worker's own state file (cursors, shipments seen, shipments waiting) and the atomic file write.
- `ErpWorker.dpr`: the program.

The offline tests are in `tests/TestErpWorker.pas` and run with `scripts/test.sh`.

## Run it

You need the API token of an **ERP sandbox** organization, with the write scope. The program refuses to run against a live organization, because the demo ERP would mark real shipments as imported.

```
fpc -MDELPHIUNICODE -Fuexamples/ErpWorker -Fusrc -Fusrc/runtime -Fusrc/generated examples/ErpWorker/ErpWorker.dpr
TRACKBERRY_API_TOKEN=tb_... examples/ErpWorker/ErpWorker --once
```

Use `--once` first: both polls run once and the program exits (code 1 when a pass was cut short or a shipment failed, so a scheduler can notice). Without it the worker runs until Ctrl+C or SIGTERM: the work poll every 5 minutes, the dates poll every 30. It writes `erp-worker-state.json` and `demo-erp.json` in the current directory.

`TRACKBERRY_BASE_URL` points the program at another server, for a local mock when you test your own changes.

In Delphi, add the folder, `src`, `src\runtime` and `src\generated` to the unit search path.

## What to replace

`TErp` (see `ErpWorker.Erp.pas`): `Find`, `Validate`, `CreateRecord`, `UpdateRecord`, `UpdateDates` and `MarkRecorded`. Each write must be one transaction in your ERP. Everything else, the polling, the cursors, the retries, the calls to Trackberry, stays as it is.

## Try each case in the sandbox

The sandbox seeds a shipment for each case; their references start with `SBX-`. The list is newest first. What the first `--once` run does with each (the supplier decides most of it, so check against your sandbox):

| Reference | Trackberry status | First run |
| --- | --- | --- |
| `SBX-READY` | ready | imported and exported |
| `SBX-USD` | ready | imported and exported (its supplier has an ERP code) |
| `SBX-GROUPED`, `SBX-MIXED` | ready | no supplier: reported with `unknown_supplier` (the shipment becomes `erp_failed`) |
| `SBX-CHANGED`, `SBX-CORRECTED-PL` | changed_since_export | the ERP has no record: a warning, nothing created |
| `SBX-EXPORTED` | exported | not in the work poll; the dates poll ignores it (no record) |
| `SBX-FAILED` | erp_failed | not listed |
| `SBX-NOT-READY` | needs_review | not listed (its line without article numbers holds it back), so the worker never reaches `unknown_article` for it; check a shipment is `ready` before expecting that error |

Then change things and run `--once` again, with a sandbox simulation (`POST /shipments/{id}/simulations`, see the API reference):

- `eta_change` or `etd_change` on an imported shipment: the dates poll updates the ERP record.
- `port_change`: the port code and the destination's timezone change.
- `packing_list_correction`: a corrected packing list gives every line a new `packing_line_id`, so the worker removes the old lines and adds the new ones, then exports the new figures version. Under explicit sign-off the export answers `erp_not_ready` until an admin confirms the shipment: the worker keeps the shipment in its `waiting` set and tries again every pass.
- `sub_article_mapping`: gives a line without article numbers its sub-article. `SBX-NOT-READY` then becomes ready (under automatic sign-off only), but it has no supplier, so the next run reports `unknown_supplier` for it.

To start over, reset the sandbox's sample data in Trackberry AND delete both files (see Files below).

## Files

- `erp-worker-state.json` can be deleted while the ERP keeps its records: the worker then lists everything again and finds the records the ERP already has (they carry the shipment id). Imports are safe; date changes since the last dates poll are missed until the shipment changes again.
- `demo-erp.json` cannot: it IS the demo ERP. Deleting it forgets the shipments already exported, and the ones that changed since are then only warned about.
- A file that cannot be read, or whose content is not what the worker wrote (empty, `[]`, `{}`, a bad date), stops the program with a message naming it. Only a missing file means a first run.

## How failures are handled

- The worker keeps a `waiting` list in its state file: every shipment it starts on goes in just before it writes to the ERP, and comes out when the shipment is done. Every work pass looks at the whole list by id, because the server does not move a shipment's `updated_at` when an admin confirms its figures. That covers a shipment waiting for confirmation, a crash anywhere between writing the record and hearing back from Trackberry, and a failed try.
- One shipment never blocks the others: an error from Trackberry or from your `TErp` is logged with the shipment id and the shipment is tried again next pass, moved to the end of the list. The work cursor still advances when a pass finishes.
- A pass ends early, with its cursor where it was, on: a failed list, a 429 that outlived the client's retries, or three shipments in a row failing with 5xx, timeouts or network failures (Trackberry is down, not the shipment). A 401 or 403 stops the worker.
- `--once` exits 1 when a pass was cut short or a shipment failed. Waiting for confirmation and reported validation errors are not failures.
- Ctrl+C or SIGTERM ends the pass before the next shipment and exits 0; a second signal ends the process at once. While Trackberry is rate limiting or slow to answer, the stop first waits for the request in progress: up to three retries, with at most 5 seconds between them. A longer Retry-After ends the pass and the next pass tries again.
- A shipment read by id that was archived meanwhile is not imported, updated or exported: it is logged and, when the ERP has a record, flagged for a person. The same for one that Trackberry shows as exported when the ERP has no record of it.

## Limits

- One process per state file.
- Keep the machine's clock synchronized. The polls overlap by 5 minutes; a clock more than 5 minutes fast can miss a change.
- A shipment that is deleted or archived after the import is not noticed by the polls. While a shipment waits for sign-off its dates are not refreshed; they catch up once it is exported.
- Under explicit sign-off the ERP gets a correction before an admin confirms it. Agree with the customer whether `UpdateRecord` should wait for that.
- Agree the goods-receipt rule with the customer: after goods receipt, show changed quantities to a person instead of overwriting them (see the comment on `UpdateRecord`).
- The demo ERP reads its whole file on every call and is not for production.
- Writes are atomic against a crash of the process, not flushed against a power cut.
