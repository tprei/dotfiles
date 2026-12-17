export const readRecord = (value) => (value && typeof value === "object" && !Array.isArray(value) ? value : {});

export function shortName(name, groupName) {
  if (!groupName || name === groupName) return name;
  const prefix = `${groupName}-`;
  return name.length > prefix.length && name.toLowerCase().startsWith(prefix.toLowerCase()) ? name.slice(prefix.length) : name;
}

export function selectRange(order, anchor, target) {
  const to = order.indexOf(target);
  if (to === -1) return [];
  const from = order.indexOf(anchor);
  if (from === -1) return [target];
  return order.slice(Math.min(from, to), Math.max(from, to) + 1);
}

export function toggleIn(selected, id) {
  const next = new Set(selected);
  next.has(id) ? next.delete(id) : next.add(id);
  return next;
}

export const keepExisting = (selected, ids) => {
  const known = new Set(ids);
  const next = new Set([...selected].filter((id) => known.has(id)));
  return next.size === selected.size ? selected : next;
};

export function targets(selected, id) {
  return selected.has(id) && selected.size > 1 ? [...selected] : [id];
}

export function headerMachines(spaces, extra = []) {
  const named = [...spaces.map((s) => s.machine), ...extra].filter(Boolean);
  return [...new Set(named)].sort();
}

const RANK = { blocked: 4, done: 3, working: 2, idle: 1 };

export function urgentAgent(list) {
  return list.reduce((top, a) => ((RANK[a.status] ?? 0) > (RANK[top?.status] ?? 0) ? a : top), null);
}

export function avatar(emoji, agent) {
  if (emoji) return { emoji };
  if (agent?.program?.icon) return { program: agent.program };
  return { terminal: true };
}

export function nameTone(status, active) {
  if (status === "blocked") return "blocked";
  return active || status === "working" || status === "done" ? "foreground" : "muted";
}

export const isBlocked = (status) => status === "blocked";

export const waitText = (since, now) => (Number.isFinite(since) && since > 0 ? ago(now - since) : "!");

export function ago(ms) {
  const m = Math.floor(Math.max(0, ms) / 60000);
  if (m < 1) return "<1m";
  if (m < 60) return `${m}m`;
  const h = Math.floor(m / 60);
  return h < 24 ? `${h}h` : `${Math.floor(h / 24)}d`;
}

const STATE_WORD = { blocked: "Needs you", done: "Done", working: "Working", idle: "Idle" };

export function stateTip(status, since, now) {
  const word = STATE_WORD[status];
  if (!word) return null;
  if (!since) return word;
  const d = ago(now - since);
  if (status === "done") return `Done ${d} ago`;
  return `${word} for ${d}`;
}

export function distinctPrs(addresses, prci) {
  const seen = new Map();
  for (const a of addresses) {
    const pr = prci?.[a];
    if (pr?.number && !seen.has(pr.url ?? pr.number)) seen.set(pr.url ?? pr.number, pr);
  }
  return [...seen.values()];
}

export function pillPlace(prCount, listsTabs) {
  if (prCount === 1) return "space";
  if (prCount > 1 && listsTabs) return "tabs";
  return null;
}

export const blockedSpaces = (statuses) => statuses.filter((s) => s === "blocked").length;

function luminance(hex) {
  const m = /^#?([0-9a-f]{6})/i.exec(hex ?? "");
  if (!m) return null;
  const [r, g, b] = [0, 2, 4].map((i) => parseInt(m[1].slice(i, i + 2), 16) / 255)
    .map((c) => (c <= 0.03928 ? c / 12.92 : ((c + 0.055) / 1.055) ** 2.4));
  return 0.2126 * r + 0.7152 * g + 0.0722 * b;
}

const contrast = (a, b) => (Math.max(a, b) + 0.05) / (Math.min(a, b) + 0.05);

export function inkFor(fill, inks) {
  const base = luminance(fill);
  if (base === null) return inks[0];
  return inks.reduce((best, ink) => {
    const l = luminance(ink);
    return l !== null && contrast(base, l) > contrast(base, luminance(best) ?? base) ? ink : best;
  });
}

export function lanes(count) {
  return Array.from({ length: count }, (_, i) => ({ first: i === 0, last: i === count - 1 }));
}

export const newSpace = (machine) => (machine ? `hub.new_space:${machine}` : "hub.new_space");

export function sharedBranch(branches) {
  const one = sharedRepo(branches);
  return one === "master" || one === "main" ? null : one;
}

export function sharedRepo(repos) {
  if (!repos.length || repos.some((r) => !r)) return null;
  return repos.every((r) => r === repos[0]) ? repos[0] : null;
}

export function tabLabel(tab, tabPanes) {
  if (tab.named) return tab.name;
  const lead = tabPanes.find((p) => p.name) ?? tabPanes.find((p) => p.program?.agent) ?? tabPanes[0];
  const title = lead?.title && !/@|^[~/]/.test(lead.title) ? lead.title : null;
  const what = lead?.name || (lead?.program?.agent ? lead.program.name : title ?? lead?.program?.name) || "";
  return what ? `${tab.name} · ${what}` : tab.name;
}
