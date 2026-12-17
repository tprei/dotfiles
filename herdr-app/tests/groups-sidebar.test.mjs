import { test } from "node:test";
import assert from "node:assert/strict";
import * as s from "../mods/groups/sidebar.js";

test("shortName drops the group prefix and keeps exact or unrelated names", () => {
  assert.equal(s.shortName("choose-plan-pg-id-changes-fork", "choose-plan"), "pg-id-changes-fork");
  assert.equal(s.shortName("API-123", "api"), "123");
  assert.equal(s.shortName("api-9", "API"), "9");
  assert.equal(s.shortName("api", "api"), "api");
  assert.equal(s.shortName("api-", "api"), "api-");
  assert.equal(s.shortName("apix-1", "api"), "apix-1");
  assert.equal(s.shortName("api", null), "api");
});

test("selectRange covers both directions and falls back to the target", () => {
  const order = ["a", "b", "c", "d"];
  assert.deepEqual(s.selectRange(order, "b", "d"), ["b", "c", "d"]);
  assert.deepEqual(s.selectRange(order, "d", "b"), ["b", "c", "d"]);
  assert.deepEqual(s.selectRange(order, "c", "c"), ["c"]);
  assert.deepEqual(s.selectRange(order, "zz", "c"), ["c"]);
  assert.deepEqual(s.selectRange(order, "a", "zz"), []);
});

test("toggleIn, keepExisting and targets", () => {
  assert.deepEqual([...s.toggleIn(new Set(["a"]), "b")], ["a", "b"]);
  assert.deepEqual([...s.toggleIn(new Set(["a", "b"]), "a")], ["b"]);
  const sel = new Set(["a", "b"]);
  assert.equal(s.keepExisting(sel, ["a", "b", "c"]), sel);
  assert.deepEqual([...s.keepExisting(sel, ["b"])], ["b"]);
  assert.deepEqual(s.targets(sel, "a"), ["a", "b"]);
  assert.deepEqual(s.targets(sel, "c"), ["c"]);
  assert.deepEqual(s.targets(new Set(["a"]), "a"), ["a"]);
});

test("headerMachines lists remote machines once, sorted, with extra ones", () => {
  const spaces = [{ id: "1", machine: null }, { id: "vps/3", machine: "vps" }, { id: "vps/4", machine: "vps" }, { id: "nas/5", machine: "nas" }];
  assert.deepEqual(s.headerMachines(spaces), ["nas", "vps"]);
  assert.deepEqual(s.headerMachines(spaces.slice(0, 1)), []);
  assert.deepEqual(s.headerMachines(spaces.slice(0, 2), ["old", "vps"]), ["old", "vps"]);
});

test("readRecord tolerates a missing or malformed key", () => {
  assert.deepEqual(s.readRecord(null), {});
  assert.deepEqual(s.readRecord([1]), {});
  assert.deepEqual(s.readRecord({ a: 1 }), { a: 1 });
});

test("urgentAgent picks blocked > done > working > idle, first on ties", () => {
  const a = (address, status) => ({ address, status });
  assert.equal(s.urgentAgent([a("1", "idle"), a("2", "working"), a("3", "done")]).address, "3");
  assert.equal(s.urgentAgent([a("1", "working"), a("2", "working")]).address, "1");
  assert.equal(s.urgentAgent([a("1", "done"), a("2", "blocked")]).address, "2");
  assert.equal(s.urgentAgent([]), null);
});

test("avatar prefers the name's emoji, then the agent's program icon, then a terminal", () => {
  const program = { icon: "icons/claude.svg", tint: false };
  assert.deepEqual(s.avatar("🦊", { program }), { emoji: "🦊" });
  assert.deepEqual(s.avatar(null, { program }), { program });
  assert.deepEqual(s.avatar(null, { program: { icon: null } }), { terminal: true });
  assert.deepEqual(s.avatar(undefined, null), { terminal: true });
});

test("waitText says how long it has waited, or ! without a time", () => {
  const now = 10 * 3600000;
  assert.equal(s.waitText(now - 26 * 60000, now), "26m");
  assert.equal(s.waitText(now - 3 * 3600000, now), "3h");
  assert.equal(s.waitText(now - 5000, now), "<1m");
  assert.equal(s.waitText(undefined, now), "!");
  assert.equal(s.waitText(0, now), "!");
});

test("nameTone and isBlocked follow the shared vocabulary", () => {
  assert.equal(s.nameTone("blocked", false), "blocked");
  assert.equal(s.nameTone("blocked", true), "blocked");
  assert.equal(s.nameTone("working", false), "foreground");
  assert.equal(s.nameTone("done", false), "foreground");
  assert.equal(s.nameTone("idle", false), "muted");
  assert.equal(s.nameTone(null, false), "muted");
  assert.equal(s.nameTone("idle", true), "foreground");
  assert.equal(s.isBlocked("blocked"), true);
  assert.equal(s.isBlocked("done"), false);
  assert.equal(s.isBlocked(null), false);
});

test("stateTip says how long, or the state's name without a time", () => {
  const now = 10 * 3600000;
  assert.equal(s.stateTip("blocked", now - 26 * 60000, now), "Needs you for 26m");
  assert.equal(s.stateTip("done", now - 2 * 60000, now), "Done 2m ago");
  assert.equal(s.stateTip("working", now - 9 * 60000, now), "Working for 9m");
  assert.equal(s.stateTip("working", now - 3 * 3600000, now), "Working for 3h");
  assert.equal(s.stateTip("done", now - 10000, now), "Done <1m ago");
  assert.equal(s.stateTip("blocked", undefined, now), "Needs you");
  assert.equal(s.stateTip(null, 1, now), null);
});

test("distinctPrs dedupes by url and skips terminals without a PR", () => {
  const prci = { t1: { number: 5, url: "u5" }, t2: { number: 5, url: "u5" }, t3: { number: 7, url: "u7" }, t4: {} };
  assert.deepEqual(s.distinctPrs(["t1", "t2", "t4", "t9"], prci).map((p) => p.number), [5]);
  assert.deepEqual(s.distinctPrs(["t1", "t3"], prci).map((p) => p.number), [5, 7]);
  assert.deepEqual(s.distinctPrs(["t1"], undefined), []);
});

test("pillPlace puts one PR on the space and several on listed tabs", () => {
  assert.equal(s.pillPlace(1, false), "space");
  assert.equal(s.pillPlace(1, true), "space");
  assert.equal(s.pillPlace(2, true), "tabs");
  assert.equal(s.pillPlace(2, false), null);
  assert.equal(s.pillPlace(0, true), null);
});

test("blockedSpaces counts what needs you", () => {
  assert.equal(s.blockedSpaces(["blocked", "idle", "blocked", null]), 2);
});

test("inkFor picks the ink that reads best on the fill", () => {
  assert.equal(s.inkFor("#f5f5f5", ["#ffffff", "#1d2021"]), "#1d2021");
  assert.equal(s.inkFor("#1d2021", ["#ffffff", "#1d2021"]), "#ffffff");
  assert.equal(s.inkFor("#5b8def", ["#1d2021", "#ffffff"]), "#1d2021");
  assert.equal(s.inkFor("#8f3f71", ["#1d2021", "#ffffff"]), "#ffffff");
  assert.equal(s.inkFor("nope", ["#ffffff", "#000000"]), "#ffffff");
});

test("lanes marks the first and last row of a block", () => {
  assert.deepEqual(s.lanes(1), [{ first: true, last: true }]);
  assert.deepEqual(s.lanes(3), [{ first: true, last: false }, { first: false, last: false }, { first: false, last: true }]);
  assert.deepEqual(s.lanes(0), []);
});

test("newSpace asks the hub for a named space, on a machine when there is one", () => {
  assert.equal(s.newSpace(null), "hub.new_space");
  assert.equal(s.newSpace(undefined), "hub.new_space");
  assert.equal(s.newSpace("vps"), "hub.new_space:vps");
});

test("sharedBranch names one shared branch, never master or main", () => {
  assert.equal(s.sharedBranch(["add-skill", "add-skill"]), "add-skill");
  assert.equal(s.sharedBranch(["master", "master"]), null);
  assert.equal(s.sharedBranch(["main"]), null);
  assert.equal(s.sharedBranch(["a", "b"]), null);
  assert.equal(s.sharedBranch(["a", null]), null);
});

test("sharedRepo names the repo only when every space is in the same one", () => {
  assert.equal(s.sharedRepo(["dotfiles", "dotfiles", "dotfiles"]), "dotfiles");
  assert.equal(s.sharedRepo(["dotfiles"]), "dotfiles");
  assert.equal(s.sharedRepo(["dotfiles", "api"]), null);
  assert.equal(s.sharedRepo(["dotfiles", null]), null);
  assert.equal(s.sharedRepo([]), null);
});

test("tabLabel prefers a tab name, then a pane name, then the agent, then the title", () => {
  assert.equal(s.tabLabel({ named: true, name: "fix login" }, []), "fix login");
  assert.equal(s.tabLabel({ named: false, name: "2" }, [{ name: "logs" }]), "2 · logs");
  assert.equal(s.tabLabel({ named: false, name: "2" }, [{ title: "zsh", program: {} }, { title: "x", program: { agent: true, name: "Claude Code" } }]), "2 · Claude Code");
  assert.equal(s.tabLabel({ named: false, name: "3" }, [{ title: "vim", program: {} }]), "3 · vim");
  assert.equal(s.tabLabel({ named: false, name: "1" }, [{ title: "thiago@vps:/tmp", program: { name: "zsh" } }]), "1 · zsh");
  assert.equal(s.tabLabel({ named: false, name: "1" }, [{ title: "~/dotfiles", program: { name: "zsh" } }]), "1 · zsh");
  assert.equal(s.tabLabel({ named: false, name: "1" }, []), "1");
});
