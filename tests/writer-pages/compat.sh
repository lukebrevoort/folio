#!/usr/bin/env bash
# Optional compile-only probe. Fetch the reviewed handoff commit before running.
set -euo pipefail
cd -- "$(dirname -- "$0")/../.."
: "${EXACT_ROOT:?Set EXACT_ROOT to the pinned Exact checkout}"
sdk=$(cd "$EXACT_ROOT" && pwd -P)
test "$(git -C "$sdk" rev-parse HEAD)" = 26396c4acb2ac22328b0f72f84af28f460e73c75
handoff=5055f20f7f331864fe61d5adab9cba8a078c7db6
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
git archive "$handoff" app.contract app.json app.ts toolbar.contract library.contract modules | tar -x -C "$scratch"
cp writer-pages.contract pages-organizer.contract "$scratch/"
cd "$sdk"
export EXACT_ROOT="$sdk" EXACT_APP_DIR="$scratch"
python3 - "$scratch/app.contract" <<'PY' | cargo +1.100.1 run --locked --quiet -p contract --bin contract -- build "$scratch/app.contract" --stdin --json --errors-only -o "$scratch/probe.plan"
from pathlib import Path
import sys
source = Path(sys.argv[1]).read_text()
start = source.index("          if showingPages\n")
end = source.index("          if writing.failed\n", start)
source = source[:start] + """          if showingPages
            ReadOnlyWriterPages(shown=shownScope, live=liveScope, ready=writing.ready, inLibrary=writing.inLibrary, dirty=writing.dirty, failed=writing.failed, pendingWrite=blocked, openPage=openPage)
""" + source[end:]
source = source.replace("  action togglePages\n", """  state writerRevision = 1
  state shownScope = WriterPageScope(notebookID="", session="", revision=0, pageIDs=[], active="")
  derive liveScope = WriterPageScope(notebookID=legacy.id, session="compile-only", revision=writerRevision, pageIDs=legacy.pageIDs, active=writing.active)

  action togglePages
    shownScope = liveScope
""")
print('use ReadOnlyWriterPages, WriterPageScope from "./writer-pages.contract"')
print(source)
PY
test -s "$scratch/probe.plan"
