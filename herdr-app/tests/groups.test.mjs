import { test } from "node:test";
import assert from "node:assert/strict";
import * as m from "../mods/groups/model.js";

const ids = (() => {
  let n = 0;
  return () => `g${++n}`;
})();

const state = (groups = [], members = {}) => ({ groups, members });
const g = (id, name, extra = {}) => ({ id, name, color: "ansi4", collapsed: false, ...extra });

test("read tolerates missing and malformed state", () => {
  assert.deepEqual(m.read(undefined), m.empty());
  assert.deepEqual(m.read({ groups: "x" }), m.empty());
  assert.deepEqual(m.read({ groups: [{ id: "a", name: "A" }, { id: 1 }], members: { s1: "a" } }), state([g("a", "A")], { s1: "a" }));
});

test("prune drops gone spaces on ready machines and orphaned groups", () => {
  const s = state([g("a", "A")], { s1: "a", s2: "a", s3: "zz", "vps/s4": "a", s5: null });
  const out = m.prune(s, ["s1", "s3", "s5"], m.readiness([{ name: "vps", layout: "loading" }]));
  assert.deepEqual(out.members, { s1: "a", "vps/s4": "a", s5: null });
  assert.deepEqual(m.prune(s, ["s1"], m.readiness([{ name: "vps", layout: "ready" }])).members, { s1: "a" });
});

test("readiness: this computer is ready unless listed otherwise, unknown machines are not", () => {
  assert.equal(m.readiness([])(null), true);
  assert.equal(m.readiness([{ name: null, layout: "loading" }])(null), false);
  assert.equal(m.readiness([])("vps"), false);
  assert.equal(m.readiness([{ name: "vps", layout: "unavailable" }])("vps"), false);
});

test("prune returns the same object when nothing changes", () => {
  const s = state([g("a", "A")], { s1: "a" });
  assert.equal(m.prune(s, ["s1"], m.readiness([])), s);
});

test("create picks the least used color", () => {
  const s = m.create(state([g("a", "A", { color: "ansi4" })]), "b", " B ");
  assert.deepEqual(s.groups[1], { id: "b", name: "B", color: "ansi2", collapsed: false });
});

test("rename, toggle and cycleColor", () => {
  let s = state([g("a", "A", { color: "ansi1" })]);
  s = m.rename(s, "a", "Alpha");
  assert.equal(s.groups[0].name, "Alpha");
  assert.equal(m.rename(s, "a", "  ").groups[0].name, "Alpha");
  s = m.toggle(s, "a");
  assert.equal(s.groups[0].collapsed, true);
  s = m.cycleColor(s, "a");
  assert.equal(s.groups[0].color, m.PALETTE[0]);
});

test("remove ungroups members explicitly", () => {
  const s = m.remove(state([g("a", "A"), g("b", "B")], { s1: "a", s2: "b" }), "a");
  assert.deepEqual(s, state([g("b", "B")], { s1: null, s2: "b" }));
});

test("removeByName matches case-insensitively and ignores unknown names", () => {
  const s = state([g("a", "Alpha"), g("b", "Beta")], { s1: "a" });
  assert.deepEqual(m.removeByName(s, " alpha "), state([g("b", "Beta")], { s1: null }));
  assert.equal(m.removeByName(s, "gamma"), s);
});

test("choose clears, picks, matches by name, or creates", () => {
  const base = state([g("a", "Alpha")], {});
  assert.equal(m.choose(base, "s1", "  ", "a", ids).members.s1, null);
  assert.equal(m.choose(base, "s1", "al", "a", ids).members.s1, "a");
  assert.equal(m.choose(base, "s1", "ALPHA", null, ids).members.s1, "a");
  const made = m.choose(base, "s1", " Beta ", null, () => "new");
  assert.equal(made.members.s1, "new");
  assert.equal(made.groups[1].name, "Beta");
});

test("choices filter, rank prefixes first, and offer to create", () => {
  const s = state([g("a", "infra"), g("b", "fun"), g("c", "front")], {});
  assert.deepEqual(m.choices(s, "f").map((c) => c.group?.id ?? c.create), ["b", "c", "a", "f"]);
  assert.deepEqual(m.choices(s, "fun").map((c) => c.group?.id ?? c.create), ["b"]);
  assert.deepEqual(m.choices(s, "").map((c) => c.group.id), ["a", "b", "c"]);
  assert.deepEqual(m.choices(s, "zzz"), [{ create: "zzz" }]);
});

test("move swaps a group with its neighbor and stops at the ends", () => {
  const s = state([g("a", "A"), g("b", "B"), g("c", "C")]);
  assert.deepEqual(m.move(s, "b", "up").groups.map((x) => x.id), ["b", "a", "c"]);
  assert.deepEqual(m.move(s, "b", "down").groups.map((x) => x.id), ["a", "c", "b"]);
  assert.equal(m.move(s, "a", "up"), s);
  assert.equal(m.move(s, "c", "down"), s);
  assert.equal(m.move(s, "b", "sideways"), s);
  assert.equal(m.move(s, "zz", "up"), s);
});

test("moveByName matches case-insensitively and ignores unknown names", () => {
  const s = state([g("a", "Alpha"), g("b", "Beta")]);
  assert.deepEqual(m.moveByName(s, "BETA", "up").groups.map((x) => x.id), ["b", "a"]);
  assert.equal(m.moveByName(s, "gamma", "up"), s);
});

test("urgent ranks blocked > done > working > idle", () => {
  assert.equal(m.urgent(["idle", "working", null, "done"]), "done");
  assert.equal(m.urgent(["working", "blocked"]), "blocked");
  assert.equal(m.urgent([null, null]), null);
});

const row = (id, machine = null, tree = null) => ({ id, machine, tree });

test("arrange puts groups first in group order, then ungrouped, per machine", () => {
  const s = state([g("b", "B"), g("a", "A")], { s3: "a", s1: "b", "m/s5": "a" });
  const rows = [row("s1"), row("s2"), row("s3"), row("s4"), row("m/s5", "m"), row("m/s6", "m")];
  const out = m.arrange(rows, s);
  assert.deepEqual(out.map((r) => [r.id, r.group]), [["s1", "b"], ["s3", "a"], ["s2", null], ["s4", null], ["m/s5", "a"], ["m/s6", null]]);
});

test("arrange keeps worktrees with their checkout and pulls out ones in another group", () => {
  const s = state([g("a", "A"), g("b", "B")], { s1: "a", w2: "b" });
  const rows = [row("s0"), row("s1"), row("w1", null, "├─"), row("w2", null, "└─")];
  const out = m.arrange(rows, s);
  assert.deepEqual(out.map((r) => [r.id, r.group, r.tree]), [["s1", "a", null], ["w1", "a", "└─"], ["w2", "b", null], ["s0", null, null]]);
});

test("arrange treats unknown groups as ungrouped", () => {
  const out = m.arrange([row("s1"), row("s2")], state([], { s2: "gone" }));
  assert.deepEqual(out.map((r) => [r.id, r.group]), [["s1", null], ["s2", null]]);
});

test("movePlan simulates each move so later indexes include earlier ones", () => {
  const order = ["a", "b", "c", "d"];
  const target = ["c", "a", "d", "b"];
  const plan = m.movePlan(order, target);
  const now = [...order];
  for (const { id, index } of plan) now.splice(index - 1, 0, now.splice(now.indexOf(id), 1)[0]);
  assert.deepEqual(now, target);
  assert.deepEqual(m.movePlan(order, order), []);
});

test("sameOrder", () => {
  assert.equal(m.sameOrder(["a", "b"], ["a", "b"]), true);
  assert.equal(m.sameOrder(["a", "b"], ["b", "a"]), false);
  assert.equal(m.sameOrder(["a"], ["a", "b"]), false);
});
