# Folio performance capture

Run the reporter in managed Linux Cloud with Python 3.10+. It reads one JSON capture, reports the results, and preserves the raw events in the output. The approval runner in [verification](../README.md) remains the functional verification entry point. Compile time, CI job duration, and Simulator preparation time are separate from app performance.

```sh
private=$(mktemp -d)
python3 verification/performance/report.py verification/performance/synthetic.json \
  > "$private/synthetic-report.json"
python3 -B -m unittest discover -s verification/performance -p 'test_*.py' -v
```

The checked-in fixture contains invented events. Its `folio_sha` and `exact_sha` identify the protocol's source references. The fixture supplies no app measurements or baseline. Store actual device traces and reports privately.

## Capture one workload and build at a time

Set `schema` to `1`. Each file contains `capture` metadata and a list of `sessions`. Keep the source, Folio SHA, Exact SHA, device, OS, build, and workload fixed across the sessions in one file.

| Capture field | What to record |
| --- | --- |
| `source` | `synthetic`, `simulator`, or `physical`. |
| `folio_sha`, `exact_sha` | Full source SHAs corresponding to the build. |
| `device`, `os` | Model and OS build. For Simulator, include the simulated model, runtime, and host model, OS build, and Xcode version. |
| `build` | The `identifier` of the measured binary or build record and its `configuration`. Include the artifact hash or another stable build identifier in `identifier`. |
| `workload` | The initial page and stroke counts, input method, online or offline state, measurement conditions, iteration counts, and any video frame rate. |
| `memory` | Optional sampler `basis`, nominal `sample_interval_ms`, and quiet `settle_ms`. Required for memory events. |

Use a unique `id` for each session. A session has `clock` and `events`. Use `monotonic` for app timestamps from a single process. Use a new session for each launch or reopen. Use `video` for a physical first-ink recording, with times from the same video stream. Use `synthetic` for every session in a synthetic capture. Each event carries an unsigned integer `at_ns` relative to that session's origin. Capture timestamps at their source, buffer the events in memory, and export in timestamp order after the workload. The reporter never subtracts timestamps from different sessions or clocks.

## Time and match operations

The source anchors below describe the current [integrated writing candidate](https://github.com/lukebrevoort/folio/tree/7e37d81e3ac62c78ed16a4502d13ec497a523356). A future native producer can emit events at these points as a side effect of existing behavior. The reporter and fixture run without the native producer.

| Metric | Begin capture | Bind target and record completion |
| --- | --- | --- |
| `cold_launch` | First in-process timestamp before host or notebook initialization. Confirm the previous process exited. | Bind the active page and loaded revision after `InkNotebook.resume`. End when that canvas is mounted and input is enabled. This measures cold process startup. |
| `open_page` | Page selection action at host dispatch, before the work enters `FolioInkModule.later`'s queue. Include the requested page. | Bind the requested page and the loaded revision through `InkPages.open`. End when that page's canvas is mounted and input is enabled. |
| `new_page` | New Page action at host dispatch. Include the previously selected page. | Bind the new page identity published by `InkNotebook.create` at revision zero. End when the new canvas is mounted and input is enabled. |
| `stroke_save` | Timestamp the PencilKit callback that leads to a changed captured archive. Carry that timestamp and page through `InkSurface.capture` and `FolioInkModule.edited`. | Bind the exact `InkPages.Edit` to its `PendingPageSave` revision in `InkPages.persist`. End only after `PageStore.commit(save)` returns true for that ticket. |
| `reopen` | First in-process timestamp after a full relaunch against the independently read latest save. Include the page and revision recorded independently before quitting. | Bind the recovered page and revision. End when the matching canvas is mounted and input is enabled and the restored editable archive matches the expected fixture. |
| `first_visible_ink` | First video frame showing physical Pencil contact. Include the page. | End at the first frame visibly showing the corresponding ink on that page. Only physical video samples and explicitly synthetic fixtures are accepted. |

For launch, open, create, and reopen, evaluate readiness on the main actor after the native view has the selected page's decoded drawing installed. Require the current window attachment, visibility, nonzero bounds, matching requested and selected page, and `canvas.isUserInteractionEnabled` after the input lock clears. In the current code, `canvasMounted` covers the view attachment check and `updateInput()` applies the lock state. An Exact bridge reply alone can precede those conditions. Observe both on the same clock as the start. Keep later bridge-only start times out of the full page-action series.

For save, pair the callback with the commit result using the edit ID and immutable page/revision ticket. Each ticket belongs to one trial in its session. A callback whose archive was unchanged contributes no trial. A staged edit replaced before its own write acknowledges has outcome `superseded`. A previous revision that completed its own commit is a completed trial for that revision. Record a write exception as `failed` and keep it out of percentile calculations. A later retry stays separate from the original callback trial. The completion measures Foundation's atomic file-write acknowledgement. Reopen checks process-relaunch recovery separately. Power-loss durability has no measurement in this protocol.

A callback, screenshot from a headless fixture, or input injection timestamp does not establish physical first-ink latency. A physical trace needs contact and visible ink timestamps from one recording, with its frame timing and reference recorded privately.

## Event reference

All latency events share `id` within the session and carry `at_ns`.

- `event: "begin"` carries the `metric`. It also carries `page` for `open_page`, `new_page`, `stroke_save`, `reopen`, and `first_visible_ink`. `reopen` adds the expected `revision`.
- `event: "target"` carries the independently resolved `page` and integer `revision`. Emit one before a completed operation, except for `first_visible_ink`, which uses the page from `begin`.
- `event: "end"` carries `status`. For `completed`, include the observed `page`, `revision`, and `signal`. Use `input-ready` for cold launch, open, and create, `atomic-write-ack` for save, `input-ready-and-archive-matched` for reopen, or `visible-frame` for first ink. Omit `revision` for first ink. For `failed` or `superseded`, provide `reason`. A missing end is `unfinished`.
- `event: "memory"` carries `at_ns`, integer `bytes`, and `phase` of `baseline`, `active`, or `settled`. Take one baseline at idle, sample during the specified workload, and take a final active sample at the end of the workload. Take one settled sample after the recorded quiet interval. Keep the sampler and accounting basis constant. Sampled peak is the largest recorded footprint from baseline through settle. Retained delta is settled bytes minus baseline bytes. An incomplete window contributes no memory sample to either percentile.

The reporter emits classification, per-metric outcome counts, sample size `n`, median, nearest-rank p95, trial outcomes, and the full raw capture. Only completed, correctly matched trials enter the distributions. A completed record with the wrong page, revision, or signal counts as a failure. Use raw durations and sample counts when interpreting a small series. Exit 0 means the reporter parsed the trace and produced a report. Exit 2 means the trace was structurally invalid.

## Paired reopen evidence

A schema 1 reopen can parse successfully but lack evidence. Inspect the trial status and
`summary.reopen`. An otherwise completed reopen without the chain below becomes
`not_measured`, with a reason and no duration. Its raw observations remain available
for diagnosis. The count appears in `counts.not_measured` and contributes nothing to
`n`, median or p95. The original synthetic fixture illustrates this legacy case.
Existing failures, unfinished trials and unrelated metrics retain their classifications.

For a measured pair, order the two process sessions consecutively in the same capture.
Use a unique process-instance ID for each session. Keep each clock local.

1. In the first process, serialize the edits to the page. Every save trial for that
   page must complete, with strictly increasing timestamps and acknowledged revisions.
   On the latest completed `stroke_save` end include `archive_sha256`, the lowercase
   SHA-256 of the exact ink bytes in the ticket whose atomic commit returned true.
2. After the final event, independently read the stored record from disk without using
   the writer cache. Record a session field `disk_read` with exactly `at_ns` (writer
   clock), `page`, `revision` and `archive_sha256` of its stored ink bytes.
3. Confirm process exit externally. Start a fresh process in the same container and set
   its session field `previous_process_exited` to the exited writer session ID.
   The first three events must be the ordered reopen begin, target and end. Include
   `archive_sha256` on that end from the recovered bytes actually decoded for the
   editable canvas. Never hash a re-encoding or copy the expected digest into an observation.

See `test_reopen.py` for an invented pair and negative controls. The reporter checks
consistency. It cannot attest process exit, probe placement, file provenance or physical
input. Keep synthetic results out of device reports, review native provenance independently
and retain rejected attempts alongside sample counts. Exit 0 still indicates parsing only.
