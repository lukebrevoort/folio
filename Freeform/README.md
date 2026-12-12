# Freeform board camera

This is a portable Swift policy for a future, explicitly created board. Run
`bash Freeform/Tests/run.sh` with Swift 6.2 or later. The fixture uses a fresh
temporary directory and synthetic data. The app has no new entry point.

## Mount plan

1. Give a freeform board its own UUID and directory outside the paged store.
   Open it only from an explicit board action. Never infer the mode from
   existing files. Keep finite page selection, swipe and zoom unchanged.
2. Let one native owner track the board, mount generation and camera. Use a
   bounded local drawing surface with stable world origins for ink chunks.
   Keep editable stroke archives in local coordinates. Subtract the camera
   center before scaling. Never apply camera transforms to stored ink.
   World coordinates use 64-bit points with positive Y down. The entire view
   must fit within ±2³⁰ points per axis at 1/16× through 32×. Reject a sample
   outside those limits and keep the last valid frame.
3. Use direct-touch pan and pinch from one native scroll owner. Capture the
   initial centroid and camera once, then pass the current centroid and
   absolute zoom to `moving`. Cancel on Pencil contact, settling, rotation
   or mount change. Ignore callbacks from old sessions. Preserve center on
   resize. Expose independent accessible pan, zoom and return-to-origin
   actions through the Exact host. Do not turn a page on a board.
4. Persist only settled cameras. The 85-byte v1 record includes an ASCII
   header and board UUID followed by three big-endian binary64 values
   (center X, center Y, scale). Supply the current view size when reopening.
   Bound reads to the record length plus one byte. Refuse invalid records
   and retain their bytes. Never default over a failed load. The codec
   checks structure and ranges, not arbitrary in-range bit corruption.
5. Instantiate one `FreeformCameraCommit` per successful open on a serial
   background owner. Bind each request to its original owner and ticket.
   Discard queued work on close. Drain accepted I/O before reopening.
   Replace only that board's camera file atomically. On failure keep the
   candidate pending outside the owner and explicitly retry or discard it.
   A successful camera write says nothing about saved ink or power-loss
   durability. This seam supplies no locking across processes.
6. For export, pass one board's stroke-inclusive world rectangles after
   accounting for caps, width and effects. Empty marks contribute nothing.
   The plan rounds outwards on a fixed 1, 2, 4 or 8 pixels/point grid,
   independent of the camera. Translate by the negative crop origin before
   scaling. Refuse empty, invalid or oversized crops. Bounds are 8192 pixels
   per side and 16,777,216 pixels total. The renderer must budget memory
   separately. No rasterization or file export is mounted here.

## Native acceptance still required

On iPad, measure Pencil contact to first visible ink and frame times during
large pans, focal pinches and rapid transitions between writing and navigation.
Check palm rejection, cancellation, undo, alignment at large positive and
negative coordinates, rotation, Split View, background save, low disk and
relaunch. Compare a fixed crop before and after camera motion. Verify a
paged notebook still opens with identical bytes. The portable checks exercise
camera math and the commit boundary only. They cannot validate device latency,
PencilKit precision, editable chunk storage or iOS file protection.
