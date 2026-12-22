# Saved page previews

Open **Pages** in a notebook to see its saved ink. A PDF page also shows its
imported background. The existing button owns the page label, selection mark,
focus and tap. An unavailable image leaves navigation intact.

The writer lends the preview a read-only view of the active notebook. A
presentation lasts for one notebook, visit, active page, saved revision and
paper size. A tile can request only a page in that presentation's page order.
The renderer reads the target page's committed revision and bytes, checks both
again after drawing, and checks any resident writer snapshot before display.
Changing the writer, editing or reusing a tile retires the old image. The app
stores no thumbnails and opens no additional writer.

## Reproduce on Linux

Use the [Library test setup](../Library/README.md) with the clean pinned Exact
checkout, Swift 6.2.3, Bun 1.4.2, Node 24, Chromium, pypdf and PyMuPDF.

```sh
bash Thumbnails/Tests/run.sh
bash Library/Tests/run.sh --thumbnails
FOLIO_LIBRARY_SWIFT_MODE=-O bash Library/Tests/run.sh --thumbnails
```

The first command holds a draw across a later save. The next two build the
primary Folio entry and exercise ordinary pages, filing into a folder, child
open, Continue, cold reopen and a rotated PDF. The printed disposable directory
contains screenshots, revision and checksums. The test checks the composited
page cards for blue high left, red low right and blank, then clicks the image
area to verify the selected archive. It also sends obsolete props directly to
the Swift factory. One intentional edit on the last PDF page must refresh that
tile while leaving the other archives, PDF and source receipt byte-identical.

The Linux test host supplies a window, picker, synthetic editable marks and
image backing. It rasterizes the saved mark rectangles and PDF bytes through
PyMuPDF. Production uses PencilKit and Core Graphics in the iOS module. Neither
the synthetic ink nor the browser bridge ships. The non-PDF Linux navigation
harness exercises the generic icon fallback.

## Integrated iPad check

On a disposable notebook, draw distinct marks near opposite corners of two
pages and leave a third blank. Check that tapping each preview opens the
corresponding editable page. Rotate, edit, reopen Pages and verify that an old
image never replaces the new one. File the notebook, relaunch and continue.
Check a cropped, rotated PDF with ink as well. Verify native thumbnail
clipping, touch routing, accessibility and alignment on the integrated build.
