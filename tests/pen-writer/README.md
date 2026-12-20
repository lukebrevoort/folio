# Field notes · Pen color, width, history and Retry

This opt-in Exact browser fixture opens one blank, disposable notebook. Use
synthetic notes in one tab. The launcher removes the notebook when it exits.
The app entry point and default feature set stay unchanged.

Use the [prepared Linux environment](../../verification/cloud-linux/README.md)
as a non-root user. Set `EXACT_ROOT` to a clean Exact checkout at
`26396c4acb2ac22328b0f72f84af28f460e73c75` with its frozen Bun dependencies
and debug `contract` and `exact-web-js` binaries. Tested with Swift 6.1.2 and
Bun 1.4.2. The check also uses Python 3.12, Pillow 13, Playwright 1.62 and
Chromium 156 on PATH or via `CHROME`.

Run one command at a time from the repository root. Open
http://127.0.0.1:8941/ for either server and stop it with Ctrl+C.
The final port is optional.

```sh
bash tests/pen-writer/run.sh serve 8941
bash tests/pen-writer/run.sh --refuse-second serve 8941
bash tests/pen-writer/run.sh check 8941
```

1. In the refusal run, draw once with Graphite and Medium (3.35 pt).
2. Select Blue and Bold (6.20 pt). The first mark stays unchanged. Draw again.
   Both marks stay visible at their own widths. The disk revision remains 1
   and Retry gets focus.
3. Press Enter or tap Retry. Revision 2 contains both strokes.
4. Undo, choose Red and Fine (2.10 pt), then Redo. The blue stroke returns at
   its original width. Your next mark is red and fine.

Exact collects browser pointer samples. On lift the adapter submits a completed
vector stroke to `EditingSession` with `.beginStroke` and `.finishStroke`. The same
owner runs Undo, Redo and Retry through InkPages and PageStore. The only
injected fault temporarily removes write permission on this new notebook's page
directory during the second stroke. The ordinary server has no fault.
Unconfirmed means a transport failure. Check reconciles a waiting stroke with
the owner's last request before the queue continues.

The check drives wide light and compact dark Chromium sessions through the same
loopback entry point. It compares actual binary page contents, rendered paths,
screenshots, focus and edge targets, including a queued dot, rapid input,
cancellation, stale requests and a lost request or reply.

The paper fits the viewport and keeps the first stroke's coordinate system.
The writer uses the first three toolbar colors and all three width presets.
Changing the palette only changes the next stroke. Each queued and saved mark
carries its own RGB color and width in page coordinates. Dark mode brightens
the display colors. Below 380 CSS pixels, the color and width groups stack
in a fixed strip that reserves 32 more pixels above the page. Limits
are 1,024 samples per stroke and 32 outstanding strokes. Only one primary
pointer draws at a time. The browser archive is synthetic and the preview
makes no claim about PencilKit, physical input, multi-tab editing or relaunch.
