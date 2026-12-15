import test from "node:test";
import assert from "node:assert/strict";
import { isQuick, pushPill, dropPill, livePills, loginCommand, pillWidth, stackHeight, stackAt, MAX_PILLS } from "../mods/quiet-toast/logic.js";

test("quick means no action, no body, and a timeout at or under 1500 ms", () => {
  assert.equal(isQuick({ title: "Copied", timeout: 1500 }), true);
  assert.equal(isQuick({ title: "Copied", timeout: 1501 }), false);
  assert.equal(isQuick({ title: "Copied" }), false);
  assert.equal(isQuick({ title: "Copied", timeout: 800, body: "x" }), false);
  assert.equal(isQuick({ title: "Copied", timeout: 800, action: { name: "agent.focus" } }), false);
  assert.equal(isQuick(null), false);
});

test("pushPill keeps the newest three, last, and drops expired ones", () => {
  const at = 10000;
  const old = { id: "old", at: 0, timeout: 1000 };
  let list = [old];
  for (let i = 0; i < 4; i++) list = pushPill(list, { id: `p${i}`, at: at + i, timeout: 1500 });
  assert.deepEqual(list.map((p) => p.id), ["p1", "p2", "p3"]);
  assert.equal(list.length, MAX_PILLS);
});

test("livePills and dropPill", () => {
  const list = [{ id: "a", at: 0, timeout: 100 }, { id: "b", at: 50, timeout: 100 }];
  assert.deepEqual(livePills(list, 120).map((p) => p.id), ["b"]);
  assert.deepEqual(dropPill(list, "a").map((p) => p.id), ["b"]);
  assert.deepEqual(livePills(undefined, 0), []);
});

test("loginCommand reads the machine-login notice", () => {
  assert.deepEqual(loginCommand("vps needs login; run hc machine login vps"), { machine: "vps", command: "hc machine login vps" });
  assert.equal(loginCommand("vps needs login; run hc machine login other"), null);
  assert.equal(loginCommand(undefined), null);
});

test("stackAt centers above the status bar in window pixels", () => {
  assert.deepEqual(stackAt({ width: 1000, height: 800 }, 100, 26, 1), { x: 450, y: 738 });
  assert.deepEqual(stackAt({ width: 1000, height: 800 }, 100, 26, 2), { x: 400, y: 676 });
  assert.deepEqual(stackAt({ width: 50, height: 20 }, 100, 26, 1), { x: 0, y: 0 });
});

test("pill sizes", () => {
  assert.equal(stackHeight(0), 0);
  assert.equal(stackHeight(1), 26);
  assert.equal(stackHeight(3), 90);
  assert.ok(pillWidth("Copied") < 120);
  assert.equal(pillWidth("x".repeat(500)), 420);
});
