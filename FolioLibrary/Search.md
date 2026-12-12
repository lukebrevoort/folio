# Offline title search

This slice adds a Swift index and a separate Exact panel. The app does not mount them yet.
The index reads a validated library snapshot. It never opens a page, writes catalog or ink
files, scans the filesystem, contacts a server or persists queries. No migration is needed.
The tests use synthetic data only. Handwriting recognition is outside this slice.

## Proposed iPad host

1. In the existing library owner, take a complete snapshot after a successful catalog
   change. Build one immutable index off the main actor. Include only display titles,
   page IDs scoped to their notebook and the local pin and recent lists. Use empty
   inputs where no metadata exists. This slice does not create or persist those lists.
2. Stage the package with the library owner and import `LibrarySearchPanel` from
   `FolioLibrary/search.contract`. Keep the field controlled by the host. On edit,
   update the query, mark the panel busy, and run `results` on a worker. Publish only
   the latest query and snapshot together. Discard superseded replies. If a refresh
   fails, hide stale results and expose a retry. Keep all metadata and queries local.
3. Pass the encoded rows as `rows`. The panel emits only an opaque key. Reject it
   unless still present in the displayed results, then resolve against the current
   index. Revalidate membership and availability before switching. Route folders to
   browse, notebooks to the remembered-page flow and pages to their exact notebook
   and page IDs. Use the existing saved-ink gate and never substitute another page
   for an unavailable target. Record a recent page only after successful navigation.
4. After a move, rename, reorder, deletion, page-title update or shortcut change,
   replace the index. Old keys expire even after a round trip to the same title.

```swift
let index = LibrarySearch(snapshot: snapshot, titles: titles, pinned: pins, recent: recent)
let rows = index.results(query)
if rows.contains(where: { $0.key == key }), let destination = index.resolve(key) {
    // Revalidate destination with the current library and saved-ink owner.
}
```

An empty query lists unique pins in supplied order, followed by newest-first recents.
A nonempty query folds case, accents and character width. Ranking uses exact title,
then prefix, then all words in any order. Ties follow snapshot order and page order.
Pages match their title, one-based number and notebook title. Missing page titles
use the current number. The default result limit is 30. Folder paths distinguish
similarly named items.

## Verification

Run from the repository root with pinned Exact and Swift available.

```sh
FOLIO_SEARCH_BUDGET=1 swift test --package-path FolioLibrary -c release -Xswiftc -warnings-as-errors
EXACT_ROOT=/path/to/exact bash tests/library-search/run.sh
```

The provisional budget is a warm lookup p95 below 50 ms over 40 queries on 20,000
synthetic pages. This excludes snapshot creation, indexing, rendering and bridge
latency. The Exact kernel uses monospace metrics and a recording fixture. It checks
labels, targets, text input, busy and empty states, and the result key. It does
not call Swift. Before mounting, test rapid typing during refresh, large Dynamic
Type, VoiceOver focus and announcements, keyboard activation, split view, and
end-to-end latency on iPad. Verify that a failed save leaves the current ink intact.
