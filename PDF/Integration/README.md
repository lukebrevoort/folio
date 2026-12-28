# Annotate a PDF in Folio

Open Library from the writer and choose **Import PDF**. The single-selection Files picker requests a local copy. A cancellation leaves the existing shelf and Continue target in place. A refusal explains the file limits near the action. The original notebook remains available.

## Ownership and failure boundaries

- For standalone imports, only the Library visit goes to `FolioInkModule` on the import request. The picker holds the originating Exact session view and window, ignores late callbacks and accepts one file. No provider URL is kept. The display title comes from the file name. Repeated titles get a suffix and each import gets a separate UUID.
- `PDFLibrary` holds the ordinary writer lock. It publishes a [fixed-page package](../README.md), reopens it, checks the active drawing and prepares the PDFKit page transforms before replacing the small Library index atomically. Only registered packages are discoverable. A failed registration can clean up its own unlisted package. Termination before registration may leave unreferenced bytes. There is no directory scan, migration or orphan collector.
- The active writer's existing page index determines Continue. The Library stores the last confirmed page of each inactive PDF. If the active copy is unavailable at launch, Library offers explicit recovery without writing another selection. A stale or unavailable target must not open a substitute page.
- `PDFPaper` draws a [registered background](../Rendering/README.md) below the same transparent PencilKit canvas. The canvas owns scrolling and zoom. A new touch must start over the displayed paper. Save, edit history and page turns use the ordinary writer. Standalone PDF books have fixed pages. Writable notebooks can append blank pages, including after an inserted PDF sheet.

## Insert into an existing notebook

Open a notebook created in Library. Save the current page, then choose **Pages → Insert PDF**. Check the notebook name and choose **After this page** or **At end**. The first option inserts the complete source run immediately after the current page. Both keep that page active. To use a different destination, open it first. The original recovery notebook and fixed PDF books cannot accept insertions. Restore any pending deleted pages before starting.

Each inserted sheet keeps its original index, crop and rotation over immutable source bytes. Its editable drawing has a separate UUID and archive. Moving or restoring pages preserves these associations. Duplicating a sheet copies its overlay independently. The source replaces the paper pattern on those pages. Full and selected visual copies use current notebook order and original PDF geometry. Interactive links and forms are unsupported in copies. The source file itself is unchanged.

Insertion records a version 4 Library intent before staging the source and empty overlays. The writer index commits the order before catalog publication. A cold open reconciles by generation and order, refusing an ambiguous snapshot. An interrupted attempt can leave unlisted private files and reserved IDs. Older readers reject this catalog. There is no automatic downgrade. The limit is 100 total pages at insertion, 16 MiB per PDF and 64 MiB of source assets per mixed notebook. Export has a separate byte budget shared with ink.

## Reproduce on Linux

Use the [foundation tools](../README.md), Bun 1.4.2, Rust 1.100.1, the clean Exact checkout pinned by `scripts/check-exact.sh`, and an empty temporary directory for the painter build. Run from a clean Folio checkout. Set `EXACT_ROOT` to the checkout, and `CONTRACT` if the pinned compiler is outside its default debug target.

```sh
bash scripts/check-exact.sh
bash PDF/Tests/run.sh
bash PDF/Rendering/Tests/run.sh
bash PDF/Library/Tests/run.sh
bash Pages/Tests/transaction.sh
bash Library/Tests/run.sh --mixed
bash PDF/Integration/Tests/run.sh
CARGO_TARGET_DIR="$(mktemp -d)" bash PDF/Integration/Tests/entry.sh
```

The module suite runs in both Swift modes. The final command builds the actual `app.contract`, boots that plan in the Exact Linux runner with the iOS platform value, dispatches Exact presses, and sends queries through `app.ts` to the Swift module. It reports a disposable output directory containing the checkout identity, plan, PNGs and screenshot checksums. Exact's CPU painter draws the shared UI at 1032×1376, 1376×1032 and 375×812. This route never opens a toolbar popover. Closed popovers are excluded from its scene. Local notebook IDs and cover colors vary by run.

The writer tests supply synthetic Files responses, metadata, UIKit view and input types, a draw result without pixels, and test drawing records. They compile the production PDF surface layout and movement logic using those interfaces. The two finger policies are selected in disposable Swift copies. Checks include a redraw failure during Swipe, moves into a margin, valid edits and paste at the edge, and a replaced session before registration. The app test compares the actual Exact selection bounds with both fitted sheets and a rotated viewport. The fixture uses two offset crops, a rotated second page and distinct synthetic edits. Linux checks the saved bytes, page identities and controls. The writer area in these captures has no UIKit pixels. Linux parsing of conditional Swift does not type-check the Apple SDK. No generated notes, plans, images or other evidence belong in source control.

## Required Apple acceptance

Use the same primary app and a disposable notebook after the integrated build is authorized.

1. Mark a blank notebook. Cancel Files, then refuse an unsupported import. Check Continue and saved bytes. Resume it and verify exactly one ordinary blank after a fitted final swipe.
2. Import the two-page lecture fixture. Mark opposite corners near the red and blue targets on the correct crops. Check the 90° page, margins, fitted turns, zoomed pan and rotation with the Pages tray open and closed. A forward swipe on the last PDF page must keep two pages.
3. Draw a dark mark on white PDF paper, switch system appearance and mark again. Both marks must remain legible and independently editable across reopen. Confirm the ordinary notebook retains its normal appearance.
4. Make the provider original unavailable. Fully quit, resume Page 2, edit and undo or redo with PencilKit, then quit again. Recheck both sheets, registration after zoom and rotation, correct saved page and unchanged neighboring archive and owned PDF. Repeat the import with the same title and verify separate books.
5. Check cancellation and sheet dismissal, a failed copy, explicit recovery, contact transitions and performance on real Apple hardware. No Apple behavior follows from the Linux checks.
