// Workspace spaces: stable colored avatars, worktrees under their checkout,
// grouped by machine when more than one is known. After a space's name, the repo
// its first terminal is in now, only where unusual: branch, ahead/behind. Agent state lives in the agents list, not here. Click to
// switch, right-click for its menu, drag to reorder.

import { View, div, svg, image } from "gpui-kit";
import { v_flex, h_flex, ScrollHandle, InputState, Input } from "gpui-base";
import { spaces, machines, panes, agents, run, openOverlay, closeOverlay, exec, hc, theme, shared, setShared, watchFolder, window, layout, props, focused, nextCommand } from "herdr";
import * as G from "./model.js";
import * as S from "./sidebar.js";
import { prPill } from "./pill.js";
import { SCALE, scaled as z, sizer } from "./scale.js";
import * as N from "./blocked.js";

const groupState = () => G.read(shared("groups"));
const saveGroups = (next) => setShared("groups", next);
const makeId = () => `g${Date.now().toString(36)}${Math.random().toString(36).slice(2, 6)}`;
const groupColor = (t, g) => t[g?.color] ?? t.accent;
const newSpace = S.newSpace;
const STATUS_BUFO = { working: "bufo/bufo-typing.gif", blocked: "bufo/bufo-waiting.png", done: "bufo/bufo-done-check.gif" };
const DIALOG_BUFO = "bufo/bufo-folder.png";
const MENUS = new Set(["group", "space", "add"]);
const MENU_HEIGHT = { group: 210, add: 120 };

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

// Where a space is now: its first terminal's live folder, else where it was made.
// `ps`: panes(), read once by the caller (each read copies every pane).
function place(s, ps) {
  const tabs = new Set((s.tabs ?? []).map((c) => c.id));
  return ps.find((p) => tabs.has(p.tab) && p.cwd)?.cwd || s.folder;
}
const rowHeight = ({ tree }) => z(tree ? 28 : 30);
const RAIL_CELL = 32;
// A space's name and its git tail never shrink below this, so a short one ("api")
// stays readable instead of turning into an ellipsis next to a long branch.
const SIDE_MIN = 48;
const railCell = (el) => h_flex().flex_none().justify_center().child(el);
const where = (s, ps) => JSON.stringify([s.machine ?? null, place(s, ps)]);
const base = (path) => path.replace(/\/+$/, "").split("/").pop();
// A repo's name from its git folder: the folder holding .git, a bare repo's own
// name, or the folder holding a hidden bare repo (<project>/.bare).
const repoName = (common) => {
  if (common.endsWith("/.git")) return base(common.slice(0, -5));
  const own = base(common);
  return own === ".bare" ? base(common.slice(0, -own.length - 1)) : own.replace(/\.git$/, "");
};
// Changes made outside Herdr (an editor's save, a commit in another app): looked
// for this often, in repos the list shows, while the window is in front.
const FALLBACK = 60000;
// Places looked at together (two git runs each). All at once, a few hundred spaces
// run out of the app's open files (256 when started from the Dock on macOS) or
// past a machine core's 16 running execs, and those spaces wait for FALLBACK.
const AT_ONCE = 6;

// Both runs, finished: a place isn't done while one of its runs still holds a slot.
async function both(a, b) {
  const done = await Promise.allSettled([a, b]);
  const failed = done.find((d) => d.status === "rejected");
  if (failed) throw failed.reason;
  return done.map((d) => d.value);
}

// Keep the whole leading emoji in the avatar (same rule in spaces and picker).
// Newer pictographs such as 🖥 may be drawn as emoji without VS16. A trailing
// selector, modifier or joiner can signal that we matched only part of a glyph.
const EMOJI = /^(?:[#*0-9]\uFE0F?\u20E3|\p{Regional_Indicator}{2}|(?:\p{Emoji_Presentation}|(?=[\u{1F000}-\u{1FFFF}])\p{Extended_Pictographic}|\p{Extended_Pictographic}(?=\uFE0F)|\p{Emoji_Modifier_Base}(?=\p{Emoji_Modifier}))\uFE0F?[\p{Emoji_Modifier}\u{E0020}-\u{E007F}]*(?:\u200D\p{Extended_Pictographic}\uFE0F?\p{Emoji_Modifier}?)*)(?![\p{Grapheme_Extend}\p{Emoji_Modifier}\u200D])/u;

// A space speaks up only when something in it needs you.
export function glyph(status) {
  return status === "blocked" || status === "done" ? "●" : "·";
}

export function tone(t, status) {
  return t[status] ?? t.unknown;
}

export default class Spaces extends View {
  init(_props, cx) {
    if (props()?.dialog) {
      this.initDialog(props(), cx);
      return;
    }
    this.git = {}; // where() -> { name, branch, ahead, behind, repo, linked }, null: not a repo
    this.checked = {}; // where() -> when it was last looked at
    this.unsure = new Set(); // where()s git couldn't answer for (a machine away)
    this.pending = new Set(); // where()s to look at next
    this.busy = {}; // pane -> an agent working or a program in front of its shell
    this.ready = {}; // machine -> its layout was readable at the last look
    this.at = {}; // space -> its where() at the last look
    this.watching = new Map(); // local repos' pending folder watches
    // Spaces made while this runs wait (at most a moment) for their git, so a
    // worktree appears under its repo instead of jumping there.
    this.shown = new Set(spaces().map((s) => s.id));
    this.born = {};
    this.pressed = null;
    this.over = null;
    this.scroll = ScrollHandle.new(); // the list's position: the active space is brought into view through it
    this.activeAt = -1; // the active space's place among the list's children (headers and rows), -1 when not drawn
    this.machines = [];
    try {
      this.reconnecting = JSON.parse(localStorage.getItem("machines.reconnecting") ?? "{}");
      if (!this.reconnecting || typeof this.reconnecting !== "object" || Array.isArray(this.reconnecting)) this.reconnecting = {};
      for (const state of Object.values(this.reconnecting)) state.busy = false;
    } catch { this.reconnecting = {}; }
    try { this.folded = new Set(JSON.parse(localStorage.getItem("machines.folded") ?? "[]")); } catch { this.folded = new Set(); }
    this.refreshMachines(cx);
    cx.timer.every(15000, cx => this.refreshMachines(cx));
    // Refresh only when the refs could have changed (see `due`).
    cx.timer.every(250, (cx) => this.checkNew(cx));
    this.overGroup = null;
    this.state = G.empty();
    this.selected = new Set();
    this.anchor = null;
    this.order = [];
    this.tabPanes = new Map();
    this.agentsBySpace = new Map();
    this.prci = {};
    this.since = {};
    this.now = 0;
    this.handle = cx.focus_handle();
    cx.spawn(async (cx) => {
      for (;;) {
        const c = await nextCommand();
        if (c === "set") this.openSet();
        else if (c === "clear_selection") this.clearSelection();
        else if (c === "new_group") this.openNewGroup();
        else if (c === "add_menu") this.openMenu("add");
        else if (c === "menu") {
          const space = focused()?.space;
          const ids = this.selected.size ? [...this.selected] : space ? [space] : [];
          if (ids.length) this.openMenu("space", { spaces: ids });
        }
        else if (c.startsWith("assign:")) {
          const arg = c.slice("assign:".length);
          const cut = arg.indexOf(":");
          if (cut > 0) this.change((st) => G.choose(st, arg.slice(0, cut), arg.slice(cut + 1), null, makeId));
        }
        else if (c.startsWith("delete:")) this.change((st) => G.removeByName(st, c.slice("delete:".length)));
        else if (c.startsWith("move:")) {
          const arg = c.slice("move:".length);
          const cut = arg.lastIndexOf(":");
          this.change((st) => G.moveByName(st, arg.slice(0, cut), arg.slice(cut + 1)));
        }
        cx.notify();
      }
    });
  }

  change(fn) {
    const st = groupState();
    const next = fn(st);
    if (next !== st) saveGroups(next);
  }

  clearSelection() {
    this.selected = new Set();
    this.anchor = null;
    const back = this.returnTo;
    this.returnTo = null;
    if (back && panes().some((p) => p.pane === back)) run("pane.focus", { pane: back });
  }

  holdKeyboard(cx) {
    if (!this.selected.size) return this.clearSelection();
    this.returnTo ??= focused()?.pane ?? null;
    cx.timer.after(16, () => this.handle.focus());
  }

  openSet() {
    const space = focused()?.space;
    const ids = this.selected.size ? [...this.selected] : space ? [space] : [];
    if (ids.length) openOverlay({ mod: "groups", kind: "dialog", width: 360, height: 340, props: { dialog: "set", spaces: ids } });
  }

  openNewGroup() {
    openOverlay({ mod: "groups", kind: "dialog", width: 360, height: 190, props: { dialog: "newgroup" } });
  }

  openMenu(dialog, extra) {
    openOverlay({ mod: "groups", kind: "popup", width: 240, height: extra?.height ?? MENU_HEIGHT[dialog] ?? 360, props: { dialog, ...extra } });
  }

  initDialog(p, cx) {
    this.handle = cx.focus_handle();
    this.at = p.dialog === "set" ? -1 : 0;
    if (MENUS.has(p.dialog)) {
      this.handle.focus();
      cx.timer.after(300, () => this.handle.focus());
      return;
    }
    const value = p.dialog === "rename" ? (groupState().groups.find((g) => g.id === p.group)?.name ?? "") : "";
    this.text = value;
    this.input = InputState.new({ value, placeholder: p.dialog === "rename" ? "" : "Group name" });
    if (value) this.input.set_selected_range({ start: 0, end: value.length });
    this.input.on("change", (_e, cx) => {
      this.text = this.input.value();
      const items = G.choices(groupState(), this.text);
      const exact = items.findIndex((it) => it.group && it.group.name.toLowerCase() === this.text.trim().toLowerCase());
      this.at = this.text.trim() ? Math.max(exact, 0) : -1;
      cx.notify();
    });
    this.input.on("submit", () => this.submitDialog());
    this.input.focus();
    cx.timer.after(600, () => this.input.focus());
  }

  submitDialog(picked) {
    const p = props();
    const st = groupState();
    if (p.dialog === "rename") saveGroups(G.rename(st, p.group, this.text));
    if (p.dialog === "newgroup" && this.text.trim() && !G.byName(st, this.text)) saveGroups(G.create(st, makeId(), this.text));
    if (p.dialog === "set") {
      const it = picked ?? G.choices(st, this.text)[this.at];
      saveGroups(p.spaces.reduce((s, id) => (it?.group ? G.assign(s, id, it.group.id) : G.choose(s, id, it?.create ?? this.text, null, makeId)), st));
    }
    closeOverlay(p.overlay);
    if (p.dialog === "set") run("groups.clear_selection");
  }

  dialogKey(e, cx) {
    const p = props();
    const menu = MENUS.has(p.dialog) ? this.menuItems(p, theme()) : null;
    const count = p.dialog === "set" ? G.choices(groupState(), this.text).length : menu ? menu.length : 0;
    if (e.key === "escape") closeOverlay(p.overlay);
    else if (e.key === "down" && count) this.at = (this.at + 1) % count;
    else if (e.key === "up" && count) this.at = this.at <= 0 ? count - 1 : this.at - 1;
    else if (e.key === "enter" && menu) menu[this.at]?.act();
    else return;
    cx.stop_propagation();
    cx.notify();
  }

  menuItems(p, t) {
    const st = groupState();
    const close = () => closeOverlay(p.overlay);
    const icon = (name) => svg(`mods/workspace-chrome/${name}.svg`).size(14).flex_none().text_color(t.muted);
    const text = (glyph) => div().w(14).flex_none().flex().justify_center().text_color(t.muted).child(glyph);
    const dot = (g) => div().size(10).mx(2).flex_none().rounded(5).bg(groupColor(t, g));
    if (p.dialog === "add") return [
      { label: "New space", mark: icon("plus"), act: () => { close(); run("hub.new_space"); } },
      { label: "New group…", mark: image(DIALOG_BUFO).w(16).h(16).flex_none(), act: () => { close(); this.openNewGroup(); } },
    ];
    if (p.dialog === "group") {
      const group = st.groups.find((g) => g.id === p.group);
      return [
        { label: "Rename", mark: icon("square-pen"), act: () => { close(); openOverlay({ mod: "groups", kind: "dialog", width: 360, height: 190, props: { dialog: "rename", group: p.group } }); } },
        { label: "Change color", mark: dot(group), act: () => this.change((s) => G.cycleColor(s, p.group)) },
        { label: "Move up", mark: text("↑"), act: () => this.change((s) => G.move(s, p.group, "up")) },
        { label: "Move down", mark: text("↓"), act: () => this.change((s) => G.move(s, p.group, "down")) },
        { label: "Delete group", mark: icon("x"), act: () => { close(); this.change((s) => G.remove(s, p.group)); } },
      ];
    }
    const ids = p.spaces;
    const many = ids.length > 1;
    const into = (g) => () => { close(); this.change((s) => ids.reduce((acc, id) => G.assign(acc, id, g.id), s)); run("groups.clear_selection"); };
    const single = !many && spaces().find((s) => s.id === ids[0]);
    return [
      ...st.groups.filter((g) => many || G.groupOf(st, ids[0]) !== g.id)
        .map((g) => ({ label: many ? `Move ${ids.length} spaces to ${g.name}` : `Move to ${g.name}`, mark: dot(g), act: into(g) })),
      { label: many ? `Move ${ids.length} spaces to a new group…` : "Move to a new group…", mark: icon("plus"), act: () => { close(); openOverlay({ mod: "groups", kind: "dialog", width: 360, height: 340, props: { dialog: "set", spaces: ids } }); } },
      ...(ids.some((id) => G.groupOf(st, id)) ? [{ label: many ? `Remove ${ids.length} spaces from their group` : "Remove from group", mark: icon("minus"), act: () => { close(); this.change((s) => ids.reduce((acc, id) => G.assign(acc, id, null), s)); run("groups.clear_selection"); } }] : []),
      ...(single ? [
        { label: "Rename", mark: icon("square-pen"), act: () => { close(); run("space.rename", { id: single.id }); } },
        { label: "More…", mark: text("…"), act: () => { close(); openOverlay({ mod: "menu", kind: "popup", width: 200, height: 260, props: { tab: "space", target: { id: single.id } } }); } },
        { label: "Close", mark: icon("x"), act: () => { close(); run("space.close", { id: single.id }); } },
      ] : []),
    ];
  }

  menuTitle(p) {
    if (p.dialog === "add") return "New";
    if (p.dialog === "group") return groupState().groups.find((g) => g.id === p.group)?.name ?? "Group";
    return p.spaces.length > 1 ? `${p.spaces.length} spaces` : (spaces().find((s) => s.id === p.spaces[0])?.name ?? "Space");
  }

  renderDialog(t) {
    const p = props();
    const st = groupState();
    const item = (id, i, on, el) => h_flex().id(id).h(30).px(8).gap(9).flex_none().rounded(7).items_center().text_color(t.foreground)
      .when(on, (s) => s.bg(t.selected)).hover((s) => s.bg(t.hover)).child(el);
    if (MENUS.has(p.dialog)) {
      return v_flex().id("groups-menu").track_focus(this.handle).on_key_down((e, cx) => this.dialogKey(e, cx))
        .w_full().p(5).bg(t.popover).text_size(12.8)
        .child(h_flex().h(28).px(8).gap(6).flex_none().items_center()
          .child(image(DIALOG_BUFO).w(18).h(18).flex_none())
          .child(div().flex_1().min_w(0).truncate().text_size(11.5).text_color(t.dim).child(this.menuTitle(p))))
        .child(v_flex().flex_1().min_h(0).overflow_y_scrollbar()
          .children(this.menuItems(p, t).map((entry, i) => item(`gm-${i}`, i, i === this.at, h_flex().flex_1().min_w(0).gap(9).items_center()
            .child(entry.mark)
            .child(div().flex_1().min_w(0).truncate().when(Boolean(entry.tone), (el) => el.text_color(entry.tone)).child(entry.label))
            .when(Boolean(entry.key), (el) => el.child(div().flex_none().text_size(11).text_color(t.dim).child(entry.key))))
            .on_click((_e, cx) => { entry.act(); cx.notify(); }))));
    }
    const ids = p.spaces ?? [];
    const one = ids.length === 1 && spaces().find((s) => s.id === ids[0]);
    const title = p.dialog === "rename" ? "Rename group" : p.dialog === "newgroup" ? "New group" : ids.length > 1 ? `Group for ${ids.length} spaces` : `Group for ${one?.name ?? "space"}`;
    const field = Input.new(this.input).h(36).px(10).rounded(9).border_1().border_color(t.accent).bg(t.background).text_size(12.8).text_color(t.foreground);
    const shell = v_flex().id("group-dialog").track_focus(this.handle).on_key_down((e, cx) => this.dialogKey(e, cx))
      .size_full().min_h(0).p(18).gap(10).bg(t.popover).text_color(t.foreground)
      .child(h_flex().gap(6).items_center()
        .child(image(DIALOG_BUFO).w(20).h(20).flex_none())
        .child(div().flex_1().truncate().text_size(15).font_semibold().child(title))
        .child(div().text_size(11).text_color(t.dim).child("Esc")))
      .child(field);
    if (p.dialog === "rename") return shell;
    if (p.dialog === "newgroup") return shell.child(div().text_size(11).text_color(t.dim).child(G.byName(st, this.text ?? "") ? "That group exists" : "Enter creates the group"));
    const current = one ? G.groupOf(st, one.id) : null;
    const items = G.choices(st, this.text);
    return shell
      .child(v_flex().flex_1().min_h(0).overflow_y_scrollbar().text_size(12.8)
        .children(items.map((it, i) => item(`gc-${i}`, i, i === this.at, it.group
          ? h_flex().flex_1().min_w(0).gap(9).items_center()
            .child(div().size(8).rounded(4).flex_none().bg(groupColor(t, it.group)))
            .child(div().flex_1().min_w(0).truncate().child(it.group.name))
            .when(it.group.id === current, (el) => el.child(svg("mods/workspace-chrome/check.svg").size(14).flex_none().text_color(t.muted)))
          : h_flex().flex_1().min_w(0).gap(9).items_center()
            .child(svg("mods/workspace-chrome/plus.svg").size(12).flex_none().text_color(t.muted))
            .child(div().flex_1().min_w(0).truncate().child(`Create "${it.create}"`)))
          .on_click(() => this.submitDialog(it)))))
      .child(div().text_size(11).text_color(t.dim).child(current ? "Enter picks · empty Enter removes from its group" : "Enter picks or creates a group"));
  }

  checkNew(cx) {
    const now = Date.now();
    const sp = spaces();
    for (const s of sp) if (!this.shown.has(s.id)) this.born[s.id] ??= now;
    const due = this.due(now, sp, panes());
    if (due.size) this.refreshGit(due, cx);
    if (sp.some((s) => !this.shown.has(s.id)) || this.orderingDue(now)) cx.notify();
  }

  // Places whose git could have changed: new ones (a new space, a cd), where a
  // command or an agent's turn just ended (a checkout, a commit, edits), those on
  // a machine that is back, and repos in view whose fallback is due.
  due(now, sp, ps) {
    // Moved there: what it knew of that place may be old.
    const at = {};
    for (const s of sp) at[s.id] = where(s, ps);
    const keys = new Set(Object.values(at).filter((k) => JSON.parse(k)[1]));
    for (const k of Object.keys(this.git)) if (!keys.has(k)) {
      delete this.git[k];
      delete this.checked[k];
      this.unsure.delete(k);
    }
    const repos = new Set(Object.values(this.git).filter(Boolean).map((g) => g.repo));
    for (const [repo, pending] of this.watching) if (!repos.has(JSON.stringify([null, repo]))) {
      this.watching.delete(repo);
      pending.cancel();
    }
    const due = new Set([...keys].filter((k) => !(k in this.git)));
    for (const [id, k] of Object.entries(at)) if (this.at[id] && this.at[id] !== k && keys.has(k)) due.add(k);
    this.at = at;
    const spaceOf = {};
    for (const s of sp) for (const t of s.tabs ?? []) spaceOf[t.id] = s;
    const busy = {};
    for (const p of ps) {
      if (!p.terminal || !spaceOf[p.tab]) continue;
      busy[p.pane] = p.status === "working" || !(p.program?.shell || p.program?.agent);
      if (this.busy[p.pane] && !busy[p.pane]) this.sameRepo(at[spaceOf[p.tab].id], keys).forEach((k) => due.add(k));
    }
    this.busy = busy;
    for (const m of machines()) {
      const ready = m.layout === "ready";
      if (ready && this.ready[m.name] === false) for (const k of keys) if (JSON.parse(k)[0] === m.name) due.add(k);
      this.ready[m.name] = ready;
    }
    if (window().active) {
      for (const k of keys) {
        const asks = this.git[k] || this.unsure.has(k);
        if (asks && !this.folded.has(JSON.parse(k)[0]) && now - (this.checked[k] ?? 0) > FALLBACK) due.add(k);
      }
    }
    return due;
  }

  // `key` and the other places in its repo (a commit there moves their ahead/behind).
  sameRepo(key, keys) {
    const repo = this.git[key]?.repo;
    return [key, ...(repo ? [...keys].filter((k) => this.git[k]?.repo === repo) : [])];
  }

  refreshMachines(cx) {
    cx.spawn(async cx => {
      try { const r = await hc(["machine", "ls", "--json"]); if (r.code === 0) this.machines = (JSON.parse(r.stdout).machines ?? []).filter((m) => !m.temporary); } catch {}
      cx.notify();
    });
  }

  rebuilt(machine) {
    return machine?.state === "unreachable" && /^a different core answers there \("[^"]+"\)$/.test(machine.why ?? "");
  }

  reconnect(machine, cx) {
    const name = machine.name;
    if (this.reconnecting[name]?.busy) return;
    const state = this.reconnecting[name] ??= { machine, removed: false };
    state.busy = true;
    state.error = null;
    localStorage.setItem("machines.reconnecting", JSON.stringify(this.reconnecting));
    cx.notify();
    cx.spawn(async cx => {
      try {
        const ask = async args => {
          const r = await hc([...args, "--json"]);
          if (r.code !== 0) {
            let error;
            try { error = JSON.parse(r.stdout || r.stderr).error?.message; } catch {}
            throw new Error(error || r.stderr || r.stdout || "Couldn't connect.");
          }
        };
        if (!state.removed) {
          await ask(["machine", "rm", name]);
          state.removed = true;
          localStorage.setItem("machines.reconnecting", JSON.stringify(this.reconnecting));
        }
        const args = ["machine", "add"];
        if (machine.via) args.push("--via", machine.target);
        else args.push(machine.target);
        args.push("--name", name);
        if (machine.session) args.push("--session", machine.session);
        if (machine.temporary) args.push("--temp");
        await ask(args);
        this.folded.delete(name);
        localStorage.setItem("machines.folded", JSON.stringify([...this.folded]));
        delete this.reconnecting[name];
      } catch (e) {
        state.error = String(e.message ?? e);
        state.busy = false;
      }
      localStorage.setItem("machines.reconnecting", JSON.stringify(this.reconnecting));
      this.refreshMachines(cx);
      cx.notify();
    });
  }

  // One look at a time, each place once however often it was asked for meanwhile.
  refreshGit(keys, cx) {
    for (const k of keys) this.pending.add(k);
    if (this.refreshing) return;
    this.refreshing = true;
    cx.spawn(async (cx) => {
      while (this.pending.size) {
        const keys = [...this.pending];
        this.pending.clear();
        let next = 0;
        await Promise.all(Array.from({ length: Math.min(AT_ONCE, keys.length) }, async () => {
          while (next < keys.length) await this.check(keys[next++], cx);
        }));
      }
      this.refreshing = false;
      cx.notify();
    });
  }

  // One place's git: branch, ahead/behind, its repo.
  async check(key, cx) {
    const [on, cwd] = JSON.parse(key);
    this.checked[key] = Date.now();
    this.unsure.delete(key);
    try {
      // Ref-only reads avoid scanning the worktree or waking its index watch.
      // Two reads: a folder name may itself contain a newline.
      const [r, common] = await both(
        exec("git", ["rev-parse", "--path-format=absolute", "--show-toplevel"], { cwd, on }),
        exec("git", ["rev-parse", "--path-format=absolute", "--git-common-dir"], { cwd, on }),
      );
      if (r.code !== 0 || common.code !== 0) {
        // Only git's own "no" is remembered as no repo; anything else is asked again.
        if (!/not a git repository/i.test(r.code !== 0 ? r.stderr : common.stderr)) {
          this.unsure.add(key);
          this.git[key] ??= null;
        } else this.git[key] = null;
        return;
      }
      // The repo's own .git folder names it; a worktree's top differs from it.
      const top = r.stdout.replace(/\n$/, ""), repo = common.stdout.replace(/\n$/, "");
      const [branch, counts] = await both(
        exec("git", ["symbolic-ref", "-q", "HEAD"], { cwd, on }),
        exec("git", ["rev-list", "--left-right", "--count", "HEAD...@{upstream}"], { cwd, on }),
      );
      const name = repoName(repo);
      const [ahead, behind] = counts.code === 0 ? counts.stdout.trim().split(/\s+/).map(Number) : [0, 0];
      const info = { name, branch: branch.code === 0 ? branch.stdout.trim().replace(/^refs\/heads\//, "") : "(detached)", ahead, behind, repo: JSON.stringify([on, repo]), linked: repo !== `${top}/.git` };
      this.git[key] = info;
      if (!on) this.watch(repo, cx);
    } catch {
      // Couldn't ask (the machine is away): keep what it showed, look again later.
      this.git[key] ??= null;
      this.unsure.add(key);
    }
  }

  watch(repo, cx) {
    if (this.watching.has(repo)) return;
    const pending = watchFolder(repo);
    this.watching.set(repo, pending);
    cx.spawn(async (cx) => {
      let current = pending;
      try {
        for (;;) {
          await current;
          if (this.watching.get(repo) !== current) return;
          const mine = JSON.stringify([null, repo]);
          const keys = Object.keys(this.git).filter((k) => this.git[k]?.repo === mine);
          if (!keys.length) break;
          this.refreshGit(keys, cx);
          current = watchFolder(repo);
          this.watching.set(repo, current);
        }
      } catch {}
      if (this.watching.get(repo) === current) this.watching.delete(repo);
    });
  }

  menu(w) {
    this.openMenu("space", { spaces: S.targets(this.selected, w.id) });
  }

  orderingDue(now) {
    return this.ordering && now - this.ordering.at >= 1000
      && this.ordering.machines.every(G.readiness(machines()));
  }

  // Spaces in order, each worktree space moved under its main checkout's.
  ordered() {
    const sp = this.host.spaces, ps = this.host.panes;
    const ready = (w) => this.shown.has(w.id) || where(w, ps) in this.git || Date.now() - (this.born[w.id] ??= Date.now()) > 1500;
    for (const w of sp) if (!this.shown.has(w.id) && ready(w)) this.shown.add(w.id);
    const list = sp.map((w, i) => ({ w, i, g: this.git[where(w, ps)] ?? null }));
    const mains = new Set(list.filter((r) => r.g && !r.g.linked).map((r) => r.g.repo));
    const nested = (r) => r.g?.linked && mains.has(r.g.repo);
    const out = [];
    const placed = new Set(); // repos whose worktrees are listed (under the first of its spaces)
    for (const r of list) {
      if (nested(r)) continue;
      out.push({ ...r, tree: null });
      if (!r.g || r.g.linked || placed.has(r.g.repo)) continue;
      placed.add(r.g.repo);
      const kids = list.filter((k) => nested(k) && k.g.repo === r.g.repo);
      kids.forEach((k, n) => out.push({ ...k, tree: n === kids.length - 1 ? "└─" : "├─" }));
    }
    const arranged = G.arrange(out.map((r) => ({ ...r, id: r.w.id, machine: r.w.machine ?? null })), this.state);
    // Simulate the batch so later indexes include earlier moves. An attempted
    // write can lose a sync conflict: allow the echo to settle before retrying.
    const order = sp.map(w => w.id);
    const target = arranged.map(r => r.id);
    const key = JSON.stringify([order, target, this.host.machines]);
    if (G.sameOrder(order, target)) {
      this.ordering = null;
    } else if (this.ordering?.key !== key || this.orderingDue(Date.now())) {
      const plan = G.movePlan(order, target);
      const machineOf = new Map(arranged.map((r) => [r.id, r.machine]));
      this.ordering = { key, at: Date.now(), machines: [...new Set(plan.map((m) => machineOf.get(m.id)))] };
      for (const m of plan) run("space.move", m);
    }
    return arranged.filter(r => this.shown.has(r.w.id));
  }

  // The rows, under a header per machine once one isn't this computer.
  spaceList(t, collapsed) {
    const rows = this.ordered();
    const draw = (r) => (collapsed ? this.compact(r, t) : this.row(r, t));
    const k = sizer(collapsed);
    // Where the active space's row lands among the children this returns: the list scrolls by its direct
    // children, and machine headers, login notes and loading rows count too.
    this.activeAt = -1;
    let before = 0;
    const remote = S.headerMachines(rows.map(r => r.w), Object.keys(this.reconnecting));
    const loading = m => {
      const layout = this.host.machines.find(k => k.name === m)?.layout;
      return layout === "loading" || (!layout && this.machines.some(k => k.name === m && k.state === "connected"))
        || this.host.spaces.some(s => (s.machine ?? null) === m && !this.shown.has(s.id));
    };
    const loadingRow = m => h_flex().id(`machine-loading-${m ?? "local"}`).h(k(28)).flex_none().px(collapsed ? 0 : k(8)).items_center().when(collapsed, el => el.justify_center()).text_size(k(12)).text_color(t.dim).child(collapsed ? "…" : "Loading…");
    if (!remote.length) {
      if (loading(null) && !rows.length) return [loadingRow(null)];
      const local = this.body(null, rows, draw, t, collapsed);
      this.activeAt = local.findIndex(x => x.active);
      return local.map(x => x.el);
    }
    const machineNames = [null, ...remote];
    return machineNames.flatMap((m) => {
      const mine = rows.filter((r) => (r.w.machine ?? null) === m);
      const repair = this.reconnecting[m];
      const machine = this.machines.find(k => k.name === m) ?? repair?.machine;
      const connected = !m || machine?.state === "connected";
      const rebuilt = this.rebuilt(machine) || !!repair;
      const login = machine?.state === "needs_login" ? `hc machine login ${m}` : null;
      const folded = this.folded.has(m);
      const icon = svg(`mods/workspace-chrome/${m ? "server" : "monitor"}.svg`).size(k(13)).flex_none();
      const badge = div().absolute().right(-3).bottom(-2).size(6).rounded(3).border_1().border_color(t.chrome).bg(connected ? t.ansi2 : t.dim);
      const head = h_flex().id(`machine-${m ?? "local"}`).h(k(26)).flex_none().px(collapsed ? 0 : k(8)).gap(k(7)).items_center().text_size(k(11)).text_color(t.dim)
        .when(collapsed, el => el.mt(4).w(RAIL_CELL).justify_center().rounded(6).tooltip(login ? `${m} needs a login: run ${login}. Click for Copy.` : m ? `${m} · ${connected ? "connected" : (machine?.state ?? "asleep").replace(/_/g, " ")}` : "This computer"))
        .cursor_pointer().hover(s => s.bg(t.hover))
        .on_click((_e, cx) => {
          if (collapsed && login) { run("app.settings", { section: "machines" }); return; }
          folded ? this.folded.delete(m) : this.folded.add(m);
          localStorage.setItem("machines.folded", JSON.stringify([...this.folded]));
          cx.notify();
        })
        .when(machine?.keeps_running_after_logout === false, el => el.child(div().id(`machine-logout-${m}`)
          .flex_none().text_color(t.blocked).tooltip("Agents stop when you disconnect. Click for the fix.")
          .on_click((_e, cx) => { cx.stop_propagation(); openOverlay({ mod: "machine-add", kind: "dialog", width: 560 }); }).child("⚠")))
        .when(!collapsed, el => el.child(icon))
        .when(collapsed, el => el.child(div().relative().flex_none().child(icon).when(Boolean(m), el => el.child(badge))))
        .when(!collapsed, el => el.child(div().flex_1().truncate().child(m ?? "This computer"))
          .when(!connected && !rebuilt && !login, el => el.child(div().flex_none().child((machine?.state ?? "asleep").replace(/_/g, " "))))
          .when(rebuilt, el => el.child(h_flex().flex_none().gap(k(3)).items_center()
            .child(div().max_w(k(140)).truncate().child(repair?.error || "rebuilt ·"))
            .child(div().id(`machine-connect-${m}`).text_color(repair?.error ? t.blocked : t.muted)
              .hover(s => s.text_color(t.foreground))
              .tooltip(repair?.error || "This machine was rebuilt or replaced. Click to connect to the new one.")
              .on_click((_e, cx) => { cx.stop_propagation(); this.reconnect(machine, cx); })
              .child(repair?.busy ? "Connecting…" : "Connect"))))
          .when(connected, el => el.child(div().id(`machine-add-${m ?? "local"}`).flex_none().px(k(4)).rounded(k(4)).hover(s => s.bg(t.hover).text_color(t.foreground))
            .on_click((_e, cx) => { cx.stop_propagation(); run(newSpace(m)); }).child("+")))
          .child(div().size(k(6)).rounded(k(3)).flex_none().bg(connected ? t.ansi2 : t.dim))
          .child(svg(`mods/workspace-chrome/chevron-${folded ? "right" : "down"}.svg`).size(k(11)).flex_none()));
      const empty = h_flex().id(`machine-new-${m ?? "local"}`).h(k(28)).flex_none().px(collapsed ? 0 : k(8)).gap(k(7)).items_center().rounded(k(7))
        .text_size(k(12)).text_color(t.dim).hover(s => s.bg(t.hover).text_color(t.foreground))
        .on_click(() => run(newSpace(m)))
        .when(collapsed, el => el.w(RAIL_CELL).rounded(6).justify_center().tooltip(`New space on ${m ?? "this computer"}`)
          .child(h_flex().size(18).rounded(5).border_1().border_color(t.dim).items_center().justify_center()
            .child(svg("mods/workspace-chrome/plus.svg").size(10))))
        .when(!collapsed, el => el.child(svg("mods/workspace-chrome/plus.svg").size(k(12))).child("New space there"));
      if (!collapsed && rebuilt) { before += 1; return [head]; }
      const cell = collapsed ? railCell : (el) => el;
      const guidance = !collapsed && login ? [v_flex().px(z(8)).pb(z(6)).gap(z(3)).flex_none()
        .child(div().text_size(z(11)).text_color(t.blocked).child("needs a login: run"))
        .child(h_flex().gap(z(5)).items_center()
          .child(div().flex_1().min_w(0).truncate().tooltip(login).text_size(z(11)).text_color(t.muted).child(login))
          .child(div().id(`machine-login-copy-${m}`).flex_none().px(z(5)).py(z(2)).rounded(z(4))
            .text_size(z(11)).text_color(t.foreground).bg(t.raised).cursor_pointer().hover(s => s.bg(t.hover))
            .on_click((_e, cx) => { cx.stop_propagation(); cx.write_to_clipboard(login); this.copiedLogin = login; cx.notify(); })
            .child(this.copiedLogin === login ? "Copied" : "Copy")))] : [];
      const lead = [cell(head), ...guidance, ...(folded || mine.length ? [] : [loading(m) ? loadingRow(m) : cell(empty)])];
      const content = folded ? [] : this.body(m, mine, draw, t, collapsed);
      const first = content.findIndex(x => x.active);
      if (first >= 0) this.activeAt = before + lead.length + first;
      before += lead.length + content.length;
      return [...lead, ...content.map(x => x.el)];
    });
  }

  body(m, mine, draw, t, rail) {
    const out = [];
    const put = (r) => {
      this.order.push(r.w.id);
      const tabs = !rail && (r.w.tabs?.length ?? 0) > 1;
      const prs = S.distinctPrs((this.agentsBySpace.get(r.w.id) ?? []).map((a) => a.address), this.prci);
      const place = S.pillPlace(prs.length, tabs);
      out.push({ el: draw({ ...r, pr: place === "space" ? prs[0] : null }), active: r.w.active });
      if (rail) return;
      if (tabs) for (const tab of r.w.tabs) out.push({ el: this.tabRow(r, tab, t, place === "tabs") });
    };
    for (const g of this.state.groups) {
      const members = mine.filter((r) => r.group === g.id);
      if (!members.length && (m !== null || rail)) continue;
      const repo = S.sharedRepo(members.map((r) => r.g?.name ?? null));
      const branch = S.sharedBranch(members.map((r) => r.g?.branch ?? null));
      const start = out.length;
      if (!rail) out.push({ el: this.groupHeader(g, members, repo, branch, t) });
      if (rail || !g.collapsed) members.forEach((r) => put({ ...r, sharedRepo: repo, sharedBranch: branch }));
      if (!rail) this.wrapLanes(out, start, groupColor(t, g));
    }
    mine.filter((r) => !r.group).forEach(put);
    return out;
  }

  lane(el, color, { first, last }) {
    return div().relative().flex_none().w_full().min_w(0).bg(color + "12").overflow_hidden()
      .when(first, (e) => e.mt(z(6)).rounded_t(z(9)))
      .when(last, (e) => e.mb(z(2)).rounded_b(z(9)))
      .child(div().absolute().left(0).top(0).bottom(0).w(z(3)).bg(color))
      .child(v_flex().w_full().min_w(0).pl(z(3)).child(el));
  }

  wrapLanes(out, start, color) {
    S.lanes(out.length - start).forEach((shape, i) => {
      const entry = out[start + i];
      out[start + i] = { ...entry, el: this.lane(entry.el, color, shape) };
    });
  }

  stateMark(t, status, list, id, withChip = true) {
    const bufo = STATUS_BUFO[status];
    const side = z(16);
    if (!bufo) return div().w(side).h(side).flex_none();
    const lead = S.urgentAgent(list);
    const since = lead && this.since[lead.address];
    const tip = S.stateTip(status, since, this.now);
    const mark = div().id(id).w(side).h(side).flex_none().flex().items_center().justify_center().tooltip(tip)
      .when(status === "blocked", (el) => el.rounded(z(4)).bg(t.blocked + "26"))
      .child(image(bufo).w(side).h(side).flex_none());
    if (status !== "blocked" || !withChip) return mark;
    return h_flex().flex_none().gap(z(5)).items_center().child(N.waitChip(t, `${id}-wait`, since, this.now, tip)).child(mark);
  }

  tabRow({ w, group }, tab, t, withPill) {
    const shown = w.active && tab.active;
    const list = (this.agentsBySpace.get(w.id) ?? []).filter((a) => a.tab === tab.id);
    const pr = withPill ? S.distinctPrs(list.map((a) => a.address), this.prci)[0] : null;
    return h_flex()
      .id(`tab-${tab.id}`)
      .h(z(24))
      .flex_none()
      .pl(z(34))
      .pr(z(8))
      .gap(z(6))
      .items_center()
      .rounded(z(7))
      .text_size(z(12))
      .text_color(t[S.nameTone(tab.status, shown)])
      .when(tab.settled, (el) => el.opacity(0.6))
      .when(shown, (el) => el.bg(t.hover))
      .when(S.isBlocked(tab.status), (el) => N.needsLook(el, t, tab.status, shown).font_semibold())
      .hover((s) => s.bg(t.hover).text_color(t.foreground))
      .on_click(() => {
        run("space.select", { id: w.id });
        run("tab.select", { id: tab.id });
      })
      .child(div().w(z(2)).h(z(12)).flex_none().rounded(z(1)).bg(shown ? t.accent : t.border))
      .child(div().flex_1().min_w(z(SIDE_MIN)).truncate().child(S.tabLabel(tab, this.tabPanes.get(tab.id) ?? [])))
      .when(Boolean(pr), (el) => el.child(prPill(t, `tab-${tab.id}`, pr, SCALE)))
      .child(this.stateMark(t, tab.status, list, `tab-state-${tab.id}`));
  }

  groupHeader(g, members, repo, branch, t) {
    const states = members.map((r) => r.w.status);
    const status = G.urgent(states);
    const needs = S.blockedSpaces(states);
    const marked = members.flatMap((r) => this.agentsBySpace.get(r.w.id) ?? []);
    const target = this.pressed !== null && this.overGroup === g.id;
    const color = groupColor(t, g);
    return h_flex()
      .id(`group-${g.id}`)
      .h(z(34))
      .flex_none()
      .px(z(8))
      .gap(z(7))
      .items_center()
      .rounded(z(7))
      .text_size(z(11.5))
      .text_color(t.dim)
      .cursor_pointer()
      .when(target, (el) => el.bg(t.selected))
      .when(!target, (el) => el.hover((s) => s.bg(t.hover)))
      .on_mouse_move((_e, cx) => {
        if (this.pressed === null || this.overGroup === g.id) return;
        this.overGroup = g.id;
        this.over = null;
        cx.notify();
      })
      .on_mouse_up("left", (_e, cx) => {
        const from = this.pressed;
        this.pressed = null;
        this.over = null;
        this.overGroup = null;
        if (from !== null) {
          this.change((st) => S.targets(this.selected, from).reduce((acc, id) => (G.groupOf(acc, id) === g.id ? acc : G.assign(acc, id, g.id)), st));
          if (this.selected.size) this.clearSelection();
        }
        cx.notify();
      })
      .on_click(() => saveGroups(G.toggle(groupState(), g.id)))
      .on_mouse_down("right", () => this.openMenu("group", { group: g.id }))
      .child(svg(`mods/workspace-chrome/chevron-${g.collapsed ? "right" : "down"}.svg`).size(z(11)).flex_none())
      .child(h_flex().h(z(22)).px(z(9)).flex_initial().min_w(0).items_center().rounded(z(7)).bg(color)
        .when(target, (el) => el.border_1().border_color(t.accent))
        .child(div().min_w(0).truncate().text_size(z(12)).font_semibold().text_color(S.inkFor(color, [t.background, t.foreground])).child(g.name)))
      .child(div().flex_none().child(String(members.length)))
      .when(Boolean(repo || branch), (el) => el.child(div().flex_initial().min_w(0).truncate().text_size(z(11)).text_color(t.dim).child([repo, branch].filter(Boolean).map((x) => `· ${x}`).join(" "))))
      .child(div().flex_1())
      .when(needs > 0, (el) => el.child(N.chip(t, `group-needs-${g.id}`, String(needs), `${needs} need${needs === 1 ? "s" : ""} you`)))
      .child(this.stateMark(t, status, marked.filter((a) => a.status === status), `group-state-${g.id}`, false));
  }

  // Only what's unusual, after the name: "herdr \u00b7 spike \u21912 \u21931". The repo or
  // branch goes when the name already says it (a worktree is named after its branch),
  // and master/main go: nearly every space is on one. When the row is full, it
  // and the name both start from their text's width and give way in proportion.
  gitTail(g, tree, name, t, { shared, sharedBranch, bare }) {
    const raw = g.branch ?? "detached";
    const fullName = name.toLowerCase();
    const emoji = EMOJI.exec(name)?.[0];
    const label = emoji ? name.slice(emoji.length).trim().toLowerCase() : fullName;
    const same = (a) => {
      const text = a.toLowerCase();
      return text === fullName || text === label;
    };
    const branch = same(raw) || raw === "master" || raw === "main" || raw === sharedBranch ? "" : raw;
    const repo = tree || same(g.name) || g.name === shared ? "" : g.name;
    const where = bare ? "" : [repo, branch].filter(Boolean).join(" \u00b7 ");
    return h_flex()
      .flex_auto()
      .min_w(where ? z(SIDE_MIN) : 0)
      .gap(z(5))
      .justify_end()
      .items_center()
      .text_size(z(11.5))
      .text_color(t.dim)
      .when(Boolean(where), (el) => el.child(div().min_w(0).truncate().child(where)))
      .when(g.ahead > 0, (el) => el.child(div().flex_none().text_color(t.ansi2).child(`\u2191${g.ahead}`)))
      .when(!bare && g.behind > 0, (el) => el.child(div().flex_none().text_color(t.dim).child(`\u2193${g.behind}`)));
  }

  avatarEl(w, list, t) {
    const pick = S.avatar(EMOJI.exec(w.name)?.[0], S.urgentAgent(list));
    const side = z(16);
    if (pick.emoji) return div().w(side).h(side).flex_none().flex().items_center().justify_center().text_size(z(13)).child(pick.emoji);
    const fade = (el) => el.when(S.nameTone(w.status, w.active) === "muted", (e) => e.opacity(0.45));
    if (pick.program) return fade(pick.program.tint ? svg(pick.program.icon).size(side).flex_none().text_color(t.foreground) : image(pick.program.icon).w(side).h(side).flex_none());
    return fade(svg("mods/workspace-chrome/terminal.svg").size(side).flex_none().text_color(t.dim));
  }

  row({ w, i, g, tree, group, sharedRepo, sharedBranch, pr }, t) {
    const on = w.active;
    const fromIndex = this.pressed === null ? -1 : this.host.spaces.findIndex(s => s.id === this.pressed);
    const list = this.agentsBySpace.get(w.id) ?? [];
    const member = group && this.state.groups.find((x) => x.id === group);
    const shown = S.shortName(w.name, member?.name);
    const picked = this.selected.has(w.id);
    return v_flex()
      .relative()
      .id(`space-${w.id}`)
      .px(z(8))
      .h(rowHeight({ tree }))
      .flex_none()
      .justify_center()
      .rounded(z(8))
      .text_size(z(13))
      .when(on, (el) => el.bg(t.selected))
      .when(S.isBlocked(w.status), (el) => N.needsLook(el, t, w.status, on))
      .when(!on, (el) => el.hover((s) => s.bg(t.hover)))
      .when(picked, (el) => el.bg(t.selection))
      .when(this.pressed === w.id && this.over !== w.id, (el) => el.opacity(0.5))
      .when(this.pressed !== null && this.over === w.id && this.pressed !== w.id, (el) => el.child(
        div().absolute().left(0).right(0).h(z(2)).bg(t.accent)
          .when(fromIndex < i, line => line.bottom(0))
          .when(fromIndex > i, line => line.top(0)),
      ))
      .on_mouse_down("left", () => {
        this.pressed = w.id;
        this.over = w.id;
      })
      .on_mouse_move((_e, cx) => {
        const source = spaces().find(s => s.id === this.pressed);
        const over = source && (source.machine ?? null) === (w.machine ?? null) ? w.id : null;
        if (this.pressed !== null && (this.over !== over || this.overGroup !== null)) {
          this.over = over;
          this.overGroup = null;
          cx.notify();
        }
      })
      .on_mouse_up("left", (e, cx) => {
        const from = this.pressed;
        const over = this.over;
        this.pressed = null;
        this.over = null;
        this.overGroup = null;
        if (from !== null && over === w.id && from !== w.id) {
          const st = groupState();
          if (G.groupOf(st, from) !== (group ?? null)) saveGroups(G.assign(st, from, group ?? null));
          const index = spaces().findIndex(s => s.id === w.id);
          if (index !== -1) run("space.move", { id: from, index: index + 1 });
        } else if (from === w.id) this.clickSpace(w, e.modifiers ?? {}, cx);
        cx.notify();
      })
      .on_mouse_down("right", () => this.menu(w))
      .child(
        h_flex()
          .gap(z(9))
          .items_center()
          .when(this.jump, (el) => el.child(this.jumpDigit(i, t)))
          .when(Boolean(tree), el => el.pl(z(22)).child(svg("mods/workspace-chrome/branch.svg").size(z(13)).flex_none().text_color(t.dim)))
          .when(!tree, el => el.child(this.avatarEl(w, list, t)))
          .child(div().id(`space-name-${w.id}`).flex_initial().min_w(z(SIDE_MIN)).truncate().text_color(t[S.nameTone(w.status, on)])
            .when(S.isBlocked(w.status), (el) => el.font_semibold())
            .when(shown !== w.name, (el) => el.tooltip(w.name)).child(shown))
          .child(g ? this.gitTail(g, tree, w.name, t, { shared: sharedRepo, sharedBranch, bare: Boolean(pr) }) : div().flex_1())
          .when(Boolean(pr), (el) => el.child(prPill(t, `space-${w.id}`, pr, SCALE)))
          .child(this.stateMark(t, w.status, list, `space-state-${w.id}`)),
      );
  }

  jumpDigit(i, t) {
    return div().w(z(8)).flex_none().text_size(z(11)).font_semibold().text_color(t.accent).child(i < 9 ? String(i + 1) : "");
  }

  clickSpace(w, mods, cx) {
    if (mods.shift) {
      const anchor = this.anchor ?? spaces().find((s) => s.active)?.id;
      this.selected = new Set(S.selectRange(this.order, anchor, w.id));
      this.anchor ??= anchor;
      this.holdKeyboard(cx);
    } else if (mods.platform) {
      this.selected = S.toggleIn(this.selected, w.id);
      this.anchor = w.id;
      this.holdKeyboard(cx);
    } else {
      this.clearSelection();
      run("space.select", { id: w.id });
    }
  }

  compact({ w, i, group }, t) {
    const g = group && this.state.groups.find((x) => x.id === group);
    return railCell(h_flex()
      .id(`space-${w.id}`)
      .relative()
      .w(RAIL_CELL)
      .h(26)
      .rounded(6)
      .justify_center()
      .items_center()
      .when(w.active, (el) => el.bg(t.selected))
      .when(!w.active, (el) => el.hover((s) => s.bg(t.hover)))
      .on_click(() => run("space.select", { id: w.id }))
      .when(Boolean(g), (el) => el.tooltip(g.name).child(div().absolute().left(2).top(7).bottom(7).w(2).rounded(1).bg(groupColor(t, g))))
      .child(div().text_color(w.active ? t.foreground : t.muted).child(String(i + 1)))
      .child(div().absolute().right(5).text_color(tone(t, w.status)).child(glyph(w.status))));
  }

  syncGroups(sp) {
    const stored = groupState();
    const pruned = G.prune(stored, sp.map((s) => s.id), G.readiness(this.host.machines));
    if (pruned !== stored) saveGroups(pruned);
    return pruned;
  }

  render() {
    const t = theme();
    if (props()?.dialog) return this.renderDialog(t);
    const collapsed = narrow();
    const palette = ["ansi6", "ansi3", "ansi4", "ansi5", "ansi2", "ansi1"];
    const host = {
      spaces: spaces(), panes: panes(), agents: agents(), machines: machines(),
      colors: shared("space.colors") ?? {}, prci: S.readRecord(shared("prci")), since: S.readRecord(shared("agents.since")),
    };
    this.host = host;
    this.jump = shared("whichkey.on") === true;
    const sp = host.spaces;
    const ids = new Set(sp.map(p => p.id));
    const kept = Object.fromEntries(Object.entries(host.colors).filter(([id]) => ids.has(id)));
    let changed = Object.keys(kept).length !== Object.keys(host.colors).length;
    for (const p of sp) {
      if (kept[p.id] || p.name === "~") continue;
      const uses = c => Object.values(kept).filter(v => v === c).length;
      kept[p.id] = palette.reduce((best, c) => uses(c) < uses(best) ? c : best);
      changed = true;
    }
    if (changed) setShared("space.colors", kept);
    this.state = this.syncGroups(sp);
    this.selected = S.keepExisting(this.selected, sp.map((s) => s.id));
    this.tabPanes = new Map();
    for (const p of host.panes) this.tabPanes.set(p.tab, [...(this.tabPanes.get(p.tab) ?? []), p]);
    this.order = [];
    this.agentsBySpace = new Map();
    for (const a of host.agents) this.agentsBySpace.set(a.space, [...(this.agentsBySpace.get(a.space) ?? []), a]);
    this.prci = host.prci;
    this.since = host.since;
    this.now = Date.now();
    const list = this.spaceList(t, collapsed);
    // Bring the active space into view when it, or its place in the list, changes; a row already in view stays put.
    const active = sp.find(p => p.active)?.id;
    if (active !== this.revealed || this.activeAt !== this.revealedAt) {
      this.revealed = active;
      this.revealedAt = this.activeAt;
      if (this.activeAt >= 0) this.scroll.scroll_to_item(this.activeAt);
    }
    const k = sizer(collapsed);
    return v_flex().id("groups-root").size_full().min_h(0).bg(t.chrome).text_size(k(13))
      .when(this.selected.size > 0, (el) => el.track_focus(this.handle))
      .on_key_down((e, cx) => {
        if (e.key !== "escape" || !this.selected.size) return;
        this.clearSelection();
        cx.stop_propagation();
        cx.notify();
      })
      .child(h_flex().h(k(31)).pl(k(16)).pr(k(10)).items_center().justify_between().text_size(k(11.5)).text_color(t.dim)
        .when(collapsed, el => el.pl(0).pr(0).justify_center())
        .when(!collapsed, el => el.child(this.selected.size ? `Spaces · ${this.selected.size} selected` : "Spaces"))
        .child(div().id("space-new").size(k(26)).flex_none().flex().items_center().justify_center().rounded(k(6)).hover(s => s.bg(t.hover).text_color(t.foreground))
          .tooltip("New space or group")
          .on_click(() => this.openMenu("add")).child(svg("mods/workspace-chrome/plus.svg").size(k(14)))))
      .child(v_flex().flex_1().min_h(0).px(collapsed ? 0 : k(8)).pb(k(14)).overflow_y_scrollbar().mode("always").track_scroll(this.scroll)
        // A block above (another mod's) growing, or the window resizing, shrinks this list and can push the active space out.
        .on_size_change((_size, cx) => { if (this.activeAt >= 0) { this.scroll.scroll_to_item(this.activeAt); cx.notify(); } })
        .on_mouse_up("left", (_e, cx) => { this.pressed = null; cx.notify(); })
        .children(list));
  }
}
