import { panes, terminalRows, exec, notify } from "herdr";
import { rowsToLines, occurrences, repairLink } from "./links.js";
import { transcriptUrls } from "./transcript.js";

const MAX_ROWS = 128;
const BELOW = 8;

export function screenLines(terminal) {
  const scroll = panes().find((p) => p.terminal === terminal)?.scroll;
  const total = scroll?.total ?? terminalRows(terminal, 0, 1)?.total ?? 0;
  const from = scroll ? scroll.offset : Math.max(0, total - MAX_ROWS);
  const read = terminalRows(terminal, from, Math.min(MAX_ROWS, scroll ? scroll.len + BELOW : MAX_ROWS));
  if (!read?.rows.length) return [];
  const width = read.rows[0].cells.reduce((n, c) => n + (c.wide ? 2 : 1), 0);
  return rowsToLines(read.rows, width);
}

export async function handleLink({ link, source }) {
  if (link.kind !== "url" || !source.terminal) return "pass";
  const fragment = /^https?:\/\//.test(link.raw) ? link.raw : link.url;
  const lines = screenLines(source.terminal);
  if (!occurrences(lines, fragment).some((o) => o.cut && o.rest)) return "pass";
  const urls = await transcriptUrls(source.terminal);
  const url = repairLink(lines, fragment, urls);
  if (!url) return "pass";
  await exec("open", [url]);
  notify({ title: "Opened full link", icon: "bufo/bufo-link.png", timeout: 1200 });
  return "handled";
}
