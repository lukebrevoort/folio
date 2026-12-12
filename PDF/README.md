# PDF transfer experiment

This directory is dormant. Only the test executable calls these APIs. No app target, notebook schema, migration or Files integration changes here.

## Contract

On a serial worker, give `PDFTransfer` a trusted private directory and `QuartzCodec()` on Apple platforms. Call `copyIn` with a coordinated read URL. A fresh UUID directory holds the unchanged PDF and a manifest mapping new page UUIDs to zero-based source indices, crop dimensions and clockwise rotations. Keep the returned handle for the session. Its in-memory byte snapshot detects a changed copy before export. There is no relaunch loader yet.

Call `export` with a full permutation of those IDs in notebook order, a nonempty unique subset and synthetic blue lines by ID. Selection order is ignored. Coordinates start at the displayed crop's top left in points. The export draws the selected page backgrounds and lines onto upright pages in a fresh package. This models one imported document. It makes no guarantees for forms, annotations, signatures, links, mixed notebooks or editable PencilKit ink.

Inputs and published PDFs are limited to 16 MiB and 100 pages. Each crop dimension must be 1–4096 points. Only quarter turns and up to 1,000 finite in-bounds lines per exported page are accepted. The worker reopens the output to check its page count, geometry and orientation. Content verification is a separate test. A final cancellation check precedes renaming the pending directory. Errors attempt cleanup of only that operation's scratch directory. Process termination may leave an unpublished pending directory.

## Reproduce with synthetic data

Use Swift 6, Python 3 with PyMuPDF 1.26.6 and Pillow, and Poppler's `pdftoppm`. Run from the repository root.

```sh
bash PDF/Tests/run.sh
```

Linux uses a test-only PyMuPDF codec. macOS uses Core Graphics. Both generate five pages, select four and compare Poppler renders of the output against source indices 3, 0, 2, 1 at 72 dpi. All four rotations have offset crops. The check expects blue ink at each planned position and identical pixels outside the ink masks. Investigate any Quartz font or raster differences before activation. Rejection tests compare the published tree, synthetic note sentinel and input bytes. The sentinel tests isolation only.

## Before connecting Exact

1. On a development Mac run the suite above and type-check the iPad adapter.

   ```sh
   xcrun --sdk iphonesimulator swiftc -typecheck -sdk "$(xcrun --sdk iphonesimulator --show-sdk-path)" -target arm64-apple-ios17.0-simulator PDF/Transfer.swift PDF/QuartzCodec.swift
   ```

2. Bound decompression, memory, rendering time and output during generation. Today output size is checked after rendering. Parser acceptance varies for damaged PDFs. Keep arbitrary Files input disabled pending resource and malformed-document testing.
3. For a future Exact import action, flush pending edits and capture the notebook ID and revision. Use the system picker, balance security-scoped access and coordinate the read with NSFileCoordinator off the main thread. Copy into private Application Support. Revalidate the revision before explicitly attaching the package in a notebook transaction. Add validated reopen and recovery for abandoned packages first. Never open the provider URL for writing.
4. For export, capture stable page IDs and revision, convert page-local ink independently of viewport zoom and guard against stale completions. Share only the new export. Exercise picker cancellation, low disk, background interruption, retry, rotation and relaunch in Simulator and on iPad. Check Pencil alignment on all four crops and verify the original, existing notes and editable strokes survive.
