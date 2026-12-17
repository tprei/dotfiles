// A pane's header, for layouts that frame their panes:
//   { "tab": "active", "pane": { "header": { "content": { "mod": "panebar" } } } }
// Shows the program's icon (the app's program table), the agent's name or
// the terminal's title, the folder, and the agent's status; buttons split, zoom and close
// this pane. Props from the app: { pane, terminal }. Click: focus the pane.

import { View, div, svg, image } from "gpui-kit";
import { h_flex } from "gpui-base";
import { panes, props, run, theme, home, layout, keys, shared, settings, window } from "herdr";
import { STATUS_BUFO, READER_BUFO, FORK_BUFO } from "./bufo.js";
import { keyFor } from "./keyhint.js";

const HINT_WIDTH = 640;

// Match the first visible tab frame, including the active child of a stack.
function paneFrame(node) {
  if (!node || node.hidden) return null;
  if (node.content?.tab && node.content.pane) return node.content.pane;
  let children = node.children ?? [];
  if (node.type === "stack") {
    const visible = children.filter(child => !child.hidden);
    children = [visible.find(child => child.id === node.active) ?? visible[0]];
  }
  for (const child of children) {
    const frame = paneFrame(child);
    if (frame) return frame;
  }
  return null;
}

function icon(p, size, color) {
  if (!p?.icon) return null;
  return p.tint ? svg(p.icon).size(size).flex_none().text_color(color) : image(p.icon).w(size).h(size).flex_none();
}

function folder(cwd) {
  if (!cwd) return "";
  const h = home();
  return cwd === h ? "~" : cwd.startsWith(h + "/") ? "~" + cwd.slice(h.length) : cwd;
}

export default class Pane extends View {
  init() {
    this.hovered = false;
    this.width = 0;
  }

  me() {
    return panes().find((p) => p.pane === props()?.pane);
  }

  button(t, id, icon, label, hotkey, command, args) {
    return div()
      .id(id)
      .p(3)
      .flex_none()
      .rounded(4)
      .text_color(t.dim)
      .tooltip(hotkey ? `${label}  ${hotkey}` : label)
      .when(!this.hovered, (el) => el.opacity(0.35))
      .hover((s) => s.bg(t.hover).text_color(t.foreground))
      .on_click((_e, cx) => {
        cx.stop_propagation();
        run(command, args);
      })
      .child(svg(`mods/panebar/${icon}.svg`).size(14));
  }

  textButton(t, id, pic, label, hotkey, tooltip, onClick) {
    const roomy = this.width >= HINT_WIDTH;
    return h_flex()
      .id(id)
      .flex_none()
      .h(20)
      .pl(4)
      .pr(7)
      .gap(6)
      .items_center()
      .rounded(5)
      .border_1()
      .border_color(t.border)
      .text_size(11)
      .text_color(t.muted)
      .cursor_pointer()
      .tooltip(hotkey ? `${tooltip}  ${hotkey}` : tooltip)
      .hover((s) => s.bg(t.hover).text_color(t.foreground))
      .on_click((_e, cx) => {
        cx.stop_propagation();
        onClick();
      })
      .child(image(pic).w(16).h(16).flex_none())
      .child(label)
      .when(roomy && Boolean(hotkey), (el) => el.child(div().text_size(10).text_color(t.dim).child(hotkey)));
  }

  render(cx) {
    const t = theme();
    const p = this.me();
    if (!p) return div();
    const name = p.name || ((p.program?.agent || p.program?.shell) && p.program.name) || p.title || p.program?.name || "shell";
    const pic = icon(p.program, 14, t.dim);
    const st = p.status;
    const pane = p.pane;
    const bottom = paneFrame(layout())?.header?.position === "bottom";
    const terminal = p.terminal;
    const claude = Boolean(terminal) && (p.program?.key === "claude" || p.app === "claude-code");
    const bindings = keys();
    const layoutName = shared("layout");
    const mac = window()?.platform === "macos";
    const key = (action) => keyFor(bindings, action, layoutName, mac);
    return h_flex()
      .id(`pane-head-${pane}`)
      .on_size_change((size, cx) => {
        const width = size.width / (settings().zoom || 1);
        if (width === this.width) return;
        this.width = width;
        cx.notify();
      })
      .size_full()
      .px(10)
      .gap(8)
      .items_center()
      .bg(t.background)
      .when(bottom, el => el.border_t(1))
      .when(!bottom, el => el.border_b(1))
      .border_color(t.border)
      .text_size(12)
      .on_hover((hovered, cx) => { this.hovered = hovered; cx.notify(); })
      .on_click(() => run("pane.focus", { pane }))
      .when(Boolean(pic), (el) => el.child(pic))
      .child(div().flex_none().truncate().max_w(260).font_medium().text_color(t.foreground).child(name))
      .child(div().flex_shrink(1).min_w(0).truncate().text_color(t.dim).child(folder(p.cwd)))
      .when(Boolean(p.branch), (el) => el.child(h_flex().flex_shrink(1).min_w(0).max_w(220).h(18).px(6).gap(4).items_center().rounded(5)
        .bg(t.raised).text_size(11).text_color(t.dim)
        .child(svg("mods/workspace-chrome/git-branch.svg").size(11).flex_none())
        .child(div().truncate().child(p.branch))))
      .child(div().flex_1())
      .when(claude, (el) => el
        .child(this.textButton(t, `ph-fork-${pane}`, FORK_BUFO, "Fork", key("hub.fork"), "Fork this session into a new space", () => run(`hub.fork:${terminal}`)))
        .child(this.textButton(t, `ph-reader-${pane}`, READER_BUFO, "Reader", key("hub.reader"), "Read this session", () => {
          run("pane.focus", { pane });
          run("hub.reader");
        })))
      .when(Boolean(STATUS_BUFO[st]), el => el.child(image(STATUS_BUFO[st]).w(16).h(16).flex_none()))
      .when(st === "blocked", el => el.child(div().flex_none().px(6).h(18).flex().items_center().rounded(5).bg(t.blocked + "26").text_size(10.5).font_semibold().text_color(t.blocked).child("Needs you")))
      .child(this.button(t, `ph-r-${pane}`, "split-right", "Split right", key("pane.split:right"), "pane.split", { direction: "right", pane }))
      .child(this.button(t, `ph-d-${pane}`, "split-down", "Split down", key("pane.split:down"), "pane.split", { direction: "down", pane }))
      .child(this.button(t, `ph-z-${pane}`, p.zoomed ? "unzoom" : "zoom", p.zoomed ? "Unzoom" : "Zoom", key("pane.zoom"), "pane.zoom", { pane }))
      .child(this.button(t, `ph-x-${pane}`, "close", "Close pane", key("pane.close"), "pane.close", { pane }));
  }
}
