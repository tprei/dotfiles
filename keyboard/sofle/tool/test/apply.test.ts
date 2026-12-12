import { expect, test } from "bun:test";
import { writeChanges } from "../src/apply";
import type { Device } from "../src/device";
import type { BindingChange } from "../src/diff";

const binding = { behaviorId: 3, param1: 0x00070004, param2: 0 };
const changes: BindingChange[] = [18, 19, 20].map((keyPosition) => ({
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

  expect(calls).toEqual(["set 1/18", "set 1/19", "set 1/20", "save"]);
});

test("a rejected binding stops the writes and discards without saving", async () => {
  const { device, calls } = fakeDevice({ set: 19 });

  await expect(writeChanges(device, changes)).rejects.toThrow("rejected key 19");
  expect(calls).toEqual(["set 1/18", "set 1/19", "discard"]);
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
