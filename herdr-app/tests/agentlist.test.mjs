import { test } from "node:test";
import assert from "node:assert/strict";
import * as p from "../mods/agentlist/prci.js";
import { rowLabel, trimTab } from "../mods/agentlist/label.js";
import * as s from "../mods/agentlist/sizing.js";

test("sectionFolded folds Idle by default and remembers the choice", () => {
  assert.equal(s.sectionFolded({}, "sec-1"), true);
  for (const id of ["sec-2", "sec-3", "sec-4"]) assert.equal(s.sectionFolded({}, id), false);
  assert.equal(s.sectionFolded({ "sec-1": false }, "sec-1"), false);
  assert.equal(s.sectionFolded({ "sec-4": true }, "sec-4"), true);
  assert.equal(s.sectionFolded({ "sec-1": "yes" }, "sec-1"), true);
});

test("readFolds tolerates junk", () => {
  assert.deepEqual(s.readFolds(null), {});
  assert.deepEqual(s.readFolds("nope"), {});
  assert.deepEqual(s.readFolds("[1]"), {});
  assert.deepEqual(s.readFolds('{"sec-1":false}'), { "sec-1": false });
});

test("contentHeight adds the title, headers, rows, and sub-agents", () => {
  const { top, header, row, sub, pad, empty, rail, railFoot } = s.HEIGHT;
  assert.equal(s.contentHeight({ headers: 3, rows: 2, subs: 1 }), top + 3 * header + 2 * row + sub + pad);
  assert.equal(s.contentHeight({ empty: true }), top + empty + pad);
  assert.equal(s.contentHeight({ rail: true, rows: 4 }), 4 * rail + railFoot);
});

test("fitHeight caps at 40% of the sidebar and never goes under the minimum", () => {
  assert.equal(s.fitHeight(200, 1000), 200);
  assert.equal(s.fitHeight(900, 1000), 400);
  assert.equal(s.fitHeight(20, 1000), s.MIN);
  assert.equal(s.fitHeight(500, 100), s.MIN);
  assert.equal(s.fitHeight(500, 0), 500);
});

test("rowLabel shows the space alone when the tab repeats it or is a number", () => {
  assert.deepEqual(rowLabel({ space: "feedbacks-me", tab: "feedbacks-me" }), { primary: "feedbacks-me", secondary: null, tooltip: "feedbacks-me" });
  assert.equal(rowLabel({ space: "feedbacks", tab: "2" }).secondary, null);
  assert.equal(rowLabel({ space: "feedbacks", tab: null }).secondary, null);
  assert.equal(rowLabel({ space: "Feedbacks", tab: "feedbacks" }).secondary, null);
});

test("rowLabel drops the space from the front of the tab", () => {
  const l = rowLabel({ space: "choose-plan-impl", tab: "choose-plan-impl-improve-if-case-fork" });
  assert.equal(l.primary, "choose-plan-impl");
  assert.equal(l.secondary, "improve-if-case-fork");
  assert.equal(l.tooltip, "choose-plan-impl · improve-if-case-fork");
  assert.equal(rowLabel({ space: "api", tab: "api: login fix" }).secondary, "login fix");
});

test("rowLabel keeps a tab that only shares letters with the space", () => {
  assert.equal(rowLabel({ space: "feedbacks", tab: "feedbacksmore" }).secondary, "feedbacksmore");
  assert.equal(rowLabel({ space: "choose-plan-impl", tab: "choose-plan" }).secondary, "choose-plan");
  assert.equal(rowLabel({ space: "web", tab: "Fix the login" }).secondary, "Fix the login");
});

test("rowLabel without a space falls back to the tab alone", () => {
  assert.deepEqual(rowLabel({ space: "", tab: "notes" }), { primary: "notes", secondary: null, tooltip: "notes" });
});

test("trimTab strips each name in turn and ignores empty ones", () => {
  assert.equal(trimTab("vps · space · work", "vps", "space"), "work");
  assert.equal(trimTab("work", "", null), "work");
  assert.equal(trimTab("  ", "a"), null);
});

const run = (conclusion, name = "build:x", status = "COMPLETED", detailsUrl = `https://ci/${name}`) => ({ __typename: "CheckRun", name, status, conclusion, detailsUrl });
const ctx = (state, context = "codeowner-approval") => ({ __typename: "StatusContext", context, state, targetUrl: "https://ci/status" });

test("lookupKey skips missing and default branches", () => {
  assert.equal(p.lookupKey(null, "/r", null), null);
  assert.equal(p.lookupKey(null, null, "feat"), null);
  assert.equal(p.lookupKey(null, "/r", "master"), null);
  assert.equal(p.lookupKey("vps", "/r", "main"), null);
  assert.equal(p.lookupKey(undefined, "/r", "feat"), JSON.stringify([null, "/r", "feat"]));
  assert.notEqual(p.lookupKey("vps", "/r", "feat"), p.lookupKey(null, "/r", "feat"));
});

test("prState maps lifecycle and drafts", () => {
  assert.equal(p.prState({ state: "OPEN", isDraft: false }), "open");
  assert.equal(p.prState({ state: "OPEN", isDraft: true }), "draft");
  assert.equal(p.prState({ state: "MERGED", isDraft: true }), "merged");
  assert.equal(p.prState({ state: "CLOSED" }), "closed");
  assert.equal(p.prState({}), null);
});

test("checkState covers check runs and status contexts", () => {
  assert.equal(p.checkState(run("SUCCESS")), "pass");
  assert.equal(p.checkState(run("SKIPPED")), "pass");
  assert.equal(p.checkState(run("FAILURE")), "fail");
  assert.equal(p.checkState(run("TIMED_OUT")), "fail");
  assert.equal(p.checkState(run("CANCELLED")), "stopped");
  assert.equal(p.checkState(run(null, "build:x", "IN_PROGRESS")), "running");
  assert.equal(p.checkState(run(null, "build:x", "QUEUED")), "running");
  assert.equal(p.checkState(run("WEIRD")), "unknown");
  assert.equal(p.checkState(ctx("PENDING")), "running");
  assert.equal(p.checkState(ctx("ERROR")), "fail");
  assert.equal(p.checkState(ctx("SUCCESS")), "pass");
});

test("ciState prefers build checks and ranks fail > running > stopped > pass", () => {
  assert.equal(p.ciState([]), null);
  assert.equal(p.ciState(undefined), null);
  assert.deepEqual(p.ciState([run("SUCCESS", "build:a"), ctx("PENDING")]), { state: "pass", url: "https://ci/build:a" });
  assert.deepEqual(p.ciState([run("SUCCESS", "build:a"), run(null, "build:b", "IN_PROGRESS"), run("FAILURE", "build:c")]), { state: "fail", url: "https://ci/build:c" });
  assert.deepEqual(p.ciState([run("SUCCESS", "build:a"), run(null, "build:b", "IN_PROGRESS")]), { state: "running", url: "https://ci/build:b" });
  assert.deepEqual(p.ciState([run("CANCELLED", "build:a")]), { state: "stopped", url: "https://ci/build:a" });
  assert.deepEqual(p.ciState([ctx("PENDING", "lint")]), { state: "running", url: "https://ci/status" });
});

test("ciState falls back to any url", () => {
  assert.deepEqual(p.ciState([run("FAILURE", "build:a", "COMPLETED", ""), run("SUCCESS", "build:b")]), { state: "fail", url: "https://ci/build:b" });
});

test("parsePr reads gh output and rejects junk", () => {
  const out = JSON.stringify({ number: 12, url: "https://g/pull/12", state: "OPEN", isDraft: true, statusCheckRollup: [run("SUCCESS")] });
  assert.deepEqual(p.parsePr(out), { number: 12, url: "https://g/pull/12", state: "draft", ci: { state: "pass", url: "https://ci/build:x" } });
  assert.equal(p.parsePr("not json"), null);
  assert.equal(p.parsePr(JSON.stringify({ number: 1, state: "OPEN" })), null);
  assert.equal(p.parsePr(JSON.stringify({ number: 1, url: "u", state: "???" })), null);
});

test("dueKeys respects the interval, in-flight lookups and the cap, oldest first", () => {
  const cache = new Map([["a", { at: 0 }], ["b", { at: 50000 }], ["c", { at: 1000 }]]);
  assert.deepEqual(p.dueKeys(["a", "b", "c", "d"], cache, new Set(), 61000), ["d", "a"]);
  assert.deepEqual(p.dueKeys(["a", "b", "c", "d"], cache, new Set(["d"]), 61000), ["a"]);
  assert.deepEqual(p.dueKeys(["a", "d"], cache, new Set(["x", "y"]), 61000), []);
  assert.deepEqual(p.dueKeys(["b", "b"], cache, new Set(), 61000), []);
  assert.deepEqual(p.dueKeys(["b", "b"], cache, new Set(), 110000), ["b"]);
});

test("sharedPrci publishes each agent's PR and maps CI to pass, fail, running, or none", () => {
  const pr = (number, state, ci) => ({ at: 1, result: { number, url: `https://g/pull/${number}`, state, ci } });
  const cache = new Map([
    ["k1", pr(1, "open", { state: "pass", url: "https://ci/1" })],
    ["k2", pr(2, "draft", { state: "stopped", url: "https://ci/2" })],
    ["k3", pr(3, "merged", null)],
    ["k4", { at: 1, result: null }],
  ]);
  const keys = new Map([["t1", "k1"], ["vps/t1", "k2"], ["t3", "k3"], ["t4", "k4"], ["t5", "missing"]]);
  assert.deepEqual(p.sharedPrci(keys, cache), {
    t1: { number: 1, url: "https://g/pull/1", state: "open", ci: "pass", ciUrl: "https://ci/1" },
    "vps/t1": { number: 2, url: "https://g/pull/2", state: "draft", ci: "none", ciUrl: "https://ci/2" },
    t3: { number: 3, url: "https://g/pull/3", state: "merged", ci: "none", ciUrl: null },
  });
  assert.deepEqual(p.sharedPrci(new Map(), cache), {});
});

test("parsePr reads gh output from a remote machine, whose stderr carries a log line", () => {
  const out = JSON.stringify({ number: 2947705, url: "https://g/pull/2947705", state: "OPEN", isDraft: false, statusCheckRollup: [] });
  assert.equal(p.parsePr(out).number, 2947705);
  assert.equal(p.parsePr(`[profile] loaded\n${out}`), null);
});

test("prune drops keys no agent uses", () => {
  const cache = new Map([["a", {}], ["b", {}]]);
  p.prune(cache, ["b"]);
  assert.deepEqual([...cache.keys()], ["b"]);
});
