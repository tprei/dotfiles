const SHIFTED = {
  "`": "~", "1": "!", "2": "@", "3": "#", "4": "$", "5": "%", "6": "^", "7": "&", "8": "*", "9": "(", "0": ")",
  "-": "_", "=": "+", "[": "{", "]": "}", "\\": "|", ";": ":", "'": "\"", ",": "<", ".": ">", "/": "?",
};
const MODIFIERS = ["ctrl", "alt", "shift", "cmd", "fn"];

export function canonical(keystroke) {
  const parts = keystroke.split("-");
  let key = parts.pop();
  if (key === "" && parts.length && parts[parts.length - 1] === "") {
    parts.pop();
    key = "-";
  }
  const mods = new Set(parts.map((m) => (m === "control" ? "ctrl" : m === "option" ? "alt" : m)));
  if (mods.has("shift") && SHIFTED[key]) {
    mods.delete("shift");
    key = SHIFTED[key];
  } else if (mods.has("shift") && /^[a-z]$/.test(key)) {
    key = key.toUpperCase();
    mods.delete("shift");
  } else if (/^[A-Z]$/.test(key)) {
    mods.delete("shift");
  }
  return [...MODIFIERS.filter((m) => mods.has(m)), key].join("-");
}

export function parseKeys(entries) {
  const map = new Map();
  for (const entry of entries) {
    for (const keys of [entry.keys].flat()) map.set(canonical(keys), entry.action);
  }
  return map;
}

export function eventKeys(event) {
  const out = [canonical(event.keystroke)];
  const m = event.modifiers ?? {};
  if (event.key_char && !m.control && !m.alt && !m.platform && event.key_char.length === 1) {
    out.push(canonical(event.key_char));
  }
  return out;
}

export function actionFor(map, event) {
  for (const k of eventKeys(event)) if (map.has(k)) return map.get(k);
  return null;
}
