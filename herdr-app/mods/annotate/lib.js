export const REVIEW_KEY = "review.items";
export const PENDING_KEY = "annotate.pending";
export const COLLAPSED_KEY = "annotate.collapsed";
export const CARD_KEY = "annotate.card";
export const CARD_ACTIONS = new Set(["focus", "down", "up", "edit", "delete", "help", "leave"]);

export const ROWS_PER_READ = 128;

export function ordered(selection) {
  const { start, end } = selection;
  const reversed = end.row < start.row || (end.row === start.row && end.col < start.col);
  return reversed ? [end, start] : [start, end];
}

export const isPoint = (selection) =>
  selection.start.row === selection.end.row && selection.start.col === selection.end.col;

export const selectionKey = (terminal, { start, end }) => `${terminal}@${start.row},${start.col},${end.row},${end.col}`;

export const isAgent = (agentList, terminal) => agentList.some((a) => a.address === terminal);

export function selectedText(read, selection) {
  const [a, b] = ordered(selection);
  let out = " ".repeat(a.col);
  for (let from = a.row; from <= b.row; from += ROWS_PER_READ) {
    const got = read(from, Math.min(ROWS_PER_READ, b.row - from + 1));
    if (!got) return null;
    got.rows.forEach((r, i) => {
      const row = from + i;
      let col = 0;
      let line = "";
      for (const c of r.cells) {
        if ((row > a.row || col >= a.col) && (row < b.row || col <= b.col)) line += c.text || " ";
        col += c.wide ? 2 : 1;
      }
      if (row === b.row) out += line.trimEnd();
      else out += r.wrapped ? line : line.trimEnd() + "\n";
    });
  }
  return out;
}

const FENCE = /^\s*```/;
const LIST = /^\s*([-*+•]|\d+[.)])\s/;
const BULLET = /^(\s*)[⏺●•] /;

export function clean(text) {
  const lines = String(text ?? "").split("\n");
  lines[0] = lines[0].replace(BULLET, (_m, pad) => pad + "  ");
  const filled = lines.filter((l) => l.trim());
  if (!filled.length) return "";
  const indent = Math.min(...filled.map((l) => l.match(/^ */)[0].length));
  const out = [];
  let fenced = false;
  let joinable = false;
  for (const raw of lines) {
    const line = raw.slice(indent).trimEnd();
    if (FENCE.test(line)) {
      fenced = !fenced;
      out.push(line.trim());
      joinable = false;
    } else if (fenced) {
      out.push(line);
    } else if (!line.trim()) {
      if (out.length && out[out.length - 1] !== "") out.push("");
      joinable = false;
    } else if (joinable && !LIST.test(line)) {
      out[out.length - 1] += " " + line.trim();
    } else {
      out.push(LIST.test(line) ? line : line.trim());
      joinable = true;
    }
  }
  return out.join("\n").trim();
}

const isItem = (item) => Boolean(item) && typeof item === "object" && typeof item.id === "string";

export function itemsFor(store, terminal) {
  const list = store && typeof store === "object" ? store[terminal] : null;
  return Array.isArray(list) ? list.filter(isItem) : [];
}

export function withItems(store, terminal, items) {
  const next = { ...(store && typeof store === "object" ? store : {}) };
  if (items.length) next[terminal] = items;
  else delete next[terminal];
  return next;
}

export function makeItem(quote, note, now, salt) {
  return { id: `a${now.toString(36)}${salt}`, quote, note: String(note ?? "").trim(), at: now };
}

export const addItem = (store, terminal, item) => withItems(store, terminal, [...itemsFor(store, terminal), item]);

export const setNote = (store, terminal, id, note) =>
  withItems(store, terminal, itemsFor(store, terminal).map((item) => (item.id === id ? { ...item, note: String(note ?? "").trim() } : item)));

export const removeItem = (store, terminal, id) =>
  withItems(store, terminal, itemsFor(store, terminal).filter((item) => item.id !== id));

export const removeItems = (store, terminal, ids) =>
  withItems(store, terminal, itemsFor(store, terminal).filter((item) => !ids.includes(item.id)));

export function orderItems(items) {
  const at = (item) => Number(item.at) || 0;
  const anchored = items.filter((item) => item.anchor);
  const rest = items.filter((item) => !item.anchor).sort((x, y) => at(x) - at(y));
  return [...anchored, ...rest];
}

export const quoteMarkdown = (text) =>
  String(text ?? "").replace(/\s+$/, "").split("\n").map((l) => (l.trim() ? `> ${l}` : ">")).join("\n");

export function compose(items) {
  return items
    .map((item) => [String(item.quote ?? "").trim() ? quoteMarkdown(item.quote) : "", String(item.note ?? "").trim()].filter(Boolean).join("\n"))
    .filter(Boolean)
    .join("\n\n");
}

export const clampCursor = (cursor, count) => (count ? Math.min(Math.max(0, cursor), count - 1) : 0);

const SHIFTED = {
  "`": "~", "1": "!", "2": "@", "3": "#", "4": "$", "5": "%", "6": "^", "7": "&", "8": "*", "9": "(", "0": ")",
  "-": "_", "=": "+", "[": "{", "]": "}", "\\": "|", ";": ":", "'": "\"", ",": "<", ".": ">", "/": "?",
};
const MODIFIERS = ["ctrl", "alt", "shift", "cmd", "fn"];
const MODIFIER_NAMES = { control: "ctrl", option: "alt", platform: "cmd", super: "cmd", function: "fn" };

function split(keystroke) {
  const parts = keystroke.split("-");
  let key = parts.pop();
  if (key === "" && parts.length && parts[parts.length - 1] === "") {
    parts.pop();
    key = "-";
  }
  return { mods: new Set(parts.map((m) => MODIFIER_NAMES[m] ?? m)), key };
}

export function canonical(keystroke) {
  const { mods, key: raw } = split(keystroke);
  let key = raw;
  if (mods.has("shift") && SHIFTED[key]) {
    mods.delete("shift");
    key = SHIFTED[key];
  } else if (mods.has("shift") && /^[a-z]$/.test(key)) {
    key = key.toUpperCase();
    mods.delete("shift");
  } else if (/^[A-Z]$/.test(key)) {
    mods.delete("shift");
  }
  return [...MODIFIERS.filter((m) => mods.has(m)), key].join("-");
}

export function parseKeys(entries) {
  const map = new Map();
  for (const entry of Array.isArray(entries) ? entries : []) {
    if (typeof entry?.keys === "string" && typeof entry?.action === "string") map.set(canonical(entry.keys), entry.action);
  }
  return map;
}

export function actionFor(map, event) {
  const m = event.modifiers ?? {};
  const candidates = [canonical(event.keystroke ?? event.key ?? "")];
  if (event.key_char && event.key_char.length === 1 && !m.control && !m.alt && !m.platform) candidates.push(canonical(event.key_char));
  for (const k of candidates) if (map.has(k)) return map.get(k);
  return null;
}

const MOD_GLYPHS = [["ctrl", "⌃"], ["alt", "⌥"], ["shift", "⇧"], ["cmd", "⌘"]];
const KEY_GLYPHS = {
  enter: "⏎", escape: "esc", tab: "⇥", backspace: "⌫", delete: "⌦", space: "␣",
  up: "↑", down: "↓", left: "←", right: "→", pageup: "⇞", pagedown: "⇟",
};

export function keyLabel(keystroke) {
  if (!keystroke) return "";
  const { mods, key } = split(keystroke);
  const glyphs = MOD_GLYPHS.filter(([m]) => mods.has(m)).map(([, g]) => g).join("");
  return glyphs + (KEY_GLYPHS[key] ?? (key.length === 1 ? key.toUpperCase() : key));
}

export function bindingFor(bindings, action, layout) {
  const order = [`layout:${layout}`, "global", "terminal"];
  const found = bindings.filter((b) => b.action === action && order.includes(b.section))
    .sort((a, b) => order.indexOf(a.section) - order.indexOf(b.section));
  return found[0]?.keys ?? null;
}

export function keyFor(entries, action) {
  return (Array.isArray(entries) ? entries : []).find((entry) => entry?.action === action)?.keys ?? null;
}

export function above(pointer, size, gap) {
  if (!pointer) return "pointer";
  return { x: Math.max(0, pointer.x - size.width / 2), y: Math.max(0, pointer.y - size.height - gap) };
}

export function parseCommand(command) {
  const cut = command.indexOf(":");
  return cut < 0 ? { name: command, arg: null } : { name: command.slice(0, cut), arg: command.slice(cut + 1) || null };
}

export const SCREEN_ROWS = 60;
const PLACEHOLDER = "[Pasted text #";

export const rowLines = (rows) => rows.map((row) => row.cells.map((cell) => cell.text || " ").join("").replace(/\s+$/, ""));

export const countPlaceholders = (lines) => (lines ? lines.reduce((n, line) => n + line.split(PLACEHOLDER).length - 1, 0) : null);

export const shouldExpand = (before, after) => before !== null && after !== null && after > before;

export const resumeCommand = (from, pasted) => (from === "vicopy" ? (pasted ? "vicopy.quit" : "vicopy.resume") : null);
