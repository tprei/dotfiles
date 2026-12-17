const MAC = { ctrl: "⌃", alt: "⌥", shift: "⇧", cmd: "⌘", fn: "fn" };
const OTHER = { ctrl: "Ctrl+", alt: "Alt+", shift: "Shift+", cmd: "Super+", fn: "Fn+" };
const ORDER = ["ctrl", "alt", "shift", "cmd", "fn"];
const NAMES = { enter: "⏎", escape: "esc", tab: "⇥", space: "space", backspace: "⌫", left: "←", right: "→", up: "↑", down: "↓" };

function stroke(text, mac) {
  const trailingDash = text.endsWith("--") || text === "-";
  const parts = trailingDash ? [...text.slice(0, -2).split("-").filter(Boolean), "-"] : text.split("-");
  const key = parts.pop();
  const held = new Set(parts.map((p) => p.toLowerCase()));
  const glyphs = mac ? MAC : OTHER;
  const mods = ORDER.filter((m) => held.has(m)).map((m) => glyphs[m]).join("");
  const name = NAMES[key.toLowerCase()] ?? (key.length === 1 ? key.toUpperCase() : key);
  return mods + name;
}

export function formatKeys(keys, mac) {
  return String(keys ?? "").trim().split(/\s+/).filter(Boolean).map((s) => stroke(s, mac)).join(" ");
}

export function keyFor(bindings, action, layoutName, mac) {
  const matches = (bindings ?? []).filter((b) => b.action === action);
  const binding = matches.find((b) => b.section === `layout:${layoutName}`) ?? matches.find((b) => b.section === "global");
  return binding ? formatKeys(binding.keys, mac) : "";
}
