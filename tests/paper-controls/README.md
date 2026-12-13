# Compact paper and history controls

With the [pinned tools](../../docs/verification.md) and an absolute `EXACT_ROOT`,
run `bash tests/paper-controls/run.sh`. Set `CARGO_TARGET_DIR` to reuse a private
build directory. The default is a temporary build.

The fixture places the real `PagePaperMenu` and `InkHistory` together. Its
synthetic owner can refuse a change, block the picker, or supply missing and
unknown metadata. A receipt records the number of requests, last page,
session and template, plus the history cursor and each Undo or Redo callback.
The check resolves the trigger and Done targets, then dispatches the choice
handlers directly, including presses a host should suppress.

Exact's monospace layout resizes through 320, 375, 768, 1194 and back to 320 pt
with 16, 20, 24, 32, 33, 42, 48 and 53 pt root text. The fixture enters
large-text mode once at 32 pt. At 320 pt wide the controls share one row
through 33 pt. At 42, 48 and 53 pt Undo and Redo move together below Paper.
Each target must remain in bounds, distinct and at least 44 × 44 pt. The
replay repeats the checks with no active page and with unavailable metadata.

For the open dialog the replay uses Exact's measured block and simulates the
host reporting it below the trigger. It checks the title, visible Done text,
trailing alignment, focus eligibility, option bounds and full content.
The 16 pt root keeps four choices on one row. Adjacent pairs wrap together
into two columns at the larger tested sizes. Captions scale from 13 to 40 pt
and the four standard buttons grow to 134 pt wide. The heading and Done share a
line through 32 pt. At 33 pt the dialog fits but the old Done label clipped,
so the replay checks both the caption and its button independently.

At 53 pt the replay also rotates between 568 × 320, 320 × 568 and both
834 × 1194 orientations in each reading direction. It repeats this with
longer names substituted only in the temporary fixture. The trigger and
options must contain their captions. The popup must fit the viewport and
register as a scroller when its content exceeds the available height.
Removing the height limit or vertical scrolling must fail at 568 × 320.

The closed caption, miniature guides and accessible name follow the accepted
choice. The label for Dots is “Paper, Dot grid”. An unknown ID displays Blank
without a write. Empty metadata shows a status and an empty page or session
disables the menu.

To challenge a passing replay, run this from a clean candidate checkout.
The changed copy must fail on “Paper, Dot grid” even though Blank still passes.

```bash
copy=$(mktemp -d)
git archive HEAD Paper/picker.contract writing-chrome.contract tests/paper-controls | tar -xC "$copy"
sed -i 's/"Paper, Dot grid"/"Paper, Blank"/' "$copy/Paper/picker.contract"
bash "$copy/tests/paper-controls/run.sh"
```

In a fresh copy, removing `flex-wrap="wrap"` from the row containing the
picker must fail at 320 pt with a 42 pt root font. Redo previously ended at
321, 339 and 354 pt for the three largest text sizes. Binding the trigger
thumbnail to Blank must fail on the first accepted Ruled choice. Removing
the dialog header's wrap and Done's shrink guard must fail on Done's text
extent. Collapsing the twelve dots into one position must also fail.

Native verification remains open. On an authorized synthetic writer, check
compact layout in light and dark mode, large text, focus and VoiceOver.
Record the paper popover changing the sheet, closing to the matching title,
and a pen stroke disappearing on Undo and returning on Redo. The fixture
cannot establish host presentation, rendered contrast, touch handling,
PencilKit behavior or persistence.
