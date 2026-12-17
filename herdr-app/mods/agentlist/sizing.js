import { px } from "./scale.js";

export const HEIGHT = { top: px(41), header: px(30), row: px(30), sub: px(26), empty: px(56), pad: px(6), rail: 26, railFoot: 28 };
export const SHARE = 0.4;
export const MIN = 90;

const FOLDED_BY_DEFAULT = new Set(["sec-1"]);

export function readFolds(text) {
  try {
    const saved = JSON.parse(text ?? "{}");
    return saved && typeof saved === "object" && !Array.isArray(saved) ? saved : {};
  } catch {
    return {};
  }
}

export function sectionFolded(saved, id) {
  return typeof saved?.[id] === "boolean" ? saved[id] : FOLDED_BY_DEFAULT.has(id);
}

export function contentHeight({ rail, rows = 0, headers = 0, subs = 0, empty = false }) {
  if (rail) return rows * HEIGHT.rail + HEIGHT.railFoot;
  return HEIGHT.top + (empty ? HEIGHT.empty : headers * HEIGHT.header + rows * HEIGHT.row + subs * HEIGHT.sub) + HEIGHT.pad;
}

export function fitHeight(content, sidebar) {
  const cap = sidebar > 0 ? Math.max(MIN, Math.floor(sidebar * SHARE)) : Infinity;
  return Math.round(Math.max(MIN, Math.min(content, cap)));
}
