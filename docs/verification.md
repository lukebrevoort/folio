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

## Where to verify a change

Choose by the behavior and dependencies affected, including indirect changes. Record what needs Apple verification and why. A file path alone cannot settle that question.

| Question | Where and what to run |
| --- | --- |
| Can Linux verify the behavior? | Use [Codex Cloud Linux](../verification/cloud-linux/README.md) for routine builds and portable checks. Public PR CI keeps only the Ubuntu Exact compiler and bridge check. |
| Does a specific uncertainty require compiling against an Apple SDK? | Request an explicit private hosted Mac build for that candidate SHA and target. Compile only. Keep the build log and artifact identity private. |
| Does storage, PencilKit or mounted behavior need runtime proof? | Use Homebase for native QA. Run the Storage tests and native ink harness there. Run Simulator checks only there, including mount, drawing and same-store reopen (`bash scripts/check-ipad-reopen.sh` and its `--live` mode). |
| Is this a device or distribution decision? | Preserve physical Pencil and iPad evidence. Use the dedicated release Mac for separately authorized signing and TestFlight, with matching install evidence. |

These choices preserve the [approval brief requirements](../verification/README.md). Record missing evidence as unverified. A successful compile cannot establish runtime behavior.

## Checks and evidence

The [CI baseline](../.github/workflows/portable.yml) runs the README entry point, `bash scripts/check-exact.sh`. It builds the pinned Exact compiler, compiles Folio’s Contract entry point into a plan, verifies rejection of malformed synthetic input, and runs TypeScript bridge tests with a fake native module. The bridge tests verify the RPC shape, unavailable host behavior, and propagation of native refusal. They cannot verify UIKit, PencilKit, native persistence or rendering.

For native QA, use `EXACT_ROOT=/path/to/exact bash scripts/run-ios.sh` on Homebase with a supported SDK and an iPad Simulator. First prove the Exact-mounted entry point. Capture portrait and landscape plus a short page-switch and reopen clip. On a physical iPad, confirm Apple Pencil, palm rejection, both orientations, and touch targets. For the failure path, force a latest-write failure, confirm the latest ink stays visible and marked unsaved, refuse any stale deferred write, retry, then reopen and compare the editable drawing. Keep those files private.

For each candidate, record its SHA, the test environment, commands, exit status, and the expected and observed results for a positive path and a useful failure path. Attach screenshots or clips when they demonstrate visible behavior. Report every unverified boundary, such as portable storage, simulator mount, physical input, signing, or install.

Before any public push, list the candidate's changed paths and confirm each belongs in scope. Read the entire candidate diff. Keep private evidence in its approved private location and summarize it in the PR with synthetic inputs and sanitized outputs. Publish only the candidate files and public verification summary.

## Native Simulator checks

On a clean iPad Simulator, run `bash scripts/run-ios.sh --smoke`, then `bash scripts/check-ipad-ink.sh`. The second command uses Exact platform touches on a separate synthetic store. It expects an actual canvas drag to enable undo, checks undo and redo, and confirms the first page's history survives a switch through a blank second page. Record the actual result for this candidate, including any blocked steps. This scenario targets Simulator callback ordering at the native surface. Late callbacks after replacement and physical Pencil or palm behavior require separate checks.

## Approval brief

Run the [local verification entry point](../verification/README.md) from a separate checkout to collect structured evidence and generate a private approval brief for the candidate SHA.

## Performance captures

Use the [Folio timing protocol and reporter](../verification/performance/README.md) to summarize one app build and workload. The portable synthetic fixture exercises reporting without measuring the app.
