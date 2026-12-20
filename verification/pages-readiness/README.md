# Pages readiness

Run the deterministic regression from the repository root with Python 3.10+ and Pillow.

~~~sh
python3 -B verification/pages-readiness/test_readiness.py
~~~

The suite exercises 33 synthetic cases. Only the two built-in controls can produce synthetic-pass. Use --control normal or --control delay with the exact JSON fixture below, a new output directory and no driver. The verifier launches its sibling test_readiness.py with the selected scenario under isolated Python. It rejects substituted fixtures and external commands. The delayed control waits before acknowledging Continue and shows a blank frame before ink. The withheld operation 5 control waits for stdin to close and simulates the warning. It exercises a missed reply without diagnosing a native main-thread stall.

The pinned Exact CLI exchanges ordered lines. It does not supply a per-request nonce. The verifier rejects unsolicited buffered output and checks tapped against the numeric ID from the preceding tree for each button. A missing acknowledgment leaves the result unverified. A matching ID alone cannot rule out replay. An external driver, even one labeled --synthetic, cannot produce a positive readiness verdict.

## Native replay gate

Use an authorized, isolated iPad Simulator with the pinned Exact agent and an already staged Pages preview build. The integration branch alone does not supply that private build. Use only pre-seeded disposable storage with Library open and a known blue stroke high left on the remembered page. Do not reset it. Fix orientation, scale, viewport and text size. Use a prior independent reference image to calibrate the two tight rectangles in screenshot pixels, left/top inclusive and right/bottom exclusive. Put the real synthetic IDs in creation order in a private fixture file. The numbers here illustrate the test double only.

~~~json
{
  "notebook": "legacy",
  "pages": ["00000000-0000-4000-8000-000000000001", "00000000-0000-4000-8000-000000000002"],
  "active": "00000000-0000-4000-8000-000000000001",
  "strokes": 1,
  "size": [200, 240],
  "paper": [20, 60, 180, 220],
  "badge": [80, 10, 120, 50]
}
~~~

~~~sh
python3 -B verification/pages-readiness/verify.py --launch 90 --timeout 12 \
  "$FIXTURE" "$NEW_PRIVATE_OUTPUT" bun "$EXACT_ROOT/scripts/agent.mjs" ios \
  --app "$STAGED_APP" --json --stdin --touch agent --storage "$SYNTHETIC_STORE"
~~~

Keep output outside the repository. Use a new directory for each run. The command sends clock data, state legacy, state writing, tree, then tap library-continue as its fifth operation. That ordinal belongs to this scenario only. Each request is logged before dispatch. A missed response during Continue does not identify the work blocking the main thread. The writer phase begins once writing.inLibrary is observed false. It requires the mounted canvas, expected stroke count and Pages control before tapping Pages once. Subsequent phases distinguish the sheet, native preview node, high-left blue pixels, visible white check on green, and a final identity check. The visual thresholds target the calibrated synthetic fixture only.

Inspect events.jsonl for monotonic elapsed milliseconds, phase budgets in seconds, operation numbers, commands, reply digests, state summaries and pixel counts. The driver stderr and latest PNG stay with the report. A missing final event is inconclusive. No retry resets a phase deadline. Compare the same short scenario under controlled conditions before drawing any timing conclusions.

## Interpreting the result

| Exit | Final event | Meaning |
| --- | --- | --- |
| 0 | synthetic-pass | A built-in fixed control passed. This result cannot certify a native run. |
| 1 | fail | A required observation failed or timed out. |
| 2 | unverified | Evidence is insufficient or externally supplied. Check the event as argument errors may also exit 2. |

The default command never certifies native same-notebook identity. Every terminal event sets sameNotebookVerified to false. An external run always sets readinessObserved to false. observationsComplete means the checks reached the end, without proving provenance. The legacy --synthetic label grants no trust.

The screenshot must explicitly report JSON Boolean true for front. The active page must have the sole current marker, visible before capture and at confirmation. Pixel checks trace one connected white component through both arms of the check against a green surround. Four disconnected highlights cannot satisfy it. The cropped image is a fixture-specific check and requires separate native calibration.

The candidate exposes a legacy display key and page IDs. A changed key, ordered membership or active ID fails. A cloned notebook with identical IDs and content cannot be distinguished without a durable notebook identity. The test does not infer that identity, inspect storage, or change app code. Native protocol, pixel calibration and timing still require an observed Simulator replay.

## Catalog writer frame regression

This separate Linux test covers a red triangle on synthetic paper. It checks the writer itself.
The legacy preview test above checks a blue thumbnail and a selection badge.

With Python 3.10+ and Pillow 9.1+, run from the repository root.

~~~sh
python3 -IB verification/pages-readiness/test_catalog_frames.py -v
~~~

Only `visible-pair` is a clean result. It requires two or more consecutive, non-overlapping
samples, each with the expected mark. Identical PNG bytes are fine on separate requests.
Every sample must start and end on the same clean, mounted notebook, page, visit and revision
with matching catalog and writer page order, a reachable position, one model stroke and
the original ink bytes in the stored page. Each crop must be one opaque PNG frame.
The tests supply the request sequence and times. They cannot authenticate a capture.

| Observations | Interpretation |
| --- | --- |
| One blank or one visible | One sample cannot establish persistence |
| Repeated blanks | No visible mark in the sampled frames |
| Blank then two visible | Late appearance, retaining the initial failure |
| A wrong mark, lost visibility or incomplete recovery | No clean result |
| Different owner, archive, revision or visit | Reject the comparison |

### Exercise the public bind code

With a Swift 6 Linux toolchain, set CATALOG to a separate clean checkout of the
[pinned public catalog](https://github.com/lukebrevoort/folio/commit/7399ad28f86a2a17f1fa6448c1bb2f0650a5768c).
For a new checkout outside this repository, run the first line once.

~~~sh
git clone --single-branch --no-tags --branch retest/catalog-demo-7399ad2 https://github.com/lukebrevoort/folio.git "$CATALOG"
python3 -IB verification/pages-readiness/replay_bind.py "$CATALOG" --swift-version 5
python3 -IB verification/pages-readiness/replay_bind.py "$CATALOG" --swift-version 6
~~~

The replay reads Git blobs using the [catalog pins and manifest](../portable_receipt/ipad_inputs.py).
It compiles the original CatalogCanvas class with its adapter, session, receiver and file-backed
storage in a temporary directory. The Linux build substitutes Glibc for Darwin in PageStore.
View geometry, the module host, stroke codec and paper crops are test doubles.
A stale visit, absent window, zero bounds and hidden paper must each remain unmounted.
Repeated layout must attach just once. The same four mounted reads then accompany a blank
pair, a different red mark and a matching pair. Only the matching pair qualifies.

These tests do not measure presentation latency or run Exact, UIKit or PencilKit.
They cannot verify an installed app, grant device access or diagnose why a frame was blank.

### Check visibility after attachment

Use the same clean public catalog and Linux prerequisites. This optional diagnostic skips
the image classifier and prints JSON. A zero exit means the expected model states were
observed. The report always labels rendering as `unverified`.

~~~sh
python3 -IB verification/pages-readiness/replay_bind.py "$CATALOG" --swift-version 5 --mount-visibility
python3 -IB verification/pages-readiness/replay_bind.py "$CATALOG" --swift-version 6 --mount-visibility
~~~

Each stage compares two state reads on one visit with the original stored page.
`mounted` and `publishedMarks` come from the receiver. `publisher` identifies the canvas
holding the adapter's current binding. `subject` is the view being inspected.
`geometry` checks windows, hidden flags and paper size. `visible` and `publisherVisible`
use each view's local visibility predicate. None of these fields measures pixels.

- Removing the window, hiding the paper or parent, or reducing paper bounds to zero
  leaves the published count at one while the original view loses visibility.
- In a forced same-visit overlap, the replacement has usable geometry and zero marks.
  The detached original still publishes one. Releasing it clears the report. Projecting
  again binds the replacement. Ordinary retirement clears publication even though the
  retired view retains its drawing.
- Ordinary page navigation issues a new visit. To investigate a blank frame, compare the
  onscreen canvas and visit with the publishing canvas and visit at capture time. This
  fixture cannot establish that a replacement occurred or that ink reached the screen.

## Visible ink across visits

On Linux with Swift 6, Python 3.10+, Pillow, Playwright and installed Chromium
(on PATH or via CHROME), run from the repository root.

~~~sh
bash verification/pages-readiness/visible-ink.sh
~~~

This offline regression uses the public InkNotebook, InkPages and PageStore.
It builds in a fresh temporary directory with the Linux import substitution
from the ink check. Page 1 → 2 → 1 → 12 exercises a return and a far jump.
Each seeded marked page has two horizontal strokes at a different height.
Page 11 is intentionally empty. Each checkpoint requires two consecutive
Chromium screenshots bracketed by model and file reads. A separate Pillow
reference checks every pixel at 180 × 160, scale 1. This exact comparison
is specific to solid, integer-aligned strokes on white paper.

A Chromium pen pointer draws one line on Page 12. The first pair checks the
live canvas after persistence. Undo and Redo render the returned Swift
archives at revisions 2 and 3. After visiting Page 11 a new Swift process
resumes there and selects Page 12 again. All eleven other page files must
stay byte-identical. The command fails if any negative control passes or
fails for a different reason. Controls reuse captured browser pixels and
the synthetic catalog triangle.

The canvas, line codec, visit tokens and pen events are synthetic. Visits
are assigned by the probe and cannot authenticate an image. Identical
pixels relabeled with fresh metadata cannot be distinguished. This checks
neither native capture timing nor Exact, PencilKit or a physical Pencil.
The overlap in the bind diagnostic is a separate model control. Neither
test establishes the cause of a blank frame on a device.
