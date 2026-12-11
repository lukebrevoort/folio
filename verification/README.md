# Run verification for an approval decision

Start in a clean checkout of the verification tool. Use a separate, disposable checkout of the candidate. The candidate can be on a different branch from this tool. Use approved local workspaces for the candidate and artifacts.

## Run Folio’s writing pilot

The runner needs Python 3.10+, Bash, and Git. For the portable lane, use a clean checkout of the [pinned Exact revision](../docs/verification.md), the pinned Cargo and Bun versions, Swift with Foundation, and Chromium. Prepare Exact’s browser build dependencies in the Exact checkout, including the Rust WASM target and the locked Cargo dependencies. These commands assume the toolchain is on PATH.

```sh
export EXACT_ROOT=/path/to/pinned/exact
export CHROME=/path/to/chromium
(cd "$EXACT_ROOT" && cargo +1.100.1 fetch --locked)

# Resolve the current draft PR head before filling in this value.
sha='replace-with-full-candidate-sha'
git worktree add --detach /path/to/folio-candidate "$sha"
private=$(mktemp -d)
python3 verification/verify.py run --checkout /path/to/folio-candidate \
  --sha "$sha" --output "$private/builder"
```

`evidence.json` has a stable schema, key order, and exit status. It contains the plan fingerprint, requested SHA, checkout HEAD, check environment, commands or steps, observations, and references to artifacts. Repeating a run with the same check results and recorded context produces the same JSON. Command logs are stored separately and may contain timing and temporary paths. Skim `approval.md` by lane and open the linked logs and captures as needed.

The runner writes a new owner-accessible directory outside the checkouts. Keep the entire output directory and any separately collected evidence private. Publish only the sanitized summary and verification source. The command’s output is local evidence. An existing output directory is an input error. Use a fresh destination for each run.

## Collect observations from other hosts

For a development Mac or physical iPad, follow the steps under each check in the generated brief. Start each run from the same full source SHA. Record the actual toolchain, device or simulator model and runtime, actions, outcomes, and proof that the tested build came from that SHA. Keep logs and attach screenshots and a short clip when they substantiate the behavior. The portable A/B, reopen, and fault checks cover a local storage fixture. The toolbar checks exercise synthetic strokes in an Exact-hosted browser. The mounted simulator, Pencil, and distribution checks each have their own evidence.

Create a private JSON file with `schema` set to `1` and a `checks` object keyed by the check IDs in [folio.json](folio.json). Omitted native rows are `not run`. This example declares a missing prerequisite using the same format as the synthetic sample.

```json
{
  "schema": 1,
  "checks": {
    "simulator-mount": {
      "sha": null,
      "status": "blocked",
      "environment": "Debian 13, x86_64",
      "observed": "",
      "reason": "This host has no Xcode or iPad Simulator.",
      "steps": [],
      "artifacts": []
    }
  }
}
```

For a `passed` or `failed` check, fill `sha` with the full tested SHA. Record a concrete `environment`, `observed` result, actual `steps`, and at least one artifact. Each artifact has a `label` and either a local file path in `location` (relative to the input JSON or absolute) or a private HTTPS link. For `failed`, `blocked`, or `not run`, give the reason. The runner validates this record and flags stale SHAs. The reviewer verifies that links, screenshots, clips, and logs support the outcome they submit.

Bring the native evidence back to the portable runner. An independent reviewer checks the actual draft head again, re-runs the checks from their own clean checkout, verifies the supporting native evidence, and regenerates the brief.

```sh
python3 verification/verify.py run --checkout /path/to/reviewer-checkout \
  --sha "$sha" --evidence "$private/native.json" \
  --builder "<builder name>" --independent-reviewer "<reviewer name>" \
  --output "$private/review"
```

The reviewer flags record who performed the independent pass. The runner checks distinct names and a distinct candidate checkout. Independence and manual observations are attested by the reviewer. A builder run leaves the independent review gate open. A CI job can support the specific behavior its logs show on the exact SHA. A green job summary or a run from an earlier SHA is insufficient evidence for other rows.

## Rollout states and exit codes

| State | What moves it forward |
| --- | --- |
| Implementation | The builder records the candidate SHA, positive and negative checks, and the gaps. |
| Independent review | A separate reviewer verifies that exact SHA in a separate checkout, reproduces the checks, and records evidence. A changed head starts a new review. |
| Awaiting Approval | Every check required for the selected decision has passed on the candidate SHA and independent review is recorded. Ask Luke for one explicit decision on that SHA and target. |
| Done | For a merge decision, GitHub records the approved candidate merged with its evidence and gaps. The runner stops its rollout tracking at Awaiting Approval. |

The pilot requires portable and mounted Simulator checks for the default `merge` decision. `--target internal-release` also requires real Pencil/iPad, signing, and matching TestFlight install evidence. Collect distribution evidence only within a separately authorized internal-release run. Record Luke’s internal-release decision separately from his merge decision. Status notices communicate progress and carry no approval.

| Exit | Meaning |
| --- | --- |
| 0 | Awaiting Approval for this SHA and target. |
| 1 | At least one mandatory check failed. |
| 2 | Evidence or review is incomplete. This includes blocked, skipped, missing, or stale mandatory evidence. |
| 3 | The runner could not produce a report due to a setup, input, or output error. |

Use the report’s `ready_for_owner_decision` and `owner_decision` fields for their separate meanings. For each row, `passed` means the check satisfied the expectation, `failed` means a check failed or did not produce its required output, `blocked` means a prerequisite or provenance check prevented a valid result, and `not run` means execution or evidence was omitted. `--skip-portable` produces an incomplete brief. A candidate checkout that changes during the run invalidates the gate.

## Reuse in another repository

Copy `verify.py` and replace `folio.json` with the repository’s trusted verification plan. Declare existing commands, prerequisites, expected observations, and optional output markers in the suites and checks. Put checks in the order their suites should run. Use `required` values of `merge`, `internal-release`, or `optional`. Add a `lanes` array to use project-specific section names. Use manual rows where the project needs observations a command cannot provide. Keep automated steps scoped to a trusted candidate and to disposable local data.

Run the synthetic example and exercise the runner’s gates through the command line. The synthetic fixture deliberately recovers an older revision so its expected exit is 1. It cannot qualify a candidate.

```sh
private=$(mktemp -d)
python3 verification/verify.py sample --output "$private/sample"
python3 -B -m unittest discover -s verification -p 'test_*.py'
```
