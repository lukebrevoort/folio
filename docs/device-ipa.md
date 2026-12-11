# Folio device IPA handoff

For an existing private Exact device archive, run from the Folio checkout with
Python 3.9+ and the intended version and numeric build as independent inputs.

```bash
python3 scripts/check-device-ipa.py /absolute/path/Folio.ipa 0.1.0 7
```

Replace the example version and build with the intended values. Exit 0 means
the ZIP and checked metadata match the pinned builder's pre-sign format.
The check reads the binary or XML plist, AppIcon reference and nonempty
Assets.car, and thin arm64 Mach-O headers and iOS device load commands for
the app and ExactModules only. Other embedded binaries, frameworks and
extensions require a separate inspection before distribution. The checker
rejects ambiguous archive paths, links and inconsistent build-tool counts. It rejects a development stamp or embedded profile.
It does not decode the catalog, validate signatures, confirm a native factory
is exported, run the app, or verify build-number availability. Synthetic
headers alone can pass this structural test. A signed archive needs a separate
Apple check. Adding `--require-distribution` always fails closed.

## Produce a fresh IPA only when needed

Use a clean checkout on a development Mac with iPhoneOS SDK 27.1+, Swift 6.4+,
Bun 1.4.2, Python 3.9+, and a compatible iOS Simulator available to Exact's
native roster probe. Set EXACT_ROOT to a clean Exact checkout at
`26396c4acb2ac22328b0f72f84af28f460e73c75`. With dependencies available,
prepare the device target once in that checkout. Use the same ibex2 mirror as
the Simulator workflow for the arm64 Mac host and device downloads. The
installer retains the pinned hashes and Cargo lockfile.

```bash
(
  cd "$EXACT_ROOT" || exit 1
  set -e
  rustup toolchain install 1.100.1 --profile minimal --component llvm-tools --target aarch64-apple-ios
  export HERMES_LEAN_SYS_MIRROR=https://github.com/expo/ibex2/releases/download
  bun install --frozen-lockfile
  cargo +1.100.1 fetch --locked
  cargo +1.100.1 run --locked --manifest-path vendor/ibex/crates/hermes-lean-sys-installer/Cargo.toml -- --target aarch64-apple-ios
)
EXACT_VERSION=0.1.0 EXACT_BUILD_NUMBER=7 bash scripts/package-device.sh
```

The script stages production sources, including PageStore and the app icon,
and requests Exact's device archive with `--unsigned`. This produces an
ad-hoc IPA for later signing. Keep the printed temporary directory private.
Preserve Folio.ipa, revisions.txt, preflight.json and any symbols in durable
private storage before cleanup. Compare the IPA SHA-256 at handoff. The
builder's separate full receipt can contain machine-local information.

Before TestFlight, the authorized release operator must verify the production
roster and device framework exports, embed the matching App Store profile
for com.lukebrevoort.folio, sign nested code and the app with Apple Distribution,
verify the final team, application identifier and distribution entitlements
(including no debug access), and validate the final package with Apple tooling.
Record the signed artifact's own digest. Exact's IPA is not an Organizer
xcarchive. Apple processing and tester installation are separate gates.

Portable regression suite: `python3 tests/test_device_ipa.py -v`.
