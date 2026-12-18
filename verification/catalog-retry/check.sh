#!/usr/bin/env bash
# Run only the public catalog's Linux tests in a disposable checkout.
set -euo pipefail
umask 077
if [[ $# != 1 || $(uname -s) != Linux || $EUID == 0 ]]; then
  echo "Usage as an unprivileged Linux user: bash $0 /path/to/public-catalog" >&2
  exit 2
fi

here=$(cd -- "$(dirname -- "$0")" && pwd -P)
catalog=$(cd -- "$1" && pwd -P)
base=7399ad28f86a2a17f1fa6448c1bb2f0650a5768c
expected=67043e8ab24ab7dac1ad5bc301cd71447d800e2c
unset GIT_DIR GIT_COMMON_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES
export GIT_NO_REPLACE_OBJECTS=1 GIT_NO_LAZY_FETCH=1
if [[ $(git -C "$catalog" rev-parse HEAD) != "$base" ]]; then
  echo "Expected public catalog $base" >&2
  exit 1
fi

# Use the committed tree only. Leave the supplied worktree and index alone.
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
git init -q "$tmp"
(
  cd "$tmp"
  git fetch -q --depth=1 --no-tags "$catalog" "$base"
  git checkout -q --detach "$base"
  git apply --index --whitespace=error "$here/page-two.patch"
  if [[ $(git write-tree) != "$expected" ]]; then
    echo "Unexpected catalog test tree" >&2
    exit 1
  fi
  echo "Public catalog $base with test tree $expected"
  bun test tests/bridge.test.mjs tests/catalog-route/route.test.mjs
  for mode in 5 6; do
    echo "Staged Swift mode $mode"
    bash tests/catalog-route/receiver/check.sh "$mode" staged
  done
)
