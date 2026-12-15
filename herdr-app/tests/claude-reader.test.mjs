import assert from "node:assert/strict";
import { test } from "node:test";
import { readFileSync } from "node:fs";
import {
  splitBlocks, fenceBody, linkify, shortenQuote, quoteMarkdown, composeReview, reviewItems, withReviewItems,
  orderReviewItems, anchorRank,
  buildDocument, activitySummary, headingText, stepByHeight, activeBranch, isPickerPrompt, pickerPresses,
  rewindPresses, promptText, pickerOpen, sessionKind, sessionLabel, sessionShortId, normalizeKeys, eventChords, parseKeymap, matchKey,
} from "../mods/claude-reader/lib.js";

const kinds = (md) => splitBlocks(md).map((b) => b.kind);
const key = (k, mods = {}, key_char) => ({ key: k, key_char, modifiers: { shift: false, control: false, alt: false, platform: false, ...mods } });

test("splits top-level blocks", () => {
  const md = [
    "# Title",
    "Intro line one",
    "line two",
    "",
    "| a | b |",
    "|---|:-:|",
    "| 1 | 2 |",
    "",
    "- item",
    "  continued",
    "",
    "- second",
    "  ```js",
    "  x()",
    "",
    "  ```",
    "",
    "```diff",
    "+ a",
    "",
    "- b",
    "```",
    "> quote",
    "---",
    "Tail",
  ].join("\n");
  assert.deepEqual(kinds(md), ["heading", "paragraph", "table", "list", "code", "quote", "rule", "paragraph"]);
  const blocks = splitBlocks(md);
  assert.equal(blocks[2].text, "| a | b |\n|---|:-:|\n| 1 | 2 |");
  assert.equal(blocks[4].lang, "diff");
  assert.equal(fenceBody(blocks[4].text), "+ a\n\n- b");
});

test("paragraph is interrupted by a table and a fence", () => {
  assert.deepEqual(kinds("Text\n| a |\n|---|\n| 1 |"), ["paragraph", "table"]);
  assert.deepEqual(kinds("Text\n```\ncode\n```"), ["paragraph", "code"]);
  assert.deepEqual(kinds("1. one\n2. two\n\nAfter"), ["list", "paragraph"]);
});

test("unclosed fence runs to the end", () => {
  const [block] = splitBlocks("```mermaid\ngraph TD\nA-->B");
  assert.equal(block.kind, "code");
  assert.equal(fenceBody(block.text), "graph TD\nA-->B");
});

test("empty input has no blocks", () => {
  assert.deepEqual(splitBlocks(""), []);
  assert.deepEqual(splitBlocks(undefined), []);
});

test("linkifies URLs outside code", () => {
  assert.equal(linkify("See https://github.com/o/r/pull/12."), "See [https://github.com/o/r/pull/12](https://github.com/o/r/pull/12).");
  assert.equal(linkify("`https://x.com` and text"), "`https://x.com` and text");
  assert.equal(linkify("```\nhttps://x.com\n```\nhttps://y.com"), "```\nhttps://x.com\n```\n[https://y.com](https://y.com)");
  assert.equal(linkify("[docs](https://x.com) <https://y.com>"), "[docs](https://x.com) <https://y.com>");
  assert.equal(linkify("(https://x.com/a)"), "([https://x.com/a](https://x.com/a))");
  assert.equal(linkify("| a | https://x.com |"), "| a | [https://x.com](https://x.com) |");
});

test("shortens long quotes", () => {
  assert.equal(shortenQuote("short  \n"), "short");
  const long = Array.from({ length: 10 }, (_, i) => `line ${i}`).join("\n");
  assert.equal(shortenQuote(long), "line 0\nline 1\nline 2\nline 3\n…");
  assert.equal(shortenQuote("x".repeat(200)).length, 160);
});

test("composes review items as quote lines, note, blank line", () => {
  assert.equal(quoteMarkdown("a\n\nb"), "> a\n>\n> b");
  const text = composeReview([
    { id: "1", quote: "first block\nline two", note: " Why? " },
    { id: "2", quote: "no note", note: "" },
    { id: "3", quote: "  ", note: "note only" },
    { id: "4", quote: "", note: " " },
    { id: "5", quote: "second", note: "Rename this\nand that" },
  ]);
  assert.equal(text, "> first block\n> line two\nWhy?\n\n> no note\n\nnote only\n\n> second\nRename this\nand that");
  assert.equal(composeReview([]), "");
});

test("reads and writes one terminal's review list", () => {
  const store = { t1: [{ id: "a", quote: "q", note: "n", at: 1 }, null, { id: 3 }], t2: [{ id: "b" }], bad: "x" };
  assert.deepEqual(reviewItems(store, "t1").map((i) => i.id), ["a"]);
  assert.deepEqual(reviewItems(store, "bad"), []);
  assert.deepEqual(reviewItems(null, "t1"), []);
  assert.deepEqual(reviewItems(store, "missing"), []);
  const added = withReviewItems(store, "vps/t7", [{ id: "c" }]);
  assert.deepEqual(Object.keys(added).sort(), ["bad", "t1", "t2", "vps/t7"]);
  assert.equal(store["vps/t7"], undefined);
  const drained = withReviewItems(store, "t1", []);
  assert.equal("t1" in drained, false);
  assert.deepEqual(drained.t2, [{ id: "b" }]);
  assert.deepEqual(withReviewItems(undefined, "t1", [{ id: "x" }]), { t1: [{ id: "x" }] });
});

test("orders anchored items by block, then the rest by time", () => {
  const order = new Map([["a", 0], ["b", 1]]);
  const anchor = (block, transcript = "/s.jsonl") => ({ transcript, block });
  const items = [
    { id: "term-late", at: 9 },
    { id: "b1", at: 1, anchor: anchor("b") },
    { id: "other-session", at: 2, anchor: anchor("a", "/old.jsonl") },
    { id: "a-late", at: 7, anchor: anchor("a") },
    { id: "gone", at: 3, anchor: anchor("missing") },
    { id: "a-early", at: 5, anchor: anchor("a") },
    { id: "term-early", at: 0 },
  ];
  assert.deepEqual(orderReviewItems(items, "/s.jsonl", order).map((i) => i.id),
    ["a-early", "a-late", "b1", "term-early", "other-session", "gone", "term-late"]);
  assert.equal(anchorRank(items[1], "/s.jsonl", order), 1);
  assert.equal(anchorRank(items[0], "/s.jsonl", order), null);
});

test("builds turns, blocks, and collapsed activity runs", () => {
  const doc = buildDocument([
    { k: "text", id: "a0:0", text: "Before any prompt" },
    { k: "user", id: "u1:0", text: "Question" },
    { k: "tool", id: "a1:0", name: "Bash", summary: "ls" },
    { k: "note", id: "n0:0", text: "Message from w: hi\nmore" },
    { k: "tool", id: "a1:1", name: "Read", summary: "/a" },
    { k: "text", id: "a2:0", text: "# H\n\nBody" },
    { k: "note", id: "n:0", text: "Interrupted" },
    { k: "mystery" },
    null,
    { k: "user", id: "u2:0", text: "Next" },
    { k: "tool", id: "a3:0", name: "Bash", summary: "pwd" },
  ]);
  assert.equal(doc.turns.length, 3);
  assert.equal(doc.turns[0].prompt, null);
  assert.equal(doc.turns[1].prompt, "Question");
  assert.deepEqual(doc.turns[1].items.map((i) => i.type), ["activity", "block", "block", "activity"]);
  assert.deepEqual(doc.blocks.map((b) => [b.key, b.index, b.turn, b.lead]), [
    ["a0:0#0", 0, 0, true], ["act-a1:0", 1, 1, undefined], ["a2:0#0", 2, 1, true],
    ["a2:0#1", 3, 1, false], ["act-n:0", 4, 1, undefined], ["act-a3:0", 5, 2, undefined],
  ]);
  const run = doc.blocks[1];
  assert.deepEqual(run.lines, [
    { tool: true, name: "Bash", text: "ls" },
    { tool: false, text: "Message from w: hi …" },
    { tool: true, name: "Read", text: "/a" },
  ]);
  assert.equal(run.text, "Bash ls\nMessage from w: hi …\nRead /a");
});

test("counts Up presses to reach a prompt in the rewind picker", () => {
  const doc = buildDocument([
    { k: "user", id: "u0:0", text: "/model opus" },
    { k: "user", id: "u1:0", text: "first" },
    { k: "text", id: "a1:0", text: "reply" },
    { k: "user", id: "u2:0", text: "second" },
    { k: "user", id: "u2:1", text: "[image]" },
    { k: "user", id: "u3:0", text: "! ls" },
    { k: "user", id: "gone:0", text: "rewound away" },
    { k: "user", id: "u4:0", text: "third" },
  ]);
  const prompts = doc.turns.map((turn) => turn.prompt);
  assert.deepEqual(prompts, ["/model opus", "first", "second", "[image]", "! ls", "rewound away", "third"]);
  assert.equal(rewindPresses(doc.turns, 6), 1);
  assert.equal(rewindPresses(doc.turns, 2), 3);
  assert.equal(rewindPresses(doc.turns, 1), 4);
  assert.equal(rewindPresses(doc.turns, 3), 3);
  assert.equal(rewindPresses(doc.turns, 0), null);
  assert.equal(rewindPresses(doc.turns, 4), null);
  assert.equal(rewindPresses(doc.turns, 99), null);
  const branch = activeBranch([["u0", null], ["u1", "u0"], ["a1", "u1"], ["u2", "a1"], ["u3", "u2"], ["gone", "u3"], ["u4", "u3"]]);
  assert.deepEqual([...branch], ["u4", "u3", "u2", "a1", "u1", "u0"]);
  assert.equal(rewindPresses(doc.turns, 1, branch), 3);
  assert.equal(rewindPresses(doc.turns, 5, branch), null);
  assert.equal(pickerPresses(0), 1);
  assert.equal(isPickerPrompt("  /rewind"), false);
  assert.equal(isPickerPrompt("<hc from=\"t1\">hi</hc>"), true);
  assert.deepEqual([...activeBranch([])], []);
  assert.deepEqual([...activeBranch([["a", "b"], ["b", "a"]])], ["b", "a"]);
});

test("reads Claude's prompt box and the rewind picker from screen rows", () => {
  const rule = "─".repeat(40);
  const screen = (...box) => ["❯ old prompt", "⏺ two", "", rule, ...box, rule, "  status line"];
  assert.equal(promptText(screen("❯ ")), "");
  assert.equal(promptText(screen("❯ fix the", "  table please")), "fix the\n  table please");
  assert.equal(promptText(["no box"]), null);
  assert.equal(promptText([rule, "  Rewind", rule]), null);
  assert.equal(pickerOpen(["  Rewind", "", "  ❯ (current)", "  Enter to continue · Esc to cancel"]), true);
  assert.equal(pickerOpen(["❯ /rewind", "  ❯ /rewind   Restore the code and/or conversation"]), false);
});

test("tells Claude, Codex, and other terminals apart", () => {
  const terminal = (extra) => ({ address: "t1", labels: {}, ...extra });
  assert.equal(sessionKind(terminal({ program: { key: "codex", name: "Codex" } })).kind, "codex");
  assert.equal(sessionKind(terminal({ status: { app: "codex" }, program: { key: "program", name: "node" } })).kind, "codex");
  assert.equal(sessionKind(terminal({ agent: "codex" })).kind, "codex");
  assert.equal(sessionKind(terminal({ labels: { "codex.transcript": "/r.jsonl" } })).kind, "codex");
  assert.equal(sessionKind(terminal({ program: { key: "claude", name: "Claude Code" } })).kind, "claude");
  assert.equal(sessionKind(terminal({ report: { app: "claude-code" } })).kind, "claude");
  assert.equal(sessionKind(terminal({ labels: { "claude.transcript": "/c.jsonl" } })).kind, "claude");
  assert.deepEqual(sessionKind(terminal({ program: { key: "shell", name: "zsh" } })), { kind: null, name: "zsh" });
  assert.deepEqual(sessionKind(null), { kind: null, name: "nothing" });
  assert.equal(sessionLabel(terminal({ labels: { "codex.transcript": "/r.jsonl" } }), "codex"), "/r.jsonl");
  assert.equal(sessionLabel(terminal({ labels: { "codex.transcript": "" } }), "codex"), null);
  assert.equal(sessionLabel(terminal({}), "claude"), null);
  assert.equal(sessionShortId("/h/.codex/sessions/2026/12/11/rollout-2026-12-11T14-27-33-01a26580-8cb6-73b2-9706-b8a267fc5215.jsonl"), "01a26580");
  assert.equal(sessionShortId("/h/.claude/projects/-x/8467ff3e-c0d6-4e70-ab60-8c851f60284f.jsonl"), "8467ff3e");
  assert.equal(sessionShortId("/x/notes.jsonl"), "notes");
});

test("keeps command output on activity lines", () => {
  const doc = buildDocument([
    { k: "user", id: "u1:0", text: "go" },
    { k: "tool", id: "c1:0", name: "Run", summary: "rake", detail: "ok" },
    { k: "tool", id: "c2:0", name: "Read", summary: "/a" },
  ]);
  assert.deepEqual(doc.blocks[0].lines, [
    { tool: true, name: "Run", text: "rake", detail: "ok" },
    { tool: true, name: "Read", text: "/a" },
  ]);
});

test("summarizes activity runs on one line", () => {
  const tool = (name, text = "") => ({ tool: true, name, text });
  const note = (text) => ({ tool: false, text });
  assert.equal(activitySummary({ lines: [tool("Bash", "List files")] }), "Bash List files");
  assert.equal(activitySummary({ lines: [note("Goal check-in")] }), "Goal check-in");
  assert.equal(activitySummary({ lines: [tool("Read"), tool("Bash"), tool("Bash")] }), "3 tool calls: Bash ×2, Read");
  assert.equal(activitySummary({ lines: [tool("Bash"), note("Message from w")] }), "1 tool call: Bash · Message from w");
  assert.equal(activitySummary({ lines: [note("a"), note("b")] }), "2 notices");
});

test("strips heading markup", () => {
  assert.equal(headingText("## The **plan** for `x` ##"), "The plan for x");
  assert.equal(headingText("#"), "");
});

test("steps by estimated height", () => {
  const blocks = Array.from({ length: 10 }, () => ({ kind: "paragraph", text: "one line" }));
  assert.equal(stepByHeight(blocks, 0, 1, 60, 20), 2);
  assert.equal(stepByHeight(blocks, 9, 1, 60, 20), 9);
  assert.equal(stepByHeight(blocks, 1, -1, 1000, 20), 0);
});

test("parses keymap and matches events", () => {
  assert.equal(normalizeKeys("shift-ctrl-D"), "ctrl-shift-d");
  assert.equal(normalizeKeys("ctrl--"), "ctrl--");
  assert.equal(normalizeKeys("esc"), "escape");
  const keymap = parseKeymap(JSON.parse(readFileSync(new URL("../mods/claude-reader/keys.json", import.meta.url))));
  assert.equal(matchKey(keymap, key("j", {}, "j")), "next");
  assert.equal(matchKey(keymap, key("g", { shift: true }, "G")), "bottom");
  assert.equal(matchKey(keymap, key("G", {}, "G")), "bottom");
  assert.equal(matchKey(keymap, key("d", { control: true })), "half_down");
  assert.equal(matchKey(keymap, key("/", {}, "/")), "search_forward");
  assert.equal(matchKey(keymap, key("/", { shift: true }, "?")), "search_backward");
  assert.equal(matchKey(keymap, key("?", { shift: true }, "?")), "search_backward");
  assert.equal(matchKey(keymap, key("?", {}, "?")), "search_backward");
  assert.equal(matchKey(keymap, key("n", {}, "n")), "search_next");
  assert.equal(matchKey(keymap, key("N", { shift: true }, "N")), "search_prev");
  assert.equal(matchKey(keymap, key("/", { control: true })), "help");
  assert.equal(matchKey(keymap, key("]", {}, "]")), "next_comment");
  assert.equal(matchKey(keymap, key("]", { control: true })), "next_comment");
  assert.equal(matchKey(keymap, key("p", { shift: true }, "P")), "paste");
  assert.equal(matchKey(keymap, key("p", {}, "p")), null);
  assert.equal(matchKey(keymap, key("escape")), "close");
  assert.equal(matchKey(keymap, key("enter")), "comment");
  assert.equal(matchKey(keymap, key("enter", { control: true })), "paste");
  assert.equal(matchKey(keymap, key("o", {}, "o")), "toggle");
  assert.equal(matchKey(keymap, key("r", { shift: true }, "R")), "rewind");
  assert.equal(matchKey(keymap, key("r", {}, "r")), "reload");
  assert.equal(matchKey(keymap, key("d", {}, "d")), null);
  assert.equal(matchKey(keymap, key("d", { control: true })), "half_down");
  assert.ok(eventChords(key("j", { platform: true })).includes("cmd-j"));
  assert.equal(parseKeymap(null).size, 0);
  assert.equal(parseKeymap([{ keys: 1 }, { keys: "a", action: "x" }]).size, 1);
});

test("picks marked blocks and the range in order, and joins their text", async () => {
  const { pickedIndexes, pickedText } = await import("../mods/claude-reader/lib.js");
  assert.deepEqual(pickedIndexes(new Set([7, 1]), 4, 2), [1, 2, 3, 4, 7]);
  assert.deepEqual(pickedIndexes(new Set(), null, 3), []);
  const blocks = [{ text: "a\n" }, { text: "" }, { text: "b" }, {}];
  assert.equal(pickedText(blocks, [0, 1, 2, 3]), "a\n\nb");
  const doc = splitBlocks("Intro\n\n```markdown\n  # Title\n\n- item\n```");
  assert.equal(pickedText(doc, [1]), "  # Title\n\n- item");
  assert.equal(pickedText(doc, [0, 1]), "Intro\n\n```markdown\n  # Title\n\n- item\n```");
  assert.equal(pickedText(doc, [-1]), "");
});

test("search covers prompts, blocks as rendered, and tool output, with smart case", async () => {
  const { searchPattern, searchTargets, findMatches } = await import("../mods/claude-reader/lib.js");
  assert.equal(searchPattern(""), null);
  assert.equal(searchPattern("a.b").source, "a\\.b");
  assert.equal(searchPattern("fix").flags, "gi");
  assert.equal(searchPattern("Fix").flags, "g");
  const doc = buildDocument([
    { k: "user", id: "u1:0", text: "Fix the bug" },
    { k: "tool", id: "a1:0", name: "Bash", summary: "rg bug", detail: "src/bug.rs:3" },
    { k: "text", id: "a2:0", text: "## The bug\n\nSee https://x.dev/bug for the BUG" },
  ]);
  const targets = searchTargets(doc);
  assert.deepEqual(targets.map((t) => [t.key, t.block, t.turn]), [
    ["p-u1:0", null, 0], ["act-a1:0", 0, 0], ["a2:0#0", 1, 0], ["a2:0#1", 2, 0],
  ]);
  assert.equal(targets[1].text, "Bash rg bug\nsrc/bug.rs:3");
  assert.equal(targets[2].text, "The bug");
  assert.equal(targets[3].text, linkify("See https://x.dev/bug for the BUG"));
  const hits = findMatches(targets, "bug");
  assert.deepEqual(hits.map((h) => h.target), [0, 1, 1, 2, 3, 3]);
  assert.deepEqual(hits.filter((h) => h.target === 3).map((h) => h.start), [targets[3].text.indexOf("bug"), targets[3].text.lastIndexOf("BUG")]);
  for (const h of hits) assert.equal(targets[h.target].text.slice(h.start, h.end).toLowerCase(), "bug");
  assert.deepEqual(findMatches(targets, "BUG").map((h) => [h.target, h.start]), [[3, targets[3].text.lastIndexOf("BUG")]]);
});

test("steps between matches from a position and wraps around", async () => {
  const { stepMatch } = await import("../mods/claude-reader/lib.js");
  const matches = [{ target: 0, start: 4 }, { target: 2, start: 0 }, { target: 2, start: 9 }, { target: 5, start: 1 }];
  assert.equal(stepMatch([], { target: 0, start: -1 }, 1), null);
  assert.deepEqual(stepMatch(matches, { target: 2, start: -1 }, 1), { index: 1, wrapped: false });
  assert.deepEqual(stepMatch(matches, matches[1], 1), { index: 2, wrapped: false });
  assert.deepEqual(stepMatch(matches, matches[3], 1), { index: 0, wrapped: true });
  assert.deepEqual(stepMatch(matches, { target: 2, start: -1 }, -1), { index: 0, wrapped: false });
  assert.deepEqual(stepMatch(matches, matches[2], -1), { index: 1, wrapped: false });
  assert.deepEqual(stepMatch(matches, matches[0], -1), { index: 3, wrapped: true });
  assert.deepEqual(stepMatch(matches, { target: -1, start: -1 }, 1), { index: 0, wrapped: false });
});

test("reads search prompt keys and splits lines around matches", async () => {
  const { searchKey, lineSegments } = await import("../mods/claude-reader/lib.js");
  assert.deepEqual(searchKey(key("escape")), { kind: "cancel" });
  assert.deepEqual(searchKey(key("enter")), { kind: "submit" });
  assert.deepEqual(searchKey(key("backspace")), { kind: "backspace" });
  assert.deepEqual(searchKey(key("/", { shift: true }, "?")), { kind: "type", text: "?" });
  assert.deepEqual(searchKey(key("space", {}, " ")), { kind: "type", text: " " });
  assert.equal(searchKey(key("v", { platform: true }, "v")), null);
  assert.equal(searchKey(key("left")), null);
  assert.deepEqual(lineSegments("ab\ncabc", [{ start: 0, end: 1 }, { start: 4, end: 6, current: true }]), [
    [{ text: "a", hit: "match" }, { text: "b", hit: null }],
    [{ text: "c", hit: null }, { text: "ab", hit: "current" }, { text: "c", hit: null }],
  ]);
  assert.deepEqual(lineSegments("", []), [[{ text: "", hit: null }]]);
  assert.deepEqual(lineSegments("x\ny", [{ start: 0, end: 3 }]), [[{ text: "x", hit: "match" }], [{ text: "y", hit: "match" }]]);
});
