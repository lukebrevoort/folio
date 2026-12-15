# Working on Folio

Folio's first milestone is offline notebook and page management, PencilKit writing and editing, and editable ink that survives relaunch and interrupted saves. Keep PDF import, AI, recognition, sync, and accounts outside this milestone. See the [architecture and dependencies](docs/architecture.md) and [verification conventions](docs/verification.md).

GitHub is the source of record. Read current main and open PRs before changing files. Use one focused branch and draft PR per deliverable. Keep independent workstreams in separate checkouts. Review and approval apply to a specific candidate commit on the draft PR.

1. **Builder** records the candidate SHA, exact commands, positive and negative results, evidence, and unverified behavior in the draft PR. Verify from a clean checkout through the entry point people use.
2. **Independent Agent Review** runs real checks against that SHA using a separate checkout. Reproduce the positive and negative paths, capture reproducible logs and screenshots or clips when useful, and record gaps. A new candidate SHA needs review of the updated candidate.
3. **Luke approval** follows independent review. Bring Luke one explicit decision on the verified candidate, with the evidence and remaining gaps. Merge only after Luke approves that candidate.
4. **Done** means the approved candidate is merged and the final GitHub record identifies what passed and what remains unverified. Distribution requires separate authorization and verification. A demo does not require TestFlight.

Use managed Linux Cloud for portable Rust and Exact checks. For combined milestones prefer the [standalone Exact demo](docs/verification.md#standalone-ipad-demo) on the intended paired iPad. Obtain separate approval for the specific native run, development signing and installation. Use the Homebase Simulator only as an authorized fallback when the iPad is unavailable. Never target the beta app or reset its data.

Keep signing material, private notes, personal data, and private evidence outside the public repository. Use synthetic fixtures and review the public diff before publishing.
