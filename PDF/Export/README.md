# Export a saved PDF notebook

`PDFExport` includes every imported sheet by default. Swift callers can pass
`pageIDs` to `PDFExport.Request` for a subset in notebook order. Empty lists,
duplicates, unknown IDs and out-of-order lists are refused. The active page
still authenticates the request and need not be selected. Each captured
sheet retains its original PDF page index for background rendering. The
current app entry point continues to request the whole book.
The coordinator uses the open writer. It neither opens a second writer nor saves,
switches pages or rewrites editable drawing archives. A request is single-use,
including a cancellation before delivery or a refusal while busy.

The Swift bridge helper `PDFExport.Request(packet:ticket:owner:)` accepts
the original eight string fields, optionally adding a ninth `pageIDs`
field containing comma-separated UUIDs without spaces. Only omission means
the whole book. Supply the issued ticket and its `NotebookRoutes.Page` as
owner. The helper checks the packet against that grant and capture checks
the full granted order again. The caller still consumes the ticket, checks
the live canvas and returns the exact accepted fields in the receipt.

During capture it checks the package, active page, paper visit, saved revision,
edit identities, page order, owned PDF and committed records. The caller must also
confirm the live input is settled. A captured job keeps its own bytes across later
edits or navigation. A cancelled job cannot present a stale result. A private
temporary directory holds the staged copy until the picker completes or cancels.
The import limits still apply. Encoded page records combined and the completed
copy each have a 64 MiB acceptance limit.

The iOS implementation draws the original PDF page into the cropped, rotated
paper coordinate space. It composites only the PencilKit layer as an image, up
to 2× and 4096 pixels on the longest side. Files receives a copy request.
The ordinary notebook has no PDF export route.

## Reproduce on Linux

Run `bash PDF/Export/Tests/run.sh` from a clean checkout. Use Swift 6.2 in
Swift 5 mode, Python 3.10+ with pypdf, PyMuPDF, Pillow and ReportLab, plus
Poppler's `pdftoppm` and `pdftotext`. All files are disposable and synthetic.

Both optimization modes run the real Library, page storage, viewport, capture
and staging logic. The test uses point data, a Python PDF compositor and a local
copy callback in place of PencilKit, Quartz and Files. Poppler checks the arrow,
untouched neighbor and fit versus zoom/pan. PyMuPDF searches for source text.
The subset fixture checks a marked rotated sheet, two nonadjacent sheets
excluding the active page, and the last two sheets of a three-page document.
The oracle must reject an erased arrow, a changed neighbor and image-only text.
The suite also parses conditional Apple source. SDK type checking and rendering
on Apple remain open.

## Primary app

Open an imported document in Folio, tap its page number, then **Export PDF**.
Files offers a copy of the whole annotated document. The original PDF and
editable page archives remain in the notebook. Ordinary notebooks have no
Export PDF command. Finish a stroke, leave selection or turn mode, and let
pending changes save before exporting.

The writer gives the mounted view a single-use ticket for its saved page,
visit, edit and canvas. It confirms that the visible drawing still matches the
saved page before suspending input. The same writer queue stays reserved
through snapshot, rendering and Files. Retiring the view before presentation
cancels the job. Once presented, only the picker can confirm a copy or cancel.
The Exact bridge checks the returned request and outcome, without receiving a
file path or PDF data.

Run `bash Library/Tests/run.sh --export` on Linux with the pinned Exact checkout,
Bun, Chromium and the dependencies above. Set `FOLIO_LIBRARY_SWIFT_MODE=-O`
for the optimized writer. This uses the primary app entry and two synthetic
PDFs with the same displayed title, different text and different marks in
separate folders. It restarts the writer, opens Continue, exports at 2×,
challenges stale input, cancellation and save failures, and reopens after
another edit. It checks the local copy independently with Poppler and PyMuPDF.
Each run prints the disposable directory holding its frames and checksums.

The Linux host substitutes for the native canvas, PDF renderer and Files.
It uses rectangular marks and a local copy destination. On iPad, separately
check the Files picker, dismissal, provider refusal and a real PencilKit mark
on the rotated second sheet. Inspect the saved copy in a separate viewer at
fit and zoom, then reopen and edit the original. The copy must stay unchanged.
