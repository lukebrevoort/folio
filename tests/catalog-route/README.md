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

## File-backed receiver on Linux

Use Swift 6, Bun 1.4.2, Python 3 and GNU timeout as an unprivileged Linux user.
The app and all notebooks in these commands are disposable.

    bash tests/catalog-route/receiver/check.sh 5 staged
    bash tests/catalog-route/receiver/check.sh 6 staged

Both checks use the direct wrapper with closed command doubles. They compile
its flat Swift file set and a test-only host. A compile-only probe checks
the iOS session declaration and its nested self reference with Foundation
stand-ins for the drawing codec and context. Linux substitutes Glibc for
Darwin in a temporary PageStore copy. Swift 5 runs unoptimized and Swift 6
uses optimization. Omit the staged argument to test the package alone.
The actual TypeScript dispatch calls Swift over standard I/O. The marks,
archive validator, attachment and input fence are synthetic. The storage,
serial queue, save failures, reading positions and process restarts are real.
The browser command above continues to use scripted replies.

To reproduce the previous stage failure, copy only receiver/stage.py into
the same location on the parent and run it with a fresh destination. It
must report the four legacy files instead of the seven demo files. To
reproduce the unreadable archive advancing the position, use just the new
receiver/check.mjs on that parent and run the package check without staged.

## Receiver contract for the direct demo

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

The direct demo stages the seven shared app inputs plus exactly these
seven Swift sources. Exact compiles the top level of modules/apple as a
single module. The shared PageStore appears once.

| Source area | Swift files |
|---|---|
| FolioLibrary | LibraryStore.swift, LibraryPlacement.swift |
| Storage | PageStore.swift |
| NotebookPages | NotebookPages.swift, CatalogReceiver.swift |
| NotebookPages/Apple | CatalogAdapter.swift, CatalogModule.swift |

The three Package.swift files and two search files remain package-only.
The Simulator path retains its previous eleven inputs. The direct adapter
requires the Folio Demo ID and opens only CatalogDemo-v1 inside the app’s
data root. A failure cannot select the previous notebook. An existing
demo’s root-level notes are left alone and do not appear in this catalog.

The iOS-only view and PencilKit codec still need an Apple build and
physical verification. The input fence is for ordinary pen navigation.
It confers no eraser, history, color, width, swipe or management authority.
A revoked fence or closed session during decoding must preserve the old
position. A file replacement that has begun cannot be rolled back. Page
cards show numbers and a selection marker without ink thumbnails.

The view retirement check keeps a failed edit in the same running process.
A replacement must match the notebook, page and visit and attach before
Retry. A cold process sees only the last durable revision. Verify actual
view replacement during a refused write and after Retry on a device.
