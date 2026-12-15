import test from "node:test";
import assert from "node:assert/strict";
import * as panebar from "../mods/panebar/keyhint.js";

const BINDINGS = [
  { section: "global", keys: "alt--", action: "pane.split:right" },
  { section: "global", keys: "alt-shift-/", action: "mod.open:cheatsheet" },
  { section: "global", keys: "cmd-alt-h", action: "app.hide_others" },
  { section: "global", keys: "alt-a", action: "mod.open:claude-reader" },
  { section: "layout:thiago", keys: "alt-shift-f", action: "hub.fork" },
  { section: "layout:main", keys: "alt-k", action: "hub.fork" },
  { section: "global", keys: "alt-j", action: "hub.jump" },
  { section: "layout:thiago", keys: "alt-o", action: "hub.jump" },
  { section: "mod:vicopy", keys: "y", action: "copy" },
];

for (const [name, lib] of [["panebar", panebar]]) {
  test(`${name}: formats strokes with macOS glyphs`, () => {
    assert.equal(lib.formatKeys("alt--", true), "⌥-");
    assert.equal(lib.formatKeys("alt-shift-/", true), "⌥⇧/");
    assert.equal(lib.formatKeys("cmd-alt-h", true), "⌥⌘H");
    assert.equal(lib.formatKeys("enter", true), "⏎");
    assert.equal(lib.formatKeys("escape", true), "esc");
    assert.equal(lib.formatKeys("ctrl-x ctrl-s", true), "⌃X ⌃S");
  });

  test(`${name}: formats strokes off macOS`, () => {
    assert.equal(lib.formatKeys("alt-shift-f", false), "Alt+Shift+F");
  });

  test(`${name}: finds the active layout's binding, else the global one, else nothing`, () => {
    assert.equal(lib.keyFor(BINDINGS, "hub.fork", "thiago", true), "⌥⇧F");
    assert.equal(lib.keyFor(BINDINGS, "hub.fork", "main", true), "⌥K");
    assert.equal(lib.keyFor(BINDINGS, "hub.fork", "other", true), "");
    assert.equal(lib.keyFor(BINDINGS, "hub.jump", "thiago", true), "⌥O");
    assert.equal(lib.keyFor(BINDINGS, "hub.jump", "main", true), "⌥J");
    assert.equal(lib.keyFor(BINDINGS, "mod.open:claude-reader", "thiago", true), "⌥A");
    assert.equal(lib.keyFor(BINDINGS, "copy", "thiago", true), "");
    assert.equal(lib.keyFor(BINDINGS, "hub.new_tab", "thiago", true), "");
    assert.equal(lib.keyFor(undefined, "hub.fork", "thiago", true), "");
  });
}
