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

## What runs when Pages is open

The writer now mounts the [admission component](Scheduling/ThumbnailScheduler.swift)
in the presentation. Each card registers its existing image slot once. The
Exact scroller reports its measured offset and client height on layout and
during scroll. The current writer checks the presentation and the order of
those measurements. Changing the grid withdraws its previous rows before the
replacement cards bind. Closing Pages withdraws every row.

When visible, the selected page draws first, followed by its nearest
neighbors in document order for ties. When the selection is offscreen,
visible pages draw from the top in document order. One raster can finish
after a scroll, close or visit change. It cannot publish into a retired
card. Other work waits until that draw exits and then uses the latest window.
Keep the row calculation in sync with the grid's 8 point top inset, 80 point
cards and 8 point gap.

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

### Large PDF

```sh
bash Thumbnails/Tests/scheduling.sh
bash Library/Tests/run.sh --schedule
FOLIO_LIBRARY_SWIFT_MODE=-O bash Library/Tests/run.sh --schedule
```

The app test imports a fresh 100-sheet PDF with unique landmarks and four
edited sheets. It times three alternating opens each for pages 2 and 99,
from tapping Pages to decoding the selected preview. It counts preceding
raster starts, including those outside the measured scrollport. Only the
ordering and correctness checks determine success. Linux times include the
test image transport and the Python renderer.

A separate launch holds the first raster while scrolling and while leaving
the chooser. It checks every visible source landmark and ink sample, the
same tile registrations across scroll, a neighbor tap, resizing to three
columns and unchanged source and archive hashes. The final cold open
switches to an ordinary notebook while the PDF is still rendering.
Another notebook checks that canceling Paper returns to the selected
row even after scrolling away. The test host relays
Swift image updates independently of input so held draws cannot block the
gesture that retires them.

## Integrated iPad check

On a disposable notebook, draw distinct marks near opposite corners of two
pages and leave a third blank. Check that tapping each preview opens the
corresponding editable page. Rotate, edit, reopen Pages and verify that an old
image never replaces the new one. File the notebook, relaunch and continue.
Check a cropped, rotated PDF with ink as well. Verify native thumbnail
clipping, touch routing, accessibility and alignment on the integrated build.
On a large PDF, open Pages near either end, scroll to the opposite end and
back, then rotate and tap a neighbor while images are still loading. Check
that the selected sheet is in view, visible cards fill and no old image
reappears after closing and switching notebooks.
