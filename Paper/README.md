# Page paper

The production sources are the Exact menu and picker in `picker.contract`,
the noninteractive UIKit underlay in `Paper.swift`, and the metadata owner
in `PagePaper.swift`. The two existing test apps stage these same sources.

## Shared writer hookup

The coordinator can apply `git apply Paper/writer.patch` on the 1bb61ac
writer after taking these sources. The patch is separate because zoom
also owns the canvas mount. It adds a Paper popover keyed by active UUID,
the `savePaper(page, templateId)` source, both native state reply paths,
the queued save, the underlay and the required source copies. It makes
no changes to drawing serialization. Retire the patch after integration.

The patch uses the original unzoomed canvas bounds. When combining with
finite navigation, keep the underlay below the transparent canvas. Replace
its autoresizing placement with the same paper-local bounds, origin and
scale used by navigation, including during pan, rotation, zoom and Fit.
Do not apply the viewport twice or transform the stored drawing. Preserve
any library and session guards in the combined writer before saving.

Each page can have one sibling of the notebook index named
`<UUID>.folio-paper`. The entire UTF-8 record is `folio-paper/1`, the
uppercase page UUID and the template ID, each terminated with LF. No file
means blank. Only explicit changes write, atomically under the existing
notebook writer. The active selection is cached between state reads. Every
save rechecks the on-disk bytes. Unreadable, foreign and unsupported records
disable the menu and leave ink available on neutral paper. Do not overwrite
them with a default. The existing index and page records remain untouched.

## Verification

With the pinned tools and EXACT_ROOT set, run `bash tests/page-paper/check.sh`
from a clean checkout. It uses the real notebook with synthetic ink, applies
the hookup to a temporary copy of the tracked app, runs the bridge checks,
compiles the app plan and parses the native test. Run `bash tests/paper/check.sh`
and `bash tests/paper-picker/run.sh portable` for geometry and picker checks.

On a development Mac with a disposable Simulator and the hookup applied,
run from the root with an absolute EXACT_ROOT.

```bash
bash scripts/run-ios.sh --smoke
stage="$PWD/.exact/folio-ios"
cp tests/page-paper/paper.test.contract "$stage/"
EXACT_APP_DIR="$stage" bun "$EXACT_ROOT/scripts/agent.mjs" ios --app "$stage" --touch platform \
  --storage folio-paper-check --reset-storage --test "$stage/paper.test.contract"
```

Relaunch the same synthetic store without resetting it. Expect ruled on
page one and dots on page two. Check ink landmarks, undo and redo, light
and dark rendering, Apple Pencil and VoiceOver on hardware. The portable
checks cannot establish native alignment or input behavior.
