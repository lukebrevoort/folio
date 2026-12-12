#!/usr/bin/env bash
# Run from any directory. All installs belong to a private cloud cache.
set -Eeuo pipefail
umask 077
root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)
cd "$root"
mode=${1:-build}
case "$mode" in
  build|setup|web|run) ;;
  *) echo "Usage: bash verification/cloud-linux/bootstrap.sh [build|setup|web|run COMMAND ...]" >&2; exit 2 ;;
esac
fail() { echo "cloud-linux: $*" >&2; exit 1; }
stage=host
trap 'rc=$?; echo "cloud-linux: $stage failed (line $LINENO, exit $rc)" >&2; exit "$rc"' ERR
[[ $(uname -sm) == "Linux x86_64" ]] || fail "requires x86_64 Linux"
for tool in python3 git curl sha256sum tar gzip cc c++ make; do
  command -v "$tool" >/dev/null || fail "missing host tool: $tool"
done
python3 -c 'import sys; print(sys.version); sys.exit(sys.version_info < (3,10))' || fail "verification requires Python 3.10+"
cache=$(realpath -m -- "${FOLIO_CLOUD_HOME:-$HOME/.cache/folio-linux}")
[[ "$cache/" != "$root/"* && "$cache" != / ]] || fail "use a dedicated cache outside Folio"
mkdir -p "$cache/home"
export HOME="$cache/home" XDG_CACHE_HOME="$cache/home/.cache" CARGO_HOME="$cache/cargo" RUSTUP_HOME="$cache/rustup"
export PLAYWRIGHT_BROWSERS_PATH="$cache/browsers" EXACT_FEEDBACK=0
export BUN_INSTALL_CACHE_DIR="$cache/bun-cache"
export PATH="$CARGO_HOME/bin:$cache/bun/package/bin:$cache/swift/usr/bin:$HOME/.cache/exact/binaryen/version_132/bin:$PATH"
export GIT_TERMINAL_PROMPT=0
unset EXACT_APP_DIR RUSTUP_TOOLCHAIN
rust=1.100.1
revision=26396c4acb2ac22328b0f72f84af28f460e73c75
if [[ -n ${EXACT_ROOT:-} && ! -d $EXACT_ROOT ]]; then
  fail "EXACT_ROOT must point at an existing checkout: $EXACT_ROOT"
fi
EXACT_ROOT=$(realpath -m -- "${EXACT_ROOT:-$cache/exact-$revision}")
export EXACT_ROOT
printf 'Folio %s\nCache %s\n' "$(git rev-parse HEAD)" "$cache"
check_exact() {
  local actual dirty
  [[ $(git -C "$EXACT_ROOT" rev-parse --show-toplevel) == "$EXACT_ROOT" ]] || fail "expected an Exact repository root at $EXACT_ROOT"
  actual=$(git -C "$EXACT_ROOT" rev-parse HEAD)
  [[ $actual == "$revision" ]] || fail "Exact expected $revision, got $actual"
  dirty=$(git -C "$EXACT_ROOT" status --porcelain)
  [[ -z $dirty ]] || fail "dirty Exact checkout at $EXACT_ROOT"
  echo "Exact $actual"
}
stage="Exact source"
if [[ ! -e $EXACT_ROOT ]]; then
  tmp=$(mktemp -d "$cache/source.XXXXXXXX")
  bash scripts/fetch-exact.sh "$tmp/exact"
  mv -T "$tmp/exact" "$EXACT_ROOT"
  rmdir "$tmp"
fi
check_exact

download() {
  local url=$1 digest=$2 file=$3
  curl --fail --location --retry 3 --connect-timeout 30 --silent --show-error "$url" -o "$file"
  printf '%s  %s\n' "$digest" "$file" | sha256sum -c -
}
unpack() {
  local tmp
  tmp=$(mktemp -d "$cache/install.XXXXXXXX")
  download "$1" "$2" "$tmp/archive"
  mkdir "$tmp/tree"
  tar -xzf "$tmp/archive" -C "$tmp/tree" --strip-components="$4"
  mv -T "$tmp/tree" "$3"
  rm -- "$tmp/archive"
  rmdir "$tmp"
}
stage="Bun 1.4.2"
if [[ ! -x $cache/bun/package/bin/bun ]]; then
  unpack https://registry.npmjs.org/@oven/bun-linux-x64/-/bun-linux-x64-1.4.2.tgz \
    0c75e0b94e9d56cece77abb7d03e9995b47b79506df5dcca3046eeb888db5934 "$cache/bun" 0
fi
bun --version
[[ $(bun --version) == 1.4.2 ]] || fail "expected Bun 1.4.2"
stage="Linux Swift 6.1.2"
if [[ ! -x $cache/swift/usr/bin/swiftc ]]; then
  unpack https://download.swift.org/swift-6.1.2-release/ubuntu2404/swift-6.1.2-RELEASE/swift-6.1.2-RELEASE-ubuntu24.04.tar.gz \
    d749d5fe2d6709ee988e96b16f02bca7b53304d09925e31063fd5ec56019de9f "$cache/swift" 1
fi
swiftc --version
[[ $(swiftc --version) == "Swift version 6.1.2 "* ]] || fail "expected Swift 6.1.2"
stage="Rust $rust"
if [[ ! -x $CARGO_HOME/bin/rustup ]]; then
  download https://static.rust-lang.org/rustup/archive/1.29.3/x86_64-unknown-linux-gnu/rustup-init \
    b1c8cb14e30889e7e2999e6b69e62d9e9b9ffc0f4df8180564d306d9680e6c55 "$cache/rustup-init"
  chmod 700 "$cache/rustup-init"
  "$cache/rustup-init" -y --quiet --no-modify-path --default-toolchain none
  rustup set auto-self-update disable
fi
if ! rustup toolchain list | cut -d ' ' -f1 | grep -Fxq "$rust-x86_64-unknown-linux-gnu"; then
  rustup toolchain install "$rust" --profile minimal --no-self-update
fi
rustc "+$rust" --version
cargo "+$rust" --version
stage="Exact frozen dependencies"
cd "$EXACT_ROOT"
bun install --frozen-lockfile
check_exact
case "$mode" in
  setup) exit 0 ;;
  build)
    stage="Folio plan"
    out=$(mktemp -d "$cache/build.XXXXXXXX")
    CARGO_PROFILE_DEV_DEBUG=0 CARGO_INCREMENTAL=0 CARGO_TARGET_DIR="$cache/contract-target" \
      cargo "+$rust" run --locked -p contract --bin contract -- \
      build "$root/app.contract" --json --errors-only -o "$out/folio.plan"
    test -s "$out/folio.plan"
    sha256sum "$out/folio.plan"
    exit 0 ;;
  web)
    stage="Exact web setup"
    bun scripts/exact.mjs setup --platform web
    check_exact ;;
esac
if [[ -z ${CHROME:-} ]]; then
  browser=$(bun -e 'console.log(require("playwright-core").chromium.executablePath())')
  if [[ -x $browser ]]; then export CHROME="$browser"; fi
fi
if [[ $mode == web ]]; then
  stage="Chromium"
  "${CHROME:?Playwright Chromium unavailable}" --version
  exit 0
fi
cd "$root"
shift
(( $# )) || fail "run requires a command"
exec "$@"
