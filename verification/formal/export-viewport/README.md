# Export and viewport acceptance oracle

Run with an already installed Node runtime:

```sh
node verification/formal/export-viewport/check.js
```

Base: 9d084ecd9f329fab89d676ff0390579a12f5b9fb; tree
781f92d48ecaa207c0a5ebac84bed1f1c6ee461d.

This deterministic synthetic state machine checks 14 fixed traces and rejects six
naive model variants. It is not an exhaustive state-space search, shortest-trace
proof, Folio runtime test or refinement proof. The source was executed in hosted
V8 with a console sink. Linux scratch write/clone calls aborted before dispatch;
no clean-checkout or Node execution is claimed yet.

## Contract and ownership

Export is a proposed owner contract: no export implementation was identified at
the pinned base. Export admission requires a saved snapshot. The snapshot includes
ordered nested content, page and revision; later edits or navigation may proceed
without changing it. Completion belongs to the admitted job, not current selection.
Cancel or supersession consumes that job; an old completion cannot publish a new
job. A save-refused admission publishes nothing. Export itself does not write the
document. Refusal is a synthetic boolean, with no storage fault mechanism or Retry.

Pages/Ink must agree on this contract and map it to the actual action/receipt and
export implementation before claiming product coverage. This lane owns only this
directory. Shared app/shell/writer and export runtime changes belong to their owners.

Viewport mapping is manual: [PaperViewport](https://github.com/lukebrevoort/folio/blob/9d084ecd9f329fab89d676ff0390579a12f5b9fb/Viewport/PaperViewport.swift)
has immutable pageID and presentation transforms; [PageSwipe](https://github.com/lukebrevoort/folio/blob/9d084ecd9f329fab89d676ff0390579a12f5b9fb/Viewport/PageSwipe.swift)
requires fitted/idle/owned contact, matches origin, latches interruption and consumes
append publication. The model epoch represents that invalidation, not an existing
wire field. All model states are at the last page; existing-page/backward turns,
numeric geometry, thresholds and platform input are deliberately not modeled.
The swipe transition abstracts one accepted append as atomic, not its implementation.

## Acceptance matrix

- Capture export; edit nested live content; append a page; complete the original
  job: publication retains exact captured page/revision/content and adds no write.
- Refuse admission; export; complete: no pending export or publication.
- Cancel; create a new export; finish old job: no change. New completion succeeds.
- Zoom, pan or rotation: page/order/revision/content/write count unchanged.
- Zoomed swipe: refused. Fresh explicit fitted last-page swipe: one append.
  Repeated token: no second append.
- Zoom then return to fit: original swipe still refused (interruption latch).
- Rotation: previously captured export action refused; fresh export works.
- Missing explicit intent, single contact, idleness, forward direction or threshold:
  no append.

Mutants read live content at completion, publish after refusal, ignore completion
identity, mutate page on viewport change, omit fitted guard, or ignore action
identity. Each must fail at least one named trace; successful controls prevent a
globally disarmed oracle. Printed names are reproducible counterexample scenarios,
not claimed minimal counterexamples.

## Limits

No exporter format, image/PDF output, filesystem publication, cancellation timing,
multi-page export, numeric viewport accuracy, real write count, native pixels or
mounted Exact behavior is verified. Synthetic write counts are oracle bookkeeping.
No production/shared files, dependencies, private inputs, hosted CI, native or
release operations are needed. Main Promotion alone owns merge decisions.
