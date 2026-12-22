# Static supplemental observer integration

The supervisor remains BLOCKED even after a zero exit: runtime qualification and approved dependency provenance are not established.

Use clean, separate Linux checkouts for the candidate and the verifier.
Beside the verifier, check out `folio-primary-harness` at
`ca5be7100c6bc2287c8eef5073f131dd6b0a8c07` with the Git objects for
supplemental commit `2e913366d7089968ce97f042db2a785fdb725e7c`. Set
`EXACT_ROOT` to revision `26396c4acb2ac22328b0f72f84af28f460e73c75`
and `CHROME` to the Chromium executable. Use Bun 1.4.2 and Node 24.22.3.

The separate harness checkout pins the reviewed #165 staging scripts. Only
`Navigation/Tests/Linux/run.sh` and `compile.sh` changed among the pinned
fixtures. They copy the Library adapter at its relative path, include it in
the checksums and compile both Library Swift sources. All three sources come
from the candidate commit. The supplemental replay pins remain unchanged.
With the #165 commit available in the verifier's local Git history,
run `python3 -B -m unittest discover -s verification -p 'test_primary*.py'`
to check the input list and driver pins. This observer is optional under
[the independent review policy](../../PRIMARY_APP.md).

Swift6.2.3 uses no Point fixture. Swift6.1.2 Linux requires FOLIO_POINT_FIXTURE pointing to an external read-only file with exactly171 LF bytes, trailing newline, SHA256 cb439fdd11aa4b4f43d20ee7a3c90cd4358c1c406fca4d80ae7260929c20dacf. The supervisor reads and validates bytes before appending them only to its disposable trusted Linux Host.swift compilation unit. Candidate production source is unchanged. Fixture semantics and compiler behavior remain unqualified.

For a separate rehearsal, the supervisor stages the committed inputs from the clean checkouts. The supervisor records candidate/tree, separate disposable stage, supplemental commit/blob pins, executable digests, dependency directory digest, fixture identity and nonce. Before/after dependency hashes detect drift; they do not authenticate dependency origin. Tool executable hashes likewise do not cover dynamic libraries or every compiler cache.

Pages must supply exact fixture bytes/path and qualified runtime locations. Approved node_modules closure digest, tool executable digests, dynamic-library/compiler-cache provenance, and real execution results are still unknown. No observer output or caller receipt clears these holds.

Tool selectors and resolved executable digests are compared immediately before dispatch and after completion; Chrome uses its verified absolute target. Bun, Node and Swift still execute through the inherited PATH in trusted scripts. A transient mid-run selector or binary replacement is not excluded by these checks. Dependency drift detection is likewise not process-time closure or provenance approval. The gate remains blocked.
