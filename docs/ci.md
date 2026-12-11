# Folio CI baseline

This stack targets `writing/integrated-folio` at `607228c1eeb1a4477de29f4e8454708d05c8a12d` and includes main at `e5c97aded1ee9551d4964bf5de351edaab49bb68` for the merged #6 approval runner. Review the CI diff against the integrated branch. Keep this PR stacked until #3 has been reviewed and approved separately. The draft #11 performance reporter has its own approval path.

| Check | Runner and budget | Evidence |
| --- | --- | --- |
| Folio CI scope | Ubuntu 24.04, 5 min | PR head, actual checkout SHA, change classification and Python regression results |
| contract-compiler | Ubuntu 24.04, 20 min | Exact plan and malformed-input diagnostic, native Contract parsing, Bun bridge assertions |
| Folio portable storage | Swift 6.2.3 Linux container pinned by digest, 10 min | Synthetic isolation, atomic-write failure, latest-edit retry and reopen |
| folio-ipad-smoke | `xcode-27`, arm64 and iPhone Simulator SDK 27.1, 85 min | Toolchain, SDK and device selection, PencilKit archive and storage tests, dependency setup, build, fixture reopen, touch preflight and live reopen |
| Folio CI result | Ubuntu 24.04, 5 min | Requested lane outcomes, including skipped jobs |

## Triggers

| Event | Scope and approval-runner tests | Exact and Linux storage | iPad Simulator |
| --- | --- | --- | --- |
| PR targeting any branch, with only Markdown in `docs/` or root README | Run | Skip | Skip |
| Draft or fork PR with other changes | Run | Run | Skip |
| Ready same-repository PR with other changes | Run | Run | Run after both portable jobs succeed |
| Push to main | Run | Run | Skip |
| Feature-branch or tag push | No run | No run | No run |
| Explicit workflow dispatch | Run | Run | Run after both portable jobs succeed |

PR classification uses the merge-base diff against that PR's own base. Unknown changes and empty diffs require the portable suites. Unexpanded renames make both paths visible to the classifier. Tests run on GitHub's PR merge checkout, with its SHA recorded alongside the exact PR head. Use the logged checkout SHA to reproduce the hosted checkout and the PR head SHA to verify the draft itself. Superseded events for the same PR or ref cancel their older work. Separate stacked PRs retain independent runs and failure visibility. A docs-only run still executes the approval-runner and classifier tests. Approval-runner edits are always full scope.

Manual dispatch becomes available after the dispatch-enabled workflow exists on the default branch. During development, keep the PR draft for Linux verification. Native work requires separate authorization. The hosted app build can invoke Simulator ad-hoc signing. The touch preflight uses the pre-existing Exact runner cache and blocks a cold touch runner signing command. The app and touch lane uses a disposable Simulator with synthetic data.

## Reading evidence

The [previous hosted failure](https://github.com/lukebrevoort/folio/actions/runs/48813230849/job/150081913482) shows a 404 from the old Expo endpoint during dependency preparation. The fixture and live steps were both skipped. With the baseline, a 404 yields a failed **Dependencies** row and skipped **App build**, **Fixture reopen** and **Live ink reopen**. A wrong stroke count after a successful build and relaunch yields a failed **Fixture reopen** or **Live ink reopen** row and a failed CI result. Available synthetic subprocess diagnostics go to the Actions log on exit. The native summary runs after ordinary step failures and reports GitHub step outcomes. Runner loss, forced cancellation and job timeout can prevent final summary delivery.

Missing Xcode or a compatible iPad fails its prerequisite step for a requested native run. An explicitly absent pinned touch runner cache skips live ink, with the reason and available fixture evidence in the summary. A failed handshake or teardown fails the native job. The summary is CI evidence. Review the checks required by the [approval runner](../verification/README.md) and obtain the owner decision for the exact candidate. Device, signing and TestFlight evidence remain separate release prerequisites.

The existing mirror, installer and locked SHA checks are inherited from #3. The download wrapper retries once after five seconds for a recognized HTTP 429 or transient 5xx response. It immediately returns a 404, a hash mismatch or any other error. The dependency step has a twelve-minute bound. This increment uses no shared Hermes or build cache. Measure a successful cold hosted run before adding one. Require exact Exact revision and lock inputs, Xcode build, SDK, Rust, Bun, target, architecture and runner image revision in its key, with no fallback keys. Re-run the pinned installer on every restore so cached downloads remain subject to the locked checks.

## Independent review

1. Use a separate clean checkout at the exact PR head. Run `git diff --check` against the integrated base. Confirm the mirror passed through from #3 and that no release paths changed.
2. Run `python3 -B -m unittest discover -s verification -p 'test_*.py' -v`. The fixtures cover an apparently docs-only rename that removed a source file, a mixed diff with a Markdown filename containing whitespace, 404 and SHA failures, and transient success and exhaustion. Run `bash -n` on each changed shell script.
3. With Rust 1.100.1 and Bun 1.4.2, run `bash scripts/check-exact.sh`. Confirm malformed input exits 1 with `syntax-expected-name`, the Folio plan is nonempty, and the bridge tests execute. Run `bash verification/ink-check.sh` with Swift 6.2.3 on Linux. If using Docker, run the Swift image from the workflow with the checkout mounted read-only and use that script as the command.
4. Compare the live PR check results with the trigger table and verify the tested merge checkout is for the intended head. For an independently authorized native run, inspect setup, build, fixture and live outcomes individually. A false assertion must fail the result. A touch skip cannot stand in for live ink or release evidence.

Follow-up work includes a hosted native trial, an authenticated runner image revision for caching, measured cold and warm timings, an approved #11 reporter integration, and updating the approval manifest if a verified hosted smoke eventually supplies its specific required assertions.

## Hosted setup evidence for #3

A one-time [setup probe](https://github.com/lukebrevoort/folio/blob/8238b946cfc78eea481a9107a4f5693ec442cc82/.github/workflows/ipad-setup.yml) explicitly checked out `607228c1eeb1a4477de29f4e8454708d05c8a12d` from #3. The arm64 runner verified Xcode 27.1, Swift 6.4 and compatible provisioned iPads, then fetched pinned Exact and installed the locked Hermes host and Simulator bundles. The job marked app build and Simulator assertions skipped. Exact's Simulator bundler invokes ad-hoc `codesign` even with `--no-install`. [Hosted setup log](https://github.com/lukebrevoort/folio/actions/runs/48816102782/job/150092113329)
