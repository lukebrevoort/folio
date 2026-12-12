# Optional native selection feedback

This adapter is dormant. No entry point, device detection, generator, gesture or persistence change is included. The current write reply cannot establish whether the visible selection changed. Keep the adapter disconnected until structured acknowledgements are available.

## Future host boundary

- Construct `FeedbackPath` from confirmed capability on the current input path, confirmation that the system did not already handle the action, explicit enablement and a confirmed unmuted state. Defaults suppress feedback. Recheck at completion. Cancel on disablement, dismissal, transport failure, supersession or unrelated navigation, including leaving and returning to the same page.
- **Toolbar.** Follow the [merged policy](../README.md). Use the original mount, command and page. Supply normalized RGB and effective widths from the previous and successfully persisted pen. Pass nil on failure and identify retries. A muted, disabled, unsupported or system-handled path withholds the eligible field. Deliver the encoded receipt to Exact's matching completion action and pass current eligibility there too. Exact alone requests the toolbar tick. Never call a separate native generator for that receipt.
- **Pages.** Keep one `PageSelectionFeedback` per mount. Only arm an admitted explicit page selection with a strictly increasing positive command. Pass canonical source and destination IDs scoped to the notebook. Call finish after durable selection and visible activation, supplying the actual previous page, the committed destination (nil for refusal or failure) and current active page. A matching terminal result consumes the request. On retries, startup, passive refresh, or preview, do not arm. The injected main-actor sink defaults to silence. Supply at most one selection request there and never issue a second Exact command for the same page change.

## Verification

Run `EXACT_ROOT=/path/to/pinned/exact bash tests/native-feedback/run.sh` with the [pinned tools](../../docs/verification.md) and Swift. The mock counts page requests. The script serializes Swift toolbar receipts, projects the fields in Contract order into a temporary fixture and runs the unmodified policy with Exact's Rust runner. Replays must produce zero new commands. This bypasses the live transport.

After attaching on iPad, compare command counts with felt ticks on each supported input path. Confirm one subtle tick after a changed swatch, committed width and successful page change. Check no extra feedback on same selection, width preview, failed save, canceled switch, system-handled gesture, muted or disabled feedback and unsupported hardware. Verify visual selection and next-stroke behavior remain correct with feedback off. Record device, Pencil model, input path and settings. A mock or Simulator result cannot establish tactile delivery.
