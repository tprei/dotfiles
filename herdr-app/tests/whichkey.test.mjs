import test from "node:test";
import assert from "node:assert/strict";
import { familyOf, formatKeys, hints, liveBindings } from "../mods/whichkey/lib.js";

const numbered = (section, prefix, action) =>
  Array.from({ length: 9 }, (_, i) => ({ section, keys: `${prefix}-${i + 1}`, action: `${action}:${i + 1}` }));

const BINDINGS = [
  ...numbered("global", "alt", "tab.select"),
  ...numbered("global", "alt-shift", "space.select"),
  ...numbered("global", "ctrl-alt", "agent.select"),
  { section: "global", keys: "alt-c", action: "tab.new" },
  { section: "global", keys: "alt-[", action: "mod.open:vicopy" },
  { section: "global", keys: "alt-]", action: "mod.open:vicopy" },
  { section: "global", keys: "alt-a", action: "hub.reader" },
  { section: "global", keys: "alt--", action: "pane.split:right" },
  { section: "global", keys: "alt-shift-/", action: "mod.open:cheatsheet" },
  { section: "layout:thiago", keys: "ctrl-h", action: "hub.nav:left" },
  { section: "layout:thiago", keys: "ctrl-j", action: "hub.nav:down" },
  { section: "layout:thiago", keys: "ctrl-k", action: "hub.nav:up" },
  { section: "layout:thiago", keys: "ctrl-l", action: "hub.nav:right" },
  { section: "layout:thiago", keys: "alt-c", action: "hub.new_tab" },
  { section: "layout:main", keys: "alt-o", action: "hub.jump" },
  { section: "terminal", keys: "cmd-c", action: "terminal.copy" },
  { section: "mod:vicopy", keys: "y", action: "copy" },
];

test("formats strokes with macOS glyphs", () => {
  assert.equal(formatKeys("alt--"), "⌥-");
  assert.equal(formatKeys("alt-shift-/"), "⌥⇧/");
  assert.equal(formatKeys("cmd-alt-h"), "⌥⌘H");
  assert.equal(formatKeys("ctrl-x ctrl-s"), "⌃X ⌃S");
  assert.equal(formatKeys("escape"), "esc");
});

test("keeps the global and the layout's own section, the layout winning a shared key", () => {
  const live = liveBindings(BINDINGS, "thiago");
  assert.ok(live.every((b) => b.section === "global" || b.section === "layout:thiago"));
  assert.deepEqual(live.filter((b) => b.keys === "alt-c").map((b) => b.action), ["hub.new_tab"]);
  assert.ok(!live.some((b) => b.action === "hub.jump"));
});

test("names numbered and hub.nav actions by their family", () => {
  assert.equal(familyOf("tab.select:3"), "tab.select:N");
  assert.equal(familyOf("hub.nav:up"), "hub.nav");
  assert.equal(familyOf("pane.split:right"), "pane.split:right");
});

test("builds the strip in label order from live bindings", () => {
  assert.deepEqual(hints(BINDINGS, "thiago"), [
    { keys: "⌥1-9", label: "tab" },
    { keys: "⌥⇧1-9", label: "space" },
    { keys: "⌃⌥1-9", label: "agent" },
    { keys: "⌃hjkl", label: "pane" },
    { keys: "⌥[", label: "copy" },
    { keys: "⌥A", label: "reader" },
    { keys: "⌥C", label: "new tab" },
    { keys: "⌥-", label: "split right" },
    { keys: "⌥⇧/", label: "all keys" },
  ]);
});

test("follows the shown layout's section", () => {
  const strip = hints(BINDINGS, "main");
  assert.deepEqual(strip.find((h) => h.label === "jump"), { keys: "⌥O", label: "jump" });
  assert.ok(!strip.some((h) => h.label === "pane" || h.label === "new tab"));
});

test("leaves out actions without a label", () => {
  const strip = hints([{ section: "global", keys: "alt-x", action: "tab.close" }], "thiago");
  assert.deepEqual(strip, []);
});

test("shows the layout's key first when an action has several", () => {
  const strip = hints([
    { section: "global", keys: "alt-j", action: "hub.jump" },
    { section: "layout:thiago", keys: "alt-o", action: "hub.jump" },
    { section: "global", keys: "alt-k", action: "hub.jump" },
  ], "thiago");
  assert.deepEqual(strip, [{ keys: "⌥O", label: "jump" }]);
});

test("collapses a partial numbered run and falls back when it doesn't line up", () => {
  const three = numbered("global", "alt", "tab.select").slice(0, 3);
  assert.deepEqual(hints(three, "thiago"), [{ keys: "⌥1-3", label: "tab" }]);
  const mixed = [
    { section: "global", keys: "alt-1", action: "tab.select:1" },
    { section: "global", keys: "ctrl-2", action: "tab.select:2" },
  ];
  assert.deepEqual(hints(mixed, "thiago"), [{ keys: "⌥1", label: "tab" }]);
});

test("falls back to the first direction when hub.nav keys don't share modifiers", () => {
  const nav = [
    { section: "global", keys: "ctrl-h", action: "hub.nav:left" },
    { section: "global", keys: "alt-j", action: "hub.nav:down" },
    { section: "global", keys: "ctrl-k", action: "hub.nav:up" },
    { section: "global", keys: "ctrl-l", action: "hub.nav:right" },
  ];
  assert.deepEqual(hints(nav, "thiago"), [{ keys: "⌃H", label: "pane" }]);
});

test("splitHeld drops the alt glyph from alt keys and keeps the others whole", async () => {
  const { splitHeld } = await import("../mods/whichkey/lib.js");
  assert.deepEqual(splitHeld([{ keys: "⌥1-9", label: "tab" }, { keys: "⌃⌥1-9", label: "agent" }, { keys: "⌃hjkl", label: "pane" }]), {
    held: [{ keys: "1-9", label: "tab" }, { keys: "⌃1-9", label: "agent" }],
    rest: [{ keys: "⌃hjkl", label: "pane" }],
  });
});
