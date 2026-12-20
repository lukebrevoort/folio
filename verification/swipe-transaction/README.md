# Bounded verification of a final-page swipe

Run from the repository root with Node.js or with Folio's existing Bun runtime.

```sh
node verification/swipe-transaction/check.mjs
# or
bun verification/swipe-transaction/check.mjs
```

The checker uses the JavaScript standard library. A failed trace, invariant, or
mutant expectation throws. No installation, network, files, browser or app build
is needed. For the recorded bounds expect nine named traces, 30,903 reachable
states, 498,996 checked transitions, maximum shortest distance 24, and 44 caught
mutants. The 1,800 reservation and 7,200 publication edges count possibilities
across distinct states. Each individual history permits at most one new page.

## Claim and boundary

The initial selection is B. Only a fresh, fitted forward gesture on the last
page may reserve the new ID C. The source must have a confirmed current save.
A draft gesture can request that save and wait for its own matching reply.
A gesture that **starts during** a pending save cannot inherit the reply.
A refusal consumes the gesture. Retry can save B by itself. A new gesture is
required after Retry.

Before issue, a reported interruption retires the gesture even if fit or the
same page returns. After issue, cancellation cannot retract an in-flight
publication. The writer may have published C, but the old owner must return
`reconcile` and stay locked. The model distinguishes the authoritative notebook
selection from the reply to the retired owner. It makes no promise of progress
if a reply never arrives.

Publication preserves the original order prefix, A's identity and mark, and
B's last saved edit and revision. Exactly the reserved C is appended, active,
empty and at revision zero. An uncertain result represents either a commit or
no commit. Neither permits another append by the same owner.

## Correspondence with the public sources

The reference snapshot is `0224ec6d073f8e56ba59c744ba4c7df3e86020ec`. Paths below
identify the code whose contract the model abstracts.

| Model input or state | Reference |
| --- | --- |
| `down`, `lift`, `zoom`, `fit` | [PageSwipe.Context and decisions](../../Viewport/PageSwipe.swift#L18-L186). A valid lift abstracts a direct on-paper left swipe of 80 points with zero vertical displacement. Zoom stands for non-fit or horizontal pan room. |
| `cancel`, `mixed`, `pencil`, `reactivate`, `stale-context` | [NotebookNavigation](../../Viewport/Navigation/NotebookNavigation.swift#L82-L171) checks owner, session, page, order, generation, captured revision and token. A stale context at lift combines mismatching owner, page or order. Transient conflicts require a delivered interrupt. |
| `edit`, `ok(i)`, `refuse(i)`, malformed results | [InkPages.Edit and persist](../../modules/apple/InkPages.swift#L14-L17), [navigation commit](../../Viewport/Navigation/NotebookNavigation.swift#L136-L163) and [synthetic save callback](../../Viewport/Navigation/Tests/NavigationCheck.swift#L59-L69). A callback for another invocation is ignored. A mismatched edit, page or visit on the current invocation can follow a successful source write, but cannot authorize a turn. `no-advance` carries no newer revision. |
| `issued`, `publish(i)`, `lost-before`, `lost-after` | [InkNotebook.create](../../modules/apple/InkNotebook.swift#L85-L100), [publication validation](../../Viewport/Navigation/NotebookNavigation.swift#L167-L181) and [reconciliation](../../Viewport/Navigation/NotebookNavigation.swift#L258-L269). The model collapses storage into a reservation and an abstract publication outcome. |
| `offer-draft`, held save, repeated lifts | [#119](../../Viewport/Navigation/Tests/NavigationCheck.swift#L205-L304) exposes the draft again after refusal, then allows a **new** gesture to request a save. |
| `retry`, zoom exclusion and duplicate release | [#124](../../tests/pages-swipe/Adapter.swift#L38-L92) keeps refusal blocked until Retry. Its preview delivers both swipe endpoints together. The checker separately explores down, lift and callback ordering. |

## Search and limitations

- Four roots combine an already saved source or a draft with order AB or BA.
  BA is the non-final control. It stops at the existing-neighbor branch.
  The model excludes the subsequent open of that existing page.
- One serialized writer, two source edit versions, five down attempts, one
  same-page reactivation and one explicit save-only Retry. There is no edit or
  owner replacement during a save. Interrupts can arrive during the await.
  IDs are symbolic and unique. The gesture ordinal stands for a fresh token.
  Local numbering restarts on reactivation and the pointer slot can be reused.
  A blocked contact can still lift. Negative request IDs denote Retry.
- The input generator includes repeated lifts, old and conflicting replies to
  sent requests, foreign publication callbacks and both lost-reply outcomes.
  The model assumes a truthful source snapshot and a single publication owner.
  No actual filesystem, competing process, timing, frame, Pencil, UIKit, catalog
  or device behavior is verified. The JavaScript model can drift from Swift.
- Breadth-first search visits the complete finite graph under these bounds.
  The history monitor tracks eligible contact and save authority separately
  from the controller's finger and armed flag. The state key includes that
  history. Every edge is checked before deduplication, including self-loops.
  In particular, all 353,466 ignored lifts and obsolete callbacks must preserve
  every state field. A pending save or an interruption before issue must
  leave the reserved ID empty, independent of the controller's issue flag.
  Depth is the greatest shortest distance from any root. Delays and duplicate
  deliveries can repeat indefinitely without increasing that distance.
- Each mutant changes one rule. A separate search must report the expected
  invariant and shortest event count. For example, reusing a local number
  fails from `AB/saved` with `down → reactivate → down → lift(1)`.
  The second down belongs to the new visit. The old lift must be ignored.
  A control that drops a valid turn checks that blocking all creation fails.
  Later-attempt controls skip cancellation on the second turn, lose a later
  refusal and omit the fifth down's save. A stale success that silently
  reoffers a refused draft can preserve the graph counts, so compare the
  per-edge checks and counterexamples even when the counts match.
