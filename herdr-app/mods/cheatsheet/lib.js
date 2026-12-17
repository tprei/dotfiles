const MODIFIERS = { cmd: "Cmd", ctrl: "Ctrl", alt: "Alt", shift: "Shift", fn: "Fn" };
const KEY_NAMES = {
  escape: "Esc", enter: "Enter", tab: "Tab", space: "Space", backspace: "Backspace",
  left: "Left", right: "Right", up: "Up", down: "Down",
};

const ABOUT = {
  "mod.open:picker": "Switch space or tab",
  "mod.open:cheatsheet": "Search every key",
  "mod.open:vicopy": "Copy mode",
  "mod.open:extrakto": "Extract words, paths, and URLs from output",
  "hub.reader": "Reader over the focused Claude session",
  "app.palette": "Command palette",
  "layout.toggle:sidebar": "Toggle sidebar",
  "hub.nav:left": "Focus pane left, or pass the key to Vim, fzf, and ssh",
  "hub.nav:down": "Focus pane down, or pass the key to Vim, fzf, and ssh",
  "hub.nav:up": "Focus pane up, or pass the key to Vim, fzf, and ssh",
  "hub.nav:right": "Focus pane right, or pass the key to Vim, fzf, and ssh",
  "hub.last_pane": "Last focused pane",
  "hub.copy": "Copy the selection, or send Ctrl+C when nothing is selected",
  "hub.jump": "Jump to the agent that needs you",
  "hub.edit_scrollback": "Edit scrollback in Neovim",
  "hub.fork": "Fork the Claude session into a new space",
  "hub.new_tab": "New tab, named first",
  "hub.new_space": "New space, named first",
  "groups.set": "Set the group of the selected spaces",
  "groups.new_group": "New group",
  "agentlist.toggle": "Switch the Agents section between the strip and the list",
  "annotate.add": "Annotate the selected terminal text",
  "annotate.focus": "Move the keyboard to the annotations card",
  "annotate.toggle": "Collapse or expand the annotations card",
  "annotate.paste": "Paste annotations to the prompt",
  "annotate.send": "Paste annotations to the prompt and send",
  "whichkey.toggle": "Show key hints and jump numbers",
  "tab.select:N": "Tab N",
  "space.select:N": "Space N",
  "agent.select:N": "Agent N",
};

const SECTIONS = [
  ["Panes", /^pane\.|^hub\.(nav|last_pane)/],
  ["Tabs", /^tab\.|^hub\.new_tab/],
  ["Agents", /^agent\.|^agentlist\.|^hub\.jump/],
  ["Spaces", /^space\.|^groups\.|^hub\.new_space/],
  ["Tools", /^mod\.open|^hub\.|^annotate\./],
  ["Terminal", /^terminal\.|^send:/],
  ["App", /./],
];

function formatStroke(stroke) {
  const parts = stroke.split("-");
  let key = parts.pop();
  if (key === "") {
    key = "-";
    parts.pop();
  }
  const name = KEY_NAMES[key.toLowerCase()] ?? (key.length === 1 ? key.toUpperCase() : key);
  return [...parts.map((part) => MODIFIERS[part.toLowerCase()] ?? part), name].join("+");
}

export function formatKeys(keys) {
  return keys.trim().split(/\s+/).map(formatStroke).join(" ");
}

export function describe(action) {
  if (ABOUT[action]) return ABOUT[action];
  if (action.startsWith("send:")) return `Type ${JSON.stringify(action.slice(5))}`;
  const [name, arg] = action.split(":");
  const words = name.replace(/[._]/g, " ");
  const text = arg ? `${words} ${arg}` : words;
  return text[0].toUpperCase() + text.slice(1);
}

export function collapseNumbered(bindings) {
  const runs = new Map();
  const rows = [];
  for (const binding of bindings) {
    const key = /^(.*-)([1-9])$/.exec(binding.keys);
    const action = key && new RegExp(`^(.*:)${key[2]}$`).exec(binding.action);
    if (!action) {
      rows.push(binding);
      continue;
    }
    const id = `${binding.section}|${key[1]}|${action[1]}`;
    let run = runs.get(id);
    if (!run) {
      run = { section: binding.section, prefix: key[1], action: `${action[1]}N`, digits: [] };
      runs.set(id, run);
      rows.push(run);
    }
    run.digits.push(Number(key[2]));
  }
  return rows.map((row) => {
    if (!row.digits) return row;
    const low = Math.min(...row.digits);
    const high = Math.max(...row.digits);
    return { section: row.section, keys: low === high ? `${row.prefix}${low}` : `${row.prefix}${low}..${high}`, action: row.action };
  });
}

export function appSections(bindings) {
  const rows = collapseNumbered(bindings).map((binding) => ({
    keys: formatKeys(binding.keys),
    about: describe(binding.action),
    action: binding.action,
  }));
  const taken = new Set();
  return SECTIONS.map(([title, pattern]) => ({
    title,
    rows: rows.filter((row) => !taken.has(row) && pattern.test(row.action) && taken.add(row)),
  })).filter((section) => section.rows.length > 0);
}

export function modSection(title, text) {
  let entries;
  try {
    entries = JSON.parse(text ?? "[]");
  } catch {
    return null;
  }
  if (!Array.isArray(entries)) return null;
  const rows = entries
    .filter((entry) => typeof entry?.keys === "string" && typeof entry?.about === "string")
    .map((entry) => ({ keys: formatKeys(entry.keys), about: entry.about, action: entry.action ?? "" }));
  return rows.length > 0 ? { title, rows } : null;
}

export function filterSections(sections, query) {
  const needle = query.trim().toLowerCase();
  if (!needle) return sections;
  return sections
    .map((section) => ({
      title: section.title,
      rows: section.rows.filter((row) => `${row.keys} ${row.about} ${section.title}`.toLowerCase().includes(needle)),
    }))
    .filter((section) => section.rows.length > 0);
}
