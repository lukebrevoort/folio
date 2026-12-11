#!/usr/bin/env bash
set -euo pipefail

revision=26396c4acb2ac22328b0f72f84af28f460e73c75
destination=${1:?Pass a new directory for the Exact checkout.}
if [[ -e $destination ]]; then
  printf 'Exact checkout destination already exists: %s\n' "$destination" >&2
  exit 1
fi

export GIT_TERMINAL_PROMPT=0
git init -q "$destination"
for attempt in 1 2 3; do
  printf 'Exact source fetch attempt %s/3 (%s)\n' "$attempt" "$revision" >&2
  if git -C "$destination" -c http.lowSpeedLimit=1024 -c http.lowSpeedTime=120 \
      fetch --no-tags --depth=1 https://github.com/expo/exact.git "$revision"; then
    actual=$(git -C "$destination" rev-parse --verify 'FETCH_HEAD^{commit}')
    if [[ $actual != "$revision" ]]; then
      printf 'Exact source identity mismatch: expected %s, fetched %s\n' "$revision" "$actual" >&2
      exit 1
    fi
    git -C "$destination" switch --detach "$revision"
    exit 0
  fi
  if [[ $attempt != 3 ]]; then sleep "$((attempt * 2))"; fi
done
printf 'Exact source fetch failed after 3 attempts. Folio build and tests did not start.\n' >&2
exit 1
