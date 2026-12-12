# Paper picker

[`picker.contract`](../../Paper/picker.contract) exports a controlled Exact component for one page. Supply
`templateId`, `disabled` and a `choose(id)` action. The page owner supplies the
current ID after accepting a change. The component neither stores a choice
nor emits a callback when its props change. Missing metadata can be passed
as an empty string. Unknown IDs display Blank without a write. The four
IDs match [PaperTemplate](../../Paper/Paper.swift).

The strip uses four 64 × 70 pt minimum targets with 6 pt gaps. Each choice
has a miniature sheet, a visible name and a pressed state. A short underline
distinguishes the selection independently of tint. Allow the strip to wrap
when the available width is below 274 pt.

With the [pinned tools](../../docs/verification.md) and an absolute EXACT_ROOT,
run `bash tests/paper-picker/run.sh portable`. This compiles a temporary app,
replays the Contract scenarios through Exact, and checks labels, pressed and
disabled properties, node stability, bounds, wrapping and callbacks. The
runner uses monospace metrics and dispatches by node ID, including one
deliberate press while disabled.

On a development Mac run `bash tests/paper-picker/run.sh ios`. The fixture
stages the existing synthetic paper sample and holds two transient page
choices. Verify the four sheets behind the orange stroke, tap targets, light
and dark contrast, VoiceOver announcements and focus, text scaling, and
rotation in the iPad host. The 192 pt case models a narrow container. No
production picker, notebook persistence or ink edits are wired here.
