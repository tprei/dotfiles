export const QUICK_MS = 1500;
export const MAX_PILLS = 3;
export const FADE_MS = 220;
export const PILL_H = 26;
export const PILL_GAP = 6;

export const STATUS_BAR_H = 28;
export const STACK_GAP = 8;

export function stackAt(view, width, height, zoom) {
  return {
    x: Math.max(0, Math.round((view.width - width * zoom) / 2)),
    y: Math.max(0, Math.round(view.height - (STATUS_BAR_H + STACK_GAP + height) * zoom)),
  };
}

export function stackHeight(count) {
  return count > 0 ? count * PILL_H + (count - 1) * PILL_GAP : 0;
}

export function isQuick(p) {
  return !p?.action && !p?.body && typeof p?.timeout === "number" && p.timeout <= QUICK_MS;
}

export function pushPill(pills, pill, max = MAX_PILLS) {
  return [...livePills(pills, pill.at), pill].slice(-max);
}

export function livePills(pills, now) {
  return (pills ?? []).filter((p) => p.at + p.timeout > now);
}

export function dropPill(pills, id) {
  return (pills ?? []).filter((p) => p.id !== id);
}

export function loginCommand(body) {
  const m = /^([a-z0-9][a-z0-9_.-]{0,31}) needs login; run hc machine login \1$/.exec(body ?? "");
  return m ? { machine: m[1], command: `hc machine login ${m[1]}` } : null;
}

export function pillWidth(title) {
  return Math.min(420, Math.ceil(String(title ?? "").length * 7.2) + 52);
}
