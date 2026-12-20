# From the Library to saved pen marks

Run one opt-in Linux test across the [catalog receiver used by #127](https://github.com/lukebrevoort/folio/pull/127)
and the [Exact pen surface from #128](https://github.com/lukebrevoort/folio/pull/128).
Use a full Git checkout, a non-root account, Bun 1.4.2, Swift 6.2.3, Python 3
with Playwright and Pillow, and Chromium on PATH or in `CHROME`. Point `EXACT_ROOT`
to a clean Exact checkout at `26396c4acb2ac22328b0f72f84af28f460e73c75` with its
existing web dependencies and debug `contract` and `exact-web-js` binaries.

From this PR checkout, fetch the two public input commits and supply a separate
public catalog checkout. The script uses only local inputs and temporary storage.

```sh
git fetch --no-tags origin 114ca508ce8892bf12a798ab788355d1d685d205 89dad09c092b8c513329b731e81ea1c8f1b98a39
git clone --depth=1 --branch retest/catalog-demo-7399ad2 https://github.com/lukebrevoort/folio.git ../folio-public-catalog
bash verification/catalog-pen-smoke/check.sh ../folio-public-catalog
```

Set `FOLIO_SMOKE_FRAMES` to a new directory to keep the synthetic PNGs from a
passing run. The test uses Chromium at 1040 × 784, light, default text and mouse
input. It uses Exact's test clock and platform selector to exercise the catalog
entry on Linux. Playwright serves the built assets and pipes requests into the
Swift test host. No web server or device is required.

## Expected evidence

1. Two Field notes notebooks both have a synthetic reading position on Page 2.
   Initially Continue points to the root book. Browse Studio and choose its book.
   The test checks the actual open request, confirmed UUIDs and surface attachment.
2. Draw a graphite V. During the second save, make only the temporary Studio
   directory read-only. The receiver must refuse, the file must stay at revision
   1 and the blue square must remain visible. Click Retry and require that exact
   edit's receipt at revision 2.
3. Close Chromium and wait for the receiver to exit. Launch both fresh against
   the same files. Continue must now name Studio. Before attachment, send three
   separate host controls with the other book, the adjacent page and the expired
   visit. Each must be refused without changing disk. Recover both marks, draw a
   red triangle and reopen again. Expect three distinct processes and visits,
   revisions 2, 3 and 3 on exit and three byte-identical neighboring pages.

The test reads the binary page independently, checks every vector and samples
each ink color on the rendered paper. Repeated frames with the same marks must
match within the pen fixture's small antialiasing tolerance. The complete file
set is checked at each checkpoint, allowing only the initial change of recent
book and the selected page saves.

## Boundary

The runner verifies the composed Git tree and applies #127's test patch to
the pinned catalog in scratch. It reuses that public receiver and bridge.
It does not rerun #127's interruption suite. The disposable entry inserts
#128's unmodified PenWriter Contract after a confirmed selection. The test
adapter binds its vector samples to the catalog test host's attach, capture
and save operations. Retry uses the catalog's route and readback. The
catalog is the only disk owner. The standalone pen writer opens a separate
blank notebook, so its EditingSession, Undo and Redo stay outside this test.

The test uses synthetic JSON ink, orderly receiver exits and a single viewport.
Product activation, native drawing, crash timing and iPad input remain separate
checks. No production entry point changes.
