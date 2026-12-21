# Folio

Folio is an offline iPad notebook built with Exact and PencilKit. This draft promotes the public single-notebook writing entry point onto a branch based on `main`.

The app opens one notebook, provides page selection and creation, pen settings, Undo/Redo and save feedback. It does not mount Library or select catalog notebooks. On non-iOS hosts it displays “Folio writing requires an iPad.”

**Draft only: native launch, writing, page turn and editable quit/reopen acceptance are not verified for this assembled tree. Do not merge or treat it as an installable release.** Library integration, native Eraser qualification and physical Pencil behavior remain separate holds.

Read [AGENTS.md](AGENTS.md), the [architecture map](docs/architecture.md), [verification guide](docs/verification.md), and [source provenance and holds](docs/public-notebook-baseline.md).

## Portable checks

The supported compiler/bridge entry point requires Git, Rust 1.100.1 and Bun 1.4.2, with Exact pinned to `26396c4acb2ac22328b0f72f84af28f460e73c75`.

```sh
bash scripts/check-exact.sh
bash verification/ink-check.sh
```

The second command requires Swift and uses synthetic archive bytes on Linux. Neither command proves native rendering or physical input. The draft builder's environment lacked Bun, Rust and Swift; those required checks remain setup holds until run with the supported toolchains.

The existing Python verifier and all native merge requirements remain in place. Main’s Actions workflow remains manual-only. No hosted workflow is required or authorized by this draft.

## Native entry point

`scripts/run-ios.sh` stages the public root app, toolbar, icon, three native adapter files and PageStore. It retains the public host admission and isolated device guards. A separately authorized native owner must qualify the exact candidate before any build, install, signing or launch; this promotion performs none of them.

Required acceptance: launch the actual app, write distinct marks on two pages, return to the first page, quit and reopen, edit recovered ink, and verify the neighboring page stayed unchanged. Library → correct notebook/page is not supplied by this slice.
