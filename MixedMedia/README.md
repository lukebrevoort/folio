# Synthetic page overlay

Run from the repository root with Swift and Bash.

```sh
bash MixedMedia/check.sh -Onone
bash MixedMedia/check.sh -O
```

Both commands must exit zero with four PASS lines. The harness creates a temporary directory and runs two processes. Linux builds a temporary copy of PageStore with Glibc in place of Darwin.

- Seed a real scratch PageStore record with the 256 byte values in order. Restore a text item and a rectangle together. One undo clears both. Restore again and save only the overlay to a separate JSON fixture.
- Reopen in a new process. Compare the page, ordered IDs, contents and frames against fixed expectations. Remove either item and undo. Restore over a partial overlay and undo to that exact partial state. Undo is one level deep and resets on reopen.
- Reject foreign pages and items, repeated IDs, nonpositive dimensions and out-of-bounds frames on restore and decode. Failed and unchanged operations preserve the undo slot. A frame may touch the right and bottom edges.
- Compare the loaded ink with all 256 original bytes and use cmp on the entire .folio-page file against its pre-overlay copy. To check the detector in a disposable checkout, insert `printf x >> ink/*.folio-page` immediately before the cmp line in check.sh. The command must fail before the final PASS.

PageOverlay has no storage or ink dependency. The caller provides the page UUID and size. The JSON is a test fixture with no live reader or migration. Before integration, verify PencilKit editability and page transforms on iPad, coordinate undo and interrupted saves with the sole writer, and prove old notebook upgrades and rollback preserve existing archives on disposable copies.
