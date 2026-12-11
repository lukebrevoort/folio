# Verification

## Toolchain

- Exact upstream `expo/exact` at [26396c4acb2ac22328b0f72f84af28f460e73c75](https://github.com/expo/exact/tree/26396c4acb2ac22328b0f72f84af28f460e73c75)
- Rust and Cargo **1.100.1**, following the [upstream toolchain pin](https://github.com/expo/exact/blob/26396c4acb2ac22328b0f72f84af28f460e73c75/rust-toolchain.toml). Use `--locked`.
- Bun **1.4.2** for Exact's JS tooling. The direct Rust compiler check runs without Bun. [Upstream Bun pin](https://github.com/expo/exact/blob/26396c4acb2ac22328b0f72f84af28f460e73c75/package.json#L4)
- Native iPad bring-up at this pin requires **iOS SDK 27.1** and **Swift 6.4+**. Xcode 27.1 provides both and requires macOS Tahoe 26.6 or later. Confirm the selected SDK and compiler before building. [Exact SDK guard](https://github.com/expo/exact/blob/26396c4acb2ac22328b0f72f84af28f460e73c75/host/apple/devices.mjs#L87-L104) · [Apple Xcode requirements](https://developer.apple.com/xcode/system-requirements)

```bash
sw_vers -productVersion
xcodebuild -version
xcrun --sdk iphonesimulator --show-sdk-version
xcrun swift --version
```

## Checks and evidence

The [CI baseline](../.github/workflows/portable.yml) runs the same `bash scripts/check-exact.sh` command as the README. It builds Exact's compiler, compiles upstream Hello, and verifies rejection of a deliberately malformed synthetic input. The Folio compile check begins when the integrated Contract app source is committed.

Once a Folio Contract entry point exists, run the pinned compiler from the Folio checkout. Set `EXACT_ROOT` and the compiler path to matching builds of the pin above.

```bash
EXACT_ROOT=/path/to/exact /path/to/exact/target/debug/contract \
  build app.contract --stdin --json --errors-only < app.contract
```

For each candidate, record its SHA, the test environment, commands, exit status, and the expected and observed results for a positive path and a useful failure path. Attach screenshots or clips when they demonstrate visible behavior. Report every unverified boundary, such as portable storage, simulator mount, physical input, signing, or install.

Before any public push, list the candidate's changed paths and confirm each belongs in scope. Read the entire candidate diff. Keep private evidence in its approved private location and summarize it in the PR with synthetic inputs and sanitized outputs. Publish only the candidate files and public verification summary.

## Approval brief

Run the [local verification entry point](../verification/README.md) from a separate checkout to collect structured evidence and generate a private approval brief for the candidate SHA.

## Performance captures

Use the [Folio timing protocol and reporter](../verification/performance/README.md) to summarize one app build and workload. The portable synthetic fixture exercises reporting without measuring the app.
