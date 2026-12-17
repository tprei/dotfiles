import { test } from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { canonical, parseKeys, actionFor, countDigit, searchInput } from "../mods/vicopy/keymap.js";
import { makeReader, moveCursor, pageRows, scrollDelta, wordMotion, selectionText, feedCount, countedMove, countedWord, countedSearch, findMatch, logicalLine, viewDistances, MAX_COUNT } from "../mods/vicopy/motion.js";

const keys = JSON.parse(readFileSync(new URL("../mods/vicopy/keys.json", import.meta.url), "utf8"));
const event = (keystroke, extra = {}) => ({
  keystroke,
  key: keystroke.split("-").pop(),
  modifiers: { shift: false, control: false, alt: false, platform: false, function: false, ...extra.modifiers },
  ...extra,
});

test("canonical folds shifted keys into the character they type", () => {
  assert.equal(canonical("shift-g"), "G");
  assert.equal(canonical("G"), "G");
  assert.equal(canonical("shift-4"), "$");
  assert.equal(canonical("$"), "$");
  assert.equal(canonical("shift-/"), "?");
  assert.equal(canonical("ctrl-d"), "ctrl-d");
  assert.equal(canonical("ctrl-shift-d"), "ctrl-D");
  assert.equal(canonical("ctrl--"), "ctrl--");
  assert.equal(canonical("escape"), "escape");
});

test("every keys.json entry has keys, an action and an about", () => {
  for (const entry of keys) {
    assert.ok(entry.keys && entry.action && entry.about, JSON.stringify(entry));
  }
});

test("keymap resolves both spellings of a shifted key", () => {
  const map = parseKeys(keys);
  assert.equal(actionFor(map, event("shift-g", { modifiers: { shift: true } })), "bottom");
  assert.equal(actionFor(map, event("G")), "bottom");
  assert.equal(actionFor(map, event("shift-4", { key_char: "$", modifiers: { shift: true } })), "line_end");
  assert.equal(actionFor(map, event("?")), "search_backward");
  assert.equal(actionFor(map, event("shift-/", { key_char: "?", modifiers: { shift: true } })), "search_backward");
  assert.equal(actionFor(map, event("/")), "search_forward");
  assert.equal(actionFor(map, event("shift-n", { key_char: "N", modifiers: { shift: true } })), "search_prev");
  assert.equal(actionFor(map, event("ctrl-/", { key_char: "/", modifiers: { control: true } })), "help");
});

test("keymap maps the vim keys to actions", () => {
  const map = parseKeys(keys);
  const cases = {
    h: "left", j: "down", k: "up", l: "right", left: "left", down: "down", up: "up", right: "right",
    0: "line_start", g: "top", "ctrl-u": "half_page_up", "ctrl-b": "page_up", "ctrl-d": "half_page_down",
    "ctrl-f": "page_down", v: "visual", "shift-v": "visual_line", y: "copy", enter: "copy",
    q: "quit", escape: "quit", c: "annotate", w: "word_next", b: "word_back", e: "word_end",
    "shift-w": "bigword_next", "shift-b": "bigword_back", "shift-e": "bigword_end",
    n: "search_next", N: "search_prev",
  };
  for (const [k, action] of Object.entries(cases)) assert.equal(actionFor(map, event(k)), action, k);
});

test("keymap ignores unbound keys and control chords typed as characters", () => {
  const map = parseKeys(keys);
  assert.equal(actionFor(map, event("x", { key_char: "x" })), null);
  assert.equal(actionFor(map, event("ctrl-v", { key_char: "v", modifiers: { control: true } })), null);
  assert.equal(actionFor(map, event("f1")), null);
});

const WIDTH = 20;
const reader = (lines) => {
  const rows = lines.map((line) => {
    const wrapped = line.endsWith("\\");
    const text = wrapped ? line.slice(0, -1) : line;
    const cells = [];
    for (const ch of text) cells.push({ text: ch === " " ? "" : ch, wide: /[一-鿿]/.test(ch) });
    let width = cells.reduce((n, c) => n + (c.wide ? 2 : 1), 0);
    while (width < WIDTH) { cells.push({ text: "", wide: false }); width++; }
    return { cells, wrapped };
  });
  return makeReader((from, count) => ({ total: rows.length, rows: rows.slice(from, from + count) }));
};
const at = (row, col) => ({ row, col });
const move = (r, cursor, action, want = cursor.col, len = 4) => moveCursor(r, { cursor, want }, action, len);

test("makeReader reads rows in chunks and maps wide cells to columns", () => {
  const r = reader(["ab中c", "x"]);
  assert.equal(r.total, 2);
  assert.deepEqual(r.row(0).cells.slice(0, 4).map((c) => c.col), [0, 1, 2, 4]);
  assert.equal(r.row(0).last, 4);
  assert.equal(r.row(5), null);
  let calls = 0;
  const big = makeReader((from, count) => { calls++; return { total: 1000, rows: Array.from({ length: Math.min(count, 1000 - from) }, () => ({ cells: [], wrapped: false })) }; });
  big.row(500);
  big.row(510);
  assert.equal(calls, 2);
});

test("h/l stay on the line's text and cross soft wraps", () => {
  const r = reader(["hello", "abcdefghijklmnopqrst\\", "uv"]);
  assert.deepEqual(move(r, at(0, 0), "left").cursor, at(0, 0));
  assert.deepEqual(move(r, at(0, 4), "right").cursor, at(0, 4));
  assert.deepEqual(move(r, at(1, 19), "right").cursor, at(2, 0));
  assert.deepEqual(move(r, at(2, 0), "left").cursor, at(1, 19));
  assert.deepEqual(move(r, at(0, 1), "right"), { cursor: at(0, 2), want: 2 });
  const gap = reader(["abcdefghijklmnopqrs \\", "t"]);
  assert.deepEqual(move(gap, at(0, 18), "right").cursor, at(0, 19));
  assert.deepEqual(move(gap, at(0, 19), "right").cursor, at(1, 0));
});

test("h/l step over wide characters", () => {
  const r = reader(["a中b"]);
  assert.deepEqual(move(r, at(0, 0), "right").cursor, at(0, 1));
  assert.deepEqual(move(r, at(0, 1), "right").cursor, at(0, 3));
  assert.deepEqual(move(r, at(0, 3), "left").cursor, at(0, 1));
});

test("j/k keep the wanted column and clamp it to each line", () => {
  const r = reader(["long line here", "ab", "", "another long one"]);
  const down = move(r, at(0, 10), "down");
  assert.deepEqual(down, { cursor: at(1, 1), want: 10 });
  assert.deepEqual(move(r, down.cursor, "down", down.want).cursor, at(2, 0));
  assert.deepEqual(move(r, at(2, 0), "down", 10).cursor, at(3, 10));
  assert.deepEqual(move(r, at(0, 3), "up").cursor, at(0, 3));
});

test("0 and $ go to the logical line's edges", () => {
  const r = reader(["abcdefghijklmnopqrst\\", "uvw  ", "x"]);
  assert.deepEqual(move(r, at(1, 1), "line_start").cursor, at(0, 0));
  assert.deepEqual(move(r, at(0, 3), "line_end"), { cursor: at(1, 2), want: Infinity });
  assert.deepEqual(move(r, at(1, 2), "down", Infinity).cursor, at(2, 0));
});

test("g goes to the top and G to the last row with text", () => {
  const r = reader(["one", "two", "three", "", ""]);
  assert.deepEqual(move(r, at(1, 2), "top").cursor, at(0, 0));
  assert.deepEqual(move(r, at(0, 0), "bottom", 0, 5).cursor, at(2, 0));
});

test("ctrl-u/ctrl-d move half a page and ctrl-b/ctrl-f a whole page, clamped", () => {
  const r = reader(Array.from({ length: 100 }, (_, i) => `line ${i}`));
  assert.equal(pageRows("half_page_up", 39), -19);
  assert.equal(pageRows("page_down", 39), 39);
  assert.equal(pageRows("half_page_down", 1), 1);
  assert.deepEqual(move(r, at(50, 3), "half_page_up", 3, 40).cursor, at(30, 3));
  assert.deepEqual(move(r, at(50, 3), "page_down", 3, 40).cursor, at(90, 3));
  assert.deepEqual(move(r, at(10, 3), "page_up", 3, 40).cursor, at(0, 3));
  assert.deepEqual(move(r, at(90, 3), "page_down", 3, 40).cursor, at(99, 3));
});

test("w moves to the next word start, treating punctuation as its own word", () => {
  const r = reader(["foo.bar baz", "  next(arg)"]);
  const w = (p) => wordMotion(r, p, "w");
  assert.deepEqual(w(at(0, 0)), at(0, 3));
  assert.deepEqual(w(at(0, 3)), at(0, 4));
  assert.deepEqual(w(at(0, 4)), at(0, 8));
  assert.deepEqual(w(at(0, 8)), at(1, 2));
  assert.deepEqual(w(at(1, 2)), at(1, 6));
  assert.deepEqual(w(at(1, 6)), at(1, 7));
});

test("W skips over punctuation, only blanks separate WORDs", () => {
  const r = reader(["foo.bar baz", "  next(arg)"]);
  assert.deepEqual(wordMotion(r, at(0, 0), "w", true), at(0, 8));
  assert.deepEqual(wordMotion(r, at(0, 8), "w", true), at(1, 2));
  assert.deepEqual(wordMotion(r, at(1, 2), "e", true), at(1, 10));
  assert.deepEqual(wordMotion(r, at(1, 2), "b", true), at(0, 8));
});

test("e moves to the end of the word, or of the next one when already there", () => {
  const r = reader(["foo.bar baz", "next"]);
  const e = (p) => wordMotion(r, p, "e");
  assert.deepEqual(e(at(0, 0)), at(0, 2));
  assert.deepEqual(e(at(0, 2)), at(0, 3));
  assert.deepEqual(e(at(0, 3)), at(0, 6));
  assert.deepEqual(e(at(0, 8)), at(0, 10));
  assert.deepEqual(e(at(0, 10)), at(1, 3));
});

test("b moves to the start of the word, or of the previous one", () => {
  const r = reader(["foo.bar baz", "next"]);
  const b = (p) => wordMotion(r, p, "b");
  assert.deepEqual(b(at(0, 10)), at(0, 8));
  assert.deepEqual(b(at(0, 8)), at(0, 4));
  assert.deepEqual(b(at(0, 4)), at(0, 3));
  assert.deepEqual(b(at(1, 0)), at(0, 8));
  assert.deepEqual(b(at(0, 0)), at(0, 0));
});

test("word motions stop at empty lines and cross soft wraps as one line", () => {
  const r = reader(["alpha", "", "beta", "abcdefghijklmnopqrs \\", "tail"]);
  assert.deepEqual(wordMotion(r, at(0, 0), "w"), at(1, 0));
  assert.deepEqual(wordMotion(r, at(1, 0), "w"), at(2, 0));
  assert.deepEqual(wordMotion(r, at(2, 0), "b"), at(1, 0));
  assert.deepEqual(wordMotion(r, at(0, 0), "e"), at(0, 4));
  assert.deepEqual(wordMotion(r, at(0, 4), "e"), at(2, 3));
  assert.deepEqual(wordMotion(r, at(3, 0), "w"), at(4, 0));
});

test("word motions from blank space beyond the text land on the next or previous word", () => {
  const r = reader(["foo bar", "baz"]);
  assert.deepEqual(wordMotion(r, at(0, 12), "w"), at(1, 0));
  assert.deepEqual(wordMotion(r, at(0, 12), "b"), at(0, 4));
  assert.deepEqual(wordMotion(r, at(0, 12), "e"), at(1, 2));
});

test("selectionText reads characters, whole lines and soft-wrapped lines", () => {
  const r = reader(["hello world", "abcdefghijklmnopqrst\\", "uv", "  x  y  ", "end"]);
  assert.equal(selectionText(r, at(0, 6), at(0, 10), "cell"), "world");
  assert.equal(selectionText(r, at(0, 10), at(0, 6), "cell"), "world");
  assert.equal(selectionText(r, at(0, 6), at(1, 2), "cell"), "world\nabc");
  assert.equal(selectionText(r, at(1, 5), at(2, 2), "line"), "abcdefghijklmnopqrstuv");
  assert.equal(selectionText(r, at(3, 4), at(4, 1), "line"), "  x  y\nend");
  assert.equal(selectionText(r, at(0, 15), at(0, 18), "cell"), "");
});

test("scrollDelta scrolls only when the cursor leaves the view, and with page jumps", () => {
  assert.equal(scrollDelta(170, 160, 40, 200), 0);
  assert.equal(scrollDelta(150, 160, 40, 200), -10);
  assert.equal(scrollDelta(199, 100, 40, 200), 60);
  assert.equal(scrollDelta(161, 160, 40, 200, -20), -20);
  assert.equal(scrollDelta(0, 10, 40, 200, -20), -10);
  assert.equal(scrollDelta(199, 150, 40, 200, 20), 10);
});

test("countDigit takes 1-9 always and 0 only after a count, never with modifiers", () => {
  assert.equal(countDigit(event("5"), 0), "5");
  assert.equal(countDigit(event("0"), 0), null);
  assert.equal(countDigit(event("0"), 1), "0");
  assert.equal(countDigit(event("ctrl-5", { modifiers: { control: true } }), 0), null);
  assert.equal(countDigit(event("j"), 3), null);
});

test("the count entry documents digits but binds no key", () => {
  const map = parseKeys(keys);
  assert.ok(keys.some((k) => k.action === "count"));
  assert.ok(![...map.values()].includes("count"));
  assert.equal(actionFor(map, event("0")), "line_start");
});

test("feedCount builds multi-digit counts and caps them", () => {
  assert.equal(feedCount(0, "5"), 5);
  assert.equal(feedCount(1, "2"), 12);
  assert.equal(feedCount(12, "0"), 120);
  assert.equal(feedCount(0, "0"), null);
  assert.equal(feedCount(9999, "9"), MAX_COUNT);
});

test("counted moves repeat the motion and keep the wanted column", () => {
  const r = reader(Array.from({ length: 50 }, (_, i) => (i === 3 ? "x" : `line number ${i}`)));
  assert.deepEqual(countedMove(r, { cursor: at(0, 8), want: 8 }, "down", 10, 5), { cursor: at(5, 8), want: 8 });
  assert.deepEqual(countedMove(r, { cursor: at(10, 8), want: 8 }, "up", 10, 12).cursor, at(0, 8));
  assert.deepEqual(countedMove(r, { cursor: at(0, 8), want: 8 }, "down", 10, 0).cursor, at(1, 8));
  assert.deepEqual(countedMove(r, { cursor: at(0, 0), want: 0 }, "half_page_down", 10, 3).cursor, at(15, 0));
  assert.deepEqual(countedMove(r, { cursor: at(0, 0), want: 0 }, "right", 10, 4).cursor, at(0, 4));
});

test("a count with g or G goes to that line", () => {
  const r = reader(Array.from({ length: 50 }, (_, i) => `line ${i}`));
  assert.deepEqual(countedMove(r, { cursor: at(40, 3), want: 3 }, "top", 10, 7).cursor, at(6, 0));
  assert.deepEqual(countedMove(r, { cursor: at(0, 3), want: 3 }, "bottom", 10, 12).cursor, at(11, 0));
  assert.deepEqual(countedMove(r, { cursor: at(0, 3), want: 3 }, "bottom", 10, 999).cursor, at(49, 0));
});

test("counted word motions repeat w, b and e", () => {
  const r = reader(["one two three four", "five"]);
  assert.deepEqual(countedWord(r, at(0, 0), "w", false, 3), at(0, 14));
  assert.deepEqual(countedWord(r, at(0, 0), "w", false, 4), at(1, 0));
  assert.deepEqual(countedWord(r, at(1, 0), "b", false, 2), at(0, 8));
  assert.deepEqual(countedWord(r, at(0, 0), "e", false, 2), at(0, 6));
});

test("viewDistances counts the rows above and below the cursor in the view", () => {
  assert.deepEqual(viewDistances(110, 100, 40), { above: 10, below: 29 });
  assert.deepEqual(viewDistances(100, 100, 40), { above: 0, below: 39 });
  assert.deepEqual(viewDistances(90, 100, 40), { above: 0, below: 49 });
});

test("findQuotes locates each annotation's first line, newest match first", async () => {
  const { findQuotes, nextMark } = await import("../mods/vicopy/motion.js");
  const r = reader(["alpha beta", "⏺ a long paragraph \\", "that wraps", "", "  alpha beta", "tail"]);
  const found = findQuotes(r, ["alpha beta", "a long paragraph that wraps", "pha be", "missing", ""]);
  assert.deepEqual(found, [{ row: 4, col: 2, end: 4 }, { row: 1, col: 0, end: 2 }, { row: 4, col: 2, end: 4 }, null, null]);
  assert.deepEqual(nextMark(found, 0, 1), { row: 1, col: 0, end: 2, index: 0, total: 2 });
  assert.deepEqual(nextMark(found, 4, 1), { row: 1, col: 0, end: 2, index: 0, total: 2 });
  assert.deepEqual(nextMark(found, 4, -1), { row: 1, col: 0, end: 2, index: 0, total: 2 });
  assert.deepEqual(nextMark(found, 1, -1), { row: 4, col: 2, end: 4, index: 1, total: 2 });
  const multi = reader(["intro", "first line", "", "second line", "other"]);
  assert.deepEqual(findQuotes(multi, ["first line\n\nsecond line"]), [{ row: 1, col: 0, end: 3 }]);
  assert.equal(nextMark([null], 0, 1), null);
});

test("searchInput types characters and maps Esc, Enter and Backspace while searching", () => {
  assert.equal(searchInput(event("f", { key_char: "f" })), "search_key:f");
  assert.equal(searchInput(event("shift-n", { key_char: "N", modifiers: { shift: true } })), "search_key:N");
  assert.equal(searchInput(event("5", { key_char: "5" })), "search_key:5");
  assert.equal(searchInput(event("space", { key_char: " " })), "search_key: ");
  assert.equal(searchInput(event("escape")), "search_cancel");
  assert.equal(searchInput(event("enter", { key_char: "\n" })), "search_submit");
  assert.equal(searchInput(event("backspace")), "search_backspace");
  assert.equal(searchInput(event("ctrl-n", { key_char: "n", modifiers: { control: true } })), null);
  assert.equal(searchInput(event("cmd-v", { key_char: "v", modifiers: { platform: true } })), null);
  assert.equal(searchInput(event("left")), null);
});

test("logicalLine joins soft-wrapped rows and maps each character to its cell", () => {
  const r = reader(["abcdefghijklmnopqrst\\", "uv  ", "a中b"]);
  const line = logicalLine(r, 0);
  assert.equal(line.text, "abcdefghijklmnopqrstuv");
  assert.deepEqual(line.at[20], at(1, 0));
  assert.equal(line.next, 2);
  assert.deepEqual(logicalLine(r, 2).at.map((p) => p.col), [0, 1, 3]);
});

test("findMatch searches forward from after the cursor and wraps to the top", () => {
  const r = reader(["foo one", "two foo", "three", "foo four"]);
  assert.deepEqual(findMatch(r, "foo", at(0, 0), 1), at(1, 4));
  assert.deepEqual(findMatch(r, "foo", at(1, 4), 1), at(3, 0));
  assert.deepEqual(findMatch(r, "foo", at(3, 0), 1), at(0, 0));
  assert.deepEqual(findMatch(r, "three", at(2, 0), 1), at(2, 0));
  assert.deepEqual(findMatch(r, "oo", at(0, 0), 1), at(0, 1));
});

test("findMatch searches backward from before the cursor and wraps to the bottom", () => {
  const r = reader(["foo one", "two foo", "three", "foo four"]);
  assert.deepEqual(findMatch(r, "foo", at(3, 0), -1), at(1, 4));
  assert.deepEqual(findMatch(r, "foo", at(1, 4), -1), at(0, 0));
  assert.deepEqual(findMatch(r, "foo", at(0, 0), -1), at(3, 0));
  assert.deepEqual(findMatch(r, "o", at(1, 6), -1), at(1, 5));
});

test("findMatch is case-sensitive, literal, and finds matches across soft wraps", () => {
  const r = reader(["Foo f.o", "abcdefghijklmnopqrst\\", "uv"]);
  assert.equal(findMatch(r, "foo", at(0, 0), 1), null);
  assert.deepEqual(findMatch(r, "f.o", at(0, 0), 1), at(0, 4));
  assert.deepEqual(findMatch(r, "stuv", at(0, 0), 1), at(1, 18));
  assert.deepEqual(findMatch(r, "uv", at(1, 0), 1), at(2, 0));
  assert.deepEqual(findMatch(r, "bc", at(2, 1), -1), at(1, 1));
  assert.equal(findMatch(r, "", at(0, 0), 1), null);
  assert.equal(findMatch(reader([]), "x", at(0, 0), 1), null);
});

test("countedSearch repeats the jump and wraps, returning null when nothing matches", () => {
  const r = reader(["x a", "x b", "x c"]);
  assert.deepEqual(countedSearch(r, "x", at(0, 0), 1, 2), at(2, 0));
  assert.deepEqual(countedSearch(r, "x", at(0, 0), 1, 3), at(0, 0));
  assert.deepEqual(countedSearch(r, "x", at(0, 0), -1, 0), at(2, 0));
  assert.equal(countedSearch(r, "y", at(1, 0), 1, 3), null);
});
