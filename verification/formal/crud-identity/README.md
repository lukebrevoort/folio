# CRUD and selected-page identity acceptance

Run with an installed Node runtime supporting Object.hasOwn (Node 16.9+):

```sh
node verification/formal/crud-identity/check.js
```

Base: e14cbd11017ff2de94502a1451e67fd52d15a7c2.
This model-only update follows the public Pages policy at
89c07bc7a31d89fd0577486ad8fbae4a8cec489a (#180); it does not import its prototype.

The product-independent checker runs **22 fixed scenarios** and rejects **15
naive model variants**. The exact source was executed in hosted V8; Node is the
reproduction command, not a claimed observed run. This is not exhaustive state
exploration, shortest-counterexample search, production execution, a mounted
Exact result, native acceptance or a durability proof.

## Accepted Pages policy and source map

[PageSelection.swift](https://github.com/lukebrevoort/folio/blob/89c07bc7a31d89fd0577486ad8fbae4a8cec489a/Pages/PageSelection.swift)
and [Pages README](https://github.com/lukebrevoort/folio/blob/89c07bc7a31d89fd0577486ad8fbae4a8cec489a/Pages/README.md)
define UUID selection in displayed notebook order, fresh duplicate identities,
active-page protection and preservation of the original first UUID used for
notebook identity. They define removal positions and an exact inverse only in
the same notebook with the unchanged remaining order.

[PageStoreBoundary.swift](https://github.com/lukebrevoort/folio/blob/89c07bc7a31d89fd0577486ad8fbae4a8cec489a/Pages/PageStoreBoundary.swift)
is a disposable prototype, not production storage. It additionally checks the
current visit and trash generation on restore, blocks structural changes while
a trash batch is pending, and reserves copy IDs disjoint from existing records.
The model represents these decisions as follows:

- Reorder is an exact permutation that retains the first UUID. Delete refuses
  the active page and first page independently. Duplicate inserts after each
  source and copies ink/paper values independently to distinct fresh IDs.
- A single trash receipt stores book, generation, original and remaining order,
  and payloads. Explicit recovery restores the entire batch at original positions,
  including nonadjacent removals. It requires matching book, current visit and
  trash generation, plus unchanged remaining order.
- Pending trash refuses reorder, duplicate and another deletion. Copy targets
  must not collide with live, trashed or reserved IDs. Reservations are an input
  set for collision checks, not an implementation of staged copy persistence.
- Empty folders are valid. Creating one is a mutation; repeating it, renaming to
  the same title, moving to the same folder, identical reorder and deletion of an
  absent container are no-ops and do not advance model state.

The accepted recovery policy replaces the earlier proposed append recovery.
A concrete counterexample is: [p,q,r,s,t] → delete {s,q} → [p,r,t] →
append recovery [p,r,t,q,s]. Exact restoration must produce [p,q,r,s,t].

## Model assumptions and proposed extensions

Two same-title books, five target pages, one other-book neighbor, one initial
folder, and finite scenario-specific IDs are synthetic. B identifies the target
notebook; p is its original first page. Integer generations/visits stand for
distinct identities without wraparound. Successful mutations advance generation,
visit and abstract write count once. Reopen serializes retained data and rotates
the visit without changing write count. This is not a file write/restart test.

Requests without generation/visit fields abbreviate an already admitted current
owner action. Explicit fields exercise stale comparisons; recovery always
requires its book, visit and trash generation. This API is test notation, not a
product issuer or validation schema. It does not model the consumable selection
draft handle: production finish consumes every attempt, including refusal.
The changed-order restore fixture is an intentionally intervened state outside
ordinary model transitions, used to challenge the independent receipt guard.

Previously proposed acceptance extensions remain clearly separate:

- UUID-based rename and folder placement preserve notebook/page identities and
  content. One-level folders, empty-book creation/deletion, and refusal to delete
  nonempty containers are modeled proposals, not complete product behavior.
- Atomic save-before-navigation is a single abstract transition. Cancellation or
  failed writes have no effect; success updates only origin payload and active
  selection. It does not model persistence internals or Retry.
- Selected export captures page identities in notebook order and deep payload
  values. Later edits/reorder cannot change that snapshot. Refusal publishes
  nothing; export writes nothing. PDF encoding and delivery are unmodeled.

Current [Library README](https://github.com/lukebrevoort/folio/blob/e14cbd11017ff2de94502a1451e67fd52d15a7c2/Library/README.md)
describes UUID filing rather than full CRUD.
[PDF Export README](https://github.com/lukebrevoort/folio/blob/e14cbd11017ff2de94502a1451e67fd52d15a7c2/PDF/Export/README.md)
describes whole-document export, not this selected-page extension.

## Fixed controls and reproducible counterexamples

All 22 named scenarios execute on the good model and each of the 15 mutants.
The output names failing scenarios and assertions. Counts are test scenarios,
not enumerated reachable states. Refusal checks compare the entire canonical
state; neighbor payload checks are independent of order.

Controls include nonadjacent exact recovery; wrong book, visit, trash generation
and remaining order; old visit after reopen versus fresh recovery; pending trash
structural refusal; active nonfirst and first-page protection; duplicate fresh
identity, reserved/live collisions, repeated targets and deep ink/paper copy;
empty folders and no-ops; invalid or empty selection; stale versus fresh action;
rename/move isolation; save/navigation cancellation and success; selected export
order/immutability; and JSON reopen retaining receipt/content.

Mutants ignore generation, cancellation/failure, visit, trash generation,
remaining order, pending trash, first-page protection, active protection or
reserved IDs; reuse duplicate IDs; alias copy payload; restore wrong IDs; append
recovery; export click order; or mutate a neighbor. Every mutant must fail a
named scenario. Examples beyond append recovery:

- Delete q, reopen, submit the old visit: refuse; a fresh recovery succeeds.
- Delete q, attempt duplicate r before restoration: no state change.
- With active r, delete r or p: each refuses for a distinct identity constraint.
- Reserve "held", duplicate q to "held": refuse; duplicate q to "fresh" succeeds,
  and edits to the copy cannot change q's saved ink or paper.

## Chosen-notebook PDF import: proposed, not implemented

The inspected [PDF integration contract](https://github.com/lukebrevoort/folio/blob/89c07bc7a31d89fd0577486ad8fbae4a8cec489a/PDF/Integration/README.md)
passes only a Library visit and gives each import a separate UUID.
[PDF/Import.swift](https://github.com/lukebrevoort/folio/blob/89c07bc7a31d89fd0577486ad8fbae4a8cec489a/PDF/Import.swift)
publishes a new package. Neither supplies an accepted contract for import into
a chosen existing notebook. No import transition or executed import test is
claimed here. Pending the Pages owner's exact contract, review these proposals:

| Scenario | Proposed observation; not yet product acceptance |
| --- | --- |
| Choose B among same-title B/C, confirm synthetic two-page import | One atomic result targets B by ID; C and its pages remain byte-identical. Insertion position, page IDs and fixed-page policy need owner definition. |
| Cancel or fail before publication | No imported pages, order change, target replacement or neighbor changes. |
| Complete from foreign notebook/expired visit or stale destination | Refuse without retargeting; a newly admitted action is the positive control. |
| Reopen after accepted import | Resolve the same chosen book and committed imported page IDs/order; untouched neighbor bytes remain equal. |

## Handoff and limits

Pages/Ink must map these abstract guards to the real issuer, writer and
publication boundary. Production page file retention, copy reservations,
reopen reconciliation, full Library management and selected export remain
integration work. Concurrent actors, invalid payload schemas, hierarchical
folders, trash purge, quota, disk faults and PDF import/encoding remain unverified.
No primary-app or hardware result follows from this model.

Only this directory is owned by the formal lane. No product APIs, official gate,
merge settings, real notes or private artifacts change. Main Promotion owns
the serial merge decision.

## Import extension at main 64001498f88be15ed546bc37cb797dfaf030761d

Run `node verification/formal/crud-identity/import-check.js`.
Hosted V8: 16 fixed cases passed and five mutants rejected. Both new-notebook
and chosen-existing-notebook destinations are accepted user intent; current
PDF/Integration/README.md still specifies new fixed packages. Slot 1 is an explicit
proposed insertion parameter, not accepted product policy. Owner decisions remain
for metadata, mixed PDF/ink ownership, destination eligibility and insertion UI.

The independent import oracle covers destination, writer/visit/revision admission,
save refusal, cancellation/failure then fresh request, atomic visible publication,
fresh independent IDs, retained handwritten order/content and neighbors, immutable
source bytes and original sheet index/crop/rotation. Reopen is JSON copying.
Duplicate/reorder/trash/restore/export are direct abstract fixture transforms that
check provenance preservation, not product action implementations. Five mutants
admit stale actions, leak partial publication, swap indices, alter a neighbor or
replace handwriting. No storage, parser, asynchronous lifecycle, Retry implementation,
mounted app or native execution is claimed.

The earlier e14 source mapping is historical. Current main integrates writable
notebook Pages transactions and selected PDF export; broad earlier missing-
integration statements are not a current audit. Existing-notebook import remains
absent in the inspected public contract. No exhaustive or shortest-trace claim.
