# Finite notebook paper

Open **Pages → Paper** in the primary writer. Choose Blank, Ruled, Grid or Dot for the current ordinary notebook page, or Cancel to leave it alone. The next page starts blank. PDF pages use their own background. Finish Lasso before changing paper.

One `PaperChoices` belongs to the active navigation owner. The writer validates the book, visit, page, revision and one-use opening on the current canvas before and inside its input fence. A stroke or departure retires the picker. A failed save leaves the previous style visible. The bridge accepts only the exact action receipt and reads the resulting state back from Swift.

Each change writes only `folio-paper-<page UUID>.v1` beside the notebook index, using the existing serial writer and an atomic replacement. The bytes identify the book and page. A missing record means blank. An unreadable or unknown record is preserved and writing remains available. No scan or migration is required. Paper is independent of the drawing's Undo history. This does not guarantee survival of an interrupted write or power loss.

The transparent, noninteractive view sits below the ordinary ink canvas. Its grid has 28-point spacing in page coordinates. It uses the measured canvas transform without resetting zoom, offset or page turns. Unsupported transforms produce no pattern. Folder metadata, PDF sources, page archives and committed thumbnail rendering are unchanged.

## Checks

- Run `bash Paper/Tests/check.sh` on Linux as a non-root user with Swift. Both optimization modes write disposable records and reopen them in another process. The test substitutes Glibc for Darwin in a temporary copy of PageStore.
- Run `bash Library/Tests/run.sh --paper` from a clean Linux checkout with the same pinned Exact, Chromium and tools as the Library entry checks. Repeat with `FOLIO_LIBRARY_SWIFT_MODE=-O` for an optimized writer. The checks use the primary Contract, TypeScript, writer and files. They capture the real Pages picker, all four patterns, transformed synthetic ink, a dark portrait reopen and a Lasso selection. The printed temporary directory contains the screenshots and checksums.
- Linux records the Swift pattern's Core Graphics drawing commands and composites them with synthetic marks in a browser canvas. UIKit, PencilKit, PDF display and touch events use platform doubles. This verifies the app route and geometry. Actual native drawing, contrast, gesture ordering, rotation and Pencil alignment still require iPad qualification.
