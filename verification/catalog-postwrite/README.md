# A save error after the page file changes

**Live Retry is blocked in this synthetic case.** A fresh receiver opens the new
mark on Studio → Field notes → Page 2. The previous receiver still reports
revision 1 with the same failed edit pending, even though the file contains
revision 2. It refuses to leave the notebook.

## Run on Linux

Use an ordinary account with Git, Python 3, Bun 1.4.2 and Swift 6.2.3.
Supply a checkout at `7399ad28f86a2a17f1fa6448c1bb2f0650a5768c`.
The runner reads committed files only. It uses the existing catalog's Linux
staging, synthetic seed, Swift host and TypeScript route in temporary storage.

```sh
git clone --depth=1 --single-branch --branch retest/catalog-demo-7399ad2 \
  https://github.com/lukebrevoort/folio.git ../folio-public-catalog
python3 -IB verification/catalog-postwrite/run.py ../folio-public-catalog
```

Expect nine fresh receiver reopens per mode (`5 -Onone` and `6 -O`), four
`AFTER_WRITE` markers in total and a final `HOLD live recovery`. A zero exit
means the pinned observations reproduced, including the failed recovery.
An unexpected result stops the probe for investigation.

## Fault and controls

The runner verifies the staged PageStore digest and matches exactly one
`commit` block. Only a disposable build with `FOLIO_TEST_POSTWRITE` can throw
between `try write(page)` and `return true`. It requires the selected UUID,
revision 2 and exact payload, then creates a one-shot marker outside the
notebook directory. A separate plist decoder checks the saved UUID, revision
and bytes before the receiver exits.

- Plain and instrumented-but-unarmed saves both succeed. A directory write
  refusal preserves disk and the draft. Restoring access lets Retry succeed.
- With a real successful Retry, replaying the prior positive receipt or
  substituting just its edit, revision or readback revision prevents confirmation.
- Throwing after the write during Save or Retry leaves the live draft pending.
  A duplicate request and a fresh Retry are refused. Even a late prior success
  cannot confirm the failed request. Remounting retains the draft and its visit.
- A different process must attach the saved mark at revision 2. The full name
  and byte snapshots allow only the target page to change, protecting Studio
  Page 1, the same-title root notebook, legacy files and position metadata.

The [receiver's stored revision and ink guard](https://github.com/lukebrevoort/folio/blob/7399ad28f86a2a17f1fa6448c1bb2f0650a5768c/NotebookPages/Sources/NotebookPages/CatalogReceiver.swift#L166-L186)
explains the refusal. The test host reports only a generic refusal.
The [save model](../save-model/README.md) assumes a refusal precedes replacement.
[#127](../catalog-retry/README.md) interrupts after successful acknowledgement.
[#128](https://github.com/lukebrevoort/folio/pull/128) drops browser traffic.
This injected error establishes no frequency of real filesystem errors,
power-loss durability, default writer behavior or device rendering.
