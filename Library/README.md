# Library organization

The primary Library separates folders and notebooks, shows counts, and names
the folder in Continue. Its current catalog returns only root notebooks.
Import PDF and Continue still use the existing owner and page UUIDs.

`NotebookOrganization` is the metadata part of filing a notebook. It is **not
mounted**. It adds no live commands. A single atomic sidecar holds display
titles, one level of named folders and placement by notebook UUID. The title
is never a file path or lookup key. A missing book is never created from that
file. The flat catalog owns all actual notebooks, page order, reading positions
and PDF receipts. A version or shape error must leave the sidecar untouched.

## Integration boundary

1. The single Library owner stages this Swift file with the app. Keep one
   organizer under the original writer lock. On a settled Library entry,
   including cold recovery, read the raw catalog and retain the returned
   snapshot. Publish its shelf. On a read failure offer the original catalog
   read-only for organization with an explicit warning.
2. Bind one Library edit to the displayed visit, book UUID and exact source
   folder. Provide the optional title and one destination (root, existing
   folder ID or new folder name). Submit via the owner's serialized admission
   path. Supply a fresh flat shelf for the **current** visit, or nil once a
   picker, navigation, recovery or unsettled drawing owns the app. Publish
   the returned snapshot with its rotated visit only after success. Never
   infer a destination from a title. Reconcile an uncertain write by rereading.
3. In `WriterNavigation.accepts` and `apply(.openNotebook)`, check the displayed
   visit and folder against the retained shelf. Require `permitsOpen` with
   the live flat catalog before passing the same UUID pair to the existing
   opener. Revalidate at final admission. A folder must not be stripped to
   make a stale or foreign cover open. Keep the fallback root-only guard.
4. Recheck the edit controls, held stale actions, ordinary and PDF folder
   opens, Continue, cold reopen and failed writes in the assembled app.
   Until then the current flat owner correctly refuses a projected folder.

## Linux checks

Use Swift 6.2.3, Node 24, Chromium, Bun 1.4.2, the pinned clean Exact checkout
and the [existing PDF fixture dependencies](../PDF/README.md). Set `EXACT_ROOT`
and `CHROME`. In a clean checkout run `bash Library/Tests/run.sh`. Optionally
pass the parent commit for a matched visual comparison. The runner prints its
disposable output directory. Keep its contents out of Git.

The primary run drives the actual Contract, TypeScript and Linux-hosted Swift
writer. Files, window and pencil events are doubles. Two imports of one
synthetic PDF give separate IDs. Three marks, a page change and Continue use
the writer. Primary and baseline images share the same active store. The
second phase runs the Swift filing API, then passes its projection back as
test-only shelf data. It never rewrites open requests or receipts. Projected
images and folder keyboard checks are supplemental. The folder-cover refusal
is an explicit integration hold, not a successful open. No Apple rendering,
device proof or live rename/move activation is claimed.
