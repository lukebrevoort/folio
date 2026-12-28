# Pages selection planner

Run `bash Pages/Tests/run.sh` with Swift 6 on PATH. The Linux check uses
the actual notebook, writer navigation and temporary page store with
synthetic archives. No UI or durable organization is mounted.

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

Before mounting, the owner needs atomic publication of order, reservations
and trash records. InkNotebook.resume currently reattaches unindexed files.
Validate source revisions, visit and admission after awaits and immediately
before publication. Bind restores to a live trash generation. Rotate visits
on success and reconcile uncertain writes before accepting another command.

## Disposable persistence check

Run `bash Pages/Tests/durable.sh`. Six processes share one new synthetic
directory. A single locked manifest holds order, immutable ink and paper
samples, reservations and trash. Cold open discards incomplete reservations.
A lost publication reply fences the writer until reopen. One pending trash
batch blocks structural edits until restoration. Recovery requires the
current generation, visit and unchanged remaining order. It restores IDs
at their original positions, including nonadjacent removals.

This exercises atomic file replacement and injected interruptions only.
The manifest is not the app's notebook format, a power-loss guarantee or
a migration. Production resume, page files and paper still need integration.
