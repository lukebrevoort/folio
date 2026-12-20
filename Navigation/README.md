# Saved Library and fitted page turns

These sources target the single Folio entry. Delivery owns the mount and the
writer queue. The two files in `Viewport/` are unchanged from public Folio
`0fd70415ab3cc8c624e5d6279c29798f37594357`. The saved-only Library reuses that
revision's covers, layout and reading-position checks.

## Integration order

1. Stage `saved-library.contract` beside `app.contract` and the two Viewport
   and three Navigation Swift sources beside the existing writer. In
   `FolioInkModule` keep one `NotebookRoutes(owner:)` for the serialized
   writer. The owner supplies a fresh `committedLocation` only after capture,
   save and selection settle. A pending save, failed edit, active tool contact
   or lost visit yields nil. Rotate the session even on same-page reactivation.
2. In `Folio` replace the permanent `new-page` command with Library. Return via
   `routes.returnToLibrary(from:)` using the displayed page receipt. Show
   `SavedLibrary(shelf=shelf, disabled=locked, openNotebook=openNotebook)`
   only on confirmed Library state. Import `SavedLibrary, SavedShelf` from
   `"./saved-library.contract"`. Keep failure feedback visible on the current
   surface. The Library has no canvas. Its lock must use catalog readiness,
   not an active page. Leave the existing unsaved-ink recovery flow intact.
3. Forward the four string arguments through `app.ts` and `FolioInkModule.later`
   as `openNotebook(visit:folder:book:page:)`. An empty folder means root.
   Expose `SavedShelf.payload` from the current validated catalog, including
   the native visit and actual reading positions. Never construct page IDs from
   titles or page numbers. The published catalog fields are `visit`, `items`,
   `positions` and `recent`. Only an existing reachable saved page is eligible.
4. Implement `NotebookRouteOwner.apply` inside the existing input fence and
   queue. For a cover, match the live snapshot and folder, load the exact
   notebook and page, decode before committing, check `admitted()` immediately
   before publication, then update the active visit and position. For Library,
   settle and detach the old surface before acknowledging the new shelf. Use
   `.refused` only for a known non-write. An uncertain write or mismatched
   acknowledgment freezes navigation until authoritative recovery.
5. Forward a current single direct finger on the fitted page to `begin` and
   the same token to `release`. Bind `Contact.displayed` to the actual visit.
   Deliver `interrupt()` for every transient Pencil, extra finger, zoom, save,
   layout, detach or ownership conflict. Keep zoomed pan with the canvas. Do
   not enable physical admission without continuous contact and settlement.
   On the original writer, delegate page opens and appends to
   `OriginalPageTurns.apply`, passing the existing drawing decoder. On a
   catalog writer use its own live store and reservation, preserving page
   order and returning `.blank(id)` only for one verified empty revision-zero
   archive. Never open a catalog directory as an original notebook.
6. The Pages list calls `openPage(_:from:)` with the displayed receipt and
   closes only on `.selected`. Rebind to the confirmed page and fresh session.
   The base supplies IDs and titles only. Real thumbnails need a committed
   revision and an image from the owning renderer.

## Verification

Run `bash Navigation/Tests/run.sh` with Swift and `EXACT_ROOT=... CONTRACT_BIN=...
bash Navigation/Tests/import.sh` with the pinned compiler. The first command
uses synthetic positions and contact signals and the real original writer
in two processes per mode. The second checks an import and a bad-field
control without launching an app. Neither proves a mounted user journey.

The common preview must start at Folio's normal entry. Open Studio → Field
notes beside a same-title root decoy, resume its marked Page 2 and turn to
Page 1 and back. A refused or pending save must leave Page 2 selected with
no new page. Acknowledgment alone creates none. A fresh fitted forward swipe
creates one blank Page 3. A duplicate release and a zoomed drag add none.
Return through Library and cold reopen. Compare the displayed book, page,
editable source, blank and untouched neighbor to the saved IDs and bytes.
Record the common app SHA and live evidence. Verify direct-finger, Pencil and
palm behavior separately on the approved physical run.
