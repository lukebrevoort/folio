# Disposable canvas observation proposal

**Unimplemented. Native Eraser remains on hold.** Can one existing owner identify
a cancellation or a final drawing for exactly one contact on one page? The Linux
`replacement` case tests separate facts about the writer's behavior on disk.

## Scope for a separately approved diagnostic

Use a throwaway, memory-only PKCanvasView with two generated marks, outside the
writer, catalog, Exact mount and storage. No user material, file I/O, network,
screenshots or event injection. Start with Pen as a control. An erase trace
would require separate authorization on this disposable surface.

Observe only the test canvas's existing [delegate callbacks](https://developer.apple.com/documentation/pencilkit/pkcanvasviewdelegate)
and state transitions of its existing [drawing gesture recognizer](https://developer.apple.com/documentation/pencilkit/pkcanvasview/drawinggesturerecognizer)
through a removable target. Leave recognizer ownership, settings and input
routing unchanged. Observe the disposable host's own attach, interruption,
replacement and detach events. Remove the target when the run ends.

For each callback append one row on the main actor, in delivery order. Stop
collecting at 128 rows and flag overflow. Clear the rows when dismissed.

| Field | Observation |
| --- | --- |
| Sequence | Monotonic ordinal, callback name, recognizer state if delivered |
| Source | Local owner, page, visit and canvas generation ordinals at attachment, plus the current generation |
| Contact | Local recognizer sequence ordinal if attributable, otherwise unknown. Preserve ambiguity across overlap or replacement. |
| Drawing | Stroke count and equality to the initial and previous sample on that canvas. Compare only in memory. Discard bytes and identifiers. |
| Display | Record render callbacks separately from drawing changes. Do not infer the pixels shown or a saved edit. |
| Persistence | Always unavailable. The probe has no store. |

## Attempts to disprove the proposed boundary

Compare ordinary lift, interruption before lift, same-page replacement during
input, and immediate next contact. Inspect old and new generations separately.

* A different sample after a proposed final observation on the same sequence,
  including restoration to the baseline, refutes that observation as final.
* A known cancellation indistinguishable from a successful lift, an outcome
  crossing generations, or duplicate conflicting outcomes reject that mapping.
* Unknown attribution, missing callbacks, an unobserved interruption or an
  incomplete trace leave the question open. Never pair by proximity.
* End, rendering, gesture end, a quiet queue, teardown and the next contact
  cannot authorize a write. No timer, synthetic terminal event or success verdict.

Even a clean trace cannot supply a missing API guarantee. Shipping still needs
isolated preview bytes and an owner-bound, single-use completion or cancellation
for the matching contact and starting page revision. A cancelled or retired
preview must never reach history, replacement, Retry or a save ticket.

## Separate Linux persistence check

`bash verification/erase-settlement/check.sh replacement` uses #117's synthetic
host and temporary store. It compares the replacement's drawing at mount and
after old-view destruction, the whole saved record and Redo, then reopens in a
new process. This samples a canvas model, not physical pixels. The cold check
must also run on failure. A matching cold read of incorrect bytes confirms loss.
