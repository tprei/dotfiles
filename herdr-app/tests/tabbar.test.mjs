import { test } from "node:test";
import assert from "node:assert/strict";
import { tabHints } from "../mods/tabbar/hints.js";
import { keyFor } from "../mods/tabbar/keyhint.js";

const bindings = Array.from({ length: 9 }, (_, i) => ({ section: "global", keys: `alt-${i + 1}`, action: `tab.select:${i + 1}` }));
const hint = (n) => keyFor(bindings, `tab.select:${n}`, "thiago", true);
const tabs = (n, settled = []) => Array.from({ length: n }, (_, i) => ({ id: `tb${i + 1}`, settled: settled.includes(i + 1) }));

test("tabHints numbers the first nine tabs with their bound key", () => {
  const hints = tabHints(tabs(3), hint);
  assert.deepEqual([...hints], [["tb1", "⌥1"], ["tb2", "⌥2"], ["tb3", "⌥3"]]);
});

test("tabHints stops after nine tabs", () => {
  const hints = tabHints(tabs(12), hint);
  assert.equal(hints.size, 9);
  assert.equal(hints.get("tb9"), "⌥9");
  assert.equal(hints.has("tb10"), false);
});

test("tabHints skips settled tabs as tab.select does", () => {
  const hints = tabHints(tabs(4, [2]), hint);
  assert.deepEqual([...hints], [["tb1", "⌥1"], ["tb3", "⌥2"], ["tb4", "⌥3"]]);
});

test("tabHints shows nothing for a number without a binding", () => {
  const hints = tabHints(tabs(3), (n) => (n === 2 ? "" : hint(n)));
  assert.deepEqual([...hints.keys()], ["tb1", "tb3"]);
  assert.equal(tabHints([], hint).size, 0);
});

test("keyFor prefers the layout's binding and formats it for other platforms", () => {
  const mixed = [...bindings, { section: "layout:thiago", keys: "ctrl-1", action: "tab.select:1" }];
  assert.equal(keyFor(mixed, "tab.select:1", "thiago", true), "⌃1");
  assert.equal(keyFor(bindings, "tab.select:1", "main", false), "Alt+1");
});
