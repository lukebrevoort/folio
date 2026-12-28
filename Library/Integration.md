# Library filing contract

The primary app exposes Edit only when the current writer can file a
reachable notebook. It retains the flat catalog as the authority for
open, Continue, page order and ink. The rules below apply to both
the mounted writer and future staging changes.

## Owner requirements

1. **Stage the sources.** Include `Library/NotebookOrganization.swift` and
   `Library/FilingVisit.swift` beside the navigation sources in the Linux
   and app staging lists. Include `Library/fileNotebook.ts` at its relative
   path beside the existing TypeScript bridge. Register the existing
   `PDFLibrary` as a `FilingCatalog` in the PDF-capable composition target
   and create one `FilingVisit.Binding(books)` during navigation setup.
   It derives storage
   exclusively from `books.ordinary.writer.paperDirectory` and retains the
   same catalog. Never pass the active PDF or an arbitrary directory.
2. **Bind a visit.** In `WriterNavigation`, retain an optional `FilingVisit`
   alongside the current Library shelf and its exact source page. On a
   settled return or recovery entry construct it with the binding, existing
   navigation owner, original source and fresh visit. Publish its shelf only
   after reading succeeds. A bad layout keeps the original flat catalog
   readable with an explicit warning and filing disabled. Never reset it.
   Expose a filing capability only while that visit is live, settled,
   outside recovery, and its source and catalog match.
3. **Serialize one edit.** In `FolioInkModule` route `fileNotebook` separately
   from ink and navigation. Require a matching module session, the original
   notebook, the same navigation object, a detached canvas, idle input,
   no save, picker, pending ink, Lasso or page transition and the displayed
   visit. Capture the request and owner before enqueue. Fence input, then
   check the same conditions at dispatch and in the final admission closure.
   Call `held.filing(request, admitted: ...)` under the writer lock and
   install its returned visit and shelf in one main-actor turn. The owner
   retains the original source page. Do not suspend between the sidecar
   write and publication. Notify writing state, acknowledge and release
   input. A refused edit leaves the current display intact. On uncertain
   I/O, lock editing until the owner rereads the disk and rotates the visit.
   Do not replay. The existing idle-Library veto is named `canImport`.
   Share that exact predicate with filing if the owner factors it out.
4. **Preserve the root route.** Keep the existing root-only open guard and
   every stale visit, book, page, origin and history check. A current folder
   requires a separately authorized folder admission in the same route
   queue. At admission and at final commit require the matching held
   projection, exact folder, source, settled owner and `permitsOpen`.
   Revalidate inside the catalog's final `admitted` closure after loading.
   The projected folder must still own the selected book, and the raw
   catalog must independently advertise that book UUID and saved page.
   Retain the original folder on the request through confirmation. Never
   retry as root. Root Continue can select the filed recent book only
   under the existing `SavedShelf.allows` exception and the same dual check.
5. **Mount only with authority.** In `app.ts` register the new source.
   In `app.contract` forward the actual capability and filing callback
   to `SavedLibrary`. Capture the visit at editor entry and check the visit,
   Library state, capability and existing lock before sending the operation
   that refreshes writing. In `saved-library.contract` show one 44-point
   edit button per reachable notebook only when enabled, with accessible
   name “Edit [title]” and test ID `library-edit-[UUID]`. Replace the list
   with `NotebookFilingEditor` keyed by visit and book. Focus
   `library-edit-title`. Cancel restores focus to the same control. A
   refusal keeps the draft visible with its error. On a fresh acknowledged
   shelf, restore focus to the remaining item or heading. Never retarget
   an old form on a new visit.

## Wire identity

The request contains exactly eight strings. `op` is `fileNotebook`. The
other seven ordered arguments are `visit, book, page, folder, title,
destination, value`. Folder is the exact source UUID or empty for root.
The page is that notebook's reachable saved page. Destination and value
are `root` with an empty value, `folder` with a folder UUID, or `new` with
a name. A display title never selects the book. Success returns
`{ok:true, error:"", receipt:request, nextVisit:updated.shelf.visit}` with
a new UUID string. Return the submitted strings in the receipt, not file
paths. Only an authoritative shelf refresh can change the display.

## Acceptance

Run the [Linux checks](README.md#linux-checks) on temporary notes. In
the primary entry, cancel a held Save, reject an invalid name without
losing the draft, file two PDFs with the same title in different folders
and move the ordinary notebook between those folders and back to root.
Restart the writer and open both second pages using the actual child
controls and Continue. Check the marks, book and page IDs, source copies
and archives. The second store must stay unchanged.

On the second store exercise owner loss, picker collision, stale requests,
a folder change during PDF loading and an unreadable layout. The latter
must preserve the damaged bytes and still allow original root access.
Run the existing navigation and PDF regressions as well. These checks
cannot qualify native Files, touch, keyboard or PencilKit rendering.

## Recoverable Library Trash

The original notebook is the permanent recovery destination when another
book is missing. It cannot be trashed. For other notebooks, open another
book before moving the current one to Trash. Confirm the move, or cancel to leave the shelf unchanged. Empty folders
are eligible only when no placement still references them, including a book
awaiting restoration. Restore from the root Library to the original folder.
There is no purge or recursive delete.

The five-field filing request carries the displayed visit, item UUID in the
existing folder slot, title and typed action. A rename, lost writer admission
or stale generation invalidates the request. Trashed items reserve their names
within their original parent and kind for filing edits. They have no openable
page or position in the projected shelf. The backing catalog and ink remain
unchanged. The layout stores the UUID set in version 2 while Trash is nonempty
and returns to version 1 when the last item is restored. Previous readers
treat version 2 as unavailable metadata and can show the underlying notebooks
under their original names. Trash is recoverable organization, not erasure.

Run `bash Library/Tests/run.sh --trash` for the mounted synthetic lifecycle
and `bash Library/Tests/run.sh --filing` for the owner and metadata controls.
