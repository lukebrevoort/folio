# Finite notebook paper

This component has no app mount yet. It uses the existing serial writer, page IDs and paper session. No second store or notebook index is opened. The only new file on a change is a small atomic record beside the index, named `folio-paper-<page UUID>.v1`. Its exact bytes include the book and page IDs. Missing means blank. Unknown records at this path are refused and preserved. Other filenames are ignored, with no scan, rename or migration. A copied whole notebook carries its paper with it. The existing single writer lock and ordered main actor queue are required.

## Writer integration

- Stage both Swift sources with the writer. Keep one `NotebookPaper(navigation)` alongside the active navigation owner. Skip fixed PDF and Library surfaces entirely.
- After a settled mount, use `try paper.displayed()`. Cache the selection for drawing, including during a stroke. Clear it on replacement, detach or failed read. Surface the read error and keep writing available.
- Present Blank, Ruled, Grid and Dot from Exact. Validate the command's book, source page, visit and revision under the same input fence as the other controls. Capture `try paper.begin()` once per opening. Match the callback to that opening, call `paper.cancel(selection)` on dismissal, or `try paper.apply(style, to: selection)` on confirmation. Refresh only after success. On failure report it and allow a fresh opening. Cancellation precedes the synchronous atomic write. No interruption or power-loss guarantee is implied.
- Put a transparent, noninteractive clipped drawing surface below the transparent ink canvas and lasso preview. Call `selection.pattern(book: book, visit: visit, viewport: viewport)?.draw(in: context, dark: dark)` using the live mounted IDs and measured page transform. Redraw on resize, pan, zoom, theme and template changes. Never reset the viewport or change page turns. Geometry outside 8192 points per axis or above 64× is refused. Spacing is 28 paper points. The 112 × 140 fixture yields 0, 4, 7 and 12 marks respectively.

## Portable check

Run `bash Paper/Tests/check.sh` as a non-root user with Swift. Linux substitutes Glibc for Darwin in a temporary copy of PageStore. Both optimization modes write synthetic bytes then reopen in a separate process. Permission denial is skipped under root. These checks exercise production storage, navigation and geometry. Core Graphics compilation, theme contrast, PencilKit compositing, Exact controls and actual iPad gestures remain native gates.
