# Catalog creation from an empty install

Run `bash NotebookPages/CreationCheck/run.sh` from the repository root with Swift 5.9 or later. This Linux-compatible check compiles the package sources with warnings as errors in both optimization modes. It uses the same temporary Darwin-to-Glibc import substitution as `NotebookPages/check.sh`. Each phase is a new process. The runner creates no catalog, position or ink fixtures in advance.

## Handoff to the Library host

Use one `CatalogCreation(pages:)` per Library host. Pass the **existing** `NotebookPages` owner. The host must serialize creation with other catalog actions, save and detach before writer transitions, and reject callbacks from retired visits. Never open a second catalog or page writer. Keep swipe append and saved-position resume separate.

1. Add a creation-only title sheet beside the read-only Library, with New notebook and New folder. Capture the current visit, native snapshot and full folder UUID path when presenting it. Only an explicit empty path means root. Refuse an unknown folder, stale or dismissed sheet, or unacknowledged source save before submitting.
2. Submit `create(_:title:in:expecting:)`. Refresh from `placement.snapshot`. Creating a folder yields no page offer. A notebook returns its generated UUID with a nil page. Keep the original offer on the host and expose only its IDs to the first-page component. Retire it with `dismiss` when dismissed. A lost placement reply requires a catalog refresh and explicit owner confirmation. Never replay by title.
3. On a current `openFirstPage` request, call `publish` with the original offer and both request IDs. For this and `recover`, exclude the union of the recent notebook ID and **all** positioned notebook IDs, even unavailable ones. A different notebook cannot replace the last receipt until the previous owner has a known visit. Publish a recent ID only after successful activation and position recording. Keep malformed IDs distinct from nil. Never use a first-page request as a page turn. On refusal, keep the Library visible and refresh before a fresh selection.
4. For an explicitly confirmed interrupted creation use `recover` on the displayed UUID and snapshot. An empty book can finish its reservation. A published single page also requires the exact last receipt. If that receipt was replaced or ownership cannot be established, keep recovery blocked. The store does not persist intent or distinguish first activation from missing history. The caller must establish eligibility independently, never from missing history alone.
5. On successful publication, revalidate the visit, load the returned notebook/page IDs, and record a reading position only after that load succeeds. Use ordinary resume afterwards. Publication alone does not authorize navigation.

## Evidence boundary

The direct and interrupted paths start independently. Each creates Field notes at root, records synthetic revision-one ink, creates Studio and then another Field notes inside Studio. Same-parent collisions, malformed IDs, stale snapshots, mismatched requests, retired offers and duplicate presses must fail. An actual file-write refusal between archive creation and catalog attachment leaves one unlisted blank. The next process recovers that UUID. Reopening after publication must preserve all file bytes, including the edited first notebook.

The check models a serialized host and exercises real local storage. It does not mount the Library, render a title sheet, test input, or prove native activation. The remaining UI check starts with a fresh install and creates both notebooks through the sheet, opens each cover, writes distinct marks, then cold reopens both by their exact UUIDs and checks their neighbors.
