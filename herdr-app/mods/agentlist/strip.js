import { px } from "./scale.js";

export const STATES = ["blocked", "done", "working"];
export const WORD = { blocked: "Needs you", done: "Done", working: "Working", idle: "Idle" };
export const STRIP_HEIGHT = px(34);

export const PULSE = { from: 0.6, to: 1, period: 1600 };

function luminance(hex) {
  const m = /^#?([0-9a-f]{6})/i.exec(String(hex ?? ""));
  if (!m) return null;
  const [r, g, b] = [0, 2, 4].map((i) => {
    const c = parseInt(m[1].slice(i, i + 2), 16) / 255;
    return c <= 0.03928 ? c / 12.92 : ((c + 0.055) / 1.055) ** 2.4;
  });
  return 0.2126 * r + 0.7152 * g + 0.0722 * b;
}

function contrast(a, b) {
  const [hi, lo] = [a, b].sort((x, y) => y - x);
  return (hi + 0.05) / (lo + 0.05);
}

export function inkOn(bg, dark, light) {
  const base = luminance(bg);
  const d = luminance(dark);
  const l = luminance(light);
  if (base == null || d == null || l == null) return light;
  return contrast(base, d) >= contrast(base, l) ? dark : light;
}

export function readMode(text) {
  return text === "list" ? "list" : "strip";
}

export function counts(rows) {
  const out = { blocked: 0, done: 0, working: 0, idle: 0 };
  for (const r of rows) out[r.state in out ? r.state : "idle"] += 1;
  return out;
}

export function leadState(count) {
  return STATES.find((s) => count[s] > 0) ?? null;
}

export function nextAgent(rows, state, current, since) {
  const at = (r) => since[r.address] ?? Infinity;
  const matching = rows.filter((r) => r.state === state).sort((x, y) => at(x) - at(y));
  if (!matching.length) return null;
  const i = matching.findIndex((r) => r.address === current);
  return matching[(i + 1) % matching.length];
}

export function sinceMap(list, changed) {
  const out = {};
  for (const a of list) if (typeof changed[a.address]?.at === "number") out[a.address] = changed[a.address].at;
  return out;
}

export function duration(ms) {
  const m = Math.floor(ms / 60000);
  if (m < 1) return "<1m";
  if (m < 60) return `${m}m`;
  const h = Math.floor(m / 60);
  return h < 24 ? `${h}h` : `${Math.floor(h / 24)}d`;
}

export function stateTip(state, since, now) {
  const word = WORD[state] ?? WORD.idle;
  if (typeof since !== "number" || !since) return word;
  const d = duration(Math.max(0, now - since));
  if (state === "blocked") return `Needs you for ${d}`;
  if (state === "done") return `Done ${d} ago`;
  if (state === "working") return `Working for ${d}`;
  return `Idle for ${d}`;
}

export function jumpDigits(ordered, all) {
  const listed = new Set(ordered);
  const order = [...ordered, ...all.filter((a) => !listed.has(a))];
  return new Map(order.slice(0, 9).map((address, i) => [address, String(i + 1)]));
}
