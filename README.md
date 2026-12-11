# Folio

Folio is an offline iPad notebook for writing with Apple Pencil. The first milestone is a reliable writing surface with editable ink that survives relaunch and interrupted saves.

GitHub is the source of record for implementation, review decisions, and verification. Start with [AGENTS.md](AGENTS.md), the [architecture map](docs/architecture.md), and the [verification guide](docs/verification.md).

## Current status

The pinned Exact compiler has been built and tested on Linux. It compiles Exact's upstream Hello sample and rejects malformed Contract input. Folio still needs an integrated app build, an iPad Simulator mount, and physical Apple Pencil verification.

## Portable quickstart

On Linux with Git, rustup, and a C compiler/linker:

```bash
git clone https://github.com/lukebrevoort/folio.git
cd folio
rustup toolchain install 1.100.1 --profile minimal --no-self-update
bash scripts/check-exact.sh
```

The check builds the pinned compiler with the upstream Cargo lockfile, compiles Hello into a nonempty plan, and requires a specific diagnostic from malformed input. See the [verification guide](docs/verification.md) for native prerequisites and evidence requirements.
