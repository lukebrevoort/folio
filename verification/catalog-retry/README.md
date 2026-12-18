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
nine Bun passes and a line starting with `PASS Studio B2 Retry` in both
Swift modes. Passing the integration checkout as the argument instead must
stop before compilation with `Expected public catalog`.

Two notebooks named Field notes live at the root and in Studio. The test
resumes Studio on Page 2, refuses two saves, restores write access and
rejects an older edit, the other notebook and the same notebook's Page 1.
After the correct Retry, a new process opens the latest mark and edits it.
A second restart must recover that edit. Only the Page 2 archive may change
between the post-navigation and post-save filesystem snapshots.

The dispatcher, Swift receiver and storage run on Linux. The archives and
canvas callbacks are synthetic. This check covers orderly process restarts.
It does not verify PencilKit, device relaunch or interruption during a write.
