import { test } from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { execFileSync } from "node:child_process";
import { fileURLToPath } from "node:url";
import {
  parseConf, mergeConf, pythonRegex, buildFilters, runFilter, lines, modes, candidates, search, expandHome,
} from "../mods/extrakto/extract.js";
import { parseKeys, actionFor } from "../mods/extrakto/keymap.js";

const TUI = fileURLToPath(new URL("../../herdr/.config/herdr/extrakto", import.meta.url));
const repoConf = readFileSync(`${TUI}/extrakto.conf`, "utf8");
const filters = buildFilters(parseConf(repoConf));
const texts = (items) => items.map((c) => c.text);
const SAMPLE = [
  "see https://example.com/a/b and ./src/main.py",
  "git@github.com:tprei/dotfiles.git cloned to ~/dotfiles/herdr (done)",
  'error in "src/app/models/charge.rb", line 12: \'undefined method\'',
  "rate 5k/s, page 1/2, path /usr/local/bin/herdr-app",
  "│ box ─ drawing ⋅ chars ↴ [bracketed] {braced} value=$HOME",
  "  indented line with trailing spaces   ",
].join("\n");

test("parseConf reads sections, both delimiters, comments, and lowercases keys", () => {
  const conf = parseConf("# c\n[a]\nRegex: x=(y)\n; c\nmin_length = 3\n[b]\nregex: (z)\n  continued\n");
  assert.deepEqual(conf.get("a"), { regex: "x=(y)", min_length: "3" });
  assert.equal(conf.get("b").regex, "(z)\ncontinued");
});

test("mergeConf overrides keys per section and appends new sections", () => {
  const merged = mergeConf(parseConf("[word]\nregex: (a)\nin_all: False\n[url]\nregex: (u)\n"), parseConf("[word]\nregex: (b)\n[mine]\nregex: (m)\n"));
  assert.deepEqual([...merged.keys()], ["word", "url", "mine"]);
  assert.deepEqual(merged.get("word"), { regex: "(b)", in_all: "False" });
});

test("pythonRegex escapes a leading ] in a class and converts named groups", () => {
  assert.equal(pythonRegex("[^][()]+"), "[^\\][()]+");
  assert.equal(pythonRegex("[]a]"), "[\\]a]");
  assert.equal(pythonRegex("(?P<n>a)(?P=n)"), "(?<n>a)\\k<n>");
  assert.equal(pythonRegex("\\Afoo\\Z"), "^foo$");
  assert.doesNotThrow(() => new RegExp(pythonRegex(parseConf(repoConf).get("word").regex)));
});

test("buildFilters honors enabled, in_all, min_length and requires path and url", () => {
  const conf = mergeConf(parseConf(repoConf), parseConf("[quote]\nenabled: no\n[hex]\nregex: (0x[0-9a-f]+)\nmin_length: 3\nin_all: off\n"));
  const built = buildFilters(conf);
  assert.ok(!built.some((f) => f.name === "quote"));
  const hex = built.find((f) => f.name === "hex");
  assert.equal(hex.minLength, 3);
  assert.equal(hex.inAll, false);
  assert.deepEqual(texts(runFilter(hex, "a 0x1f b")), ["0x1f"]);
  assert.throws(() => buildFilters(parseConf("[word]\nregex: (a)\n")), /path and url must exist/);
});

test("word filter is newest first and deduped", () => {
  assert.deepEqual(texts(candidates("word", "hello world hello there world hello", filters)), ["hello", "world", "there"]);
});

test("all filter yields url, url2 and path, newest first", () => {
  const result = candidates("all", "see https://example.com/a/b and ./src/main.py", filters);
  assert.deepEqual(result, [
    { text: "https://example.com/a/b", kind: "url" },
    { text: "example.com", kind: "url2" },
    { text: "./src/main.py", kind: "path" },
  ]);
});

test("empty input gives no candidates", () => {
  assert.deepEqual(candidates("word", "", filters), []);
});

test("line filter returns stripped lines, newest first", () => {
  assert.deepEqual(texts(candidates("line", "  first line here  \n  second line here  \n", filters)), ["second line here", "first line here"]);
  assert.deepEqual(texts(lines("abcd\nabcde")), ["abcde"]);
});

test("path filter excludes transfer speeds and page counts", () => {
  const path = filters.find((f) => f.name === "path");
  assert.deepEqual(texts(runFilter(path, "rate 50k/s page 10/20 at /usr/local/bin")), ["/usr/local/bin"]);
});

test("quote filters keep the quotes and offer the inner text in all", () => {
  const all = candidates("all", `say "hello there" and 'single one'`, filters);
  assert.deepEqual(all.filter((c) => c.kind.includes("quote")), [
    { text: "'single one'", kind: "s-quote" },
    { text: "single one", kind: "s-quote2" },
    { text: '"hello there"', kind: "quote" },
    { text: "hello there", kind: "quote2" },
  ]);
});

test("modes cycle word, all, every other filter, then line", () => {
  assert.deepEqual(modes(filters), ["word", "all", "path", "url", "quote", "s-quote", "line"]);
});

for (const [flags, mode] of [[["-w"], "word"], [["-p"], "path"], [["-u"], "url"], [["-a", "quote"], "quote"], [["-a", "s-quote"], "s-quote"], [["-l", "-m", "5"], "line"]]) {
  test(`${mode} matches the python extrakto output`, () => {
    const out = execFileSync("python3", [`${TUI}/extrakto.py`, ...flags, "-r"], { input: SAMPLE, encoding: "utf8" });
    assert.deepEqual(texts(candidates(mode, SAMPLE, filters)), out.split("\n").filter(Boolean));
  });
}

test("all matches the python extrakto output with alternates and names", () => {
  const out = execFileSync("python3", [`${TUI}/extrakto.py`, "--all", "--alt", "--name", "-r"], { input: SAMPLE, encoding: "utf8" });
  const expected = [];
  const seen = new Set();
  for (const row of out.split("\n").filter(Boolean)) {
    const [kind, ...rest] = row.split(": ");
    const text = rest.join(": ");
    if (!seen.has(text)) expected.push({ text, kind });
    seen.add(text);
  }
  assert.deepEqual(candidates("all", SAMPLE, filters), expected);
});

test("search keeps order for substring matches and ranks fuzzy matches after", () => {
  const items = ["src/main.py", "smart_input", "/usr/share/man", "other"].map((text) => ({ text, kind: "path" }));
  assert.deepEqual(texts(search(items, "")), texts(items));
  assert.deepEqual(texts(search(items, "man")), ["/usr/share/man", "src/main.py", "smart_input"]);
  assert.deepEqual(texts(search(items, "sm in")), ["smart_input", "src/main.py"]);
  assert.deepEqual(texts(search(items, "Main")), []);
});

test("expandHome expands only a leading tilde", () => {
  assert.equal(expandHome("~/x", "/h"), "/h/x");
  assert.equal(expandHome("~", "/h"), "/h");
  assert.equal(expandHome("a/~/x", "/h"), "a/~/x");
});

test("keys.json maps every action the popup handles", () => {
  const keys = JSON.parse(readFileSync(new URL("../mods/extrakto/keys.json", import.meta.url), "utf8"));
  const map = parseKeys(keys);
  const ev = (keystroke, control = false) => ({ keystroke, key: keystroke.split("-").pop(), modifiers: { control, shift: false, alt: false, platform: false } });
  const cases = {
    enter: "copy", tab: "insert", "ctrl-o": "open", "ctrl-e": "edit", "ctrl-f": "filter", "ctrl-g": "scope",
    up: "up", down: "down", "ctrl-p": "up", "ctrl-n": "down", "ctrl-l": "help", escape: "close",
  };
  for (const [k, action] of Object.entries(cases)) assert.equal(actionFor(map, ev(k, k.startsWith("ctrl"))), action, k);
  for (const entry of keys) assert.ok(entry.keys && entry.action && entry.about, JSON.stringify(entry));
});
