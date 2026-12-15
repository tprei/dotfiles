import { View, div, image } from "gpui-kit";
import { h_flex } from "gpui-base";
import {
  run, exec, focused, terminals, terminalRows, panes, theme, props, closeOverlay, openOverlay,
  nextCommand, readTextFile, appHome, checking, shared, setShared, notify,
} from "herdr";
import { parseKeys, actionFor, countDigit, searchInput } from "./keymap.js";
import {
  makeReader, selectionText, scrollDelta, pageRows, feedCount, countedMove, countedWord, countedSearch, viewDistances, findQuotes, nextMark,
} from "./motion.js";

const REVIEW_KEY = "review.items";

const LABEL = { normal: "COPY", visual: "VISUAL", line: "V-LINE" };
const HINTS = [
  ["h/j/k/l", "move"], ["w/b/e", "word"], ["v", "select"], ["V", "line"], ["y", "copy"],
  ["c", "annotate"], ["/ ?", "search"], ["n/N", "next"], ["q", "quit"], ["⌃/", "keys"],
];
const MOTIONS = new Set([
  "left", "right", "up", "down", "line_start", "line_end", "top", "bottom",
  "half_page_up", "half_page_down", "page_up", "page_down",
]);
const WORDS = {
  word_next: ["w", false], word_back: ["b", false], word_end: ["e", false],
  bigword_next: ["w", true], bigword_back: ["b", true], bigword_end: ["e", true],
};
const SEARCH_STARTS = new Set(["search_forward", "search_backward"]);
const SEARCH_ENDS = new Set(["search_cancel", "search_submit"]);
const CURSOR_WAIT_MS = 1000;
const COPIED = { title: "Copied", icon: "bufo/bufo-photographer.png", timeout: 1200 };

export default class ViCopy extends View {
  init(_props, cx) {
    this.terminal = focused()?.terminal ?? null;
    this.mode = "normal";
    this.anchor = null;
    this.cursor = null;
    this.want = 0;
    this.count = 0;
    this.note = null;
    this.search = null;
    this.query = "";
    this.direction = 1;
    this.missing = null;
    this.keymap = new Map();
    this.queue = [];
    this.wake = null;
    this.waiter = null;
    this.finished = false;
    this.handle = cx.focus_handle();
    this.handle.focus();
    if (checking()) return;
    cx.timer.after(600, () => this.handle.focus());
    if (!this.terminal) {
      this.finished = true;
      closeOverlay(props().overlay);
      return;
    }
    cx.spawn(async (cx) => {
      const text = await readTextFile(`${appHome()}/mods/vicopy/keys.json`);
      this.keymap = parseKeys(JSON.parse(text ?? "[]"));
      await this.start(cx);
      cx.notify();
      while (!this.finished) {
        if (!this.queue.length) await new Promise((resolve) => { this.wake = resolve; });
        await this.perform(this.queue.shift());
        cx.notify();
      }
    });
    cx.spawn(async () => {
      for (;;) this.enqueue(await nextCommand());
    });
  }

  async close() {
    if (!this.finished && this.cursor && this.selection()?.end.row === this.cursor.row) {
      run("terminal.clear_selection", { terminal: this.terminal });
    }
  }

  selection() {
    return terminals().find((t) => t.address === this.terminal)?.selection ?? null;
  }

  scroll() {
    return panes().find((p) => p.terminal === this.terminal)?.scroll ?? null;
  }

  reader() {
    return makeReader((from, count) => terminalRows(this.terminal, from, count));
  }

  async start(cx) {
    const scroll = this.scroll();
    if (scroll && scroll.from_bottom > 0) {
      this.cursor = { row: scroll.offset + scroll.len - 1, col: 0 };
    } else {
      const before = this.selection();
      run("terminal.select", { terminal: this.terminal, at: "cursor" });
      await new Promise((resolve) => {
        const done = () => this.selection() && JSON.stringify(this.selection()) !== JSON.stringify(before);
        if (done()) return resolve();
        this.waiter = () => { if (done()) resolve(); };
        cx.timer.after(CURSOR_WAIT_MS, () => resolve());
      });
      this.waiter = null;
      this.cursor = this.selection()?.end ?? null;
    }
    if (!this.cursor) return;
    this.want = this.cursor.col;
    this.show();
  }

  pending() {
    const last = this.queue[this.queue.length - 1];
    return last ? (last.startsWith("count:") ? 1 : 0) : this.count;
  }

  typing() {
    return this.queue.reduce((on, action) => (SEARCH_STARTS.has(action) ? true : SEARCH_ENDS.has(action) ? false : on), Boolean(this.search));
  }

  enqueue(action) {
    this.queue.push(action);
    this.wake?.();
    this.wake = null;
  }

  show(shift = 0) {
    const scroll = this.scroll();
    const lines = scroll && shift ? scrollDelta(this.cursor.row, scroll.offset, scroll.len, scroll.total, shift) : 0;
    if (lines) run("terminal.scroll", { terminal: this.terminal, lines });
    const range = this.mode === "normal"
      ? { at: this.cursor, to: this.cursor, mode: "cell" }
      : this.mode === "visual"
        ? { at: this.anchor, to: this.cursor, mode: "cell" }
        : { at: { row: this.anchor.row, col: 0 }, to: { row: this.cursor.row, col: 0 }, mode: "line" };
    run("terminal.select", { terminal: this.terminal, ...range });
  }

  selectedText(reader) {
    if (this.mode === "normal") return selectionText(reader, this.cursor, this.cursor, "line");
    return selectionText(reader, this.anchor, this.cursor, this.mode === "line" ? "line" : "cell");
  }

  async perform(action) {
    if (action.startsWith("count:")) {
      const next = feedCount(this.count, action.slice(6));
      if (next !== null) {
        this.count = next;
        return;
      }
      action = "line_start";
    }
    const count = this.count;
    this.count = 0;
    this.note = null;
    this.missing = null;
    if (action === "quit") return this.finish();
    if (action === "resume") {
      this.handle.focus();
      if (this.cursor) this.show();
      return;
    }
    if (action === "help") {
      openOverlay({ mod: "cheatsheet", kind: "dialog", width: 640, height: 0.8, props: { section: "vicopy" } });
      return;
    }
    if (!this.cursor) return;
    const reader = this.reader();
    if (SEARCH_STARTS.has(action)) {
      this.search = { direction: action === "search_forward" ? 1 : -1, draft: "", origin: this.cursor, want: this.want, count };
      return;
    }
    if (action.startsWith("search_")) return this.searchStep(reader, action, count);
    if (action === "copy") {
      const text = this.selectedText(reader);
      if (text) {
        await exec("sh", ["-c", 'printf %s "$1" | pbcopy', "sh", text]);
        notify(COPIED);
      }
      this.finish();
      return;
    }
    if (action === "annotate") {
      const text = this.selectedText(reader);
      if (!text) return;
      this.mode = "normal";
      this.show();
      setShared("annotate.pending", { terminal: this.terminal, text, from: "vicopy" });
      run("annotate.add");
      return;
    }
    if (action === "next_note" || action === "prev_note") {
      const notes = shared(REVIEW_KEY)?.[this.terminal] ?? [];
      const marks = findQuotes(reader, notes.map((note) => note.quote)).map((mark, i) => mark && { ...mark, note: String(notes[i].note ?? "").trim() });
      const mark = nextMark(marks, this.cursor.row, action === "next_note" ? 1 : -1);
      if (!mark) {
        notify({ title: notes.length ? "Annotations aren't in this history" : "No annotations yet", icon: "bufo/bufo-shrug.png", timeout: 1200 });
        return;
      }
      this.cursor = { row: mark.row, col: mark.col };
      this.want = mark.col;
      this.mode = "normal";
      this.note = `${mark.index + 1}/${mark.total}${mark.note ? `  ${mark.note}` : ""}`;
      this.reveal(mark.row);
      run("terminal.select", { terminal: this.terminal, at: { row: mark.row, col: 0 }, to: { row: mark.end, col: 0 }, mode: "line" });
      return;
    }
    if (action === "visual" || action === "visual_line") {
      const mode = action === "visual" ? "visual" : "line";
      if (this.mode === "normal") this.anchor = this.cursor;
      this.mode = this.mode === mode ? "normal" : mode;
      return this.show();
    }
    const len = this.scroll()?.len ?? reader.total;
    if (WORDS[action]) {
      const [kind, big] = WORDS[action];
      this.cursor = countedWord(reader, this.cursor, kind, big, count);
      this.want = this.cursor.col;
      return this.show();
    }
    if (MOTIONS.has(action)) {
      ({ cursor: this.cursor, want: this.want } = countedMove(reader, { cursor: this.cursor, want: this.want }, action, len, count));
      this.show(pageRows(action, len) * Math.max(1, count));
    }
  }

  searchStep(reader, action, count) {
    if (action === "search_next" || action === "search_prev") {
      if (this.query) this.jump(reader, action === "search_next" ? this.direction : -this.direction, count);
      return;
    }
    const search = this.search;
    if (!search) return;
    if (action === "search_backspace") {
      search.draft = [...search.draft].slice(0, -1).join("");
      return;
    }
    if (action.startsWith("search_key:")) {
      search.draft += action.slice("search_key:".length);
      return;
    }
    this.search = null;
    if (action === "search_cancel") {
      this.cursor = search.origin;
      this.want = search.want;
      return this.show();
    }
    if (search.draft) this.query = search.draft;
    this.direction = search.direction;
    if (this.query) this.jump(reader, search.direction, search.count);
  }

  jump(reader, direction, count) {
    const hit = countedSearch(reader, this.query, this.cursor, direction, count);
    if (!hit) {
      this.missing = this.query;
      return;
    }
    this.cursor = hit;
    this.want = hit.col;
    const scroll = this.scroll();
    if (scroll && (hit.row < scroll.offset || hit.row >= scroll.offset + scroll.len)) this.reveal(hit.row);
    this.show();
  }

  reveal(row) {
    const scroll = this.scroll();
    const lines = scroll ? scrollDelta(row, scroll.offset, scroll.len, scroll.total, row - Math.floor(scroll.len / 3) - scroll.offset) : 0;
    if (lines) run("terminal.scroll", { terminal: this.terminal, lines });
  }

  finish() {
    run("terminal.clear_selection", { terminal: this.terminal });
    this.finished = true;
    closeOverlay(props().overlay);
  }

  render() {
    const t = theme();
    this.waiter?.();
    const scroll = this.scroll();
    const total = scroll?.total;
    const near = scroll && this.cursor ? viewDistances(this.cursor.row, scroll.offset, scroll.len) : null;
    return h_flex()
      .id("vicopy")
      .track_focus(this.handle)
      .on_key_down((e, cx) => {
        if (this.typing()) {
          const input = searchInput(e);
          if (!input) return;
          cx.stop_propagation();
          this.enqueue(input);
          return;
        }
        const digit = countDigit(e, this.pending());
        if (digit) {
          cx.stop_propagation();
          this.enqueue(`count:${digit}`);
          return;
        }
        const action = actionFor(this.keymap, e);
        if (!action) return;
        cx.stop_propagation();
        this.enqueue(action);
      })
      .size_full()
      .px(12)
      .gap(14)
      .items_center()
      .bg(t.chrome)
      .border_t(1)
      .border_color(t.border)
      .text_size(12)
      .child(h_flex().flex_none().pl(4).pr(8).py(1).gap(4).items_center().rounded(4).bg(t.accent).text_color(t.accent_foreground).font_semibold()
        .child(image("bufo/bufo-photographer.png").w(16).h(16).flex_none())
        .child(LABEL[this.mode]))
      .when(this.count > 0, (el) => el.child(div().flex_none().font_semibold().text_color(t.accent).child(String(this.count))))
      .when(Boolean(this.search), (el) => el.child(div().flex_shrink(1).min_w(0).truncate().text_color(t.foreground)
        .child(`${this.search.direction > 0 ? "/" : "?"}${this.search.draft}▏`)))
      .when(Boolean(this.missing), (el) => el.child(h_flex().flex_shrink(1).min_w(0).gap(6).items_center()
        .child(image("bufo/bufo-shrug.png").w(16).h(16).flex_none())
        .child(div().truncate().text_color(t.muted).child(`not found: ${this.missing}`))))
      .when(!this.note && !this.search && !this.missing, (el) => el.children(HINTS.map(([k, label]) => h_flex().flex_none().gap(5)
        .child(div().text_color(t.foreground).font_semibold().child(k))
        .child(div().text_color(t.dim).child(label)))))
      .when(Boolean(this.note), (el) => el.child(h_flex().flex_shrink(1).min_w(0).gap(6).items_center()
        .child(image("bufo/bufo-left-a-comment.png").w(16).h(16).flex_none())
        .child(div().truncate().text_color(t.accent).child(`annotation ${this.note}`))))
      .child(div().flex_1())
      .when(Boolean(near), (el) => el.child(div().flex_none().text_color(t.muted)
        .child(`↑${near.above} ↓${near.below}`)))
      .when(Boolean(this.cursor && total), (el) => el.child(div().flex_none().text_color(t.dim)
        .child(`${this.cursor.row + 1}/${total}:${this.cursor.col + 1}`)));
  }
}
