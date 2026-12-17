// Agents in grouped or priority views; parents take their most urgent sub-agent's place.

import { View, div, image, svg } from "gpui-kit";
import { v_flex, h_flex } from "gpui-base";
import { agents, terminals, panes, focused, spaces, run, theme, shared, setShared, setAgentOrder, openOverlay, closeOverlay, props, window, layout, exec, checking, settings, keys, nextCommand } from "herdr";
import * as P from "./prci.js";
import { rowLabel, trimTab } from "./label.js";
import * as S from "./sizing.js";
import * as T from "./strip.js";
import { px as z, SCALE } from "./scale.js";
import { prPill } from "./pill.js";
import { keyFor } from "./keyhint.js";
import { STATUS_BUFO, EMPTY_BUFO } from "./bufo.js";

const BLOCK = "agents";

function find(node, id) {
  if (node?.id === id) return node;
  for (const child of node?.children ?? []) {
    const found = find(child, id);
    if (found) return found;
  }
  return null;
}

// The sidebar's rail goes by its width, not a flag: dragging its edge narrows it too.
const narrow = () => (find(layout(), "sidebar")?.size?.px ?? Infinity) < 160;

// To the rail (on macOS wide enough for the traffic lights), or back to the width it had.
function toggleSidebar() {
  const width = find(layout(), "sidebar")?.size?.px;
  if (!narrow()) setShared("sidebar.width", width);
  // Mods edited before the rail went by width still read the flag.
  setShared("sidebar.collapsed", !narrow());
  run("layout.resize", { id: "sidebar", px: narrow() ? (shared("sidebar.width") ?? 268) : window()?.platform === "macos" ? 76 : 44 });
}

// Drops what an agent puts before its title: a status glyph or spinner and the separator
// after it ("✦  Working", "⠋ - Thinking"), and Codex's blinking "[ ! ] " / "[ . ] " mark.
// Stops at an opening bracket or quote, so a title that starts with one ("[web] login") keeps it,
// and at an emoji ("🔴 login", "❤️ deploy"), except for known status marks.
const clean = (s) => (s ?? "").replace(/^(?:\[ [!.] \] |[✋⏳]\uFE0F?(?=\s)|(?!(?:\p{Emoji}\uFE0F|[#*]\u20E3))[^\p{L}\p{N}\p{Ps}\p{Pi}\p{Emoji_Presentation}])+/u, "").trim();

function leadPanes(all) {
  const leads = new Map();
  for (const p of all) {
    if (!p.terminal) continue;
    const current = leads.get(p.tab);
    // First agent, else first focused terminal, else first terminal in the tab.
    if (!current || (!current.program?.agent && (p.program?.agent || (!current.focused && p.focused)))) leads.set(p.tab, p);
  }
  return leads;
}

function title(tab, l) {
  const prog = l?.program?.name;
  const live = clean(l?.title);
  // clean() would strip a path's leading ~ or /: test the title with only its status glyph gone.
  const path = /^[~/]|^[A-Za-z]:\\/.test((l?.title ?? "").replace(/^[^\p{L}\p{N}~/]+/u, ""));
  const telling = live && live !== (l?.terminal ?? l?.address) && live !== prog && !path && !live.includes("@") && live.toLowerCase() !== l?.program?.key;
  return (tab.name === prog || !tab.named) && telling ? live : tab.name;
}
const RANK = { blocked: 4, done: 3, working: 2, idle: 1 };
// A sub-agent without a pane isn't in agents(): its raw word, error counting as
// blocked. It's never done: it reports to its parent, and the parent's done is the news.
// A kept sub-agent (one with a pane) is in agents() too: it keeps its own status, done included.
const kidStatus = (k, listed) => {
  if (listed.has(k.address)) return listed.get(k.address);
  const s = k.status;
  return s === "error" ? "blocked" : s === "done" ? "idle" : s;
};
const SORTS = [
  { id: "priority", label: "Priority", icon: "clock" },
  { id: "grouped", label: "Grouped by space", icon: "layers" },
];
const sortOf = () => SORTS.find((s) => s.id === shared("agents.sort")) ?? SORTS[0];
const SECTION = { 4: "Needs you", 3: "Done", 2: "Working", 1: "Idle" };
const SECTION_STATUS = { 4: "blocked", 3: "done", 2: "working" };

// The agent's icon from the app's program table: a one-color glyph or a picture.
function icon(p, size, color) {
  if (!p?.icon) return null;
  return p.tint ? svg(p.icon).size(size).flex_none().text_color(color) : image(p.icon).w(size).h(size).flex_none();
}

export default class Agents extends View {
  init(_props, cx) {
    if (props()?.sortMenu) return;
    this.folded = new Set();
    this.sections = S.readFolds(localStorage.getItem("sections"));
    this.asked = null;
    // Each agent's last state and when it changed (ms), kept across restarts.
    try { this.changed = JSON.parse(localStorage.getItem("changed") ?? "{}"); } catch { this.changed = {}; }
    if (!this.changed || typeof this.changed !== "object" || Array.isArray(this.changed)) this.changed = {};
    try { this.pendingPins = JSON.parse(localStorage.getItem("pins") ?? "[]"); } catch { this.pendingPins = []; }
    if (!Array.isArray(this.pendingPins)) this.pendingPins = [];
    if (!this.pendingPins.length) localStorage.removeItem("pins");
    this.migratingPins = new Set();
    cx.timer.every(30000, (cx) => cx.notify());
    this.prs = new Map();
    this.lookups = new Set();
    this.prKeys = new Map();
    this.mode = T.readMode(localStorage.getItem("mode"));
    this.rowStates = [];
    this.sinceText = null;
    if (checking()) return;
    cx.timer.every(5000, (cx) => this.lookupPrs(cx));
    cx.spawn(async (cx) => {
      for (;;) {
        const c = await nextCommand();
        if (c === "toggle") this.toggleMode();
        else if (c.startsWith("next:")) this.focusNext(c.slice(5));
        cx.notify();
      }
    });
  }

  toggleMode() {
    this.mode = this.mode === "strip" ? "list" : "strip";
    localStorage.setItem("mode", this.mode);
  }

  focusNext(state) {
    const next = T.nextAgent(this.rowStates, state, focused()?.agent, this.sinceOf ?? {});
    if (next) run("pane.focus", { pane: next.pane });
  }

  publishSince(list) {
    this.sinceOf = T.sinceMap(list, this.changed);
    const text = JSON.stringify(this.sinceOf);
    if (text === this.sinceText) return;
    this.sinceText = text;
    if (text !== JSON.stringify(shared("agents.since") ?? {})) setShared("agents.since", this.sinceOf);
  }

  hint(action) {
    return keyFor(keys(), action, shared("layout"), window()?.platform === "macos");
  }

  isFolded(id) {
    return id.startsWith("sec-") ? S.sectionFolded(this.sections, id) : this.folded.has(id);
  }

  toggleFold(id) {
    if (!id.startsWith("sec-")) {
      this.folded.has(id) ? this.folded.delete(id) : this.folded.add(id);
      return;
    }
    this.sections = { ...this.sections, [id]: !S.sectionFolded(this.sections, id) };
    localStorage.setItem("sections", JSON.stringify(this.sections));
  }

  fit(content) {
    const zoom = Number(settings().zoom) || 1;
    this.resize(S.fitHeight(content, (globalThis.window?.viewport_size()?.height ?? 0) / zoom));
  }

  resize(px) {
    const node = find(layout(), BLOCK);
    if (!node || checking()) return;
    if (node.size?.px === px) {
      this.asked = null;
      return;
    }
    if (this.asked === px) return;
    this.asked = px;
    run("layout.resize", { id: BLOCK, px });
  }

  prKeysFor(list) {
    const byPane = new Map(panes().map((p) => [p.pane, p]));
    const machineOf = new Map(spaces().map((s) => [s.id, s.machine ?? null]));
    const keys = new Map();
    for (const a of list) {
      const p = byPane.get(a.pane);
      const key = p && P.lookupKey(machineOf.get(a.space), p.cwd, p.branch);
      if (key) keys.set(a.address, key);
    }
    return keys;
  }

  lookupPrs(cx) {
    if (!window()?.visible) return;
    const keys = [...this.prKeys.values()];
    P.prune(this.prs, keys);
    this.publishPrci();
    for (const key of P.dueKeys(keys, this.prs, this.lookups, Date.now())) {
      const [on, cwd] = JSON.parse(key);
      this.lookups.add(key);
      cx.spawn(async (cx) => {
        let result = null;
        try {
          const r = await exec("gh", P.GH_ARGS, { cwd, on, timeout: 20000 });
          if (r.code === 0) result = P.parsePr(r.stdout);
        } catch {}
        this.prs.set(key, { at: Date.now(), result });
        this.lookups.delete(key);
        this.publishPrci();
        cx.notify();
      });
    }
  }

  publishPrci() {
    const next = P.sharedPrci(this.prKeys, this.prs);
    if (JSON.stringify(next) === JSON.stringify(shared("prci") ?? {})) return;
    setShared("prci", next);
  }

  pill(t, a) {
    return prPill(t, `ag-${a.address}`, P.sharedEntry(this.prs.get(this.prKeys.get(a.address))?.result), SCALE);
  }

  // Stamps agents whose state changed. Done and idle count as one: looking at a
  // finished agent turns done into idle, and looking isn't the agent doing anything.
  track(list, now) {
    let dirty = false;
    for (const a of list) {
      const s = a.status === "done" ? "idle" : a.status;
      if (this.changed[a.address]?.s === s) continue;
      this.changed[a.address] = { s, at: now };
      dirty = true;
    }
    if (!dirty) return;
    // Gone and old: the list alone is empty right after a start.
    const listed = new Set(list.map((a) => a.address));
    for (const [k, c] of Object.entries(this.changed)) if (!listed.has(k) && now - c.at > 30 * 86400000) delete this.changed[k];
    localStorage.setItem("changed", JSON.stringify(this.changed));
  }

  // Keep offline pins until their terminal returns, and keep each pending until
  // core echoes the label so a failed write doesn't erase the old pin.
  migratePins(all) {
    const listed = new Map(all.filter((t) => t.state === "live").map((t) => [t.address, t]));
    const pending = this.pendingPins.filter((address) => {
      const terminal = listed.get(address);
      if (!terminal) return true;
      if (terminal.labels?.["herdr.pinned"]) return false;
      if (!this.migratingPins.has(address)) {
        this.migratingPins.add(address);
        run("terminal.pin", { terminal: address, pinned: true });
      }
      return true;
    });
    if (pending.length === this.pendingPins.length) return;
    this.pendingPins = pending;
    if (pending.length) localStorage.setItem("pins", JSON.stringify(pending));
    else localStorage.removeItem("pins");
  }

  since(a) {
    return this.changed[a.address]?.at ?? 0;
  }

  rank(a) {
    return RANK[a.status] ?? 0;
  }

  sortMenu(t) {
    const on = sortOf().id;
    return v_flex()
      .w_full()
      .p(5)
      .bg(t.popover)
      .text_size(12.8)
      .child(div().px(8).pt(4).pb(6).text_size(11).text_color(t.dim).child("Sort agents"))
      .children(SORTS.map((s) => h_flex()
        .id(`sort-${s.id}`)
        .h(31)
        .px(8)
        .gap(9)
        .rounded(7)
        .items_center()
        .text_color(t.foreground)
        .hover((el) => el.bg(t.hover))
        .on_click(() => {
          setShared("agents.sort", s.id);
          closeOverlay(props().overlay);
        })
        .child(svg(`mods/workspace-chrome/${s.icon}.svg`).size(14).flex_none().text_color(t.muted))
        .child(div().flex_1().child(s.label))
        .when(s.id === on, (el) => el.child(svg("mods/workspace-chrome/check.svg").size(14).flex_none().text_color(t.foreground)))));
  }

  peek(addr) {
    run("terminal.peek", { terminal: addr });
  }

  // Live sub-agents of `addr`, depth first, each with the tree lines in front of it.
  tree(all, addr, lead = []) {
    const kids = all.filter((k) => k.parent === addr && k.state === "live");
    return kids.flatMap((k, i) => {
      const last = i === kids.length - 1;
      return [
        { t: k, lines: [...lead, last ? "└" : "├"] },
        ...this.tree(all, k.address, [...lead, last ? "" : "│"]),
      ];
    });
  }

  subRow(t, s, shown) {
    const k = s.t;
    const st = kidStatus(k, this.listed);
    const pic = icon(k.program, z(14), t.foreground);
    const on = k.address === shown;
    return h_flex()
      .id(`sub-${k.address}`)
      .pl(z(39))
      .pr(z(8))
      .rounded(z(8))
      .h(z(26))
      .flex_none()
      .gap(0)
      .items_center()
      .text_size(z(12.5))
      .when(on, (el) => el.bg(t.raised))
      .hover((s) => s.bg(t.hover))
      .on_click(() => (this.listed.has(k.address) ? run("pane.focus", { terminal: k.address }) : this.peek(k.address)))
      .children(s.lines.map(l => div().self_start().mt(z(-4)).w(z(9)).h(z(17)).mr(z(4)).flex_none()
        .when(Boolean(l), el => el.border_l(1.5).border_color(t.input))
        .when(l === "└" || l === "├", el => el.border_b(1.5).rounded_bl(z(6)))))
      .when(Boolean(this.digits?.has(k.address)), (el) => el.child(div().mr(z(6)).child(this.digit(t, k.address))))
      .when(Boolean(pic), el => el.child(div().mr(z(8)).child(pic)))
      .child(div().flex_1().truncate().text_color(this.nameColor(t, st, on)).child(k.name || k.template || k.program?.name || k.address))
      .child(this.mark(t, st, `sub-st-${k.address}`));
  }

  mark(t, state, id, tip, size = z(16)) {
    const bufo = STATUS_BUFO[state] && image(STATUS_BUFO[state]).w(size).h(size).flex_none();
    const slot = div().id(id).w(size).h(size).flex_none().flex().items_center().justify_center().tooltip(tip ?? T.WORD[state] ?? T.WORD.idle);
    if (state === "blocked") return slot.rounded(size / 4).bg(t.blocked + "26").child(bufo);
    return bufo ? slot.child(bufo) : slot;
  }

  nameColor(t, state, active) {
    if (state === "blocked") return t.blocked;
    return active || state === "working" || state === "done" ? t.foreground : t.muted;
  }

  digit(t, address) {
    return div().w(z(8)).flex_none().text_size(z(11)).font_semibold().text_color(t.accent).child(this.digits.get(address) ?? "");
  }

  jumpStrip(t, rows) {
    const states = new Map(rows.map((r) => [r.address, r.state]));
    const names = new Map(agents().map((a) => [a.address, a.space_name || a.title || a.address]));
    return h_flex().flex_1().min_w(0).gap(z(5)).items_center().overflow_hidden()
      .children([...this.digits].map(([address, n]) => h_flex().id(`jump-${address}`).flex_none().gap(z(2)).items_center()
        .tooltip(names.get(address) ?? address)
        .child(div().text_size(z(11)).font_semibold().text_color(t.accent).child(n))
        .child(div().size(z(4)).rounded(z(2)).bg(t[states.get(address) ?? "idle"] ?? t.idle))));
  }

  strip(t, rows, sinceOf, now) {
    const count = T.counts(rows);
    const lead = T.leadState(count);
    const key = this.hint("agentlist.toggle");
    const leadBufo = !rows.length ? EMPTY_BUFO : lead && STATUS_BUFO[lead];
    const chip = (state) => {
      const oldest = rows.filter((r) => r.state === state).reduce((m, r) => Math.min(m, sinceOf[r.address] ?? Infinity), Infinity);
      const tip = `${T.WORD[state]} ${count[state]} · ${Number.isFinite(oldest) ? T.stateTip(state, oldest, now) + " · " : ""}click for the next`;
      const urgent = state === "blocked";
      return h_flex().id(`strip-${state}`).flex_shrink(1).min_w(0).h(z(20)).px(z(6)).gap(z(4)).items_center().rounded(z(5))
        .text_size(z(11.5)).cursor_pointer()
        .when(urgent, (el) => el.bg(t.blocked).text_color(T.inkOn(t.blocked, t.background, t.foreground)).font_semibold().loop("opacity", T.PULSE))
        .when(!urgent, (el) => el.font_medium().text_color(t[state]).hover((s) => s.bg(t.hover)))
        .tooltip(tip)
        .on_click((_e, cx) => {
          cx.stop_propagation();
          this.focusNext(state);
        })
        .child(div().min_w(0).flex_shrink(1).truncate().child(T.WORD[state]))
        .child(div().flex_none().child(String(count[state])));
    };
    const b = z(16);
    return h_flex().id("ag-strip").size_full().px(z(12)).gap(z(6)).items_center().bg(t.chrome).border_t(1).border_color(t.border).text_size(z(12))
      .when(Boolean(leadBufo), (el) => el.child(lead === "blocked"
        ? div().w(b).h(b).flex_none().rounded(z(4)).bg(t.blocked + "26").child(image(leadBufo).w(b).h(b).flex_none())
        : image(leadBufo).w(b).h(b).flex_none()))
      .when(!rows.length, (el) => el.child(div().flex_1().min_w(0).truncate().text_color(t.dim).child("No agents running")))
      .when(Boolean(this.digits) && rows.length > 0, (el) => el.child(this.jumpStrip(t, rows)))
      .when(!this.digits, (el) => el.children(T.STATES.filter((s) => count[s] > 0).map(chip)))
      .when(!this.digits && count.idle > 0, (el) => el.child(div().id("strip-idle").flex_none().text_size(z(11.5)).text_color(t.dim).tooltip(`${count.idle} idle`).child(`${count.idle} idle`)))
      .child(div().flex_1())
      .child(h_flex().id("strip-open").flex_none().h(z(20)).px(z(4)).gap(z(4)).items_center().rounded(z(5)).text_size(z(10)).text_color(t.dim).cursor_pointer()
        .hover((s) => s.bg(t.hover).text_color(t.foreground))
        .tooltip(key ? `Show the agent list  ${key}` : "Show the agent list")
        .on_click((_e, cx) => {
          this.toggleMode();
          cx.notify();
        })
        .when(Boolean(key), (el) => el.child(key))
        .child(svg("mods/agentlist/chevron-up.svg").size(z(13)).flex_none()));
  }

  render(cx) {
    const t = theme();
    if (props()?.sortMenu) return this.sortMenu(t);
    const collapsed = narrow();
    const sort = sortOf();
    let list = agents();
    const model = list.map((a) => a.address);
    this.listed = new Map(list.map((a) => [a.address, a.status]));
    const all = terminals();
    this.migratePins(all);
    const shown = focused()?.agent;
    const now = Date.now();
    this.track(list, now);
    this.publishSince(list);
    // A kept sub-agent (one with a pane) is in agents() too: where a tree shows
    // it, it gets no row of its own, unless it's pinned.
    const nested = new Set(collapsed ? [] : list.flatMap((a) => this.tree(all, a.address).map((s) => s.t.address)));
    list = list.filter((a) => a.pinned || !nested.has(a.address));
    const tabCounts = new Map();
    for (const a of list) tabCounts.set(a.tab, (tabCounts.get(a.tab) ?? 0) + 1);
    const byPriority = sort.id === "priority";
    // A helper's done is its own row's news: it doesn't pull a working parent out of Working.
    const kidRank = (k) => { const s = kidStatus(k, this.listed); return RANK[s === "done" ? "idle" : s] ?? 0; };
    const urgency = new Map(list.map((a) => [a.address, Math.max(this.rank(a), ...this.tree(all, a.address).map((s) => kidRank(s.t)))]));
    const rankOf = (a) => urgency.get(a.address);
    if (byPriority) list = [...list].sort((x, y) => rankOf(y) - rankOf(x) || this.since(y) - this.since(x) || y.seq - x.seq);
    const pinned = list.filter((a) => a.pinned);
    const rest = list.filter((a) => !a.pinned);
    list = [...pinned, ...rest];
    setAgentOrder(list.map((a) => a.address));
    this.digits = shared("whichkey.on") === true ? T.jumpDigits(list.map((a) => a.address), model) : null;
    this.prKeys = this.prKeysFor(list);
    this.rowStates = list.map((a) => ({ address: a.address, pane: a.pane, state: SECTION_STATUS[rankOf(a)] ?? "idle" }));
    if (!collapsed && this.mode === "strip") {
      this.resize(T.STRIP_HEIGHT);
      return this.strip(t, this.rowStates, this.sinceOf, now);
    }

    const withKids = (a, i) => {
      const subs = collapsed ? [] : this.tree(all, a.address);
      const r = row(a, i, subs);
      if (this.folded.has(a.address)) return [r];
      return [r, ...subs.map((s) => this.subRow(t, s, shown))];
    };

    // The fold chevron; folded, the count too, colored by the most urgent one.
    const fold = (a, subs) => {
      const sts = subs.map((s) => kidStatus(s.t, this.listed));
      const top = sts.reduce((m, s) => ((RANK[s] ?? 0) > (RANK[m] ?? 0) ? s : m), null);
      const open = !this.folded.has(a.address);
      return div()
        .id(`fold-${a.address}`)
        .h(z(18))
        .px(z(3))
        .gap(z(3))
        .flex()
        .items_center()
        .rounded(z(4))
        .text_size(z(11))
        .text_color(open ? t.dim : (t[top] ?? t.dim))
        .cursor_pointer()
        .hover((s) => s.bg(t.hover).text_color(t.foreground))
        .on_click((_e, cx) => {
          cx.stop_propagation();
          open ? this.folded.add(a.address) : this.folded.delete(a.address);
          cx.notify();
        })
        .child(svg(`mods/workspace-chrome/chevron-${open ? "down" : "right"}.svg`).size(z(11)).flex_none())
        .when(!open, (el) => el.child(String(subs.length)));
    };

    // A row reads "space \u00b7 detail": the detail is a tab someone named or the
    // agent's own title, never an automatic tab number unless two rows would
    // otherwise read the same.
    // Read the pane snapshot once: every host read copies the whole list into JS.
    const leads = leadPanes(panes());
    const spaceList = spaces();
    const tabs = new Map(spaceList.flatMap(s => s.tabs).map(tab => [tab.id, tab]));
    const labels = new Map(list.map(a => {
      const tab = tabs.get(a.tab);
      const many = tabCounts.get(a.tab) > 1;
      return [a.address, tab ? title(many ? { ...tab, named: false } : tab, many ? a : leads.get(a.tab)) : (a.title || a.program?.name || "")];
    }));
    const label = (a) => labels.get(a.address);
    const detail = new Map(list.map(a => [a.address, /^\d+$/.test(label(a)) ? null : label(a)]));
    const seen = {};
    for (const a of list) { const k = `${a.space_name}\u0000${detail.get(a.address) ?? ""}`; seen[k] = (seen[k] ?? 0) + 1; }
    for (const a of list) {
      if (detail.get(a.address) == null && seen[`${a.space_name}\u0000`] > 1) detail.set(a.address, label(a));
    }

    const row = (a, i, subs = []) => {
      const pic = icon(a.program, z(16), t.foreground);
      const more = detail.get(a.address);
      // An agent on another machine (`vps/t7`) says which.
      const machine = a.address.includes("/") ? a.address.split("/")[0] : null;
      if (collapsed) {
        return h_flex()
          .id(`ag-${a.address}`)
          .h(26)
          .mx(6)
          .px(2)
          .rounded(6)
          .flex_none()
          .items_center()
          .gap(4)
          .when(a.focused, (el) => el.bg(t.selected))
          .hover((s) => s.bg(t.hover))
          .on_click(() => run("pane.focus", { pane: a.pane }))
          .child(div().flex_1().min_w(0).whitespace_nowrap().text_right().text_color(a.focused ? t.foreground : t.muted).child(String(i + 1)))
          .child(h_flex().w(16).flex_none().items_center().justify_center().child(this.mark(t, a.status, `rail-st-${a.address}`, T.stateTip(a.status, this.since(a), now), 16)));
      }
      const when = this.since(a);
      const isPinned = a.pinned;
      const pin = div()
        .id(`pin-${a.address}`)
        .flex_none()
        .p(z(2))
        .rounded(z(4))
        .text_color(t.dim)
        .cursor_pointer()
        .hover((s) => s.bg(t.hover).text_color(t.foreground))
        .tooltip(isPinned ? "Unpin" : "Pin to the top")
        .on_click((_e, cx) => {
          cx.stop_propagation();
          run("terminal.pin", { terminal: a.address, pinned: !isPinned });
          // The row moves away from under the pointer, and no hover-out comes.
          this.hovered = null;
          cx.notify();
        })
        .child(svg(`mods/workspace-chrome/${isPinned ? "pin-off" : "pin"}.svg`).size(z(13)));
      // Under a space header the space goes without saying; an automatic tab number says nothing.
      // Without a space header above (priority, pinned) the row names its space.
      const full = byPriority || isPinned;
      const fallback = /^\d+$/.test(label(a)) ? a.program?.name || label(a) : label(a);
      const own = trimTab(more, a.space_name) ?? more ?? fallback;
      const text = full ? rowLabel({ space: a.space_name, tab: more }) : { primary: own, secondary: null, tooltip: own };
      const pill = this.pill(t, a);
      const blocked = a.status === "blocked";
      const ink = T.inkOn(t.blocked, t.background, t.foreground);
      return h_flex()
        .id(`ag-${a.address}`)
        .relative()
        .px(z(8))
        .h(z(30))
        .flex_none()
        .rounded(z(8))
        .items_center()
        .gap(z(9))
        .when(a.focused, (el) => el.bg(t.selected))
        .when(!a.focused && blocked, (el) => el.bg(t.blocked + "2e"))
        .when(blocked, (el) => el.child(div().absolute().left(0).top(0).bottom(0).w(3).rounded(1.5).bg(t.blocked).loop("opacity", T.PULSE)))
        .cursor_pointer()
        .hover((s) => s.bg(t.hover))
        .on_hover((on, cx) => {
          if (on) this.hovered = a.address;
          else if (this.hovered === a.address) this.hovered = null;
          cx.notify();
        })
        .on_click(() => run("pane.focus", { pane: a.pane }))
        .when(Boolean(this.digits), (el) => el.child(this.digit(t, a.address)))
        .when(Boolean(pic), el => el.child(div().id(`agent-fold-${a.address}`)
          .when(subs.length > 0, el => el.on_click((_e, cx) => {
            cx.stop_propagation();
            this.folded.has(a.address) ? this.folded.delete(a.address) : this.folded.add(a.address);
            cx.notify();
          })).child(pic)))
        .child(h_flex().id(`lbl-${a.address}`).flex_1().min_w(48).gap(z(5)).items_center().tooltip(text.tooltip)
          .child(div().min_w(0).flex_shrink(1).truncate().text_color(this.nameColor(t, a.status, a.focused)).when(blocked, (d) => d.font_semibold()).child(text.primary))
          .when(Boolean(text.secondary), el => el.child(div().min_w(0).flex_shrink(1000).truncate().text_color(t.dim).child(`\u00b7 ${text.secondary}`))))
        .when(Boolean(machine), el => el.child(div().min_w(0).flex_shrink(1).truncate().text_size(z(10)).text_color(t.dim).child(machine)))
        .when(subs.length > 0, el => el.child(fold(a, subs)))
        .when(this.hovered === a.address, el => el.child(pin))
        .when(!blocked && this.hovered !== a.address && Boolean(when), el => el.child(div().flex_none().text_size(z(11)).text_color(t.dim).child(T.duration(now - when))))
        .when(Boolean(pill), el => el.child(pill))
        .when(blocked && Boolean(when), el => el.child(div().flex_none().h(z(18)).px(z(5)).flex().items_center().rounded(z(5)).bg(t.blocked)
          .text_size(z(11)).font_semibold().text_color(ink).child(T.duration(now - when))))
        .child(this.mark(t, a.status, `st-${a.address}`, T.stateTip(a.status, when, now)));
    };

    // Groups in list order: spaces (grouped) or priority sections. Agents of a
    // space are next to each other in agents(), so neighbours make a group.
    const groups = pinned.length ? [{ id: "pinned", label: "Pinned", status: null, members: pinned }] : [];
    for (const a of rest) {
      const r = rankOf(a) || RANK.idle;
      const id = byPriority ? `sec-${r}` : `sp-${a.space}`;
      if (groups.at(-1)?.id === id) {
        groups.at(-1).members.push(a);
        continue;
      }
      groups.push({ id, label: byPriority ? SECTION[r] : a.space_name || "", status: byPriority ? SECTION_STATUS[r] : null, members: [a] });
    }

    // A group's header; it folds the group. Folded, it says how many and the most urgent state.
    const header = (g) => {
      const open = !this.isFolded(g.id);
      const top = g.members.reduce((m, a) => ((RANK[a.status] ?? 0) > (RANK[m] ?? 0) ? a.status : m), null);
      return h_flex()
        .id(g.id)
        .px(z(8))
        .pt(z(8))
        .h(z(30))
        .flex_none()
        .gap(z(6))
        .items_center()
        .text_size(z(11))
        .font_medium()
        .cursor_pointer()
        .hover((s) => s.text_color(t.foreground))
        .on_click((_e, cx) => {
          this.toggleFold(g.id);
          cx.notify();
        })
        .child(div().truncate().text_color(t[g.status] ?? t.dim).child(g.label))
        .when(byPriority || !open, (el) => el.child(div().text_color(t.dim).child(String(g.members.length))))
        .child(div().flex_1())
        .when(!open, (el) => el
          .when(!byPriority && top && top !== "idle", (el) => el.child(this.mark(t, top, `hd-st-${g.id}`)))
          .child(svg("mods/workspace-chrome/chevron-right.svg").size(z(11)).flex_none().text_color(t.dim)));
    };
    const rows = collapsed
      ? list.flatMap(withKids)
      : groups.flatMap((g) => [header(g), ...(this.isFolded(g.id) ? [] : g.members.flatMap(withKids))]);
    const shownMembers = collapsed ? list : groups.flatMap((g) => (this.isFolded(g.id) ? [] : g.members));
    const subCount = collapsed ? 0 : shownMembers.reduce((n, a) => n + (this.folded.has(a.address) ? 0 : this.tree(all, a.address).length), 0);
    const stripKey = this.hint("agentlist.toggle");
    this.fit(S.contentHeight({ rail: collapsed, rows: shownMembers.length, headers: groups.length, subs: subCount, empty: list.length === 0 }));

    return v_flex()
      .size_full()
      .min_h(0)
      .bg(t.chrome)
      .border_t(1)
      .border_color(t.border)
      .text_size(collapsed ? 13 : z(13))
      .when(!collapsed, (el) =>
        el.child(
          h_flex()
            .px(z(16))
            .h(z(41))
            .pt(z(14))
            .pb(z(5))
            .flex_none()
            .items_center()
            .justify_between()
            .child(div().text_size(z(11.5)).font_medium().text_color(t.dim).child("Agents"))
            .child(h_flex().gap(z(8)).items_center()
              .child(
                div()
                  .id("ag-sort")
                  .text_size(z(11))
                  .text_color(t.dim)
                  .hover((s) => s.text_color(t.foreground))
                  .on_click(() => openOverlay({ mod: "agentlist", kind: "popup", width: 200, height: 140, props: { sortMenu: true } }))
                  .tooltip(`Sort agents: ${sort.label}`)
                  .child(svg(`mods/workspace-chrome/${sort.icon}.svg`).size(z(14))),
              )
              .child(h_flex().id("ag-strip-back").h(z(20)).px(z(4)).gap(z(4)).items_center().rounded(z(5)).text_size(z(10)).text_color(t.dim).cursor_pointer()
                .hover((s) => s.bg(t.hover).text_color(t.foreground))
                .tooltip(stripKey ? `Back to the strip  ${stripKey}` : "Back to the strip")
                .on_click((_e, cx) => {
                  this.toggleMode();
                  cx.notify();
                })
                .when(Boolean(stripKey), (el) => el.child(stripKey))
                .child(svg("mods/workspace-chrome/chevron-down.svg").size(z(13)).flex_none()))),
        ),
      )
      .when(list.length === 0 && !collapsed, (el) =>
        el.child(div().px(z(12)).text_size(z(12)).text_color(t.dim).child("No agent status yet. Agents show up here when they report their status. Older versions and agents inside tmux may not.")),
      )
      .child(v_flex().id("ag-list").flex_1().min_h(0).px(collapsed ? 0 : z(8)).overflow_y_scrollbar().mode("always").children(rows))
      .when(collapsed, (el) =>
        el.child(
          h_flex()
            .h(28)
            .items_center()
            .justify_center()
            .child(
              div()
                .id("collapse")
                .text_size(13)
                .text_color(t.dim)
                .hover((s) => s.text_color(t.foreground))
                .on_click(toggleSidebar)
                .child("»"),
            ),
        ),
      );
  }
}
