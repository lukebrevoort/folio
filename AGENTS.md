# Working on Folio

Folio's first milestone is offline notebook and page management, PencilKit writing and editing, and editable ink that survives relaunch and interrupted saves. Keep PDF import, AI, recognition, sync, and accounts outside this milestone. See the [architecture and dependencies](docs/architecture.md) and [verification conventions](docs/verification.md).

GitHub is the source of record. Read current main and open PRs before changing files. Use one focused branch and draft PR per deliverable. Keep independent workstreams in separate checkouts. Verification and review apply to a specific candidate commit on the draft PR.

1. **Builder** records the candidate SHA, exact commands, positive and negative results, evidence, and unverified behavior in the draft PR. Verify from a clean checkout through the entry point people use.
2. **Independent Agent Review** runs real checks against that SHA using a separate checkout. Reproduce the positive and negative paths, capture reproducible logs and screenshots or clips when useful, and record gaps. A new candidate SHA needs review of the updated candidate.
3. **Merge and notify.** After independent review confirms the exact candidate passes the checks required for its scope and GitHub's merge requirements, merge without waiting for separate approval from Luke. Tell Luke what merged, what was verified, and any remaining gaps. If verification cannot establish safety for the change, leave it open and report the blocker. Signing, releases, and production migrations are separate decisions.
4. **Done** means the verified candidate is merged and the final GitHub record identifies what passed and what remains unverified. Release and TestFlight require their own verification.

Use managed Linux Cloud for portable Rust and Exact checks, a development Mac for native QA, and the dedicated release Mac for TestFlight. Keep signing material, private notes, personal data, and private evidence outside the public repository. Use synthetic fixtures and review the public diff before publishing.
