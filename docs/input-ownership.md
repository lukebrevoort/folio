# Input ownership for Folio on iPad

Keep visible Exact controls for Undo, Redo, and the palette in the writing demo. PencilKit and UIKit keep ownership of touches on the canvas. A toolbar-only long press is the first shortcut worth testing. Defer canvas-wide two-finger undo until an independent reviewer can show that it leaves writing, pan, pinch, and system gestures intact.

## Candidate source

This snapshot describes open drafts [#3 at `7e37d81`](https://github.com/lukebrevoort/folio/tree/7e37d81e3ac62c78ed16a4502d13ec497a523356) and [#7 at `46a03ac`](https://github.com/lukebrevoort/folio/tree/46a03acb07e36abd0bf5f369eb505242358e3e3d). The Exact examples below are pinned to `26396c4acb2ac22328b0f72f84af28f460e73c75`. These are source observations. Device behavior needs its own verification.

| Boundary | Candidate implementation | Consequence for the design |
| --- | --- | --- |
| Exact Contract | The entry owns page controls, selected tool, mutation state and save status. Visible Undo and Redo use the current page ID and their respective history flags. The toolbar uses labeled buttons and popovers. The PR #7 slider previews on `input` and commits on `change`. [Entry actions and controls](https://github.com/lukebrevoort/folio/blob/7e37d81e3ac62c78ed16a4502d13ec497a523356/app.contract#L33-L108), [toolbar](https://github.com/lukebrevoort/folio/blob/46a03acb07e36abd0bf5f369eb505242358e3e3d/toolbar.contract#L73-L161) | Keep interaction state and accessible controls in Exact. A shortcut invokes an existing action once. Slider movement remains local to the toolbar until commit. |
| Exact-to-native bridge | `app.ts` sends `{ op, page }` or `{ op, page, tool }` through `native.later`, normalizes `{ ok, error }`, and watches `writing`. The native queue checks page identity and invalidates the resource. There is no command ID, observed revision, or applied/no-op field in this protocol. [Bridge](https://github.com/lukebrevoort/folio/blob/7e37d81e3ac62c78ed16a4502d13ec497a523356/app.ts#L19-L44), [native dispatch](https://github.com/lukebrevoort/folio/blob/7e37d81e3ac62c78ed16a4502d13ec497a523356/modules/apple/FolioInk.swift#L64-L157), [state payload](https://github.com/lukebrevoort/folio/blob/7e37d81e3ac62c78ed16a4502d13ec497a523356/modules/apple/InkNotebook.swift#L109-L125) | Native makes the final eligibility decision. An `ok` reply alone cannot trigger feedback. Empty undo history and unchanged settings can both return success. |
| Ink and viewport | The adapter mounts a `PKCanvasView` with its own undo manager, uses `.pencilOnly` on device and `.anyInput` in Simulator, and ignores callbacks from a replaced canvas. It keeps tool changes off the canvas while the stroke is active and stages changed editable drawing bytes by page ID. There is no Folio pan, pinch, palm, or cancel recognizer here. [Canvas and undo manager](https://github.com/lukebrevoort/folio/blob/7e37d81e3ac62c78ed16a4502d13ec497a523356/modules/apple/FolioInk.swift#L234-L256), [canvas install and delegates](https://github.com/lukebrevoort/folio/blob/7e37d81e3ac62c78ed16a4502d13ec497a523356/modules/apple/FolioInk.swift#L333-L399), [PKCanvasView](https://developer.apple.com/documentation/pencilkit/pkcanvasview) | UIKit and PencilKit arbitrate drawing, viewport gestures where supported, and palm contact. Keep drawing, pan and pinch free of app-added failure dependencies. The extent of pan and zoom in the paper layout needs device verification. |
| Page history and store | A page or history request refuses during tool use or settling. Otherwise native captures the current drawing and locks input while the request runs. Undo/redo and pending edits are page-local. A history edit is put on screen before its disk write, which can fail. Storage issues page revisions and rejects superseded tickets. [Input gate](https://github.com/lukebrevoort/folio/blob/7e37d81e3ac62c78ed16a4502d13ec497a523356/modules/apple/FolioInk.swift#L72-L109), [history dispatch](https://github.com/lukebrevoort/folio/blob/7e37d81e3ac62c78ed16a4502d13ec497a523356/modules/apple/FolioInk.swift#L129-L173), [ink history and saves](https://github.com/lukebrevoort/folio/blob/7e37d81e3ac62c78ed16a4502d13ec497a523356/modules/apple/InkPages.swift#L79-L130), [storage tickets](https://github.com/lukebrevoort/folio/blob/7e37d81e3ac62c78ed16a4502d13ec497a523356/Storage/Sources/FolioStorage/PageStore.swift#L94-L116) | Re-check history at execution. Keep a failed latest edit visible and pending, leave the prior disk revision intact, and let explicit Retry recover it. |
| Shortcut and feedback policy | PR #7 tests a normalized policy for a palette-control hold, a two-finger tap **on the Undo control**, and deduplicated selection feedback. The fixture has no touch, bridge, or haptic integration. Canvas-wide two-finger undo is deferred. [Gesture policy prototype](https://github.com/lukebrevoort/folio/blob/46a03acb07e36abd0bf5f369eb505242358e3e3d/tests/pen-toolbar/gesture-policy.test.mjs#L1-L61) | Treat durations, contact spacing, and travel in the fixture as test inputs. Device recognition and thresholds need independent evidence. |

## Proposed rules and release order

| Input or action | Owner and decision | Fallback or release gate |
| --- | --- | --- |
| Visible Undo/Redo and palette activation | Exact dispatches labeled actions by touch, keyboard, VoiceOver or Switch Control. Use the native active-stroke/settling check even if a history button looks available. A refusal leaves the stroke alone and has no delayed retry. | Baseline. Verify focus and selected/disabled semantics. Leave the system three-finger editing gesture and text-field editing with iPadOS. Any Folio keyboard history shortcut must be scoped away from editable text and use the same native guard. |
| Long press on the palette trigger | Trial only on the trigger. A completed hold while native drawing is idle opens a small Exact `contextPopover` menu with an explicit “Open color palette” action. It may reuse the existing dialog through that action. An ordinary press still opens the palette directly. Suppress the trailing press after a recognized hold. A hold on the paper, slider, editable text or other controls has no Folio shortcut. [Exact context menus](https://github.com/expo/exact/blob/26396c4acb2ac22328b0f72f84af28f460e73c75/docs/contract-for-agents.md#L7117-L7141) | First optional shortcut after the baseline passes native QA. Keep the visible tap alone if the host cannot confirm drawing is idle, if both actions fire, or if the menu disrupts drawing or assistive navigation. |
| Two-finger tap anywhere on paper | Keep disabled. It overlaps with the start of a pan, pinch, a resting hand, and assistive or system gestures. The PR #7 variant on the Undo control would be a separate surface experiment. It adds little over the existing button. | Require a separate decision and physical evidence before adding any canvas recognizer, even behind an experiment switch. Avoid failure dependencies or touch cancellation on PencilKit's drawing, scroll, or zoom recognizers. [UIKit gesture coexistence](https://developer.apple.com/documentation/uikit/uigesturerecognizerdelegate) |
| Cancelled touch, palm, Pencil controls, or viewport motion | A cancelled, moved, multi-contact or interrupted toolbar hold has no effect. A pointer exiting the trigger, loss of focus, app deactivation, or a page/canvas replacement abandons an armed shortcut. Leave pen input, palm handling, and platform Pencil double-tap or squeeze with UIKit and PencilKit. Use Folio's page/history operation only after a new explicit intent. [Pencil interactions](https://developer.apple.com/documentation/uikit/uipencilinteractiondelegate) | Require the same visible outcomes with a shortcut disabled, unavailable or cancelled. Never infer a palm from contact size or reclassify a Pencil event as a finger tap. |
| Feedback after a pen change | Once an explicit color or width change is persisted and acknowledged, Exact may request one `haptic("selection")` in the mutation's `then` action. Match the command and consume its feedback entitlement once. Start with pen changes only. Opening a palette, scrubbing a preview, selecting the current color or width, changing recents alone, failure, retry, and resource refresh stay silent. Skip app feedback if the platform already provides it for that same action. [Exact completion action](https://github.com/expo/exact/blob/26396c4acb2ac22328b0f72f84af28f460e73c75/docs/contract-grammar.md#L907-L926), [iOS feedback implementation](https://github.com/expo/exact/blob/26396c4acb2ac22328b0f72f84af28f460e73c75/host/apple/Sources/ExactKit/Affordances.swift#L271-L294) | Add only after structured acknowledgements are verified and a supported device confirms a single pulse. Skip on unavailable or disabled feedback, when suppression cannot be established, and on non-iOS surfaces. Use the same selected label, width value and error state everywhere. |

## Proposed command and acknowledgement

- Keep raw input native and send only a recognized intent. For a delayed or shortcut-triggered history command, capture the command ID, target page UUID, and an opaque native token for the selected mount and current edit at intent time. A page UUID alone would accept a stale request after A → B → A. The edit token changes when a new archive is staged, including while the last durable revision is unchanged. Store revisions remain native `UInt64` values. If an observed revision crosses the bridge, use a decimal string.
- Re-check mounted identity, active page, token, stroke/settling state and available history in the native queue immediately before changing history. Refuse a page or history request arriving mid-stroke immediately, even if the stroke would finish before the queue reaches it. A pen-setting change may commit during a stroke and applies on the canvas only after the current tool sequence ends. Serialize effectful actions and keep the command outcome keyed by session and command ID so a duplicate can return the same reply. A stale or superseded acknowledgement cannot repaint another page or provide haptics.
- Return a structured result with command ID, target page, outcome, and the resulting durable revision when relevant. `applied` means a committed change. `no-op` means equivalent settings or no eligible history. `refused` covers stale identity and busy input. `failed` can include a visible pending edit when storage rejected an undo/redo save. Make the visual pen change explicit so updates that only reorder recents remain silent. A pen-setting commit does not advance the page's ink revision. A no-op or refusal creates no save ticket. Keep the existing `writing` refresh for authoritative state.

```mermaid
sequenceDiagram
    actor Person
    participant Exact as Exact UI
    participant Bridge as TypeScript bridge
    participant Native as PencilKit adapter
    participant Store as Local storage
    Note over Person,Native: Current canvas input stays with UIKit and PencilKit
    Person->>Native: Pencil stroke or viewport touch
    Native->>Native: Drawing and settling gate
    Person->>Exact: Activate a visible control
    Note over Person,Exact: Proposed hold opens a menu
    Exact->>Bridge: Send page-scoped intent
    Note over Bridge,Native: Proposed command ID and history token
    Bridge->>Native: Check current page and input eligibility
    alt Busy, stale or no change
        Native-->>Bridge: Proposed outcome with unchanged revision
        Bridge-->>Exact: Keep state or show refusal, no feedback
    else Eligible change
        Native->>Store: Save history edit or pen settings
        alt Storage failure
            Store-->>Native: Prior disk state remains
            Native-->>Bridge: Failed, ink pending if already visible
            Bridge-->>Exact: Show error or Retry, no feedback
        else Committed
            Store-->>Native: Durable write
            Native-->>Bridge: Applied and revision if relevant
            Bridge-->>Exact: Refresh writing and match acknowledgement
            opt New eligible pen change with supported feedback
                Exact->>Person: One selection pulse
            end
        end
    end
```

## Independent review matrix

Use synthetic pages A and B. Compare the candidate against the same build with the optional shortcut disabled. Record candidate SHA, Exact pin, device/iPadOS and Pencil models, orientation, commands, and expected and observed outcomes. Record touch/cancellation, command ID and outcome, page ID, durable revision, and stroke count or archive equivalence in private evidence. Remove or redact user ink from anything shared.

| Where | Positive case | Negative case and result |
| --- | --- | --- |
| Portable Contract/bridge | Visible actions send a single page-scoped request. Width preview changes immediately and a completed selection commits once. The proposed acknowledgement reducer admits one applied change for the current command. | Unsupported host, failed transport, stale acknowledgement or duplicate command causes no feedback. Cancelled slider or hold sends no command. A→B→A, old edit token, and no history exercise distinct paths. Replayed ack leaves one effective mutation. |
| Portable page state | Add distinct edits to A and B, undo/redo A, reopen, and compare page IDs and archive contents. Simulate failure of the latest write and recover that same latest archive with Retry. | A pending edit supersedes stale work even while its disk revision is unchanged. The prior disk revision survives failure. No-op, refusal, or retry without pending work issues no new revision. Changes to B never alter A's history. |
| iOS Simulator | Run the existing mount, native drag, undo/redo and reopen checks. For any candidate hold, drive a real platform hold on the palette trigger, select the menu row, dismiss, and then activate the tap and keyboard paths. | Short press opens only the original palette. Drag off, pointer cancellation, repeated hold, dismissal, hold on hex text and hold outside the trigger produce no extra intent. A hold must never dispatch a pen edit or undo. Simulator `.anyInput` covers UI routing and storage integration. |
| Physical iPad and Pencil | In portrait and landscape, write a long continuous stroke with a resting palm and rapid short strokes with each of two colors and widths. With Pencil lifted and the drawing settled, Undo exactly one A edit, Redo it, switch to B, and reopen offline. Confirm both styles and page archives by visible ink and revision evidence. | While Pencil is down and again immediately after lift, try Undo and page switch with the other hand. Verify that a refused action never fires later and the stroke finishes once. With the stroke settled, test pan, pinch, two-finger contacts and palm repositioning on paper. Confirm zero accidental undo or haptics, no lost first mark, no delayed, split, dropped or duplicate strokes, and no change to baseline viewport motion. Include left- and right-handed holds, a system interruption, rotation, and Pencil double-tap/squeeze on supported models. |
| Physical accessibility and feedback | Activate the visible controls with VoiceOver, Switch Control, and a hardware keyboard, including when haptics are unavailable or disabled. One acknowledged changed pen selection yields one pulse on supported hardware, with the new tool applying to the next stroke. | Focus remains reachable after a popover and across page changes. VoiceOver touch gestures and the hex field retain their normal behavior. Repeated same selection, a failed save, slider preview, stale reply, and system-handled feedback produce no extra pulse. Record tactile observations separately from the logged requests. |

### Reproduce the existing portable baseline

Use separate clean checkouts at the two source SHAs above and the toolchain in [verification.md](verification.md). With `EXACT_ROOT` pointing to the pinned checkout and Bun 1.4.2 on `PATH`, run the commands below in their respective checkouts.

```sh
# PR #3
bash scripts/check-exact.sh
# PR #7
bun test tests/pen-toolbar/gesture-policy.test.mjs
bash tests/pen-toolbar/run.sh web
```

The PR #3 script compiles the entry Contract, checks malformed-source rejection, parses the native test scripts and runs the TypeScript bridge tests. PR #7 exercises the normalized policy and the toolbar fixture. Extend these entry points for the proposed command/ack tests when the feature exists. [PR #3 portable script](https://github.com/lukebrevoort/folio/blob/7e37d81e3ac62c78ed16a4502d13ec497a523356/scripts/check-exact.sh#L34-L58), [PR #7 toolbar runner](https://github.com/lukebrevoort/folio/blob/46a03acb07e36abd0bf5f369eb505242358e3e3d/tests/pen-toolbar/run.sh#L14-L34)

For page and revision checks, run the [PR #3 Swift ink harness](https://github.com/lukebrevoort/folio/blob/7e37d81e3ac62c78ed16a4502d13ec497a523356/tests/ink/README.md#L15-L25). On Linux, use Swift 6.3 or later and compile the unchanged state tests with a temporary Glibc copy of PageStore. This uses synthetic archive bytes. The macOS form in the harness also opens real PencilKit archives.

```sh
# PR #3 on Linux
check=$(mktemp -d)
sed 's/^import Darwin$/import Glibc/' Storage/Sources/FolioStorage/PageStore.swift > "$check/PageStore.swift"
swiftc -swift-version 5 -warnings-as-errors \
  "$check/PageStore.swift" modules/apple/InkPages.swift modules/apple/InkNotebook.swift \
  tests/ink/InkPagesCheck.swift -o "$check/ink-check"
"$check/ink-check"
```

On a development Mac at the candidate SHA, use `bash scripts/run-ios.sh --smoke` before `bash scripts/check-ipad-ink.sh` and `bash scripts/check-ipad-reopen.sh`. For a proposed hold, use the pinned Exact platform-touch drive with a real timed hold. A semantic `contextmenu` test only exercises the recognized event. Record whether the physical writing and accessibility matrix ran separately. [Native ink runner](https://github.com/lukebrevoort/folio/blob/7e37d81e3ac62c78ed16a4502d13ec497a523356/scripts/check-ipad-ink.sh#L4-L25), [iOS driving recipe](https://github.com/expo/exact/blob/26396c4acb2ac22328b0f72f84af28f460e73c75/docs/recipes/ios-driving.md#L3-L12)

## Short flow for the Site

Exact handles the visible controls and displays the selected page, tool and save status. PencilKit handles the pen and canvas touches. A page-scoped Undo goes through the native stroke and history checks before it changes ink. Optional feedback follows a confirmed pen-setting change. Try the palette hold on the toolbar first and keep two-finger undo off the canvas until physical testing proves it safe.
