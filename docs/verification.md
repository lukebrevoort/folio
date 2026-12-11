# Verification

## Toolchain

- Exact upstream `expo/exact` at [26396c4acb2ac22328b0f72f84af28f460e73c75](https://github.com/expo/exact/tree/26396c4acb2ac22328b0f72f84af28f460e73c75)
- Rust and Cargo **1.100.1**, following the [upstream toolchain pin](https://github.com/expo/exact/blob/26396c4acb2ac22328b0f72f84af28f460e73c75/rust-toolchain.toml). Use `--locked`.
- Bun **1.4.2** for Exact's JS tooling. Folio’s TypeScript bridge makes Bun necessary for the portable app check. [Upstream Bun pin](https://github.com/expo/exact/blob/26396c4acb2ac22328b0f72f84af28f460e73c75/package.json#L4)
- Native iPad bring-up at this pin requires **iOS SDK 27.1** and **Swift 6.4+**. Xcode 27.1 provides both and requires macOS Tahoe 26.6 or later. Confirm the selected SDK and compiler before building. [Exact SDK guard](https://github.com/expo/exact/blob/26396c4acb2ac22328b0f72f84af28f460e73c75/host/apple/devices.mjs#L87-L104) · [Apple Xcode requirements](https://developer.apple.com/xcode/system-requirements)

```bash
sw_vers -productVersion
xcodebuild -version
xcrun --sdk iphonesimulator --show-sdk-version
xcrun swift --version
```

## Checks and evidence

The [CI baseline](../.github/workflows/portable.yml) runs the README entry point, `bash scripts/check-exact.sh`. It builds the pinned Exact compiler, compiles Folio’s Contract entry point into a plan, verifies rejection of malformed synthetic input, and runs TypeScript bridge tests with a fake native module. The bridge tests verify the RPC shape, unavailable host behavior, and propagation of native refusal. They cannot verify UIKit, PencilKit, native persistence or rendering.

For native QA, use `EXACT_ROOT=/path/to/exact bash scripts/run-ios.sh` on a development Mac with a supported SDK and an iPad Simulator. First prove the Exact-mounted entry point. Capture portrait and landscape plus a short page-switch and reopen clip. On a physical iPad, confirm Apple Pencil, palm rejection, both orientations, and touch targets. For the failure path, force a latest-write failure, confirm the latest ink stays visible and marked unsaved, refuse any stale deferred write, retry, then reopen and compare the editable drawing. Keep those files private.

For each candidate, record its SHA, the test environment, commands, exit status, and the expected and observed results for a positive path and a useful failure path. Attach screenshots or clips when they demonstrate visible behavior. Report every unverified boundary, such as portable storage, simulator mount, physical input, signing, or install.

Before any public push, list the candidate's changed paths and confirm each belongs in scope. Read the entire candidate diff. Keep private evidence in its approved private location and summarize it in the PR with synthetic inputs and sanitized outputs. Publish only the candidate files and public verification summary.

On a clean iPad Simulator, run `bash scripts/run-ios.sh --smoke`, then `bash scripts/check-ipad-ink.sh`. The second command uses Exact platform touches on a separate synthetic store. It expects an actual canvas drag to enable undo, checks undo and redo, and confirms the first page's history survives a switch through a blank second page. This exercises Simulator callback ordering at the native surface. It does not force a callback to arrive after replacement or establish physical Pencil or palm behavior.

## Private touch-runner startup evidence

The native startup gate requires an owner that can reap descendants across session boundaries. The current cleanup owner uses Linux subreaping and pidfds, which let the portable fixtures exercise the real cleanup path. On macOS the harness exits 1 before starting the supervisor or Exact because equivalent ownership has yet to be established. Real iPad Simulator startup remains blocked on that capability.

When a supported cleanup owner is available for a disposable Simulator, point `EXACT_ROOT` to the pinned checkout and `EXACT_SIM` to its UUID. Use a private directory outside the repository for evidence.

```bash
evidence_parent=$(mktemp -d)
FOLIO_TOUCH_EVIDENCE_PARENT="$evidence_parent" bash scripts/check-ipad-touch-startup.sh
```

The script creates a private `folio-touch-evidence.*` child directory. It keeps the driver exception in `driver.log`, phase records in `phases.log`, and the original XCTest log bytes in `xctest.log`. The last file can be empty if this invocation opens no new XCTest log. Raw files can contain paths or runner data. Keep them local unless an authorized private evidence route is available. Folio's GitHub repository is public. For hosted checks, publish only the harness's allowlisted phase labels and exit outcome. Keep raw XCTest output, driver logs, filesystem paths, and secrets out of public Actions artifacts, console output, and summaries.

For a future authorized hosted run, bound the touch preflight step with `timeout-minutes: 8` in addition to the job timeout. A timeout or cancellation leaves preflight incomplete and blocks dependent native app checks. A hosted runner may be discarded before private evidence can be retrieved.

The parent watchdog flushes each allowlisted start and completion line to the console and to `watchdog.log` as it happens. A future hosted workflow should stream the harness's checked stdout live instead of replaying it after exit. An interrupted run can leave only a start marker. Treat that phase as incomplete. The watchdog uses 10–20 seconds for individual prerequisite checks, 15 seconds each for import and runner key lookup, 75 seconds to open the session, and 25 seconds to tear it down. It exits 124 on a phase deadline. The supervisor signals only its direct worker. The separate Linux owner reaps its own descendants, including Exact's detached XCTest process, after the supervisor exits or is killed. It confirms child ownership with `waitpid` and signals PID-bound descriptors. An uncatchable kill of the cleanup owner itself, or termination of the entire runner, lies outside this guarantee. The optional `FOLIO_TOUCH_WATCHDOG_CAP_MS` can shorten deadlines for synthetic fixtures.

At Exact's pinned revision, `runnerKey(false)` makes an unbounded synchronous `xcode-select -p` call before resolving the cache. Opening the session has another unbounded synchronous call to `/usr/bin/getconf DARWIN_USER_TEMP_DIR` while computing the Simulator lock path. Exact's 30-second hello limit applies later, after spawning XCTest. The separate runner-key and open watchdog phases isolate these boundaries without changing the pinned driver. The previous hosted timeout supplies no evidence of which call stalled.

The compile phase verifies the pinned, prebuilt Simulator runner cache. An explicit cache miss exits 3. The startup path blocks signing, including a cold build if the cache disappears after inspection. A recognized Exact failure waiting for hello appears as a handshake failure. Other errors opening a session appear as setup failures. A returned or thrown teardown error fails the gate even after a completed handshake. Continue to native app checks only after both handshake and teardown complete successfully.

Run the synthetic evidence tests on Linux with Bun 1.4.2, Bash, Python 3, and a kernel that supports subreaping and pidfds. These fixtures exercise the shell entry point and the pinned protocol boundary using a fake Exact module.

```bash
bun test tests/native/touch-startup.test.mjs
```
