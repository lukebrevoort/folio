# One page turn per acknowledged request

`NotebookNavigation` consumes the opt-in [page swipe policy](../PageSwipe.md). The [writer bridge](../../tests/activation) uses its ticketed page selection. The Swift `NavigationBook` interface keeps legacy and catalog storage separate. Only the catalog writer may create catalog pages, through the [NotebookPages](../../NotebookPages) reservation API. The mounted #30 grid reads committed previews through the active writer. Its synthetic Linux checks cover ticket and file identity. Native thumbnail rendering and a direct swipe gesture remain unverified.

## Delivery handoff

Build `NotebookNavigation.swift` alongside `PageSwipe.swift`, `PaperViewport.swift`, `InkNotebook.swift`, `InkPages.swift` and their normal dependencies. Use one main-actor owner per writer selection. Keep gesture and thumbnail work inside the same serialized writer queue. Fence new ink, other selections and direct creation until the reply, including across suspension in `InkNotebook.create`. The adapter cannot stop unrelated callers from mutating that object.

- `current` supplies the live notebook object and a fresh `Swipe.Context` on every read. Use a new session UUID on every activation, even when returning to the same page. Provide actual ordered IDs, the loaded page's viewport and pan range, stroke and navigation gates, and the latest ink state. Exclude this request itself from the competing navigation gate. Return nil after the owner is gone.
- `save` receives the original `InkPages.Edit` wrapped with its session at capture. Complete the writer's existing save inline on its queue. Return that exact wrapper only after success and update the live state to `.saved(edit)` before returning. Refuse with nil or an error. Do not enqueue behind the waiting turn. The adapter also requires a newer stored revision and no pending page.
- `decode` validates the destination archive with the existing drawing decoder before selection. Empty data is the existing decoder's blank drawing representation for new pages.

Feed one direct finger through `begin` and its matching `release`. Leave zoomed pan and Pencil input to the canvas. Call `interrupt()` on transient gesture, input or lifecycle conflicts, including ones that resolve before the callback. Call `detach()` before replacing the surface. Wait for any outstanding call to return before reattaching. Another controller cannot claim that notebook while a live owner or unresolved write remains.

Bind every rendered thumbnail to its exact page UUID, committed revision and the `Grid` ticket from `presentPages()`. On Done, call `dismiss` with the displayed ticket. Use `choose` for one current tap. Keep Pages visible during the await and after a refusal. Refresh the ticket from `grid` after a refusal or interruption and rebind the controls, including their pressed state. Never replay a stored tap.

| Reply | Host response |
| --- | --- |
| `.ignored` | Discard obsolete or duplicate input. |
| `.refused(.save)` | Keep the source and latest draft visible. Resolve the pending save and require a new gesture or tap. |
| `.refused(.stale)`, `.refused(.unavailable)` | Keep the grid open. Refresh the page list and thumbnails before a new action. |
| `.selected(id)` | The notebook acknowledged this UUID. Close the grid, load the selected page and bind a fresh selection owner. |
| `.reconcile` | Stop navigation. A write may have taken effect. Reload the authoritative notebook through the existing recovery path and check the page order and active ID. Do not blindly retry or replace the in-memory controller. |

## Portable verification

Run `bash Viewport/Navigation/Tests/run.sh` from the repository root. It compiles the production Swift policy and existing notebook in both Swift optimization modes, using the repository's temporary Darwin-to-Glibc import substitution on Linux. Synthetic archive bytes and deterministic save delays exercise refusal, fresh retry, duplicates, interrupted replies, stale thumbnail identity, overlap and lost write acknowledgments. A second process checks the actual stored IDs, order, selection, revisions and archive bytes.

The remaining integrated check starts with two marked pages. At fit, refuse a final-page save, retry on a fresh swipe, repeat releases and require exactly one blank page. Refuse a thumbnail jump, then select it on a fresh tap. Reopen and compare both original editable drawings and all three IDs. On physical iPad also verify zoomed pan at the edge, Pencil and palm exclusion, and no extra stroke. The portable checks do not exercise a mounted UI or native input.
