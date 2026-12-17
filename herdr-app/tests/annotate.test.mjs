import { test } from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import {
  ordered, isPoint, selectionKey, isAgent, selectedText, clean, itemsFor, withItems, makeItem, addItem, setNote,
  removeItem, removeItems, orderItems, compose, above, parseCommand, ROWS_PER_READ, keyLabel, bindingFor, keyFor,
  parseKeys, actionFor, clampCursor, CARD_ACTIONS, rowLines, countPlaceholders, shouldExpand, resumeCommand,
} from "../mods/annotate/lib.js";

const cells = (text) => [...text].map((ch) => ({ text: ch === " " ? "" : ch, wide: false }));
const screen = (rows) => (from, count) => ({ total: rows.length, rows: rows.slice(from, from + count) });
const row = (text, wrapped = false) => ({ cells: cells(text), wrapped });
const sel = (r1, c1, r2, c2) => ({ start: { row: r1, col: c1 }, end: { row: r2, col: c2 } });

test("ordered puts the earlier endpoint first", () => {
  const [a, b] = ordered(sel(3, 5, 1, 2));
  assert.deepEqual(a, { row: 1, col: 2 });
  assert.deepEqual(b, { row: 3, col: 5 });
  assert.deepEqual(ordered(sel(1, 4, 1, 2))[0], { row: 1, col: 2 });
});

test("isPoint and selectionKey", () => {
  assert.equal(isPoint(sel(2, 3, 2, 3)), true);
  assert.equal(isPoint(sel(2, 3, 2, 4)), false);
  assert.equal(selectionKey("t3", sel(1, 2, 3, 4)), "t3@1,2,3,4");
});

test("isAgent checks the agent list", () => {
  assert.equal(isAgent([{ address: "t1" }, { address: "t4" }], "t4"), true);
  assert.equal(isAgent([{ address: "t1" }], "t9"), false);
});

test("selectedText cuts the first and last rows at their columns and pads the start", () => {
  const read = screen([row("hello world  "), row("second line"), row("third row")]);
  assert.equal(selectedText(read, sel(0, 6, 2, 4)), "      world\nsecond line\nthird");
});

test("selectedText handles a reversed selection", () => {
  const read = screen([row("abcdef")]);
  assert.equal(selectedText(read, sel(0, 4, 0, 1)), " bcde");
});

test("selectedText joins soft-wrapped rows without a newline and keeps their spaces", () => {
  const read = screen([row("the quick ", true), row("brown fox")]);
  assert.equal(selectedText(read, sel(0, 0, 1, 8)), "the quick brown fox");
});

test("selectedText counts wide cells as two columns", () => {
  const read = screen([{ cells: [{ text: "日", wide: true }, { text: "本", wide: true }, { text: "x", wide: false }, { text: "y", wide: false }], wrapped: false }]);
  assert.equal(selectedText(read, sel(0, 2, 0, 4)), "  本x");
  assert.equal(selectedText(read, sel(0, 0, 0, 1)), "日");
});

test("selectedText reads long selections in chunks", () => {
  const rows = Array.from({ length: ROWS_PER_READ + 10 }, (_v, i) => row(`r${i}`));
  const calls = [];
  const read = (from, count) => {
    calls.push([from, count]);
    return screen(rows)(from, count);
  };
  const text = selectedText(read, sel(0, 0, ROWS_PER_READ + 5, 5));
  assert.deepEqual(calls, [[0, ROWS_PER_READ], [ROWS_PER_READ, 6]]);
  assert.equal(text.split("\n").length, ROWS_PER_READ + 6);
});

test("selectedText returns null without a view", () => {
  assert.equal(selectedText(() => null, sel(0, 0, 1, 1)), null);
});

test("clean strips the agent bullet and indent and rejoins hard-wrapped prose", () => {
  const raw = "⏺ The cache is keyed by the\n  account and the day, so a\n  retry reads the same row.";
  assert.equal(clean(raw), "The cache is keyed by the account and the day, so a retry reads the same row.");
});

test("clean keeps list items and paragraphs apart", () => {
  const raw = "  Two options:\n\n  - first one that\n    wraps here\n  - second\n\n\n  Done.";
  assert.equal(clean(raw), "Two options:\n\n- first one that wraps here\n- second\n\nDone.");
});

test("clean keeps fenced code verbatim", () => {
  const raw = "  ```ruby\n  def x\n    1\n  end\n  ```";
  assert.equal(clean(raw), "```ruby\ndef x\n  1\nend\n```");
});

test("clean of blank text is empty", () => {
  assert.equal(clean("   \n  "), "");
  assert.equal(clean(""), "");
});

test("selectedText then clean yields the quote of a mid-paragraph selection", () => {
  const read = screen([row("⏺ First line of the"), row("  reply goes on")]);
  assert.equal(clean(selectedText(read, sel(0, 8, 1, 14))), "line of the reply goes on");
});

test("store operations add, edit, delete, and drop empty terminals", () => {
  const a = makeItem("quote a", " note ", 1000, "x");
  assert.deepEqual(a, { id: "arsx", quote: "quote a", note: "note", at: 1000 });
  let s = addItem(undefined, "t1", a);
  s = addItem(s, "t1", makeItem("quote b", "", 2000, "y"));
  s = addItem(s, "t2", makeItem("other", "", 3000, "z"));
  assert.equal(itemsFor(s, "t1").length, 2);
  s = setNote(s, "t1", a.id, "changed");
  assert.equal(itemsFor(s, "t1")[0].note, "changed");
  s = removeItem(s, "t1", a.id);
  assert.deepEqual(itemsFor(s, "t1").map((i) => i.quote), ["quote b"]);
  s = removeItem(s, "t1", itemsFor(s, "t1")[0].id);
  assert.equal("t1" in s, false);
  assert.equal(itemsFor(s, "t2").length, 1);
});

test("store operations keep anchored items and their fields", () => {
  const anchored = { id: "r1", quote: "q", note: "n", at: 5, anchor: { transcript: "/x", block: "b2" } };
  let s = { t1: [anchored] };
  s = addItem(s, "t1", makeItem("mine", "", 1, "k"));
  assert.deepEqual(itemsFor(s, "t1")[0], anchored);
  s = setNote(s, "t1", "r1", "edited");
  assert.deepEqual(itemsFor(s, "t1")[0].anchor, anchored.anchor);
});

test("removeItems keeps items added after the ones removed", () => {
  const s = { t1: [{ id: "a", at: 1 }, { id: "b", at: 2 }, { id: "c", at: 3 }] };
  assert.deepEqual(itemsFor(removeItems(s, "t1", ["a", "b"]), "t1").map((i) => i.id), ["c"]);
  assert.deepEqual(removeItems(s, "t1", ["a", "b", "c"]), {});
});

test("itemsFor ignores malformed values", () => {
  assert.deepEqual(itemsFor(null, "t1"), []);
  assert.deepEqual(itemsFor({ t1: "nope" }, "t1"), []);
  assert.deepEqual(itemsFor({ t1: [null, { id: 3 }, { id: "ok" }] }, "t1"), [{ id: "ok" }]);
  assert.deepEqual(withItems({ t1: [] }, "t1", []), {});
});

test("orderItems puts anchored items first in stored order, then the rest by time", () => {
  const items = [
    { id: "late", at: 30 },
    { id: "r2", at: 50, anchor: { block: "b9" } },
    { id: "early", at: 10 },
    { id: "r1", at: 1, anchor: { block: "b1" } },
  ];
  assert.deepEqual(orderItems(items).map((i) => i.id), ["r2", "r1", "early", "late"]);
});

test("compose matches the Reader's composeReview for the same items", () => {
  const text = compose([
    { id: "1", quote: "first block\nline two", note: " Why? " },
    { id: "2", quote: "no note", note: "" },
    { id: "3", quote: "  ", note: "note only" },
    { id: "4", quote: "", note: " " },
    { id: "5", quote: "second", note: "Rename this\nand that" },
  ]);
  assert.equal(text, "> first block\n> line two\nWhy?\n\n> no note\n\nnote only\n\n> second\nRename this\nand that");
  assert.equal(compose([]), "");
});

test("compose quotes blank quote lines as a bare marker", () => {
  assert.equal(compose([{ id: "a", quote: "first line\n\n# heading", note: "why?" }]), "> first line\n>\n> # heading\nwhy?");
});

test("compose of ordered items puts anchored ones first", () => {
  const items = [{ id: "b", quote: "later", note: "", at: 2 }, { id: "r", quote: "reader", note: "n", at: 9, anchor: { block: "x" } }, { id: "a", quote: "early", note: "", at: 1 }];
  assert.equal(compose(orderItems(items)), "> reader\nn\n\n> early\n\n> later");
});

test("keyLabel spells keys with macOS glyphs", () => {
  assert.equal(keyLabel("alt-s"), "⌥S");
  assert.equal(keyLabel("alt-shift-s"), "⌥⇧S");
  assert.equal(keyLabel("shift-alt-m"), "⌥⇧M");
  assert.equal(keyLabel("ctrl-enter"), "⌃⏎");
  assert.equal(keyLabel("cmd-c"), "⌘C");
  assert.equal(keyLabel("escape"), "esc");
  assert.equal(keyLabel("shift-x"), "⇧X");
  assert.equal(keyLabel("?"), "?");
  assert.equal(keyLabel("cmd--"), "⌘-");
  assert.equal(keyLabel(null), "");
});

test("bindingFor prefers the layout's section, then global, then terminal", () => {
  const bindings = [
    { section: "terminal", keys: "cmd-c", action: "terminal.copy" },
    { section: "global", keys: "ctrl-s", action: "annotate.paste" },
    { section: "layout:thiago", keys: "alt-s", action: "annotate.paste" },
    { section: "layout:other", keys: "alt-p", action: "annotate.send" },
    { section: "mod:annotate", keys: "enter", action: "annotate.send" },
  ];
  assert.equal(bindingFor(bindings, "annotate.paste", "thiago"), "alt-s");
  assert.equal(bindingFor(bindings, "annotate.paste", "main"), "ctrl-s");
  assert.equal(bindingFor(bindings, "terminal.copy", "thiago"), "cmd-c");
  assert.equal(bindingFor(bindings, "annotate.send", "thiago"), null);
});

const cardKeys = JSON.parse(readFileSync(new URL("../mods/annotate/keys.json", import.meta.url), "utf8"));
const press = (keystroke, key_char, mods = {}) => ({
  keystroke, key: keystroke.split("-").pop(), key_char,
  modifiers: { shift: false, control: false, alt: false, platform: false, ...mods },
});

test("card keys map to card actions or commands, and each entry is documented", () => {
  const actions = new Set([...CARD_ACTIONS, "paste", "send", "clear"]);
  for (const entry of cardKeys) {
    assert.equal(typeof entry.keys, "string");
    assert.ok(entry.about);
    assert.ok(actions.has(entry.action), entry.action);
  }
  for (const action of ["down", "up", "edit", "delete", "paste", "send", "clear", "help", "leave"]) {
    assert.ok(keyFor(cardKeys, action), action);
  }
  assert.equal(keyFor(cardKeys, "clear"), "shift-x");
  assert.equal(keyFor(cardKeys, "missing"), null);
});

test("actionFor matches card key presses", () => {
  const map = parseKeys(cardKeys);
  assert.equal(actionFor(map, press("j", "j")), "down");
  assert.equal(actionFor(map, press("down")), "down");
  assert.equal(actionFor(map, press("shift-x", "X", { shift: true })), "clear");
  assert.equal(actionFor(map, press("x", "x")), "delete");
  assert.equal(actionFor(map, press("shift-/", "?", { shift: true })), "help");
  assert.equal(actionFor(map, press("enter")), "paste");
  assert.equal(actionFor(map, press("ctrl-enter", undefined, { control: true })), "paste");
  assert.equal(actionFor(map, press("shift-enter", undefined, { shift: true })), "send");
  assert.equal(actionFor(map, press("escape")), "leave");
  assert.equal(actionFor(map, press("z", "z")), null);
});

test("clampCursor keeps the cursor on an item", () => {
  assert.equal(clampCursor(5, 3), 2);
  assert.equal(clampCursor(-1, 3), 0);
  assert.equal(clampCursor(2, 0), 0);
});

test("above centers over the pointer and keeps on screen", () => {
  assert.deepEqual(above({ x: 200, y: 100 }, { width: 100, height: 30 }, 6), { x: 150, y: 64 });
  assert.deepEqual(above({ x: 10, y: 5 }, { width: 100, height: 30 }, 6), { x: 0, y: 0 });
  assert.equal(above(null, { width: 1, height: 1 }, 6), "pointer");
});

test("parseCommand splits an optional argument", () => {
  assert.deepEqual(parseCommand("paste"), { name: "paste", arg: null });
  assert.deepEqual(parseCommand("paste:t3"), { name: "paste", arg: "t3" });
  assert.deepEqual(parseCommand("send:vps/t7"), { name: "send", arg: "vps/t7" });
  assert.deepEqual(parseCommand("clear:"), { name: "clear", arg: null });
});

test("rowLines joins cell text and trims the end", () => {
  const rows = [{ cells: [{ text: "❯" }, { text: "" }, { text: "[" }, { text: "P" }, { text: "" }], wrapped: false }];
  assert.deepEqual(rowLines(rows), ["❯ [P"]);
});

test("countPlaceholders counts Claude's collapsed pastes on screen", () => {
  assert.equal(countPlaceholders(["❯ [Pasted text #1 +30 lines]", "  paste again to expand"]), 1);
  assert.equal(countPlaceholders(["❯ [Pasted text #1 +3 lines] and [Pasted text #2 +40 lines]"]), 2);
  assert.equal(countPlaceholders(["❯ short note"]), 0);
  assert.equal(countPlaceholders(null), null);
});

test("shouldExpand only when a new placeholder appeared", () => {
  assert.equal(shouldExpand(0, 1), true);
  assert.equal(shouldExpand(1, 2), true);
  assert.equal(shouldExpand(1, 1), false);
  assert.equal(shouldExpand(0, 0), false);
  assert.equal(shouldExpand(2, 1), false);
  assert.equal(shouldExpand(null, 1), false);
  assert.equal(shouldExpand(0, null), false);
});

test("resumeCommand returns to copy mode, or ends it when the note was pasted", () => {
  assert.equal(resumeCommand("vicopy", false), "vicopy.resume");
  assert.equal(resumeCommand("vicopy", true), "vicopy.quit");
  assert.equal(resumeCommand(null, false), null);
  assert.equal(resumeCommand(undefined, false), null);
  assert.equal(resumeCommand("pill", false), null);
});
