# Lasso in the notebook writer

Tap **Lasso** beside Undo, loop the marks you want and drag inside the dashed box. Selection uses each stroke’s rendered center. A crossing line with its center outside stays in place. **Copy** leaves the drawing unchanged. **Cut** removes the selected strokes in one undoable edit. Both keep the original strokes in this open notebook’s memory. Tap **Done**, change pages and choose **Lasso** again to **Paste** on another page. Paste offsets the group and selects it for dragging. Closing the writer clears the clipboard. **Done** returns to the previous drawing tool.

The existing paper and the Exact input layer share a rectangle. Exact owns the lasso contact only when the writer publishes a ticket for a mounted, idle canvas with PencilKit input disabled. The token covers the notebook, page, visit, canvas, revision, drawing and viewport. A replacement invalidates it. No path samples or selection tokens go to disk.

The ordinary app source dispatches the captured book, visit, page, revision, ticket and path to the existing serial writer. Move, Cut and Paste each stage one page edit, paint it on the same canvas and persist through the existing queue. Selection, Copy and Cancel never stage ink. Undo, Redo and page operations keep their existing implementation. A storage failure leaves the latest drawing visible and pending, revokes input and preserves the last good file.

Cut checks that the group fits the current viewport and that the group and the remainder both round-trip with the same counts and bounds. A refusal before staging leaves the previous clipboard alone. Once staged, the original strokes stay in memory even if the save reply never arrives. The writer’s existing pending-save lock still applies. Undo and Redo act on the current page only. Handwritten words are groups of strokes. The current page format has no typed text-box objects.

A delayed Pen drawing can still finish before the first selection edit. The current owner can capture a last unreported sample at retirement. Its successor loads that sample. A callback received after retirement cannot write, invalidate a new ticket or disturb a new selection. After an accepted move or paste, an earlier full drawing cannot replace that edit. The next enabled drawing contact regains ownership. The Linux regression supplies these event orders explicitly. It does not establish that PencilKit signals final pressure or delivers a fresh Begin before every drawing update. Physical qualification must check for a late final mark lost across this boundary.

## Reproduction on Linux

Use Swift 6.2.3, Bun 1.4.2 and Rust 1.100.1. Run from the Folio root. Set `EXACT_ROOT` to a clean Exact checkout at `26396c4acb2ac22328b0f72f84af28f460e73c75` and `CARGO_TARGET_DIR` to a dedicated absolute build directory. The entry test reads the compiler and runner libraries produced by the pinned debug build.

```sh
bash tests/lasso/check.sh
bash tests/lasso/check-mount.sh
bun test tests/lasso/bridge.test.mjs tests/bridge.test.mjs
bash Navigation/Tests/Linux/run.sh
(cd "$EXACT_ROOT" && cargo build --locked -p contract --bin contract)
bash tests/lasso/check-mount.sh --entry
```

* `check.sh` exercises the selection geometry and storage boundary in debug and optimized builds. It covers collapsed loops, an unrepresentable partial move, page-local history, private cross-page copy, cutting a whole word to an empty page, a lost save reply, a refused oversized Cut and a real write refusal.
* `check-mount.sh` compiles the actual Folio writer body in a temporary directory against Linux host doubles. They substitute view attachment, contacts, editable rectangles and module transport. The app’s platform guards stay intact. The notebook, InkPages, PageStore and save queue are production code. Only the Darwin import in the test copy of PageStore changes to Glibc. The Cut case checks disjoint strokes, one edit per page, local Undo and Redo, stale input and a real file write refusal.
* `--entry` compiles the production Contract. Exact’s Linux runner uses its iOS platform value, synthetic pointer records targeted by control ID and measured layout coordinates. It passes the emitted paper props to the writer. The test relays the real TypeScript bridge over a local pipe and requests a writing refresh after the reported tool change. It intercepts page commands at dispatch. The writer test also opens actual synthetic pages A → B → A.
* In each orientation, the loop selects two of four marks. Move stores revision 1, Copy leaves it there and Paste stores revision 2. Undo twice restores the original, Redo twice restores the six strokes at revision 6. A new process must move only a pasted mark at revision 7, with the adjacent page file unchanged. Dropped contacts, a second pointer and delayed page presses cannot commit a drag. A Cut pressed before Copy must be ignored if released after Copy rotates the ticket.

The [joined navigation rehearsal](../../Navigation/Tests/Linux/README.md) also needs Node 24 and Chromium. Set `CHROME` to that executable. It exercises Continue, Lasso, history, a fitted page turn, and cold writer reopens through the production entry. The combined case then cuts the two pasted marks on Page 2, checks Undo and Redo, pastes on Page 3 and verifies that page’s own Undo, Redo and cold reopen. The browser shows the real selection outline and commands. The Linux transport draws no handwriting.

## Required acceptance

The runner cannot establish visible appearance, device hit testing or PencilKit fidelity. In the combined primary Folio preview, use the normal notebook entry with disposable marks. Check both 1024×768 and 768×1024, default text size, light and dark appearance. Record the candidate, viewport and theme alongside the result. Loop two marks beside a crossing line, move, copy, paste, undo and redo twice, leave and reopen. Reselect the pasted group, Cut, Undo, Redo and paste it on another page. After reopening, move one pasted mark independently. Check the neighboring page, canceled drag, stale release after a page round trip and Pen after Done. Native qualification also needs editable PencilKit archive round-tripping, orientation and zoom alignment and exclusive Pencil input.
