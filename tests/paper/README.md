# Finite paper fixture

Only [Paper.swift](../../Paper/Paper.swift) is intended for reuse. The isolated Exact app
keeps two in-memory page choices and displays the same synthetic diagonal on
both pages. Switching paper invalidates a noninteractive UIKit underlay.
The transparent PencilKit sibling owns the ink. Neither the palette nor the
pattern defines the page size or modifies the ink transform.

At fractional page bounds a final dot or hairline can extend past the edge.
UIKit clips these marks to the sheet with `context.clip(to: bounds)` before
drawing. The guide positions stay fixed even when only part of a mark fits.

For integration, let the notebook owner supply an optional template ID keyed
by page UUID. Resolve missing or unrecognized IDs to blank for display without
rewriting the original value. Pass the resolved choice to the underlay in
the same finite page bounds and transform as ink. Keep selection outside
drawing bytes and undo history. The coordinator still needs to connect page
metadata, the picker, app staging and the native surface. Do not ship the
fixture module or its synthetic drawing.

Run `bash tests/paper/check.sh` from the root with an absolute `EXACT_ROOT`
and the [pinned toolchain](../../docs/verification.md). This checks Swift
geometry and sRGB contrast, parses iOS Swift syntax, compiles the Contract
plan and parses the iOS test. Guide contrast ranges are visual design targets
for decorative marks. They do not establish text or ink accessibility.

## Development Mac check

With the same toolchain and a disposable iPad Simulator selected, run

```bash
stage=$(mktemp -d)
cp -R tests/paper/. "$stage/"
cp Paper/Paper.swift "$stage/modules/apple/"
cd "$stage"
export EXACT_APP_DIR="$PWD"
bun "$EXACT_ROOT/host/apple/build.mjs" --ios --run "$PWD"
bun -e 'const {run} = await import(process.env.EXACT_ROOT + "/scripts/app-cli.mjs")
process.exit(await run({dir: process.cwd(), name: "paper", exact2: process.env.EXACT_ROOT, args: ["test", "ios"]}))'
```

Check both appearances at native resolution. The 432 × 576 pt sheet should
stay fixed, with no marks on blank, 17 rules at 32 pt intervals, 23 rows
and 17 columns of grid lines or 391 dots at 24 pt intervals. Check one
backing pixel per line and no guide bleed. The orange stroke should stay
at the same grid crossings. The fixture asserts matching frames, stroke
locations and archive bytes around each native template update. The Contract
test checks the two selections independently. It cannot establish rendering
quality, persistence or physical Pencil behavior.
