# Creating a page in a new notebook

This package joins [FolioLibrary](../FolioLibrary) and [PageStore](../Storage/Sources/FolioStorage/PageStore.swift) for new notebooks only. Do not pass new pages through [InkNotebook.resume](../modules/apple/InkNotebook.swift), which imports unlisted page files. No migration, orphan scan for adoption, or deletion is required.

Give one `NotebookPages` actor the trusted app data directory. It owns the library writer lock for its lifetime. Use its `apply` and `snapshot` methods for library operations. Direct append is refused. In the private app container the actor uses these paths relative to app data.

| Path | Owner |
| --- | --- |
| `folio-library/folio-library.plist` | LibraryStore owns membership and order. |
| `folio-library/last-creation.plist` | The latest reservation contains only notebook and page UUIDs. |
| `folio-library/<notebook UUID>/<page UUID>.folio-page` | PageStore owns the archive and revision. |
| `folio-notebook.plist` and `folio-pages/` | Reserved for the existing notebook and never opened here. |

Notebook IDs must resolve to catalog notebooks. The actor constructs paths from UUIDs. Before opening LibraryStore it checks the library root, `folio-library.plist` and `.folio-library.lock`. Before opening PageStore it checks the notebook directory and `.writer`. These checks reject preexisting symbolic links, including dangling links. The receipt and target archive are also checked before use.

The boundary assumes a trusted app data directory and cooperating writers. A path can change between checking its type and opening it. These checks do not defend against concurrent hostile path replacement or hard links. Do not relocate live directories or open a separate writer for the notebook during creation.

## Folder and notebook placement

For a create or move picker, keep the displayed native snapshot. Pass the ordered folder UUIDs from root through the destination. Only an explicit empty array means root. Reject malformed IDs at the bridge instead of dropping them.

```swift
let shown = await pages.snapshot()
let folder = try await pages.place(.create(.folder, title: "Studio"), in: [], expecting: shown)
let book = try await pages.place(.create(.notebook, title: "Plans"),
                                 in: [folder.itemID], expecting: folder.snapshot)
let moved = try await pages.place(.move(book.itemID), in: [], expecting: book.snapshot)
```

The catalog actor compares snapshot contents, checks every parent link and applies the action without suspending. Refresh on refusal or lost acknowledgement before another user action. Equal contents after a round trip count as equal. The host must still invalidate dismissed pickers and serialize replies. This check applies only to `place`. The existing `apply` API remains available for trusted callers.

Titles are labels. Placement rejects dot segments, slashes, backslashes and embedded control characters after trimming. Existing catalog titles remain readable. Moving a folder changes only its parent. Moving a notebook leaves its UUID directory and page membership in place.

A new notebook starts empty. Use the reservation protocol below for a separate first page action. Do not enable creation or moves in the legacy writer until a host can open the selected catalog notebook by UUID, handle empty notebooks and guard unsaved edits on exit. The existing notebook stays outside this catalog.

## One outstanding reservation per library

1. For a new user action call `let ticket = try await pages.reserve(in: notebookID)`. This durably records an unused page ID before creating its archive. An outstanding reservation returns the same pair for that notebook and blocks another notebook. Concurrent creation calls can return `busy`.
2. Call `try await pages.finish(ticket, initialArchive: blank)`. Supply a deterministic initial archive, identical on retries. For a blank page the current host's `decodeDrawing` accepts empty Data. Keep editing disabled until publication succeeds.
3. After interruption, obtain `try await pages.lastCreation()` and retry **finish** on that pair. Do not issue a new reserve for a lost acknowledgement. Use the returned snapshot to refresh the UI. The next deliberate reservation may replace the receipt once the catalog contains the previous page.

| Last successful step | Recovery |
| --- | --- |
| Reservation only | Create the missing archive with the reserved ID. |
| Archive write | Load the existing record. Require revision zero and identical initial bytes. Retry the catalog append with the page writer lock held. |
| Catalog attachment | Verify the published archive loads, even if subsequently edited. Return current order without writing. A missing or invalid published archive fails closed. |

The library lock, private append path and actor guard serialize publication. A catalog failure leaves the reserved archive unlisted. No distributed transaction or second copy of ink is needed. Unexpected owner, bytes, revision or malformed state require explicit recovery. No destructive repair is attempted. Archive and catalog atomic writes protect individual replacements. This does not promise power-loss durability.

## Verification

Run `bash NotebookPages/check.sh` and `bash NotebookPages/check.sh -c release`. On Linux the script changes only the Darwin import to Glibc in a temporary copy of PageStore. On Apple platforms it uses the original sources. Tests reopen actors at deterministic interruption points, force real filesystem failures and compare bytes. Native PencilKit decoding, process termination and Exact integration require separate device checks.
