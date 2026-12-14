# Portable artifact inventory

From the repository root with Python 3.10+ and no network, run

```sh
python3 -I -B verification/portable_receipt/test_inventory.py
```

This runs CLI controls and prints a synthetic example. It actually runs the
performance reporter on the checked-in invented trace. The fixtures replay independent Linux
captures of the two shell commands below at 1bd8d436. The ink output matched
a second run byte for byte. The Exact capture omits the harness command echo
and replaces the source and temporary directory prefixes with /source and
/tmp/build. The fixture logs stay independent of parser constants. The example
manifest uses a synthetic run ID and regenerates the digests locally.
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

The checker expects one contiguous Exact control block with one empty
positive diagnostic list, one plan checksum and one malformed exit of 1.
The next line must decode to a JSON error array containing syntax-expected-name
and excluding analyze-ambient-api. A checksum in a log does not establish
that the plan itself was delivered or that its bytes match.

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

## Offline source receipt exercise

From a Git checkout containing public merge `2b8a590` and its first parent, run
`python3 -I -B verification/portable_receipt/test_receiver.py`. It checks the
merge tree, two changed paths and raw blob digests against fixed Paper #89 pins.
The run ID and receiver are simulated. The origin input represents an observation
outside the receipt. A cloud origin fails even with a Homebase label and exact
bytes. Only the comparison can return `synthetic-match`. Both the comparison and
Linux inventory keep Homebase verification and Simulator scheduling false.

For an actual decision, obtain a fresh job ID and candidate pins independently,
then require an authorized receiver to verify its own clean checkout and bytes
and return evidence bound to that job through a trusted channel. This exercise
cannot authenticate a receiver, grant access or replace the host approval process.
