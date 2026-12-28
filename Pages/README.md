# Pages selection planner

Run `bash Pages/Tests/run.sh` with Swift 6 on PATH. The Linux check uses
the actual notebook, writer navigation and temporary page store with
synthetic archives. This planner check runs without the app UI.

Create one `PageSelection(displayed:fixedPages:)` per displayed, committed
`NotebookRoutes.Page`. Keep it with the serialized writer. Bind selection
to the page UUIDs in that snapshot, never row numbers or titles. Call
`toggle(_:)` for a known UUID. Read `selection` in notebook order. Cancel
on dismissal, replacement, or a transient input conflict. Continue to use
`NotebookRoutes.openPage(_:from:)` for navigation.

For a confirmed action call `finish(_:current:fixedPages:admitted:)` once
under the input fence. Pass the current owner’s `committedLocation`, live
fixed-page status and admission including idle routes, no recovery and
uninterrupted ownership. Failure consumes the draft. Present a fresh
selection after save recovery. A plan keeps the active UUID and protects
the first UUID used by the original writer to derive its notebook ID.

- Move before an unselected UUID, or pass nil for the end.
- Duplicate immediately after each source. Reserve fresh IDs against
  live and trashed files. Copy saved ink and paper independently.
- Trash only inactive, non-first pages. Keep archives and the exact removal
  receipt. The inverse requires the same book and unchanged remaining order.

## Writable notebook transaction

Run `bash Pages/Tests/transaction.sh` on Linux with Python 3 and Swift 6.
It exercises the real PDFLibrary, InkNotebook, InkPages and NotebookPaper
with synthetic ink in disposable writable notebooks. The test build enables
`PAGE_TRANSACTION_CHECK` to interrupt separate processes at write boundaries.

Only notebooks created through the Library support organization. The original
recovery notebook and fixed PDF books refuse it. Pass the selection and
action to `PDFLibrary.organize(_:admitted:)` under the existing input fence.
It consumes the selection, keeps the current page and rotates the session on
success. One trash batch blocks further structural edits, including append,
until restored. Restore requires the current visit, matching trash generation
and unchanged remaining order. Trash retains ink and paper under their IDs.

The first reservation advances the catalog to version 3 so older readers
refuse it. Existing v1/v2 catalogs remain readable. The catalog records the
original order and intended order with copy IDs before staging any files.
The atomic writer index replacement commits the new generation. Only then
does the catalog publish its new checkpoint. Cold recovery accepts only the
exact old or new order and generation during reconciliation. Ambiguous
writes fence the writer until reopen. Normal append-prefix and parked
exact-order checks still apply outside recovery.

On adoption the writer binds its index to the book. Resume ignores unlisted
files there, including interrupted copies. Those files are retained and can
consume storage. Legacy discovery elsewhere remains unchanged. Tests cover
process interruption, lost acknowledgments and corruption controls. They
do not establish filesystem power-loss durability or native input behavior.

## Disposable persistence check

Run `bash Pages/Tests/durable.sh`. Six processes share one new synthetic
directory. A single locked manifest holds order, immutable ink and paper
samples, reservations and trash. Cold open discards incomplete reservations.
A lost publication reply fences the writer until reopen. One pending trash
batch blocks structural edits until restoration. Recovery requires the
current generation, visit and unchanged remaining order. It restores IDs
at their original positions, including nonadjacent removals.

This exercises atomic file replacement and injected interruptions only.
This separate synthetic manifest does not change the app’s notebook format.
