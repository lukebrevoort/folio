# Isolated ink editing

This experiment is disconnected from the writer. It changes no toolbar, canvas, page format, haptics or default notebook. It never reads or writes the system pasteboard. All examples use synthetic archives.

## Choice of editing boundary

[FolioInk](../modules/apple/FolioInk.swift) already constructs a PKLassoTool and a vector eraser. Native selection is a good candidate for familiar handles and platform behavior. The current delegate captures drawing changes as they arrive. That alone does not establish which callbacks form one finished move, how cancellation restores a preview or whether the clipboard stays private.

This slice instead uses a Folio-owned selection and one transaction per finished action. The PencilKit adapter translates a copy of each selected PKStroke with its existing [transform](https://developer.apple.com/documentation/pencilkit/pkstroke-swift.struct/transform), keeping the original paths and stroke order. Selection uses the center of each stroke's rendered bounds inside a closed polygon in page coordinates. It is an approximate whole-stroke rule. A long crossing stroke can be missed or included based on its center. Show the highlighted selection before accepting a drag.

## Contract

- Retain one editor for one store. Call open on every activation, including a return to the same page. Keep the returned handle. Each action consumes it. Retain the next handle or read active after a refusal. A stroke reference is a position **within that exact page revision and handle**. Never reuse offsets across an edit. No persistent stroke IDs are invented.
- Selection does not write ink. Preview outside the drawing. Send a single move in page units on completion. A pan, pinch takeover, interrupted drag or lost focus must consume the selection with pan or cancel before other work. A delayed completion using the old handle is refused.
- Copy keeps selected strokes in their original order in session memory. Cut publishes its clipboard only after persistence. Paste appends independent copies offset from their source in the active page. A copy survives page changes within one editor. Discard the editor at notebook close. No page is created or imported.
- The store actor performs the load, page/revision/byte check, transformation and commit without yielding. Failed writes consume the selection but preserve committed bytes, private clipboard and history. A failed ticket can leave a gap in revision numbers. Never infer a revision by adding one. An empty action does not write. Undo and redo write captured archive bytes with a new revision. This preserves exact **ink payloads**. Page envelopes change with the revision. PencilKit re-encoding itself is not presumed deterministic.
- History is in memory, capped at 32 prior archives per edited page. Reopen after an intervening revision drops obsolete history. Budget memory and eviction on real large drawings before exposing this UI.

## Integration order

1. First reconcile the transaction with the existing [InkPages](../modules/apple/InkPages.swift) writer and its one page-local history. The isolated harness has exclusive use of PageStore. It cannot observe outstanding prepared tickets or uncommitted canvas data. Do not run it beside the live writer. Require a settled canvas, no pending save and one serialized operation. Recheck the mounted page and editor generation on entry. On failure restore the exact pre-action drawing and do not publish a new undo entry.
2. Only then attach an explicit selection mode. Convert the polygon and drag through the current viewport to page coordinates. Recheck finite paper bounds before applying. Avoid recording programmatic redraws as new edits. Pan, pinch, palm, dismissal, page changes and cancellation must leave ink unchanged. A gesture already submitted for persistence has ended and cannot be canceled retroactively.
3. Expose same-page copy, cut and paste, then cross-page paste with the destination handle captured at user confirmation. Preserve a validated private source copy. Verify corrupted source and target, style, masks, clipping and per-page undo before enabling them.
4. Whole-stroke erasure uses the selected index set here. For precision erase, separately evaluate PencilKit's bitmap eraser on a temporary drawing. Commit the final masked or split drawing once per completed gesture, cancel back to the captured bytes, then rebuild the selection. Test partial strokes, split fragments, masks, pressure and undo on hardware. No precision erase, touch recognizer or system clipboard integration ships in this slice.

## Checks

Run `bash InkEditing/check.sh` as an ordinary non-root user with Swift 6.2.3. The write-failure case temporarily makes a synthetic directory read-only. Linux substitutes Glibc for Darwin in a temporary PageStore copy. The synthetic codec deliberately accepts noncanonical JSON to distinguish semantic equality from byte equality. On macOS with PencilKit the same command also checks a real pen's displacement and undo. Physical iPad tests must cover Pencil and finger interaction, two-finger navigation while selected, rotation, interruptions, stale callbacks, failed writes and offline reopen.
