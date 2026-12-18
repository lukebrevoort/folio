# Final-page swipe in the Exact writer

This Linux developer fixture stages a copy of the writer, applies `writer.patch`,
and runs it with a loopback Swift adapter. It uses Folio's PageSwipe and
PaperViewport. The two original IDs, draft, save acknowledgments, new ID
and drawing are synthetic. Nothing is written to a notebook.

Use the [prepared Linux tools](../../verification/cloud-linux/README.md)
with Exact at `26396c4acb2ac22328b0f72f84af28f460e73c75`. Set `EXACT_ROOT`
to the clean checkout with frozen Bun dependencies and the debug
`contract` and `exact-web-js` binaries. Use Swift 6.1.2, Bun 1.4.2, GNU patch,
Python Playwright and Chromium (`CHROME` defaults to /usr/bin/chromium).

```sh
bash tests/pages-swipe/run.sh check
bash tests/pages-swipe/run.sh serve
```

For manual review open http://127.0.0.1:8921 in a touch-enabled browser
at 1024 × 800 in light mode. Use touch for swipes and controls.
Hold the finger still briefly at the end of each swipe before lifting.

In Chromium 156, lifting 24 ms after the last movement sometimes leaves
the next tap with touch and pointer events but no click. A plain HTML
button outside Exact reproduced this. Waiting 650 ms after release did
not restore the click in the preview. The check adds 180 ms of stillness
before lift, taps each control once and requires one trusted touch click
on Refuse save. Fast-release activation remains unverified.

1. Swipe left across the mountain. Swipe again during Saving. Page 2 stays selected.
2. Tap Refuse save. Swipe again, then tap Retry save. Two pages remain.
3. Tap Zoom 2× and swipe left. The drawing pans. Tap Fit page.
4. Swipe left once. Page 3 is blank. Tap Repeat release, then Pages.
   The list still has three entries.

Restart the server to reset the single shared session. The fixture sends
the captured start and end together on release and replays a consumed
Swift token for the duplicate check. It does not exercise live native
contact tracking, Pencil input, durable storage or notebook recovery.
The Pages list is read-only and creation by button is disabled.
