# PDF underlay and primary-app handoff

This child of [the fixed-page foundation](../README.md) adds a PDFKit reader for the background and a portable layout model. The [primary app](../Integration/README.md) attaches it to the ordinary writer and registers the imported notebook in Library.

## What the renderer owns

Create `PDFKitRenderer` once for the `PDFNotebook` returned by `PDFImports.reopen`. It opens the verified, owned bytes in memory. For each new canvas call `underlay.bind(book:pageID:visit:)` with the displayed package UUID, page UUID and current paper session. Keep the returned binding with that canvas. Never create a binding from a delayed paint callback.

1. Use `binding.page.geometry.paperSize` as the document size in top-left drawing points. Update the same `PaperViewport` from the actual canvas zoom and content offset, including centered margins. Give its frame to both ink and background. The drawing itself stays in paper points.
2. Sample the live canvas synchronously and place the current binding with `underlay.place(_:in:)` on the main actor. Redraw on layout, zoom or scroll. A delayed callback carries the captured `Placement`. Never submit a saved viewport as a new layout. A new placement retires the preceding layout, even if the bounds later return to the same size. Call `underlay.detach(_:)` when replacing the canvas or leaving the writer.
3. Sample the current page, zoom, bounds and offset again just before drawing. Pass that live viewport to `draw(_:live:in:)`. A stale placement cannot authorize its own coordinates. Draw into a surface-local top-left context below the clear canvas. PDFKit resolves the zero-based page using [PDFPage.pageRef](https://developer.apple.com/documentation/pdfkit/pdfpage/pageref). Quartz [applies the PDF rotation](https://developer.apple.com/documentation/coregraphics/cgpdfpage/getdrawingtransform(_:rect:rotate:preserveaspectratio:)) with zero additional rotation. Fit the complete crop and clip the visible area. The renderer checks all four transformed corners against the ink projection before drawing.
4. The host must hide a superseded surface immediately and reject delayed completions. On a layout mismatch, request a new placement from the live canvas without clearing a newer valid surface. On a current draw error, keep input closed and show a recoverable failure. Only an attached, visible matching background and decoded canvas may count as ready. A successful draw call alone does not establish visibility.

This draws static source page content. No PDF view, extra gesture recognizer, annotation flattening or full-document bitmap cache is required. Decoding and drawing costs still need measurement on Apple hardware.

## Verification

Run `bash PDF/Rendering/Tests/run.sh` with the [foundation prerequisites](../README.md). The Linux suite uses the same synthetic two-page source after its original path disappears. Poppler independently locates the red and blue marks. The test checks 30 placements across phone and tablet sizes, target decode refusal and fresh selection, clipping, canvas replacement, reissued pre-rotation bounds, visit reversal and byte preservation. The separate foundation suite covers final-sheet swipe refusal and ordinary append. It exercises the portable model. Only an Apple build can type-check and run the conditional PDFKit pixel probes.

For later acceptance, use the single primary app. Cancel Files and compare Library, Continue and ordinary page bytes. Check ordinary Continue and append. Import the fixture, mark opposite corners in PencilKit, zoom, rotate and pan back to each corner. Check the last sheet stays final. Remove the original, fully quit, reopen through Continue, edit one mark and cold reopen again. Confirm the selected UUID, both visible editable marks, unchanged neighbor and identical source bytes. A second import with the same title must keep distinct identities.
