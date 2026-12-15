# FolioLibrary

An offline metadata catalog for new folders and notebooks. Swift 5.9+, iPadOS 17+. The package has no dependency on UI or ink storage.

## Proposed Exact host contract

Open one `LibraryStore(directory:)` in a dedicated app data subdirectory. Read `await store.snapshot()` on open. Use `snapshot.children(of: nil)` at the root and `snapshot.children(of: folderID)` inside folders. The full `items` array is in creation order, including after moves. Each item contains an opaque UUID `id`, `kind` (folder or notebook), trimmed `title`, optional folder `parentID`, and ordered `pageIDs` (empty for folders).

```swift
let folder = try await store.apply(.create(.folder, title: "Work", parentID: nil))
let book = try await store.apply(.create(.notebook, title: "Sketches", parentID: folder.itemID))
let result = try await store.apply(.rename(book.itemID, title: "Ideas"))
let rows = result.snapshot.children(of: folder.itemID)
```

| Action | Rule |
| --- | --- |
| `.create(kind, title:, parentID:)` | Generates a stable ID. Notebooks start empty. |
| `.rename(id, title:)` | Rejects empty titles and duplicate sibling titles across kinds after trimming and lowercasing. Different folders may reuse titles. |
| `.move(id, parentID:)` | Moves a notebook or folder with its subtree. Nil returns to root. Rejects cycles, absent parents and notebook parents. |
| `.appendPage(pageID, notebookID:)` | Records an externally supplied page UUID once across the catalog. |
| `.reorderPage(pageID, notebookID:, toIndex:)` | Changes the final zero-based position within its owning notebook. |

After success use `LibraryOutcome.itemID` (the notebook for page actions) and its complete `snapshot`. Apply actions serially from the host so older replies cannot replace newer UI state. An unchanged operation returns the current snapshot without writing. On `LibraryError` retain the current state and present the refusal. Directory setup and read failures can also throw system errors. No permanent delete or cross-notebook page transfer.

## Persistence and integration limits

One actor holds an exclusive advisory lock on `.folio-library.lock`. It validates proposed changes, atomically replaces `folio-library.plist` (format 1), then publishes in memory. A missing catalog starts empty. Invalid catalogs fail to open without repair or overwrite. Releasing the store releases its lock.

The existing [InkNotebook](../modules/apple/InkNotebook.swift) owns the default notebook and [PageStore](../Storage/Sources/FolioStorage/PageStore.swift) owns page bytes and revisions. This package never discovers, imports or writes their files. It does not verify that a supplied UUID has a backing archive. Before exposing new notebooks in Exact, the host must coordinate durable page creation and retry catalog attachment using the same ID. Keep the default notebook separate pending an explicit migration decision. No app wiring is included.

Run `swift test --package-path FolioLibrary -Xswiftc -warnings-as-errors` from the repo root. The synthetic tests exercise catalog behavior only. Verify actual navigation, page and ink recovery through the Exact iPad host after integration.
