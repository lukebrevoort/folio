#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
root=$PWD
d=$(mktemp -d)
trap 'rm -rf -- "$d"' EXIT
swiftc -warnings-as-errors -module-cache-path "$d/cache" Transfer.swift QuartzCodec.swift Tests/FixtureCodec.swift Tests/Check.swift -o "$d/check"
swiftc -warnings-as-errors -module-cache-path "$d/cache" Transfer.swift RasterPlan.swift Tests/RasterCheck.swift -o "$d/raster"
"$d/raster"
cd "$d"
export XDG_CACHE_HOME="$d/cache"
python3 "$root/Tests/fixture.py" generate
"$d/check" "$root/Tests/fixture.py"
python3 "$root/Tests/fixture.py" verify
