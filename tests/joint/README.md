# Alpine notebook · lasso to blank page

This Linux developer fixture runs one Exact browser session against a
Swift editor and a temporary PageStore. It uses synthetic strokes, an
in-memory page order and one deliberate save refusal before any write.
The move, Retry write, archive reads and blank page creation use Swift.
The fixture does not exercise native input, sync or recovery after relaunch.

Use the [prepared Linux environment](../../verification/cloud-linux/README.md)
as a non-root user. Point `EXACT_ROOT` at a clean Exact checkout at
`26396c4acb2ac22328b0f72f84af28f460e73c75` with frozen Bun dependencies
and the debug `contract` and `exact-web-js` binaries. The check used Swift
6.1.2, Bun 1.4.2, Python 3.12, Pillow 13, Playwright 1.62 and Chromium 156
on PATH or via `CHROME`. Run from the repository root.

```sh
bash tests/joint/run.sh check
bash tests/joint/run.sh serve
```

For manual use open http://127.0.0.1:8931 with touch emulation at 1040 × 784
in light mode. Both commands accept a different port as the second argument.

1. Loop around the two blue peaks on Page 2. Drag the five selected strokes up and right.
2. Swipe left. The fixture refuses the save. The moved ink stays visible.
3. Tap Retry save. Page 2 advances to revision 1 with two pages still present.
4. Swipe left again at fit. Page 3 opens with an empty archive at revision 0.

The check holds the final touch position for 200 ms before lift. It compares
the rendered paper within eight pixels, checks the draft against the saved
bytes, and verifies that Page 1 stays byte-identical. The server has one
session. Stop it to discard the temporary notebook and restart to reset.
