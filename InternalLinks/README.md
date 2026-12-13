# Notebook page ↔ board links

Run `InternalLinks/Tests/run.sh` from the repo root with Swift on PATH. This is a
portable, dormant model. It has no external URL handler, disk access, drawing
API, migration, or dependency on the freeform draft.

A private v1 binary property list stores a notebook UUID, finite page UUID,
board UUID and binary64 world point. The page and board must remain in the same
notebook. Folder moves, renaming and page reordering leave this identity intact.
The point uses the freeform draft's inclusive ±2³⁰ world bounds. Returning from
the board selects the exact page, without specifying a page scroll position.

## Future native adapter

1. Build membership from the validated library snapshot and a separately
   verified board registry. That registry is still needed. Omit missing,
   ambiguous, deleted or unreadable entries. Never reuse IDs or derive
   ownership from a link. Keep link metadata inside trusted app storage.
   The codec validates structure and bounds, without authenticating bytes.
2. Keep one resolver per writer on the main actor. Capture the mounted source
   with the action and supply fresh current state to begin. Rotate session IDs
   on every mount, even A → B → A. Use a monotonic ink revision and only a
   successful durable acknowledgement for that exact surface and session.
   Pass nil for pending, failed or unknown durability. Handle saving separately.
3. Prepare the destination read-only while leaving the writer intact. Confirm
   actual ownership and loaded identity. For a board, verify that the complete
   visible frame fits at the requested center with the chosen size and scale.
   Pass nil on load failure or an unrepresentable camera. Never clamp to a
   different point, create blank ink, or echo the request as proof of a load.
4. Supply the actual loaded destination and fresh membership and source to
   finish. Commit only a returned route synchronously before yielding, rotate
   the session, and preserve the current writer on nil. Cancel on input,
   lifecycle changes, membership invalidation or abandonment. A late completion
   cannot consume a newer preparation. A broken link should leave focus on its
   control and announce that its destination is unavailable.

The two-process test uses real LibraryStore actions, synthetic board ownership
and inert ink sentinels. It checks exact coordinates, reverse routing, stale or
dirty state, wrong loads, deletion and malformed metadata. File comparison
covers the entire fixture. Native camera application, writer transitions,
PencilKit persistence and accessibility still require mounted iPad tests.
