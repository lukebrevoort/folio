# Bounded save and Retry model

Run with an already installed JavaScript runtime; no packages or build:
```sh
node verification/save-model/check.js
```

This checks a finite abstraction, not Folio's Swift/TypeScript execution or a
refinement proof. It changes no product code. It neither runs native code nor
dispatches Actions.

## Exact sources

- Integration base: `0224ec6d073f8e56ba59c744ba4c7df3e86020ec` (writing/integrated-folio).
- Evidence PR #127: `114ca508ce8892bf12a798ab788355d1d685d205`.
- Actual catalog implementation used by that PR's runner:
  `7399ad28f86a2a17f1fa6448c1bb2f0650a5768c`.
- PR #127 applies only its test patch to that catalog source and checks resulting
  tree `ccb86a8f21b799b44855e002ee7d6faac62aa2ad`.

The public PR body reports Linux interrupted-Retry checks and delayed-publication
negative controls. Those are prior empirical evidence, not rerun by this model.
The model does not establish that the integration branch contains the catalog
implementation. Rebase or implementation changes require mapping review.

All implementation links below are pinned to the actual catalog commit.

| Model transition/state | Implementation mapping | Abstraction boundary |
| --- | --- | --- |
| capture, pending, failed | [CatalogReceiver.capture/persist](https://github.com/lukebrevoort/folio/blob/7399ad28f86a2a17f1fa6448c1bb2f0650a5768c/NotebookPages/Sources/NotebookPages/CatalogReceiver.swift#L147-L186) | One admitted capture, valid opaque archive; no concurrent superseding capture. |
| ticket, issued, session, durable_commit | [PageStore.prepare/commit](https://github.com/lukebrevoort/folio/blob/7399ad28f86a2a17f1fa6448c1bb2f0650a5768c/Storage/Sources/FolioStorage/PageStore.swift#L101-L116) and [write](https://github.com/lukebrevoort/folio/blob/7399ad28f86a2a17f1fa6448c1bb2f0650a5768c/Storage/Sources/FolioStorage/PageStore.swift#L57-L61) | Commit succeeds only after the replacement is available to another receiver process. This is an assumption about storage. |
| retry_before_action, rejected origin classes, blocked_navigation | [perform](https://github.com/lukebrevoort/folio/blob/7399ad28f86a2a17f1fa6448c1bb2f0650a5768c/NotebookPages/Sources/NotebookPages/CatalogReceiver.swift#L237-L299) and [route](https://github.com/lukebrevoort/folio/blob/7399ad28f86a2a17f1fa6448c1bb2f0650a5768c/app.ts#L107-L156) | Before/admission/action collapsed into one step; malformed old edit, book, page, visit are guard equivalence classes, not parsed request enumeration. |
| success_receipt, duplicate_action | [receive](https://github.com/lukebrevoort/folio/blob/7399ad28f86a2a17f1fa6448c1bb2f0650a5768c/NotebookPages/Sources/NotebookPages/CatalogReceiver.swift#L340-L389) | Consumed admission and completed serial represented by stage; no integer overflow, serial reuse or concurrent routes. Duplicate means same admitted action, not duplicate raw PageStore.commit, which can rewrite identical bytes. |
| after_read_confirm, readbackEdit | [route receipt and after validation](https://github.com/lukebrevoort/folio/blob/7399ad28f86a2a17f1fa6448c1bb2f0650a5768c/app.ts#L154-L180) | Valid matching readback is one transition; mismatched wire fields and parsing are outside this model. |
| restart_reopen, active/ar | [activate](https://github.com/lukebrevoort/folio/blob/7399ad28f86a2a17f1fa6448c1bb2f0650a5768c/NotebookPages/Sources/NotebookPages/CatalogReceiver.swift#L188-L217) | Reopens the existing saved target using already established catalog/position; it does not model notebook creation/navigation. |
| stale session ticket | [PageStore.commit session guard](https://github.com/lukebrevoort/folio/blob/7399ad28f86a2a17f1fa6448c1bb2f0650a5768c/Storage/Sources/FolioStorage/PageStore.swift#L111-L115), [CatalogSession](https://github.com/lukebrevoort/folio/blob/7399ad28f86a2a17f1fa6448c1bb2f0650a5768c/NotebookPages/Apple/CatalogAdapter.swift#L155-L197) | Retained oldTicket is a test probe/ghost, not a claim that a real process can retain memory across death. |
| neighbor [11,22] | Target-specific PageStore URL and PR #127 full-directory comparison | Two immutable synthetic representatives: same-book neighbor and other-book neighbor. Not an exhaustive filesystem model. |

## Assumptions and propositions

Single writer, one selected existing target, fixed catalog/history, valid synthetic
archives and stable ownership during each collapsed operation. Edit IDs 1 and 2
also represent distinct payloads; durable revision and payload move together.
No arbitrary external writes, torn records, corruption, quota exhaustion, or
revision overflow. An I/O refusal occurs before replacement and preserves disk,
pending edit and prepared ticket. An error reported after a replacement is **not**
covered; source behavior for that ambiguity remains empirical.

"Durable" here means process-restart persistence: the disk snapshot survives
receiver termination. It does not mean fsync, directory synchronization, OS
reboot or power failure. PageStore uses Foundation atomic write; this model adds
no stronger claim about it. Delay is an unbounded self-loop before commit.
Restart may occur before commit, after commit but before receipt, after receipt,
or after confirmation. It discards volatile pending edits, tickets and route
state, then reopens disk. Losing an unacknowledged edit at this boundary is allowed.
A saved commit survives even when its reply/readback is dropped.

Safety is checked on every reachable transition without fairness:
acknowledged and confirmed edit IDs never exceed the saved edit ID; confirmation
never exceeds a matching-readback witness; refusal preserves pending/ticket/disk;
reopen loads saved payload and revision; a successful commit writes its exact
ticket; rejected origin/session requests, duplicate actions and blocked navigation
have no effect; both neighbors remain unchanged. Monotonic distinct edit IDs and
single-writer order are essential to the saved-ID inequalities.

Conditional recovery is separate: in each eligible failed-pending idle state with
an attempt remaining, the cooperative suffix retry -> commit -> receipt -> matching
readback reaches saved, clean, confirmed state in four transitions. This is
**existential bounded recovery reachability**, not a checked temporal-liveness
theorem. Interpreting it as eventual Retry completion requires a user to choose
Retry, no more restarts/edits, eventual successful storage, no permanent
reply/readback loss and scheduling of each enabled progress step. Fair Retry
selection alone is insufficient. There is no automatic retry loop here, and
budget-exhausted states are excluded only from recovery, never from safety.

## Executed evidence

The exact JavaScript source was executed in the hosted functions V8 runtime with
a supplied console.log sink, without dependencies, network inside the model, or
filesystem. The standalone Node command above is the portable reproduction
entry point; a local Node/Swift test run is not implied.

Bounds: two captures, four total save/Retry attempts, two process restarts,
one target and two representative neighbors. BFS exhausts the complete reachable
finite graph: **570 states, 1,504 edges, maximum shortest-state distance 16**.
Delay/rejected/duplicate self-loops are included. This is not depth-limited search.
All 37 eligible failed-pending states pass the four-step recovery check.

The explicit 18-transition known-good witness covers initial refusal, delay,
Retry confirmation, reopen, stale ticket rejection, second edit/refusal/Retry,
lost readback, second reopen. Final disk/active payload is 2 at revision 2;
last confirmed payload remains 1, while acknowledged is 2. Neighbors remain
[11,22]. Every named good transition has an asserted reachable witness.

Nine **model** mutants are killed. They are not mutations compiled into Folio.
Breadth-first search reports a shortest counterexample in each mutated graph;
ties follow transition insertion order. The executable prints complete traces.

| Mutant | First violated property | Shortest transitions |
| --- | --- | ---: |
| early_ack | receipt_implies_saved | 3 |
| lose_pending | refusal_preserves | 3 |
| stale_origin | rejected_request_has_no_effect | 2 |
| allow_navigation | pending_navigation | 2 |
| neighbor_write | unchanged_neighbors | 3 |
| duplicate_action | duplicate_has_no_effect | 5 |
| confirm_without_read | confirmation_requires_read | 7 |
| reopen_old | reopen_saved_snapshot | 4 |
| old_session | rejected_request_has_no_effect | 4 |

## What remains empirical

Source-to-model mapping is manual, not machine-checked refinement. Atomic write
and error semantics, real store/receiver execution, parsing and serial correlation,
actor reentrancy, host lifecycle races, concurrent/superseding edits, exact catalog
and file bytes, PencilKit encoding/rendering/editability and native relaunch remain
outside this proof. PR #127's process-exit tests support a narrower boundary than
OS reboot/power-loss safety. No app readiness or P0 release GO follows from this
bounded-model result.
