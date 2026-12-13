# Local revision preview experiment

Run `bash RevisionRestore/check.sh -Onone` and `bash RevisionRestore/check.sh -O` from the repository root as a non-root user. The harness creates a disposable directory and synthetic JSON strokes. On Linux the script changes the Darwin import to Glibc in a temporary PageStore copy.

The experiment uses the existing PageStore lock, tickets and atomic replacement. Only this fixture stores a history envelope in the opaque ink field. **Never point it at notebook data.** Live pages contain PencilKit drawing bytes, and the app has no format reader or migration for this experiment. Fixture seeding performs two separate setup writes. Only restore is a single transaction.

A preview holds immutable source bytes and a snapshot of the current page. Restore requires the same session, page, revision and complete saved payload, rechecked in one store actor turn. It retains the current ink under its actual revision and publishes the preview bytes as the new head in one replacement. Failed writes can consume revision numbers. Reopening reads the saved state without seeding or repairing it. Unchanged ink is refused.

This model assumes a trusted scratch directory and cooperative writers. It checks payload damage with FNV-1a and validates every archive and revision ordering. It cannot authenticate files or detect every valid-looking change to the outer PageStore metadata. Before any integration, measure realistic retention and space limits, establish an atomic history boundary compatible with existing drawing archives, and coordinate pending strokes, session changes and undo with the sole notebook writer. Native preview rendering and PencilKit decoding are untested.

## Per-page scratch limits

The prototype permits 32 past revisions plus one current head and 1,048,576 logical ink bytes total. Repeated bytes count each time, including the new head. The count mirrors the existing undo depth. The byte ceiling is a fixture budget only. A 2,097,152-byte regular-file preflight leaves space for plist metadata. A malformed file exactly at that ceiling still goes through normal decoding.

Preview and restore check file size before loading, then check decoded count and ink bytes before stroke validation. Restore checks the proposed timeline before encoding or reserving a ticket. Existing over-budget histories remain untouched and unavailable here. The estimate for a captured preview reports minimum entries and bytes that would have to be freed separately. It cannot promise a feasible pruning plan, select victims, bypass restore checks or delete history.

This bounds cooperative synthetic page growth only. The limits do not cap the number of pages or outstanding previews, decoder allocations for crafted plists or filesystem changes between metadata lookup and load. The preflight depends on the current PageStore filename convention. No application limit or retention policy is set.
