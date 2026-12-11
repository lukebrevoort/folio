# Bounded background save

`InkPages.drainPending(whileAllowed:)` is the portable save owner's background entry point. It snapshots the pending edit identities once and awaits writes on the existing PageStore actor. The lifecycle owner must provide a monotonic deadline predicate and cancel the **same task that executes the drain** when the allowance expires. A task that merely waits for an independently queued drain does not own its cancellation.

The predicate is sampled on the main actor before preparation and before dispatching the commit. PageStore checks task cancellation on its own executor immediately before starting the atomic replacement. If the deadline passes while a valid commit is queued at PageStore, changing the predicate alone can still allow that write to start.

| Expiration example | Commit and acknowledgement |
| --- | --- |
| Page A's revision 2 is queued. The lifecycle owner cancels the drain before PageStore reaches its cancellation check. | The valid commit throws `CancellationError` before replacement. The drain returns `expired: true`, leaves A's draft pending, preserves A's previous disk revision, and stops before attempting B. Cancellation does not add A to `failedPageIDs`. |
| PageStore has already passed its cancellation check for A2 when the lifecycle owner cancels. | Replacement may finish. On success, A2 is acknowledged even though the drain reports expiration. Only the draft matching A2 clears. A newer A3 and any unattempted B draft remain pending. If replacement throws an I/O error, A is recorded in `failedPageIDs` and its draft remains pending. |

Ordinary I/O failures are scoped to their pages and do not prevent other pages from getting an attempt while the allowance remains open. A stale ticket returns `false` without committing or acknowledging a revision. The drain makes one pass and leaves newer edits for the existing save or retry path.

## Native integration boundary

Retain the task handle for the operation that runs the drain in Exact's existing native save queue. Capture the mounted drawing through the existing owner before queueing. Check the same deadline when the queued operation starts, cancel the task on allowance expiration, and publish the usual writing state after completion. A native allowance owner must end its allowance exactly once on completion or expiration, even if an in-flight write returns later. Keep native expiration handling on a path that can run without waiting for the save queue. There is no UIKit lifecycle registration in this draft. Verify capture, background execution, expiration and foreground Retry on iPad before wiring it into the app.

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

On macOS, use the original PageStore source in the compiler command. The fixture covers a cancelled task, deadline expiry after preparation and after an acknowledgement, a newer pending edit, a second page, a failed replacement, retry, and reopen. The fixture samples expiry before dispatch and after an acknowledgement. The actor-queue race above is a lifecycle integration example. The save path uses Swift actor suspension rather than a synchronous wait on the main actor. This fixture exercises those boundaries with real files and synthetic ink bytes. Native UI responsiveness and lifecycle callbacks require device testing.
