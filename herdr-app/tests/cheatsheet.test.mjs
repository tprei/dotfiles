import assert from "node:assert/strict";
import { test } from "node:test";
import { appSections, collapseNumbered, describe, filterSections, formatKeys, modSection } from "../mods/cheatsheet/lib.js";

test("formats modifiers, named keys, and a literal minus", () => {
  assert.equal(formatKeys("alt-shift-c"), "Alt+Shift+C");
  assert.equal(formatKeys("cmd--"), "Cmd+-");
  assert.equal(formatKeys("ctrl-shift-left"), "Ctrl+Shift+Left");
  assert.equal(formatKeys("escape"), "Esc");
  assert.equal(formatKeys("alt-;"), "Alt+;");
});

test("describes personal commands, sends, and plain commands", () => {
  assert.equal(describe("hub.fork"), "Fork the Claude session into a new space");
  assert.equal(describe("send:\u0001"), 'Type "\\u0001"');
  assert.equal(describe("pane.split:right"), "Pane split right");
  assert.equal(describe("tab.next"), "Tab next");
});

test("collapses numbered bindings into one row per section", () => {
  const bindings = [1, 2, 3].map((n) => ({ section: "global", keys: `alt-${n}`, action: `tab.select:${n}` }));
  bindings.push({ section: "global", keys: "alt-c", action: "tab.new" });
  assert.deepEqual(collapseNumbered(bindings), [
    { section: "global", keys: "alt-1..3", action: "tab.select:N" },
    { section: "global", keys: "alt-c", action: "tab.new" },
  ]);
});

test("keeps a numbered key whose action carries another number", () => {
  const bindings = [{ section: "global", keys: "alt-1", action: "space.select:2" }];
  assert.deepEqual(collapseNumbered(bindings), bindings);
});

test("groups bindings into sections, each row once", () => {
  const sections = appSections([
    { section: "global", keys: "alt-z", action: "pane.zoom" },
    { section: "layout:thiago", keys: "ctrl-h", action: "hub.nav:left" },
    { section: "layout:thiago", keys: "alt-shift-f", action: "hub.fork" },
    { section: "global", keys: "alt-1", action: "tab.select:1" },
    { section: "global", keys: "alt-2", action: "tab.select:2" },
    { section: "terminal", keys: "cmd-a", action: "send:\u0001" },
    { section: "global", keys: "cmd-q", action: "app.quit" },
  ]);
  assert.deepEqual(sections.map((section) => [section.title, section.rows.map((row) => row.keys)]), [
    ["Panes", ["Alt+Z", "Ctrl+H"]],
    ["Tabs", ["Alt+1..2"]],
    ["Tools", ["Alt+Shift+F"]],
    ["Terminal", ["Cmd+A"]],
    ["App", ["Cmd+Q"]],
  ]);
  assert.equal(sections[1].rows[0].about, "Tab N");
});

test("reads a mod's keys.json and skips malformed entries", () => {
  const text = JSON.stringify([
    { keys: "j", action: "down", about: "Move down" },
    { keys: "shift-g", action: "bottom", about: "Go to the end" },
    { keys: 3, about: "bad" },
    { action: "no-keys" },
  ]);
  assert.deepEqual(modSection("Copy mode", text), {
    title: "Copy mode",
    rows: [
      { keys: "J", about: "Move down", action: "down" },
      { keys: "Shift+G", about: "Go to the end", action: "bottom" },
    ],
  });
  assert.equal(modSection("Copy mode", "not json"), null);
  assert.equal(modSection("Copy mode", null), null);
  assert.equal(modSection("Copy mode", "{}"), null);
});

test("filters by key, description, or section title", () => {
  const sections = [
    { title: "Tabs", rows: [{ keys: "Alt+C", about: "Tab new" }, { keys: "Alt+X", about: "Tab close" }] },
    { title: "Copy mode", rows: [{ keys: "Y", about: "Copy and exit" }] },
  ];
  assert.deepEqual(filterSections(sections, "close"), [{ title: "Tabs", rows: [{ keys: "Alt+X", about: "Tab close" }] }]);
  assert.deepEqual(filterSections(sections, "copy mode"), [sections[1]]);
  assert.deepEqual(filterSections(sections, "alt+c"), [{ title: "Tabs", rows: [{ keys: "Alt+C", about: "Tab new" }] }]);
  assert.equal(filterSections(sections, "  "), sections);
});
