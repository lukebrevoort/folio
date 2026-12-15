# Optional history at capacity

Run `bash RevisionRestore/QuotaReplay/check.sh -Onone` and `bash RevisionRestore/QuotaReplay/check.sh -O` as a non-root user. These compile the existing dormant EditingSession replay, InkNotebook, InkPages and PageStore with synthetic JSON ink. The existing replay hook is staged in a temporary file. Linux uses a scratch Glibc import. No production sources are staged for release.

This test explores a different storage boundary from the sibling single-envelope experiment. A live head needs room even if every optional history byte has been used. Each test page has an independent fixture history of at most 32 prior records and 1 MiB of prior ink. The primary page stays in its original PageStore format. All fixture history is disposable.

1. A qualified finish or retry goes to the existing writer first. Only an accepted revision change on the same page offers the displaced snapshot to history. The capture result reports history status only. A full or inaccessible history cannot turn that success into a failed stroke. Failed primary writes keep the draft and original snapshot for retry.
2. Explicit restore has a separate read-only admission check. It must retain the displaced head. A full history refuses the request without issuing a ticket. An eligible request stops at the requirement for an atomic restore. There is no cross-file restore implementation or pruning path here. The sibling experiment tests atomic restore within its own envelope.
3. The checks fill A with actual saves, exercise a failed write and retry, then finish another stroke normally, switch to B and release the entire owner. A fresh owner loads B and reopens A. The test compares exact page and history files and every prior ink payload.

History capture is best effort. A crash between the two writes can omit a snapshot. The fixture assumes one cooperative owner and trusted files. It has no history authentication, live migration, native PencilKit validation, power-loss tests or process-kill test. Cold reopen here means recreating the notebook, page cache and file lock within the same process. No code in this directory is an app entry point.
