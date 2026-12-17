const GLYPHS = { ctrl: "⌃", alt: "⌥", shift: "⇧", cmd: "⌘", fn: "fn" };
const ORDER = ["ctrl", "alt", "shift", "cmd", "fn"];
const NAMES = { enter: "⏎", escape: "esc", tab: "⇥", space: "space", backspace: "⌫", left: "←", right: "→", up: "↑", down: "↓" };
const DIRECTIONS = ["left", "down", "up", "right"];

export const LABELS = [
  ["tab.select:N", "tab"],
  ["space.select:N", "space"],
  ["agent.select:N", "agent"],
  ["hub.nav", "pane"],
  ["mod.open:vicopy", "copy"],
  ["hub.reader", "reader"],
  ["mod.open:extrakto", "extract"],
  ["mod.open:picker", "switch"],
  ["hub.jump", "jump"],
  ["annotate.add", "annotate"],
  ["annotate.paste", "paste notes"],
  ["hub.new_tab", "new tab"],
  ["hub.new_space", "new space"],
  ["pane.split:right", "split right"],
  ["pane.split:down", "split down"],
  ["pane.zoom", "zoom"],
  ["mod.open:cheatsheet", "all keys"],
];

export function parseStroke(text) {
  const trailingDash = text.endsWith("--") || text === "-";
  const parts = trailingDash ? [...text.slice(0, -2).split("-").filter(Boolean), "-"] : text.split("-");
  const key = parts.pop();
  const held = new Set(parts.map((p) => p.toLowerCase()));
  return { mods: ORDER.filter((m) => held.has(m)).map((m) => GLYPHS[m]).join(""), key };
}

const keyName = (key) => NAMES[key.toLowerCase()] ?? (key.length === 1 ? key.toUpperCase() : key);

export function formatKeys(keys) {
  return String(keys ?? "").trim().split(/\s+/).filter(Boolean).map((s) => {
    const { mods, key } = parseStroke(s);
    return mods + keyName(key);
  }).join(" ");
}

export function liveBindings(bindings, layoutName) {
  const own = `layout:${layoutName}`;
  const list = Array.isArray(bindings) ? bindings : [];
  const mine = list.filter((b) => b.section === own);
  const taken = new Set(mine.map((b) => b.keys));
  return [...mine, ...list.filter((b) => b.section === "global" && !taken.has(b.keys))];
}

export function familyOf(action) {
  const numbered = /^(.+):([1-9])$/.exec(action ?? "");
  if (numbered) return `${numbered[1]}:N`;
  const nav = /^hub\.nav:(left|down|up|right)$/.exec(action ?? "");
  return nav ? "hub.nav" : action;
}

export const firstKey = (live, action) => live.find((b) => b.action === action)?.keys ?? null;

const single = (keys) => (keys && !/\s/.test(keys.trim()) ? parseStroke(keys.trim()) : null);

const sameMods = (strokes) => strokes.every((s) => s && s.mods === strokes[0].mods);

function numberedKeys(live, base) {
  const present = [];
  for (let n = 1; n <= 9; n++) {
    const keys = firstKey(live, `${base}:${n}`);
    if (keys) present.push({ n, keys, stroke: single(keys) });
  }
  if (!present.length) return null;
  const strokes = present.map((p) => p.stroke);
  const digits = present.every((p) => p.stroke?.key === String(p.n));
  const contiguous = present.every((p, i) => p.n === present[0].n + i);
  if (!digits || !contiguous || !sameMods(strokes)) return formatKeys(present[0].keys);
  const lo = present[0].n;
  const hi = present.at(-1).n;
  return strokes[0].mods + (lo === hi ? String(lo) : `${lo}-${hi}`);
}

function navKeys(live) {
  const present = DIRECTIONS.map((d) => firstKey(live, `hub.nav:${d}`)).filter(Boolean);
  if (!present.length) return null;
  const strokes = present.map(single);
  const letters = strokes.every((s) => s && s.key.length === 1);
  if (present.length !== DIRECTIONS.length || !letters || !sameMods(strokes)) return formatKeys(present[0]);
  return strokes[0].mods + strokes.map((s) => s.key.toLowerCase()).join("");
}

function keysFor(live, family) {
  if (family.endsWith(":N")) return numberedKeys(live, family.slice(0, -2));
  if (family === "hub.nav") return navKeys(live);
  const keys = firstKey(live, family);
  return keys ? formatKeys(keys) : null;
}

export function hints(bindings, layoutName) {
  const live = liveBindings(bindings, layoutName);
  const families = new Set(live.map((b) => familyOf(b.action)));
  return LABELS.filter(([family]) => families.has(family))
    .map(([family, label]) => ({ keys: keysFor(live, family), label }))
    .filter((h) => h.keys);
}

export function splitHeld(list, glyph = GLYPHS.alt) {
  const held = list.filter((h) => h.keys.includes(glyph)).map((h) => ({ ...h, keys: h.keys.replace(glyph, "") }));
  return { held, rest: list.filter((h) => !h.keys.includes(glyph)) };
}
