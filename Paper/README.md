# Page paper

The production sources are the Exact menu and picker in `picker.contract`,
the noninteractive UIKit underlay in `Paper.swift`, and the metadata owner
in `PagePaper.swift`. The two existing test apps stage these same sources.

## Shared writer hookup

The coordinator can apply `git apply Paper/writer.patch` on the 1bb61ac
writer after taking these sources. The patch is separate because zoom
also owns the canvas mount. It adds a Paper popover keyed by selection session,
the `savePaper(page, templateId)` source, both native state reply paths,
the queued save, the underlay and the required source copies. It makes
no changes to drawing serialization. Retire the patch after integration.

For zoom #39 at `5e844bb624476dc5a469fd5790bed4db7372d920`, combine
the two source changes first, then apply `git apply Paper/writer.patch`
and `git apply Paper/zoom.patch` in order. The second patch only reads
the existing viewport frame on configuration, restore, pan and pinch.
It also updates the zoom test's synthetic state fields and staged sources.
The underlay stays viewport-sized and draws in clipped paper coordinates.
At less than two backing pixels per grid interval, it omits dense guides.
Run `bash tests/viewport/run.sh` on the composition. Preserve library and
session guards in any later combined writer.

The notebook supplies the metadata root from its own index URL. A random,
in-memory token changes on each successful active-page change, on reopening
the notebook and on every accepted paper request. The menu captures the
token and the writer checks it again after queueing, before touching disk.
A second request with that token cannot reuse it, even on the same page.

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
compiles the app plan and parses the native test. A synthetic Exact host
dispatches production choice handlers directly without opening a native
popover. With commit 2cbe8c9 available, `bash tests/page-paper/reproduce-old.sh`
reproduces both original failures against only that historical source. Run `bash tests/paper/check.sh`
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
