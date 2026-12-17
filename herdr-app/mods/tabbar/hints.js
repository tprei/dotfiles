export function tabHints(tabs, hintFor) {
  const hints = new Map();
  let n = 0;
  for (const tab of tabs) {
    if (tab.settled) continue;
    n += 1;
    if (n > 9) break;
    const hint = hintFor(n);
    if (hint) hints.set(tab.id, hint);
  }
  return hints;
}
