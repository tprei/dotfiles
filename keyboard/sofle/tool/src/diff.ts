import { formatBinding, type Behavior, type Binding, type Layer } from "./codec";
import { SOFLE_ROWS } from "./keymap-file";

export type BindingChange = {
  readonly layerId: number;
  readonly layerIndex: number;
  readonly layerName: string;
  readonly keyPosition: number;
  readonly row: number;
  readonly column: number;
  readonly from: Binding;
  readonly to: Binding;
};

const RUN_DUMP = "This tool does not add, remove, rename, or reorder layers; run `just sofle-dump` first.";

function gridPosition(keyPosition: number): { row: number; column: number } {
  let offset = 0;
  for (const [index, size] of SOFLE_ROWS.entries()) {
    if (keyPosition < offset + size) {
      return { row: index + 1, column: keyPosition - offset + 1 };
    }
    offset += size;
  }
  throw new Error(`key position ${keyPosition} is outside the Sofle's 60 keys`);
}

export function diffLayers(from: readonly Layer[], to: readonly Layer[]): BindingChange[] {
  if (from.length !== to.length) {
    throw new Error(`The keyboard has ${from.length} layers and the file has ${to.length}. ${RUN_DUMP}`);
  }
  const changes: BindingChange[] = [];
  for (const [layerIndex, source] of from.entries()) {
    const target = to[layerIndex];
    if (target === undefined || target.name !== source.name) {
      throw new Error(
        `Layer ${layerIndex} is "${source.name}" on the keyboard and "${target?.name}" in the file. ${RUN_DUMP}`,
      );
    }
    if (target.bindings.length !== source.bindings.length) {
      throw new Error(`Layer "${source.name}" has a different number of keys on the keyboard. ${RUN_DUMP}`);
    }
    for (const [keyPosition, before] of source.bindings.entries()) {
      const after = target.bindings[keyPosition];
      if (
        after !== undefined &&
        (after.behaviorId !== before.behaviorId || after.param1 !== before.param1 || after.param2 !== before.param2)
      ) {
        changes.push({
          layerId: source.id,
          layerIndex,
          layerName: source.name,
          keyPosition,
          ...gridPosition(keyPosition),
          from: before,
          to: after,
        });
      }
    }
  }
  return changes;
}

export function formatChange(change: BindingChange, behaviors: readonly Behavior[]): string {
  const where = `row ${change.row} col ${change.column} (key ${change.keyPosition})`;
  const what = `${formatBinding(change.from, behaviors)} -> ${formatBinding(change.to, behaviors)}`;
  return `${change.layerName.padEnd(8)}${where}   ${what}`;
}
