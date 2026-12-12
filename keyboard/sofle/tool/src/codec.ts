import { formatKey, parseKey } from "./keycodes";

export type Binding = { readonly behaviorId: number; readonly param1: number; readonly param2: number };
export type Behavior = { readonly id: number; readonly displayName: string };
export type Layer = { readonly id: number; readonly name: string; readonly bindings: readonly Binding[] };

type ParameterKind = "key" | "layer";
type BehaviorSpec =
  | { readonly reference: string; readonly parameters: readonly ParameterKind[] }
  | {
      readonly reference: string;
      readonly commands: readonly (readonly [string, number])[];
      readonly numbered: readonly string[];
    };

const SPECS: Readonly<Record<string, BehaviorSpec>> = {
  "Key Press": { reference: "kp", parameters: ["key"] },
  "Momentary Layer": { reference: "mo", parameters: ["layer"] },
  Transparent: { reference: "trans", parameters: [] },
  None: { reference: "none", parameters: [] },
  "Layer-Tap": { reference: "lt", parameters: ["layer", "key"] },
  "Mod-Tap": { reference: "mt", parameters: ["key", "key"] },
  "Sticky Key": { reference: "sk", parameters: ["key"] },
  "Sticky Layer": { reference: "sl", parameters: ["layer"] },
  "To Layer": { reference: "to", parameters: ["layer"] },
  "Toggle Layer": { reference: "tog", parameters: ["layer"] },
  "Key Toggle": { reference: "kt", parameters: ["key"] },
  "Caps Word": { reference: "caps_word", parameters: [] },
  "Key Repeat": { reference: "key_repeat", parameters: [] },
  "Grave/Escape": { reference: "gresc", parameters: [] },
  Bootloader: { reference: "bootloader", parameters: [] },
  Reset: { reference: "sys_reset", parameters: [] },
  "Studio Unlock": { reference: "studio_unlock", parameters: [] },
  Bluetooth: {
    reference: "bt",
    commands: [
      ["BT_CLR", 0],
      ["BT_NXT", 1],
      ["BT_PRV", 2],
      ["BT_SEL", 3],
      ["BT_CLR_ALL", 4],
      ["BT_DISC", 5],
    ],
    numbered: ["BT_SEL", "BT_DISC"],
  },
  "Output Selection": {
    reference: "out",
    commands: [
      ["OUT_TOG", 0],
      ["OUT_USB", 1],
      ["OUT_BLE", 2],
    ],
    numbered: [],
  },
  "External Power": {
    reference: "ext_power",
    commands: [
      ["EP_OFF", 0],
      ["EP_ON", 1],
      ["EP_TOG", 2],
    ],
    numbered: [],
  },
  Underglow: {
    reference: "rgb_ug",
    commands: [
      ["RGB_TOG", 0],
      ["RGB_ON", 1],
      ["RGB_OFF", 2],
      ["RGB_HUI", 3],
      ["RGB_HUD", 4],
      ["RGB_SAI", 5],
      ["RGB_SAD", 6],
      ["RGB_BRI", 7],
      ["RGB_BRD", 8],
      ["RGB_SPI", 9],
      ["RGB_SPD", 10],
      ["RGB_EFF", 11],
      ["RGB_EFR", 12],
    ],
    numbered: [],
  },
};

function parseNumber(text: string, token: string): number {
  if (!/^\d{1,3}$/.test(text) || Number.parseInt(text, 10) > 255) {
    throw new Error(`"${token}": "${text}" is not a number from 0 to 255`);
  }
  return Number.parseInt(text, 10);
}

export function formatBinding(binding: Binding, behaviors: readonly Behavior[]): string {
  const behavior = behaviors.find((candidate) => candidate.id === binding.behaviorId);
  if (behavior === undefined) {
    throw new Error(`unknown behavior id ${binding.behaviorId}`);
  }
  const spec = SPECS[behavior.displayName];
  if (spec === undefined) {
    throw new Error(`unsupported behavior "${behavior.displayName}"`);
  }
  if ("parameters" in spec) {
    const values = [binding.param1, binding.param2];
    const parts = spec.parameters.map((kind, index) => {
      const value = values[index] ?? 0;
      return kind === "key" ? formatKey(value) : String(value);
    });
    return [`&${spec.reference}`, ...parts].join(" ");
  }
  const command = spec.commands.find(([, value]) => value === binding.param1)?.[0];
  if (command === undefined) {
    throw new Error(`unknown &${spec.reference} command ${binding.param1}`);
  }
  return spec.numbered.includes(command)
    ? `&${spec.reference} ${command} ${binding.param2}`
    : `&${spec.reference} ${command}`;
}

export function parseBinding(token: string, behaviors: readonly Behavior[]): Binding {
  const [head, ...args] = token.trim().split(/\s+/);
  const entry = Object.entries(SPECS).find(([, spec]) => `&${spec.reference}` === head);
  if (entry === undefined) {
    throw new Error(`unknown behavior reference in "${token}"`);
  }
  const [displayName, spec] = entry;
  const behavior = behaviors.find((candidate) => candidate.displayName === displayName);
  if (behavior === undefined) {
    throw new Error(`the keyboard has no "${displayName}" behavior, needed by "${token}"`);
  }
  if ("parameters" in spec) {
    if (args.length !== spec.parameters.length) {
      throw new Error(`"${token}" takes ${spec.parameters.length} parameter(s), got ${args.length}`);
    }
    const [param1 = 0, param2 = 0] = spec.parameters.map((kind, index) => {
      const arg = args[index] ?? "";
      return kind === "key" ? parseKey(arg) : parseNumber(arg, token);
    });
    return { behaviorId: behavior.id, param1, param2 };
  }
  const [name = "", ...rest] = args;
  const command = spec.commands.find(([candidate]) => candidate === name)?.[1];
  if (command === undefined) {
    throw new Error(`unknown command in "${token}"`);
  }
  const numbered = spec.numbered.includes(name);
  if (rest.length !== (numbered ? 1 : 0)) {
    throw new Error(`"${token}" takes ${numbered ? 2 : 1} parameter(s), got ${args.length}`);
  }
  return { behaviorId: behavior.id, param1: command, param2: numbered ? parseNumber(rest[0] ?? "", token) : 0 };
}
