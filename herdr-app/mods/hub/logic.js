export const PASSTHROUGH = /^(view|l?n?vim?x?|fzf|ssh|mosh-client|tmux|herdr)$/;
export const NAV_KEYS = { left: "ctrl+h", down: "ctrl+j", up: "ctrl+k", right: "ctrl+l" };

export function parseCommand(command) {
  const at = command.indexOf(":");
  return at < 0 ? { name: command, arg: "" } : { name: command.slice(0, at), arg: command.slice(at + 1) };
}

export function processName(foreground) {
  return (foreground?.name ?? "").split("/").pop();
}

export function passesThrough(name, tabPanes) {
  return tabPanes <= 1 || PASSTHROUGH.test(name);
}

export function attentionAgent(agents) {
  for (const status of ["blocked", "done"]) {
    const found = agents.filter((a) => a.status === status).sort((a, b) => b.seq - a.seq)[0];
    if (found) return found;
  }
  return null;
}

export function blockedBadge(agents) {
  const n = agents.filter((a) => a.status === "blocked").length;
  return n ? String(n) : null;
}

export function windowTitle(spaces) {
  const space = spaces.find((s) => s.active);
  if (!space) return null;
  const tab = space.tabs.find((t) => t.active);
  return tab ? `${space.name} · ${tab.name}` : space.name;
}

export function recordFocus(history, tab, pane, limit = 16) {
  if (!tab || !pane) return history;
  const list = history.get(tab) ?? [];
  if (list[0] === pane) return history;
  const next = new Map(history);
  next.set(tab, [pane, ...list.filter((p) => p !== pane)].slice(0, limit));
  return next;
}

export function previousPane(history, tab, livePanes) {
  const live = new Set(livePanes);
  const list = (history.get(tab) ?? []).filter((p) => live.has(p));
  return list[1] ?? null;
}

export function settleReturns(returns, liveTabs, shownTab) {
  const live = new Set(liveTabs);
  const next = new Map();
  let select = null;
  for (const [tab, entry] of returns) {
    if (live.has(tab)) next.set(tab, { ...entry, shown: shownTab === tab });
    else if (entry.shown && live.has(entry.before)) select = entry.before;
  }
  return { returns: next, select };
}

export const THIS_COMPUTER = "~";

export function spaceMachineArg(arg) {
  if (!arg) return undefined;
  return arg === THIS_COMPUTER ? null : arg;
}

export function newItemArgs(kind, { space, terminal, cwd, machine }) {
  const target = machine === undefined ? space?.machine ?? null : machine;
  const sameMachine = terminal && splitAddress(terminal).machine === (kind === "space" ? target : space?.machine ?? null);
  const folder = sameMachine && cwd ? { folder: cwd } : {};
  if (kind === "space") return { machine: target ?? "", ...folder };
  return { ...(space ? { space: space.id } : {}), ...folder };
}

export function namedArgs(args, name) {
  const trimmed = (name ?? "").trim();
  return trimmed ? { ...args, name: trimmed } : args;
}

export function groupNameOf(groups, spaceId) {
  const id = groups?.members?.[spaceId];
  return id ? groups.groups?.find((g) => g.id === id)?.name ?? null : null;
}

export function forkAction(terminal, { panes, spaces, groups = null }) {
  const session = terminal?.labels?.["claude.session"];
  if (!session) return { error: "This Claude session started before the herdr-app session hook existed, so it has no claude.session label. Restart it to fork it." };
  const pane = panes.find((p) => p.terminal === terminal.address);
  const at = spaces.findIndex((s) => s.tabs.some((t) => t.id === pane?.tab));
  if (at < 0) return { error: `${terminal.address} isn't in a space.` };
  const space = spaces[at];
  const folder = pane.cwd ?? terminal.foreground?.cwd ?? terminal.cwd;
  const argv = ["claude", "--resume", session, "--fork-session"];
  return {
    args: { name: `${space.name}-fork`, folder, tab: "fork", argv, machine: space.machine ?? "" },
    source: space.id,
    index: at + 2,
    group: groupNameOf(groups, space.id),
  };
}

export function splitAddress(address) {
  const at = address.lastIndexOf("/");
  return at < 0 ? { machine: null, local: address } : { machine: address.slice(0, at), local: address.slice(at + 1) };
}

export function shellQuote(s) {
  return `'${String(s).replace(/'/g, `'\\''`)}'`;
}

export const HC_NOTICES_FIRST = [
  `{ l[NR] = $0 }`,
  `END {`,
  `n = NR; while (n > 0 && l[n] == "") n--;`,
  `e = n; while (e > 0 && l[e] ~ /^\\[hc\\] /) e--;`,
  `for (i = e + 1; i <= n; i++) print l[i];`,
  `if (n > e) print "";`,
  `for (i = 1; i <= e; i++) print l[i]`,
  `}`,
].join(" ");

export const CODEX_ROLLOUT_TEXT = `
def trim: sub("\\n+$"; "");
def lines: map(select(. != null and . != "") | tostring | trim) | join("\\n");
def texts: [.[]? | .text? // empty] | join("\\n");
def shell: if type == "array" then (if length >= 3 and (.[1] | test("^-l?c$")) then .[2] else join(" ") end) else tostring end;
def change: .key as $path | .value |
  [(if .type == "add" then "• Added " elif .type == "delete" then "• Deleted " else "• Edited " end) + $path
    + (if .move_path then " → " + .move_path else "" end), .unified_diff // .content] | lines;
def item:
  if .type == "UserMessage" then "› " + (.content | texts)
  elif .type == "AgentMessage" then "• " + (.content | texts)
  elif .type == "CommandExecution" then
    ["$ " + (.command | shell), .aggregated_output, (if (.exit_code // 0) != 0 then "(exit \\(.exit_code))" else null end)] | lines
  elif .type == "McpToolCall" then
    ["• Called " + (.server // "") + "." + (.tool // "") + "(" + ((.arguments // {}) | tojson) + ")", ((.result.content // []) | texts), .error] | lines
  elif .type == "FileChange" then [(.changes // {}) | to_entries[] | change] | join("\\n\\n")
  else empty end
  | trim | select(. != "");
[inputs | fromjson? | select(.type == "event_msg" and .payload.type == "item_completed") | .payload.item | item] | join("\\n\\n") | select(. != "")
`.trim();

export const ROLLOUT_OWN_CWD = `.payload | select(.thread_source != "subagent" and (.source | type != "object" or .subagent == null)) | .cwd // empty`;

export function codexRolloutScript({ transcript, cwd }) {
  const find = cwd
    ? [
      `if [ -z "$r" ] || [ ! -r "$r" ]; then r=; for x in ~/.codex/sessions/*/*/*/rollout-*.jsonl(N.om[1,30]); do`,
      `[ "$(head -n 1 "$x" | jq -r ${shellQuote(ROLLOUT_OWN_CWD)} 2>/dev/null)" = ${shellQuote(cwd)} ] && { r=$x; break; }; done; fi`,
    ].join(" ")
    : `[ -r "$r" ] || r=`;
  return [
    `r=${shellQuote(transcript ?? "")}`,
    find,
    `[ -n "$r" ] && jq -Rrn ${shellQuote(CODEX_ROLLOUT_TEXT)} "$r" > "$f" 2>/dev/null && [ -s "$f" ]`,
  ].join("; ");
}

export function scrollbackBody(localAddress, codex = null) {
  const read = `hc read ${shellQuote(localAddress)} --lines 100000 | awk ${shellQuote(HC_NOTICES_FIRST)} > "$f"`;
  return codex ? `{ ${codexRolloutScript(codex)}; } || ${read}` : read;
}

export const NVIM_FLAGS = [
  `l="\${XDG_CONFIG_HOME:-$HOME/.config}/nvim/lazy-lock.json"`,
  `p=( "\${XDG_DATA_HOME:-$HOME/.local/share}/nvim/lazy"/*(N/) )`,
  `if [ -f "$l" ] && [ \${#p} -lt "$(jq length "$l" 2>/dev/null || echo 1000000)" ]; then set -- --clean -c 'set number ignorecase smartcase'; else set --; fi`,
].join("; ");

export function scrollbackScript(localAddress, codex = null) {
  return [
    `f=$(mktemp "\${TMPDIR:-/tmp}/scrollback.XXXXXX")`,
    scrollbackBody(localAddress, codex),
    NVIM_FLAGS,
    `exec nvim "$@" + -c "autocmd VimLeavePre * call delete('$f')" "$f"`,
  ].join("; ");
}

export function codexSource(terminal, pane) {
  const codex = terminal?.program?.key === "codex" || terminal?.report?.app === "codex" || terminal?.status?.app === "codex" || pane?.app === "codex";
  if (!codex) return null;
  return { transcript: terminal.labels?.["codex.transcript"] ?? null, cwd: terminal.foreground?.cwd ?? pane?.cwd ?? terminal.cwd ?? null };
}

export const TABRUN_LABEL = "hub.tabrun";

export function waitOutcome(stdout) {
  let w = null;
  try { w = JSON.parse(stdout ?? ""); } catch {}
  if (w?.ended === true) return { done: true, code: w.exit_code ?? null };
  if (w?.ended === false) return { done: false, pause: w.reason === "timeout" ? 0 : 1000 };
  if (w?.error?.kind === "not_found") return { done: true, code: null, gone: true };
  return { done: false, pause: 5000 };
}

export function resumePlan(stdout) {
  let terminals = [];
  try { terminals = JSON.parse(stdout ?? "").terminals ?? []; } catch {}
  const local = terminals.filter((t) => !t.address.includes("/"));
  return {
    remove: local.filter((t) => t.state === "finished").map((t) => t.address),
    watch: local.filter((t) => t.state !== "finished").map((t) => t.address),
  };
}

export function holdOnFailure(line) {
  return `${line} || { s=$?; echo; echo "Failed (exit $s). Press Enter to close."; read; exit $s; }`;
}

function tabInsets(node) {
  if (!node || typeof node !== "object") return null;
  if (node.content?.tab === "active") return { left: 0, top: 0, right: 0, bottom: 0, border: Number(node.content.pane?.border?.width) || 0 };
  const kids = (Array.isArray(node.children) ? node.children : []).filter((kid) => !kid?.hidden);
  const padding = Number(node.padding) || 0;
  const gap = Number(node.gap) || 0;
  for (const [i, kid] of kids.entries()) {
    const inner = tabInsets(kid);
    if (!inner) continue;
    const out = { ...inner, left: inner.left + padding, top: inner.top + padding, right: inner.right + padding, bottom: inner.bottom + padding };
    if (node.type !== "row" && node.type !== "column") return out;
    const [before, after] = [kids.slice(0, i), kids.slice(i + 1)];
    if ([...before, ...after].some((sibling) => typeof sibling.size?.px !== "number")) return null;
    const span = (list) => list.reduce((sum, sibling) => sum + sibling.size.px + gap, 0);
    const [start, end] = node.type === "row" ? ["left", "right"] : ["top", "bottom"];
    return { ...out, [start]: out[start] + span(before), [end]: out[end] + span(after) };
  }
  return null;
}

export function tabRect(tree, view) {
  const insets = tabInsets(tree);
  if (!insets) return null;
  const width = view.width - insets.left - insets.right;
  const height = view.height - insets.top - insets.bottom;
  if (width <= 0 || height <= 0) return null;
  return { x: insets.left, y: insets.top, width, height, inset: insets.border + (Number(tree.terminal_padding?.[0]) || 0) };
}
