import { div } from "gpui-kit";
import { h_flex } from "gpui-base";
import { exec } from "herdr";

const PR_COLOR = { open: "ansi2", draft: "dim", merged: "ansi5", closed: "ansi1" };
const CI_MARK = { pass: ["✓", "ansi2"], fail: ["✗", "ansi1"], running: ["●", "ansi3"], stopped: ["–", "dim"], unknown: ["?", "dim"] };

export function prPill(t, id, pr, scale = 1) {
  if (!pr?.number) return null;
  const s = (n) => Math.round(n * scale * 2) / 2;
  const color = t[PR_COLOR[pr.state]] ?? t.dim;
  const ci = CI_MARK[pr.ci];
  const ciColor = ci && t[ci[1]];
  const open = (url) => (_e, cx) => {
    cx.stop_propagation();
    if (url) exec("open", [url]).catch(() => {});
  };
  return h_flex().flex_none().h(s(18)).items_center().rounded(s(5)).border_1().border_color(color + "59").bg(color + "1f").overflow_hidden().text_size(s(10.5))
    .child(h_flex().id(`pr-${id}`).h(s(16)).pl(s(5)).pr(s(4)).gap(s(2)).items_center().font_medium().text_color(color).cursor_pointer()
      .hover((el) => el.bg(color + "45")).tooltip(`Open PR #${pr.number} (${pr.state})`).on_click(open(pr.url))
      .child(`#${pr.number}`)
      .child(div().text_size(s(9)).opacity(0.8).child("↗")))
    .when(Boolean(ci), (el) => el
      .child(div().w(1).h(s(16)).flex_none().bg(color + "59"))
      .child(div().id(`ci-${id}`).h(s(16)).px(s(4)).flex().items_center().font_bold().text_color(ciColor).cursor_pointer()
        .hover((d) => d.bg(ciColor + "33")).tooltip(`Open CI (${pr.ci})`).on_click(open(pr.ciUrl ?? pr.url))
        .when(pr.ci === "running", (d) => d.loop("opacity", { from: 0.35, to: 1, period: 1400 }))
        .child(ci[0])));
}
