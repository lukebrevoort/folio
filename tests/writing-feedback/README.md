# Native feedback handoff

Playback stays off. The receiver never invents origin IDs. The shared writer has no live identity transport or confirmed settings provider yet. The [proposed hookup](mount.diff) applies only in a scratch copy during tests.

## Coordinator insertion points

At `4ce26524ac14b8bbea0dfdf4c145e762a96543d3` run `git apply --check tests/writing-feedback/mount.diff`. Reconcile these points with the zoom and page-navigation branches before applying.

1. **app.contract** adds the session to WritingState and a component counter. Increment immediately before each admitted write in run, chooseColor, addFavorite and chooseWidth. Capture writing.active as the source even for openPage, whose existing page argument is the destination.
2. **app.ts** adds an empty offline session and forwards positive safe integers as canonical decimal strings for saveTool and openPage. Preserve the original arguments on redelivery. Existing retry and untagged operations keep their payloads. A future explicit retry of a tagged write must reuse its identity and send feedbackAttempt set to retry. Do not turn a retry into a new selection.
3. **FolioInk.swift** rotates the session on attach, refreshes state and includes it in both state replies. Admit before queueing, begin just before perform, finish on success, cancel on failure or teardown, and confirm page visibility at canvasChanged. The receiver rejects duplicate, stale, malformed or wrong-source tags before they can cancel newer feedback. Untagged work can supersede feedback. This gate does not deduplicate saves or change their outcome.
4. **run-ios.sh and package-device.sh** stage both feedback sources alongside FolioInk. Keep the separate Exact playback action disconnected.
5. **Settings remain unconnected.** Only a trusted host provider may call updateFeedback for the current mount after explicit enablement, confirmed input support, unmuted state and confirmation that the system provides no tick. Invalidate on settings or input changes. Replacement clears the previous scope. Keep defaults silent until physical verification.

## Verification

With EXACT_ROOT at the pinned checkout and its debug contract compiler built, run `bash tests/writing-feedback/run.sh` and `bash tests/native-feedback/run.sh`. The first script stages the proposed diff, builds the Contract, runs the bridge with mock native calls and compiles the extracted settings and attach/detach methods with injected window and pulse inputs. Without EXACT_ROOT only Swift and shell checks run. The Linux harness substitutes Glibc for Darwin in a temporary PageStore copy.

Apple-target parsing is syntax evidence only. After integration, verify real request identities across replay, app switching, surface replacement and scene changes. On physical hardware compare logged requests with felt ticks for changed pen, width and visible page. Verify no extra feedback on stale, muted, disabled, system-handled, unsupported or failed actions. Confirm visible state, save recovery and ink remain unchanged.
