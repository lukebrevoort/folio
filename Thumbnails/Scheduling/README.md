# Thumbnail admission for Pages

The Pages chooser uses this component through OrganizerPresentation. Run `bash Thumbnails/Tests/scheduling.sh` on Linux with Swift. The test uses the production slot, serial renderer queue, writer and file-backed records. Its draw callback reads synthetic bytes. It checks ordering and cancellation, with no Apple raster or UI timing.

## Writer integration

1. Include ThumbnailScheduler.swift in the same module as CommittedThumbnail.swift. Own one scheduler per OrganizerPresentation. Initialize it with that presentation's source and book. Retire it before invalidating the presentation. A failed initialization should leave the page controls usable without previews.
2. Give the Pages scroller a stable Contract id. In its resize action read `scrollMetrics(id)`, and on scroll use the appended ScrollEvent record. Pass the measured scrollTop, clientHeight and the grid's actual columns to one owner alongside the presentation stamp. Reject stale stamps before calling update. Refresh after initial positioning and column changes. Clear the visible set on missing metrics or close. Do not infer the clamped offset from the selected page.
3. Register each tile once per identity using its existing slot, the original weak current-owner closure, raster callback and image assignment. Retain all existing identity checks in OrganizerTile. Release the returned binding id before reusing the slot or on destroy. Pass metrics separately from the binding so a scroll does not reset every tile. Keep the disabled current button and enabled neighbor buttons unchanged.
4. Retire the old scheduler on selection, revision, paper, book or visit changes. Callbacks must only set the image, without changing ownership synchronously. Owners should capture views weakly. Wait for idle only in tests.

Exact 26396c4 documents scrollMetrics and ScrollEvent in docs/contract-grammar.md. See host/apple/Sources/ExactCore/Bridge.swift for scroll dispatch and ExactKit/InlineGeometry.swift for measured metrics. The row helper assumes the current 8 point top inset, 80 point card, 8 point gap and one to six columns. Change it alongside any layout changes, or supply a complete measured set of visible page IDs.

If the selection is visible, draw it first and then its nearest visible neighbors, breaking ties by page order. If it is offscreen, draw visible cards in document order from the top. A refused draw waits for rebind or reentry. Work already begun may finish before another page starts. Repeated rebinding can starve neighbors. The scheduler never caches an archive or owns a second writer. The slot and writer still decide whether committed pixels can be published.
