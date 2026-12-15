# Folio on Linux cloud workers

From a clean Folio checkout on x86-64 Linux, run

```sh
bash verification/cloud-linux/bootstrap.sh
```

This builds the checked-out `app.contract` with Exact's locked Rust compiler,
prints the Folio commit and tool versions, and reports the SHA-256 and local
path of a new nonempty `folio.plan`. Keep outputs private. This command does
not run a test suite, create a workflow, upload artifacts or build an IPA.
Simulator and device testing stay on Homebase.

## Runner and install inputs

Use a glibc Linux development image with Bash, GNU coreutils, Git, curl,
CA certificates, tar, gzip, a C/C++ build toolchain, make, pkg-config,
and Python 3.10+ as required by the [runner](../README.md). Include the
runtime libraries for Swift on Ubuntu 24.04 (including libxml2, libcurl,
libsqlite3, libedit and zlib) and for Chromium if using web. The host
image, system libraries and Python patch level are runner inputs. The
cloud smoke build used Debian 13 and Python 3.12.16. The separate
[pages regression](../pages-readiness/README.md) also needs Pillow.

* [CI](../../.github/workflows/portable.yml) and
  [check-exact](../../scripts/check-exact.sh) select Rust 1.100.1 and
  Bun 1.4.2. The bootstrap verifies the Linux Bun package, rustup 1.29.3
  installer and Swift archive against SHA-256 before use. Rustup installs
  the minimal stable profile locally. No shell profile edits are needed.
* [fetch-exact](../../scripts/fetch-exact.sh) and the
  [pilot](../folio.json) select Exact
  `26396c4acb2ac22328b0f72f84af28f460e73c75`. The checkout must be
  clean. Bun uses the frozen lockfile. Cargo resolves the compiler with
  `--locked` and builds without incremental data or dev debug symbols.
* Swift 6.1.2 is this Linux environment's choice for Foundation and
  Swift 5.9 package manifests. The Apple SDK and native Swift requirements
  in [verification](../../docs/verification.md) apply separately.

## Cache and additional commands

Use a trusted private cache per worker, outside both repositories.
`FOLIO_CLOUD_HOME` defaults to `~/.cache/folio-linux`. Allow several GB
for Swift, Rust, source and build products, with more for web. No warm
cache is required. To reuse a dedicated clean Exact checkout, set
`EXACT_ROOT` to its absolute path. Frozen install can write ignored files
there. Keep the cache between commands and avoid concurrent installs in
the same directory. For a fresh install choose a new empty cache and
unset `EXACT_ROOT`. The bootstrap scopes HOME and tool paths to its
process. Run commands from the Folio root with the same settings.

```sh
boot=verification/cloud-linux/bootstrap.sh
bash "$boot" setup                       # core tools and frozen Bun dependencies
bash "$boot" run swiftc --version        # execute with the same environment
bash "$boot" web                         # prepare Exact's web toolchain and browser
bash "$boot" run bash tests/pen-toolbar/run.sh
```

Use `run` with the existing [pilot command](../README.md#run-folios-writing-pilot)
for a full verification pass. Supply absolute paths for checkout and private
output. The core install leaves Cargo crate downloads to the build.
Web invokes the pinned Exact `setup --platform web` to fetch its locked
workspace crates and install stable WASM, nightly-2026-08-21 with
rust-src, wasm-bindgen 0.2.130, Binaryen 132 and Playwright's Chromium
(revision 1255). It avoids Exact's general native setup. If browser
downloads are unavailable, set `CHROME` to an existing working executable
for both web setup and subsequent runs. The pilot needs that variable
or Chromium on PATH, so the wrapper exports the Playwright path when
installed. Browser availability alone does not establish a passing web run.

Failures print the current stage or the mismatched input and return nonzero.
Check the reported URL, available space and dependency versions. A failed
download can leave a staging directory in the cache. Never patch an Exact
checkout or relax a lock to work around a failed install.
