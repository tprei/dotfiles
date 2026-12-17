import { test } from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import * as s from "../mods/agentlist/strip.js";
import { sharedEntry } from "../mods/agentlist/prci.js";
import { SCALE, px } from "../mods/agentlist/scale.js";

const rows = [
  { address: "t1", pane: "p1", state: "working" },
  { address: "t2", pane: "p2", state: "blocked" },
  { address: "t3", pane: "p3", state: "working" },
  { address: "t4", pane: "p4", state: "idle" },
  { address: "vps/t1", pane: "vps/p1", state: "working" },
  { address: "t5", pane: "p5", state: "weird" },
];
const since = { t1: 300, t3: 100, "vps/t1": 200 };

test("px scales by 1.12 and rounds to half pixels", () => {
  assert.equal(SCALE, 1.12);
  assert.equal(px(16), 18);
  assert.equal(px(34), 38);
  assert.equal(px(11.5), 13);
  assert.equal(px(12.5), 14);
  assert.equal(px(30), 33.5);
  assert.equal(s.STRIP_HEIGHT, px(34));
});

test("inkOn picks the text color that contrasts more with the background", () => {
  assert.equal(s.inkOn("#fb4934", "#1d2021", "#ebdbb2"), "#1d2021");
  assert.equal(s.inkOn("#7a1010", "#1d2021", "#ebdbb2"), "#ebdbb2");
  assert.equal(s.inkOn("#ffffffcc", "#000000", "#ffffff"), "#000000");
  assert.equal(s.inkOn("red", "#000000", "#ffffff"), "#ffffff");
});

test("readMode defaults to the strip", () => {
  assert.equal(s.readMode(null), "strip");
  assert.equal(s.readMode("junk"), "strip");
  assert.equal(s.readMode("list"), "list");
});

test("counts tallies each state, unknown ones as idle", () => {
  assert.deepEqual(s.counts(rows), { blocked: 1, done: 0, working: 3, idle: 2 });
  assert.deepEqual(s.counts([]), { blocked: 0, done: 0, working: 0, idle: 0 });
});

test("leadState picks blocked, then done, then working, else nothing", () => {
  assert.equal(s.leadState({ blocked: 1, done: 2, working: 3, idle: 0 }), "blocked");
  assert.equal(s.leadState({ blocked: 0, done: 2, working: 3, idle: 0 }), "done");
  assert.equal(s.leadState({ blocked: 0, done: 0, working: 3, idle: 9 }), "working");
  assert.equal(s.leadState({ blocked: 0, done: 0, working: 0, idle: 9 }), null);
});

test("nextAgent starts with the longest in the state and cycles on from the focused one", () => {
  assert.equal(s.nextAgent(rows, "working", null, since).address, "t3");
  assert.equal(s.nextAgent(rows, "working", "t3", since).address, "vps/t1");
  assert.equal(s.nextAgent(rows, "working", "vps/t1", since).address, "t1");
  assert.equal(s.nextAgent(rows, "working", "t1", since).address, "t3");
  assert.equal(s.nextAgent(rows, "working", "t4", since).address, "t3");
  assert.equal(s.nextAgent(rows, "blocked", "t2", since).address, "t2");
  assert.equal(s.nextAgent(rows, "done", null, since), null);
});

test("nextAgent puts agents without a timestamp last", () => {
  const r = [{ address: "a", state: "done" }, { address: "b", state: "done" }];
  assert.equal(s.nextAgent(r, "done", null, { b: 5 }).address, "b");
});

test("sinceMap keeps listed agents with a timestamp", () => {
  const changed = { t1: { s: "working", at: 10 }, gone: { s: "idle", at: 5 }, t2: { s: "idle" } };
  assert.deepEqual(s.sinceMap([{ address: "t1" }, { address: "t2" }, { address: "t3" }], changed), { t1: 10 });
});

test("stateTip says how long, or the state alone without a time", () => {
  const now = 30 * 60000;
  assert.equal(s.stateTip("blocked", now - 26 * 60000, now), "Needs you for 26m");
  assert.equal(s.stateTip("done", now - 2 * 60000, now), "Done 2m ago");
  assert.equal(s.stateTip("working", now - 9 * 60000, now), "Working for 9m");
  assert.equal(s.stateTip("idle", 3600000, 4 * 3600000), "Idle for 3h");
  assert.equal(s.stateTip("working", null, now), "Working");
  assert.equal(s.stateTip("blocked", 0, now), "Needs you");
  assert.equal(s.stateTip("odd", null, now), "Idle");
});

test("duration rounds to minutes, hours, and days", () => {
  assert.equal(s.duration(30000), "<1m");
  assert.equal(s.duration(5 * 60000), "5m");
  assert.equal(s.duration(2 * 3600000), "2h");
  assert.equal(s.duration(3 * 86400000), "3d");
});

test("sharedEntry gives the prci shape the pill draws", () => {
  assert.equal(sharedEntry(null), null);
  assert.deepEqual(sharedEntry({ number: 7, url: "u", state: "open", ci: { state: "running", url: "c" } }), { number: 7, url: "u", state: "open", ci: "running", ciUrl: "c" });
  assert.deepEqual(sharedEntry({ number: 7, url: "u", state: "merged", ci: null }), { number: 7, url: "u", state: "merged", ci: "none", ciUrl: null });
});

test("agentlist's pill.js is a byte-identical copy of groups'", () => {
  const read = (mod) => readFileSync(new URL(`../mods/${mod}/pill.js`, import.meta.url), "utf8");
  assert.equal(read("agentlist"), read("groups"));
});

test("numbers the first nine agents in navigation order, unlisted ones after in model order", () => {
  const ordered = ["t3", "t1"];
  const all = ["t1", "t2", "t3", "t4"];
  assert.deepEqual([...s.jumpDigits(ordered, all)], [["t3", "1"], ["t1", "2"], ["t2", "3"], ["t4", "4"]]);
  const many = Array.from({ length: 12 }, (_, i) => `t${i}`);
  assert.equal(s.jumpDigits(many, many).size, 9);
  assert.equal(s.jumpDigits(many, many).get("t8"), "9");
});
