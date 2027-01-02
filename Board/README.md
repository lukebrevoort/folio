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
