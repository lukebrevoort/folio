# Run verification for an approval decision

Start in a clean checkout of the verification tool. Use a separate, disposable checkout of the candidate. The candidate can be on a different branch from this tool. Use approved local workspaces for the candidate and artifacts.

The builder demonstrates a passing baseline and a failing control. The independent reviewer runs the same entry point against the exact immutable head with synthetic data. Put the expected behavior, observed result, command, SHA, environment, and artifact references in the PR. Use screenshots and clips to inspect behavior alongside executable assertions. This workflow draws on [OpenAI’s repository-based harness practices](https://openai.com/index/harness-engineering/), [Anthropic’s independent evaluator criteria](https://www.anthropic.com/research/harness-design-long-running-apps), and [Simon Willison’s reproducible demonstrations](https://simonwillison.net/2026/Feb/10/showboat-and-rodney/).

## Before a direct or manual iPad Simulator boot

From the candidate root on the development Mac, run this immediately before booting.
Stop on any nonzero exit. Repeat the check if the boot is delayed.

```sh
python3 -I -B verification/simulator_host.py
```

Exit 0 permits the next step only. Exit 75 with `HOST_BLOCKED` means record the
run as blocked without an app verdict. This includes unsupported operating systems
and unavailable resource readings. Exit 2 indicates invalid usage. The helper
accepts no arguments. The Bash runner accepts zero arguments or one of
`--smoke`, `--demo`, `--build-only` and calls the helper before staging. Other
boot commands do not automatically run this check.

## Opt-in launch of an already staged iPad Simulator app

For a **prebuilt** Folio Simulator bundle from a trusted, separate staging
step, use this command in a disposable verification checkout on the Mac.
Supply the absolute bundle path and compatible full runtime and device type IDs
from the host. Check the plan first, then omit `--dry-run` for one local job.

```sh
python3 -I -B verification/staged_launch.py --app "$FOLIO_SIM_APP" \
  --runtime "$IOS_RUNTIME_ID" --device-type "$IPAD_DEVICE_TYPE_ID" --dry-run
```

Dry-run checks argument syntax only. It takes no lock, creates no device and
makes no host observation. An actual run locks this checkout's script and
uses a new private simctl device set and a newly created, initially shutdown
iPad. It ignores EXACT_SIM and never adopts an already running device.
The lock serializes this checkout only. Coordinate other Mac work separately.

Two healthy readings five seconds apart precede creation. Both must pass.
After bootstatus finishes and the device reports Booted, four consecutive
healthy samples span at least 15 seconds before install. For example, on eight
CPUs, readiness at +10 with load 4.67 followed by 14.47 at +15 stops before
install. The load cutoff is 12. Installation is followed by a fresh healthy
pair before launch. Each interval allows two seconds of sampling overhead.
There is no recovery retry. Resource, timing, device and path checks fail
closed. Mount checks compare device and inode at sample times. They cannot
detect a transient change that restores identical identities between reads.

Use only an already trusted, standalone app with regular files and directories.
The initial bundle ID must be Folio or its synthetic demo. The runner records
relative names, executable bits and SHA-256 file digests. It rechecks both
the source and a separate read-only copy before install. Only the private
copy is handed to simctl. Linked files and special entries are refused.
This detects drift from the supplied input. It does not establish build
provenance or protect against a privileged process or another process with
the same account deliberately changing the private copy or its permissions.
Use an isolated account and trusted temporary storage.

The CLI holds the private set directory open across creation. Immediately after
creation it opens the UUID and data directories relative to their pinned parents
without following symlinks. Both must exist before the first roster query.
The CLI refuses missing or ambiguous anchors without booting or deleting.
On an authorized Mac, first verify that the chosen CoreSimulator version creates
both directories at this point, keeps their identities stable across boot and
shutdown, and supports deletion with open directory descriptors. These are
unverified prerequisites. Do not defer anchoring to a later roster or boot.

Before boot the sole device record must match the created ID, name, runtime,
type, state and canonical private data directory. The directory identities
are checked again before install, launch, shutdown and deletion. An initially
refused device is never adopted or deleted. Later identity loss permanently
stops cleanup commands. A successful deletion requires a confirming empty
roster with the requested runtime present. `CLEANUP_CONFIRMED` records this
device check. `CLEANUP_UNCONFIRMED` takes precedence over a host refusal
or launch acknowledgement and exits 1.

Exit 75 (`HOST_BLOCKED`) gives no app verdict. A post-install refusal can
leave an installed app until cleanup. Exit 1 includes unsuccessful install or
launch, interruption or unconfirmed deletion. Exit 0 only confirms a launch
PID on the disposable device. No driver runs. Each simctl command has a
deadline, including 90 seconds for readiness. Shutdown and deletion target
only the created UUID in its private set. A retained set may contain metadata.
On interrupted creation or uncertain cleanup inspect the private job before
another attempt. Do not shut down unrelated devices.

The pinned Exact builder can boot or install internally, including its fast
run path. This command bypasses the builder and does not protect separate
builds, `scripts/run-ios.sh`, or other manual launches. Keep the manual
preboot procedure above for those paths. To run synthetic checks on Linux
or macOS use `python3 -B -m unittest discover -s verification -p test_staged_launch.py`.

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

The Exact suites run with `EXACT_NO_CACHE=1`. A reported Exact test cache hit or skipped scenario invalidates the result. The Bun bridge suite must report every required case in `tests/bridge.test.mjs` with a passing outcome and consistent totals. Additional passing cases in that file can count toward the totals.

The runner writes a new owner-accessible directory outside the checkouts. Keep the entire output directory and any separately collected evidence private. Publish only the sanitized summary and verification source. The command’s output is local evidence. An existing output directory is an input error. Use a fresh destination for each run.

## Collect observations from other hosts

For a development Mac or physical iPad, follow the steps under each check in the generated brief. Start each run from the same full source SHA. Record the actual toolchain, device or simulator model and runtime, actions, outcomes, and proof that the tested build came from that SHA. Keep logs and attach screenshots and a short clip when they substantiate the behavior. The portable A/B, reopen, and fault checks cover a local storage fixture. The toolbar checks exercise synthetic strokes in an Exact-hosted browser. The mounted simulator, Pencil, and distribution checks each have their own evidence.

Create a private JSON file with `schema` set to `2` and a `checks` object keyed by the check IDs in [folio.json](folio.json). Duplicate keys anywhere in the JSON are an input error. Omitted native rows are `not run`. For a canceled, blocked, skipped, or not-run check, submit its status and reason.

```json
{
  "schema": 2,
  "checks": {
    "simulator-mount": {
      "status": "blocked",
      "reason": "This host has no Xcode or iPad Simulator."
    }
  }
}
```

For a check that ran, supply the full tested `sha`, `status`, `reason`, actual `steps`, structured `environment`, `assertions`, and `artifacts`. Give each planned assertion one of the supported outcomes. A pass requires all assertions to pass and an empty reason. A failure requires a failed assertion and a reason. The brief renders the assertion results as the observation. Keep measurement details and original transcripts in the linked evidence.

This is the shape of an executed Simulator record. Replace the example SHA, steps, and capture path with the actual evidence.

```json
{
  "schema": 2,
  "checks": {
    "simulator-mount": {
      "sha": "0000000000000000000000000000000000000000",
      "status": "passed",
      "reason": "",
      "environment": {
        "kind": "ipad-simulator",
        "platform": "macos",
        "macos_version": "26.6",
        "xcode_version": "27.1",
        "ipados_version": "27.1",
        "device_model": "iPad Pro"
      },
      "assertions": {
        "app launched": "passed",
        "toolbar mounted": "passed",
        "page navigation worked": "passed",
        "rotation retained toolbar": "passed"
      },
      "steps": ["Run the pinned iPad Simulator smoke on a fresh iPad Simulator."],
      "artifacts": [{
        "label": "Simulator smoke log",
        "location": "simulator-smoke.log",
        "covers": ["app launched", "toolbar mounted", "page navigation worked", "rotation retained toolbar"]
      }]
    }
  }
}
```

| Environment kind | Platform | Additional fields |
| --- | --- | --- |
| `ipad-simulator` | `macos` | `macos_version`, `xcode_version`, `ipados_version`, `device_model` |
| `pencil-ipad` | `ipados` | `ipados_version`, `device_model`, `pencil_model` |
| `macos-archive` | `macos` | `macos_version`, `xcode_version` |
| `testflight-ipad` | `ipados` | `ipados_version`, `device_model` |

Record versions as numeric strings such as `"27.1"`. For TestFlight signing and install, add a `build` with `bundle_id` and `build_number` strings. Passing records require the configured Folio bundle ID and exactly matching build number. For a failed operation that produced no identity, set `build` to `null` and explain what happened.

Use a nonempty local file or a private HTTPS link for each artifact. Each `covers` list identifies the executed assertions visible in that artifact. Different host profiles and lanes require separate captures. The runner compares local content by SHA-256. For HTTPS references it normalizes host casing and the default port, ignores fragments, and preserves the full path and query. The reviewer inspects aliases that the service resolves to the same capture and decides whether each capture supports its claims. [URI comparison](https://www.rfc-editor.org/rfc/rfc3986#section-6.2.2)

### Corroborate a native pass

Manual records preserve observations and gaps. A native pass can qualify readiness when an approved GitHub Actions job independently corroborates it. Add a `ci` object to the check record with positive integer `run_id`, `run_attempt`, `job_id`, and `runner_id` fields. Supply the canonical job `url` in the form `https://github.com/OWNER/REPO/actions/runs/RUN_ID/job/JOB_ID` and `log_sha256` for the raw job log. Use `gh` with Actions read access on hosts that can download the job log. The runner checks the run, job, runner label, and successful step directly against GitHub. [GitHub Actions job API](https://docs.github.com/en/rest/actions/workflow-jobs#get-a-job-for-a-workflow-run), [GitHub workflow run attempts API](https://docs.github.com/en/rest/actions/workflow-runs#get-a-workflow-run-attempt)

The plan binds a native check to a workflow path, job name, runner label, and step name. The designated step emits one `folio-verification-result ` line followed by JSON with `check`, `sha`, `assertions`, `environment`, and `build` fields. Set `build` to `null` for a non-release check. The reviewer confirms the step measures the actual Git checkout SHA and executes the assertions before emitting the record. The runner finds the unique job and step-number log in GitHub's archive for the verified attempt and checks the receipt against the hashed job log. Missing or ambiguous step logs leave readiness incomplete. These checks apply to the approval brief. Native development can proceed using the app's own checks. [Download workflow run attempt logs](https://docs.github.com/en/rest/actions/workflow-runs#download-workflow-run-attempt-logs)

The three required native Simulator checks have no configured trusted producer. Local observations, including a successful standalone demo on a paired iPad, do not mark these Simulator checks passed. The runner reports incomplete readiness (exit 2 unless a required check failed). A portable compile or browser run cannot attest native behavior.

For a combined milestone, prefer the separately authorized [standalone iPad demo](../docs/verification.md#standalone-ipad-demo). Record the exact candidate SHA and installed standalone bundle/build identity; exercise launch, writing, cold reopen and editing, and verify the neighboring page is unchanged. Keep private raw evidence and link a sanitized clip when available. Record this as physical milestone evidence separately from this runner’s Simulator gate. Use Homebase Simulator only as an authorized fallback. Distribution remains separately authorized.

Bring the native evidence back to the portable runner. An independent reviewer checks the actual draft head again, re-runs the checks from their own clean checkout, verifies the supporting native evidence, and regenerates the brief.

```sh
python3 verification/verify.py run --checkout /path/to/reviewer-checkout \
  --sha "$sha" --evidence "$private/native.json" \
  --builder "<builder name>" --independent-reviewer "<reviewer name>" \
  --output "$private/review"
```

The reviewer flags record who performed the independent pass. The runner checks distinct names and a distinct candidate checkout. Independence and manual observations are attested by the reviewer. A builder run leaves the independent review gate open. Record CI infrastructure and job state separately from compiler results, mounted app behavior, physical input, and distribution. A CI job can support the specific assertion its logs show on the exact SHA.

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
| 2 | Evidence or review is incomplete. This includes canceled, blocked, skipped, missing, or stale mandatory evidence. |
| 3 | The runner could not produce a report due to a setup, input, or output error. |

Use the report’s `ready_for_owner_decision` and `owner_decision` fields for their separate meanings. A `passed` check satisfied its expectation. A `failed` check violated an assertion or omitted required output. A `canceled` check was interrupted. A `blocked` check lacked a prerequisite or valid provenance. A `skipped` check was explicitly omitted. `not run` records a check with no execution or supplied evidence. `--skip-portable` produces an incomplete brief. A candidate checkout that changes during the run invalidates the gate.

## Reuse in another repository

Copy `verify.py`, `manual_evidence.py`, `ci_evidence.py`, and `suite_results.py`. Replace `folio.json` with the repository’s trusted verification plan. Declare existing commands, prerequisites, expected observations, and optional full-line output markers in the suites and checks. Put checks in the order their suites should run. Use `required` values of `merge`, `internal-release`, or `optional`. Add a `lanes` array to use project-specific section names. For native readiness, set `github_repository` and plan-approved CI producers. Keep automated steps scoped to a trusted candidate and to disposable local data.

Run the synthetic example and exercise the runner’s gates through the command line. The synthetic fixture deliberately recovers an older revision so its expected exit is 1. It cannot qualify a candidate.

```sh
private=$(mktemp -d)
python3 verification/verify.py sample --output "$private/sample"
python3 -B -m unittest discover -s verification -p 'test_*.py'
```
