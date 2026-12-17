import { repairUrls } from "./links.js";

export const MIN_LENGTH = 5;

export function parseConf(text) {
  const sections = new Map();
  let section = null;
  let key = null;
  for (const raw of text.split(/\r?\n/)) {
    const trimmed = raw.trim();
    if (!trimmed || trimmed.startsWith("#") || trimmed.startsWith(";")) {
      key = null;
      continue;
    }
    const header = /^\[([^\]]+)\]$/.exec(trimmed);
    if (header) {
      section = header[1].trim();
      if (!sections.has(section)) sections.set(section, {});
      key = null;
      continue;
    }
    if (!section) continue;
    if (/^\s/.test(raw) && key) {
      sections.get(section)[key] += `\n${trimmed}`;
      continue;
    }
    const at = trimmed.search(/[:=]/);
    if (at <= 0) continue;
    key = trimmed.slice(0, at).trim().toLowerCase();
    sections.get(section)[key] = trimmed.slice(at + 1).trim();
  }
  return sections;
}

export function mergeConf(...confs) {
  const out = new Map();
  for (const conf of confs) {
    for (const [name, values] of conf) out.set(name, { ...(out.get(name) ?? {}), ...values });
  }
  return out;
}

function bool(value, fallback) {
  if (value === undefined) return fallback;
  const v = value.toLowerCase();
  if (["1", "yes", "true", "on"].includes(v)) return true;
  if (["0", "no", "false", "off"].includes(v)) return false;
  throw new Error(`not a boolean: ${value}`);
}

export function pythonRegex(source) {
  let out = "";
  let inClass = false;
  for (let i = 0; i < source.length; i++) {
    const c = source[i];
    if (c === "\\") {
      const next = source[i + 1];
      if (!inClass && next === "A") out += "^";
      else if (!inClass && next === "Z") out += "$";
      else out += c + (next ?? "");
      i++;
      continue;
    }
    if (inClass) {
      if (c === "]") inClass = false;
      out += c;
      continue;
    }
    if (c === "[") {
      inClass = true;
      out += c;
      if (source[i + 1] === "^") out += source[++i];
      if (source[i + 1] === "]") {
        out += "\\]";
        i++;
      }
      continue;
    }
    if (source.startsWith("(?P<", i)) {
      out += "(?<";
      i += 3;
      continue;
    }
    const backref = /^\(\?P=(\w+)\)/.exec(source.slice(i));
    if (backref) {
      out += `\\k<${backref[1]}>`;
      i += backref[0].length - 1;
      continue;
    }
    out += c;
  }
  return out;
}

const strip = (s, chars, side) => {
  let a = 0;
  let b = s.length;
  if (side !== "right") while (a < b && chars.includes(s[a])) a++;
  if (side !== "left") while (b > a && chars.includes(s[b - 1])) b--;
  return s.slice(a, b);
};

export function buildFilters(conf) {
  if (!conf.has("path") || !conf.has("url")) throw new Error("extrakto.conf incomplete, path and url must exist");
  const filters = [];
  for (const [name, s] of conf) {
    if (!bool(s.enabled, true)) continue;
    if (!s.regex) throw new Error(`extrakto.conf: [${name}] has no regex`);
    const alt = [];
    for (let i = 2; i < 10; i++) if (s[`alt${i}`] !== undefined) alt.push(new RegExp(pythonRegex(s[`alt${i}`])));
    filters.push({
      name,
      regex: new RegExp(pythonRegex(s.regex), "gi"),
      exclude: s.exclude ? new RegExp(pythonRegex(s.exclude), "i") : null,
      lstrip: s.lstrip ?? "",
      rstrip: s.rstrip ?? "",
      alt,
      minLength: s.min_length === undefined ? MIN_LENGTH : Number.parseInt(s.min_length, 10),
      inAll: bool(s.in_all, true),
    });
  }
  return filters;
}

export function runFilter(filter, text, { alt = false } = {}) {
  const out = [];
  for (const m of `\n${text}`.matchAll(filter.regex)) {
    let item = m.slice(1).filter(Boolean).join("");
    if (filter.lstrip) item = strip(item, filter.lstrip, "left");
    if (filter.rstrip) item = strip(item, filter.rstrip, "right");
    if ([...item].length < filter.minLength) continue;
    if (filter.exclude && filter.exclude.test(item)) continue;
    if (alt) {
      filter.alt.forEach((re, i) => {
        const a = re.exec(item);
        if (a) out.push({ text: a[1], kind: `${filter.name}${i + 2}` });
      });
    }
    out.push({ text: item, kind: filter.name });
  }
  return out;
}

export function lines(text, minLength = MIN_LENGTH) {
  return text
    .split(/\r\n|[\n\r\v\f\x1c\x1d\x1e\x85\u2028\u2029]/)
    .map((l) => l.trim())
    .filter((l) => [...l].length >= minLength)
    .map((l) => ({ text: l, kind: "line" }));
}

export function modes(filters) {
  const names = filters.map((f) => f.name);
  const first = names.includes("word") ? ["word"] : [];
  return [...first, "all", ...names.filter((n) => n !== "word" && n !== "line"), "line"];
}

export function candidates(mode, text, filters) {
  let found;
  if (mode === "all") found = filters.filter((f) => f.inAll).flatMap((f) => runFilter(f, text, { alt: true }));
  else if (mode === "line") found = lines(text);
  else found = runFilter(filters.find((f) => f.name === mode), text);
  const seen = new Set();
  return found.reverse().filter((c) => !seen.has(c.text) && seen.add(c.text));
}

function fuzzyAt(hay, needle) {
  let j = 0;
  let first = -1;
  let last = -1;
  for (let i = 0; i < hay.length && j < needle.length; i++) {
    if (hay[i] === needle[j]) {
      if (first < 0) first = i;
      last = i;
      j++;
    }
  }
  return j === needle.length ? last - first + 1 - needle.length : -1;
}

export function search(items, query) {
  const terms = query.trim().split(/\s+/).filter(Boolean);
  if (!terms.length) return items;
  const scored = [];
  items.forEach((item, index) => {
    let score = 0;
    for (const term of terms) {
      const hay = term === term.toLowerCase() ? item.text.toLowerCase() : item.text;
      if (hay.includes(term)) continue;
      const gap = fuzzyAt(hay, term);
      if (gap < 0) return;
      score += 1 + gap;
    }
    scored.push({ item, index, score });
  });
  return scored.sort((a, b) => a.score - b.score || a.index - b.index).map((s) => s.item);
}

export function expandHome(path, home) {
  return path === "~" ? home : path.startsWith("~/") ? `${home}${path.slice(1)}` : path;
}

export function withTranscriptUrls(items, text, urls) {
  if (!urls) return items;
  const seen = new Set();
  const out = [];
  const add = (item) => {
    if (!seen.has(item.text)) out.push(item);
    seen.add(item.text);
  };
  for (const item of items) add(item.kind === "url" ? { ...item, text: repairUrls([item.text], text, urls)[0] } : item);
  for (const url of [...urls].reverse()) add({ text: url, kind: "url" });
  return out;
}
