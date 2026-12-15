import { View, div, svg, image } from "gpui-kit";
import { h_flex } from "gpui-base";
import { spaces, agents, theme, run, window, keys, settings, checking, shared } from "herdr";

const clock = (d) => `${String(d.getHours()).padStart(2, "0")}:${String(d.getMinutes()).padStart(2, "0")}`;

export default class WorkspaceStatus extends View {
  init(_props, cx) {
    this.now = clock(new Date());
    if (!checking()) this.tick(cx);  }

  tick(cx) {
    const d = new Date();
    cx.timer.after((60 - d.getSeconds()) * 1000 - d.getMilliseconds() + 50, (cx) => {
      this.now = clock(new Date());
      cx.notify();
      this.tick(cx);
    });
  }

  // The palette key as actually bound, not a hardcoded one; without a
  // binding the hint stays useful ("commands") instead of lying.
  key(action) {
    const mac = window()?.platform === "macos";
    const mod = { cmd: mac ? "⌘" : "Ctrl+", ctrl: mac ? "⌃" : "Ctrl+", shift: mac ? "⇧" : "Shift+", alt: mac ? "⌥" : "Alt+", option: mac ? "⌥" : "Alt+" };
    const matches = keys().filter((k) => k.action === action);
    const b = matches.find((k) => k.section === `layout:${shared("layout")}`) ?? matches.find((k) => k.section === "global");
    const parts = b && b.keys.endsWith("--") ? [...b.keys.slice(0, -2).split("-"), "-"] : b?.keys.split("-");
    return parts ? parts.map((p) => mod[p.toLowerCase()] ?? p.toUpperCase()).join("") : "";
  }

  hint() {
    const key = this.key("app.palette");
    return key ? `${key}  commands` : "commands";
  }

  render() {
    const t = theme();
    const space = spaces().find(s => s.active);
    const list = agents();
    const needs = list.filter(a => a.status === "blocked").length;
    const zoom = Math.round(Number(settings().zoom ?? 1) * 100);
    const label = (icon, text) => h_flex().gap(6).items_center().child(svg(`mods/workspace-chrome/${icon}.svg`).size(13)).child(text);
    return h_flex().size_full().px(14).gap(16).items_center().bg(t.chrome).border_t(1).border_color(t.border).text_size(11.8).text_color(t.muted)
      .child(label(space?.machine ? "server" : "monitor", space?.machine ?? "This computer"))
      .when(Boolean(space?.branch), el => el.child(label("branch", space.branch)))
      .child(h_flex().gap(6).items_center().child(div().size(6).rounded(3).bg(t.dim)).child(`${list.length} ${list.length === 1 ? "agent" : "agents"}`)
        .when(needs > 0, el => el.child(div().text_color(t.blocked).child(`· ${needs} ${needs === 1 ? "needs" : "need"} you`))))
      .child(div().flex_1())
      .child(div().id("palette").text_color(t.dim).on_click(() => run("app.palette")).child(this.hint()))
      .child(div().id("zoom").text_color(t.dim).tooltip("Zoom").child(`${zoom}%`))
      .child(h_flex().id("clock").gap(6).items_center().text_color(t.muted)
        .child(image("bufo/bufo-watching-the-clock.png").w(14).h(14).flex_none()).child(this.now))
      .child(div().id("cheatsheet").size(18).flex().items_center().justify_center().rounded(9).border_1().border_color(t.border)
        .text_size(11).text_color(t.dim).cursor_pointer().tooltip("Keys")
        .hover(s => s.bg(t.hover).text_color(t.foreground))
        .on_click(() => run("mod.open", { name: "cheatsheet" }))
        .child("?"));
  }
}
