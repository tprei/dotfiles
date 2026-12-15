import { test } from "node:test";
import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import { mkdtempSync, writeFileSync, readFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import {
  rowsToLines, trimUrl, extractUrls, continuation, occurrences, repairLink, repairUrls, machineOf,
} from "../mods/linkfix/links.js";
import { withTranscriptUrls } from "../mods/extrakto/extract.js";

const HELPER = new URL("../mods/linkfix/urls.py", import.meta.url).pathname;
const edge = (text) => ({ text, atEdge: true });
const mid = (text) => ({ text, atEdge: false });
const row = (text, width, wrapped = false) => {
  const cells = [...text].map((ch) => ({ text: ch === " " ? "" : ch, wide: false }));
  while (cells.length < width) cells.push({ text: "", wide: false });
  return { cells, wrapped };
};

test("rowsToLines joins soft-wrapped rows and marks lines cut at the right edge", () => {
  const lines = rowsToLines([row("abcdefghij", 10, true), row("klm", 10), row("  https://ex.com/ab", 20), row("cd", 20)], 10);
  assert.deepEqual(lines.map((l) => l.text), ["abcdefghijklm", "  https://ex.com/ab", "cd"]);
  assert.deepEqual(lines.map((l) => l.atEdge), [false, true, false]);
});

test("trimUrl drops trailing punctuation and unbalanced closing brackets", () => {
  assert.equal(trimUrl("https://ex.com/a."), "https://ex.com/a");
  assert.equal(trimUrl("https://ex.com/a),"), "https://ex.com/a");
  assert.equal(trimUrl("https://en.wikipedia.org/wiki/Foo_(bar)"), "https://en.wikipedia.org/wiki/Foo_(bar)");
  assert.equal(trimUrl("https://ex.com/a?q=1'"), "https://ex.com/a?q=1");
});

test("extractUrls finds http and https links in prose", () => {
  assert.deepEqual(extractUrls("see https://ex.com/a, and (http://localhost:3000/x) or https://nodot"), ["https://ex.com/a", "http://localhost:3000/x"]);
});

test("continuation strips indent and bullets and stops at whitespace or a line that isn't cut", () => {
  const lines = [edge("  see https://ex.com/aaaa"), edge("    bbbb/cccc"), mid("    dddd?x=1 then prose"), mid("next")];
  assert.equal(continuation(lines, 0), "bbbb/ccccdddd?x=1");
  assert.equal(continuation([edge("https://ex.com/a"), mid("  - bc/d")], 0), "bc/d");
  assert.equal(continuation([edge("https://ex.com/a"), mid("  • bc")], 0), "bc");
  assert.equal(continuation([edge("https://ex.com/a"), mid("   "), mid("bc")], 0), "");
  assert.equal(continuation([edge("https://ex.com/a"), mid("bc/d"), mid("more")], 0), "bc/d");
});

test("an indented hard-wrapped URL is joined", () => {
  const lines = [edge("  ⏺ Opened https://github.com/acme-widgets/rocket-server/pull/123"), mid("  456/files#diff-abc")];
  assert.equal(repairLink(lines, "https://github.com/acme-widgets/rocket-server/pull/123", null), "https://github.com/acme-widgets/rocket-server/pull/123456/files#diff-abc");
});

test("a URL after a bullet with a continuation after a bullet is joined", () => {
  const lines = [edge("- https://ex.com/one/two"), mid("  - three")];
  assert.equal(repairLink(lines, "https://ex.com/one/two", null), "https://ex.com/one/twothree");
});

test("a URL that ends mid-row is never repaired", () => {
  const lines = [edge("see https://ex.com/a and more text here"), mid("bc")];
  assert.equal(repairLink(lines, "https://ex.com/a", null), null);
  assert.equal(repairLink(lines, "https://ex.com/a", ["https://ex.com/abc"]), null);
});

test("a URL at the end of a row that wasn't cut at the edge needs the transcript", () => {
  const lines = [mid("short https://ex.com/a"), mid("bc")];
  assert.equal(repairLink(lines, "https://ex.com/a", null), null);
  assert.equal(repairLink(lines, "https://ex.com/a", ["https://ex.com/abc"]), "https://ex.com/abc");
});

test("trailing punctuation after the continuation is not part of the link", () => {
  const lines = [edge("open https://ex.com/a/b"), mid("cd)."), mid("x")];
  assert.equal(repairLink(lines, "https://ex.com/a/b", null), "https://ex.com/a/bcd");
  assert.equal(repairLink(lines, "https://ex.com/a/b", ["https://ex.com/a/bcd"]), "https://ex.com/a/bcd");
});

test("two transcript URLs sharing a prefix: the continuation picks one, a complete one stays", () => {
  const urls = ["https://ex.com/a", "https://ex.com/abc", "https://ex.com/axy"];
  assert.equal(repairLink([edge("x https://ex.com/a"), mid("bc and more")], "https://ex.com/a", urls), "https://ex.com/abc");
  assert.equal(repairLink([edge("x https://ex.com/a"), mid("xy")], "https://ex.com/a", urls), "https://ex.com/axy");
  assert.equal(repairLink([mid("x https://ex.com/a done")], "https://ex.com/a", urls), null);
  assert.equal(repairLink([edge("x https://ex.com/a"), mid("zz")], "https://ex.com/a", urls), null);
});

test("the same fragment both complete and cut on screen is left alone", () => {
  const lines = [mid("first https://ex.com/a here"), edge("again https://ex.com/a"), mid("bc")];
  assert.equal(repairLink(lines, "https://ex.com/a", ["https://ex.com/abc"]), null);
});

test("a longer URL on the same line is not an occurrence of the clicked one", () => {
  const lines = [mid("see https://ex.com/abc too"), edge("and https://ex.com/a"), mid("bc")];
  assert.deepEqual(occurrences(lines, "https://ex.com/a").map((o) => o.index), [1]);
  assert.equal(repairLink(lines, "https://ex.com/a", ["https://ex.com/abc"]), "https://ex.com/abc");
});

test("a transcript URL longer than the screen continuation matches only when unambiguous", () => {
  const lines = [edge("x https://ex.com/a"), mid("b")];
  assert.equal(repairLink(lines, "https://ex.com/a", ["https://ex.com/abcdef"]), "https://ex.com/abcdef");
  assert.equal(repairLink(lines, "https://ex.com/a", ["https://ex.com/abcdef", "https://ex.com/abzzz"]), null);
});

test("repairUrls replaces cut screen URLs with transcript ones and keeps the rest", () => {
  const text = "see https://ex.com/a\n  bc\nalso https://other.com/x done\n";
  assert.deepEqual(repairUrls(["https://ex.com/a", "https://other.com/x"], text, ["https://ex.com/abc"]), ["https://ex.com/abc", "https://other.com/x"]);
  assert.deepEqual(repairUrls(["https://ex.com/abc", "https://ex.com/a"], text, ["https://ex.com/abc"]), ["https://ex.com/abc"]);
});

test("machineOf reads the machine from a remote address", () => {
  assert.equal(machineOf("vps/t7"), "vps");
  assert.equal(machineOf("t7"), null);
});

test("urls.py lists transcript URLs from the file's tail, most recent last", () => {
  const dir = mkdtempSync(join(tmpdir(), "linkfix-"));
  const path = join(dir, "s.jsonl");
  const lines = [
    { type: "user", message: { content: "look at https://ex.com/old" } },
    "not json",
    { type: "assistant", message: { content: [{ type: "text", text: "See https://ex.com/new/path?x=1." }, { type: "tool_use", input: { url: "https://ex.com/old" } }] } },
  ];
  writeFileSync(path, lines.map((l) => (typeof l === "string" ? l : JSON.stringify(l))).join("\n") + "\n");
  const out = JSON.parse(execFileSync("python3", ["-I", HELPER, "urls", path, ""], { encoding: "utf8" }));
  assert.equal(out.path, path);
  assert.deepEqual(extractUrls(out.urls.join("\n")), ["https://ex.com/new/path?x=1", "https://ex.com/old"]);
  const none = JSON.parse(execFileSync("python3", ["-I", HELPER, "urls", "", dir], { encoding: "utf8" }));
  assert.deepEqual(none, { path: null, urls: [] });
});

test("extrakto carries byte-identical copies of the linkfix modules", () => {
  for (const file of ["links.js", "transcript.js"]) {
    const read = (mod) => readFileSync(new URL(`../mods/${mod}/${file}`, import.meta.url), "utf8");
    assert.equal(read("extrakto"), read("linkfix"), file);
  }
});

test("withTranscriptUrls repairs cut screen URLs and appends transcript URLs, newest first", () => {
  const text = "see https://ex.com/a\n  bc\nword\n";
  const items = [{ text: "https://ex.com/a", kind: "url" }, { text: "ex.com", kind: "url2" }];
  const urls = ["https://older.com/x", "https://ex.com/abc", "https://newest.com/y"];
  assert.deepEqual(withTranscriptUrls(items, text, urls), [
    { text: "https://ex.com/abc", kind: "url" },
    { text: "ex.com", kind: "url2" },
    { text: "https://newest.com/y", kind: "url" },
    { text: "https://older.com/x", kind: "url" },
  ]);
  assert.equal(withTranscriptUrls(items, text, null), items);
});
