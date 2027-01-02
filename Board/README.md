# Board foundation

Open Library → Boards → New board. Choose Draw or a color for a stroke. Pan drags the view.
Move starts on the topmost stroke within nine display points of the ink. Drag Frame to crop
and use Export PNG or Cancel. Tap the minimap to jump. Fit includes all strokes, Origin
restores the initial view. The toolbar uses labeled icons at compact widths.

## Invariants

- Version 1 uses a UUID file under folio-boards in app data. No notebook catalog writes,
  page migration, shared undo stack, links or page gestures. Unreadable files stay in place.
  Each save checks the file ID and revision under an exclusive writer lock and atomically
  replaces one file. An outstanding save cannot replace newer live marks. Leaving waits
  for acknowledgment. Retry repeats a failed save and never overrides a stale revision.
- Screen position equals half the view size plus (world point minus center) times scale.
  World axes increase right and down. Each center and stroke sample lies within ±32768.
  Zoom spans 1/1024 to 16 and preserves the touched world point unless center clamping
  intervenes. Minimaps project the union of viewport and ink, independently of zoom bounds.
- Stroke IDs survive moves. Camera changes never transform stored points. Interrupted drags
  have no committed effect. History holds 32 in-session edits. Ink is fixed-width and editable
  by stroke. Maximums are 4096 marks, 100000 points, and 16 MiB per file. PNG uses paper
  and ink only, clipped to the selection at up to 3 pixels per world unit and 2048 pixels
  on the long side. The grid, selection, and minimap are display aids.

## Reproduce with synthetic inputs

Run `bash Board/Tests/check.sh` for storage and geometry, plus decoded PNG checks on Mac.
For offscreen macOS SwiftUI snapshots set d to a fresh temporary directory and run
`swiftc -j 1 -swift-version 5 Board/*.swift Board/Tests/WorkspaceCheck.swift -o "$d/view" && "$d/view" "$d"`.
Use the primary Library harness with a fresh synthetic store, the full paper/thumbnail
host and compiled app, passing `node Library/Tests/entry.mjs "$writer" unused "$out" "$site" '' boards`.
This verifies the real Library boundary and injects the native close event. It does not
drive UIKit. Check on iPad separately with disposable data including pinch interruption,
stylus contact, file picker cancel/export, termination after save and notebook return.

## Linked frames

Use Frame → Link page, choose a notebook and page, then tap the card in Pan mode.
Linked pages also lists overlapping and offscreen cards. Locate fits their Board
region. Unlink changes only the Board, and Undo restores the reference.
The writer's Back to board action uses the normal saved Library transition.
The return is scoped to the current app session. Closing the Board list ends it.

A link records its own UUID, the notebook and page UUIDs, and a positive rectangle
in Board coordinates. The frame is a Board region pointing to a whole notebook
page. No notebook thumbnail, title, ordinal, archive or crop is copied.
At most 128 cards are permitted. A Board first saved with links uses format 2
so a version 1 reader will refuse to replace unknown data. Existing files stay
in version 1 until linked. PNG export still includes only ink and paper.

The shelf supplies current titles, order and availability. Missing, trashed or
unreachable entries have no open action. A jump rechecks the saved Board snapshot,
Library visit, filing state, and parked-page grant. It opens the advertised
position under the writer fence, then selects the requested UUID before publishing
the writer. A refused second hop attempts the normal return to Library. Neither
refusal nor missing content initiates a creation. Normal navigation can update
last-open position. Source drawing bytes must remain unchanged.

Run `bash Board/Tests/links.sh` for model and real WriterNavigation tests, including
a separate-process reopen. For the primary synthetic handoff, compile the normal
PDF test host with the additional Swift arguments `-D BOARD_ROUTE_TEST Board/BoardModel.swift`
and run the Library command above with `linked` instead of `boards`. This injects
a synthetic card at the module boundary. Verify the picker, card activation,
interrupted ink, link return and file picker separately on iPad.

## Precision ink

Choose a color, then tap Ruler in the header. Line previews a straight segment.
15° snap is off initially and toggles independently. Adjust shows endpoints of
two-point lines. Drag a handle to move that end while keeping the opposite end,
color and stroke ID. Tap Freehand or the ruler icon to leave and clear snapping.
Pan, Move, Frame and the color palette return in the same toolbar space.

No tool mode is saved. Lines use the existing two-point stroke representation,
including after reopen. Adjust cannot convert curves or dots. A drag must travel
four display points and leave at least four display points of line. Endpoints
within 16 display points are eligible, nearest first and topmost on a tie.
Snap uses a world-space ray cropped to the first Board edge. Pinch, cancellation
and viewport changes invalidate the contact. The angle badge and handles do
not appear in an export.

Run `bash Board/Tests/precision.sh` for geometry, hit testing, cancellation,
history and persistence. The existing workspace rendering command now captures
the standard toolbar, ruler and adjustment at both widths. Physical touch
arbitration must be checked separately.

## Reusable objects

Frame whole strokes and choose Objects. Duplicate on board starts a one-off preview.
For reuse, enter a name, save, then choose the tile here or from Objects on another Board.
Drag to position the dashed preview. Cancel leaves the Board untouched. Place adds one
independent group and activates Move. Adjust edits individual straight endpoints.
Undo and Redo apply within the current editing session. Reopening retains placed vectors
and group identities. Frames exclude page links and refuse partial groups.

The shelf stores immutable UUID-named .folio-object snapshots under folio-boards,
limited to 256 strokes, 12,000 points and 2 MiB each. No external reference is needed
to draw or edit a placed copy. Unreadable entries are counted and left in place.
Placement uses Board format 3 so older readers cannot discard group identity.
Existing v1 and v2 Boards require no migration to open or save framed ink to the shelf.

Run `bash Board/Tests/objects.sh` for placement, cancellation, grouped editing,
history, source isolation and a second-process reopen using disposable local data.
