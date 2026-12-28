#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../.."
test "$(uname -s)" = Linux
umask 077
d=$(mktemp -d)
trap 'rm -rf -- "$d"' EXIT
sed 's/^import Darwin$/import Glibc/' Storage/Sources/FolioStorage/PageStore.swift > "$d/PageStore.swift"
swiftc -j 1 -swift-version 5 -warnings-as-errors -D PAGE_TRANSACTION_CHECK \
    -module-cache-path "$d/modules" "$d/PageStore.swift" modules/apple/{InkPages,InkNotebook}.swift \
    Viewport/{PageSwipe,PaperViewport}.swift Navigation/*.swift Library/{NotebookOrganization,FilingVisit}.swift \
    PDF/*.swift PDF/Tests/TestReader.swift PDF/Library/*.swift Pages/PageSelection.swift \
    Paper/{NotebookPaper,PaperPattern}.swift Pages/Tests/TransactionCheck.swift -o "$d/check"
mkdir -p "$d/PDF/Tests"
cp PDF/Tests/fixture.py "$d/PDF/Tests/"
script="$PWD/Pages/Tests/transaction.py"
(cd "$d" && python3 -IB "$script")
