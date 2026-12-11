# Bounded background save

`InkPages.drainPending(whileAllowed:)` is the portable save owner's background entry point. It snapshots the pending edit identities once and awaits writes on the existing PageStore actor. The caller can supply a monotonic deadline predicate and cancel the task on expiration. Each attempt checks for expiration before preparing and before committing. PageStore checks task cancellation on its executor before starting the write. A synchronous replacement already underway may finish after expiration. Its acknowledgement updates the committed revision and clears only the matching draft. A newer draft or another page remains independently pending.

A write failure is reported for that page and does not prevent other pages from getting a bounded attempt. Pending drafts follow the current dirty/retry state. No timer extends the allowance and the drain does not loop over edits that arrive during the pass.

## Native integration boundary

Use one lifecycle task and have Exact's existing native save queue call the drain. Capture the mounted drawing through the existing owner before queueing. Check the same deadline when the queued operation starts, cancel the task on allowance expiration, and publish the usual writing state after completion. A native allowance owner must end its allowance exactly once on completion or expiration, even if an in-flight write returns later. Keep native expiration handling on a path that can run without waiting for the save queue. There is no UIKit lifecycle registration in this draft. Verify capture, background execution, expiration and foreground Retry on iPad before wiring it into the app.

Atomic replacement is the commit boundary tested here. Stable-media durability after power loss and execution after iOS suspends the process are outside this contract.

## Run the synthetic fixture

With Swift 6.2.4 on Linux, from the checkout root:

```bash
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
export CLANG_MODULE_CACHE_PATH="$work/clang"
sed 's/^import Darwin$/import Glibc/' Storage/Sources/FolioStorage/PageStore.swift > "$work/PageStore.swift"
swiftc -swift-version 5 -warnings-as-errors "$work/PageStore.swift" \
  modules/apple/InkPages.swift tests/ink/BackgroundDrainCheck.swift -o "$work/check"
"$work/check"
```

On macOS, use the original PageStore source in the compiler command. The fixture covers a cancelled task, deadline expiry after preparation and after an acknowledgement, a newer pending edit, a second page, a failed replacement, retry, and reopen. The save path uses Swift actor suspension rather than a synchronous wait on the main actor. This fixture exercises those boundaries with real files and synthetic ink bytes. Native UI responsiveness and lifecycle callbacks require device testing.
