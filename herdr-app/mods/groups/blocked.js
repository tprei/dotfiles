import { div } from "gpui-kit";
import * as S from "./sidebar.js";
import { scaled as z } from "./scale.js";

export function needsLook(el, t, status, active) {
  if (!S.isBlocked(status)) return el;
  return el.relative().bg(t.blocked + (active ? "40" : "2e"))
    .child(div().absolute().left(0).top(0).bottom(0).w(3).rounded(1.5).bg(t.blocked)
      .loop("opacity", { from: 0.5, to: 1, period: 1600 }));
}

export function chip(t, id, text, tip) {
  return div().id(id).flex_none().h(z(18)).px(z(6)).flex().items_center().rounded(z(5)).bg(t.blocked)
    .text_size(z(10.5)).font_semibold().text_color(S.inkFor(t.blocked, [t.background, t.foreground]))
    .when(Boolean(tip), (el) => el.tooltip(tip))
    .child(text);
}

export const waitChip = (t, id, since, now, tip) => chip(t, id, S.waitText(since, now), tip);
