# Library organization

The primary Library separates folders and notebooks, shows counts, and names
the folder in Continue. The writer projects the flat catalog through
`NotebookOrganization` on each settled visit. One atomic sidecar holds display
titles, one level of named folders and placement by notebook UUID. The title
is never a file path or lookup key. A missing book is never created from that
file. The flat catalog owns all actual notebooks, page order, reading positions
and PDF receipts. A version or shape error must leave the sidecar untouched.

## Editing a notebook

Open Library and choose **Edit** beside a notebook. Rename it, choose an
existing folder, make a new folder, or move it back to the Library root.
Save publishes the refreshed shelf. Cancel discards the draft. A rejected
name leaves it available to correct. Inside a folder, open the notebook to
return to its saved page. Continue also names the recent notebook's folder.

The [owner contract](Integration.md) covers admission, locked storage and
handling damaged layouts. Filing changes labels and placement only. The
source PDF, notebook pages and ink stay in place.

## Linux checks

Use Swift 6.2.3, Node 24, Chromium, Bun 1.4.2, the pinned clean Exact checkout
and the [existing PDF fixture dependencies](../PDF/README.md). Set `EXACT_ROOT`
and `CHROME`. Use a clean checkout and a disposable output directory.
The runner prints the location of its test data and screenshots. Keep
those files out of Git.

```bash
bash Library/Tests/run.sh --filing
FOLIO_LIBRARY_SWIFT_MODE=-O bash Library/Tests/run.sh --filing
bash Library/Tests/run.sh
```

The filing runs use the actual Contract, TypeScript and Linux-hosted Swift
writer with synthetic window, Files and drawing events. They exercise two
stores and open saved notebooks in fresh processes. The presentation run
also injects a stale projection to check refusal. Pass it a pre-mount
commit to compare both entries on the same store. Each runs with the
writer from its own commit, one process at a time.
These checks leave Apple rendering and touch behavior unverified.
