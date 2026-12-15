# Notebook activation on the shared writer

The mounted Library uses `NotebookLibrary(canManage=false)`. A cover or Continue action sends an exact saved notebook and page pair. A missing position never selects a first page by inference. The writer stores successful catalog selections in `folio-library/reading-positions.plist`, separately from the catalog. The default notebook keeps its own index and page files. Its durable UUID lives in the reading positions file.

The writer queue validates the notebook UUID, page UUID, visit, decimal revision, pending edit and Pages ticket. The selected target and the original request travel back in the acknowledgment. Retry and history require the captured edit, its original revision and the exact receipt from `InkPages.savedRevision(for:)`. A new selection has a fresh visit even after a round trip. Pending ink blocks departure. Retry can only commit the captured edit on that page. If publication is uncertain, reopen to reconcile before requesting another page.

The shared writer mounts the #30 Pages organizer. Tap the page name, then a numbered tile. Only a committed file read by the active writer can supply an image or an explicit blank. Bind each tile to notebook, page, revision and the current grid. A failed read keeps Pages open. Dismiss or use a new tap after the ticket refreshes. The organizer's plus menu delegates one explicit blank page to the existing book owner. Catalog books use the store and session from one `NotebookPages.openVisit` at a time. A ticketed organizer Add and a final-page turn are distinct operations. Only the corresponding `PublishedBlank` permits the catalog writer to select a new page. The legacy importer never opens catalog storage.

The staged Swift queue accepts qualified test contacts only on Linux. A direct, fitted final-page release must match the canvas, visit and original edit. Its in-memory request waits for the queued save to finish before publication. A refused save consumes that request. A subsequent Retry saves ink only. An interrupted catalog write requires reconciliation. Do not infer the original intent or order from a receipt alone. There is no installed Apple swipe recognizer or web gesture command. Import, export and trash remain unavailable.

The writer rechecks the original canvas at dequeue and before committing a selection. The Linux regression changes the drawing while input is fenced, delays the delegate callback until after the reply, and compares Add, Open and Library with immediate and untouched controls. A changed source must stay selected until its edit is saved and a new action is issued. This cannot establish what iPadOS does if PencilKit changes the drawing only after the old view has disconnected.

The #95 palette and history share a revocable ticket. Each canvas has a distinct visit even when Undo replaces it on the same page. Tool changes are authoritative only after acknowledgment. Pen style persists and eraser mode is transient. Apple builds issue no control ticket until contact ordering and cancellation are qualified. A synthetic Linux host exercises the permitted path and a second unqualified host exercises refusal. Both still accept ordinary ink. The Swift thumbnail code bounds each PNG to 128 KiB and the image payload to 2 MiB. Previous and Next change a maximum of eleven previews at a time without changing the selection. The 50-page test uses maximum-size synthetic bytes and rechecks the last page. The Linux raster double returns distinct file markers and cannot demonstrate PencilKit rendering.

## Portable replay

Use the pinned Exact checkout, Bun 1.4.2, Rust 1.100.1, Swift 6.2.3, Chromium and Python Playwright. Run from a clean Linux checkout as a non-root user. The comparison starts at the isolated activation checkout with Ink #93, Library #96, Pages #92 and #94 and the shared wrapper #97. The current source adds Toolbar #95 and the saved-edit check from Ink #98.

```bash
set -euo pipefail
export EXACT_FEEDBACK=0 CARGO_NET_OFFLINE=true PYTHONDONTWRITEBYTECODE=1
test "$(git -C "$EXACT_ROOT" rev-parse HEAD)" = 26396c4acb2ac22328b0f72f84af28f460e73c75
proof=$(mktemp -d)
git log -1 --format='%H %T %P'
python3 -I -B scripts/ios_inputs.py --manifest > "$proof/inputs.json"
(cd verification && python3 -m unittest test_simulator_host \
  test_direct_ipad.DirectIPad.test_missing_input_never_reaches_host_or_native \
  test_direct_ipad.DirectIPad.test_both_wrappers_stage_the_same_sources)
bash scripts/check-exact.sh
bash tests/library/run.sh parse resume
bash tests/pen-toolbar/run.sh writer portable
bash tests/pages-organizer/run.sh portable
bash tests/writer-pages/run.sh
bash InkEditing/Tests/SavedEdit/run.sh -Onone
bash InkEditing/Tests/SavedEdit/run.sh -O
bash verification/ink-check.sh
bash NotebookPages/SwipeCheck/run.sh
bash NotebookPages/check.sh
bash NotebookPages/check.sh -c release
bash Viewport/Navigation/Tests/run.sh
bash InkEditing/Tests/Reopen/run.sh -Onone
FOLIO_SYNTHETIC_TRACE="$proof/trace.json" bash InkEditing/Tests/Reopen/run.sh -O
git worktree add --detach "$proof/before" 99b33ca9dbcc58f433d44f5542ade06ac15fcf61
python3 tests/activation/preview.py "$proof/before" "$proof/trace.json" "$proof/old"
python3 tests/activation/preview.py . "$proof/trace.json" "$proof/new"
```

The manifest covers authored bytes before the existing identity-only demo change. Both wrapper modes check every required input before admission. The Python tests use command doubles only. The Swift replay compiles every staged Swift source with the existing Linux host types and the Darwin import substitution. It creates two same-title catalog notebooks in different folders with synthetic readings and synthetic byte sequences for ink. Real temporary PageStore files, independent processes, write refusal, duplicate and delayed callbacks, stale replies, orphan exclusion and byte-identical neighbors are checked. The later default notebook must leave the catalog selection intact. Duplicate reading positions and conflicts with published pages, unlisted files and reservations must fail before changing an index, reading position, receipt or archive. Acquiring the existing writer locks can create empty lock markers.

The web replay projects those same states into each version of the Exact entry and TypeScript bridge. It changes only the fixture host check, omits the iOS-only view, and supplies synthetic native responses. It has no product or fixture drawing surface. Inspect the 1032 × 1376 light, default-text PNGs and their source receipts under `old` and `new`. No UI code or user data is copied from a native installation.

## Remaining combined gate

A fresh container has the default notebook. The read-only Library cannot create another book or assign an initial saved position. Multi-book acceptance needs two published notebooks and genuine saved positions from a separately authorized source. Do not seed the app using test files.

The existing native smoke scripts still target the previous toolbar and permanent New page affordance. Their selectors and assumptions about enabled actions need independent review before using this mount. On a separately approved, exact combined build, verify that Pencil input is visible and editable, that a refused save blocks switching, and that one fresh retry and one new page succeed. Return through Library to the other same-title book, then to the original first page. Fully quit and reopen, add a stroke and check the adjacent page and other notebook. Record the source, app identity, platform, timing and a scoped clip. Linux does not qualify Apple compilation, native touch, cold rendering or physical Pencil behavior.
