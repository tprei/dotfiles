import { View, div, image } from "gpui-kit";
import { v_flex, h_flex, InputState, Input } from "gpui-base";
import {
  run, hc, exec, focused, panes, theme, settings, props, closeOverlay, openOverlay,
  nextCommand, readTextFile, appHome, home, checking, notify,
} from "herdr";
import { parseKeys, actionFor } from "./keymap.js";
import { BUFO } from "./bufo.js";
import { parseConf, mergeConf, buildFilters, modes, candidates, search, expandHome, withTranscriptUrls } from "./extract.js";
import { transcriptUrls } from "./transcript.js";

const ROW = 28;
const LINES = "2000";
const VISIBLE = 18;
const toast = (title, icon) => ({ title, icon, timeout: 1200 });
const STATUS_HEIGHT = 84;

export default class Extrakto extends View {
  init(_props, cx) {
    const f = focused();
    this.origin = f?.terminal ? { terminal: f.terminal, tab: f.tab, cwd: f.cwd } : null;
    this.keymap = new Map();
    this.filters = [];
    this.modes = [];
    this.mode = 0;
    this.scope = "tab";
    this.texts = {};
    this.transcript = null;
    this.items = [];
    this.shown = [];
    this.query = "";
    this.at = 0;
    this.error = null;
    this.loading = true;
    this.closed = false;
    this.handle = cx.focus_handle();
    this.top = 0;
    this.wheel = 0;
    this.input = InputState.new({ placeholder: "Filter matches…" });
    this.input.on("change", (_e, cx) => {
      this.query = this.input.value();
      this.refilter();
      cx.notify();
    });
    this.input.on("submit", (_e, cx) => this.perform("copy", cx));
    this.input.focus();
    if (checking()) return;
    cx.timer.after(600, () => this.input.focus());
    cx.spawn(async (cx) => {
      try {
        await this.load();
      } catch (e) {
        this.error = String(e.message ?? e);
      }
      this.loading = false;
      cx.notify();
    });
    cx.spawn(async (cx) => {
      for (;;) this.perform(await nextCommand(), cx);
    });
  }

  async load() {
    const [keys, repo, user] = await Promise.all([
      readTextFile(`${appHome()}/mods/extrakto/keys.json`),
      readTextFile(`${home()}/.config/herdr/extrakto/extrakto.conf`),
      readTextFile(`${home()}/.config/extrakto/extrakto.conf`),
    ]);
    this.keymap = parseKeys(JSON.parse(keys ?? "[]"));
    if (repo === null) throw new Error("~/.config/herdr/extrakto/extrakto.conf is missing; run just stow herdr");
    this.filters = buildFilters(mergeConf(parseConf(repo), parseConf(user ?? "")));
    this.modes = modes(this.filters);
    if (!this.origin) throw new Error("No terminal was focused");
    await this.read();
  }

  async read() {
    if (this.texts[this.scope] === undefined) {
      const sources = this.scope === "pane"
        ? [this.origin.terminal]
        : [
          ...panes().filter((p) => p.tab === this.origin.tab && p.terminal && p.terminal !== this.origin.terminal).map((p) => p.terminal),
          this.origin.terminal,
        ];
      const reads = await Promise.all(sources.map((t) => hc(["read", t, "--lines", LINES, "--json"])));
      this.texts[this.scope] = reads.filter((r) => r.code === 0).map((r) => JSON.parse(r.stdout).text).join("\n");
    }
    const mode = this.modes[this.mode];
    const found = candidates(mode, this.texts[this.scope], this.filters);
    if (mode === "url" || mode === "all") {
      this.transcript ??= transcriptUrls(this.origin.terminal).catch(() => null);
      this.items = withTranscriptUrls(found, this.texts[this.scope], await this.transcript);
    } else {
      this.items = found;
    }
    this.refilter();
  }

  refilter() {
    this.shown = search(this.items, this.query);
    this.at = 0;
    this.top = 0;
  }

  selected() {
    return this.shown[this.at]?.text ?? null;
  }

  move(by) {
    const n = this.shown.length;
    if (!n) return;
    this.at = (this.at + by + n) % n;
    if (this.at < this.top) this.top = this.at;
    else if (this.at >= this.top + VISIBLE) this.top = this.at - VISIBLE + 1;
  }

  dismiss() {
    this.closed = true;
    closeOverlay(props().overlay);
  }

  perform(action, cx) {
    if (this.closed) return;
    if (action === "close") return this.dismiss();
    if (action === "help") {
      openOverlay({ mod: "cheatsheet", kind: "dialog", width: 640, height: 0.8, props: { section: "extrakto" } });
      return;
    }
    if (action === "up" || action === "down") {
      this.move(action === "up" ? -1 : 1);
      return cx.notify();
    }
    if (this.loading || this.error) return;
    if (action === "filter" || action === "scope") {
      if (action === "filter") this.mode = (this.mode + 1) % this.modes.length;
      else this.scope = this.scope === "tab" ? "pane" : "tab";
      this.loading = true;
      cx.notify();
      cx.spawn(async (cx) => {
        await this.read();
        this.loading = false;
        cx.notify();
      });
      return;
    }
    const text = this.selected();
    if (text === null) return;
    if (action === "copy") return this.copy(text, cx);
    if (action === "insert") return this.insert(text, cx);
    if (action === "open") {
      exec("open", [expandHome(text, home())], { cwd: this.origin.cwd ?? home() });
      return this.dismiss();
    }
    if (action === "edit") {
      run("tab.new", { argv: ["nvim", "--", expandHome(text, home())], folder: this.origin.cwd ?? home() });
      return this.dismiss();
    }
  }

  copy(text, cx) {
    this.closed = true;
    cx.spawn(async () => {
      await exec("sh", ["-c", 'printf %s "$1" | pbcopy', "sh", text]);
      notify(toast("Copied", BUFO.copied));
      closeOverlay(props().overlay);
    });
  }

  insert(text, cx) {
    this.closed = true;
    cx.spawn(async () => {
      const saved = await exec("pbpaste");
      await exec("sh", ["-c", 'printf %s "$1" | pbcopy', "sh", text]);
      exec("sh", ["-c", 'sleep 1; printf %s "$1" | pbcopy', "sh", saved.stdout]);
      notify(toast("Inserted", BUFO.inserted));
      closeOverlay(props().overlay);
      run("pane.focus", { terminal: this.origin.terminal });
      run("terminal.paste");
    });
  }

  row(item, i, t) {
    const on = i === this.at;
    return h_flex()
      .id(`ex-${i}`)
      .w_full()
      .h(ROW)
      .px(10)
      .gap(10)
      .items_center()
      .rounded(6)
      .cursor_pointer()
      .when(on, (el) => el.bg(t.hover))
      .hover((s) => s.bg(t.hover))
      .on_click((_e, cx) => {
        this.at = i;
        this.perform("copy", cx);
      })
      .child(div().flex_1().min_w(0).truncate().font_family(settings().font_family ?? "JetBrains Mono").text_color(on ? t.foreground : t.muted).child(item.text))
      .when(this.modes[this.mode] === "all", (el) => el.child(div().flex_none().text_size(11).text_color(t.dim).child(item.kind)));
  }

  render() {
    const t = theme();
    const status = this.error ?? (this.loading ? "Reading…" : this.shown.length ? null : "No matches");
    const hint = (k, label) => h_flex().gap(4).child(div().text_color(t.muted).child(k)).child(label);
    return v_flex()
      .id("extrakto")
      .track_focus(this.handle)
      .on_key_down((e, cx) => {
        const action = actionFor(this.keymap, e);
        if (!action) return;
        cx.stop_propagation();
        this.perform(action, cx);
      })
      .w_full()
      .p(16)
      .gap(10)
      .bg(t.popover)
      .text_size(13)
      .child(
        h_flex()
          .items_center()
          .gap(6)
          .child(image(BUFO.header).w(20).h(20).flex_none())
          .child(div().flex_1().text_size(15).font_semibold().text_color(t.foreground).child("Extract"))
          .child(div().text_size(11).text_color(t.dim).child(this.loading ? "" : `${this.shown.length} of ${this.items.length}`)),
      )
      .child(
        h_flex().h(36).flex_none().px(10).items_center().rounded(9).border_1().border_color(t.accent).bg(t.background)
          .child(Input.new(this.input).flex_1().h_full().text_size(12.8).text_color(t.foreground)),
      )
      .child(
        v_flex()
          .id("ex-list")
          .h(status ? STATUS_HEIGHT : Math.min(this.shown.length, VISIBLE) * ROW)
          .flex_none()
          .overflow_hidden()
          .on_scroll_wheel((e, cx) => {
            this.wheel -= e.delta.y;
            const rows = Math.trunc(this.wheel / ROW);
            this.wheel -= rows * ROW;
            this.top = Math.max(0, Math.min(Math.max(0, this.shown.length - VISIBLE), this.top + rows));
            this.at = Math.max(this.top, Math.min(this.at, this.top + VISIBLE - 1));
            cx.notify();
          })
          .when(Boolean(status), (el) => el.child(v_flex().p(10).gap(6).items_center()
            .when(!this.loading, (s) => s.child(image(this.error ? BUFO.error : BUFO.empty).w(28).h(28).flex_none()))
            .child(div().text_color(this.error ? t.blocked : t.dim).child(status))))
          .when(!status, (el) => el.children(
            this.shown.slice(this.top, this.top + VISIBLE).map((item, k) => this.row(item, this.top + k, t)))),
      )
      .child(
        h_flex().flex_none().gap(12).items_center().text_size(11).text_color(t.dim)
          .child(h_flex().gap(4).child("filter").child(div().text_color(t.accent).child(this.modes[this.mode] ?? "")))
          .child(h_flex().gap(4).child("scope").child(div().text_color(t.accent).child(this.scope)))
          .child(div().flex_1())
          .child(hint("enter", "copy"))
          .child(hint("tab", "insert"))
          .child(hint("^o", "open"))
          .child(hint("^e", "edit"))
          .child(hint("^f", "filter"))
          .child(hint("^g", "scope"))
          .child(hint("^l", "keys")),
      );
  }
}
