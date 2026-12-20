# Public single-notebook promotion

Base: `038dcfa0ed09823790703f300dcdc3535f41b41d` (`main`).
Public merged source: `0fd70415ab3cc8c624e5d6279c29798f37594357` (`writing/integrated-folio`).
Every imported source file below is byte-identical to that source. Only this document and the root README are newly written. The neutral icon was introduced in public ancestor `cd5fc467764937af5e3ce886b40405298ee77853`; no external media was used.

The root Contract mounts the public iOS single-notebook writer. Its TypeScript bridge and native module preserve the existing page/history/save contracts. This does not add catalog routing, a replacement writer, a Retry correction, or an alternate native candidate.

## Gates and limits

- Main's `AGENTS.md`, `verification/README.md`, `.github/workflows/portable.yml` and `verification/folio.json` are preserved byte-for-byte. No tests, approval requirements or merge gates are relaxed.
- The supported Exact/Bun compiler and Swift archive checks have not run on this assembled tree. Missing pinned toolchains are a setup blocker.
- Python guard tests use closed command doubles and synthetic records. A pass establishes portable wrapper behavior only; it does not call Apple tools or prove an installed app.
- The unchanged bridge tests can additionally run under Node 24 using its TypeScript support. That supplementary run does not satisfy the required Bun/Exact entry-point gate.
- The native acceptance sequence remains NOT RUN: actual launch → write → turn → quit/reopen → edit recovered ink, with the neighboring page unchanged.
- Native Eraser settlement, physical Pencil/palm input, signing, release and deployment remain HOLD.
- Public #134 implementation is present unchanged through the three native files and PageStore. Its additional erase-retirement runner depends on a host from unmerged commit `97221dc17d1eb1991514cd3d296ba28126d26bad`. That runner/host are not imported or executed here. This leaves its additional native-adapter regression coverage unverified for this promotion; the updated PageStore regression and existing InkPages checks are included.
- The existing verification registry still names a native CI producer absent from the manual-only workflow. This draft neither runs hosted Actions nor changes that provenance requirement. The corresponding readiness gate remains blocked.
- Library → correct catalog notebook/page is unavailable. `library.contract`, FolioLibrary and NotebookPages remain outside this minimal slice because their merged components do not provide the root catalog mount. No public-but-unmerged catalog code is imported.

## Source manifest

| Path | Public source blob |
| --- | --- |
| `.gitignore` | `e8b00977bf8e61afe7245ea02a2fc24137c88982` |
| `app.contract` | `70ddc7baaa0c1e3219fc3e2f90900fad8e637ab3` |
| `app.ts` | `7acb413304ae0db3ee292454160f08974e9fc0cd` |
| `app.json` | `77489026fd1f477c2d54d8235bc2470b6e2520d1` |
| `toolbar.contract` | `744d3c454a8fa2538c7b901bca0eb40daed92bbb` |
| `assets/folio-app-icon.png` | `6d3f7712d46c515904b3818da228e29f702fb4f4` |
| `modules/apple/FolioInk.swift` | `2ce552191d175a935cee91a1d51c376addb81357` |
| `modules/apple/InkNotebook.swift` | `def563aa6c5e7e55a101ee6330854911d8d707f6` |
| `modules/apple/InkPages.swift` | `89342c403d7935d0185a5550f7e3bc5488f48adc` |
| `Storage/Sources/FolioStorage/PageStore.swift` | `db4da63d5a8244e806953fcc01fc57f1ebd7920e` |
| `Storage/Tests/FolioStorageTests/PageStoreTests.swift` | `347332e7742e935549d2a9e0c7cf4391ce918e6e` |
| `scripts/check-exact.sh` | `212a068c0c26567a1329e3dc9c7f4a388527ec0f` |
| `scripts/fetch-exact.sh` | `50974f2fc85ffb560ada4c0d2cbb081c5b671ad3` |
| `scripts/run-ios.sh` | `0253ab42201f4a036059c79a015a8bc1cf987241` |
| `scripts/ipad.py` | `9b7c7b8232e68aa821dcf5ac2107df5be357022b` |
| `scripts/check-ipad-ink.sh` | `276a5c39f78a4fbe4e5397f207132b072b137050` |
| `tests/bridge.test.mjs` | `c5ed0ed362c0019ba6a164529f361765975a1252` |
| `tests/ink/InkPagesCheck.swift` | `1e7b105fbd5f8e146c1f0ecfb986fe635f16ae48` |
| `tests/native/ink.test.contract` | `a44a79a551b2b632c81f8d7c3a4766225bbdd616` |
| `tests/native/mount.test.contract` | `dcd4db23b4c62479861dc9a94dd32a020b0c31c1` |
| `verification/simulator_host.py` | `63d97cc5b9c63ad8cbe7a2c3d151f166f48d35f0` |
| `verification/test_direct_ipad.py` | `28ead888a5319047fc5e1fed655557d2af668bf5` |
| `verification/test_simulator_host.py` | `c4cba6f43dbfdd0a244e9acf95aa18806c60715e` |

## Reproduce source verification

From the repository root, compare each imported path with the source commit:

```sh
git rev-parse 0fd70415ab3cc8c624e5d6279c29798f37594357:app.contract
git hash-object app.contract
git diff --check
```

The two blob IDs must agree; repeat for the full manifest. Fresh independent review must use the published candidate's exact commit and tree, not inherit historical integration results.
