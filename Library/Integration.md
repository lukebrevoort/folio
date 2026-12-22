# Library filing handoff

The six-file presentation draft remains separate. This follow-up prepares
the editor, transport, owner checks and primary-app tests. Nothing registers
the new operation. Today the main Library remains flat, and the current
writer refuses requests carrying a folder.

## Owner changes required after coordination

1. **Stage the sources.** Include `Library/NotebookOrganization.swift` and
   `Library/FilingVisit.swift` beside the navigation sources in the Linux
   and app staging lists. Include `Library/fileNotebook.ts` at its relative
   path beside the existing TypeScript bridge. Register the existing
   `PDFLibrary` as a `FilingCatalog` in the PDF-capable composition target
   (the isolated test currently supplies this conformance). Create one
   `FilingVisit.Binding(books)` at catalog construction. It derives storage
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

Run `bash Library/Tests/run.sh --filing` from a clean Linux checkout. The
current expected result is exit 2 after verifying the missing control and
the supplemental cases. The primary Linux app imports two copies, marks
both second pages differently and closes. A separate Swift check on the
same disposable store exercises one direct filing call with the actual
navigation and catalog. It refuses an unpublished visit. Additional moves
exercise the model alone. The raw cold app and projected shelf run in
separate fresh processes. No command or receipt is rewritten.

After integration require exit 0 through the live path. It must cancel,
rename, move between two folders and root, reject collisions and stale
replays, and restart. Both same-title second pages must open with their
own marks and become the proper Continue target. Run the existing
navigation and PDF regression checks and recheck held input across
refusal and visit replacement. All tests use temporary synthetic notes.
No native or touch-device result is implied.
