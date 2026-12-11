#!/usr/bin/env bash
set -euo pipefail
umask 077

# Keep raw diagnostics private. Do not print paths, environment or subprocess output.
if ! evidence=$(mktemp -d "${FOLIO_TOUCH_EVIDENCE_PARENT:-${TMPDIR:-/tmp}}/folio-touch-evidence.XXXXXXXX" 2>/dev/null); then
  printf '%s\n' 'Could not create private touch evidence directory.' >&2
  exit 1
fi
if ! evidence=$(cd -- "$evidence" 2>/dev/null && pwd -P); then
  printf '%s\n' 'Could not resolve private touch evidence directory.' >&2
  exit 1
fi
scratch=
trap 'if [[ -n $scratch ]]; then rm -rf -- "$scratch"; fi' EXIT

prepare() {
  if [[ $(uname -s) != Darwin || $(uname -m) != arm64 ]]; then
    printf '%s\n' 'Touch preflight requires an arm64 development Mac.' >&2
    return 2
  fi
  if [[ ! ${EXACT_SIM:-} =~ ^[[:xdigit:]]{8}-[[:xdigit:]]{4}-[[:xdigit:]]{4}-[[:xdigit:]]{4}-[[:xdigit:]]{12}$ ]]; then
    printf '%s\n' 'Select the UUID of an already booted disposable iPad Simulator.' >&2
    return 2
  fi
  EXACT_ROOT=$(cd -- "${EXACT_ROOT:?Set EXACT_ROOT to the pinned Exact checkout.}" && pwd -P) || return
  export EXACT_ROOT
  test "$(git -C "$EXACT_ROOT" rev-parse HEAD)" = 26396c4acb2ac22328b0f72f84af28f460e73c75 || return
  test "$(xcrun --sdk iphonesimulator --show-sdk-version)" = 27.1 || return
  test "$(bun --version)" = 1.4.2 || return
  xcrun simctl list devices booted --json | jq -e --arg id "$EXACT_SIM" '
    [.devices[][] | select(.udid == $id and .state == "Booted" and (.name | startswith("iPad")))]
    | length == 1
  ' >/dev/null || return

  root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P) || return
  scratch=$(mktemp -d) || return
  # Exact writes its XCTest output under os.tmpdir(). Keep that output outside
  # scratch even if the driver is interrupted, with no copy of the xctestrun file.
  ln -s -- "$evidence/xctest.log" "$scratch/exact-touches-$EXACT_SIM.log" || return
  # The preflight remains cache-only, even if the cache vanishes after inspection.
  cat > "$scratch/codesign" <<'SIGN' || return
#!/usr/bin/env bash
printf '%s\n' 'Folio touch preflight blocked a signing command.' >&2
exit 125
SIGN
  chmod +x "$scratch/codesign"
}

: > "$evidence/xctest.log"
: > "$evidence/phases.log"
status=0
if prepare > "$evidence/driver.log" 2>&1; then
  TMPDIR="$scratch" PATH="$scratch:$PATH" \
    bun "$root/touch-startup.mjs" "$evidence/phases.log" >> "$evidence/driver.log" 2>&1 || status=$?
else
  status=$?
  printf 'setup failed\n' > "$evidence/phases.log"
fi

# Allow only known state words out of the private evidence directory.
if [[ -f "$evidence/phases.log" ]]; then
  while IFS= read -r record; do
    case "$record" in
      'compile cached'|'compile unavailable'|'compile failed'|\
      'setup started'|'setup completed'|'setup failed'|\
      'handshake completed'|'handshake failed'|\
      'teardown started'|'teardown completed'|'teardown failed')
        printf 'Touch runner %s.\n' "$record" ;;
    esac
  done < "$evidence/phases.log"
fi
if [[ $status == 0 ]]; then
  expected=$(printf '%s\n' 'compile cached' 'setup started' 'setup completed' \
    'handshake completed' 'teardown started' 'teardown completed')
  if [[ ! -f "$evidence/phases.log" ]] || [[ $(cat "$evidence/phases.log") != "$expected" ]]; then
    printf '%s\n' 'Touch preflight ended without handshake and teardown evidence.' >&2
    status=1
  else
    printf '%s\n' 'Touch runner handshake and teardown passed.'
  fi
elif [[ $status == 3 ]] && [[ -f "$evidence/phases.log" ]] &&
     grep -Fxq 'compile unavailable' "$evidence/phases.log"; then
  # Keep the existing skip marker and exit code consumed by the draft CI workflow.
  printf '%s\n' 'No reusable runner cache. Cold runner signing was refused.' >&2
else
  printf '%s\n' 'Touch runner preflight failed. Inspect private evidence.' >&2
  # Reserve 3 for an explicitly absent cache, never for a driver failure.
  if [[ $status == 3 ]]; then status=1; fi
fi
printf '%s\n' 'Private evidence retained in a folio-touch-evidence.* directory.'
exit "$status"
