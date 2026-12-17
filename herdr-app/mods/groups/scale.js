export const SCALE = 1.12;

export const scaled = (n, factor = SCALE) => Math.round(n * factor * 2) / 2;

export const sizer = (rail) => (rail ? (n) => n : (n) => scaled(n));
