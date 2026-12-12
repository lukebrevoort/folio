# Pages readiness

Run the deterministic regression from the repository root with Python 3.10+ and Pillow.

~~~sh
python3 -B verification/pages-readiness/test_readiness.py
~~~

The test launches the verifier CLI against a synthetic Exact line-protocol process. Two controls pass, including delayed Continue and a blank first frame. Twelve controls must fail at the expected phase. Two more run the default reporting path with a protocol double. They withhold notebook verification even when every observation matches or a cloned instance claims a match. A withheld tap waits for stdin to close. Its stderr message is simulated. This checks driver handling of a missing response and does not reproduce a native main-thread stall.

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
| 0 | synthetic-pass | The explicit --synthetic control passed. This result cannot certify a native run. |
| 1 | fail | A required observation failed or timed out. |
| 2 | unverified | Readiness and ink were observed, but notebook identity remains unverified. Check the event as argument errors may also exit 2. |

The default command never certifies native same-notebook identity. Every terminal event sets sameNotebookVerified to false. Do not pass --synthetic for a native replay.

The candidate exposes a legacy display key and page IDs. A changed key, ordered membership or active ID fails. A cloned notebook with identical IDs and content cannot be distinguished without a durable notebook identity. The test does not infer that identity, inspect storage, or change app code. Native protocol, pixel calibration and timing still require an observed Simulator replay.
