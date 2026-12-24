#!/usr/bin/env node
// Checks and renders Mermaid diagrams. See SKILL.md for the rules it enforces.
//
//   diagram.mjs setup                      one-time install of the renderers into ~/.cache/good-diagrams
//   diagram.mjs check <file.md|file.mmd>   lint, render, measure crossings, print an <img> tag for chat replies
//        [--out DIR]   save the PNG here, plus a light and a dark SVG (default: only a PNG, in a temp folder)
//        [--root DIR]  folder that evidence paths are relative to (default: the git root)
//        [--fix]       write a better direction or arrow order back to the file when that removes crossings
//        [--text]      also print a text version, for clients that can't show images
//   diagram.mjs hook                       Claude Code PostToolUse hook: reads the event on stdin
//   diagram.mjs install-hook [--user]      add that hook to .claude/settings.json (or ~/.claude/settings.json)
//
// Exit codes: 0 passed, 1 problems found, 2 problems found (hook mode), 3 could not check.

import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { spawnSync, execFileSync } from 'node:child_process';
import { createHash } from 'node:crypto';
import { fileURLToPath, pathToFileURL } from 'node:url';

const CACHE = process.env.GOOD_DIAGRAMS_HOME || path.join(os.homedir(), '.cache', 'good-diagrams');
const PINNED = ['@mermaid-js/mermaid-cli@12.2.0', 'beautiful-mermaid@1.1.3'];
const SELF = fileURLToPath(import.meta.url);
const LOOK = mode => path.join(path.dirname(SELF), '..', 'assets', `mermaid-${mode}.json`);
const BACKGROUND = { light: '#ffffff', dark: '#191919' };
const REPLY_COLUMNS = 76;

const MAX_BOXES = 10;      // rule of thumb: past this, the main path stops being obvious
const MAX_MESSAGES = 14;
const MAX_ACTORS = 6;
const PAGE_WIDTH = 830;    // about the width of a README column; wider drawings get shrunk to fit
const MIN_TEXT = 10;       // px, after that shrinking

// ---------- finding the tools ----------

function chromePath() {
  const tries = [
    process.env.PUPPETEER_EXECUTABLE_PATH, process.env.CHROME_PATH,
    '/usr/bin/google-chrome', '/usr/bin/google-chrome-stable', '/usr/bin/chromium', '/usr/bin/chromium-browser', '/snap/bin/chromium',
    '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome', '/Applications/Chromium.app/Contents/MacOS/Chromium',
    'C:\\Program Files\\Google\\Chrome\\Application\\chrome.exe', 'C:\\Program Files (x86)\\Google\\Chrome\\Application\\chrome.exe',
  ];
  return tries.find(p => p && fs.existsSync(p));
}

function mmdcPath() {
  const ext = process.platform === 'win32' ? '.cmd' : '';
  const local = path.join(CACHE, 'node_modules', '.bin', 'mmdc' + ext);
  return fs.existsSync(local) ? local : null;
}

async function loadParser() {
  const entry = path.join(CACHE, 'node_modules', 'beautiful-mermaid');
  if (!fs.existsSync(entry)) return null;
  const pkg = JSON.parse(fs.readFileSync(path.join(entry, 'package.json'), 'utf8'));
  const exp = pkg.exports?.['.'];
  const main = (typeof exp === 'string' ? exp : exp?.import?.default || exp?.import || exp?.default) || pkg.module || pkg.main;
  return import(pathToFileURL(path.join(entry, main)).href);
}

function setup() {
  fs.mkdirSync(CACHE, { recursive: true });
  const env = { ...process.env, PUPPETEER_SKIP_DOWNLOAD: '1' };
  console.log(`Installing ${PINNED.join(' and ')} into ${CACHE} (about 500 MB, once).`);
  const r = spawnSync('npm', ['install', '--prefix', CACHE, '--no-audit', '--no-fund', '--loglevel=error', ...PINNED], { stdio: 'inherit', env, shell: process.platform === 'win32' });
  if (r.status !== 0) { console.error('Setup failed. Fix the npm error above, then run setup again.'); return 3; }
  if (chromePath()) { console.log(`Ready. Using ${chromePath()}.`); return 0; }
  const bin = path.join(CACHE, 'node_modules', '.bin', process.platform === 'win32' ? 'puppeteer.cmd' : 'puppeteer');
  const b = spawnSync(bin, ['browsers', 'install', 'chrome-headless-shell'], { stdio: 'inherit', cwd: CACHE, shell: process.platform === 'win32' });
  if (b.status !== 0) { console.error('Setup failed: no browser was installed. Fix the error above, or point CHROME_PATH at a Chrome, then run setup again.'); return 3; }
  console.log('Ready. Using the browser that Puppeteer downloaded.');
  return 0;
}

// ---------- reading diagrams ----------

function extract(file) {
  const text = fs.readFileSync(file, 'utf8').replace(/\r\n/g, '\n');
  if (!/\.(md|mdx|markdown)$/i.test(file)) return [{ code: text, line: 1, start: 0, end: text.length }];
  const out = [];
  const re = /^([ \t]*)(`{3,}|~{3,})[ \t]*mermaid[^\n]*\n([\s\S]*?)^[ \t]*\2[ \t]*$/gm;
  for (let m; (m = re.exec(text));) {
    const start = m.index + m[0].indexOf('\n') + 1;
    out.push({ code: m[3], line: text.slice(0, start).split('\n').length, start, end: start + m[3].length, indent: m[1] });
  }
  return out;
}

function read(code) {
  const d = { title: '', theme: '', body: code, evidence: new Map(), kind: '', source: '', allow: new Set() };
  const fm = code.match(/^\s*---\n([\s\S]*?)\n\s*---\n/);
  if (fm) {
    d.title = (fm[1].match(/^\s*title:\s*(.+)$/m)?.[1] || '').trim().replace(/^(['"])(.*)\1$/, '$2');
    d.theme = fm[1].match(/^\s*theme:\s*(\S+)/m)?.[1] || '';
    d.body = code.slice(fm[0].length);
  }
  for (const m of code.matchAll(/^\s*%%\s*(evidence|kind|source|allow)\b\s*([^:\n]*):[ \t]*(.*)$/gm)) {
    const [, what, key, val] = m;
    if (what === 'evidence') d.evidence.set(key.replace(/\s+/g, '').replace(/[.:]$/, ''), val.trim());
    else if (what === 'allow') { if (val.trim()) d.allow.add(key.trim()); }
    else d[what] = val.trim();
  }
  d.clean = d.body.split('\n').filter(l => !/^\s*%%/.test(l)).join('\n');
  d.type = d.clean.match(/^\s*(\w[\w-]*)/)?.[1] || '';
  return d;
}

const plain = s => String(s ?? '').replace(/<br\s*\/?>/gi, '\n').replace(/<[^>]+>/g, '').replace(/&quot;/g, '"');
const words = s => plain(s).trim().split(/\s+/).filter(Boolean).length;
const isLegend = (id, label) => /^(legend|key)\b/i.test(plain(label).trim()) || /^(legend|key)$/i.test(id);

function readSequence(d) {
  const actors = new Map(), msgs = [];
  for (const raw of d.clean.split('\n')) {
    const line = raw.trim();
    let m = line.match(/^(?:create\s+)?(?:participant|actor)\s+(.+?)(?:\s+as\s+(.+))?$/);
    if (m) { actors.set(m[1].replace(/@\{.*$/, '').trim(), plain(m[2] || m[1])); continue; }
    m = line.match(/^([^:]+?)\s*(<<-->>|<<->>|-->>|->>|-->|->|--x|-x|--\)|-\))\s*([+-]?)\s*([^:]+?)\s*:\s*(.*)$/);
    if (m && !/^(note|loop|alt|else|opt|par|and|critical|option|break|rect)\b/i.test(line)) {
      const [, from, arrow, , to, label] = m;
      for (const a of [from, to]) if (!actors.has(a)) actors.set(a, a);
      msgs.push({ from, to, label: plain(label), dashed: arrow.includes('--') });
    }
  }
  const notes = [...d.clean.matchAll(/^\s*note\s+(?:over|left of|right of)\s+[^:]+:\s*(.*)$/gim)].map(m => plain(m[1]));
  return { actors, msgs, notes, numbered: /^\s*autonumber\b(?!\s+off)/m.test(d.clean) };
}

// ---------- rules that need only the text ----------

function lintTitle(d, add) {
  if (!d.title) return add('title', 'No title. Add one in the front matter (`title: ...`) that states the point as a sentence.');
  if (words(d.title) < 4 || /\b(overview|diagram|architecture|flow|flowchart|workflow|process|structure|sequence|pipeline|system|design)$/i.test(d.title))
    add('title', `The title "${d.title}" names a topic. Say what the reader should learn, for example "Nothing ships until the bank says yes".`);
}

function lum(hex) {
  let h = hex.replace('#', ''); if (h.length === 3) h = [...h].map(c => c + c).join('');
  const c = [0, 2, 4].map(i => parseInt(h.slice(i, i + 2), 16) / 255).map(x => x <= 0.03928 ? x / 12.92 : ((x + 0.055) / 1.055) ** 2.4);
  return 0.2126 * c[0] + 0.7152 * c[1] + 0.0722 * c[2];
}
const contrast = (a, b) => { const [x, y] = [lum(a), lum(b)].sort((p, q) => q - p); return (x + 0.05) / (y + 0.05); };
const HEX = /^#([0-9a-f]{3}|[0-9a-f]{6})$/i;

function lintColour(classDefs, used, legendText, add) {
  const coloured = [];
  for (const [name, st] of classDefs) {
    if (!used.has(name)) continue;
    const fill = st.fill, text = st.color, stroke = st.stroke;
    const cue = st['stroke-dasharray'] || parseFloat(st['stroke-width']) >= 2;
    if (fill || stroke || text) coloured.push(name);
    if ((fill || stroke) && !cue) add('colour', `Class "${name}" differs only by colour. Add stroke-dasharray or stroke-width:3px so it also works for people who can't see the colour.`);
    if (fill && fill !== 'none' && !text) add('colour', `Class "${name}" sets a fill but no text colour, so its text can vanish in dark mode. Drop the fill, or set color too.`);
    if (HEX.test(fill || '') && HEX.test(text || '') && contrast(fill, text) < 4.5) add('colour', `Class "${name}" text is too faint on its fill (${contrast(fill, text).toFixed(1)}:1, needs 4.5:1).`);
    if (HEX.test(stroke || '')) for (const [bg, where] of [['#ffffff', 'white'], ['#0d1117', 'GitHub dark']])
      if (contrast(stroke, bg) < 3) add('colour', `Class "${name}" outline is too faint on ${where} (${contrast(stroke, bg).toFixed(1)}:1, needs 3:1).`);
    if (!legendText.toLowerCase().includes(name.toLowerCase())) add('legend', `The legend doesn't mention class "${name}". Name the class after its meaning and use that word in the legend.`);
  }
  if (coloured.length > 2) add('colour', `${coloured.length} coloured classes (${coloured.join(', ')}). Keep it to two at most, so that colour still means something.`);
}

function lintFlow(d, g, add) {
  const nodes = [...g.nodes.values()], legend = nodes.filter(n => isLegend(n.id, n.label));
  const legendGroups = (g.subgraphs || []).filter(s => isLegend(s.id, s.label));
  const legendIds = new Set([...legend.map(n => n.id), ...legendGroups.flatMap(s => s.nodeIds || [])]);
  const boxes = nodes.filter(n => !legendIds.has(n.id));
  const edges = g.edges.filter(e => !legendIds.has(e.source) && !legendIds.has(e.target));
  const legendText = [...legendIds].map(id => plain(g.nodes.get(id)?.label)).join('\n') + '\n' + g.edges.filter(e => legendIds.has(e.source)).map(e => plain(e.label)).join('\n');
  const name = id => plain(g.nodes.get(id)?.label || id).replace(/\n/g, ' ');

  if (!/^(map|steps)$/.test(d.kind)) add('kind', 'Say what this is: `%% kind: steps` (what happens, in order) or `%% kind: map` (what talks to what).');

  if (d.kind === 'map') {
    const nums = [], dots = [];
    for (const e of edges) {
      const m = plain(e.label).match(/^\s*(\d+)[.:)]\s*(\S.*)?$/s);
      if (!e.label) add('labels', `The arrow ${name(e.source)} → ${name(e.target)} says nothing. Give it a number and a verb: \`|"${nums.length + 1}: charges the card"|\`.`);
      else if (!m) add('numbers', `The arrow "${plain(e.label)}" has no number. Number every arrow in the order things happen, even when it looks obvious.`);
      else { nums.push(+m[1]); if (!/^\s*\d+:/.test(plain(e.label))) dots.push(m[1]); if (!m[2]) add('labels', `Arrow ${m[1]} has a number but no words.`); }
      if (!e.hasArrowEnd && !e.hasArrowStart) add('arrows', `The line between ${name(e.source)} and ${name(e.target)} has no direction. Use \`-->\`.`);
      if (e.hasArrowEnd && e.hasArrowStart) add('arrows', `The arrow between ${name(e.source)} and ${name(e.target)} points both ways. Draw one arrow for each direction.`);
    }
    if (dots.length) add('numbers', `Write "${dots[0]}: ..." instead of "${dots[0]}. ..."${dots.length > 1 ? ` (arrows ${dots.join(', ')})` : ''}. Some Mermaid versions read "1." as a list and print an error in its place.`);
    const sorted = [...nums].sort((a, b) => a - b);
    if (nums.length && sorted.some((n, i) => n !== i + 1)) add('numbers', `Arrow numbers are ${sorted.join(', ')}. They should run 1 to ${edges.length} with no gaps or repeats.`);
  }
  if (d.kind === 'steps') {
    for (const n of boxes) {
      const out = edges.filter(e => e.source === n.id);
      if (out.length > 1) for (const e of out.filter(e => !e.label)) add('labels', `"${name(n.id)}" splits, but the branch to "${name(e.target)}" doesn't say when it happens. Label it, for example "yes", "no" or "both".`);
      if (n.shape === 'diamond' && out.length < 2) add('labels', `"${name(n.id)}" is drawn as a decision but has ${out.length} way${out.length === 1 ? '' : 's'} out.`);
    }
  }
  for (const n of boxes) {
    if (!edges.some(e => e.source === n.id || e.target === n.id)) add('loose', `"${name(n.id)}" isn't connected to anything. Connect it or remove it.`);
    if (words(n.label) > 7) add('labels', `The box "${name(n.id).slice(0, 40)}…" has ${words(n.label)} words. Keep boxes to 7 or fewer.`);
  }
  for (const e of edges) if (words(e.label) > 8) add('labels', `The label "${plain(e.label)}" is long. Keep arrows to 8 words or fewer.`);
  if (boxes.length > MAX_BOXES && !d.allow.has('size')) add('size', `${boxes.length} boxes. Past about ${MAX_BOXES} the main path gets lost: split it into two diagrams, or add \`%% allow size: <reason>\`.`);

  if (/\.(md|mdx|markdown)$/i.test(d.file) && !d.allow.has('dense')) {
    const pairs = new Set(edges.map(e => [e.source, e.target].sort().join(' '))).size;
    if (pairs > boxes.length + 1) add('dense', `${pairs} connections between ${boxes.length} boxes. The site that shows this Markdown runs its own Mermaid version, which may cross lines that are clean here. Cut a few, or move the diagram to a .mmd file and embed the SVG that \`--out\` makes.`);
  }

  // legend
  const styles = { dotted: edges.some(e => e.style === 'dotted'), thick: edges.some(e => e.style === 'thick') };
  const used = new Set([...(g.classAssignments || new Map()).entries()].filter(([id]) => !legendIds.has(id)).flatMap(([, c]) => String(c).split(/[ ,]+/)));
  const coded = styles.dotted || styles.thick || used.size > 0;
  if (coded && !legendIds.size) add('legend', 'It uses dashes, thick lines or classes but has no legend. Add a box: `legend["Legend<br/>── next step<br/>┄┄ payment failed"]`.');
  if (legendIds.size) {
    if (styles.dotted && !/dash|dott|┄|╌|- -|-\.-/i.test(legendText)) add('legend', 'The legend doesn\'t explain the dashed arrows. Add a line such as `┄┄ payment failed`.');
    if (styles.thick && !/thick|bold|━|══/i.test(legendText)) add('legend', 'The legend doesn\'t explain the thick arrows. Add a line such as `━━ main path`.');
  }
  lintColour([...(g.classDefs || new Map()).entries()], used, legendText, (r, t) => (r === 'legend' && !legendIds.size) || add(r, t));
  if (/^\s*style\s+\S/m.test(d.clean)) add('colour', 'It styles boxes one by one with `style`. Use a named classDef instead, so the legend can explain it.');

  return { boxes, edges, name, legendIds, keys: edges.map((e, i) => ({ alt: `${e.source}->${e.target}`, num: plain(e.label).match(/^\s*(\d+)[.:)]/)?.[1], text: `${name(e.source)} → ${name(e.target)}${e.label ? ` "${plain(e.label)}"` : ''}` })) };
}

function lintSequence(d, s, add) {
  if (!s.numbered) add('numbers', 'No message numbers. Add `autonumber` on the line after `sequenceDiagram`. Sequence diagrams are always numbered, even when the order looks obvious.');
  if (s.numbered && s.msgs.some(m => /^\s*\d+[.:)]/.test(m.label))) add('numbers', 'Messages are numbered by hand as well as by `autonumber`. Remove the typed numbers.');
  s.msgs.forEach((m, i) => { if (!m.label.trim()) add('labels', `Message ${i + 1} (${m.from} → ${m.to}) says nothing.`); else if (words(m.label) > 8) add('labels', `Message ${i + 1} "${m.label}" is long. Keep it to 8 words or fewer.`); });
  const dashed = s.msgs.some(m => m.dashed), solid = s.msgs.some(m => !m.dashed);
  if (dashed && solid && !s.notes.some(n => /legend|key/i.test(n) && /dash|dott/i.test(n))) {
    const ids = [...s.actors.keys()];
    add('legend', `It uses solid and dashed arrows but has no legend. End with \`Note over ${ids[0]},${ids.at(-1)}: Legend: solid = request, dashed = reply\`.`);
  }
  if (!d.allow.has('size')) {
    if (s.msgs.length > MAX_MESSAGES) add('size', `${s.msgs.length} messages. Past about ${MAX_MESSAGES}, split it by scenario, or add \`%% allow size: <reason>\`.`);
    if (s.actors.size > MAX_ACTORS) add('size', `${s.actors.size} participants. Past about ${MAX_ACTORS} the arrows get too long to follow. Merge or split.`);
  }
  for (const [id, label] of s.actors) if (!s.msgs.some(m => m.from === id || m.to === id)) add('loose', `"${label}" never sends or receives anything. Remove it.`);
  return { keys: s.msgs.map((m, i) => ({ num: String(i + 1), alt: `${m.from}->${m.to}`, text: `${s.actors.get(m.from)} → ${s.actors.get(m.to)} "${m.label}"` })) };
}

// ---------- evidence: every arrow traces to a real line ----------

const squash = s => s.replace(/\s+/g, ' ').trim();

function checkEvidence(d, keys, root, add, note) {
  const tally = { code: 0, told: 0, proposed: 0 };
  if (d.source) { note(`Source: ${d.source}. The arrows were not checked against code.`); return tally; }
  const seen = new Set(), missing = [];
  for (const k of keys) {
    const key = [k.num, k.alt].find(x => x && d.evidence.has(x));
    const how = k.num || k.alt;
    if (!key) { missing.push([how, k.text]); continue; }
    seen.add(key);
    const val = d.evidence.get(key);
    if (/^user\b/i.test(val)) { tally.told++; continue; }
    if (/^proposed\b/i.test(val)) { tally.proposed++; continue; }
    if (/^https?:\/\//.test(val)) { tally.told++; continue; }
    const m = val.match(/^(.+?):(\d+)(?:-\d+)?\s+["'`](.+)["'`]\s*$/);
    if (!m) { add('evidence', `Evidence ${key} should look like \`src/orders.ts:42 "bank.charge("\` (or start with \`user\` or \`proposed\`). Got: ${val || 'nothing'}`); continue; }
    const [, rel, lineNo, snip] = m, file = path.resolve(root, rel);
    if (!fs.existsSync(file) || !fs.statSync(file).isFile()) { add('evidence', `Evidence ${key} points to ${rel}, which doesn't exist under ${root}.`); continue; }
    if (squash(snip).length < 5) { add('evidence', `Evidence ${key} quotes only "${snip}". Quote enough of the line to prove the arrow.`); continue; }
    const lines = fs.readFileSync(file, 'utf8').split('\n'), want = squash(snip), n = +lineNo;
    const at = lines.map((l, i) => squash(l).includes(want) ? i + 1 : 0).filter(Boolean);
    if (!at.length) { add('evidence', `Evidence ${key}: "${snip}" is not in ${rel}. The code changed or the arrow is wrong. Read the file and fix one of them.`); continue; }
    tally.code++;
    const near = at.reduce((a, b) => Math.abs(b - n) < Math.abs(a - n) ? b : a);
    if (Math.abs(near - n) > 3) note(`Evidence ${key} is now on line ${near} of ${rel}, not ${n}.`);
  }
  if (missing.length) add('evidence', `${missing.length} arrow${missing.length > 1 ? 's have' : ' has'} no evidence: ${missing.map(([h, t]) => `${h === t ? '' : `${h}: `}${t}`).join('; ')}. For each, add \`%% evidence ${missing[0][0]}: path/to/file.ts:42 "code on that line"\`, or remove the arrow.`);
  for (const key of d.evidence.keys()) if (!seen.has(key) && !keys.some(k => k.num === key || k.alt === key)) add('evidence', `Evidence ${key} matches no arrow. Remove it, or draw the missing arrow.`);
  return tally;
}

// ---------- rendering ----------

function mmdc(args, dir) {
  const cfg = path.join(dir, 'puppeteer.json'), chrome = chromePath();
  fs.writeFileSync(cfg, JSON.stringify({ ...(chrome ? { executablePath: chrome } : {}), args: ['--no-sandbox'] }));
  const r = spawnSync(mmdcPath(), ['-p', cfg, ...args], { encoding: 'utf8', timeout: 120000, shell: process.platform === 'win32' });
  return { ok: r.status === 0, log: `${r.stdout || ''}\n${r.stderr || ''}` };
}

function explainError(log) {
  const line = log.match(/(?:Parse|Lexical) error on line (\d+)[^\n]*\n?([^\n]*)/);
  if (line) return `Mermaid can't parse it near line ${line[1]}: ${line[2].trim()}. Usual causes: a label that isn't in double quotes, a box named lowercase \`end\`, or a missing \`end\`.`;
  if (/Could not find Chrom|Failed to launch|ENOENT.*chrom/i.test(log)) return null;
  const e = log.match(/Error:[^\n]*/)?.[0];
  return e ? `Mermaid stopped with: ${e}` : null;
}

function renderMany(codes, dir, look) {
  const md = path.join(dir, 'in.md');
  fs.writeFileSync(md, codes.map(c => '```mermaid\n' + c.replace(/\n*$/, '\n') + '```\n').join('\n'));
  mmdc(['-i', md, '-o', path.join(dir, 'v.svg'), ...look], dir);
  return codes.map((_, i) => { const f = path.join(dir, `v-${i + 1}.svg`); return fs.existsSync(f) ? fs.readFileSync(f, 'utf8') : null; });
}

// ---------- measuring the drawing ----------

function sample(dstr) {
  const pts = [], t = dstr.match(/[a-zA-Z]|-?\d*\.?\d+(?:e-?\d+)?/g) || [];
  let i = 0, c = '', x = 0, y = 0; const num = () => parseFloat(t[i++]);
  const curve = f => { for (let k = 1; k <= 12; k++) pts.push(f(k / 12)); [x, y] = pts.at(-1); };
  while (i < t.length) {
    if (/[a-zA-Z]/.test(t[i])) c = t[i++];
    if (c === 'M' || c === 'L') { x = num(); y = num(); pts.push([x, y]); if (c === 'M') c = 'L'; }
    else if (c === 'H') { x = num(); pts.push([x, y]); }
    else if (c === 'V') { y = num(); pts.push([x, y]); }
    else if (c === 'C') { const [a, b, e, f, g, h] = Array.from({ length: 6 }, num), X = x, Y = y; curve(u => { const v = 1 - u; return [v ** 3 * X + 3 * v * v * u * a + 3 * v * u * u * e + u ** 3 * g, v ** 3 * Y + 3 * v * v * u * b + 3 * v * u * u * f + u ** 3 * h]; }); }
    else if (c === 'Q') { const [a, b, e, f] = Array.from({ length: 4 }, num), X = x, Y = y; curve(u => { const v = 1 - u; return [v * v * X + 2 * v * u * a + u * u * e, v * v * Y + 2 * v * u * b + u * u * f]; }); }
    else if (c === 'A') { i += 5; x = num(); y = num(); pts.push([x, y]); }
    else if (/[zZ]/.test(c)) c = '';
    else i++;
  }
  return pts;
}

function geometry(svg) {
  const at = (tag, n) => tag.match(new RegExp(`\\s${n}="([^"]*)"`))?.[1];
  const shift = tag => { const m = (at(tag, 'transform') || '').match(/translate\(\s*(-?[\d.e-]+)(?:[ ,]+(-?[\d.e-]+))?/); return m ? [+m[1], +(m[2] || 0)] : [0, 0]; };
  const out = { nodes: [], edges: [], labels: [], width: +(svg.match(/viewBox="[^"]*?([\d.]+) [\d.]+"/)?.[1] || 0) };
  const stack = [{ x: 0, y: 0 }]; let skip = 0;
  for (const m of svg.matchAll(/<(\/?)(\w+)([^>]*?)(\/?)>/g)) {
    const [tag, close, nm, , self] = m, top = stack.at(-1);
    if (/^(defs|marker|style|script)$/.test(nm)) { if (!self) skip += close ? -1 : 1; continue; }
    if (skip) continue;
    if (nm === 'g') {
      if (close) { stack.pop(); continue; }
      if (self) continue;
      const [dx, dy] = shift(tag), cls = ` ${at(tag, 'class') || ''} `, f = { x: top.x + dx, y: top.y + dy, node: top.node, label: top.label };
      if (cls.includes(' node ')) { f.node = { id: (at(tag, 'id') || '').replace(/^.*?flowchart-/, '').replace(/-\d+$/, ''), box: null }; out.nodes.push(f.node); }
      if (cls.includes(' label ') && at(tag, 'data-id')) f.label = at(tag, 'data-id');
      stack.push(f); continue;
    }
    if (close) continue;
    if (nm === 'path' && at(tag, 'data-edge') === 'true') {
      if (/invisible/.test(tag)) continue;
      out.edges.push({ id: at(tag, 'data-id') || at(tag, 'id'), pts: sample(at(tag, 'd') || '').map(([a, b]) => [a + top.x, b + top.y]) });
      continue;
    }
    const [sx, sy] = shift(tag), ox = top.x + sx, oy = top.y + sy;
    if (top.node && !top.node.box) {
      let pts = null, w = +at(tag, 'width'), h = +at(tag, 'height');
      if (nm === 'rect' && w && h) pts = [[+at(tag, 'x') || 0, +at(tag, 'y') || 0], [(+at(tag, 'x') || 0) + w, (+at(tag, 'y') || 0) + h]];
      else if (nm === 'circle') { const r = +at(tag, 'r'), a = +at(tag, 'cx') || 0, b = +at(tag, 'cy') || 0; pts = [[a - r, b - r], [a + r, b + r]]; }
      else if (nm === 'polygon') { pts = (at(tag, 'points') || '').trim().split(/\s+/).map(p => p.split(',').map(Number)); top.node.slanted = true; }
      else if (nm === 'path') pts = sample(at(tag, 'd') || '');
      if (pts?.length) { const X = pts.map(p => p[0] + ox), Y = pts.map(p => p[1] + oy); top.node.box = [Math.min(...X), Math.min(...Y), Math.max(...X), Math.max(...Y)]; }
    }
    if (nm === 'foreignObject' && top.label && +at(tag, 'width') > 1) out.labels.push({ id: top.label, box: [ox, oy, ox + +at(tag, 'width'), oy + +at(tag, 'height')] });
  }
  out.nodes = out.nodes.filter(n => n.box);
  return out;
}

function measure(svg, view) {
  const g = geometry(svg), ids = g.nodes.map(n => n.id);
  for (const e of g.edges) {
    const m = (e.id || '').match(/^L_(.+)_\d+$/)?.[1];
    if (m) for (const a of ids) if (m.startsWith(a + '_') && ids.includes(m.slice(a.length + 1))) { e.from = a; e.to = m.slice(a.length + 1); }
    e.name = e.from ? `${view(e.from)} → ${view(e.to)}` : e.id;
  }
  const inside = (p, b, pad) => p[0] > b[0] - pad && p[0] < b[2] + pad && p[1] > b[1] - pad && p[1] < b[3] + pad;
  const hit = (a, b, c, d) => {
    const q = (b[0] - a[0]) * (d[1] - c[1]) - (b[1] - a[1]) * (d[0] - c[0]); if (Math.abs(q) < 1e-9) return null;
    const t = ((c[0] - a[0]) * (d[1] - c[1]) - (c[1] - a[1]) * (d[0] - c[0])) / q, u = ((c[0] - a[0]) * (b[1] - a[1]) - (c[1] - a[1]) * (b[0] - a[0])) / q;
    return t >= 0 && t <= 1 && u >= 0 && u <= 1 ? [a[0] + t * (b[0] - a[0]), a[1] + t * (b[1] - a[1])] : null;
  };
  const crossings = [], through = [], labels = [];
  for (let i = 0; i < g.edges.length; i++) for (let j = i + 1; j < g.edges.length; j++) {
    const A = g.edges[i], B = g.edges[j], shared = g.nodes.filter(n => [A.from, A.to].includes(n.id) && [B.from, B.to].includes(n.id));
    const found = [];
    for (let a = 1; a < A.pts.length; a++) for (let b = 1; b < B.pts.length; b++) {
      const p = hit(A.pts[a - 1], A.pts[a], B.pts[b - 1], B.pts[b]);
      if (p && !shared.some(n => inside(p, n.box, 14)) && !found.some(f => Math.hypot(f[0] - p[0], f[1] - p[1]) < 6)) found.push(p);
    }
    for (const _ of found) crossings.push(`${A.name} crosses ${B.name}`);
  }
  for (const e of g.edges) for (const n of g.nodes) {
    if (!e.from || n.id === e.from || n.id === e.to) continue;
    const s = n.slanted ? 0.3 : 0.04, w = (n.box[2] - n.box[0]) * s, h = (n.box[3] - n.box[1]) * s;
    if (e.pts.some(p => inside(p, [n.box[0] + w, n.box[1] + h, n.box[2] - w, n.box[3] - h], 0))) through.push(`${e.name} runs through ${view(n.id)}`);
  }
  for (let i = 0; i < g.labels.length; i++) {
    const a = g.labels[i];
    for (let j = i + 1; j < g.labels.length; j++) {
      const b = g.labels[j];
      if (Math.min(a.box[2], b.box[2]) - Math.max(a.box[0], b.box[0]) > -5 && Math.min(a.box[3], b.box[3]) - Math.max(a.box[1], b.box[1]) > 6) labels.push([a.id, b.id]);
    }
  }
  const named = id => g.edges.find(e => e.id === id)?.name || id;
  return { crossings, through, labels: labels.map(([a, b]) => `the labels on ${named(a)} and ${named(b)} run together`), width: g.width, edges: g.edges.length };
}
const badness = m => m.crossings.length * 10 + m.through.length * 10 + m.labels.length * 3 + (tooWide(m) ? 5 : 0);
const tooWide = m => 16 * Math.min(1, PAGE_WIDTH / m.width) < MIN_TEXT;

// Mermaid places boxes by direction and by the order arrows are written, so both are worth trying.
function variants(code) {
  const out = [], head = /^(\s*(?:flowchart|graph)\s+)(TD|TB|LR|RL|BT)\b/m, dir = code.match(head)?.[2];
  const flip = c => c.replace(head, (_, a, b) => a + (/LR|RL/.test(b) ? 'TD' : 'LR'));
  const lines = code.split('\n'); let depth = 0; const idx = [];
  lines.forEach((l, i) => { if (/^\s*subgraph\b/.test(l)) depth++; else if (/^\s*end\s*$/.test(l)) depth--; else if (!depth && !/^\s*%%/.test(l) && /(--|==|-\.)/.test(l) && !/^\s*(classDef|class|style|linkStyle|---)/.test(l)) idx.push(i); });
  const reorder = order => { const c = [...lines]; order.forEach((from, k) => { c[idx[k]] = lines[from]; }); return c.join('\n'); };
  const orders = [[...idx].reverse()];
  let seed = 7; const rnd = () => (seed = (seed * 16807) % 2147483647) / 2147483647;
  for (let k = 0; k < 3 && idx.length > 2; k++) { const o = [...idx]; for (let i = o.length - 1; i > 0; i--) { const j = Math.floor(rnd() * (i + 1)); [o[i], o[j]] = [o[j], o[i]]; } orders.push(o); }
  if (dir) out.push({ code: flip(code), how: `change the direction to ${/LR|RL/.test(dir) ? 'TD' : 'LR'}` });
  if (!/^\s*linkStyle/m.test(code)) for (const o of orders) { const c = reorder(o); out.push({ code: c, how: 'write the arrows in a different order' }); if (dir) out.push({ code: flip(c), how: `change the direction to ${/LR|RL/.test(dir) ? 'TD' : 'LR'} and reorder the arrows` }); }
  return out;
}

// ---------- terminal preview ----------
// General box-and-line text art merges and crosses lines, so it isn't used. Maps are drawn as a numbered
// sequence, and steps as one straight path whose side branches name where they go. Neither can cross.

const DASH = { dotted: '┄', thick: '━' };
const oneLine = s => plain(s).replace(/\s*\n\s*/g, ' ').trim();

function drawSequence(bm, L) { return bm.renderMermaidASCII(L.join('\n'), { useAscii: false }).replace(/[ \t]+$/gm, '').replace(/\n+$/, ''); }

function drawSteps(g, width) {
  const out = new Map(g.boxes.map(n => [n.id, []])), into = new Map(g.boxes.map(n => [n.id, 0]));
  for (const e of g.edges) { out.get(e.source)?.push(e); into.set(e.target, (into.get(e.target) || 0) + 1); }
  // main path: the longest one, preferring solid arrows, since dashed ones mark the exceptions
  const longest = (start, taken) => {
    let best = { score: -1, path: [] }, steps = 0;
    const go = (id, path, seen, score) => {
      if (++steps > 20000) return;
      if (score > best.score) best = { score, path: [...path] };
      for (const e of out.get(id) || []) if (!seen.has(e.target) && !taken.has(e.target)) { seen.add(e.target); path.push(e); go(e.target, path, seen, score + (e.style === 'dotted' ? 0.1 : 1)); path.pop(); seen.delete(e.target); }
    };
    go(start, [], new Set([start]), 0); return best.path;
  };
  const lines = [], shown = new Set(), drawn = new Set();
  const starts = [...g.boxes.filter(n => !into.get(n.id)), ...g.boxes].map(n => n.id);
  for (const start of starts) {
    if (shown.has(start)) continue;
    const path = longest(start, shown), ids = [start, ...path.map(e => e.target)];
    ids.forEach(i => shown.add(i)); path.forEach(e => drawn.add(e));
    const w = Math.max(...ids.map(i => g.name(i).length)) + 4, mid = Math.floor(w / 2);
    if (lines.length) lines.push('');
    ids.forEach((id, k) => {
      const nm = g.name(id), pad = w - nm.length, decision = g.all.get(id)?.shape === 'diamond';
      const [tl, tr, bl, br] = decision ? ['╱', '╲', '╲', '╱'] : ['┌', '┐', '└', '┘'];
      const sides = (out.get(id) || []).filter(e => !drawn.has(e)).map(e => {
        let text = '', cur = e; const trail = [];
        for (let hop = 0; cur && hop < 12; hop++) {
          drawn.add(cur); const c = DASH[cur.style] || '─', lb = oneLine(cur.label || '');
          text += ` ${c}${c}${lb ? ` ${lb} ` : ''}${c}${c}▶ `;
          if (shown.has(cur.target)) { text += `${ids.indexOf(cur.target) >= 0 && ids.indexOf(cur.target) <= k ? 'back to' : 'on to'} "${g.name(cur.target)}"`; break; }
          shown.add(cur.target); trail.push(cur.target); text += `[${g.name(cur.target)}]`;
          const next = (out.get(cur.target) || []).filter(x => !drawn.has(x)); if (next.length !== 1) break; cur = next[0];
        }
        return text;
      });
      const body = `│${' '.repeat(Math.floor(pad / 2))}${nm}${' '.repeat(Math.ceil(pad / 2))}│`;
      lines.push(tl + '─'.repeat(w) + tr, body + (sides[0] || ''), bl + '─'.repeat(mid) + (k < path.length ? '┬' : '─') + '─'.repeat(w - mid - 1) + br);
      if (sides[1]) lines[lines.length - 1] += sides[1];
      for (const t of sides.slice(2)) lines.push(' '.repeat(mid + 1) + (k < path.length ? '│' : ' ') + ' '.repeat(w - mid) + t);
      if (k < path.length) { const e = path[k], bar = e.style === 'dotted' ? '┆' : e.style === 'thick' ? '┃' : '│', lb = oneLine(e.label || ''); lines.push(' '.repeat(mid + 1) + bar + (lb ? ` ${lb}` : ''), ' '.repeat(mid + 1) + '▼'); }
    });
  }
  for (const e of g.edges) if (!drawn.has(e)) lines.push('', `${g.name(e.source)} ${(DASH[e.style] || '─').repeat(2)}${e.label ? ` ${oneLine(e.label)} ` : ''}${(DASH[e.style] || '─').repeat(2)}▶ ${g.name(e.target)}`);
  // long side branches wrap under themselves instead of running off the screen
  return lines.flatMap(l => {
    if (l.length <= width) return [l.trimEnd()];
    const cut = l.lastIndexOf('▶ ', width), from = l.search(/ (──|┄┄|━━)/);
    if (cut < 0 || from < 0) return [l];
    return [l.slice(0, cut + 1), ' '.repeat(from + 3) + l.slice(cut + 2)];
  }).join('\n');
}

function preview(bm, d, g, seq) {
  const out = [];
  if (seq) {
    let n = 0;
    out.push(drawSequence(bm, d.clean.split('\n').filter(l => !/^\s*(autonumber|note\b)/i.test(l)).map(l => /^\s*(participant|actor|loop|alt|else|opt|par|and|critical|option|break|rect|end|activate|deactivate|create|destroy)\b/i.test(l) ? l
      : l.replace(/^(\s*[^:]+?(?:->>|->|-x|-\)|>>)\s*[+-]?[^:]+:\s*)(.+)$/, (_, a, b) => `${a}${++n}. ${b}`))));
    const leg = seq.notes.find(x => /legend|key/i.test(x)); if (leg) out.push('', leg);
    return out.join('\n');
  }
  if (d.kind === 'map') {
    const num = e => parseInt(plain(e.label)), es = [...g.edges].sort((a, b) => num(a) - num(b)), ids = [...new Set(es.flatMap(e => [e.source, e.target]))];
    out.push(drawSequence(bm, ['sequenceDiagram', ...ids.map((id, i) => `participant p${i} as ${g.name(id)}`), ...es.map(e => `p${ids.indexOf(e.source)}${e.style === 'dotted' ? '-->>' : '->>'}p${ids.indexOf(e.target)}: ${oneLine(e.label || '?').replace(/^(\d+)[:.)]\s*/, '$1. ').replace(/[:;#]/g, ' ')}`)]));
  } else out.push(drawSteps(g, REPLY_COLUMNS));
  const leg = [...g.legendIds].map(id => plain(g.all.get(id)?.label)).join('\n').trim(); if (leg) out.push('', leg);
  return out.join('\n');
}

// ---------- putting it together ----------

function gitRoot(dir) { try { return execFileSync('git', ['-C', dir, 'rev-parse', '--show-toplevel'], { encoding: 'utf8', stdio: ['ignore', 'pipe', 'ignore'] }).trim(); } catch { return dir; } }

async function checkOne(file, block, n, total, opt, bm) {
  const problems = [], notes = [], add = (rule, text) => problems.some(p => p.text === text) || problems.push({ rule, text }), note = t => notes.push(t);
  const d = { ...read(block.code), file }, inDoc = /\.(md|mdx|markdown)$/i.test(file);
  const flow = /^(flowchart|graph)$/.test(d.type), sequence = d.type === 'sequenceDiagram';
  let g = null, seq = null, keys = [], tally = { code: 0, told: 0, proposed: 0 };
  lintTitle(d, add);
  if (d.theme && inDoc) add('theme', `It fixes the theme to "${d.theme}". Remove it, so GitHub can switch between light and dark.`);
  if (flow) {
    let parsed; try { parsed = bm.parseMermaid(d.clean.trim()); } catch (e) { add('syntax', `Can't read it: ${e.message}`); }
    if (parsed) { g = lintFlow(d, parsed, add); g.direction = parsed.direction; g.all = parsed.nodes; keys = g.keys; }
  } else if (sequence) { seq = readSequence(d); keys = lintSequence(d, seq, add).keys; }
  else note(`Only the title, syntax and crossings are checked for ${d.type || 'this type'}. Check names and relationships by hand.`);
  if (flow || sequence) tally = checkEvidence(d, keys, opt.root, add, note);

  // draw it and measure the drawing itself
  const tmp = fs.mkdtempSync(path.join(os.tmpdir(), 'good-diagrams-'));
  const base = `${path.basename(file).replace(/\.\w+$/, '')}${total > 1 ? `-${n}` : ''}`, outDir = opt.out || path.join(os.tmpdir(), 'good-diagrams');
  let image = '', embed = '', crossings = null, better = null, blocked = '';
  if (!mmdcPath()) blocked = 'the renderer is not installed (run `setup`)';
  else {
    const src = path.join(tmp, 'd.mmd'), svg = path.join(tmp, 'd.svg');
    const drawnBySite = inDoc && !opt.out;
    const styled = mode => ['-b', BACKGROUND[mode], ...(d.theme ? [] : drawnBySite ? ['-t', 'neutral'] : ['-c', LOOK(mode)])];
    fs.writeFileSync(src, block.code);
    const r = mmdc(['-i', src, '-o', svg, ...styled('light')], tmp);
    if (!r.ok || !fs.existsSync(svg)) { const why = explainError(r.log); if (why) add('syntax', why); else blocked = `no browser could start (${r.log.trim().split('\n').at(-1).slice(0, 160)})`; }
    else {
      const view = id => g?.name(id) || id; let m = measure(fs.readFileSync(svg, 'utf8'), view), used = block.code;
      if (!sequence) {
        if (flow && badness(m) > 0) {
          const vs = variants(block.code), svgs = renderMany(vs.map(v => v.code), tmp, styled('light'));
          vs.forEach((v, i) => { if (svgs[i]) { v.m = measure(svgs[i], view); if (badness(v.m) < badness(better?.m || m)) better = v; } });
          if (better && opt.fix) { used = better.code; m = better.m; note(`Fixed the layout: ${better.how}.`); better.applied = true; fs.writeFileSync(src, used); }
        }
        const fix = better && !better.applied ? ` To fix: ${better.how}${badness(better.m) ? ' (better, not perfect)' : ''}. Run again with --fix to do it.` : better ? '' : ' No reordering fixes it, so remove an arrow, merge boxes, or split the diagram.';
        crossings = m.crossings.length;
        if (crossings) add('crossing', `${crossings} crossing${crossings > 1 ? 's' : ''}: ${m.crossings.slice(0, 3).join('; ')}.${fix}`);
        if (m.through.length) add('crossing', `${m.through.slice(0, 2).join('; ')}.${fix}`);
        if (m.labels.length) add('overlap', `In the drawing, ${m.labels.slice(0, 2).join('; ')}.${fix}`);
      }
      if (tooWide(m)) add('size', `The drawing is ${Math.round(m.width)} px wide, so its text shrinks to ${Math.round(16 * PAGE_WIDTH / m.width)} px in a README. Try another direction, or split it.`);
      fs.mkdirSync(outDir, { recursive: true });
      const version = opt.out ? '' : `-${createHash('sha256').update(used).digest('hex').slice(0, 8)}`;
      image = path.join(outDir, `${base}${version}.png`);
      mmdc(['-i', src, '-o', image, '-s', '2', ...styled(inDoc ? 'light' : 'dark')], tmp);
      if (!inDoc) embed = `<img src="${image}" alt="${d.title.replace(/["<>]/g, '')}" width="${Math.round(Math.min(m.width, PAGE_WIDTH))}">`;
      if (opt.out) for (const mode of ['light', 'dark']) mmdc(['-i', src, '-o', path.join(outDir, `${base}-${mode}.svg`), ...styled(mode)], tmp);
    }
  }
  fs.rmSync(tmp, { recursive: true, force: true });
  let art = '';
  if (opt.text && (g || seq)) { try { art = preview(bm, d, g, seq); } catch (e) { art = `(no text version: ${e.message})`; } }
  const columns = Math.max(0, ...art.split('\n').map(l => l.length));
  if (columns > REPLY_COLUMNS) note(`The text version is ${columns} columns wide and wraps in a chat reply past ${REPLY_COLUMNS}. Before pasting it, shorten the names and labels, merge participants, or split the diagram.`);
  return { problems, notes, image, embed, crossings, tally, art, title: d.title, line: block.line, blocked, arrows: keys.length, sequence, better, file, n };
}

function report(r) {
  const where = `${path.relative(process.cwd(), r.file) || r.file}:${r.line}`, out = [];
  const status = r.problems.length ? 'FAIL' : r.blocked ? 'INCOMPLETE' : 'PASS';
  out.push(`${status} ${where}${r.title ? ` "${r.title}"` : ''}`);
  for (const p of r.problems) out.push(`  [${p.rule}] ${p.text}`);
  if (r.blocked) out.push(`  Crossings were NOT checked: ${r.blocked}. Don't call this diagram done.`);
  if (!r.problems.length) {
    const t = r.tally, bits = [];
    if (r.arrows) bits.push(`${r.arrows} arrows`);
    if (t.code) bits.push(`${t.code} found in the code`);
    if (t.told) bits.push(`${t.told} from the request, not verified`);
    if (t.proposed) bits.push(`${t.proposed} proposed, not built yet`);
    if (r.crossings !== null) bits.push(`${r.crossings} crossings`);
    if (bits.length) out.push(`  ${bits.join(' · ')}`);
  }
  for (const n of r.notes) out.push(`  note: ${n}`);
  if (r.image && fs.existsSync(r.image)) out.push(`  image: ${r.image}`);
  if (r.embed && status === 'PASS') out.push(`  reply: ${r.embed}`);
  if (r.art) out.push('', ...(r.title ? [r.title, ''] : []), r.art);
  return out.join('\n');
}

async function check(file, opt) {
  const bm = await loadParser();
  if (!bm) { console.error(`Not set up yet. Run: node "${SELF}" setup`); return { code: 3, results: [] }; }
  const blocks = opt.only ? extract(file).filter(opt.only) : extract(file);
  const total = extract(file).length, results = [];
  for (const b of blocks) results.push(await checkOne(file, b, extract(file).findIndex(x => x.start === b.start) + 1, total, opt, bm));
  if (opt.fix) {
    let text = fs.readFileSync(file, 'utf8').replace(/\r\n/g, '\n');
    for (let i = blocks.length - 1; i >= 0; i--) if (results[i].better?.applied) text = text.slice(0, blocks[i].start) + results[i].better.code + text.slice(blocks[i].end);
    fs.writeFileSync(file, text);
  }
  const code = results.some(r => r.problems.length) ? 1 : results.some(r => r.blocked) ? 3 : 0;
  return { code, results };
}

async function hook() {
  let e; try { e = JSON.parse(fs.readFileSync(0, 'utf8')); } catch { return 0; }
  const raw = e.tool_input?.file_path; if (!raw) return 0;
  const file = path.resolve(e.cwd || process.cwd(), raw);
  if (!/\.(md|mdx|markdown|mmd|mermaid)$/i.test(file) || !fs.existsSync(file)) return 0;
  // Leave diagrams that were already committed alone: only what this session wrote is its job.
  const root = gitRoot(path.dirname(file)), tracked = path.relative(fs.realpathSync(root), fs.realpathSync(file)).split(path.sep).join('/');
  const committed = spawnSync('git', ['-C', root, 'show', `HEAD:${tracked}`], { encoding: 'utf8' });
  const before = committed.status === 0 ? committed.stdout.replace(/\r\n/g, '\n') : '';
  const changed = b => !before.includes(b.code);
  if (!extract(file).some(changed)) return 0;
  const { code, results } = await check(file, { root, only: changed });
  if (code === 0) return 0;
  const bad = results.filter(r => r.problems.length || r.blocked);
  console.error((bad.length ? bad.map(report).join('\n') : `Diagrams were not checked. Run: node "${SELF}" setup`) + '\nFix these before you finish. The rules are in the good-diagrams skill.');
  return 2;
}

function installHook(user) {
  const file = user ? path.join(os.homedir(), '.claude', 'settings.json') : path.join(gitRoot(process.cwd()), '.claude', 'settings.json');
  let s = {}; if (fs.existsSync(file)) s = JSON.parse(fs.readFileSync(file, 'utf8'));
  const list = ((s.hooks ??= {}).PostToolUse ??= []);
  if (JSON.stringify(list).includes('diagram.mjs')) { console.log(`Already on in ${file}.`); return 0; }
  const project = gitRoot(process.cwd()), rel = path.relative(project, SELF);
  const target = !user && !rel.startsWith('..') ? `"$CLAUDE_PROJECT_DIR/${rel.split(path.sep).join('/')}"` : `"${SELF}"`;
  list.push({ matcher: 'Edit|Write', hooks: [{ type: 'command', command: `node ${target} hook`, timeout: 120 }] });
  fs.mkdirSync(path.dirname(file), { recursive: true });
  fs.writeFileSync(file, JSON.stringify(s, null, 2) + '\n');
  console.log(`Added the diagram check to ${file}. Every diagram Claude writes is now checked. To turn it off, remove the entry that runs diagram.mjs.`);
  return 0;
}

const [cmd, ...rest] = process.argv.slice(2);
const flag = n => rest.includes(n), val = n => { const i = rest.indexOf(n); return i >= 0 ? rest[i + 1] : undefined; };
let exit = 0;
if (cmd === 'setup') exit = setup();
else if (cmd === 'hook') exit = await hook();
else if (cmd === 'install-hook') exit = installHook(flag('--user'));
else if (cmd === 'check') {
  const files = rest.filter((a, i) => !a.startsWith('--') && !['--out', '--root'].includes(rest[i - 1]));
  if (!files.length) { console.error('Which file? diagram.mjs check <file.md|file.mmd>'); exit = 3; }
  for (const f of files) {
    if (!fs.existsSync(f)) { console.error(`No such file: ${f}`); exit = 3; continue; }
    const opt = { root: path.resolve(val('--root') || gitRoot(path.dirname(path.resolve(f)))), out: val('--out') && path.resolve(val('--out')), fix: flag('--fix'), text: flag('--text') };
    const { code, results } = await check(path.resolve(f), opt);
    if (code !== 3 && !results.length) { console.log(`No Mermaid diagrams in ${f}.`); continue; }
    if (results.length) console.log(results.map(report).join('\n\n'));
    exit = Math.max(exit === 3 ? 0 : exit, code === 3 ? 0 : code) || (exit === 3 || code === 3 ? 3 : 0);
  }
} else { console.log(fs.readFileSync(SELF, 'utf8').split('\n').slice(1, 15).map(l => l.replace(/^\/\/ ?/, '')).join('\n')); exit = cmd ? 3 : 0; }
process.exitCode = exit;
