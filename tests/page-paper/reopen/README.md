# Cold picker acceptance on Linux

This isolated fixture stages the unmodified production `Paper/picker.contract`.
Only the real `PagePaperMenu` and its popover are visible. A test owner
refreshes the confirmed selection after a mutation. Its loopback endpoint,
switches, session issuer, refusal and storage are synthetic. No shared
writer changes, native modules, user notebooks or external service are used.

## Why this exists

- `../Check.swift` exercises the real Swift owner, four choices, ink and
  revision, stale sessions, failures and damaged records. Its two-page
  reopen is inside one process, with A Ruled and B Grid.
- `../Host.rs` and `../bridge.mjs` test the proposed writer hookup with a
  synthetic writer. `../paper.test.contract` covers a native page switch.
  The public integration at `e179f1f` has no active Paper menu or save
  binding in the shared entry.
- `tests/paper-picker` and `tests/paper-controls` verify in-memory state,
  dispatch and layout. This adds the cross-process picker observation.

## Run

Use the pinned Exact and Bun from `docs/verification.md`, a built Contract
compiler, installed Exact JS dependencies, Chromium and Python Playwright.
Supply private writable caches and a new private output path. The saved
Linux replay package provisions those caches from pinned local tools only.

```sh
bash tests/paper-picker/run.sh portable
bash tests/page-paper/reopen/run.sh /new/private/results
```

The run compiles the fixture, checks generated TypeScript bindings and
launches a loopback Exact development server. It serves static code only.
Every cold visit starts a new Python storage interpreter and Chromium
process, receiving the temporary directory and page ID without the expected
template. Both exit before the next visit. No prior browser storage is used.
The file format follows `Paper/PagePaper.swift`. The checks independently
assert complete UTF-8 bytes, page ID, selected label, accessible pressed
state, thumbnail marks and underline. See `events.jsonl` and the raw PNGs.

A begins without metadata. A is changed through Ruled, Grid, explicit
Blank and Dots. B stays Ruled, including the same-template case. A and B
are each reopened after every save. Compare the resting popover before and
after restart at 834 × 1194 light with a 16 px root and 1194 × 834 dark
with a 32 px root. Pairs use identical inputs on the same Linux host.
Browser text size is a stress proxy for enlarged text.

A pending tap, refusal, stale request on B, rapid A → B → A, old-process
token, wrong-page identity, delayed success and three malformed records
must preserve confirmed data and leave the neighbor and guard files intact.
Refusal uses a directory in place of the temporary write file inside this
fixture only. The guard files are synthetic bytes, not native ink or history.

## Integrated gate still required

On the next combined iPad build, use a two-page synthetic notebook with a
distinct editable stroke on each page. Select each paper on A, confirm
the guides and single selected item, quit and reopen the same notebook,
then compare both pages, ink and revisions. Include one refused change and
one delayed response across a page switch. Verify focus and announcements
with VoiceOver. Record the actual mounted flow. Linux cannot establish
Swift file persistence, UIKit presentation, PencilKit behavior or startup.
