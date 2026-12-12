# Pages in the writer

The native module now accepts a scoped open request. The coordinator owns the writer mount. On integration base 1bb61ac7 apply `git apply tests/writer-pages/mount.patch` to connect the existing Pages button, typed source and three staging paths. Fold the hook into any concurrent mount changes and retire the patch and scratch-copy step once integrated. The current single notebook uses the display key `legacy`. Session, source, target and revision are checked in Swift. Local selection has no side effects. Tiles use numbered paper illustrations without ink previews.

With the pinned Exact checkout in EXACT_ROOT run these from the repository root.

- `bash tests/writer-pages/mounted.sh` applies the hook only in scratch, compiles Folio, checks the bridge, and runs the real root in Exact's portable runner with synthetic iOS answers.
- `bash tests/writer-pages/navigation.sh` exercises real notebook and page storage with synthetic bytes. Removing the second requireCurrent call in a disposable copy must fail the mid-load revision test.
- `bash tests/writer-pages/run.sh` and `bash tests/pages-organizer/run.sh portable` exercise the components.

Before enabling on iPad, run the mounted Simulator smoke and ink tests. Check the overlay blocks Pencil and finger input to the canvas, closing preserves unsaved work and selection resets, and a failed save refuses navigation until retry. Validate the visible ink and active page after relaunch.

For #29 pass the actual catalog order and inLibrary flag. Invalidate the token across Library transitions, reject opens in Library in Swift and use the durable checked page read. Test Library round trips and missing or corrupt targets before enabling together.

Keep batch actions unavailable until independent host tests verify session and membership again at commit. Require atomic import with rollback on interrupted writes, ordered export of saved pages only with cancellation cleanup, and explicit count confirmation plus recoverable Trash and Undo restoring order and active page across relaunch. Exercise stale IDs, failed writes and cancellation for each operation.
