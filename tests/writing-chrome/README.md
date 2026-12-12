# Mounted writing controls

Folio's iOS writer groups the active page title and Add Page in the notebook row. The grid button opens the existing page list. Its accessible name includes the position and full title even when the visible title truncates. Undo and Redo lead the pen toolbar beside widths. The existing `pages`, `new-page`, `undo`, `redo` and `page-controls` IDs remain on their original actions or group.

![Design study of optional Library and count variant](preview.svg)

This illustration shows the optional Library and count variant. The current writer shows its active title and omits Library until the native host has the return action. The compact study's color row spans y=128–172 and paper begins at 180.

## Portable replay

Use a clean pinned Exact checkout, Python 3, Rust 1.100.1 and Bun 1.4.2.

```sh
export EXACT_ROOT=/path/to/exact
bash tests/writing-chrome/run.sh
bash scripts/check-exact.sh
```

The runner copies the actual entry, compiles it unchanged and boots it with synthetic iOS responses. It checks stable history identity, a long title, controls inside the viewport, 48 pt history and navigation targets, independent save and history guards, list dispatch, tool commands and mutation arguments. It defers the source during Undo and releases it after pressing other disabled controls. It also tests four widths with both layout directions and normal and doubled root text sizes. The production writer reads Exact's direction and accessibility text preference. Actual availability of those host signals needs device verification.

`mount.py` only generates additional study fixtures. Those exercise the optional Library, independent organizer guard and English, Italian, German, Arabic and enlarged text. Production labels remain English. Long captions or large text switch history to arrows with full accessible names. The study SVG positions are checked against measured English fixture frames. Use `bash tests/writing-chrome/run.sh --update` to refresh them intentionally.

## Native acceptance

On a development Mac use a disposable iPad Simulator and synthetic storage. Set `EXACT_ROOT` to the pin and `EXACT_SIM` to the disposable iPad UUID. Run `bash scripts/run-ios.sh --smoke`, then `bash scripts/check-ipad-ink.sh`. The second command drives the production writer through `tests/native/ink.test.contract` using platform touches. Require two strokes, Undo to one, Redo to two, rotation with history enabled, a blank Page 2, the list returning to Page 1 and both strokes after reload.

On physical iPad check that the active title, Add Page and labels draw correctly at split width. Check left-hand reach, RTL order, VoiceOver names and focus on disabled actions, Dynamic Type, Pencil undo and redo, pending writes and retry after a failed save. Confirm ink stays with each page after rotation and reopen.

## Composition

For a Library host bind `home=libraryHome`, `hasLibrary=true` and `homeBlocked=(blocked or writing.dirty)` on the writer branch. Retain that action's list dismissal. The organizer variant adds dirty to the Pages guard only and keeps its session-scoped callback. Place zoom as a separate wrapping sibling after the rail. These alternate hosts are outside this mount.
