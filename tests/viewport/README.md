# Mounted writer checks

Run `EXACT_ROOT=/path/to/pinned/exact bash tests/viewport/run.sh` with Swift, Bun and Rust as in [verification](../../docs/verification.md). This compiles the real entry and staged Contract, presses the mounted control nodes in Exact's iOS-mode runner with a synthetic data source, tests the actual TypeScript sources against a recording host, parses Apple Swift, and compiles the portable policy and disk tests. The disk probe uses disposable bytes and a Linux-only temporary Glibc import. It replaces the page directory with a file to force a failed save, retries, and reopens both archives. Native SDK type checking and touch delivery require a development Mac.

## Native acceptance

After `EXACT_ROOT=/path/to/exact bash scripts/run-ios.sh --smoke`, run the zoom probe on a fresh synthetic Simulator store.

```sh
cp tests/native/zoom.test.contract .exact/folio-ios/
cd .exact/folio-ios
EXACT_APP_DIR="$PWD" bun "$EXACT_ROOT/scripts/agent.mjs" ios --app "$PWD" --touch platform \
  --storage folio-zoom-check --reset-storage --test zoom.test.contract
```

On iPad, mark an off-center landmark, zoom around it, pan while zoomed, rotate and Fit. Verify ink alignment, 1–8× bounds and page-local views after undo and page switching. At fit, swipe left and right between saved pages. Try the same gesture with a second finger, during Pencil contact and settling, with palm contact, during an interrupted turn, and after a failed write. Expect no turn in those cases. Retry, then use a fresh swipe and verify the editable strokes after relaunch. Check VoiceOver targets and the edge gestures of iPadOS. Simulator keeps its existing single-finger drawing path and does not install the page contact observer.

The module uses the initial usable canvas size per mounted page, expanded for positive legacy ink extents. It keeps viewport state in memory. It does not infer persisted paper dimensions or rewrite drawing coordinates. The template underlay must use the same scale and offset. UIKit supplies focal zoom and direct-touch classification. Actual palm rejection and stroke delivery need physical verification.

## Staging and stale turns

Organizer preparation and the native feedback harness call `bash scripts/stage-viewport.sh` with the staged root. Include the same helper in future filename-based copies of the writer.

`StaleTurnCheck.swift` interrupts, cancels, resizes or switches A → B → A before selection and again during destination validation. All eight attempts must leave A selected. Fresh left and right turns each work once and both archives must survive reopening. On device, check that normal recognizer reset and the turn's own input lock allow a valid release, while removal or resize during loading prevents a turn.
