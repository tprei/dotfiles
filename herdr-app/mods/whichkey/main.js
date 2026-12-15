import { View, div, image } from "gpui-kit";
import { h_flex } from "gpui-base";
import { keys, shared, setShared, theme, settings, checking, nextCommand } from "herdr";
import { hints, splitHeld } from "./lib.js";

const FLAG = "whichkey.on";
const HIDE_MS = 6000;
const BUFO = "bufo/bufo-leads-the-way-to-better-docs.png";

export default class WhichKey extends View {
  init(_props, cx) {
    this.hide = null;
    if (checking()) return;
    if (shared(FLAG)) setShared(FLAG, false);
    cx.spawn(async (cx) => {
      for (;;) {
        if ((await nextCommand()) === "toggle") this.toggle(cx);
      }
    });
  }

  toggle(cx) {
    this.hide?.cancel();
    this.hide = null;
    const on = !shared(FLAG);
    setShared(FLAG, on);
    if (on) this.hide = cx.timer.after(HIDE_MS, () => {
      this.hide = null;
      setShared(FLAG, false);
    });
  }

  render() {
    if (!shared(FLAG)) return div();
    const t = theme();
    const zoom = Number(settings().zoom) || 1;
    const width = (globalThis.window?.viewport_size()?.width ?? 0) / zoom;
    const { held, rest } = splitHeld(hints(keys(), shared("layout")));
    const pair = (h, i) => h_flex().id(`wk-${i}`).flex_none().gap(4).items_center().whitespace_nowrap()
      .child(div().font_semibold().text_color(t.foreground).child(h.keys))
      .child(div().text_color(t.dim).child(h.label));
    return h_flex().id("whichkey").h(18).px(6).gap(6).items_center().overflow_hidden()
      .when(width > 0, (el) => el.max_w(width - 48))
      .bg(t.chrome).rounded(6).text_size(11.5)
      .child(image(BUFO).w(16).h(16).flex_none())
      .child(div().flex_none().font_semibold().text_color(t.accent).child("alt +"))
      .child(h_flex().min_w(0).gap(12).items_center().overflow_hidden()
        .children(held.map(pair))
        .when(rest.length > 0, (el) => el.child(div().flex_none().w(1).h(10).bg(t.border)))
        .children(rest.map((h, i) => pair(h, held.length + i))));
  }
}
