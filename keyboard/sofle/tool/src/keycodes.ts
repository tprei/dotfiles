const KEYBOARD_PAGE = 0x07;
const CONSUMER_PAGE = 0x0c;
const LEFT_SHIFT = 0x02;

const MODIFIERS: readonly (readonly [string, number])[] = [
  ["LC", 0x01],
  ["LS", 0x02],
  ["LA", 0x04],
  ["LG", 0x08],
  ["RC", 0x10],
  ["RS", 0x20],
  ["RA", 0x40],
  ["RG", 0x80],
];

const KEYBOARD_KEYS: readonly (readonly [string, number])[] = [
  ["RET", 0x28],
  ["ESC", 0x29],
  ["BSPC", 0x2a],
  ["TAB", 0x2b],
  ["SPACE", 0x2c],
  ["MINUS", 0x2d],
  ["EQUAL", 0x2e],
  ["LBKT", 0x2f],
  ["RBKT", 0x30],
  ["BSLH", 0x31],
  ["NUHS", 0x32],
  ["SEMI", 0x33],
  ["SQT", 0x34],
  ["GRAVE", 0x35],
  ["COMMA", 0x36],
  ["DOT", 0x37],
  ["FSLH", 0x38],
  ["CAPS", 0x39],
  ["PSCRN", 0x46],
  ["SLCK", 0x47],
  ["PAUSE_BREAK", 0x48],
  ["INS", 0x49],
  ["HOME", 0x4a],
  ["PG_UP", 0x4b],
  ["DEL", 0x4c],
  ["END", 0x4d],
  ["PG_DN", 0x4e],
  ["RIGHT", 0x4f],
  ["LEFT", 0x50],
  ["DOWN", 0x51],
  ["UP", 0x52],
  ["NUBS", 0x64],
  ["K_APP", 0x65],
  ["K_UNDO", 0x7a],
  ["K_CUT", 0x7b],
  ["K_COPY", 0x7c],
  ["K_PASTE", 0x7d],
  ["LCTRL", 0xe0],
  ["LSHFT", 0xe1],
  ["LALT", 0xe2],
  ["LGUI", 0xe3],
  ["RCTRL", 0xe4],
  ["RSHFT", 0xe5],
  ["RALT", 0xe6],
  ["RGUI", 0xe7],
];

const CONSUMER_KEYS: readonly (readonly [string, number])[] = [
  ["C_BRI_UP", 0x6f],
  ["C_BRI_DN", 0x70],
  ["C_NEXT", 0xb5],
  ["C_PREV", 0xb6],
  ["C_STOP", 0xb7],
  ["C_PP", 0xcd],
  ["C_MUTE", 0xe2],
  ["C_VOL_UP", 0xe9],
  ["C_VOL_DN", 0xea],
];

const SHIFTED: readonly (readonly [string, string])[] = [
  ["EXCL", "N1"],
  ["AT", "N2"],
  ["HASH", "N3"],
  ["DLLR", "N4"],
  ["PRCNT", "N5"],
  ["CARET", "N6"],
  ["AMPS", "N7"],
  ["ASTRK", "N8"],
  ["LPAR", "N9"],
  ["RPAR", "N0"],
  ["UNDER", "MINUS"],
  ["PLUS", "EQUAL"],
  ["LBRC", "LBKT"],
  ["RBRC", "RBKT"],
  ["PIPE", "BSLH"],
  ["COLON", "SEMI"],
  ["DQT", "SQT"],
  ["TILDE", "GRAVE"],
  ["LT", "COMMA"],
  ["GT", "DOT"],
  ["QMARK", "FSLH"],
];

const ALIASES: readonly (readonly [string, string])[] = [
  ["CLCK", "CAPS"],
  ["CAPSLOCK", "CAPS"],
  ["K_CMENU", "K_APP"],
  ["K_CONTEXT_MENU", "K_APP"],
  ["K_APPLICATION", "K_APP"],
  ["ENTER", "RET"],
  ["RETURN", "RET"],
  ["ESCAPE", "ESC"],
  ["BACKSPACE", "BSPC"],
  ["DELETE", "DEL"],
  ["STAR", "ASTRK"],
  ["ASTERISK", "ASTRK"],
  ["DOLLAR", "DLLR"],
  ["PERCENT", "PRCNT"],
  ["AMPERSAND", "AMPS"],
  ["UNDERSCORE", "UNDER"],
  ["APOS", "SQT"],
  ["SINGLE_QUOTE", "SQT"],
  ["DOUBLE_QUOTES", "DQT"],
  ["BACKSLASH", "BSLH"],
  ["SLASH", "FSLH"],
  ["PERIOD", "DOT"],
  ["SEMICOLON", "SEMI"],
  ["LSHIFT", "LSHFT"],
  ["RSHIFT", "RSHFT"],
  ["LCTL", "LCTRL"],
  ["RCTL", "RCTRL"],
  ["LWIN", "LGUI"],
  ["LCMD", "LGUI"],
  ["RWIN", "RGUI"],
  ["RCMD", "RGUI"],
  ["PAGE_UP", "PG_UP"],
  ["PAGE_DOWN", "PG_DN"],
];

function usage(page: number, id: number): number {
  return (page << 16) | id;
}

function range(prefix: string, first: number, count: number, id: number): [string, number][] {
  return Array.from({ length: count }, (_, index) => [`${prefix}${first + index}`, id + index]);
}

const USAGE_BY_NAME = new Map<string, number>([
  ...Array.from({ length: 26 }, (_, index): [string, number] => [
    String.fromCharCode(65 + index),
    usage(KEYBOARD_PAGE, 0x04 + index),
  ]),
  ...range("N", 1, 9, 0x1e).map(([name, id]): [string, number] => [name, usage(KEYBOARD_PAGE, id)]),
  ["N0", usage(KEYBOARD_PAGE, 0x27)],
  ...range("F", 1, 12, 0x3a).map(([name, id]): [string, number] => [name, usage(KEYBOARD_PAGE, id)]),
  ...range("F", 13, 12, 0x68).map(([name, id]): [string, number] => [name, usage(KEYBOARD_PAGE, id)]),
  ...KEYBOARD_KEYS.map(([name, id]): [string, number] => [name, usage(KEYBOARD_PAGE, id)]),
  ...CONSUMER_KEYS.map(([name, id]): [string, number] => [name, usage(CONSUMER_PAGE, id)]),
]);
const NAME_BY_USAGE = new Map([...USAGE_BY_NAME].map(([name, value]) => [value, name]));
const BASE_BY_SHIFTED = new Map(SHIFTED);
const SHIFTED_BY_BASE = new Map(SHIFTED.map(([shifted, base]) => [base, shifted]));
const CANONICAL_BY_ALIAS = new Map(ALIASES);
const BIT_BY_MODIFIER = new Map(MODIFIERS);

function withModifier(param: number, bit: number): number {
  return (param | (bit << 24)) >>> 0;
}

export function formatKey(param: number): string {
  const modifiers = (param >>> 24) & 0xff;
  const name = NAME_BY_USAGE.get(param & 0x00ffffff);
  if (name === undefined) {
    return `0x${(param >>> 0).toString(16).toUpperCase().padStart(8, "0")}`;
  }
  const shifted = SHIFTED_BY_BASE.get(name);
  if (modifiers === LEFT_SHIFT && shifted !== undefined) {
    return shifted;
  }
  return MODIFIERS.toReversed().reduce(
    (text, [wrapper, bit]) => ((modifiers & bit) === 0 ? text : `${wrapper}(${text})`),
    name,
  );
}

export function parseKey(name: string): number {
  if (/^0x[0-9a-fA-F]{1,8}$/.test(name)) {
    return Number.parseInt(name.slice(2), 16);
  }
  const wrapped = /^([LR][CSAG])\((.+)\)$/.exec(name);
  const bit = wrapped?.[1] === undefined ? undefined : BIT_BY_MODIFIER.get(wrapped[1]);
  if (bit !== undefined && wrapped?.[2] !== undefined) {
    return withModifier(parseKey(wrapped[2]), bit);
  }
  const canonical = CANONICAL_BY_ALIAS.get(name) ?? name;
  const base = BASE_BY_SHIFTED.get(canonical);
  const value = USAGE_BY_NAME.get(base ?? canonical);
  if (value === undefined) {
    throw new Error(`unknown key "${name}"`);
  }
  return base === undefined ? value : withModifier(value, LEFT_SHIFT);
}
