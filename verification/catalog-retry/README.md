# Retry on the second page

The integrated writer and the [pinned public catalog](../portable_receipt/README.md#pinned-public-catalog)
have different entry points. This regression extends the catalog's existing
route and receiver tests in a temporary checkout. The input checkout stays
untouched. The runner reads only its pinned commit and needs no network.

On Linux as an ordinary user, use Bun 1.4.2, Swift 6.2.3, Python 3 and Git.
From the integration checkout, supply the public catalog clone below or an
existing checkout at the same commit.

```sh
git clone --depth=1 --single-branch --branch retest/catalog-demo-7399ad2 \
  https://github.com/lukebrevoort/folio.git ../folio-public-catalog
bash verification/catalog-retry/check.sh ../folio-public-catalog
```

The runner checks the exact patched tree before executing any test. Expect
nine Bun passes, `PASS Studio B2 Retry` and `PASS Studio B2 interrupted Retry`
in each Swift mode. Passing the integration checkout as the argument instead must
stop before compilation with `Expected public catalog`.

Two notebooks named Field notes live at the root and in Studio. The test
resumes Studio on Page 2, refuses two saves, restores write access and
rejects an older edit, the other notebook and the same notebook's Page 1.
After the correct Retry, a new process opens the latest mark and edits it.
A second restart must recover that edit. Only the Page 2 archive may change
between the post-navigation and post-save filesystem snapshots.

## Interrupt the receiver after Retry

The same command also tests two abrupt exits on the same synthetic disk.
Each time, the test refuses a save, restores write access and verifies that
the pending edit still blocks both leaving the notebook and switching pages.

1. Retry saves `Studio Page 2 △`. After the bridge confirms the change, the
   test stops its own receiver before any extra refresh or orderly close.
2. A fresh receiver opens that exact page and edits the mark to `Studio Page 2 △ + ○`.
   The next Retry gets a successful Swift receipt. This time the test stops the
   receiver before the bridge can read back the result. The bridge must leave
   the change unconfirmed even though the edit reached disk.

The test sends SIGKILL only to its spawned receiver and waits for its exit.
It decodes the stored page ID, revision and ink before starting the next
receiver. Three distinct processes must recover the same Page 2 across
both interruptions. Old visits must be refused. Only the target archive
may change, leaving Page 1 and the same-title root notebook byte-identical.

The dispatcher, Swift receiver and storage run on Linux. The ink and
canvas callbacks are synthetic. This does not verify PencilKit, device
relaunch, interruption during a write or power-loss durability.
