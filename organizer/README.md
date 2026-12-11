# Folio Organizer experiment

This is an alternative **source build** for the native Folio Contract, separate
from Exact's direct IPA route. One UIKit scene mounts one Exact session. The
generated XcodeGen project uses the pinned local ExactKit package, Folio's
baked Rust archive, Swift composition, embedded native frameworks, and original
icon. The existing IPA is insufficient input. A generated project still needs
real linking, launch, PencilKit and lifecycle verification.

## Portable checks

From the repository root with Python 3.9+:

```bash
python3 -B -m unittest discover -s organizer -v
bash -n organizer/prepare.sh
```

The tests exercise inventory and project generation with synthetic inputs.
They cannot qualify native binaries or demonstrate Organizer acceptance.

## Private development Mac

Use a clean Folio checkout and set EXACT_ROOT to a clean Exact checkout at
`26396c4acb2ac22328b0f72f84af28f460e73c75`. Select Xcode 27.1 or newer with
iPhoneOS SDK 27.1+, Swift 6.4+, and an available Simulator runtime for the
native roster probe. Use Bun 1.4.2, Python 3.9+, and XcodeGen 2.44.1.
Prepare device dependencies once if needed.

```bash
(
  set -e
  cd "$EXACT_ROOT"
  export HERMES_LEAN_SYS_MIRROR=https://github.com/expo/ibex2/releases/download
  rustup toolchain install 1.100.1 --profile minimal --component llvm-tools --target aarch64-apple-ios
  bun install --frozen-lockfile
  cargo +1.100.1 fetch --locked
  cargo +1.100.1 run --locked --manifest-path vendor/ibex/crates/hermes-lean-sys-installer/Cargo.toml -- --target aarch64-apple-ios
)
EXACT_VERSION=0.1.0 EXACT_BUILD_NUMBER=7 bash organizer/prepare.sh
```

Replace the example version and build with the intended values. The script
stages the production app and merged PageStore, invokes Exact's unsigned
device embed mode and generates Folio.xcodeproj with a shared Release archive
scheme. The private SwiftPM copy binds libDir and libName to the emitted archive.
Its CExact module map points to a local copy of the pinned kernel BackHistory
header. The generator checks all CExact header references before XcodeGen.
Keep the entire private work directory and linked embed output together.
Use the printed directory as WORK. Run these checks in order with a fresh
archive path. They disable signing and contain no upload action.

```bash
cd "$WORK/project"
xcodebuild -list -project Folio.xcodeproj
xcodebuild -project Folio.xcodeproj -scheme Folio -configuration Release \
  -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO -showBuildSettings \
  | grep -E ' (PRODUCT_NAME|EXECUTABLE_NAME|FULL_PRODUCT_NAME|WRAPPER_NAME|EXECUTABLE_PATH|TARGET_BUILD_DIR|INSTALL_PATH) = '
xcodebuild -project Folio.xcodeproj -scheme Folio -configuration Release \
  -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO build
xcodebuild -project Folio.xcodeproj -scheme Folio -configuration Release \
  -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO \
  -archivePath "$WORK/Folio.xcarchive" archive
app="$WORK/Folio.xcarchive/Products/Applications/Folio.app"
plutil -p "$app/Info.plist"
xcrun vtool -show-build "$app/Folio"
module="$app/Frameworks/ExactModules.framework/ExactModules"
xcrun vtool -show-build "$module"
xcrun nm -gU "$module" | grep _exact_native_abi
```

Before archiving, verify the Folio target resolves PRODUCT_NAME and
EXECUTABLE_NAME to Folio, FULL_PRODUCT_NAME and WRAPPER_NAME to Folio.app,
and EXECUTABLE_PATH to Folio.app/Folio. If the paths disagree, inspect
TARGET_BUILD_DIR and INSTALL_PATH before retrying.

Require a single iPad app with com.lukebrevoort.folio, matching build metadata,
device arm64 slices, the production folio-ink roster, privacy resources, and
matching symbols. Check all other nested code separately. The minimal host
doesn't implement the standalone host's optional command forwarding or
agent harness. Verify native mount, page isolation, undo, immediate background,
offline reopen and write recovery on this host before considering release.

A signed archive requires separate authorization, an appropriate team and
provisioning. Check Organizer recognition and distribution permission on the
authorized Mac before considering cloud signing. The unsigned archive above
provides local build evidence only.

[Exact embedding](https://github.com/expo/exact/blob/26396c4acb2ac22328b0f72f84af28f460e73c75/docs/reference.md#L2154-L2193) · [XcodeGen spec](https://github.com/yonaskolb/XcodeGen/blob/2.44.1/Docs/ProjectSpec.md) · [Apple archive requirements](https://developer.apple.com/documentation/technotes/tn3110-resolving-generic-xcode-archive-issue) · [Cloud signing](https://developer.apple.com/help/account/certificates/cloud-managed-certificates/)
