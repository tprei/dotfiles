import { View, div, image } from "gpui-kit";
import { v_flex, h_flex, InputState, Input } from "gpui-base";
import { keys, props, closeOverlay, theme, readTextFile, appHome } from "herdr";
import { appSections, modSection, filterSections } from "./lib.js";

const MODS = [
  ["vicopy", "Copy mode"],
  ["extrakto", "Extract"],
  ["claude-reader", "Reader"],
  ["annotate", "Annotations"],
];

export default class Cheatsheet extends View {
  init(_props, cx) {
    this.filter = "";
    this.mods = [];
    this.input = InputState.new({ placeholder: "Search keys…" });
    this.input.on("change", (_e, cx) => { this.filter = this.input.value(); cx.notify(); });
    this.input.focus();
    cx.timer.after(600, () => this.input.focus());
    this.handle = cx.focus_handle();
    cx.spawn(async (cx) => {
      const loaded = await Promise.all(MODS.map(async ([name, title]) => {
        const text = await readTextFile(`${appHome()}/mods/${name}/keys.json`).catch(() => null);
        return { name, section: modSection(title, text) };
      }));
      this.mods = loaded.filter((mod) => mod.section);
      cx.notify();
    });
  }

  sections() {
    const first = props()?.section;
    const mods = [...this.mods].sort((a, b) => (b.name === first) - (a.name === first)).map((mod) => mod.section);
    const app = appSections(keys().filter((binding) => !binding.section.startsWith("mod:")));
    return filterSections(first ? [...mods, ...app] : [...app, ...mods], this.filter);
  }

  close() {
    closeOverlay(props()?.overlay);
  }

  render() {
    const t = theme();
    return v_flex()
      .id("cheatsheet")
      .track_focus(this.handle)
      .on_key_down((e, cx) => {
        if (e.key === "escape") { this.close(); cx.stop_propagation(); }
      })
      .size_full()
      .min_h(0)
      .p(18)
      .gap(14)
      .bg(t.popover)
      .text_size(12)
      .child(h_flex().h(22).items_center().justify_between()
        .child(h_flex().gap(6).items_center()
          .child(image("bufo/bufo-leads-the-way-to-better-docs.png").w(20).h(20).flex_none())
          .child(div().text_size(15).font_semibold().text_color(t.foreground).child("Keys")))
        .child(div().id("cheatsheet-esc").px(6).py(2).rounded(5).text_size(11).text_color(t.dim).cursor_pointer()
          .hover((s) => s.bg(t.hover).text_color(t.foreground)).on_click(() => this.close()).child("Esc")))
      .child(Input.new(this.input).h(36).flex_none().px(10).rounded(9).border_1().border_color(t.accent).bg(t.background).text_size(12.8).text_color(t.foreground))
      .child(v_flex().flex_1().min_h(0).overflow_y_scrollbar().py(2).gap(12)
        .children(this.sections().map((section) =>
          v_flex().gap(1)
            .child(div().pb(3).text_size(11.5).font_medium().text_color(t.dim).child(section.title))
            .children(section.rows.map((row) =>
              h_flex().h(28).px(8).rounded(7).items_center().hover((s) => s.bg(t.hover))
                .child(div().w(200).flex_none().text_color(t.accent).child(row.keys))
                .child(div().flex_1().truncate().text_color(t.foreground).child(row.about)))))));
  }
}
