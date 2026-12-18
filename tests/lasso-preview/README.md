# Lasso study for Exact web

This developer fixture opens a disposable two-page sketch. Draw a loop around the blue mountains on the left, then drag the highlighted group up and right. Undo and Redo use Folio’s WriterHistory controls. Start a new loop outside the selection to replace it. Deselect clears it. The second page is a file witness and cannot be edited here.

## Run on Linux

Use an ordinary non-root account, Swift 6.2.3, Bun 1.4.2, Python 3 and a clean checkout of Exact at `26396c4acb2ac22328b0f72f84af28f460e73c75`. Set `EXACT_ROOT` to that directory. Its pinned Rust build needs the existing `target/debug/contract` and `target/debug/exact-web-js` binaries and frozen JS dependencies. The browser check uses Python Playwright with Chromium. Set `CHROME` to the browser executable if needed.

```sh
bash tests/lasso-preview/run.sh check 8917 "$PWD/../lasso-screens"
bash tests/lasso-preview/run.sh serve 8916
```

Open `http://127.0.0.1:8916/` on the machine running the server or forward the same port locally. Only that loopback origin is admitted. Stop with Ctrl-C. Each launch gets a new temporary directory. Browser reloads preserve the current session. A fresh Swift process reloads the saved ink and starts with empty history.

## What the fixture runs

Exact compiles this Contract, its typed data sources and the unchanged root toolbar components. The fixture has a single loopback fetch grant. Its server serializes requests to one Swift process. The process owns the reviewed InkEditor, the real PageStore and a small synthetic vector codec. A read-only extension on the staged editor supplies the actual Undo and Redo availability. No history or selection algorithm runs in JavaScript.

Coordinates are normalized to 800 × 480 page units. The pointer loop is sampled locally and closed implicitly. The editor selects whole strokes by the center of their bounds. A drag previews a translation locally. Release outside the page is refused if any selected stroke would leave the sheet. Each edit must present the scope captured at contact start. Cancellation retires that scope and clears the selection. A read after each response supplies the saved coordinates and authoritative selection.

The check compares files directly, injects a browser pointer cancellation and a late request, refuses a partially representable move, makes the synthetic directory read-only, and verifies Redo after refusal. It restarts Swift with the same files and rejects an old scope. It covers 1180 × 820 light and 820 × 1180 dark browser viewports at default text size. The test injects requests outside the visible UI. No native surface, notebook migration, Apple Pencil behavior or history across launches is implied.
