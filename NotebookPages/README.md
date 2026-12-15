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

## Publishing a blank from the final page

Use one `NotebookPages` actor. Only a fresh, admitted forward swipe in the writer can request a blank. Opening the first page, resuming a book and viewing a creation receipt have no such effect. Keep first-page creation on its existing route.

1. On the serialized writer queue, call `openVisit(in:pageID:order:)` with the validated catalog selection. Give Ink **that same** `visit.store` instead of opening its directory again. Use `visit.id` for the swipe session. On departure, stop new input, drain outstanding work and call `detach(_:)`. If busy, wait for the operation to settle before replacing the visit.
2. Keep the original edit in a value conforming to `CatalogSwipeEdit` and `PageSwipeEdit`. Capture its notebook, page and visit at creation. Equality must include the exact edit identity. On the final page only, pair one `requestBlank(in:after:edit:revision:needsSave:)` with the admitted swipe token. Use the source revision at release. Keep the input fence through publication. Creating this request writes nothing.
3. For a dirty source, commit the original edit on the same queue. Require the exact live Ink acknowledgment, a newer stored revision and no pending replacement. For a clean source use its unchanged revision. Only the matching `.requestCreation` from `PageSwipe` permits `publishBlank(_:in:savedEdit:savedRevision:)`. Consume a refusal with a nil revision. A subsequent save cannot revive the old swipe. The publisher checks stored revision and identity. Only the host can prove the canvas has no newer draft.
4. On success, check the returned `PublishedBlank.visitID` and `order`, acknowledge the same gesture once, and activate `ticket.pageID` with a fresh visit. Delivery owns the reading position. A disk `PageCreation` cannot substitute for this acknowledgment.
5. On uncertainty, block further turns and compare the authoritative catalog with `lastCreation()`. A published ID is already attached. For a known unpublished attempt use `recoverBlank(_:in:following:savedRevision:)` with the original ticket, prior order and confirmed source revision. Use the same source visit or a freshly validated binding after restart. Never infer the prior order or the user's intent from the two-UUID receipt. If those observations are unavailable, stop for explicit recovery. Never reserve again to resolve a lost reply.

**Mount prerequisite.** Inject `visit.store` at catalog writer construction. The directory-only `InkPages` initializer would contend for the same writer. Keep the queue exclusive from the final capture until the visit has changed. A prepared but uncommitted save cannot be seen by `PageStore.load`, and releasing a visit does not revoke previously issued store saves. If the host cannot confirm the exact edit and drain pending work, refuse the turn.

Run `bash NotebookPages/SwipeCheck/run.sh` for a portable replay with the real fitted-page policy and temporary synthetic files. Separate processes verify both publication and interrupted attachment. This check exercises no UI, PencilKit callbacks or reading-position persistence.

## Verification

Run `bash NotebookPages/check.sh` and `bash NotebookPages/check.sh -c release`. On Linux the script changes only the Darwin import to Glibc in a temporary copy of PageStore. On Apple platforms it uses the original sources. Tests reopen actors at deterministic interruption points, force real filesystem failures and compare bytes. Native PencilKit decoding, process termination and Exact integration require separate device checks.
