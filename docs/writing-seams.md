# Writing integration boundaries

`app.contract` owns the notebook shell, page selection, save-status UI and tool actions. The toolbar belongs in `toolbar.contract`, rendered by the entry Contract. The native view tag is `folio-ink`, registered for iOS under `modules/apple`. It owns only a PencilKit canvas, per-page editable ink and its storage boundary. It never draws app chrome.

## Contract toolbar interface

Expose `PaperToolbar` with these props:

| Values | Actions |
| --- | --- |
| `color: string`, `width: number` | `chooseColor: action` with a color, `chooseWidth: action` with a point width |
| `custom: string[]`, `recents: string[]`, `disabled: bool` | `addFavorite: action` with a color |

Color is `#RRGGBB`. Lists are newest first. Initial settings are graphite (`#23272c`) and Medium (3.35 pt); the width range is 1–10 pt. The entry starts from persisted settings and owns the list updates. Toolbar-local transient state such as the open palette or a slider preview stays in the toolbar. Invoke width selection once per committed change. The native view applies the committed tool to future strokes. Touch shortcuts are a later device-tested feature. A visible two-finger tap for undo might conflict with PencilKit, iPadOS gestures or palm rejection, so it is not enabled by default.

## Native PencilKit and storage interface

Exact passes the `folio-ink` view the string props `pageId`, `penColor` and `penWidth`. Keep one canvas per mounted view and switch its drawing by page ID. The entry keeps the view mounted through state reads and transient read failures. Initially, or while no state is available, the page ID may be empty. Refuse new strokes until the view and loaded page agree, and preserve an already displayed drawing when an empty or stale ID arrives. The module answers asynchronous `native.later` requests from `app.ts`:

- `{ op: "state" }` returns the exact `WritingState` shape in `app.contract`. Publish `context.changed("writing")` on changes to save status, ink history, notebook state, or canvas attachment. The Simulator test requires the module to report `canvasMounted: true` from the selected page’s visible `PKCanvasView` attached to a window with nonzero bounds. A tagged Contract node by itself cannot satisfy that check.
- `{ op, page }` handles `newPage`, `openPage`, `undo`, `redo`, and `retry`. `page` is the target ID for open and the currently shown ID for other actions. A stale page request cannot mutate another page. Pause capture across history and page operations. Require retry before leaving a page whose latest ink is unsaved.
- `{ op: "saveTool", page, tool }` persists the complete `PenSettings`. Each operation returns `{ ok, error }`. A refusal must preserve the last visible drawing.
- A page is `{ id, title }`. Use a durable ID and an ordered list. An active session must have a valid selected ID; create the first blank page on an empty store.
- The view must retain latest in-memory ink and report `dirty: true, failed: true` until a failed latest write has been retried successfully. Merged `PageStore` owns stale write rejection. Keep reloaded drawing bytes editable and preserve each stroke’s original tool attributes.

A compiler plan alone establishes Contract compilation. Native install, rotation, short video, physical Apple Pencil, palm rejection and offline quit/reopen require the mounted Exact iPad candidate.
