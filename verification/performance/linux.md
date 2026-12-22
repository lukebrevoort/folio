# Linux Exact Library scaling probe

This measures the primary Exact web entry and Swift writer with the existing PDF Linux doubles. Use it to locate expensive operations and to check scaling. It has no pass threshold and supplies no approval evidence. It measures neither platform frame times nor time to visible ink.

## Reproduce

Run Bash from the root of a clean Folio checkout on Linux. Use the pinned clean Exact checkout with its built JS compiler, locked dependencies and offline Cargo cache. Supply absolute EXACT_ROOT, EXACT_WEB_COMPILER and CHROME. Requires Bun 1.4.2, Node 24, Swift, Python with pypdf and pymupdf, and Chromium. The build uses the same entry files as Navigation/Tests/Linux/run.sh and the PDF-aware test host. On Linux Swift 6.1.2 only, supply POINT_FIXTURE pointing at the reviewed Foundation CGPoint conformance used for Linux verification. Leave it unset on Swift toolchains that supply conformance.

```bash
set -euo pipefail
umask 077
test -z "$(git status --porcelain)"
test -z "$(git -C "$EXACT_ROOT" status --porcelain)"
test "$(git -C "$EXACT_ROOT" rev-parse HEAD)" = 26396c4acb2ac22328b0f72f84af28f460e73c75
test "$(bun --version)" = 1.4.2
export CARGO_NET_OFFLINE=true EXACT_FEEDBACK=0
out=$(mktemp -d)
echo "$out"
git rev-parse HEAD HEAD^{tree} > "$out/revision"
export EXACT_APP_DIR="$out/src"
mkdir -p "$EXACT_APP_DIR/modules/web" "$EXACT_APP_DIR/assets"
cp app.contract app.json app.ts lasso.ts lasso.contract toolbar.contract saved-library.contract "$EXACT_APP_DIR/"
cp assets/folio-app-icon.png "$EXACT_APP_DIR/assets/"
cp Navigation/Tests/Linux/module.js "$EXACT_APP_DIR/modules/web/index.js"
(cd "$EXACT_ROOT"; bun host/web-js/build.mjs folio --out "$out/site" --render js)
"$EXACT_ROOT/node_modules/.bin/tsc" --noEmit --allowImportingTsExtensions --strict --skipLibCheck --moduleResolution bundler --module esnext --target esnext "$EXACT_APP_DIR/app.ts"
(
  if [[ -n ${POINT_FIXTURE:-} ]]; then
    echo "cb439fdd11aa4b4f43d20ee7a3c90cd4358c1c406fca4d80ae7260929c20dacf  $POINT_FIXTURE" | sha256sum -c -
    export POINT_FIXTURE
    swiftc() { command swiftc "$POINT_FIXTURE" "$@"; }
    export -f swiftc
  fi
  for mode in -Onone -O; do
    bash PDF/Integration/Tests/compile.sh "$out/bin$mode" "$mode"
  done
)
git ls-files -z PDF Navigation Storage modules/apple Viewport tests/lasso '*.contract' '*.ts' app.json assets/folio-app-icon.png verification/performance | xargs -0 sha256sum > "$out/inputs"
find "$out/site" "$out"/bin-*/connected -type f -exec sha256sum {} + >> "$out/inputs"
node verification/performance/linux.mjs "$out" 20 > "$out/rows.jsonl" 2> "$out/summary.log"
sha256sum -c --quiet "$out/inputs"
cat "$out/summary.log"
```

The JSONL rows are specific to this probe and cannot be passed to report.py. Keep the fresh build, logs and synthetic notebook copies private. Use one trial for an entry smoke check. Discard partial results after any failure. Do not mix builds or compare runs on different machines.

## Interpretation

The independent variable is the number of imported copies of the same synthetic two-page lecture, 1 or 12, alongside the original blank notebook. Each package gets its own identity. This changes total pages along with shelf size and cannot isolate those costs. Each Swift mode gets the same on-disk seed per size. Every trial uses a fresh copy, a new Swift process and a new browser context. Chromium stays running and filesystem caches may be warm. Trial order reverses on alternate sweeps. Each summary pair is median and nearest-rank p95 for one mode and size. Twenty samples are exploratory.

All elapsed times use the Node monotonic clock in milliseconds and include test transport. UI measurements include Playwright actionability and assertion overhead.

- open starts before spawning Swift and ends at the expected mounted, clean first page with enabled Lasso. initialState is the first state request through Swift reply inside that interval. PDF verification invokes Python subprocesses. Do not attribute their time to native PDFKit.
- library covers the Library click through checking the shelf count and detached canvas. resume covers Continue through the matched page on a new visit.
- stroke and gesture run from synthetic dispatch through queue drain and notification. turn includes gesture and the Page 2 mount. card starts with the visible Page 1 card click and ends at the return mount. These intervals overlap.
- swiftHwmKiB is the Swift process high-water RSS from procfs. It excludes Python helpers and the browser. jsHeapBytes is one CDP used heap sample after the return, sensitive to garbage collection.

The test requires a clean revision increment, the expected live mark after return, and unchanged saved and neighboring archive bytes. The render probe uses the paper element's measured size and checks placement only. No PDF raster or PencilKit strokes are painted by these doubles.
