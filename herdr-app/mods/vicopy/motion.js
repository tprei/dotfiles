const CHUNK = 128;
const WINDOW = 256;

export function rowInfo(raw) {
  let col = 0;
  let last = -1;
  const cells = raw.cells.map((cell) => {
    const width = cell.wide ? 2 : 1;
    const info = { text: cell.text, col, width };
    if (cell.text.trim()) last = col;
    col += width;
    return info;
  });
  return { cells, wrapped: raw.wrapped, width: col, last };
}

export function makeReader(fetch) {
  const cache = new Map();
  let total = null;
  const load = (r) => {
    const from = Math.max(0, r - CHUNK / 2);
    const got = fetch(from, CHUNK);
    if (!got) return false;
    total = got.total;
    got.rows.forEach((raw, i) => cache.set(from + i, rowInfo(raw)));
    return true;
  };
  load(0);
  return {
    get total() {
      return total ?? 0;
    },
    row(r) {
      if (r < 0 || total === null || r >= total) return null;
      if (!cache.has(r) && !load(r)) return null;
      return cache.get(r) ?? null;
    },
  };
}

const isBlank = (info) => info.last < 0;
const continues = (reader, r) => Boolean(reader.row(r - 1)?.wrapped);

export function clampCol(reader, r, want) {
  const info = reader.row(r);
  if (!info || isBlank(info)) return 0;
  const limit = Math.min(want, info.last);
  return info.cells.filter((c) => c.col <= limit).pop()?.col ?? 0;
}

export function lineStart(reader, r) {
  while (r > 0 && continues(reader, r)) r--;
  return r;
}

export function lineEnd(reader, r) {
  while (reader.row(r)?.wrapped && r + 1 < reader.total) r++;
  return r;
}

export function lastContentRow(reader, len) {
  for (let r = reader.total - 1; r >= Math.max(0, reader.total - len); r--) {
    if (!isBlank(reader.row(r))) return r;
  }
  return reader.total - 1;
}

export function pageRows(action, len) {
  const half = Math.max(1, Math.floor(len / 2));
  return { half_page_up: -half, half_page_down: half, page_up: -len, page_down: len }[action] ?? 0;
}

export function moveCursor(reader, { cursor, want }, action, len) {
  const total = reader.total;
  const vertical = (row) => {
    const r = Math.max(0, Math.min(total - 1, row));
    return { cursor: { row: r, col: clampCol(reader, r, want) }, want };
  };
  const info = reader.row(cursor.row);
  switch (action) {
    case "left": {
      const prev = info?.cells.filter((c) => c.col < cursor.col).pop();
      if (prev) return { cursor: { row: cursor.row, col: prev.col }, want: prev.col };
      if (continues(reader, cursor.row)) {
        const col = clampCol(reader, cursor.row - 1, Infinity);
        return { cursor: { row: cursor.row - 1, col }, want: col };
      }
      return { cursor, want };
    }
    case "right": {
      const next = info?.cells.find((c) => c.col > cursor.col && (info.wrapped || c.col <= info.last));
      if (next) return { cursor: { row: cursor.row, col: next.col }, want: next.col };
      if (info?.wrapped) return { cursor: { row: cursor.row + 1, col: 0 }, want: 0 };
      return { cursor, want };
    }
    case "up": return vertical(cursor.row - 1);
    case "down": return vertical(cursor.row + 1);
    case "line_start": return { cursor: { row: lineStart(reader, cursor.row), col: 0 }, want: 0 };
    case "line_end": {
      const row = lineEnd(reader, cursor.row);
      return { cursor: { row, col: clampCol(reader, row, Infinity) }, want: Infinity };
    }
    case "top": return { cursor: { row: 0, col: 0 }, want: 0 };
    case "bottom": return { cursor: { row: lastContentRow(reader, len), col: 0 }, want: 0 };
    default: return vertical(cursor.row + pageRows(action, len));
  }
}

const SPACE = 0;
const PUNCT = 1;
const WORD = 2;
const EMPTY = 3;

function classOf(text, big) {
  if (!text.trim()) return SPACE;
  if (big) return WORD;
  return /^[\p{L}\p{N}_]/u.test(text) ? WORD : PUNCT;
}

function tokens(reader, lo, hi, big) {
  const out = [];
  for (let r = lo; r <= hi; r++) {
    const info = reader.row(r);
    if (!info) break;
    if (isBlank(info) && !info.wrapped && !continues(reader, r)) {
      out.push({ row: r, col: 0, cls: EMPTY });
      continue;
    }
    for (const c of info.cells) if (info.wrapped || c.col <= info.last) out.push({ row: r, col: c.col, cls: classOf(c.text, big) });
    if (!info.wrapped) out.push({ row: r, col: info.last + 1, cls: SPACE, newline: true });
  }
  return out;
}

const after = (t, p) => t.row > p.row || (t.row === p.row && t.col >= p.col);

export function wordMotion(reader, cursor, kind, big = false) {
  const lo = Math.max(0, cursor.row - WINDOW);
  const hi = Math.min(reader.total - 1, cursor.row + WINDOW);
  const toks = tokens(reader, lo, hi, big);
  const n = toks.length;
  const cls = (i) => toks[i].cls;
  let at = toks.findIndex((t) => after(t, cursor));
  if (at < 0) at = n;
  const exact = at < n && toks[at].row === cursor.row && toks[at].col === cursor.col;
  let i;
  if (kind === "w") {
    i = at;
    if (exact) {
      const c = cls(i);
      if (c === EMPTY) i++;
      else if (c !== SPACE) while (i < n && cls(i) === c) i++;
    }
    while (i < n && cls(i) === SPACE) i++;
  } else if (kind === "e") {
    i = exact ? at + 1 : at;
    while (i < n && (cls(i) === SPACE || cls(i) === EMPTY)) i++;
    if (i < n) {
      const c = cls(i);
      while (i + 1 < n && cls(i + 1) === c) i++;
    }
  } else {
    i = at - 1;
    while (i >= 0 && cls(i) === SPACE) i--;
    if (i >= 0 && cls(i) !== EMPTY) {
      const c = cls(i);
      while (i - 1 >= 0 && cls(i - 1) === c) i--;
    }
  }
  if (i < 0 || i >= n) return cursor;
  return { row: toks[i].row, col: toks[i].col };
}

const before = (a, b) => a.row < b.row || (a.row === b.row && a.col <= b.col);

export function selectionText(reader, a, b, mode) {
  let [start, end] = before(a, b) ? [a, b] : [b, a];
  if (mode === "line") {
    start = { row: start.row, col: 0 };
    end = { row: end.row, col: Infinity };
  }
  let text = "";
  let line = "";
  for (let r = start.row; r <= end.row; r++) {
    const info = reader.row(r);
    if (!info) break;
    const from = r === start.row ? start.col : 0;
    const to = r === end.row ? end.col : Infinity;
    for (const c of info.cells) if (c.col >= from && c.col <= to) line += c.text || " ";
    if (!info.wrapped || r === end.row) {
      text += line.trimEnd() + (r === end.row ? "" : "\n");
      line = "";
    }
  }
  return text;
}

export function scrollDelta(row, offset, len, total, shift = 0) {
  const max = Math.max(0, total - len);
  let next = Math.max(0, Math.min(max, offset + shift));
  if (row < next) next = row;
  else if (row > next + len - 1) next = row - len + 1;
  return next - offset;
}

export const MAX_COUNT = 9999;

export function feedCount(count, digit) {
  if (digit === "0" && !count) return null;
  return Math.min(MAX_COUNT, count * 10 + Number(digit));
}

export function countedMove(reader, state, action, len, count) {
  if (count && (action === "top" || action === "bottom")) {
    const row = Math.max(0, Math.min(reader.total - 1, count - 1));
    return { cursor: { row, col: 0 }, want: 0 };
  }
  let next = state;
  for (let i = 0; i < Math.max(1, count); i++) next = moveCursor(reader, next, action, len);
  return next;
}

export function countedWord(reader, cursor, kind, big, count) {
  let next = cursor;
  for (let i = 0; i < Math.max(1, count); i++) next = wordMotion(reader, next, kind, big);
  return next;
}

export function logicalLine(reader, start) {
  let text = "";
  const at = [];
  for (let r = start; r < reader.total; r++) {
    const info = reader.row(r);
    if (!info) break;
    for (const c of info.cells) {
      if (!info.wrapped && c.col > info.last) break;
      const s = c.text || " ";
      text += s;
      for (let i = 0; i < s.length; i++) at.push({ row: r, col: c.col });
    }
    if (!info.wrapped) return { text, at, next: r + 1 };
  }
  return { text, at, next: reader.total };
}

function hits(line, query) {
  const out = [];
  for (let i = line.text.indexOf(query); i >= 0; i = line.text.indexOf(query, i + 1)) out.push(line.at[i]);
  return out;
}

const later = (a, b) => a.row > b.row || (a.row === b.row && a.col > b.col);

export function findMatch(reader, query, from, direction) {
  const total = reader.total;
  if (!query || !total) return null;
  const start = lineStart(reader, from.row);
  const forward = direction > 0;
  let r = start;
  let wrapped = false;
  for (;;) {
    const line = logicalLine(reader, r);
    const found = hits(line, query);
    const fits = (p) => wrapped || r !== start || (forward ? later(p, from) : later(from, p));
    const hit = forward ? found.find(fits) : found.findLast(fits);
    if (hit) return hit;
    if (wrapped) return null;
    r = forward ? line.next : lineStart(reader, r - 1);
    if (r >= total) r = 0;
    if (r < 0) r = lineStart(reader, total - 1);
    if (r === start) wrapped = true;
  }
}

export function countedSearch(reader, query, from, direction, count) {
  let next = from;
  for (let i = 0; i < Math.max(1, count); i++) {
    const hit = findMatch(reader, query, next, direction);
    if (!hit) return null;
    next = hit;
  }
  return next;
}

export function viewDistances(row, offset, len) {
  return { above: Math.max(0, row - offset), below: Math.max(0, offset + len - 1 - row) };
}

const BULLET = /^[⏺●•] /;
const MIN_PREFIX = 12;
const QUOTE_ROWS = 200;
const plain = (info) => info.cells.map((c) => c.text || " ").join("").trim().replace(BULLET, "").trim();

function quoteEnd(reader, quote, row) {
  const body = String(quote ?? "").replace(/\s+/g, " ");
  let end = row;
  for (let r = row + 1; r < Math.min(reader.total, row + QUOTE_ROWS); r++) {
    const info = reader.row(r);
    if (!info) break;
    if (info.last < 0) continue;
    if (!body.includes(plain(info).replace(/\s+/g, " "))) break;
    end = r;
  }
  return end;
}

export function findQuotes(reader, quotes) {
  const needles = quotes.map((quote) => String(quote ?? "").split("\n").map((line) => line.trim()).find(Boolean) ?? "");
  const found = needles.map(() => null);
  const open = () => found.some((hit, i) => hit === null && needles[i]);
  for (let r = reader.total - 1; r >= 0 && open(); r--) {
    const info = reader.row(r);
    if (!info || info.last < 0) continue;
    const text = plain(info);
    needles.forEach((needle, i) => {
      if (found[i] !== null || !needle) return;
      const starts = text.length >= Math.min(needle.length, MIN_PREFIX) && needle.startsWith(text);
      if (starts || text.includes(needle)) {
        found[i] = { row: r, col: info.cells.find((c) => c.text.trim())?.col ?? 0, end: quoteEnd(reader, quotes[i], r) };
      }
    });
  }
  return found;
}

export function nextMark(marks, row, direction) {
  const sorted = [...new Map(marks.filter(Boolean).map((mark) => [mark.row, mark])).values()].sort((a, b) => a.row - b.row);
  if (!sorted.length) return null;
  const index = direction > 0
    ? Math.max(0, sorted.findIndex((mark) => mark.row > row))
    : (sorted.findLastIndex((mark) => mark.row < row) + sorted.length) % sorted.length;
  return { ...sorted[index], index, total: sorted.length };
}
