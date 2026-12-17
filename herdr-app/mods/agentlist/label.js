const SEPARATOR = /^[\s\-_.:·/]+/;

export function trimTab(tab, ...names) {
  let rest = String(tab ?? "").trim();
  if (!rest || /^\d+$/.test(rest)) return null;
  for (const name of names) {
    if (!name) continue;
    const lower = rest.toLowerCase();
    const prefix = name.toLowerCase();
    if (lower === prefix) return null;
    if (lower.startsWith(prefix) && SEPARATOR.test(rest.slice(name.length))) rest = rest.slice(name.length).replace(SEPARATOR, "");
  }
  return rest || null;
}

export function rowLabel({ space, tab }) {
  const primary = space || String(tab ?? "");
  const secondary = trimTab(tab, space, primary);
  return { primary, secondary, tooltip: secondary ? `${primary} · ${secondary}` : primary };
}
