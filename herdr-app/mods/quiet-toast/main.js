import { View, div, image } from "gpui-kit";
import { v_flex, h_flex } from "gpui-base";
import { props, closeOverlay, openOverlay, run, theme, shared, setShared, settings, checking } from "herdr";
import { isQuick, pushPill, dropPill, loginCommand, pillWidth, stackHeight, stackAt, FADE_MS, PILL_H, PILL_GAP } from "./logic.js";

const PILLS = "quiet-toast.pills";
const STACK = "quiet-toast.window";
const DOT = { error: "blocked", warning: "working", success: "done", info: "accent" };
const LEVEL_BUFO = {
  info: "bufo/bufo-toast.png",
  success: "bufo/bufo-done-check.gif",
  warning: "bufo/bufo-waiting.png",
  error: "bufo/bufo-facepalm.png",
};

const pills = () => shared(PILLS) ?? [];

function mark(t, icon, level, size) {
  if (icon) return image(icon).w(size).h(size).flex_none();
  return div().w(7).h(7).rounded(4).flex_none().bg(t[DOT[level] ?? "accent"]);
}

export default class QuietToast extends View {
  init(_props, cx) {
    const p = props() ?? {};
    this.role = p.stack ? "stack" : isQuick(p) ? "relay" : "card";
    this.shown = false;
    this.entered = new Set();
    this.leaving = new Set();
    this.scheduled = new Set();
    if (this.role === "card") this.startCard(p, cx);
  }

  startCard(p, cx) {
    cx.timer.after(16, (cx) => { this.shown = true; cx.notify(); });
    if (p.timeout > FADE_MS) {
      cx.timer.after(p.timeout - FADE_MS, (cx) => { this.shown = false; cx.notify(); });
      cx.timer.after(p.timeout, () => closeOverlay(p.overlay));
    }
  }

  relay(p, view) {
    closeOverlay(p.overlay);
    if (checking()) return;
    const id = `q${Date.now().toString(36)}${Math.random().toString(36).slice(2, 6)}`;
    setShared(PILLS, pushPill(pills(), { id, title: p.title ?? "", level: p.level ?? "info", icon: p.icon ?? LEVEL_BUFO[p.level] ?? LEVEL_BUFO.info, timeout: p.timeout, at: Date.now() }));
    const list = pills();
    const width = Math.max(...list.map((x) => pillWidth(x.title)));
    const height = stackHeight(list.length);
    const at = stackAt(view, width, height, Number(settings().zoom) || 1);
    const previous = shared(STACK);
    if (previous) closeOverlay(previous);
    setShared(STACK, openOverlay({ mod: "quiet-toast", kind: "window", frame: "none", width, height, at, props: { stack: true } }));
  }

  schedule(pill, cx) {
    if (this.scheduled.has(pill.id)) return;
    this.scheduled.add(pill.id);
    const age = Date.now() - pill.at;
    const left = Math.max(0, pill.timeout - age);
    if (age >= FADE_MS) this.entered.add(pill.id);
    else cx.timer.after(16, (cx) => { this.entered.add(pill.id); cx.notify(); });
    cx.timer.after(Math.max(0, left - FADE_MS), (cx) => { this.leaving.add(pill.id); cx.notify(); });
    cx.timer.after(left, () => this.drop(pill.id));
  }

  drop(id) {
    const rest = dropPill(pills(), id);
    setShared(PILLS, rest);
    if (rest.length) return;
    closeOverlay(props().overlay);
    if (shared(STACK) === props().overlay) setShared(STACK, null);
  }

  renderStack(t, cx) {
    const list = pills();
    for (const pill of list) this.schedule(pill, cx);
    return v_flex().id("quiet-stack").size_full().gap(PILL_GAP).items_center().justify_end()
      .children(list.map((pill) => {
        const visible = this.entered.has(pill.id) && !this.leaving.has(pill.id);
        return h_flex().id(`pill-${pill.id}`).h(PILL_H).flex_none().px(10).gap(6).items_center().rounded(PILL_H / 2)
          .bg(t.popover).border_1().border_color(t.border).text_size(12).text_color(t.muted)
          .opacity(visible ? 1 : 0).transition("opacity", { duration: FADE_MS })
          .on_mouse_down("left", (_e, cx) => cx.stop_propagation())
          .on_click((_e, cx) => { cx.stop_propagation(); this.drop(pill.id); })
          .child(mark(t, pill.icon, pill.level, 16))
          .child(div().truncate().child(pill.title));
      }));
  }

  renderCard(t, cx) {
    const p = props() ?? {};
    const login = loginCommand(p.body);
    const text = (value) => p.fitHeight
      ? div().child(value)
      : div().truncate().child(typeof value === "string" ? value.split("\n", 1)[0] : value);
    return h_flex()
      .id("toast")
      .when(p.fitHeight, (el) => el.w_full().min_h(52).flex_none().py(8))
      .when(!p.fitHeight, (el) => el.size_full())
      .px(14)
      .gap(10)
      .items_center()
      .bg(t.popover)
      .cursor_pointer()
      .opacity(this.shown ? 1 : 0)
      .transition("opacity", { duration: FADE_MS })
      .hover((s) => s.bg(t.hover))
      .on_click(() => {
        if (p.action?.name) run(p.action.name, p.action.args ?? {});
        closeOverlay(p.overlay);
      })
      .child(mark(t, p.icon ?? LEVEL_BUFO[p.level] ?? LEVEL_BUFO.info, p.level, 16))
      .child(
        v_flex()
          .flex_1()
          .overflow_hidden()
          .child(text(login ? `${login.machine} needs a login: run` : p.title ?? "").font_medium().text_size(12.5).text_color(t.foreground))
          .when(!login && Boolean(p.body), (el) => el.child(text(p.body).text_size(11.5).text_color(t.muted)))
          .when(Boolean(login), (el) => el.child(h_flex().gap(8).items_center()
            .child(div().flex_1().min_w(0).truncate().tooltip(login.command).text_size(11.5).text_color(t.muted).child(login.command))
            .child(div().id("toast-login-copy").flex_none().px(6).py(2).rounded(4).bg(t.raised)
              .text_size(11.5).text_color(t.foreground).cursor_pointer().hover((s) => s.bg(t.hover))
              .on_click((_e, cx) => { cx.stop_propagation(); cx.write_to_clipboard(login.command); this.copied = true; cx.notify(); })
              .child(this.copied ? "Copied" : "Copy")))),
      );
  }

  render(cx) {
    const t = theme();
    if (this.role === "relay") {
      const view = window.viewport_size();
      if (view?.width > 0 && view?.height > 0) {
        this.role = "relayed";
        this.relay(props() ?? {}, view);
      } else {
        this.role = "card";
        this.startCard(props() ?? {}, cx);
      }
    }
    if (this.role === "relayed") return div();
    if (this.role === "stack") return this.renderStack(t, cx);
    return this.renderCard(t, cx);
  }
}
