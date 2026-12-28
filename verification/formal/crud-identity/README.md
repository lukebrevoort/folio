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

## Import destination acceptance extension

Current comparison base is main 64001498f88be15ed546bc37cb797dfaf030761d.
Both new-notebook and chosen-existing-notebook import are accepted user intent.
The inspected [PDF integration contract](https://github.com/lukebrevoort/folio/blob/64001498f88be15ed546bc37cb797dfaf030761d/PDF/Integration/README.md)
still specifies new fixed packages. This oracle models an extension, not an
implemented existing-notebook import path.

Run `node verification/formal/crud-identity/import-check.js`.
Hosted V8: **22 fixed cases passed; nine mutants rejected**. Node is a reproduction
command, not an observed run. The earlier check.js remains 22 cases/15 mutants.

The import oracle checks explicit destination, writer/visit/revision admission,
save refusal, cancellation/failure then fresh request, atomic visible publication,
fresh independent IDs, retained handwritten order/content and neighbors, immutable
source samples and original sheet index/crop/rotation. New-notebook success also
checks the original notebook order. Reserved ID exclusion is a proposed
precondition; the oracle has no reservation persistence protocol.

Accepted Pages handoff rules (task-owner acceptance, not yet established by
public production import code): keep new fixed PDF notebook creation; insertion
into an existing notebook requires the currently open Library-created writable
notebook. Default insertion is after the active page; explicit end is allowed.
Original recovery notebooks, fixed PDFs and other parked notebooks refuse.
Fresh IDs preserve original immutable sheet index/crop/rotation with independent
ink. The remaining storage-format and UI integration details are not modeled.

Abstract recovery accepts exactly the original or the committed full snapshot,
refuses a mixed snapshot, and is idempotent. This is an invariant oracle, not a
recovery algorithm or implementation of persistence, Retry or diagnostics.

Reopen is JSON copying. Duplicate/reorder/trash/restore/export are direct
abstract fixture transforms checking provenance preservation, not product action
implementations. Nine mutants admit stale actions, leak partial publication, swap
indices, alter a neighbor, replace handwriting, ignore reserved IDs, admit ineligible destinations, misplace insertion or repeat a recovered insertion.
Failure flags represent refusal before the abstract atomic publication.
A fresh request after refusal is not an implementation of Retry or a claim
about ambiguous writes.

## Handoff and limits

The earlier e14 source mapping describes the original CRUD model. Current main
has integrated writable notebook Pages transactions and selected PDF export.
These model results do not verify either integration. Existing-notebook import
remains absent from the inspected production contract. No parser, filesystem,
asynchronous publication, mounted Exact app or native execution is exercised.
No exhaustive or shortest-counterexample claim is made.

Only this directory is owned by the formal lane. No product APIs, official gates,
merge settings, real notes or private artifacts change. Main Promotion owns
the serial merge decision.
