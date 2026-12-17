import { test } from "node:test";
import assert from "node:assert/strict";
import {
  attentionAgent, blockedBadge, forkAction, holdOnFailure, parseCommand, passesThrough, previousPane,
  namedArgs, newItemArgs, spaceMachineArg, processName, recordFocus, resumePlan, scrollbackScript, settleReturns, shellQuote, waitOutcome, splitAddress, windowTitle,
} from "../mods/hub/logic.js";

test("parseCommand splits on the first colon", () => {
  assert.deepEqual(parseCommand("jump"), { name: "jump", arg: "" });
  assert.deepEqual(parseCommand("nav:left"), { name: "nav", arg: "left" });
  assert.deepEqual(parseCommand("float:echo a:b"), { name: "float", arg: "echo a:b" });
});

test("passesThrough matches the TUI's program list", () => {
  for (const name of ["vim", "nvim", "vi", "lvim", "nvimx", "view", "fzf", "ssh", "mosh-client", "tmux", "herdr"]) {
    assert.equal(passesThrough(name, 2), true, name);
  }
  for (const name of ["zsh", "claude", "node", "nvim-qt", "sshd", ""]) {
    assert.equal(passesThrough(name, 2), false, name);
  }
});

test("passesThrough sends the key on when the tab has one pane", () => {
  assert.equal(passesThrough("zsh", 1), true);
});

test("processName drops a path", () => {
  assert.equal(processName({ name: "/opt/homebrew/bin/nvim" }), "nvim");
  assert.equal(processName(undefined), "");
});

test("attentionAgent prefers blocked, then done, newest first", () => {
  const list = [
    { address: "t1", status: "done", seq: 9 },
    { address: "t2", status: "blocked", seq: 3 },
    { address: "t3", status: "blocked", seq: 5 },
    { address: "t4", status: "working", seq: 10 },
  ];
  assert.equal(attentionAgent(list).address, "t3");
  assert.equal(attentionAgent(list.filter((a) => a.status !== "blocked")).address, "t1");
  assert.equal(attentionAgent([{ address: "t4", status: "idle", seq: 1 }]), null);
});

test("blockedBadge counts blocked agents", () => {
  assert.equal(blockedBadge([{ status: "blocked" }, { status: "blocked" }, { status: "done" }]), "2");
  assert.equal(blockedBadge([{ status: "working" }]), null);
});

test("windowTitle joins the shown space and tab", () => {
  const spaces = [
    { name: "a", active: false, tabs: [{ name: "1", active: true }] },
    { name: "api", active: true, tabs: [{ name: "1", active: false }, { name: "fix", active: true }] },
  ];
  assert.equal(windowTitle(spaces), "api · fix");
  assert.equal(windowTitle([]), null);
});

test("focus history gives the previous live pane of a tab", () => {
  let h = new Map();
  h = recordFocus(h, "tb1", "p1");
  h = recordFocus(h, "tb1", "p2");
  h = recordFocus(h, "tb2", "q1");
  assert.equal(previousPane(h, "tb1", ["p1", "p2"]), "p1");
  h = recordFocus(h, "tb1", "p1");
  assert.equal(previousPane(h, "tb1", ["p1", "p2"]), "p2");
  h = recordFocus(h, "tb1", "p3");
  assert.equal(previousPane(h, "tb1", ["p1", "p3"]), "p1");
  assert.equal(previousPane(h, "tb2", ["q1"]), null);
  assert.equal(previousPane(h, "tb9", []), null);
});

test("recordFocus keeps the same map when focus doesn't change", () => {
  const h = recordFocus(new Map(), "tb1", "p1");
  assert.equal(recordFocus(h, "tb1", "p1"), h);
  assert.equal(recordFocus(h, null, null), h);
});

const FORK_ARGV = ["claude", "--resume", "abc", "--fork-session"];
const laptop = {
  panes: [{ terminal: "t7", tab: "tb2", cwd: "/Users/me/repo" }],
  spaces: [
    { id: "sp1", name: "other", machine: null, tabs: [{ id: "tb1" }] },
    { id: "sp2", name: "impl", machine: null, tabs: [{ id: "tb2" }] },
    { id: "sp3", name: "last", machine: null, tabs: [{ id: "tb3" }] },
  ],
};
const local = { address: "t7", labels: { "claude.session": "abc" }, cwd: "/start" };

test("forkAction makes a new space after its grouped source, in the same group", () => {
  const groups = { groups: [{ id: "g1", name: "choose-plan" }], members: { sp2: "g1" } };
  assert.deepEqual(forkAction(local, { ...laptop, groups }), {
    args: { name: "impl-fork", folder: "/Users/me/repo", tab: "fork", argv: FORK_ARGV, machine: "" },
    source: "sp2",
    index: 3,
    group: "choose-plan",
  });
});

test("forkAction leaves the fork of an ungrouped source ungrouped", () => {
  const groups = { groups: [{ id: "g1", name: "choose-plan" }], members: { sp1: "g1" } };
  assert.equal(forkAction(local, { ...laptop, groups }).group, null);
  assert.equal(forkAction(local, laptop).group, null);
});

test("forkAction makes a space on a remote machine there", () => {
  const terminal = { address: "vps/t7", labels: { "claude.session": "abc" } };
  const panes = [{ terminal: "vps/t7", tab: "vps/tb1", cwd: "/home/me" }];
  const spaces = [{ id: "vps/sp1", name: "api", machine: "vps", tabs: [{ id: "vps/tb1" }] }];
  const action = forkAction(terminal, { panes, spaces });
  assert.equal(action.args.machine, "vps");
  assert.equal(action.index, 2);
});

test("forkAction explains a session without the label", () => {
  assert.match(forkAction({ address: "t1", labels: {} }, { panes: [], spaces: [] }).error, /before the herdr-app session hook/);
});

test("newItemArgs keeps the machine and folder the plain commands would use", () => {
  const local = { id: "sp1", machine: null };
  const remote = { id: "nas/sp2", machine: "nas" };
  assert.deepEqual(newItemArgs("space", { space: local, terminal: "t1", cwd: "/Users/me/repo" }), { machine: "", folder: "/Users/me/repo" });
  assert.deepEqual(newItemArgs("space", { space: remote, terminal: "nas/t1", cwd: "/home/me/repo" }), { machine: "nas", folder: "/home/me/repo" });
  assert.deepEqual(newItemArgs("tab", { space: remote, terminal: "nas/t1", cwd: "/home/me/repo" }), { space: "nas/sp2", folder: "/home/me/repo" });
});

test("newItemArgs leaves the folder to the default when the focus isn't a terminal on that machine", () => {
  assert.deepEqual(newItemArgs("tab", { space: { id: "sp1", machine: null }, terminal: null, cwd: null }), { space: "sp1" });
  assert.deepEqual(newItemArgs("space", { space: { id: "nas/sp2", machine: "nas" }, terminal: "t9", cwd: "/Users/me" }), { machine: "nas" });
  assert.deepEqual(newItemArgs("space", { space: null, terminal: null, cwd: null }), { machine: "" });
});

test("spaceMachineArg reads hub.new_space's optional machine", () => {
  assert.equal(spaceMachineArg(""), undefined);
  assert.equal(spaceMachineArg("nas"), "nas");
  assert.equal(spaceMachineArg("~"), null);
});

test("newItemArgs creates a space on the named machine, keeping the folder only from that machine", () => {
  const remote = { id: "nas/sp2", machine: "nas" };
  assert.deepEqual(newItemArgs("space", { space: remote, terminal: "nas/t1", cwd: "/home/me/repo", machine: "vps" }), { machine: "vps" });
  assert.deepEqual(newItemArgs("space", { space: { id: "sp1", machine: null }, terminal: "t1", cwd: "/Users/me", machine: "nas" }), { machine: "nas" });
  assert.deepEqual(newItemArgs("space", { space: remote, terminal: "nas/t1", cwd: "/home/me/repo", machine: "nas" }), { machine: "nas", folder: "/home/me/repo" });
  assert.deepEqual(newItemArgs("space", { space: remote, terminal: "t3", cwd: "/Users/me", machine: null }), { machine: "", folder: "/Users/me" });
  assert.deepEqual(newItemArgs("space", { space: remote, terminal: "nas/t1", cwd: "/home/me/repo", machine: undefined }), { machine: "nas", folder: "/home/me/repo" });
});

test("namedArgs adds a trimmed name, or none for an empty one", () => {
  assert.deepEqual(namedArgs({ space: "sp1" }, "  fix login "), { space: "sp1", name: "fix login" });
  assert.deepEqual(namedArgs({ space: "sp1" }, "   "), { space: "sp1" });
});

test("splitAddress separates the machine", () => {
  assert.deepEqual(splitAddress("t7"), { machine: null, local: "t7" });
  assert.deepEqual(splitAddress("vps/t7"), { machine: "vps", local: "t7" });
});

test("shellQuote survives single quotes", () => {
  assert.equal(shellQuote("it's"), `'it'\\''s'`);
});

test("scrollbackScript reads the terminal into a temp file and opens nvim at the end", () => {
  const s = scrollbackScript("t7");
  assert.match(s, /hc read 't7' --lines 100000 \| awk '.*' > "\$f"/);
  assert.match(s, /exec nvim "\$@" \+ .*VimLeavePre \* call delete\('\$f'\).* "\$f"$/);
});

test("settleReturns goes back when a shown tab closes", () => {
  const returns = new Map([["tbX", { before: "tb1", shown: true }]]);
  assert.deepEqual(settleReturns(returns, ["tb1", "tbX"], "tb2"), { returns: new Map([["tbX", { before: "tb1", shown: false }]]), select: null });
  assert.deepEqual(settleReturns(returns, ["tb1"], "tb2"), { returns: new Map(), select: "tb1" });
});

test("settleReturns stays put when the closed tab wasn't shown or the earlier tab is gone", () => {
  assert.equal(settleReturns(new Map([["tbX", { before: "tb1", shown: false }]]), ["tb1"], "tb1").select, null);
  assert.equal(settleReturns(new Map([["tbX", { before: "tb1", shown: true }]]), ["tb2"], "tb2").select, null);
});

test("waitOutcome reads hc wait's exit and timeout results", () => {
  const ended = `{"children":[],"ended":true,"exit_code":3,"reason":"exit","signal":null,"status":null,"terminal":"t40","turn":0}`;
  const timeout = `{"children":[],"ended":false,"exit_code":null,"reason":"timeout","signal":null,"status":null,"terminal":"t3j","turn":0}`;
  assert.deepEqual(waitOutcome(ended), { done: true, code: 3 });
  assert.deepEqual(waitOutcome(timeout), { done: false, pause: 0 });
});

test("waitOutcome pauses before waiting again on any other early return", () => {
  assert.deepEqual(waitOutcome(`{"ended":false,"reason":"message"}`), { done: false, pause: 1000 });
  assert.deepEqual(waitOutcome(""), { done: false, pause: 5000 });
  assert.deepEqual(waitOutcome(undefined), { done: false, pause: 5000 });
});

test("waitOutcome treats a vanished terminal as done", () => {
  const gone = `{"error":{"hint":"see \`hc ls --all\`","kind":"not_found","message":"no terminal \\"t3m\\""}}`;
  assert.deepEqual(waitOutcome(gone), { done: true, code: null, gone: true });
});

test("resumePlan removes finished tab runs and watches live ones on this computer", () => {
  const ls = JSON.stringify({
    hidden_finished: 0,
    machines: [{ name: "vps", state: "connected" }],
    terminals: [
      { address: "t3z", exit_code: 0, reason: "exited", state: "finished" },
      { address: "t40", exit_code: 3, reason: "exited", state: "finished" },
      { address: "t41", state: "live" },
      { address: "vps/t9", state: "finished" },
    ],
  });
  assert.deepEqual(resumePlan(ls), { remove: ["t3z", "t40"], watch: ["t41"] });
  assert.deepEqual(resumePlan("not json"), { remove: [], watch: [] });
});

test("holdOnFailure keeps the terminal open with the exit code on failure", () => {
  assert.equal(holdOnFailure("false"), `false || { s=$?; echo; echo "Failed (exit $s). Press Enter to close."; read; exit $s; }`);
});

test("tabRect is the active tab's area in the window", async () => {
  const { tabRect } = await import("../mods/hub/logic.js");
  const { readFileSync } = await import("node:fs");
  const tree = JSON.parse(readFileSync(new URL("../layouts/thiago.json", import.meta.url), "utf8"));
  assert.deepEqual(tabRect(tree, { width: 1900, height: 1000 }), { x: 276, y: 50, width: 1616, height: 914, inset: 15 });
  const panel = structuredClone(tree);
  panel.children[1].children[1].children[1].hidden = false;
  assert.deepEqual(tabRect(panel, { width: 1900, height: 1000 }), { x: 276, y: 50, width: 1240, height: 914, inset: 15 });
  const noSidebar = { ...tree, children: [{ ...tree.children[0], hidden: true }, tree.children[1]] };
  assert.equal(tabRect(noSidebar, { width: 1900, height: 1000 }).x, 8);
  assert.equal(tabRect({ type: "row", children: [{ type: "block", size: { weight: 1 } }, { content: { tab: "active" } }] }, { width: 900, height: 600 }), null);
  assert.equal(tabRect(tree, { width: 200, height: 1000 }), null);
});
