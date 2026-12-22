# Export a saved PDF notebook

`PDFExport` prepares one annotated copy of every imported sheet in source order.
The coordinator uses the open writer. It neither opens a second writer nor saves,
switches pages or rewrites editable drawing archives. A request is single-use,
including a cancellation before delivery or a refusal while busy.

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
The oracle must reject an erased arrow, a changed neighbor and image-only text.
The suite also parses conditional Apple source. SDK type checking and rendering
on Apple remain open.

## Primary app handoff

This directory is unmounted. The shared writer owner can wire it in this order.

1. Include the three production Swift files from this directory in
   `scripts/run-ios.sh`. Expose `document?.book` read-only from `PDFLibrary`.
2. Add one **Export PDF** command for an open imported notebook in the primary
   Exact app. Forward only the operation and expected writer identities.
3. Own one coordinator in `FolioInkModule`. Serialize admission on its existing
   queue. Require the bound writer and canvas, current package/page/visit, a
   confirmed revision and settled input. Refuse during recovery, routing, a live
   gesture, unsaved ink or a pending or failed save. Recheck these conditions in
   the synchronous `admitted` closure. Keep the writer serialized through capture.
4. Await `sendToFiles(_:from:in:admitted:)` with that request and Exact context.
   Cancel a retired job before presentation. After presentation, Files owns the
   decision. Report success only on `true`. A picker cancellation returns `false`.
   No destination URL crosses the bridge.

In the integrated app confirm native cancel and refusal leave no copy. Export a
two-page offset/rotated lecture after removing the provider original. Check
selectable text, page order, unmarked neighbor and the Page 2 arrow in a separate
viewer at fit and after zoom/pan. Reopen the notebook, edit those strokes, switch
appearance and export again. Check both copies and the ordinary notebook.
