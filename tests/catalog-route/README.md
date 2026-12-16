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

Run these with a Swift 6 toolchain, Bun, Python 3 and GNU timeout, as an
unprivileged Linux user. Both use private temporary data only.

```sh
bash tests/catalog-route/receiver/check.sh 5
bash tests/catalog-route/receiver/check.sh 6
```

The first builds Swift 5 language mode unoptimized. The second uses Swift 6
and optimization. To reproduce the missing receiver first, copy only the
`tests/catalog-route/receiver` directory into a clean export of the routing
parent and run the same commands. Both should fail at the two-notebook
assertion. The legacy host is a separate control in the passing runs.

The fixture calls the real `app.ts` with the Swift receiver over test-only
standard I/O. The catalog, reservations, positions, page files, locks, failed
save and Retry are real. Marks are synthetic opaque bytes. The test host
simulates surface attachment and settlement. New processes must recover
the exact page and bytes without carrying over pending edits or handles.
The shell and visual replay above still use their previous hosts.

## Receiver contract before Apple activation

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

The original nine-file package inventory had four required runtime inputs.
The receiver adds one. The Linux check links exactly these five source units.

| Module | Required sources | Other inventory |
|---|---|---|
| FolioLibrary | LibraryStore.swift, LibraryPlacement.swift | LibraryFind.swift and LibrarySearch.swift are unused here |
| FolioStorage | PageStore.swift | Share one module with the host |
| NotebookPages | NotebookPages.swift, CatalogReceiver.swift | One receiver per catalog root |

The three Package.swift manifests describe the build. The full packages
include the two search files. All ten inputs are inventoried separately.
Keep the eleven-file legacy wrapper unchanged until a catalog-aware Apple
adapter can use this same FolioStorage type in place of a second flat copy.
The adapter must supply a reproducible valid blank, attach a matching
surface, fence input and retain any refused capture. An old surface or a
JSON field cannot assert settlement. No Apple receiver is linked. Pages
cards show numbers and a selection marker only.
