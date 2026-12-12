# Library navigation preview

With the repository's pinned Exact checkout in EXACT_ROOT, Bun 1.4.2, Rust
1.100.1, Python 3 and Swift 6.2.4, run from the root

```sh
set -o pipefail
bash tests/library-find/run.sh | tee /tmp/find.log
python3 tests/library-find/preview.py </tmp/find.log | diff - tests/library-find/preview.svg
swift test --package-path FolioLibrary -Xswiftc -warnings-as-errors
```

![Compact Library layout study](preview.svg)

The drawing uses the Kernel's 320-point frames. Typeface, line wrapping and
colors are illustrative. The replay mounts LibraryFind beside NotebookLibrary
in a scratch copy of tests/library/app.contract. Test-only controls simulate
larger type, save blocking and missing data. Search for Tide, open the pinned
page, return, clear the search and open the recent page. Browse leads to the
existing Library. Synthetic matches and two known page IDs exercise the view
without loading a writer. No change to the production writer entry point.

## Native bridge handoff

- Mount on the Library route. Supply the platform type-size preference. Keep
  pins and recents as ordered inputs from the validated metadata owner.
  Pin editing and recording visits are outside this read-only view.
- Own one LibraryFind on the main actor. Begin with the empty query and repeat
  for every edit. Publish its UUID string as requestID and clear old rows
  immediately. Run Request.run off the main actor and publish replyID and
  rows together only when accept succeeds. Replace the index on any catalog,
  title, availability, pin or recency change. Invalidate on exit, writer
  session rotation or save transitions, then refresh with a fresh request.
- Only expose settled for an idle Library or an exact durable revision on the
  current source with no pending operation or error. Recheck this synchronously
  for Browse and take at dispatch. Never queue a blocked selection. Dispatch
  only the returned folder, notebook or exact notebook/page pair. Consume
  the UI rows on selection. Revalidate membership, loaded identity, request,
  session and durability after asynchronous preparation before switching.
  Preserve the current writer on any failure and refresh the list.
- The native bridge, production root mount, physical touch, VoiceOver, Dynamic
  Type, keyboard and real save transitions still require separate verification.

## Guarded Return and asynchronous page handoff

The overlay injects synthetic save controls while a document is open. Before
the fix, setting pending and pressing Return closed the document at both type
sizes for each width. To replay that negative control in a scratch copy, remove
the Return button's disabled binding and restore the unconditional
`opened = none` in close. The replay should fail at the retained opened ID.
The fixture models synchronous success. The Swift test exercises the separate
asynchronous boundary across actor yields using synthetic metadata and ink.

For page routes call begin with the current Source and preparePage with a
fresh source snapshot instead of directly dispatching take. For Return use
prepareReturn with the captured and current writer snapshots. Preserve the
document until finish returns a route. Pass the actual completion ID and
validated destination from a read-only load, or a matching non-destructive
Library acknowledgement for Return. Pass nil for failure. Recheck current
source, exact durable revision and save state after waiting. Rotate session
on each mount, invalidate on any lifecycle or save transition and replace the
index on membership changes. Apply a successful result immediately on the
same actor. The adapter neither reads nor writes ink. Real persistence,
acknowledgement provenance and native mount behavior remain host obligations.

For the Pages regression, repeat pending, failed and unknown before opening
Pages and with the chooser already visible. While locked, an existing chooser
stays visible with a save warning. Its action refuses every selection. Check
that the selected ID, reading position count and dispatch count stay unchanged.
After settling, a new selection must change page and record one position.
To isolate the selection check in a scratch copy, remove only `settled and`
from the selectPage condition in tests/library/app.contract. The already-open
case must fail even with the Pages button disabled.
