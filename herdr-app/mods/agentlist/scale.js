export const SCALE = 1.12;

export function px(n) {
  return Math.round(n * SCALE * 2) / 2;
}
