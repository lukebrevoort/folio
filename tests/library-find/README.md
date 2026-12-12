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
