export const PALETTE = ["ansi4", "ansi2", "ansi3", "ansi5", "ansi6", "ansi1"];
export const RANK = { blocked: 4, done: 3, working: 2, idle: 1 };

export function empty() {
  return { groups: [], members: {} };
}

export function read(value) {
  if (!value || typeof value !== "object" || !Array.isArray(value.groups)) return empty();
  const groups = value.groups
    .filter((g) => g && typeof g.id === "string" && typeof g.name === "string")
    .map((g) => ({ id: g.id, name: g.name, color: typeof g.color === "string" ? g.color : PALETTE[0], collapsed: Boolean(g.collapsed) }));
  const members = value.members && typeof value.members === "object" && !Array.isArray(value.members) ? { ...value.members } : {};
  return { groups, members };
}

export const machineOf = (spaceId) => (spaceId.includes("/") ? spaceId.split("/")[0] : null);

export function readiness(machines) {
  const layouts = new Map(machines.map((m) => [m.name ?? null, m.layout]));
  return (machine) => (layouts.has(machine) ? layouts.get(machine) === "ready" : machine === null);
}

export function prune(state, spaceIds, ready) {
  const ids = new Set(spaceIds);
  const groupIds = new Set(state.groups.map((g) => g.id));
  const members = {};
  let changed = false;
  for (const [space, group] of Object.entries(state.members)) {
    const gone = !ids.has(space) && ready(machineOf(space));
    const orphan = group !== null && !groupIds.has(group);
    if (gone || orphan) changed = true;
    else members[space] = group;
  }
  return changed ? { ...state, members } : state;
}

export const groupOf = (state, spaceId) => state.members[spaceId] ?? null;

export const byName = (state, name) => {
  const wanted = name.trim().toLowerCase();
  return state.groups.find((g) => g.name.toLowerCase() === wanted) ?? null;
};

export function nextColor(state) {
  const uses = (c) => state.groups.filter((g) => g.color === c).length;
  return PALETTE.reduce((best, c) => (uses(c) < uses(best) ? c : best));
}

export function create(state, id, name) {
  const group = { id, name: name.trim(), color: nextColor(state), collapsed: false };
  return { ...state, groups: [...state.groups, group] };
}

const update = (state, id, change) => ({ ...state, groups: state.groups.map((g) => (g.id === id ? { ...g, ...change(g) } : g)) });

export const rename = (state, id, name) => (name.trim() ? update(state, id, () => ({ name: name.trim() })) : state);

export const toggle = (state, id) => update(state, id, (g) => ({ collapsed: !g.collapsed }));

export const cycleColor = (state, id) => update(state, id, (g) => ({ color: PALETTE[(PALETTE.indexOf(g.color) + 1) % PALETTE.length] }));

export function remove(state, id) {
  const members = Object.fromEntries(Object.entries(state.members).map(([s, g]) => [s, g === id ? null : g]));
  return { groups: state.groups.filter((g) => g.id !== id), members };
}

export function removeByName(state, name) {
  const group = byName(state, name);
  return group ? remove(state, group.id) : state;
}

export const assign = (state, spaceId, groupId) => ({ ...state, members: { ...state.members, [spaceId]: groupId } });

export function move(state, id, direction) {
  const from = state.groups.findIndex((g) => g.id === id);
  const to = from + (direction === "up" ? -1 : direction === "down" ? 1 : 0);
  if (from === -1 || to === from || to < 0 || to >= state.groups.length) return state;
  const groups = [...state.groups];
  [groups[from], groups[to]] = [groups[to], groups[from]];
  return { ...state, groups };
}

export function moveByName(state, name, direction) {
  const group = byName(state, name);
  return group ? move(state, group.id, direction) : state;
}

export function choose(state, spaceId, text, picked, makeId) {
  if (!text.trim()) return assign(state, spaceId, null);
  if (picked) return assign(state, spaceId, picked);
  const found = byName(state, text);
  if (found) return assign(state, spaceId, found.id);
  const id = makeId();
  return assign(create(state, id, text), spaceId, id);
}

export function choices(state, text) {
  const q = text.trim().toLowerCase();
  const hits = state.groups.filter((g) => g.name.toLowerCase().includes(q));
  hits.sort((a, b) => Number(!a.name.toLowerCase().startsWith(q)) - Number(!b.name.toLowerCase().startsWith(q)));
  const items = hits.map((g) => ({ group: g }));
  if (q && !byName(state, text)) items.push({ create: text.trim() });
  return items;
}

export function urgent(statuses) {
  return statuses.reduce((top, s) => ((RANK[s] ?? 0) > (RANK[top] ?? 0) ? s : top), null);
}

const branch = (kids) => kids.map((k, n) => ({ ...k, tree: n === kids.length - 1 ? "└─" : "├─" }));

export function arrange(rows, state) {
  const units = [];
  for (const r of rows) {
    if (!r.tree || !units.length) units.push({ head: { ...r, tree: null }, kids: [] });
    else units.at(-1).kids.push(r);
  }
  const placed = [];
  for (const u of units) {
    const group = groupOf(state, u.head.id);
    const own = [];
    const out = [];
    for (const k of u.kids) {
      const g = groupOf(state, k.id);
      if (g && g !== group) out.push({ head: { ...k, tree: null }, kids: [], group: g });
      else own.push(k);
    }
    placed.push({ head: u.head, kids: own, group }, ...out);
  }
  const known = new Set(state.groups.map((g) => g.id));
  const machinesInOrder = [...new Set(placed.map((u) => u.head.machine ?? null))];
  const flat = (u) => [{ ...u.head, group: u.group }, ...branch(u.kids).map((k) => ({ ...k, group: u.group }))];
  return machinesInOrder.flatMap((m) => {
    const mine = placed.filter((u) => (u.head.machine ?? null) === m);
    return [
      ...state.groups.flatMap((g) => mine.filter((u) => u.group === g.id).flatMap(flat)),
      ...mine.filter((u) => !u.group || !known.has(u.group)).flatMap((u) => flat({ ...u, group: null })),
    ];
  });
}

export function movePlan(order, target) {
  const now = [...order];
  const moves = [];
  for (let i = 0; i < target.length; i++) {
    const from = now.indexOf(target[i]);
    if (from === -1 || from === i) continue;
    moves.push({ id: target[i], index: i + 1 });
    now.splice(i, 0, now.splice(from, 1)[0]);
  }
  return moves;
}

export const sameOrder = (order, target) => order.length === target.length && order.every((id, i) => id === target[i]);
