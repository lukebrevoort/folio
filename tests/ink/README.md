# Folio's Exact ink module

The module implements the iOS interface in [Folio draft PR #3](https://github.com/lukebrevoort/folio/pull/3). Contract supplies `pageId`, `penColor`, and `penWidth` to the `folio-ink` view. Its data source calls `native.later` for `state`, `newPage`, `openPage`, `undo`, `redo`, `retry`, and `saveTool`. The native module invalidates the `writing` topic. PencilKit archives stay in the native host.

The integration build needs one source staging step. Copy `Storage/Sources/FolioStorage/PageStore.swift` into the staged application's `modules/apple/` directory beside the adapter files before invoking Exact's Apple builder. This compiles the existing PageStore implementation into the native module. Exact's [module source capture](https://github.com/expo/exact/blob/26396c4acb2ac22328b0f72f84af28f460e73c75/host/apple/build.mjs#L1114-L1140) compiles that directory. The [app manifest schema](https://github.com/expo/exact/blob/26396c4acb2ac22328b0f72f84af28f460e73c75/scripts/app.schema.json#L1575-L1581) accepts pinned remote Swift packages at the app level. The staged source keeps Folio's local Swift package as the source of the persistence implementation.

## Run the checks

With Exact's pinned compiler built, run this from the Folio checkout.

```sh
"$EXACT_ROOT/target/debug/contract" build tests/ink/app.contract --json --errors-only -o /tmp/folio-ink.plan
```

On macOS with PencilKit available, compile and run the storage and archive checks.

```sh
check=$(mktemp -d)
swiftc -swift-version 5 -warnings-as-errors \
  Storage/Sources/FolioStorage/PageStore.swift modules/apple/InkPages.swift \
  modules/apple/InkNotebook.swift tests/ink/InkPagesCheck.swift -o "$check/ink-check"
"$check/ink-check"
```

The same check runs on Linux with synthetic ink bytes if a temporary copy of `PageStore.swift` imports `Glibc` in place of `Darwin`. The macOS-only case builds two PencilKit strokes, reopens them from disk, and checks their ink types, widths and distinct colors. Page undo/redo history is session-local and retains up to 32 edits per page. The last committed drawing is recovered after relaunch. Failed writes retain the most recent unsaved drawing in memory until retry or exit.
