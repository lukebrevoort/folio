# Interrupted erase regression

Run on Linux with Swift 6.1.2 in Swift 5 mode. The script uses the inert, byte-per-stroke
host from public PR #99 and a fresh temporary notebook for each trace. Fetch the pinned
object once if missing. No network is used during the checks.

```sh
git fetch --no-tags origin 97221dc17d1eb1991514cd3d296ba28126d26bad
bash verification/erase-settlement/check.sh writer
bash verification/erase-settlement/check.sh writer99
bash verification/erase-settlement/check.sh preview
bash verification/erase-settlement/check.sh replacement
```

* `writer` exercises the checkout's FolioInk callbacks, InkNotebook, InkPages and PageStore.
  At `b150fa3` restore after End and restore after a drained save both fail (exit 1).
* `writer99` uses those same four files from `97221dc`. It still fails the drained-save
  restore (exit 1). A clean save or queue turn is insufficient evidence of finality.
* `preview` uses the checkout's writer with an isolated synthetic erase buffer. It must
  exit 0. Only a matching owner completion may supply changed bytes to the live drawing.
  Cancellation, contradiction, premature completion and target changes discard the buffer.
* `replacement` samples a same-page replacement before and after destroying the old
  view. The clean control passes. On `b150fa3`, replacing during a partial erase
  leaves [10, 20] on the new canvas but saves [20] at r5 and loses Redo (exit 1).
  Both cases reopen their single record before any further history command.

Three Pen edits and an Undo prepare revision 4 with strokes [10, 20] and Redo to
[10, 20, 30]. Interruption must leave the record byte-identical and Undo must save
[10]. A real edit consumes exactly one revision and one Undo step. The runner reopens
the drained erase, Undo and final checkpoints in separate processes for history
traces. Failed history traces stop at Undo. Intermediate checkpoints use byte copies and
the last check uses the original directory. Each compares the whole file, decoded
ink, active page and empty new history. One cancellation trace also switches back
to Pen and verifies another write, Undo and Redo.

**Native use remains on hold.** No Apple source issues the required terminal event.
A future owner must isolate speculative bytes from every capture path, identify the
contact and current target, and exclude later restoration before declaring completion.
A falsely issued completion cannot be repaired after saving. This fixture does not
modify the app, implement PencilKit isolation or establish physical callback order.
See the [observation-only probe proposal](PROBE.md) for the separate native question.
