# Writing controls

**Recommendation** — keep page actions together on a pale notebook strip. Give Add Page the only solid fill. Anchor Undo and Redo at the left of the pen row with distinct curves, captions and a shared background. At narrow widths move colors down together so the history pair stays beside the widths.

![Design study using measured Exact frames, showing a disabled Redo and a synthetic Library callback](preview.svg)

This is a vector layout study using Exact control bounds and icon paths. The paper is illustrative. The existing app has no Library return yet. Until that action lands, omit the Library control and let Pages and Add Page slide left. The full arrangement is preferred once Library is available.

## Portable replay

Run from the repo root with Python 3, Bun 1.4.2, Rust 1.100.1 and the clean pinned Exact source.

```sh
EXACT_ROOT=/path/to/exact bash tests/writing-chrome/run.sh
```

The script composes temporary copies of the real writer and toolbar, builds the entry, and boots Exact with synthetic iOS data. The five tests check navigation, full mutation arguments, disabled presses, independent page guards, a simulated Library return and layout. English and Italian fixtures resize the same running writer through 320, 768, 1194 and 375 points. Each checks five new targets of at least 48 points, nine pen targets of at least 44 points, accessible names and no overlap. The blocked fixture forces the existing derived flag. It does not simulate native save timing.

## Coordinator mount

1. Stage `writing-chrome.contract` alongside `toolbar.contract` in each native source copy. Use the component bindings in `mount.py` as the reference. The script edits test copies only.
2. Replace the four legacy buttons with `NotebookRail`. Supply the current position from ordered IDs, a localized spoken page name and `ChromeCopy` from the host. Keep the existing `togglePages` and `run("newPage", writing.active)`. Pass their disabled expressions separately. With the proposed organizer mount, include dirty in the Pages guard only. Keep zoom as a wrapping sibling. Enable Library only with the actual guarded `libraryHome` callback.
3. Pass the two existing history actions and independent blocked flags into `PaperToolbar`. Place `InkHistory` first, then intact width and color groups. Preserve the pen preset styling, popovers and selection logic. Leave all resource, save, retry and mutation code in the writer.
4. Update automation at activation. Map `library-home`, `pages`, `new-page`, `undo` and `redo` to `notebook-return`, `notebook-browse`, `notebook-insert`, `ink-step-back` and `ink-step-forward` respectively. The group is `notebook-rail`. No aliases or duplicate targets.

Before activation verify SVG rendering, colors, Dynamic Type, translated text, VoiceOver focus and disabled announcements on the native host. Check left-hand reach, split view, zoom wrap, Pencil input, pending writes, save refusal, page insertion and undo/redo after switching pages on iPad. This slice leaves the shared writer, native staging and current demo unchanged.
