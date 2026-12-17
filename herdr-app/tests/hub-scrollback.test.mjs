import { test } from "node:test";
import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import {
  CODEX_ROLLOUT_TEXT, HC_NOTICES_FIRST, NVIM_FLAGS, codexRolloutScript, codexSource, scrollbackBody, scrollbackScript, shellQuote,
} from "../mods/hub/logic.js";

const run = (cmd, args, input) => {
  const r = spawnSync(cmd, args, { input, encoding: "utf8" });
  assert.equal(r.status, 0, r.stderr);
  return r.stdout;
};

const item = (it) => JSON.stringify({ type: "event_msg", timestamp: "t", payload: { type: "item_completed", turn_id: "u1", item: it } });

const rollout = [
  JSON.stringify({ type: "session_meta", payload: { id: "s1", session_id: "s1", cwd: "/home/me/api", cli_version: "0.175.0" } }),
  JSON.stringify({ type: "response_item", payload: { type: "message", role: "user", content: [{ type: "input_text", text: "AGENTS.md injected" }] } }),
  item({ type: "UserMessage", content: [{ type: "text", text: "Fix the login bug" }] }),
  item({ type: "Reasoning", summary_text: [], raw_content: [] }),
  item({ type: "AgentMessage", content: [{ type: "Text", text: "Looking at it." }], phase: "commentary" }),
  item({ type: "CommandExecution", command: ["/usr/bin/bash", "-lc", "rg -n login"], cwd: "file:///home/me", status: "completed", exit_code: 0, aggregated_output: "a.rb:1: login\n" }),
  item({ type: "CommandExecution", command: ["git", "status"], status: "failed", exit_code: 2, aggregated_output: "" }),
  item({ type: "McpToolCall", server: "toolshed", tool: "search", arguments: { query: "x" }, status: "completed", result: { content: [{ type: "text", text: "found" }] } }),
  item({
    type: "FileChange",
    status: "completed",
    changes: {
      "/r/a.rb": { type: "update", unified_diff: "@@ -1 +1 @@\n-old\n+new\n", move_path: null },
      "/r/new.md": { type: "add", content: "hello\n" },
    },
  }),
  JSON.stringify({ type: "event_msg", payload: { type: "token_count" } }),
  item({ type: "AgentMessage", content: [{ type: "Text", text: "Done." }], phase: "final_answer" }),
].join("\n");

test("the Codex rollout renders prompts, messages, commands, MCP calls and diffs in order", () => {
  assert.equal(run("jq", ["-Rrn", CODEX_ROLLOUT_TEXT], rollout), [
    "› Fix the login bug",
    "",
    "• Looking at it.",
    "",
    "$ rg -n login",
    "a.rb:1: login",
    "",
    "$ git status",
    "(exit 2)",
    "",
    `• Called toolshed.search({"query":"x"})`,
    "found",
    "",
    "• Edited /r/a.rb",
    "@@ -1 +1 @@",
    "-old",
    "+new",
    "",
    "• Added /r/new.md",
    "hello",
    "",
    "• Done.",
    "",
  ].join("\n"));
});

test("the Codex rendering skips a half-written line and prints nothing without items", () => {
  assert.match(run("jq", ["-Rrn", CODEX_ROLLOUT_TEXT], `${rollout}\n{"type":"event_msg","payl`), /• Done\.\n$/);
  assert.equal(run("jq", ["-Rrn", CODEX_ROLLOUT_TEXT], rollout.split("\n")[0]), "");
});

test("hc notices move from the end of the read to the top", () => {
  const read = "line 1\nline 2\n[hc] incomplete: older output may be missing\n\n";
  assert.equal(run("awk", [HC_NOTICES_FIRST], read), "[hc] incomplete: older output may be missing\n\nline 1\nline 2\n");
  assert.equal(run("awk", [HC_NOTICES_FIRST], "a\n[hc] in the middle\nb\n"), "a\n[hc] in the middle\nb\n");
});

test("codexSource spots Codex terminals and prefers the codex.transcript label", () => {
  assert.equal(codexSource({ program: { key: "claude" }, labels: {} }, { app: "claude-code" }), null);
  assert.deepEqual(codexSource({ program: { key: "codex" }, labels: { "codex.transcript": "/r.jsonl" }, foreground: { cwd: "/a" }, cwd: "/b" }, null), { transcript: "/r.jsonl", cwd: "/a" });
  assert.deepEqual(codexSource({ program: { key: "program" }, labels: {}, cwd: "/b" }, { app: "codex", cwd: "/p" }), { transcript: null, cwd: "/p" });
  assert.deepEqual(codexSource({ status: { app: "codex" }, cwd: "/b" }, null), { transcript: null, cwd: "/b" });
});

test("codexRolloutScript looks up the newest rollout started in the terminal's folder", () => {
  const s = codexRolloutScript({ transcript: null, cwd: "/home/me/api" });
  assert.match(s, /^r=''; /);
  assert.match(s, /rollout-\*\.jsonl\(N\.om\[1,30\]\)/);
  assert.match(s, /= '\/home\/me\/api' \] && \{ r=\$x; break; \}/);
  assert.ok(s.includes(`jq -Rrn ${shellQuote(CODEX_ROLLOUT_TEXT)} "$r" > "$f"`));
});

test("codexRolloutScript uses the label without a folder", () => {
  const s = codexRolloutScript({ transcript: "/x/rollout.jsonl", cwd: null });
  assert.match(s, /^r='\/x\/rollout\.jsonl'; \[ -r "\$r" \] \|\| r=; /);
  assert.doesNotMatch(s, /om\[1,30\]/);
});

test("scrollbackBody falls back to hc read for Codex and keeps hc read elsewhere", () => {
  const read = `hc read 't7' --lines 100000 | awk ${shellQuote(HC_NOTICES_FIRST)} > "$f"`;
  assert.equal(scrollbackBody("t7"), read);
  assert.ok(scrollbackBody("t7", { transcript: null, cwd: "/a" }).endsWith(`; } || ${read}`));
});

test("scrollbackScript opens nvim at the end and deletes the file on exit", () => {
  const s = scrollbackScript("t7", { transcript: null, cwd: "/a" });
  assert.match(s, /^f=\$\(mktemp /);
  assert.ok(s.includes(`; ${NVIM_FLAGS}; exec nvim "$@" + `));
  assert.match(s, /exec nvim "\$@" \+ -c "autocmd VimLeavePre \* call delete\('\$f'\)" "\$f"$/);
});

function nvimFlags({ lock, plugins }) {
  const home = run("mktemp", ["-d"], "").trim();
  if (lock) {
    run("mkdir", ["-p", `${home}/.config/nvim`], "");
    run("sh", ["-c", `cat > '${home}/.config/nvim/lazy-lock.json'`], JSON.stringify(Object.fromEntries(lock.map((n) => [n, { branch: "main", commit: "x" }]))));
  }
  for (const name of plugins) run("mkdir", ["-p", `${home}/.local/share/nvim/lazy/${name}`], "");
  const env = { ...process.env, HOME: home };
  delete env.XDG_CONFIG_HOME;
  delete env.XDG_DATA_HOME;
  const out = spawnSync("zsh", ["-f", "-c", `${NVIM_FLAGS}; print -r -- "$#:$*"`], { env, encoding: "utf8" });
  run("rm", ["-r", home], "");
  assert.equal(out.status, 0, out.stderr);
  return out.stdout.trim();
}

test("nvim keeps the user's config when every locked plugin is installed", () => {
  assert.equal(nvimFlags({ lock: ["lazy.nvim", "telescope.nvim"], plugins: ["lazy.nvim", "telescope.nvim"] }), "0:");
});

test("nvim keeps the user's config when there is no lazy lockfile", () => {
  assert.equal(nvimFlags({ lock: null, plugins: [] }), "0:");
});

test("nvim starts clean while plugins are still missing", () => {
  assert.equal(nvimFlags({ lock: ["lazy.nvim", "telescope.nvim"], plugins: ["lazy.nvim"] }), "3:--clean -c set number ignorecase smartcase");
  assert.equal(nvimFlags({ lock: ["lazy.nvim"], plugins: [] }), "3:--clean -c set number ignorecase smartcase");
});

const subagentRollout = (meta) => [
  JSON.stringify({ type: "session_meta", payload: { id: "s2", cwd: "/home/me/api", ...meta } }),
  item({ type: "UserMessage", content: [{ type: "text", text: "Review the diff" }] }),
].join("\n");

test("the whole Codex script runs in zsh and renders the session's own rollout found by folder", () => {
  const home = run("mktemp", ["-d"], "").trim();
  const dir = `${home}/.codex/sessions/2026/12/11`;
  run("mkdir", ["-p", dir], "");
  const write = (name, text, stamp) => {
    run("sh", ["-c", `cat > ${dir}/${name}`], text);
    run("touch", ["-t", stamp, `${dir}/${name}`], "");
  };
  write("rollout-a.jsonl", rollout.replace("/home/me/api", "/elsewhere"), "202612111200.04");
  write("rollout-b.jsonl", rollout.replace(`"session_meta","payload":{`, `"session_meta","payload":{"thread_source":"user","source":"cli",`), "202612111200.00");
  write("rollout-c.jsonl", subagentRollout({ thread_source: "subagent" }), "202612111200.01");
  write("rollout-d.jsonl", subagentRollout({ source: { subagent: { thread_spawn: { depth: 1, agent_path: "/root/gru_review" } } } }), "202612111200.02");
  const body = scrollbackBody("t7", { transcript: null, cwd: "/home/me/api" });
  const out = spawnSync("zsh", ["-f", "-c", `f=$(mktemp); ${body}; cat "$f"; rm -f "$f"`], { env: { ...process.env, HOME: home }, encoding: "utf8" });
  run("rm", ["-r", home], "");
  assert.equal(out.status, 0, out.stderr);
  assert.match(out.stdout, /^› Fix the login bug\n/);
  assert.match(out.stdout, /• Done\.\n$/);
});
