# Public Library routing check

Run on Linux with the pinned clean Exact checkout, its local compiler and dependencies,
Bun 1.4.2, Python Playwright and Chromium. Keep the output outside the checkout.

```sh
bun test tests/bridge.test.mjs tests/catalog-route/route.test.mjs
python3 -IB verification/test_direct_ipad.py
CHROME=/usr/bin/chromium python3 -IB tests/catalog-route/run.py /tmp/folio-routing-proof
```

Use a fresh output directory. Add `--video` with Playwright's ffmpeg available.
The wrapper runs in its existing closed command fixture. The replay uses the staged
Contract files and the actual TS dispatch. A test-only module supplies scripted replies
intercepted in Chromium. There is no web canvas. A missing web modules/index.js is
expected for the iOS-only tag. The test checks emitted view props, visible controls and
requests. A fresh web document receives another scripted snapshot. Stroke counts,
save replies and reading positions are inputs. No ink, disk or device result follows.

## Receiver needed before activation

The public FolioInk module only supports the default notebook. Keep that host on the
legacy path. A compatible host must explicitly supply `state.catalog` with protocol
`folio-catalog/1`. Start in Library. Scope each fresh visit to one catalog generation,
including membership, placement and reading positions. Never reuse a visit on return.
The active writer must be the recent notebook. Only edit state, revision and canvas
readiness may change inside a visit. Both the before and current reads validate the
confirmed catalog. Refusing a Library action keeps its snapshot without re-entering
legacy startup. Use the exact request and response fields in `app.ts` and `flow.py`.

* Serialize `catalogAction` with writes. Revalidate the source visit, book, page,
  captured edit, exact decimal revision and destination before acting. Consume each
  serial once. Refusals keep the previous owner. Correlate `catalogState` reads with
  the requested phase, visit and serial. A Retry needs the actual committed edit.
* Create with NotebookPages.place against the displayed folder path and snapshot.
  Only an explicit first-page offer permits reserve and finish. Recover the same
  reservation after interruption. Store the selected page separately for each notebook.
* One catalog owner must supply the page writer and validate notebookId, pageId and
  visitId at canvas attachment, capture, detach and acknowledgement. Never pass a
  UUID catalog directory to the legacy orphan importer. Require settled pen input
  before transitions. Keep tool changes, management and swipe creation disabled.

The nine Swift package files in inputs.json are a separate source inventory.
The eleven-file wrapper still has the public default-notebook module. No catalog
receiver is linked. Pages cards show numbers and a selection marker only.
