import { expect, test } from "bun:test";

// Prototype over normalized input facts. No UI or PencilKit recognizer uses it.
function shortcut(input, state) {
  if (input.kind !== "finger" || input.cancelled || input.panOrPinch
      || input.assistiveOrText || state.strokeInProgress || input.travel > 8) return null;
  if (input.target === "undo-control" && input.contacts === 2 && input.taps === 1
      && input.duration <= 220 && input.contactSeparation <= 80 && state.canUndo) return "undo";
  if (input.target === "palette-control" && input.contacts === 1 && input.taps === 1
      && input.duration >= 500 && !state.paletteOpen) return "open-palette";
  return null;
}

function selectionFeedback(previous, next, commit, lastFeedback) {
  if (!commit.ok || !commit.id || commit.id === lastFeedback
      || !commit.supported || !commit.enabled || commit.systemFeedback
      || (previous.color === next.color && previous.width === next.width)) return null;
  return commit.id;
}

const state = { canUndo: true, strokeInProgress: false, paletteOpen: false };
const undo = {
  kind: "finger", target: "undo-control", contacts: 2, taps: 1,
  duration: 150, contactSeparation: 40, travel: 2,
};
const hold = { ...undo, target: "palette-control", contacts: 1, duration: 550 };

test("one deliberate two-finger tap requests one undo while history is available", () => {
  expect(shortcut(undo, state)).toBe("undo");
  expect(shortcut({ ...undo, taps: 2 }, state)).toBeNull();
  expect(shortcut({ ...undo, contactSeparation: 81 }, state)).toBeNull();
  expect(shortcut(undo, { ...state, canUndo: false })).toBeNull();
  expect(shortcut(undo, { ...state, strokeInProgress: true })).toBeNull();
});

test("stationary hold opens the toolbar palette once and leaves canvas and other input alone", () => {
  expect(shortcut(hold, state)).toBe("open-palette");
  expect(shortcut({ ...hold, duration: 499 }, state)).toBeNull();
  expect(shortcut(hold, { ...state, paletteOpen: true })).toBeNull();
  for (const ignored of [
    { travel: 9 }, { cancelled: true }, { panOrPinch: true }, { assistiveOrText: true },
    { target: "canvas" }, { kind: "pencil" }, { kind: "palm" },
    { kind: "pencil-barrel-double-tap" }, { kind: "pencil-squeeze" },
  ]) {
    expect(shortcut({ ...hold, ...ignored }, state)).toBeNull();
    expect(shortcut({ ...undo, ...ignored }, state)).toBeNull();
  }
});

test("selection feedback requires a new successful supported commit", () => {
  const before = { color: "#23272c", width: 3.35 };
  const after = { ...before, width: 6.2 };
  const commit = { id: "1", ok: true, supported: true, enabled: true, systemFeedback: false };
  const emitted = selectionFeedback(before, after, commit, null);
  expect(emitted).toBe("1");
  expect(selectionFeedback(before, after, commit, emitted)).toBeNull();
  expect(selectionFeedback(before, before, commit, null)).toBeNull();
  for (const ignored of [{ ok: false }, { supported: false }, { enabled: false }, { systemFeedback: true }]) {
    expect(selectionFeedback(before, after, { ...commit, ...ignored }, null)).toBeNull();
  }
});
