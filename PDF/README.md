# Offline PDF notebook foundation

This is an unmounted source and storage layer for one fixed, ordered PDF per new notebook. The existing app still opens its ordinary notebook. There is no picker, Library registration, renderer or native input change in this slice.

## Ownership

- Pass an existing private local directory dedicated to new PDF notebooks to `PDFImports(root:reader:)`. The Apple reader is `.quartz`. The picker owner must coordinate read access to the selected local file, serialize publication with Library changes, and keep the original untouched.
- `publish(from:)` takes one bounded snapshot. It builds an isolated notebook in a hidden sibling directory with a private copy, a versioned source manifest and ordinary empty Folio ink archives. It closes and reopens the staged writer, checks every blank, and checks cancellation before the single same-directory rename.
- Persist the returned `PDFReceipt` in the future Library entry. Only a receipt makes a package reachable. A failed call cleans up its own stage where possible. Termination can leave an unreferenced stage or completed package. Library journaling, orphan cleanup and power-loss durability remain separate work.
- `reopen(_:)` verifies the manifest and copy digests, source geometry, page ID set and order, and opens the selected page with the existing writer. Other ink records load on demand. Checksums detect changes relative to a trusted receipt. A missing page must never trigger blank initialization.
- Keep that single writer alive. Resolve the background by `background(for:)` using the page UUID. The source index is zero based. Draw the unrotated PDF crop with the recorded clockwise rotation exactly once. Ink and the viewport use top-left displayed paper points. Use `PDFPageTurns` for this fixed order. It refuses append requests. Ordinary notebooks keep their existing Continue and append behavior.

Only regular local sources up to 16 MiB and 100 pages are supported. The effective crop intersects the media box. Each side must be 1–4096 points. The sum of crop areas after rounding each edge up must stay within 67,108,864 square points. Box coordinates must be within ±1,000,000. Only default user units and quarter turns are admitted. Encrypted sources are unsupported. These are input and geometry budgets. Actual decode, memory and render costs need separate native qualification.

## Portable check

Run from the repo root with Swift 6, Python 3, PyMuPDF, Pillow, Poppler and, on Linux, pypdf.

```sh
bash PDF/Tests/run.sh
```

The script uses disposable directories and both Swift optimization modes. It runs real Folio storage, selection, swipe and viewport code. On Linux a test-only reader extracts page boxes and computes SHA-256. Poppler independently checks the two displayed crops and mark positions. Only the disposable harness writes opaque coordinate tokens as test edits. They must never be decoded or shipped as PencilKit drawings.

## Later primary-app and iPad acceptance

1. Mark an ordinary notebook. Cancel Files selection and confirm Library, Continue, selection and saved bytes stay unchanged. Continue and swipe forward at fit to create exactly one ordinary blank.
2. Select the same two-page fixture through Files. Confirm the private copy, then make the provider original unavailable. Verify both offset crops, including the second page rotated clockwise by 90°.
3. Use Pencil to mark different corners. Zoom, pan and rotate the iPad. Confirm the background and editable strokes stay registered. Turn between the sheets. Swiping forward on the final sheet must leave two pages.
4. Fully quit. Reopen from Library without the original, confirm the saved page and both marks, edit one mark, then quit and reopen again. Verify the other page and source bytes are unchanged.
