# Compact writer controls

This fixture imports `WriterHistory` and `WriterPalette` directly from the production
`toolbar.contract`. The header, status, stroke counters, ruled hit area and save
replies are synthetic. F7 swaps in the original `PaperToolbar` and text history
in that same header. Neither view changes the iPad app.

## Replay

Use the repository pin in `EXACT_ROOT`, Bun 1.4.2 and Rust 1.100.1. The last
command also needs Python Playwright and Chromium. Choose an empty directory
outside the checkout for private evidence.

```sh
bash tests/pen-toolbar/run.sh writer portable
bash tests/pen-toolbar/run.sh writer web
bash tests/pen-toolbar/run.sh writer preview /tmp/folio-writer-proof
```

For hands-on checks use `bash tests/pen-toolbar/run.sh writer dev 8951` on
loopback. With focus inside the fixture, F1 settles, F2 starts saving, F3
refuses, F4 replaces the page, F6 reverses layout, F7 swaps bars, F8 toggles
delayed width replies and F9 sets 26px type. The automated preview delivers
these same fixture events directly so that it can preserve a held contact or
a disabled control's focus. The preview records the component and fixture
hashes, button frames, edge samples and matching PNGs. The 320px case is a
narrow stress test, not a claim about available physical iPad window sizes.

## Optional reserved toolbar study

Use the same Exact pin and browser prerequisites as above. Run one command at a
time. The first two print a loopback URL for manual inspection. Ctrl-C stops it.

```sh
python3 -B tests/pen-toolbar/writer/reserved.py --baseline
python3 -B tests/pen-toolbar/writer/reserved.py
python3 -B tests/pen-toolbar/writer/reserved.py --check "$PWD/../writer-comparison"
```

Both views use the public writer entry fixture and the same synthetic graph.
Only the second layout applies `reserved.patch` to that temporary copy. The
product web root still requires an iPad. The graph accepts no drawn ink. Undo
and Redo hide and restore its blue curve through the existing scripted host.
Focus the sheet, press F2 then F3, and use Tab and Enter to retry. Reload to
repeat. F9 sets 26px type. The host has no storage or real page thumbnails.
It can create a blank second page but cannot switch back. Reload to reset.

The check compares control bounds, keyboard focus and an upper mark before and
after dismissal. It checks Chromium touch delivery at the first four pixels of
paper under each button, since a nearby control can take a touch even when a
point lookup returns paper. Below 600px the study opens menus near the
bottom. They temporarily cover lower paper. Wider screens keep anchored menus.
Opening Pages refits the sheet beside the index from 900px up or below the list
on smaller screens. Toggling it closed restores the sheet and Pages focus.
Activating a page item instead leaves focus on the document in both layouts.
The study keeps New page inside Pages. Existing writer runs keep the original placement.

## Wiring for the integrated writer

* Use one `WriterHistory` inside the existing header, in place of text history.
  Pass the current `rtl` and distinct `undoBlocked` and `redoBlocked` flags.
  Reserve a status slot through saving, refusal and recovery. Preserve failure
  detail and the host's guarded recovery control.
* Put one `WriterPalette` in normal flow **before** the flexible ink surface.
  Give it the full available width, at least 320 points. Its 74-point row
  contains a 58-point capsule with eight points of clearance on either side
  vertically. Do not overlay, offset or pad the ink hit region behind it.
  A deliberately opened color or width popover overlays the page until dismissed.
* Pass a nonempty, never reused `visit` for each page or canvas incarnation
  and a shared `scope` for both groups. Replace the scope on every change to
  visit, selection, eligibility, tool, save state, or recovery, even when
  returning to the same visible state. An empty scope disables the controls.
  Capture and validate the original ticket again at the command boundary.
* `undo(ticket)` and `redo(ticket)` call existing history operations only when
  the host still allows that command. `usePen(ticket)` and `useEraser(ticket)`
  request transient `inkTool` values `"pen"` and `"eraser"`. Keep `erasing` separate
  from the saved pen style. Feed `color`, `width`, `custom` and `recents` from the
  acknowledged style. `chooseColor(ticket, hex)` and `addFavorite(ticket, hex)`
  request Pen with the chosen ink. `chooseWidth(ticket, points)` changes width.
  Preserve the existing saveTool guards and other style fields.
* Feed `disabled` and both history flags from authoritative host state.
  The fixture conservatively blocks all nine controls while saving or refused.
  Never infer a settled Pencil stroke from an enabled UI button. Keep the
  current mount until Ink and Delivery can prove contact ordering and
  cancellation across a canvas replacement, safe tool changes during writing
  and recovery bound to the failed edit. This component adds no Retry action.

The runner can exercise the Exact event contract. Chromium can measure CSS
pixels, simulated touch hits, key events and focus. Neither can establish
UIKit forwarding order, PencilKit settlement, VoiceOver, native Dynamic Type,
storage durability or actual device behavior. Recheck those in the combined
gate. No navigation, storage or native module is modified here.
