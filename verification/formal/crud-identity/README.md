# Proposed CRUD and selected-page identity acceptance

Run with an installed Node runtime:

```sh
node verification/formal/crud-identity/check.js
```

Base e14cbd11017ff2de94502a1451e67fd52d15a7c2, tree
822828f397ece6730f49d4a5b87b935ebf4d5841.

This is a product-independent deterministic model of proposed owner contracts.
It checks 14 fixed scenarios and rejects six naive model variants. It is not
exhaustive exploration, minimal-counterexample search, production execution or
an integration proof. The exact source executes in hosted V8. No mounted Exact,
Swift, native, filesystem atomicity or clean-checkout result is claimed.

## Contract freeze for Pages review

- Notebook/page IDs are identities; duplicate displayed titles never identify
  an object. Rename and folder placement preserve page IDs and content.
- One-level folders, notebook creation and empty-container deletion are modeled.
  Deleting a nonempty folder/book refuses. Move children explicitly first.
- Page operations affect synthetic notebook B. Captured selection contains IDs,
  never row indices. Any mutation advances generation and invalidates old actions.
  Selection resolves in current book order; duplicate IDs/foreign IDs are invalid.
  Empty duplicate/delete/recover/export selections refuse with no state change.
- Reorder requires an exact permutation and preserves active page and payloads.
  Duplicate deep-copies payload to fresh IDs immediately after each original.
- Delete retains tombstones. Deleting the active page refuses: navigate explicitly
  first. Recovery is explicit, retains original IDs/payloads, appends in tombstone
  insertion order, and never changes active selection. These conservative choices
  are proposed policy, not requirements inferred from existing product behavior.
- Atomic save-before-navigation is one abstract state transition: accepted save
  updates only origin payload and destination; failure/cancellation has no changes.
  This does not model persistence internals or any Retry behavior.
- Selected export captures ID/order/deep payload at admission; later edits/reorder
  cannot alter it. Failed/cancelled export publishes nothing and does not write.
  No import, PDF encoding, delivery or asynchronous export lifecycle is modeled.

## Evidence boundary

Current public [Library README](https://github.com/lukebrevoort/folio/blob/e14cbd11017ff2de94502a1451e67fd52d15a7c2/Library/README.md)
documents UUID-based filing labels/placement, not these complete CRUD operations.
Current [PDF Export README](https://github.com/lukebrevoort/folio/blob/e14cbd11017ff2de94502a1451e67fd52d15a7c2/PDF/Export/README.md)
documents whole imported documents in source order, not selected-page export.
These are acceptance extensions pending Pages/Ink agreement. No private PRD,
artifact or user content is included.

The model has two same-title books, three target pages, one other-book neighbor,
one initial folder and finite scenario-specific IDs. Synthetic write counts
represent transition accounting, not actual disk I/O. JSON round-trip checks
retained IDs, order and tombstones, not crash durability.

Scenarios cover same-title isolation; folder/empty-book CRUD; reorder; duplicate
fresh identity/deep-copy; delete/recover; active-delete refusal; cancel and failed
navigation; accepted save/navigation; stale versus fresh selection; selected
export order/immutability; failed publication; serialized reopen/recovery.
Neighbor payloads are compared independently of order. Object comparisons
canonicalize keys so delete/reinsert property ordering does not create failures.

Negative controls: ignoring stale generation; mutating after failure/cancel;
reusing duplicate ID; restoring wrong ID; exporting click order rather than book
order; changing an unrelated neighbor. Each must fail a named trace. Counterexample
scenario names are printed, with no shortest-trace claim.

## Handoff and gaps

Pages must accept or replace active-delete, recovery order and empty-container
policies before integration. Map generation to actual action/receipt identity and
save/navigation to actual owner behavior. Validate full Library management, bulk
selection, relaunch order/content, selected export and chosen-notebook import in
the primary app; import is explicitly unmodeled here. Invalid payload schemas,
concurrent actors, multi-level folders, tombstone purge, quota, conflict recovery,
real bytes/history, filesystem transactions and export formats remain unverified.

Only this directory is owned by the formal lane. No product APIs, official gate
or merge settings change. Main Promotion owns the serial merge decision.
