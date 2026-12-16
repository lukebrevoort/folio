# Verification

## Toolchain

- Exact upstream `expo/exact` at [26396c4acb2ac22328b0f72f84af28f460e73c75](https://github.com/expo/exact/tree/26396c4acb2ac22328b0f72f84af28f460e73c75)
- Rust and Cargo **1.100.1**, following the [upstream toolchain pin](https://github.com/expo/exact/blob/26396c4acb2ac22328b0f72f84af28f460e73c75/rust-toolchain.toml). Use `--locked`.
- Bun **1.4.2** for Exact's JS tooling. Folio’s TypeScript bridge makes Bun necessary for the portable app check. [Upstream Bun pin](https://github.com/expo/exact/blob/26396c4acb2ac22328b0f72f84af28f460e73c75/package.json#L4)
- Native iPad bring-up at this pin requires **iOS SDK 27.1** and **Swift 6.4+**. Xcode 27.1 provides both and requires macOS Tahoe 26.6 or later. Confirm the selected SDK and compiler before building. [Exact SDK guard](https://github.com/expo/exact/blob/26396c4acb2ac22328b0f72f84af28f460e73c75/host/apple/devices.mjs#L87-L104) · [Apple Xcode requirements](https://developer.apple.com/xcode/system-requirements)

```bash
sw_vers -productVersion
xcodebuild -version
xcrun --sdk iphoneos --show-sdk-version
xcrun swift --version
```

## Where to verify a change

Choose by the behavior and dependencies affected, including indirect changes. Record what needs Apple verification and why. A file path alone cannot settle that question.

| Question | Where and what to run |
| --- | --- |
| Can Linux verify the behavior? | Use [Codex Cloud Linux](../verification/cloud-linux/README.md) for portable checks. Run locally without dispatching GitHub Actions. |
| Does the behavior depend on an Apple SDK, UIKit or PencilKit? | Use the authorized development Mac and the intended paired iPad for the combined candidate. Keep compile, install, launch and interaction evidence separate. |
| Is the iPad unavailable? | Only then consider a separately approved Homebase Simulator fallback. Record the physical checks still pending. |
| Is distribution requested? | Release signing, uploads and TestFlight have their own approval and evidence. They are outside a direct development demo. |

These choices preserve the [approval brief requirements](../verification/README.md). Record missing evidence as unverified. A successful compile cannot establish runtime behavior.

## Checks and evidence

The portable compiler check uses the README entry point, `bash scripts/check-exact.sh`. It builds the pinned Exact compiler, compiles Folio’s Contract entry point into a plan, verifies rejection of malformed synthetic input, and runs TypeScript bridge tests with a fake native module. The bridge tests verify the RPC shape, unavailable host behavior, and propagation of native refusal. They cannot verify UIKit, PencilKit, native persistence or rendering.

## Standalone iPad demo

From clean, verified Folio and Exact checkouts, use the [README command](../README.md#standalone-ipad-demo). Verify the approved source receipt, private working directory, host capacity and exclusive build window first. The development Mac needs the device SDK, Rust and Hermes for `aarch64-apple-ios`, pinned Bun dependencies and existing authorized development signing support for the separate demo ID. Stop if any prerequisite is unavailable. Keep device IDs, build logs, profiles and evidence private.

- Supply one full hardware UDID locally. The wrapper validates the [list read by Exact](https://github.com/expo/exact/blob/26396c4acb2ac22328b0f72f84af28f460e73c75/host/apple/devices.mjs#L1078-L1097) before signing. Require exactly one match, a physical iPad, paired and connected. A name, Simulator UUID, collision, missing connection or unknown record fails closed.
- The direct wrapper stages the shared Exact UI and [catalog-aware Swift files](../tests/catalog-route/README.md#receiver-contract-for-the-direct-demo) in a fresh private directory. Its staged identity is **Folio Demo** (`com.lukebrevoort.folio.ipaddemo`). The [pinned device build](https://github.com/expo/exact/blob/26396c4acb2ac22328b0f72f84af28f460e73c75/host/apple/build.mjs#L1379-L1399) uses `--device --phone "$IPAD_UDID" --run --no-live` and the embedded plan. Do not set a live plan, storage or capture override. Repeat installs may replace an existing demo build. Protect any unsaved demo work first.
- Exact can [fall back to a Simulator for its module probe](https://github.com/expo/exact/blob/26396c4acb2ac22328b0f72f84af28f460e73c75/host/apple/build.mjs#L1279-L1310). The device wrapper rejects that command path and blocks installation after a refused probe or qualification warning. Verify the actual roster and module mount on the Mac. Never weaken a refusal or retry automatically.
- A launch command only confirms command completion. With synthetic pages, record the loaded page ID, add a distinct stroke, confirm a durable save, fully quit and reopen from the Home Screen without a live server. Check visible and editable ink, a second stroke, the exact saved position and the unchanged neighbor. In this pen-only catalog build, verify that advanced controls and swipe creation remain disabled. Undo and redo still need their own qualification. Capture a short private clip. Check both orientations, touch targets, Apple Pencil and palm rejection separately. With an approved failure fixture, keep unsaved ink visible, refuse stale writes, retry and reopen.

On Linux, `python3 -I -B verification/test_direct_ipad.py` exercises only synthetic device lists and command doubles. It cannot qualify a Mac, profile, device, install or launch.

For each candidate, record its SHA, the test environment, commands, exit status, and the expected and observed results for a positive path and a useful failure path. Attach screenshots or clips when they demonstrate visible behavior. Report every unverified boundary, such as portable storage, simulator mount, physical input, signing, or install.

Before any public push, list the candidate's changed paths and confirm each belongs in scope. Read the entire candidate diff. Keep private evidence in its approved private location and summarize it in the PR with synthetic inputs and sanitized outputs. Publish only the candidate files and public verification summary.

## Simulator fallback when the iPad is unavailable

For a separately approved combined check on Homebase, confirm the iOS 27.1 Simulator SDK and dedicated iPad Simulator. Run `bash scripts/run-ios.sh --smoke`, then `bash scripts/check-ipad-ink.sh`. The second command uses Exact platform touches on a separate synthetic store. It expects an actual canvas drag to enable undo, checks undo and redo, and confirms the first page's history survives a switch through a blank second page. Record the actual result for this candidate, including any blocked steps. This scenario targets Simulator callback ordering at the native surface. Late callbacks after replacement and physical Pencil or palm behavior require separate checks.

## Approval brief

Run the [local verification entry point](../verification/README.md) from a separate checkout to collect structured evidence and generate a private approval brief for the candidate SHA.

## Performance captures

Use the [Folio timing protocol and reporter](../verification/performance/README.md) to summarize one app build and workload. The portable synthetic fixture exercises reporting without measuring the app.
