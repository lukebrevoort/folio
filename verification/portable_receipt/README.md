# Portable artifact inventory

From the repository root with Python 3.10+ and no network, run

```sh
python3 -I -B verification/portable_receipt/test_inventory.py
```

This runs CLI controls and prints a synthetic example. It actually runs the
performance reporter on the checked-in invented trace. The Exact and Swift logs
are test doubles. The example IDs describe the reference revision only.
No app build, timing measurement or native result follows from this example.

## Reviewing a private Linux run

Use a clean candidate and a fresh private directory per run. Take the expected
commit and tree from that checkout, and the unique run ID from the initiating
job independently of the submitted evidence. For example, with CANDIDATE,
OUTPUT and RUN_ID set by the operator, run

```sh
python3 -I -B verification/portable_receipt/inventory.py "$OUTPUT" \
  --commit "$(git -C "$CANDIDATE" rev-parse HEAD)" \
  --tree "$(git -C "$CANDIDATE" rev-parse 'HEAD^{tree}')" --run "$RUN_ID"
```

Use this checker with the 1bd8d436 suite definitions. These are the three
inputs it understands. Preserve the producer exit status before further
processing. Do not substitute the status of a log copier.

| Private file | Producer at candidate root | Evidence inspected |
| --- | --- | --- |
| exact.log | `bash scripts/check-exact.sh` with combined plain stdout and stderr | Diagnostics, plan digest, malformed control, parsed native tests and the existing folio.json Bun case checks |
| ink.log | `bash verification/ink-check.sh` stdout on Linux | Six ordered portable archive and page checks |
| performance.json | `python3 -I -B verification/performance/report.py verification/performance/synthetic.json` stdout | Full regenerated synthetic report, including the fixture's original reference IDs |

The producers have their own dependencies. Only inventory and its example
require just Python. Have the producer record the following manifest.json
shape, replacing placeholders per artifact with actual values. Use lowercase
SHA-256 over the exact file bytes. Omit an unavailable row to report a gap.
Keep a failed row with its exit code even if the file is missing.

```json
{
  "schema": 1,
  "portable": {
    "exact": {"commit": "<full SHA>", "tree": "<full tree SHA>", "run": "<job ID>", "exit": 0, "sha256": "<digest>"},
    "ink": {"commit": "<full SHA>", "tree": "<full tree SHA>", "run": "<job ID>", "exit": 0, "sha256": "<digest>"},
    "performance": {"commit": "<full SHA>", "tree": "<full tree SHA>", "run": "<job ID>", "exit": 0, "sha256": "<digest>"}
  },
  "apple": {"xcode_build": "not-run", "pencilkit_archive": "not-run", "simulator_reopen": "not-run"}
}
```

Review both top-level and per-file issues. Successful rendering exits zero
even for missing evidence or a producer error. The report retains each valid
producer exit code. Invalid CLI arguments exit 2. Tests exit nonzero on
assertion failure. There is no score, workflow decision or automatic launch.
A stale run means a mismatched job ID. Digests and IDs detect inconsistencies
but cannot authenticate the producer or detect deliberately relabeled output.
Keep raw logs, job provenance and generated reports private.

## Remaining Apple work

The first SDK checks are compiling the iOS target with Xcode and exercising
the conditional PencilKit drawing round-trip in tests/ink/InkPagesCheck.swift
with PencilKit available. Linux substitutes portable bytes. Parsing Exact tests
does not mount a canvas. Separately verify a staged Simulator app with the
existing host preflight and a disposable synthetic store, then check actual
drawing, save, relaunch and editable recovery. See the parent verification
README. Native results belong in separate evidence. This renderer always
emits native_verified false and flags any changed or missing Apple declaration.
