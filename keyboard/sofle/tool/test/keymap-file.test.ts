import { expect, test } from "bun:test";
import { readFileSync } from "node:fs";
import { join } from "node:path";
import type { Behavior, Layer } from "../src/codec";
import { formatKeymap, parseKeymap } from "../src/keymap-file";

const device: { behaviors: Behavior[]; keymap: { layers: Layer[] } } = JSON.parse(
  readFileSync(join(import.meta.dir, "fixtures", "device.json"), "utf8"),
);
const stored = readFileSync(join(import.meta.dir, "fixtures", "sofle.keymap"), "utf8");
const vendor = readFileSync(join(import.meta.dir, "..", "..", "vendor", "sofle.keymap"), "utf8");

test("a keyboard dump survives writing and reading the keymap file", () => {
  const text = formatKeymap(device.keymap.layers, device.behaviors);

  expect(text).toBe(stored);
  expect(parseKeymap(text, device.behaviors)).toEqual(device.keymap.layers);
});

test("the vendor keymap parses into its four layers", () => {
  const layers = parseKeymap(vendor, device.behaviors);

  expect(layers.map((layer) => layer.name)).toEqual(["default", "lower", "raise", "adjust"]);
  expect(layers.map((layer) => layer.bindings.length)).toEqual([60, 60, 60, 60]);
});

test("encoder bindings listed before the key bindings are not read as keys", () => {
  const reordered = stored.replace(
    "            bindings = <",
    "            sensor-bindings = <&inc_dec_kp C_VOL_UP C_VOL_DN>;\n            bindings = <",
  );

  expect(parseKeymap(reordered, device.behaviors)).toEqual(device.keymap.layers);
});

test("a layer with a missing binding is rejected by name", () => {
  const short = stored.replace("&kp ESC", "");

  expect(() => parseKeymap(short, device.behaviors)).toThrow('layer "default" has 59 bindings');
});
