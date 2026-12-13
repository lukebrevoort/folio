# Pages in the writer

The native module now accepts a scoped open request. The coordinator owns the writer mount. On the Pages branch based on 6720a8a9 apply `git apply tests/writer-pages/mount.patch` to connect the existing Pages button, typed source and three staging paths. Fold the hook into any concurrent mount changes and retire the patch and scratch-copy step once integrated. The current single notebook uses the display key `legacy`. Session, source, target and revision are checked in Swift. Local selection has no side effects. Tiles use numbered paper illustrations without ink previews.

With the pinned Exact checkout in EXACT_ROOT run these from the repository root.

- `bash tests/writer-pages/run.sh decode` generates a real Swift notebook state, passes it through app.ts and decodes it and both offline answers with pinned Exact against the unpatched production root. Each answer with an extra field must fail. On ddf78cd the online answer failed because pageRevision was undeclared.
- `bash tests/writer-pages/mounted.sh` applies the hook only in scratch, compiles Folio, checks the bridge, and runs the real root in Exact's portable runner with synthetic iOS answers.
- `bash tests/writer-pages/navigation.sh` exercises real notebook and page storage with synthetic bytes. Removing the second requireCurrent call in a disposable copy must fail the mid-load revision test.
- `bash tests/writer-pages/run.sh` and `bash tests/pages-organizer/run.sh portable` exercise the components.

### Refused page jumps

The scratch mount owns the pending jump. Keep the original grid visible and inert during a jump. On refusal show the error inside Pages and allow another tap if the displayed scope is still current. Retire old tile presses without replacing the grid or scroll container. If a save failed, keep switching blocked and direct the user back to Retry save. A successful reply dismisses the sheet only after the refreshed writer reports the selected page, unchanged session and order, and exactly one revision advance. A change to the session or catalog requires reopening Pages.

To exercise just the portable mounted tests on an already prepared Linux checkout, run from the repository root with the pinned Exact checkout in `EXACT_ROOT`.

```sh
set -eu
fixture=$(mktemp -d)
cp -R app.contract app.ts app.json toolbar.contract pages-organizer.contract writer-pages.contract modules scripts organizer Viewport "$fixture/"
(cd "$fixture" && git apply - < "$OLDPWD/tests/writer-pages/mount.patch")
bash tests/writer-pages/run.sh mounted "$fixture"
```

The tests hold and replay Exact request tickets, simulate refusals and an unavailable source, and deliver the writer refresh on either side of the reply. They use synthetic data. They do not enable the app mount or exercise native storage, touch, or relaunch.

Before enabling on iPad, run the mounted Simulator smoke and ink tests. Check the overlay blocks Pencil and finger input to the canvas, closing preserves unsaved work and selection resets, and a failed save refuses navigation until retry. Validate the visible ink and active page after relaunch.

For #29 pass the actual catalog order and inLibrary flag. Invalidate the token across Library transitions, reject opens in Library in Swift and retain one copy of the identical openDurable helper from #29. The compatibility probe is compile-only and depends on the pinned #29 commit being locally available. Test Library round trips and missing or corrupt targets before enabling together.

Keep batch actions unavailable until independent host tests verify session and membership again at commit. Require atomic import with rollback on interrupted writes, ordered export of saved pages only with cancellation cleanup, and explicit count confirmation plus recoverable Trash and Undo restoring order and active page across relaunch. Exercise stale IDs, failed writes and cancellation for each operation.

When combining with #39 at 3d9dd81, retain the paper session renewal and both selectionGeneration and pageRevision updates after the index write. The app.contract and app.ts changes combine cleanly. In Viewport/Writer/Tests/check.rs append `s("session"), Number(5.),` immediately after canRedo in the synthetic writingState record. Run tests/viewport/run.sh and the Pages checks on the combined tree. If mounting permanently, include both Pages Contract files in the viewport test staging copy as well.
