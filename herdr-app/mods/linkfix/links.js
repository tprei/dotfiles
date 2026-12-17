const URL_CHAR = "[A-Za-z0-9\\-._~:/?#\\[\\]@!$&'()*+,;=%]";
const PIECE = new RegExp(`^${URL_CHAR}+`);
const LEAD = /^[\s│┃|>]*(?:[-*•·–]\s+|\d+[.)]\s+)?/u;
const URL = new RegExp(`https?://${URL_CHAR}+`, "g");
const EDGE = 4;

export function machineOf(address) {
  return address && address.includes("/") ? address.split("/")[0] : null;
}

export function rowsToLines(rows, width) {
  const lines = [];
  let text = "";
  let lastCol = -1;
  for (const row of rows) {
    let col = 0;
    for (const cell of row.cells) {
      text += cell.text || " ";
      if (cell.text.trim()) lastCol = col;
      col += cell.wide ? 2 : 1;
    }
    if (!row.wrapped) {
      lines.push({ text: text.trimEnd(), atEdge: lastCol >= width - EDGE });
      text = "";
      lastCol = -1;
    }
  }
  if (text) lines.push({ text: text.trimEnd(), atEdge: lastCol >= width - EDGE });
  return lines;
}

export function trimUrl(url) {
  let out = url.replace(/[.,;:!?'"]+$/, "");
  for (const [open, close] of [["(", ")"], ["[", "]"]]) {
    while (out.endsWith(close) && out.split(close).length > out.split(open).length) out = out.slice(0, -1).replace(/[.,;:!?'"]+$/, "");
  }
  return out;
}

export function extractUrls(text) {
  return [...text.matchAll(URL)].map((m) => trimUrl(m[0])).filter((u) => /^https?:\/\/[^/]+\.[^/]/.test(u) || /^https?:\/\/localhost/.test(u));
}

export function continuation(lines, index) {
  let joined = "";
  for (let i = index + 1; i < lines.length; i++) {
    const body = lines[i].text.replace(LEAD, "");
    const piece = PIECE.exec(body)?.[0] ?? "";
    if (!piece) break;
    joined += piece;
    if (body.length > piece.length || !lines[i].atEdge) break;
  }
  return joined;
}

export function occurrences(lines, fragment) {
  const out = [];
  lines.forEach((line, index) => {
    for (let at = line.text.indexOf(fragment); at >= 0; at = line.text.indexOf(fragment, at + 1)) {
      const end = at + fragment.length;
      const tail = /^\S*/.exec(line.text.slice(end))[0];
      if (trimUrl(fragment + tail) !== fragment) continue;
      const cut = line.text.slice(end).trim() === "";
      out.push({ index, cut, atEdge: line.atEdge, rest: cut ? continuation(lines, index) : "" });
    }
  });
  return out;
}

function confirmed(fragment, rest, urls) {
  const longer = urls.filter((u) => u.length > fragment.length && u.startsWith(fragment));
  const whole = longer.filter((u) => rest.startsWith(u.slice(fragment.length)));
  if (whole.length) return whole.reduce((a, b) => (b.length > a.length ? b : a));
  const partial = longer.filter((u) => rest && u.slice(fragment.length).startsWith(rest));
  return partial.length === 1 ? partial[0] : null;
}

export function repairLink(lines, fragment, transcriptUrls) {
  const found = occurrences(lines, fragment);
  if (!found.length || found.some((o) => !o.cut || !o.rest)) return null;
  const rests = [...new Set(found.map((o) => o.rest))];
  if (rests.length !== 1) return null;
  const rest = rests[0];
  if (transcriptUrls) return confirmed(fragment, rest, transcriptUrls);
  if (!found.every((o) => o.atEdge)) return null;
  const url = trimUrl(fragment + rest);
  return url.length > fragment.length ? url : null;
}

export function repairUrls(items, text, transcriptUrls) {
  const lines = text.split("\n").map((t) => ({ text: t.trimEnd(), atEdge: true }));
  const seen = new Set();
  const out = [];
  const add = (url) => {
    if (!seen.has(url)) out.push(url);
    seen.add(url);
  };
  for (const url of items) add(repairLink(lines, url, transcriptUrls) ?? url);
  return out;
}
