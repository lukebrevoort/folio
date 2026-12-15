# Turning finite pages

This draft is a decision helper only. The mounted app remains unchanged. Keep Pages for management and expose labeled Previous page and Next page buttons for users who cannot swipe. Both buttons must use the same save and selection checks. Leave VoiceOver navigation gestures to the system.

## Host contract

- Own one `PageSwipe` on the main actor. Wrap the original `InkPages.Edit` in a `PageSwipeEdit` value with its selection session captured at edit creation. Forward the edit’s own page ID and preserve its identity through acknowledgment. Never relabel an old edit with the current session or page. Pass the current notebook's ordered page IDs and the actual finite `PaperViewport`. Issue a fresh session UUID on every selection or remount, even A → B → A. Never infer saved state from a stale UI snapshot.
- At direct finger down on paper call `begin`. Only pass true for one direct contact. Keep the returned token with that contact. Neither Pencil nor indirect input qualifies. Set `pencilIdle` from the existing stroke and settling gate. Require no tracking pan, deceleration, pinch or competing navigation, and zero available horizontal scroll range. A zoomed canvas at a scroll edge still has range.
- Call `cancel` immediately on any interruption, including leaving paper, a second contact, Pencil activity, pinch, pan, layout change, competing navigation, dismissal or loss of focus. This includes transient conflicts that clear before release. Never restart from remaining touches. On normal release call `release` once with fresh state and view-local points. In this left-to-right prototype, left goes forward and right goes back. Provisional thresholds are at least 64 points and strictly more than twice the vertical displacement. There is no velocity shortcut or wrap. The default policy stops at both ends.
- Supply `.saved(nil)` for a clean initial page, then `.saved(edit)` only for the latest acknowledged edit with no pending writes. Use `.blocked` for busy, failed or uncertain saves. Use `.needsCommit(edit)` only if the existing save owner can identify and commit that exact draft. On `.requestCommit` stay on the page. Resolve once via `complete` using that token, the actual committed edit or nil on failure, and fresh context. Cancel on a newer edit or selection. Never subscribe a swipe to a later retry. If the owner cannot provide this proof, refuse and require a fresh gesture after saving.
- `.open(id)` permits a single immediate handoff to the existing page-opening owner. Serialize it with ink capture and recheck source session, latest edit and destination at selection time after any await. The helper neither switches pages nor saves ink. An acknowledged store commit provides no additional power-loss guarantee.

## Last-page creation

The existing `WriterViewport` stays on the default policy. A host with a serialized page publisher can opt in with `PageSwipe(allowCreation: true)` once per selection. Only a forward release on the last fitted page can return `.requestCreation(after:token:)`. A dirty page must first produce an exact save acknowledgment. Repeated attempts while that save is pending cannot replace it. Continue to cancel interruptions and report a failed save with `complete` even if the host already shows a blocked state.

Consume each creation request once. Recheck the session, current edit, ordered IDs and final source ID under the same ownership before appending one blank page. Report `finishCreation(token, published: false)` only for definite nonpublication. A fresh swipe may then retry. If the outcome is unknown, keep the request locked while reconciling the notebook. After confirmed publication report `true`, retire this owner and start a fresh selection. Cancellation cannot undo an issued append. This helper does not allocate a page ID or write storage.

## Review

Run from the repository root

```sh
check=$(mktemp -d)
for name in PageSwipeCheck FinalPageSwipeCheck ViewportCheck; do
  swiftc -module-cache-path "$check/cache" -swift-version 5 -warnings-as-errors \
    Viewport/*.swift "Viewport/Tests/$name.swift" -o "$check/$name" && "$check/$name" || exit 1
done
```

After integration, use `EXACT_ROOT=/path/to/exact bash scripts/run-ios.sh` on a development Mac. In Writing paper check first, middle and last pages, cancellation, rotation, margins, a failed save followed by retry, and switching notebooks during a save. Count opens and verify IDs and editable ink on reopen. On iPad verify one-finger release in both orientations, palm and Pencil contact during swipes, pinch and two-finger pan at fit and zoom, system edge gestures, and accessible buttons with VoiceOver. Verify no extra stroke, duplicate navigation, delayed page jump or accidental turn. Simulator finger drawing needs separate arbitration before mounting this helper.

For a combined build with creation enabled, start with two distinct synthetic marked pages. Hold the final page's save, repeat forward swipes, refuse it and confirm zero appends. Save on a fresh swipe, repeat during publication and require exactly one new blank page after the original two. Reopen and compare ordered IDs, both originals’ ink and the new selection. On physical iPad also verify that a zoomed drag pans even at the edge, with zero appends. Record simulator and device results separately.
