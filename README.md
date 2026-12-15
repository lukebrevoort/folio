# Folio

Folio is an offline iPad notebook for writing with Apple Pencil. The first milestone is a writing surface with editable ink that survives reopening and interrupted saves.

GitHub is the source of record. Start with [AGENTS.md](AGENTS.md), the [architecture map](docs/architecture.md), and the [verification guide](docs/verification.md).

## Writing candidate

Exact owns the notebook shell, selection, tool actions and save feedback. The Paper-first toolbar runs in Exact Contract. A native view provides the writing surface through PencilKit and the merged page storage. See the [integration interfaces](docs/writing-seams.md) for the toolbar and adapter boundaries. Compiler and bridge tests run on Linux. The iPad mount and physical input need separate evidence.

## Portable check

On Linux with Git, rustup, Bun 1.4.2 and a C compiler/linker:

```bash
git clone https://github.com/lukebrevoort/folio.git
cd folio
# For PR review, set FOLIO_SHA to the candidate's full SHA before running this block.
if [ -n "${FOLIO_SHA:-}" ]; then
  git fetch --no-tags origin "$FOLIO_SHA"
  git switch --detach "$FOLIO_SHA"
  test "$(git rev-parse HEAD)" = "$FOLIO_SHA" || exit 1
fi
git rev-parse HEAD
rustup toolchain install 1.100.1 --profile minimal --no-self-update
bash scripts/check-exact.sh
```

The check builds the pinned Exact compiler with its lockfile, compiles Folio into a plan, checks rejection of malformed Contract input, and runs the synthetic bridge tests.

## Standalone iPad demo

Use the intended paired iPad first. A direct development install needs no TestFlight upload. Use the [device checklist](docs/verification.md#standalone-ipad-demo) on the authorized development Mac only after approval for that exact build, development signing and installation. Supply a clean pinned Exact checkout and the intended hardware UDID locally.

```bash
EXACT_ROOT=/path/to/pinned/exact bash scripts/run-ios.sh --ipad "$IPAD_UDID"
```

This installs **Folio Demo** with its own bundle ID and app container. Use synthetic notebooks. The command does not start a live server, reset storage or record the screen. After launch, quit and reopen from the iPad Home Screen to check that writing is still editable.

## iPad Simulator fallback

Only when the physical iPad is unavailable, arrange a separately authorized combined milestone check. A device failure never selects a Simulator automatically.

Use an Apple silicon development Mac with Xcode 27.1, `jq`, and a provisioned iPad Simulator. Keep the iOS 27.1 build SDK. If the 27.1 runtime only offers iPhone Duo, choose a provisioned iPad on the 27.0 runtime. Run Simulator tests only on Homebase. See [where to verify a change](docs/verification.md#where-to-verify-a-change).

```bash
export DEVELOPER_DIR=/Applications/Xcode_27.1.app/Contents/Developer
export EXACT_ROOT="$(mktemp -d)/exact"
bash scripts/fetch-exact.sh "$EXACT_ROOT"
(
  cd "$EXACT_ROOT"
  rustup toolchain install 1.100.1 --profile minimal --component llvm-tools --target aarch64-apple-ios-sim --no-self-update
  bun install --frozen-lockfile
  cargo +1.100.1 fetch --locked
  cargo +1.100.1 run --locked --manifest-path vendor/ibex/crates/hermes-lean-sys-installer/Cargo.toml -- --target aarch64-apple-ios-sim
)
xcrun --sdk iphonesimulator --show-sdk-version
xcrun simctl list devices available
```

Set `EXACT_SIM` to the UUID of a disposable iPad with an available compatible runtime, then run `bash scripts/run-ios.sh --demo`. For narrower checks, use `--smoke` to verify the attached PencilKit canvas and Exact page controls using the agent carrier, and `bash scripts/check-ipad-ink.sh` for the authored platform-touch ink flow. Each test resets only its own named synthetic store, separate from the ordinary Folio store. Set `FOLIO_CAPTURE_DIR` to a fresh private directory for screenshots and a continuous Simulator recording. This capture mode builds the same app source with a separate synthetic bundle identifier so the recording starts in its own app container.

A pinned-source or Hermes download failure is setup. An incompatible iPad is Simulator selection. A timeout before the XCTest touch runner connects blocks the ink flow. The mount check uses the current Simulator orientation. The authored `tests/native/mount.test.contract` additionally covers rotation on a Simulator where the platform carrier is available. Use `bash scripts/run-ios.sh --build-only` to check native compilation without installing, then inspect mount and touch assertions separately. Apple Pencil input and palm rejection require a physical iPad.

### Diagnose Simulator touch startup

On an arm64 development Mac with Xcode 27.1, Bun 1.4.2 and a booted disposable iPad Simulator, use an existing pinned Exact checkout that already contains its XCTest runner cache.

```bash
EXACT_ROOT=/path/to/pinned/exact EXACT_SIM=BOOTED_IPAD_UUID \
  bash scripts/check-ipad-touch-startup.sh
```

Use the simulator's actual UUID in place of the placeholder. This checks only the runner handshake and teardown. Exact allows 30 seconds for the handshake after XCTest starts. The script requires a reusable runner cache and blocks cold runner signing. If the handshake passes and Folio is already staged on that Simulator, use `bash scripts/check-ipad-reopen.sh --live` with the same environment to check writing and reopening.
