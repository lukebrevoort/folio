# Standalone Folio iPad XCTest

This draft tests the unmodified Folio commit `607228c1eeb1a4477de29f4e8454708d05c8a12d` with Exact `26396c4acb2ac22328b0f72f84af28f460e73c75`. A separately compiled XCTest runner uses the Simulator's native XCUIAutomation APIs. The test never starts Exact's touch transport, switches Folio into agent mode, or inserts a fixture stroke into its store.

## Native review plan

Use a separately authorized disposable arm64 macOS runner with Xcode 27.1, iPhone Simulator SDK 27.1, Swift 6.4, a provisioned iOS 27.0 or 27.1 runtime and an iPad Pro device type. Use Bun 1.4.2, Rustup with Cargo 1.100.1, Git and Python 3.13+ with POSIX `waitid` and process groups. Set `DEVELOPER_DIR` for the selected Xcode in the command environment. The harness fetches the pinned Exact checkout, prepares frozen Bun and locked Cargo inputs, and runs the pinned Hermes installer against the Expo mirror for host and Simulator bundles. Allow only ephemeral ad-hoc Simulator signing in the build directory.

From the repository root, use the installed identifiers reported by `xcrun simctl list runtimes` and `xcrun simctl list devicetypes`.

```sh
private=$(mktemp -d)
DEVELOPER_DIR=/Applications/Xcode_27.1.app/Contents/Developer \
  python3 -B tests/native/xctest/run.py --evidence-parent "$private" \
  --runtime com.apple.CoreSimulator.SimRuntime.iOS-27-0 \
  --device-type com.apple.CoreSimulator.SimDeviceType.iPad-Pro-11-inch-M5
```

1. Confirm the private build log records both source pins, locked dependency preparation and one `run-ios.sh --build-only`. The harness checks runtime and iPad compatibility, then creates and boots its disposable device before fetching dependencies or building Folio. It deletes only the UUID returned by successful creation, including after a boot failure. It checks the Folio executable hash before and after XCTest and verifies the data container is the same.
2. Verify the test launches `com.lukebrevoort.folio`, locates the Writing paper element, draws one synthetic drag on the fresh blank page, and waits for a higher committed revision on the same page with exactly one decoded PencilKit stroke. XCTest terminates Folio, waits for `.notRunning`, relaunches it and checks the matching revision, exact archive bytes and one decoded stroke.
3. Check `FolioReopen.xcresult` for the blank, drawn and reopened canvas images. The test requires a dark mark relative to the blank baseline to span each interior segment of the intended horizontal drag. It requires a single 8-connected mark in each frame and checks that the same path is visible after relaunch. Darkening by 20 grayscale levels counts toward segment coverage. A 10-level darkening can connect adequately dark pixels across an antialiased edge. The reopened comparison allows one resampled pixel of drift. These are fixture-tested tolerances and remain uncalibrated on a Simulator. This is a geometry and overlap check, not a pixel-exact rendering or physical Pencil test. The private `folio-disk-verified` attachment can establish the disk checks separately if rendering fails. The harness requires combined rendering and archive proof and corroborates the final marker against the app container from the host.
4. For the first native run, verify Xcode accepts the separately assembled runner, the accessibility query resolves the canvas, and the test runner can read the pinned app's normal data root. These are unverified Simulator dependencies. A missing control, inaccessible store, missing proof attachment, unstable canvas crop or cleanup failure fails the run. The result establishes synthetic touch only.

Keep the run directory, raw logs, paths, screen captures, and result bundle private. Public output is limited to flushed `PHASE … started/completed` lines, fixed failure categories with the last attempted and completed work phases, and the combined verdict. Cleanup has separate markers and preserves those work phases. A future wrapper should relay only these allowlisted lines live rather than buffering until exit. Command output and exception details stay under the private evidence directory when available. Nothing uploads or dispatches.

## Portable review

```sh
python3 -B -m unittest discover -s tests/native/xctest -p 'test_*.py' -v
swiftc -frontend -parse tests/native/xctest/FolioReopenTests.swift
swiftc tests/native/xctest/FolioEvidence.swift tests/native/xctest/EvidenceFixtures.swift -o /tmp/folio-evidence
/tmp/folio-evidence
```

The Swift fixtures test positive and negative evidence cases, including zero or extra strokes, wrong page, changed revision or archive, and missing or misplaced rendered ink. The Python fixtures cover unavailable runtimes, create and boot failures that skip Hermes and the Folio build, forbidden signing inputs, missing or duplicate proof, changes to on-disk evidence, command timeout, outer filesystem and temporary cleanup failures, and Linux refusal. Linux parsing does not type-check the iOS XCTest SDK interfaces or run the app.

[Xcode command-line testing](https://developer.apple.com/library/archive/technotes/tn2339/_index.html) · [XCUIApplication lifecycle](https://developer.apple.com/documentation/xcuiautomation/xcuiapplication) · [Xcode result bundles](https://help.apple.com/xcode/mac/current/en.lproj/devc38fc7392.html)

## Simulator readiness

The [earlier timeout](https://github.com/lukebrevoort/folio/actions/runs/48877669569/job/150310563971) covered two commands. Both modes now require `simulator-boot-status` (`simctl bootstatus <uuid> -b`, 180 seconds) after the boot request. Only the full screenshot test requires `simulator-appearance` (`simctl ui <uuid> appearance light`, 60 seconds). The pinned build-only script invokes Exact with `--ios --no-install` and takes no screenshots. Either required command failing stops the run before dependency preparation. Include the new labels in any external phase and failure filters.

## Diagnosing a slow Folio build

The prior [hosted run](https://github.com/lukebrevoort/folio/actions/runs/48863356129/job/150259959704) completed iPad readiness and the locked Hermes installer, then hit the 2,400-second limit in `run-ios.sh --build-only`. Simulator cleanup completed. The separate workspace cleanup error does not identify the slow build step or its own filesystem cause.

The launcher enables `EXACT_BUILD_STEPS=1` for this command. The [pinned Exact implementation](https://github.com/expo/exact/blob/26396c4acb2ac22328b0f72f84af28f460e73c75/host/apple/build.mjs#L108-L131) reports its wait boundaries for `prepare`, `cargo`, `swift`, `arms`, `modules`, and `package`. Some tasks start in parallel, so a boundary identifies where the build is waiting. It does not timestamp every underlying compiler task or prove that a single compiler caused a stall.

Public `BUILD` lines carry only the fixed state and step labels, monotonic elapsed seconds and the original budget. A heartbeat appears about every 30 seconds during a quiet build. The public stream is bounded to 88 `BUILD` lines per build, including at most 80 heartbeats, six forward-only Exact transitions, and the start and terminal states. Repeated or backward tags remain in the private log only. The launcher writes both subprocess streams directly to the private commands log and emits only exact, complete allowlisted markers. A future hosted filter must match the entire `BUILD state=<state> exact-step=<step> elapsed-seconds=<integer> budget-seconds=<integer>` line with the fixed labels from the launcher. Keep raw logs local.

For the next separately authorized diagnostic on a non-Homebase development Mac, append `--build-only` to the command above. This retains disposable iPad readiness, pins, the locked Hermes preparation, the 2,400-second build cap, binary hashing and Simulator build verification. It cleans up the device and workspace before reporting a build-only PASS. The private `build-inputs.json` records the pins and binary hash. This mode ends before app installation and produces no XCTest, ink archive, or screenshot proof. Collect the last observed wait boundary and the private compiler log before deciding whether a cache or another targeted check would help.

The Folio build runs in a dedicated POSIX process group. At exit or timeout the launcher signals only that group while its direct child is still owned, then waits up to five seconds for the direct child. A timeout or cleanup error fails the gate. This scope excludes processes that detach or move to another group, does not reap orphan grandchildren, and cannot clean up after a hard kill of the launcher or runner. Use a disposable runner and treat its teardown as the containment boundary. The in-group stop and unrelated-process isolation have been reproduced on Linux only. macOS runtime behavior remains unverified.


### Identifying Cargo work

In [run 48880555846](https://github.com/lukebrevoort/folio/actions/runs/48880555846/job/150320662626), Exact reported `cargo` at 154 seconds and timed out at 2,400 seconds before `swift`. That interval covers [parallel host modules and the synchronous bake](https://github.com/expo/exact/blob/26396c4acb2ac22328b0f72f84af28f460e73c75/host/apple/build.mjs#L865-L879). The TypeScript path can build a [quiet host bake tool](https://github.com/expo/exact/blob/26396c4acb2ac22328b0f72f84af28f460e73c75/scripts/linked-plan.mjs#L43-L51) before [Cargo compiles the iOS static archive](https://github.com/expo/exact/blob/26396c4acb2ac22328b0f72f84af28f460e73c75/scripts/app.mjs#L1336-L1358).

During the Folio build only, a PATH shim marks recognized Cargo invocations before replacing itself with the original executable. The parent emits up to five additional lines. A hosted filter must full-match `CARGO dispatch=(trust-gate|exact-svg-raster|exact-canvas-vello|exact-js-bake-tool|ios-staticlib) elapsed-seconds=[0-9]{1,4}`. These correspond to the trust-check binary, two module cdylibs, the host tool and the Simulator staticlib. Each label records first observation. Commands can overlap, finish between polls or bypass PATH. A dispatch alone establishes neither completion nor the cause of a timeout. The normal build exit and binary checks determine success.
