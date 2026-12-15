# Finite paper viewport

This isolated draft leaves the Exact app and existing ink delegate unchanged. The coordinator must stage both Swift sources in the native module before integration. No additional scroll view, gesture recognizer, drawing transform, save task or delegate is installed.

## Integration contract

1. In `modules/apple/FolioInk.swift`, keep one `PaperViewport` per stable page UUID in the owning notebook, on the main actor. Persist nothing. Supply fixed paper dimensions in original drawing points and the usable canvas bounds after layout. The fixture's 1000 × 1500 sheet is synthetic. Pick dimensions that accommodate existing ink before enabling this for legacy pages. Never crop or rewrite an archive to fit.
2. In `InkSurface.install`, call `detach()` on the outgoing policy before replacing its canvas, including during undo. Retain its settled view. On the new canvas, keep the existing Pencil and Simulator policies, set its drawing, then call `configure` once at nonzero size and initial unit zoom before attaching the existing delegate. Reuse the canvas's native pinch and two-or-more-finger pan. The navigation recognizers accept direct touches only. Leave drawing and undo ownership with PencilKit.
3. Route scroll callbacks only for the current canvas and matching page. Call `begin()` on the first drag or zoom and retain its token through overlapping gestures and deceleration. Call `sample` with absolute zoomScale and contentOffset on scroll and zoom, then `centerPaper` on zoom. Draw paper behind the canvas using the same frame. Its top left is `viewPoint(.zero)`. Margin hits map outside the paper. The host must verify clipping and prevent writing in those margins before shipping.
4. End once both recognizers and deceleration settle. On cancellation or interruption, discard the interaction with `end(token, cancelled: true)` and restore after tracking stops. Ignore callbacks during programmatic restoration and without a live token. On bounds change use `resize(to:)` and restore. A Fit action calls `reset()` then restore. Defer these changes while `allowsTransition` is false. Never forward viewport events to ink capture or saving.
5. Zoom ranges from full-page fit to eight times fit, a provisional interaction choice. Each undersized axis centers independently. Rotation preserves settled relative zoom and center where possible, clamping at paper edges.

## Portable verification

From the repository root run

```sh
check=$(mktemp -d)
swiftc -module-cache-path "$check/cache" -swift-version 5 -warnings-as-errors \
  Viewport/*.swift Viewport/Tests/ViewportCheck.swift -o "$check/check"
"$check/check"
```

Expect 72 bounded frames and 216 round trips. The fixture also checks anchored zoom, pan, cancelled and stale callbacks, separate pages, reset, portrait to landscape and back, invalid geometry and nonfinite samples.

## Native acceptance still required

After integration run `EXACT_ROOT=/path/to/exact bash scripts/run-ios.sh` on a development Mac. On Writing paper, mark fixed landmarks, pinch around one, pan with two fingers to each edge, rotate, interrupt a pinch, switch pages and undo. Fit should recover the original sheet with each mark on its landmark. Compare drawing bytes and save revisions across navigation alone. Verify alignment, margin behavior, simultaneous recognizer cancellation and zoom limits on the actual canvas. On iPad check Pencil strokes, palm rejection and two-finger navigation together. Linux excludes the UIKit adapter and cannot establish any of these behaviors.
