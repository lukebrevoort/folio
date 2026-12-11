# Folio

Folio is an offline iPad notebook for writing with Apple Pencil. The first milestone is a writing surface with editable ink that survives reopening and interrupted saves.

GitHub is the source of record. Start with [AGENTS.md](AGENTS.md), the [architecture map](docs/architecture.md), and the [verification guide](docs/verification.md).

## Writing candidate

Exact owns the notebook shell, selection, tool actions and save feedback. The Paper-first toolbar runs in Exact Contract. A native view provides the writing surface through PencilKit and the merged page storage. See the [integration interfaces](docs/writing-seams.md) for the toolbar and adapter boundaries. Compiler and bridge tests run on Linux. The iPad mount and physical input need separate evidence.

## Portable check

On Linux with Git, rustup, Bun 1.4.2 and a C compiler/linker:

```bash
git clone https://github.com/lukebrevoort/folio.git
cd folio
rustup toolchain install 1.100.1 --profile minimal --no-self-update
bash scripts/check-exact.sh
```

The check builds the pinned Exact compiler with its lockfile, compiles Folio into a plan, checks rejection of malformed Contract input, and runs the synthetic bridge tests.

## iPad Simulator

Use a development Mac with the [pinned native SDK prerequisites](docs/verification.md) and set `EXACT_ROOT` to the verified Exact checkout. Run the pinned Exact checkout’s `bun scripts/exact.mjs setup` once, then run `bash scripts/run-ios.sh` from Folio. Set `EXACT_SIM` to an iPad Simulator name or UUID for repeatable testing. Apple Pencil input and palm rejection require a physical iPad.
