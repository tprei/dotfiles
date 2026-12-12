import { expect, test } from "bun:test";
import { readFileSync } from "node:fs";
import { join } from "node:path";
import { applyKeymap, writeChanges } from "../src/apply";
import type { Behavior, Binding, Layer } from "../src/codec";
import type { Device, DeviceState } from "../src/device";
import type { BindingChange } from "../src/diff";
import { formatKeymap, parseKeymap } from "../src/keymap-file";

const fixture: { behaviors: Behavior[]; keymap: { layers: Layer[] } } = JSON.parse(
  readFileSync(join(import.meta.dir, "fixtures", "device.json"), "utf8"),
);
const stored = readFileSync(join(import.meta.dir, "fixtures", "sofle.keymap"), "utf8");
const vendor = readFileSync(join(import.meta.dir, "..", "..", "vendor", "sofle.keymap"), "utf8");

function fakeKeyboard(dropKey?: number): {
  device: Device;
  calls: string[];
  backUp: (state: DeviceState) => Promise<string>;
  backups: string[];
} {
  const layers = fixture.keymap.layers.map((layer, index) => ({
    id: 10 + index,
    name: layer.name,
    bindings: [...layer.bindings],
  }));
  const calls: string[] = [];
  const backups: string[] = [];
  const device: Device = {
    async read() {
      return {
        deviceName: "Sofle",
        behaviors: fixture.behaviors,
        layers: layers.map((layer) => ({ ...layer, bindings: [...layer.bindings] })),
        physicalLayout: { name: "sofle", keys: [] },
      };
    },
    async setBinding(layerId: number, keyPosition: number, value: Binding) {
      calls.push(`set ${layerId}/${keyPosition}`);
      const layer = layers.find((candidate) => candidate.id === layerId);
      if (layer === undefined) {
        throw new Error(`no layer with id ${layerId}`);
      }
      if (keyPosition !== dropKey) {
        layer.bindings[keyPosition] = value;
      }
    },
    async save() {
      calls.push("save");
    },
    async discard() {
      calls.push("discard");
    },
    async close() {},
  };
  const backUp = async (state: DeviceState): Promise<string> => {
    calls.push("backup");
    backups.push(formatKeymap(state.layers, state.behaviors));
    return "backup.keymap";
  };
  return { device, calls, backUp, backups };
}

test("a keyboard that already holds the file is left untouched", async () => {
  const { device, calls, backUp } = fakeKeyboard();

  const result = await applyKeymap(device, stored, true, backUp);

  expect(result.outcome).toBe("matches");
  expect(calls).toEqual([]);
});

test("a dry run lists the changes without backing up or writing", async () => {
  const { device, calls, backUp } = fakeKeyboard();

  const result = await applyKeymap(device, vendor, false, backUp);

  expect(result.outcome === "dry-run" ? result.changes.map((change) => change.keyPosition) : []).toEqual([
    0, 11, 12, 24, 54, 55,
  ]);
  expect(calls).toEqual([]);
});

test("applying backs up the old keymap, writes to the layer's id, and returns the keymap read back", async () => {
  const { device, calls, backUp, backups } = fakeKeyboard();

  const result = await applyKeymap(device, vendor, true, backUp);

  expect(result.outcome).toBe("applied");
  expect(calls).toEqual(["backup", "set 10/0", "set 10/11", "set 10/12", "set 10/24", "set 10/54", "set 10/55", "save"]);
  expect(backups).toEqual([stored]);
  expect(result.state.layers.map((layer) => layer.bindings)).toEqual(
    parseKeymap(vendor, fixture.behaviors).map((layer) => layer.bindings),
  );
});

test("a binding the keyboard did not keep is reported as unverified", async () => {
  const { device, backUp } = fakeKeyboard(54);

  const result = await applyKeymap(device, vendor, true, backUp);

  expect(result.outcome === "unverified" ? result.remaining.map((change) => change.keyPosition) : []).toEqual([54]);
});

const binding = { behaviorId: 3, param1: 0x00070004, param2: 0 };
const changes: BindingChange[] = [18, 19, 20].map((keyPosition) => ({
  layerId: 7,
  layerIndex: 1,
  layerName: "lower",
  keyPosition,
  row: 2,
  column: keyPosition - 11,
  from: binding,
  to: { ...binding, param1: binding.param1 + keyPosition },
}));

function fakeDevice(failAt: { set?: number; save?: boolean; discard?: boolean }): { device: Device; calls: string[] } {
  const calls: string[] = [];
  const device: Device = {
    async read() {
      throw new Error("read is not part of the write sequence");
    },
    async setBinding(layerId, keyPosition) {
      calls.push(`set ${layerId}/${keyPosition}`);
      if (failAt.set === keyPosition) {
        throw new Error(`rejected key ${keyPosition}`);
      }
    },
    async save() {
      calls.push("save");
      if (failAt.save === true) {
        throw new Error("did not save");
      }
    },
    async discard() {
      calls.push("discard");
      if (failAt.discard === true) {
        throw new Error("did not discard");
      }
    },
    async close() {},
  };
  return { device, calls };
}

test("changes are written in order and then saved once", async () => {
  const { device, calls } = fakeDevice({});

  await writeChanges(device, changes);

  expect(calls).toEqual(["set 7/18", "set 7/19", "set 7/20", "save"]);
});

test("a rejected binding stops the writes and discards without saving", async () => {
  const { device, calls } = fakeDevice({ set: 19 });

  await expect(writeChanges(device, changes)).rejects.toThrow("rejected key 19");
  expect(calls).toEqual(["set 7/18", "set 7/19", "discard"]);
});

test("a failed save discards the bindings already written", async () => {
  const { device, calls } = fakeDevice({ save: true });

  await expect(writeChanges(device, changes)).rejects.toThrow("did not save");
  expect(calls.slice(-2)).toEqual(["save", "discard"]);
});

test("a failed discard warns that unsaved changes may still be active", async () => {
  const { device } = fakeDevice({ set: 18, discard: true });

  await expect(writeChanges(device, changes)).rejects.toThrow("may still be active");
});
