import { formatBinding, parseBinding } from "./codec";
import type { Device, DeviceState } from "./device";
import { diffLayers, type BindingChange } from "./diff";
import { parseKeymap } from "./keymap-file";

export type ApplyResult =
  | { readonly outcome: "matches"; readonly state: DeviceState }
  | { readonly outcome: "dry-run"; readonly state: DeviceState; readonly changes: BindingChange[] }
  | {
      readonly outcome: "applied";
      readonly state: DeviceState;
      readonly changes: BindingChange[];
      readonly backupPath: string;
    }
  | {
      readonly outcome: "unverified";
      readonly state: DeviceState;
      readonly remaining: BindingChange[];
      readonly backupPath: string;
    };

export function compareKeymap(state: DeviceState, source: string): BindingChange[] {
  const stored = state.layers.map((layer) => ({
    ...layer,
    bindings: layer.bindings.map((binding) => parseBinding(formatBinding(binding, state.behaviors), state.behaviors)),
  }));
  return diffLayers(stored, parseKeymap(source, state.behaviors));
}

export async function applyKeymap(
  device: Device,
  source: string,
  write: boolean,
  backUp: (state: DeviceState) => Promise<string>,
): Promise<ApplyResult> {
  const before = await device.read();
  const changes = compareKeymap(before, source);
  if (changes.length === 0) {
    return { outcome: "matches", state: before };
  }
  if (!write) {
    return { outcome: "dry-run", state: before, changes };
  }
  const backupPath = await backUp(before);
  await writeChanges(device, changes);
  const after = await device.read();
  const remaining = compareKeymap(after, source);
  if (remaining.length > 0) {
    return { outcome: "unverified", state: after, remaining, backupPath };
  }
  return { outcome: "applied", state: after, changes, backupPath };
}

export async function writeChanges(device: Device, changes: readonly BindingChange[]): Promise<void> {
  try {
    for (const change of changes) {
      await device.setBinding(change.layerId, change.keyPosition, change.to);
    }
    await device.save();
  } catch (error) {
    const reason = error instanceof Error ? error.message : String(error);
    try {
      await device.discard();
    } catch (discardError) {
      const detail = discardError instanceof Error ? discardError.message : String(discardError);
      throw new Error(
        `${reason}\nDiscarding the unsaved changes also failed (${detail}). They may still be active: replug the left half or discard them in ZMK Studio.`,
        { cause: error },
      );
    }
    throw new Error(
      `${reason}\nThe unsaved changes were discarded. Run \`just sofle-diff\` to confirm the keyboard's state.`,
      { cause: error },
    );
  }
}
