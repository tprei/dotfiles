import type { Device } from "./device";
import type { BindingChange } from "./diff";

export async function writeChanges(device: Device, changes: readonly BindingChange[]): Promise<void> {
  try {
    for (const change of changes) {
      await device.setBinding(change.layerIndex, change.keyPosition, change.to);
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
