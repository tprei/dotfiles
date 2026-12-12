import { expect, test } from "bun:test";
import { readFileSync } from "node:fs";
import { join } from "node:path";
import type { Behavior, Layer } from "../src/codec";
import { diffLayers, formatChange } from "../src/diff";
import { parseKeymap } from "../src/keymap-file";

const device: { behaviors: Behavior[]; keymap: { layers: Layer[] } } = JSON.parse(
  readFileSync(join(import.meta.dir, "fixtures", "device.json"), "utf8"),
);
const vendor = parseKeymap(
  readFileSync(join(import.meta.dir, "..", "..", "vendor", "sofle.keymap"), "utf8"),
  device.behaviors,
);

test("the keyboard differs from the vendor keymap in six default-layer keys", () => {
  const changes = diffLayers(vendor, device.keymap.layers);

  expect(changes.map((change) => change.layerName)).toEqual(Array(6).fill("default"));
  expect(changes.map((change) => change.keyPosition)).toEqual([0, 11, 12, 24, 54, 55]);
  const thumb = changes.find((change) => change.keyPosition === 54);
  expect(thumb === undefined ? "" : formatChange(thumb, device.behaviors)).toContain("&kp RET -> &kp SPACE");
});

test("renamed layers are refused", () => {
  const renamed = device.keymap.layers.map((layer) => (layer.id === 1 ? { ...layer, name: "symbols" } : layer));

  expect(() => diffLayers(device.keymap.layers, renamed)).toThrow("just sofle-dump");
});
