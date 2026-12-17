import { View, div, image, svg } from "gpui-kit";
import { v_flex, h_flex, TextareaState, Textarea, ScrollHandle } from "gpui-base";
import {
  agents, focused, terminalRows, run, notify, openOverlay, closeOverlay, props, theme, settings, shared, setShared,
  nextCommand, keys, readTextFile, appHome,
} from "herdr";
import {
  REVIEW_KEY, PENDING_KEY, COLLAPSED_KEY, CARD_KEY, CARD_ACTIONS, isPoint, isAgent, selectionKey, selectedText, clean,
  itemsFor, makeItem, addItem, setNote, removeItem, removeItems, orderItems, compose, clampCursor, parseKeys, actionFor,
  keyLabel, bindingFor, keyFor, above, parseCommand, SCREEN_ROWS, rowLines, countPlaceholders, shouldExpand, resumeCommand,
} from "./lib.js";
import { BUFO } from "./bufo.js";

const MOD = "annotate";
const SETTLE_MS = 250;
const RESTORE_MS = 400;
const EXPAND_POLL_MS = 100;
const EXPAND_WAIT_MS = 700;
const KEY_GUARD_MS = 150;
const GAP = 6;
const PILL = { width: 212, height: 30 };
const NOTE = { width: 380, height: 210 };
const CARD = { width: 320, top: 56, right: 16 };
const ICONS = { info: BUFO.offer, warning: BUFO.error, error: BUFO.error };

const store = () => shared(REVIEW_KEY);
const save = (next) => setShared(REVIEW_KEY, next);
const shownTerminal = () => {
  const f = focused();
  return f?.shown ?? f?.terminal ?? null;
};
const zoom = () => Number(settings().zoom) || 1;
const mono = () => settings().font_family ?? "JetBrains Mono";
const appKey = (action) => keyLabel(bindingFor(keys(), action, shared("layout")));
const isCtrlEnter = (e) => e.key === "enter" && (e.modifiers?.control || e.modifiers?.platform);
const newItem = (quote, note) => makeItem(quote, note, Date.now(), Math.random().toString(36).slice(2, 6));
const frog = (file, n) => image(file).w(n).h(n).flex_none();
const say = (title, level = "info") => notify({ title, level, timeout: 2500, icon: ICONS[level] });
const stop = (el) => el.on_mouse_down("left", (_e, cx) => cx.stop_propagation());
const confirm = (title, icon) => notify({ title, icon, timeout: 1200 });
const annotate = (terminal, quote, note) => {
  save(addItem(store(), terminal, newItem(quote, note)));
  confirm("Annotation added", BUFO.item);
};
function placeholders(terminal) {
  const head = terminalRows(terminal, 0, 1);
  if (!head) return null;
  const count = Math.min(SCREEN_ROWS, head.total);
  const rows = terminalRows(terminal, head.total - count, count)?.rows;
  return countPlaceholders(rows ? rowLines(rows) : null);
}

async function pasteExpanded(cx, terminal, before) {
  for (let waited = 0; waited < EXPAND_WAIT_MS; waited += EXPAND_POLL_MS) {
    await cx.sleep(EXPAND_POLL_MS);
    if (!shouldExpand(before, placeholders(terminal))) continue;
    run("pane.focus", { terminal });
    run("terminal.paste", {});
    await cx.sleep(RESTORE_MS);
    return;
  }
}

const tell = (action) => setShared(CARD_KEY, { action, n: (shared(CARD_KEY)?.n ?? 0) + 1 });

function noteState(value, onSubmit) {
  const state = TextareaState.new({ placeholder: "Note (optional)", value, rows: 3 });
  const track = { before: value, now: value, changedAt: 0 };
  state.on("change", () => {
    track.before = track.now;
    track.now = state.value();
    track.changedAt = Date.now();
  });
  state.on("submit", (event) => {
    const inserted = Date.now() - track.changedAt < 100 && track.now.length > track.before.length
      && track.now.split("\n").length === track.before.split("\n").length + 1;
    if (event?.shift) {
      if (!inserted) state.replace("\n");
      return;
    }
    onSubmit(inserted ? track.before : state.value(), Boolean(event?.secondary));
  });
  state.focus();
  return state;
}

function quoteBlock(t, text, lines) {
  return div().flex_1().min_w(0).border_l_2().border_color(t.accent).bg(t.raised).rounded_r(3).py(2).pl(6).pr(6)
    .font_family(mono()).text_size(11).line_height("15px").text_color(t.muted)
    .child(div().max_h(15 * lines).overflow_hidden().child(text));
}

const hint = (color, key) => div().flex_none().text_size(10).text_color(color).child(key);

const link = (t, id, text, key, onClick) => h_flex().id(id).flex_none().gap(4).px(6).h(22).items_center().rounded(4)
  .text_color(t.muted).cursor_pointer().hover((s) => s.bg(t.hover).text_color(t.foreground)).map(stop).on_click(onClick)
  .child(text).when(Boolean(key), (el) => el.child(hint(t.dim, key)));

function button(t, id, text, key, primary, onClick, bufo = BUFO.paste) {
  return h_flex().id(id).flex_none().gap(6).px(8).h(22).items_center().rounded(4).font_medium()
    .bg(primary ? t.solid : t.raised).text_color(primary ? t.solid_foreground : t.foreground)
    .when(!primary, (el) => el.border_1().border_color(t.border))
    .cursor_pointer().hover((s) => s.opacity(0.85)).map(stop).on_click(onClick)
    .when(primary, (el) => el.child(frog(bufo, 16)))
    .child(text)
    .when(Boolean(key), (el) => el.child(hint(primary ? t.solid_foreground : t.dim, key).opacity(0.65)));
}

const panel = (t) => (el) => el.rounded(8).border_1().border_color(t.border).bg(t.popover);

function agentLabel(terminal) {
  const a = agents().find((x) => x.address === terminal);
  return a ? (a.pane_name || a.title || a.program?.name || terminal) : terminal;
}

export default class Annotate extends View {
  init(_props, cx) {
    this.role = props()?.role ?? "watch";
    if (this.role === "note") return this.initNote(cx);
    if (this.role === "card") return this.initCard(cx);
    if (this.role !== "watch") return;
    this.card = null;
    this.popup = null;
    this.seen = null;
    this.done = {};
    this.held = false;
    this.pointer = null;
    this.view = null;
    cx.spawn(async (cx) => {
      for (;;) this.perform(await nextCommand(), cx);
    });
  }

  initNote(cx) {
    this.saved = false;
    this.pasted = false;
    this.from = props()?.from ?? null;
    this.handle = cx.focus_handle();
    this.input = noteState("", (value, paste) => this.saveNote(value, paste));
  }

  initCard(cx) {
    this.editing = null;
    this.edit = null;
    this.editClosedAt = 0;
    this.cursor = 0;
    this.entries = [];
    this.keymap = new Map();
    this.told = shared(CARD_KEY)?.n ?? 0;
    this.handle = cx.focus_handle();
    this.scroll = ScrollHandle.new();
    cx.spawn(async (cx) => {
      const text = await readTextFile(`${appHome()}/mods/${MOD}/keys.json`).catch(() => null);
      try { this.entries = JSON.parse(text ?? "[]"); } catch { this.entries = []; }
      this.keymap = parseKeys(this.entries);
      cx.notify();
    });
  }

  saveNote(value, paste) {
    if (this.saved) return;
    this.saved = true;
    this.pasted = paste;
    const p = props();
    closeOverlay(p.overlay);
    annotate(p.terminal, p.text, value);
    if (paste) run(`${MOD}.paste:${p.terminal}`);
  }

  async close() {
    if (this.role !== "note") return;
    const command = resumeCommand(this.from, this.pasted);
    if (command) run(command);
  }

  perform(command, cx) {
    const { name, arg } = parseCommand(command);
    if (name === "add") return this.add(arg);
    if (name === "toggle") return this.toggle();
    if (name === "cancel") return this.closePopup();
    if (name === "focus" && shared(COLLAPSED_KEY)) setShared(COLLAPSED_KEY, false);
    if (CARD_ACTIONS.has(name)) return tell(name);
    const terminal = arg ?? shownTerminal();
    if (!terminal) return say("No terminal focused", "warning");
    if (name === "paste" || name === "send") return this.paste(cx, terminal, name === "send");
    if (name === "clear") return save(removeItems(store(), terminal, itemsFor(store(), terminal).map((i) => i.id)));
    say(`Unknown annotate command: ${command}`, "error");
  }

  toggle() {
    const collapse = !shared(COLLAPSED_KEY);
    setShared(COLLAPSED_KEY, collapse);
    if (!collapse) return tell("focus");
    if (this.card) run("pane.focus", { terminal: this.card.terminal });
  }

  add(note) {
    const target = this.target();
    if (!target) return say("Select text to annotate");
    if (note === null) return this.openNote(target.terminal, target.text, target.pointer, target.from);
    annotate(target.terminal, target.text, note);
  }

  target() {
    const pending = shared(PENDING_KEY);
    if (pending) setShared(PENDING_KEY, null);
    if (pending?.terminal && String(pending.text ?? "").trim()) {
      return { terminal: pending.terminal, text: clean(pending.text), pointer: pending.pointer ?? null, from: pending.from ?? null };
    }
    const f = focused();
    const terminal = f?.shown ?? f?.terminal;
    if (!terminal || !f.selection || isPoint(f.selection)) return null;
    const text = clean(selectedText((from, count) => terminalRows(terminal, from, count), f.selection) ?? "");
    return text ? { terminal, text, pointer: null, from: null } : null;
  }

  closePopup() {
    if (this.popup) closeOverlay(this.popup);
    this.popup = null;
  }

  openNote(terminal, text, pointer, from) {
    this.closePopup();
    const size = { width: NOTE.width * zoom(), height: NOTE.height * zoom() };
    const at = pointer ? above(pointer, size, GAP)
      : this.view ? { x: Math.max(0, (this.view.width - size.width) / 2), y: Math.max(0, this.view.height / 3 - size.height / 2) } : "pointer";
    this.popup = openOverlay({ mod: MOD, kind: "popup", frame: "none", ...NOTE, at, props: { role: "note", terminal, text, from } });
  }

  paste(cx, terminal, enter) {
    const items = itemsFor(store(), terminal);
    const text = compose(orderItems(items));
    if (!text) return say("No annotations to paste");
    const saved = cx.read_from_clipboard();
    const before = placeholders(terminal);
    cx.write_to_clipboard(text);
    run("pane.focus", { terminal });
    run("terminal.paste", {});
    save(removeItems(store(), terminal, items.map((i) => i.id)));
    cx.spawn(async (cx) => {
      await pasteExpanded(cx, terminal, before);
      if (enter) run("terminal.send_key", { keys: "enter", terminal });
      if (saved !== undefined) cx.write_to_clipboard(saved);
      confirm(enter ? "Sent" : "Pasted to prompt", BUFO.sent);
    });
  }

  watch(cx) {
    const f = focused();
    const terminal = f?.shown ?? f?.terminal;
    const selection = f?.selection;
    if (!terminal || !selection) {
      this.seen = null;
      if (terminal) delete this.done[terminal];
      return;
    }
    if (isPoint(selection)) return;
    const key = selectionKey(terminal, selection);
    if (key === this.seen?.key) return;
    this.seen = { key, terminal, selection, dragged: this.held };
    cx.timer.after(SETTLE_MS, () => this.settle(key));
  }

  settle(key) {
    const s = this.seen;
    if (!s || !s.dragged || s.key !== key || this.done[s.terminal] === key || this.held) return;
    this.done[s.terminal] = key;
    if (!isAgent(agents(), s.terminal)) return;
    const text = clean(selectedText((from, count) => terminalRows(s.terminal, from, count), s.selection) ?? "");
    if (!text) return;
    this.closePopup();
    const size = { width: PILL.width * zoom(), height: PILL.height * zoom() };
    this.popup = openOverlay({ mod: MOD, kind: "popup", frame: "none", ...PILL, at: above(this.pointer, size, GAP),
      props: { role: "pill", terminal: s.terminal, text, pointer: this.pointer } });
  }

  syncCard() {
    const terminal = shownTerminal();
    if (!terminal) return;
    if (!itemsFor(store(), terminal).length) {
      if (this.card) closeOverlay(this.card.id);
      this.card = null;
      return;
    }
    if (this.card?.terminal === terminal || !this.view) return;
    const x = Math.max(0, this.view.width - (CARD.width + CARD.right) * zoom());
    const id = openOverlay({ mod: MOD, kind: "window", frame: "none", key: "annotate-card",
      at: { x, y: CARD.top * zoom() }, props: { role: "card", terminal } });
    this.card = { id, terminal };
  }

  pillView(t) {
    const p = props();
    const action = (id, file, text, key, onClick) => h_flex().id(id).flex_1().h_full().items_center().justify_center().gap(6)
      .rounded(5).text_color(t.foreground).cursor_pointer().hover((s) => s.bg(t.hover)).on_click(onClick)
      .child(frog(file, 16)).child(text).when(Boolean(key), (el) => el.child(hint(t.dim, key)));
    return h_flex().id("pill").size_full().p(2).gap(2).text_size(12).map(panel(t))
      .child(action("annotate", BUFO.offer, "Annotate", appKey(`${MOD}.add`), () => {
        closeOverlay(p.overlay);
        setShared(PENDING_KEY, { terminal: p.terminal, text: p.text, pointer: p.pointer });
        run(`${MOD}.add`);
      }))
      .child(action("copy", BUFO.copy, "Copy", appKey("terminal.copy"), () => {
        run("terminal.copy");
        closeOverlay(p.overlay);
        confirm("Copied", BUFO.copy);
      }));
  }

  noteView(t) {
    const p = props();
    return v_flex().id("note").size_full().track_focus(this.handle)
      .on_key_down((e, cx) => {
        if (e.key === "escape") closeOverlay(p.overlay);
        else if (isCtrlEnter(e)) this.saveNote(this.input.value(), true);
        else return;
        cx.stop_propagation();
      })
      .p(10).gap(8).text_size(12).text_color(t.foreground).map(panel(t))
      .child(h_flex().gap(6).items_center().min_w(0)
        .child(frog(BUFO.offer, 18))
        .child(div().flex_none().font_medium().child("Annotate"))
        .child(div().flex_1().min_w(0).truncate().text_color(t.dim).child(agentLabel(p.terminal))))
      .child(h_flex().child(quoteBlock(t, p.text, 2)))
      .child(Textarea.new(this.input).w_full().flex_1().px(8).py(4).rounded(4).border_1().border_color(t.accent)
        .bg(t.background).text_color(t.foreground))
      .child(h_flex().gap(6).items_center()
        .child(link(t, "cancel", "Cancel", "esc", () => closeOverlay(p.overlay)))
        .child(div().flex_1())
        .child(button(t, "save-paste", "Save and paste", "⌃⏎", false, () => this.saveNote(this.input.value(), true)))
        .child(button(t, "save", "Save", "⏎", true, () => this.saveNote(this.input.value(), false), BUFO.offer)));
  }

  items() {
    return orderItems(itemsFor(store(), props().terminal));
  }

  act(action) {
    const terminal = props().terminal;
    const items = this.items();
    const item = items[clampCursor(this.cursor, items.length)];
    if (action === "focus") this.handle.focus();
    else if (action === "down" || action === "up") {
      this.cursor = clampCursor(this.cursor + (action === "down" ? 1 : -1), items.length);
      this.scroll.scroll_to_item(this.cursor);
    } else if (action === "edit") {
      if (item) this.startEdit(item);
    } else if (action === "delete") {
      if (item?.id === this.editing) this.closeEdit();
      if (item) save(removeItem(store(), terminal, item.id));
    } else if (action === "paste" || action === "send") {
      this.closeEdit();
      run(`${MOD}.${action}:${terminal}`);
    } else if (action === "clear") {
      this.closeEdit();
      run(`${MOD}.clear:${terminal}`);
    } else if (action === "help") {
      openOverlay({ mod: "cheatsheet", kind: "dialog", width: 640, height: 0.8, props: { section: MOD } });
    } else if (action === "leave") {
      this.closeEdit();
      run("pane.focus", { terminal });
    }
  }

  onKey(e, cx) {
    if (this.edit) {
      if (e.key !== "escape") return;
      this.closeEdit();
      this.handle.focus();
      cx.stop_propagation();
      cx.notify();
      return;
    }
    if (e.key === "enter" && Date.now() - this.editClosedAt < KEY_GUARD_MS) return cx.stop_propagation();
    const action = actionFor(this.keymap, e);
    if (!action) return;
    cx.stop_propagation();
    this.act(action);
    cx.notify();
  }

  startEdit(item) {
    this.edit?.release();
    this.editing = item.id;
    this.edit = noteState(item.note ?? "", (value) => this.saveEdit(value));
  }

  saveEdit(value) {
    save(setNote(store(), props().terminal, this.editing, value));
    this.closeEdit();
    this.handle.focus();
  }

  closeEdit() {
    if (!this.edit) return;
    this.edit.release();
    this.edit = null;
    this.editing = null;
    this.editClosedAt = Date.now();
  }

  row(t, item, i, active) {
    const terminal = props().terminal;
    const editing = this.editing === item.id;
    const key = (action) => (active ? keyLabel(keyFor(this.entries, action)) : null);
    return v_flex().id(`item-${item.id}`).flex_none().gap(4).px(4).py(3).rounded(4)
      .when(active, (el) => el.bg(t.hover))
      .child(h_flex().gap(4).items_start()
        .child(quoteBlock(t, item.quote ?? "", 2))
        .child(h_flex().flex_none()
          .when(!editing, (el) => el.child(link(t, `edit-${item.id}`, "edit", key("edit"), (_e, cx) => { this.cursor = i; this.startEdit(item); cx.notify(); })))
          .child(link(t, `delete-${item.id}`, "×", key("delete"), (_e, cx) => {
            this.cursor = i;
            this.act("delete");
            cx.notify();
          }))))
      .when(editing, (el) => el.child(Textarea.new(this.edit).w_full().h(48).px(6).py(3).rounded(4).border_1()
        .border_color(t.accent).bg(t.background).text_color(t.foreground).map(stop)))
      .when(!editing && Boolean(item.note), (el) => el.child(h_flex().gap(6).items_start().pl(2)
        .child(frog(BUFO.item, 16)).child(div().flex_1().min_w(0).child(item.note))))
      .when(Boolean(item.anchor), (el) => el.child(div().pl(8).text_size(10).text_color(t.dim).child("from Reader")));
  }

  header(t, terminal, count, collapsed) {
    const focusKey = appKey(`${MOD}.focus`);
    return h_flex().id("header").gap(6).items_center().min_w(0)
      .child(frog(BUFO.card, 18))
      .child(div().flex_1().min_w(0).truncate().font_medium().child(agentLabel(terminal)))
      .child(div().flex_none().px(5).rounded(8).bg(t.raised).text_size(11).text_color(t.muted).child(String(count)))
      .when(Boolean(focusKey) && !this.handle.is_focused(), (el) => el.child(div().flex_none().text_size(11).text_color(t.dim).child(`${focusKey} focus`)))
      .when(collapsed, (el) => el.child(button(t, "paste-mini", "Paste", appKey(`${MOD}.paste`), true, () => run(`${MOD}.paste:${terminal}`))))
      .child(div().id("fold").flex_none().size(20).flex().items_center().justify_center().rounded(4).text_color(t.muted)
        .cursor_pointer().hover((s) => s.bg(t.hover).text_color(t.foreground)).map(stop)
        .tooltip(`${collapsed ? "Expand" : "Collapse"} ${appKey(`${MOD}.toggle`)}`.trim())
        .on_click(() => run(`${MOD}.toggle`))
        .child(svg(`mods/${MOD}/chevron-${collapsed ? "down" : "up"}.svg`).size(12)));
  }

  cardView(t, cx) {
    const terminal = props().terminal;
    const told = shared(CARD_KEY);
    if (told && told.n !== this.told) {
      this.told = told.n;
      cx.timer.after(0, (cx) => {
        this.act(told.action);
        cx.notify();
      });
    }
    const items = this.items();
    const shown = shownTerminal();
    if (!items.length || (shown && shown !== terminal)) {
      closeOverlay(props().overlay);
      return div();
    }
    this.cursor = clampCursor(this.cursor, items.length);
    const focusedCard = this.handle.is_focused() || Boolean(this.edit);
    const collapsed = Boolean(shared(COLLAPSED_KEY));
    const card = v_flex().id("card").w(CARD.width).p(8).gap(8).text_size(12).line_height("16px").text_color(t.foreground)
      .track_focus(this.handle).on_key_down((e, cx) => this.onKey(e, cx))
      .map(panel(t)).focus((el) => el.border_color(t.accent));
    if (collapsed) return card.child(this.header(t, terminal, items.length, true));
    return card
      .child(this.header(t, terminal, items.length, false))
      .child(v_flex().id("items").max_h(320).min_h(0).flex_shrink(1).overflow_y_scroll().track_scroll(this.scroll).gap(2)
        .children(items.map((item, i) => this.row(t, item, i, focusedCard && i === this.cursor))))
      .child(h_flex().gap(6).pt(6).border_t_1().border_color(t.border).items_center()
        .child(link(t, "clear", "Clear", keyLabel(keyFor(this.entries, "clear")), () => this.act("clear")))
        .child(div().flex_1())
        .child(button(t, "send", "Send", appKey(`${MOD}.send`), false, () => this.act("send")))
        .child(button(t, "paste", "Paste to prompt", appKey(`${MOD}.paste`), true, () => this.act("paste"))));
  }

  render(cx) {
    const t = theme();
    if (this.role === "card") return this.cardView(t, cx);
    if (this.role === "note") return this.noteView(t);
    if (this.role === "pill") return this.pillView(t);
    this.view = window.viewport_size();
    this.watch(cx);
    this.syncCard();
    return div().id("watch")
      .on_window_mouse_move((e) => {
        this.held = e.pressed_button === "left";
        this.pointer = e.position;
      })
      .on_window_mouse_up("left", (_e, cx) => {
        this.held = false;
        const key = this.seen?.key;
        if (key) cx.timer.after(SETTLE_MS, () => this.settle(key));
      });
  }
}
