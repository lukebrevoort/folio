# PDF transfer experiment

This directory is dormant. Only the test executable calls these APIs. No app target, notebook schema, migration or Files integration changes here.

## Contract

On a serial worker, give `PDFTransfer` a trusted private directory and `QuartzCodec()` on Apple platforms. Call `copyIn` with a coordinated read URL. A fresh UUID directory holds the unchanged PDF and a manifest mapping new page UUIDs to zero-based source indices, crop dimensions and clockwise rotations. Keep the returned handle for the session. Its in-memory byte snapshot detects a changed copy before export. For a cold reopen, supply the copy UUID and a previously recorded byte identity to `reopen`. The loader rechecks the PDF limits, manifest order, unique IDs and geometry.

Call `export` with a full permutation of those IDs in notebook order, a nonempty unique subset and synthetic blue lines by ID. Selection order is ignored. Coordinates start at the displayed crop's top left in points. The export draws the selected page backgrounds and lines onto upright pages in a fresh package. This models one imported document. It makes no guarantees for forms, annotations, signatures, links, mixed notebooks or editable PencilKit ink.

Inputs and published PDFs are limited to 16 MiB and 100 pages. Each crop dimension must be 1–4096 points. The entire import must fit 67,108,864 square points summed across crops after rounding each edge up. This provisional limit accommodates 100 US Letter pages. Export can only select a unique subset of those same pages. Only quarter turns and up to 1,000 finite in-bounds lines per exported page are accepted. The worker reopens the output to check its page count, geometry and orientation. Content verification is a separate test. A final cancellation check precedes renaming the pending directory. Errors attempt cleanup of only that operation's scratch directory. Process termination may leave an unpublished pending directory.

## Reproduce with synthetic data

Use Swift 6, Python 3 with PyMuPDF 1.26.6 and Pillow, and Poppler's `pdftoppm`. Run from the repository root.

```sh
bash PDF/Tests/run.sh
bash PDF/Tests/notebook.sh
```

Linux uses a test-only PyMuPDF codec. macOS uses Core Graphics. Both generate five pages, select four and compare Poppler renders of the output against source indices 3, 0, 2, 1 at 72 dpi. All four rotations have offset crops. The check expects blue ink at each planned position and identical pixels outside the ink masks. Investigate any Quartz font or raster differences before activation. Rejection tests compare the published tree, synthetic note sentinel and input bytes. The sentinel tests isolation only.

### Disposable notebook round trip

`notebook.sh` builds the repository’s NotebookPages, FolioLibrary and FolioStorage modules. On Linux it substitutes Glibc for Darwin in a temporary copy of PageStore and uses `sha256sum` in the harness. The Apple harness uses CryptoKit. Expect 10 PASS lines.

- Import one synthetic document into a new, isolated catalog. Each real page record holds a test-only JSON attachment in its opaque archive, linking the notebook and page IDs to the private copy, SHA-256, source page ID, index and synthetic lines. Publish the entire directory after the last page succeeds. A failure on page two must leave no partial notebook.
- Move the original fixture out of reach. A fresh Swift process opens by notebook UUID and exports in catalog order to a separate directory. Compare both Poppler images at 72 dpi, including a 280 × 380 crop and a 90° crop displayed at 420 × 310. Only the second page has a line. Require identical pixels outside its mask and unchanged bytes for the original, the private copy and a separate notebook.
- Reject an aliased copy, same-geometry PDF substitution, reordered manifest, detached page ID and wrong rotation without new exports.

Use only a trusted disposable root on a serial worker with no concurrent file replacement. The digest detects accidental PDF changes. It does not authenticate the entire catalog. Synthetic archives are incompatible with PencilKit and must stay outside the writer. No real notebook is imported, migrated or modified. The next native check is to run both commands on macOS and compare Quartz output against the same independent pixel oracle.

### Transfer acceptance cases

- Accept 16,777,216 bytes, 100 pages and four 4096 × 4096 crops in separate fixtures. Reject one extra byte before codec inspection, a 101st page before enumerating pages in the test codec, and one additional 1 × 1 crop before publication. Reads request at most the remaining declared bytes plus one growth probe.
- Reject a truncated input before inspection and a malformed PDF with intact header and EOF during inspection. No rejected input should reach rendering.
- Cancel after import inspection, before drawing, after drawing and after export verification. Inject a partial write and a readable but incorrect export. Every refusal must preserve the original and the baseline private tree, including the absence of pending directories.
- Expect 26 PASS lines (25 transfer checks and one summary of 39 raster cases) including the rotated pixel comparison on Linux. The test codec and Swift checks cannot establish when Quartz parses, allocates or draws.

## Dormant raster contract

Only the synthetic harness calls `RasterPlan`. The existing vector export and Quartz inspection do not enforce it. The transfer area check uses codec-reported crops and cannot establish effective physical size.

1. A trusted adapter must supply the unrotated, resolved visible crop in raw page units, the page's points per unit (`UserUnit`) and clockwise rotation from the same immutable source. Use 1 only for confirmed absence of the unit. Reject ambiguous metadata or unknown codec normalization. Never apply units or rotation twice. Keep decoding and allocation outside this adapter's contract.
2. The caller supplies the final positive pixels per point including zoom and device scale. Plan the complete batch before requesting any bitmap. Multiply each edge by its unit, require 1–4096 effective points, then scale and round each projected edge up. Odd quarter turns swap edges. Provisional limits are 8192 pixels per edge, 16,777,216 pixels per page and 67,108,864 pixels per batch. Replan on any input change.
3. Allocate only the returned dimensions after independent checks on stride, bytes, outstanding buffers and decode cost. These checks and real allocator behavior are unverified. The harness counts simulated requests only. Eight cases pass and 31 fail, including a final one-pixel page over budget with zero requests for the entire batch.

**Quartz check on a development Mac.** Generate a synthetic 100 × 150 raw crop with unit 2 and rotation 90. Log the page dictionary, Quartz crop and transform before drawing. Confirm exactly one unit conversion and rotation produce 600 × 400 pixels at 2 pixels per point. Repeat at 32 pixels per point and require rejection before any bitmap context or draw call. Keep Files disconnected until those adapter and allocation checks exist and pass.

## Before connecting Exact

1. On a development Mac run the suite above and type-check the iPad adapter.

   ```sh
   xcrun --sdk iphonesimulator swiftc -typecheck -sdk "$(xcrun --sdk iphonesimulator --show-sdk-path)" -target arm64-apple-ios17.0-simulator PDF/Transfer.swift PDF/QuartzCodec.swift
   ```

2. Confirm on Apple hardware that page-count rejection precedes page traversal and aggregate rejection precedes any draw. The area limit does not measure embedded images, vector complexity or actual memory. Bound decompression, memory, rendering time and output during generation. Today output size is checked after rendering. Parser acceptance varies for damaged PDFs. Keep arbitrary Files input disabled pending resource and malformed-document testing.
3. For a future Exact import action, flush pending edits and capture the notebook ID and revision. Use the system picker, balance security-scoped access and coordinate the read with NSFileCoordinator off the main thread. Copy into private Application Support. Revalidate the revision before explicitly attaching the package in a notebook transaction. Add production attachment storage, validated reopen and recovery for abandoned packages first. Never open the provider URL for writing.
4. For export, capture stable page IDs and revision, convert page-local ink independently of viewport zoom and guard against stale completions. Share only the new export. Exercise picker cancellation, low disk, background interruption, retry, rotation and relaunch in Simulator and on iPad. Check Pencil alignment on all four crops and verify the original, existing notes and editable strokes survive.
