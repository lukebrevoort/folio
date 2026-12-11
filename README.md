# Exact Notebook

An experimental, Pencil-first iPad notebook for offline writing. The first milestone is a reliable writing surface, not an AI assistant.

| Boundary | Stack |
| --- | --- |
| Notebook UI and tools | [Exact](https://github.com/expo/exact) Contract UI |
| Native ink | Swift, iPadOS, and PencilKit |
| Portable compiler and tests | Rust on Linux |
| iPad build and beta testing | Xcode and internal TestFlight |

## First milestone

- Create, rename, open, and add pages to a blank notebook.
- Write, erase, select, and undo with PencilKit.
- Preserve editable ink and page identity across offline relaunch and interrupted saves.
- Verify the integrated app separately in Simulator and on a physical iPad.

The Exact toolchain and sample compile have been independently reproduced on Linux. This repository is the integration home; the iPad app is not yet buildable from this repository. PDF support and additional notebook organization are later milestones. AI, recognition, cloud sync, and accounts are outside the first build.

## Changes and review

Use one focused branch per workstream and open a draft pull request. Include the exact revision, repeatable verification commands, a useful failure case, and what was not tested. Keep secrets, signing material, private notes, and personal data out of the repository. Use synthetic fixtures. No automatic merges or releases.
