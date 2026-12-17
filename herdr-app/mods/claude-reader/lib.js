const FENCE = /^ {0,3}(`{3,}|~{3,})\s*([^`\s]*)/;
const HEADING = /^ {0,3}#{1,6}(\s|$)/;
const RULE = /^ {0,3}([-*_])( *\1){2,} *$/;
const BULLET = /^ {0,3}[-*+]\s+/;
const ORDERED = /^ {0,3}\d{1,9}[.)]\s+/;
const QUOTE = /^ {0,3}>/;
const TABLE_SEPARATOR = /^\s*\|?\s*:?-+:?\s*(\|\s*:?-+:?\s*)*\|?\s*$/;
const BLANK = /^\s*$/;

const isList = (line) => BULLET.test(line) || ORDERED.test(line);
const isTableStart = (lines, i) => lines[i].includes("|") && i + 1 < lines.length && lines[i + 1].includes("-") && TABLE_SEPARATOR.test(lines[i + 1]);
const interrupts = (lines, i) => FENCE.test(lines[i]) || HEADING.test(lines[i]) || RULE.test(lines[i]) || QUOTE.test(lines[i]) || BULLET.test(lines[i]) || isTableStart(lines, i);

function closesFence(line, open) {
  const match = /^ {0,3}(`{3,}|~{3,})\s*$/.exec(line);
  return Boolean(match) && match[1][0] === open[0] && match[1].length >= open.length;
}

export function splitBlocks(markdown) {
  const lines = String(markdown ?? "").replace(/\r\n?/g, "\n").split("\n");
  const blocks = [];
  const push = (kind, start, end, extra = {}) => blocks.push({ kind, text: lines.slice(start, end).join("\n").replace(/\s+$/, ""), start, end, ...extra });
  let i = 0;
  while (i < lines.length) {
    const line = lines[i];
    if (BLANK.test(line)) { i++; continue; }
    const start = i;
    const fence = FENCE.exec(line);
    if (fence) {
      i++;
      while (i < lines.length && !closesFence(lines[i], fence[1])) i++;
      i = Math.min(i + 1, lines.length);
      push("code", start, i, { lang: fence[2].toLowerCase() });
      continue;
    }
    if (HEADING.test(line)) { push("heading", start, ++i); continue; }
    if (RULE.test(line)) { push("rule", start, ++i); continue; }
    if (isTableStart(lines, i)) {
      i += 2;
      while (i < lines.length && !BLANK.test(lines[i]) && lines[i].includes("|")) i++;
      push("table", start, i);
      continue;
    }
    if (QUOTE.test(line)) {
      i++;
      while (i < lines.length && !BLANK.test(lines[i]) && !FENCE.test(lines[i]) && !HEADING.test(lines[i]) && !RULE.test(lines[i])) i++;
      push("quote", start, i);
      continue;
    }
    if (isList(line)) {
      i++;
      let inFence = null;
      while (i < lines.length) {
        const next = lines[i];
        if (inFence) { if (closesFence(next.trimStart(), inFence)) inFence = null; i++; continue; }
        if (BLANK.test(next)) {
          let j = i;
          while (j < lines.length && BLANK.test(lines[j])) j++;
          if (j < lines.length && (isList(lines[j]) || /^\s{2,}\S/.test(lines[j]))) { i = j; continue; }
          break;
        }
        if (/^\s{2,}/.test(next)) {
          const nested = FENCE.exec(next.trimStart());
          if (nested) inFence = nested[1];
          i++;
          continue;
        }
        if (isList(next)) { i++; continue; }
        if (FENCE.test(next) || HEADING.test(next) || RULE.test(next) || QUOTE.test(next) || isTableStart(lines, i)) break;
        i++;
      }
      push("list", start, i);
      continue;
    }
    i++;
    while (i < lines.length && !BLANK.test(lines[i]) && !interrupts(lines, i)) i++;
    push("paragraph", start, i);
  }
  return blocks;
}

export function fenceBody(text) {
  const lines = String(text).split("\n");
  const open = FENCE.exec(lines[0]);
  if (!open) return String(text);
  const body = lines.slice(1);
  if (body.length && closesFence(body[body.length - 1], open[1])) body.pop();
  return body.join("\n");
}

const LINKABLE = /\[[^\]\n]*\]\([^)\n]*\)|<https?:\/\/[^>\s]+>|(https?:\/\/[^\s<>()[\]`]*[^\s<>()[\]`.,;:!?'"*_~|])/g;

function linkifyText(text) {
  return text.replace(LINKABLE, (match, url) => (url ? `[${url}](${url})` : match));
}

function linkifyLine(line) {
  let out = "";
  let rest = line;
  for (;;) {
    const open = /`+/.exec(rest);
    if (!open) return out + linkifyText(rest);
    const close = rest.indexOf(open[0], open.index + open[0].length);
    if (close < 0) return out + linkifyText(rest);
    const end = close + open[0].length;
    out += linkifyText(rest.slice(0, open.index)) + rest.slice(open.index, end);
    rest = rest.slice(end);
  }
}

export function linkify(markdown) {
  let fence = null;
  return String(markdown ?? "").split("\n").map((line) => {
    const trimmed = line.trimStart();
    if (fence) {
      if (closesFence(trimmed, fence)) fence = null;
      return line;
    }
    const open = FENCE.exec(trimmed);
    if (open) { fence = open[1]; return line; }
    return linkifyLine(line);
  }).join("\n");
}

const QUOTE_LINES = 4;
const QUOTE_LINE_CHARS = 160;
const QUOTE_CHARS = 400;

export function shortenQuote(text) {
  const lines = String(text ?? "").replace(/\s+$/, "").split("\n").map((l) => l.replace(/\s+$/, ""));
  const clipLine = (l) => (l.length > QUOTE_LINE_CHARS ? l.slice(0, QUOTE_LINE_CHARS - 1) + "…" : l);
  if (lines.length <= QUOTE_LINES + 1 && lines.join("\n").length <= QUOTE_CHARS) return lines.map(clipLine).join("\n");
  return [...lines.slice(0, QUOTE_LINES).map(clipLine), "…"].join("\n");
}

export function quoteMarkdown(text) {
  return String(text ?? "").replace(/\s+$/, "").split("\n").map((l) => (l.trim() ? `> ${l}` : ">")).join("\n");
}

export const REVIEW_KEY = "review.items";

const isItem = (item) => Boolean(item) && typeof item === "object" && typeof item.id === "string";

export function reviewItems(store, terminal) {
  const list = store && typeof store === "object" ? store[terminal] : null;
  return Array.isArray(list) ? list.filter(isItem) : [];
}

export function withReviewItems(store, terminal, items) {
  const next = { ...(store && typeof store === "object" ? store : {}) };
  if (items.length) next[terminal] = items; else delete next[terminal];
  return next;
}

export function anchorRank(item, transcript, blockOrder) {
  const anchor = item.anchor;
  if (!anchor || anchor.transcript !== transcript || !blockOrder.has(anchor.block)) return null;
  return blockOrder.get(anchor.block);
}

export function orderReviewItems(items, transcript, blockOrder) {
  const at = (item) => Number(item.at) || 0;
  const ranked = items.map((item) => ({ item, rank: anchorRank(item, transcript, blockOrder) }));
  const anchored = ranked.filter((r) => r.rank !== null).sort((a, b) => a.rank - b.rank || at(a.item) - at(b.item));
  const rest = ranked.filter((r) => r.rank === null).sort((a, b) => at(a.item) - at(b.item));
  return [...anchored, ...rest].map((r) => r.item);
}

export function composeReview(items) {
  return items
    .map((item) => [String(item.quote ?? "").trim() ? quoteMarkdown(item.quote) : "", String(item.note ?? "").trim()].filter(Boolean).join("\n"))
    .filter(Boolean)
    .join("\n\n");
}

const firstLine = (text) => {
  const lines = String(text ?? "").trim().split("\n");
  return lines.length > 1 ? `${lines[0]} …` : lines[0];
};

export function activitySummary(activity) {
  const tools = activity.lines.filter((l) => l.tool);
  const notes = activity.lines.filter((l) => !l.tool);
  if (activity.lines.length === 1) {
    const only = activity.lines[0];
    return only.tool ? `${only.name}${only.text ? ` ${only.text}` : ""}` : only.text;
  }
  const counts = new Map();
  for (const t of tools) counts.set(t.name, (counts.get(t.name) ?? 0) + 1);
  const names = [...counts].sort((a, b) => b[1] - a[1]).map(([name, n]) => (n > 1 ? `${name} ×${n}` : name)).join(", ");
  const parts = [];
  if (tools.length) parts.push(`${tools.length} tool call${tools.length === 1 ? "" : "s"}: ${names}`);
  if (notes.length === 1) parts.push(notes[0].text);
  else if (notes.length) parts.push(`${notes.length} notices`);
  return parts.join(" · ");
}

export function headingText(markdown) {
  return String(markdown ?? "").trim().replace(/^ {0,3}#{1,6}\s*/, "").replace(/\s+#+\s*$/, "").replace(/(\*\*|__|`)/g, "");
}

export function buildDocument(entries) {
  const turns = [];
  let turn = null;
  let activity = null;
  const blocks = [];
  const addStop = (item) => {
    item.index = blocks.length;
    item.turn = turns.length - 1;
    blocks.push(item);
    turn.items.push(item);
  };
  for (const entry of entries) {
    if (!entry || typeof entry !== "object") continue;
    if (entry.k === "user" || !turn) {
      turn = { id: entry.id ?? `turn-${turns.length}`, prompt: entry.k === "user" ? entry.text ?? "" : null, items: [] };
      turns.push(turn);
      activity = null;
      if (entry.k === "user") continue;
    }
    if (entry.k === "text") {
      activity = null;
      splitBlocks(entry.text).forEach((block, index) => addStop({ type: "block", key: `${entry.id}#${index}`, lead: index === 0, ...block }));
    } else if (entry.k === "tool" || entry.k === "note") {
      const line = entry.k === "tool"
        ? { tool: true, name: String(entry.name ?? "tool"), text: String(entry.summary ?? ""), ...(entry.detail ? { detail: String(entry.detail) } : {}) }
        : { tool: false, text: firstLine(entry.text) };
      if (!activity) {
        activity = { type: "activity", kind: "activity", key: `act-${entry.id}`, lines: [] };
        addStop(activity);
      }
      activity.lines.push(line);
      activity.text = activity.lines.map((l) => (l.tool ? `${l.name} ${l.text}`.trim() : l.text)).join("\n");
    }
  }
  return { turns, blocks };
}

const SESSION_LABELS = { claude: "claude.transcript", codex: "codex.transcript" };

export function sessionKind(terminal) {
  if (!terminal || typeof terminal !== "object") return { kind: null, name: "nothing" };
  const labels = terminal.labels && typeof terminal.labels === "object" ? terminal.labels : {};
  const apps = [terminal.program?.key, terminal.status?.app, terminal.report?.app, terminal.agent, terminal.app]
    .filter((value) => typeof value === "string").map((value) => value.toLowerCase());
  const name = terminal.program?.name || terminal.program?.key || "an unknown program";
  if (apps.includes("codex") || labels[SESSION_LABELS.codex]) return { kind: "codex", name };
  if (apps.some((app) => app === "claude" || app === "claude-code") || labels[SESSION_LABELS.claude]) return { kind: "claude", name };
  return { kind: null, name };
}

export function sessionLabel(terminal, kind) {
  const label = terminal?.labels?.[SESSION_LABELS[kind]];
  return typeof label === "string" && label ? label : null;
}

export function sessionShortId(path) {
  const file = String(path ?? "").split("/").pop().replace(/\.jsonl$/, "");
  const uuid = /([0-9a-f]{8})-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.exec(file);
  return uuid ? uuid[1] : file.slice(0, 8);
}

export function activeBranch(links) {
  const parents = new Map();
  let leaf = null;
  for (const [uuid, parent] of links) {
    parents.set(uuid, parent);
    leaf = uuid;
  }
  const branch = new Set();
  for (let at = leaf; at && !branch.has(at); at = parents.get(at)) branch.add(at);
  return branch;
}

export function isPickerPrompt(text) {
  const trimmed = String(text ?? "").trimStart();
  return trimmed !== "" && !trimmed.startsWith("/") && !trimmed.startsWith("! ");
}

export function pickerPresses(promptsAfter) {
  return promptsAfter + 1;
}

export function rewindPresses(turns, turnIndex, branch = null) {
  const messageOf = (turn) => String(turn.id).split(":")[0];
  const counts = (turn) => turn.prompt !== null && isPickerPrompt(turn.prompt) && (!branch || branch.has(messageOf(turn)));
  const chosen = turns[turnIndex];
  if (!chosen || !counts(chosen)) return null;
  const later = new Set();
  for (const turn of turns.slice(turnIndex + 1)) {
    if (counts(turn) && messageOf(turn) !== messageOf(chosen)) later.add(messageOf(turn));
  }
  return pickerPresses(later.size);
}

const RULE_LINE = /^\s*─{10,}/;

export function promptText(lines) {
  let bottom = lines.length - 1;
  while (bottom >= 0 && !RULE_LINE.test(lines[bottom])) bottom--;
  if (bottom < 0) return null;
  let top = bottom - 1;
  while (top >= 0 && !RULE_LINE.test(lines[top])) top--;
  if (top < 0) return null;
  const box = lines.slice(top + 1, bottom);
  if (!box.length || !/^\s*❯/.test(box[0])) return null;
  return box.map((line, i) => (i === 0 ? line.replace(/^\s*❯\s?/, "") : line)).join("\n").trim();
}

export function pickerOpen(lines) {
  return lines.some((line) => /^\s*Rewind\s*$/.test(line)) && lines.some((line) => /Esc to cancel/.test(line));
}

export function estimateHeight(block, lineHeight) {
  if (block.kind === "activity") return lineHeight;
  const lines = String(block.text ?? "").split("\n").length;
  const wrapped = String(block.text ?? "").split("\n").reduce((n, l) => n + Math.max(1, Math.ceil(l.length / 110)), 0);
  if (block.kind === "table") return lines * lineHeight * 1.7 + 16;
  if (block.kind === "code") return lines * lineHeight + 28;
  return Math.max(lines, wrapped) * lineHeight + 12;
}

export function stepByHeight(blocks, from, direction, budget, lineHeight) {
  let index = from;
  let used = 0;
  while (index + direction >= 0 && index + direction < blocks.length) {
    used += estimateHeight(blocks[index + direction], lineHeight);
    index += direction;
    if (used >= budget) break;
  }
  return index;
}

const MODIFIER_ORDER = ["ctrl", "alt", "shift", "cmd"];
const MODIFIER_ALIASES = { control: "ctrl", ctrl: "ctrl", alt: "alt", option: "alt", shift: "shift", cmd: "cmd", super: "cmd", platform: "cmd", meta: "cmd" };
const SHIFTED = { "/": "?", "[": "{", "]": "}", ";": ":", "'": "\"", ",": "<", ".": ">", "-": "_", "=": "+", "\\": "|", "`": "~", "1": "!", "2": "@", "3": "#", "4": "$", "5": "%", "6": "^", "7": "&", "8": "*", "9": "(", "0": ")" };

function chord(mods, key) {
  return [...MODIFIER_ORDER.filter((m) => mods.has(m)), key].join("-");
}

export function normalizeKeys(keys) {
  const parts = String(keys).trim().toLowerCase().split("-");
  let key = parts.pop();
  if (key === "" && parts.length) { parts.pop(); key = "-"; }
  const mods = new Set(parts.map((p) => MODIFIER_ALIASES[p] ?? p));
  if (key === "esc") key = "escape";
  if (key === "return") key = "enter";
  return chord(mods, key);
}

export function eventChords(event) {
  const m = event?.modifiers ?? {};
  const mods = new Set();
  if (m.control) mods.add("ctrl");
  if (m.alt) mods.add("alt");
  if (m.shift) mods.add("shift");
  if (m.platform) mods.add("cmd");
  const raw = String(event?.key ?? "");
  if (/^[A-Z]$/.test(raw)) mods.add("shift");
  const key = raw.toLowerCase();
  const out = new Set([chord(mods, key)]);
  if (mods.has("shift")) {
    const unshifted = Object.entries(SHIFTED).find(([, v]) => v === key)?.[0];
    if (unshifted) out.add(chord(mods, unshifted));
    if (SHIFTED[key]) out.add(chord(new Set([...mods].filter((x) => x !== "shift")), SHIFTED[key]));
  }
  const typed = event?.key_char;
  if (typed && typed.length === 1 && !m.control && !m.alt && !m.platform) {
    out.add(typed.toLowerCase() === typed ? typed : `shift-${typed.toLowerCase()}`);
    if (SHIFTED[typed]) out.add(typed);
    const base = Object.entries(SHIFTED).find(([, v]) => v === typed)?.[0];
    if (base) out.add(`shift-${base}`);
  }
  return [...out];
}

export function parseKeymap(list) {
  const map = new Map();
  if (!Array.isArray(list)) return map;
  for (const entry of list) {
    if (!entry || typeof entry.keys !== "string" || typeof entry.action !== "string") continue;
    map.set(normalizeKeys(entry.keys), entry.action);
  }
  return map;
}

export function matchKey(keymap, event) {
  for (const c of eventChords(event)) if (keymap.has(c)) return keymap.get(c);
  return null;
}

const PLACEHOLDER = "[Pasted text #";

export const countPlaceholders = (lines) => (lines ? lines.reduce((n, line) => n + line.split(PLACEHOLDER).length - 1, 0) : null);

export const shouldExpand = (before, after) => before !== null && after !== null && after > before;

export function pickedIndexes(marks, anchor, cursor) {
  const picked = new Set(marks);
  if (anchor !== null && cursor >= 0) {
    for (let i = Math.min(anchor, cursor); i <= Math.max(anchor, cursor); i++) picked.add(i);
  }
  return [...picked].sort((a, b) => a - b);
}

export function pickedText(blocks, indexes) {
  const only = indexes.length === 1 ? blocks[indexes[0]] : null;
  if (only?.kind === "code") return fenceBody(only.text);
  return indexes.map((i) => blocks[i]?.text?.trim()).filter(Boolean).join("\n\n");
}

const escapeRegExp = (text) => text.replace(/[.*+?^${}()|[\]\\]/g, "\\$&");

export function searchPattern(query) {
  if (!query) return null;
  return new RegExp(escapeRegExp(query), query === query.toLowerCase() ? "gi" : "g");
}

const activityText = (activity) => activity.lines
  .map((line) => [line.tool ? `${line.name} ${line.text}`.trim() : line.text, line.detail ?? ""].filter(Boolean).join("\n"))
  .join("\n");

export function searchTargets(doc) {
  const targets = [];
  doc.turns.forEach((turn, t) => {
    if (turn.prompt !== null) targets.push({ key: `p-${turn.id}`, turn: t, block: null, text: turn.prompt });
    for (const item of turn.items) {
      if (item.kind === "activity") targets.push({ key: item.key, turn: t, block: item.index, text: activityText(item) });
      else if (item.kind === "heading") targets.push({ key: item.key, turn: t, block: item.index, text: headingText(item.text) });
      else {
        const text = linkify(item.text);
        const hidden = [...text.matchAll(LINK_DESTINATION)].map((m) => [m.index, m.index + m[0].length]);
        targets.push({ key: item.key, turn: t, block: item.index, text, hidden });
      }
    }
  });
  return targets;
}

const LINK_DESTINATION = /\]\([^)\n]*\)/g;

export function findMatches(targets, query) {
  const pattern = searchPattern(query);
  if (!pattern) return [];
  const matches = [];
  targets.forEach((target, i) => {
    const hidden = target.hidden ?? [];
    for (const m of target.text.matchAll(pattern)) {
      if (hidden.some(([from, to]) => m.index >= from && m.index < to)) continue;
      matches.push({ target: i, start: m.index, end: m.index + m[0].length });
    }
  });
  return matches;
}

const precedes = (a, b) => a.target < b.target || (a.target === b.target && a.start < b.start);

export function stepMatch(matches, from, direction) {
  if (!matches.length) return null;
  if (direction > 0) {
    const index = matches.findIndex((m) => precedes(from, m));
    return index >= 0 ? { index, wrapped: false } : { index: 0, wrapped: true };
  }
  for (let index = matches.length - 1; index >= 0; index--) if (precedes(matches[index], from)) return { index, wrapped: false };
  return { index: matches.length - 1, wrapped: true };
}

export function searchKey(event) {
  const m = event?.modifiers ?? {};
  if (m.control || m.platform) return null;
  if (event.key === "escape") return { kind: "cancel" };
  if (event.key === "enter") return { kind: "submit" };
  if (event.key === "backspace") return { kind: "backspace" };
  const text = String(event.key_char ?? "").replace(/[\r\n]/g, "");
  return text ? { kind: "type", text } : null;
}

export function lineSegments(text, ranges) {
  let offset = 0;
  return String(text).split("\n").map((line) => {
    const start = offset;
    const end = start + line.length;
    offset = end + 1;
    const cuts = ranges.filter((r) => r.start < end && r.end > start)
      .map((r) => ({ from: Math.max(r.start, start) - start, to: Math.min(r.end, end) - start, current: Boolean(r.current) }))
      .sort((a, b) => a.from - b.from);
    const segments = [];
    let at = 0;
    for (const cut of cuts) {
      if (cut.from > at) segments.push({ text: line.slice(at, cut.from), hit: null });
      segments.push({ text: line.slice(Math.max(at, cut.from), cut.to), hit: cut.current ? "current" : "match" });
      at = Math.max(at, cut.to);
    }
    if (at < line.length || !segments.length) segments.push({ text: line.slice(at), hit: null });
    return segments;
  });
}
