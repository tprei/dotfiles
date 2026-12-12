import { mkdir } from "node:fs/promises";
import { homedir } from "node:os";
import { join, resolve } from "node:path";
import { parseArgs } from "node:util";
import { applyKeymap, compareKeymap } from "./apply";
import type { Behavior } from "./codec";
import { findPort, openDevice, type Device, type DeviceState } from "./device";
import { formatChange, type BindingChange } from "./diff";
import { formatKeymap } from "./keymap-file";

const KEYBOARD_DIR = resolve(import.meta.dir, "..", "..");
const DEFAULT_KEYMAP = join(KEYBOARD_DIR, "sofle.keymap");
const USAGE = [
  "usage: bun src/cli.ts dump  [--port COMn] [--dir DIR]",
  "       bun src/cli.ts diff  [--port COMn] [--file PATH]",
  "       bun src/cli.ts apply [--port COMn] [--file PATH] [--yes]",
].join("\n");

type DumpCommand = { readonly name: "dump"; readonly port: string | undefined; readonly dir: string | undefined };
type DiffCommand = { readonly name: "diff"; readonly port: string | undefined; readonly file: string | undefined };
type ApplyCommand = {
  readonly name: "apply";
  readonly port: string | undefined;
  readonly file: string | undefined;
  readonly yes: boolean;
};
type Command = DumpCommand | DiffCommand | ApplyCommand;

function parseCommand(argv: string[]): Command {
  const [name, ...args] = argv;
  if (name === "dump") {
    const { values } = parseArgs({
      args,
      allowPositionals: false,
      strict: true,
      options: { port: { type: "string" }, dir: { type: "string" } },
    });
    return { name, port: values.port, dir: values.dir };
  }
  if (name === "diff") {
    const { values } = parseArgs({
      args,
      allowPositionals: false,
      strict: true,
      options: { port: { type: "string" }, file: { type: "string" } },
    });
    return { name, port: values.port, file: values.file };
  }
  if (name === "apply") {
    const { values } = parseArgs({
      args,
      allowPositionals: false,
      strict: true,
      options: { port: { type: "string" }, file: { type: "string" }, yes: { type: "boolean", default: false } },
    });
    return { name, port: values.port, file: values.file, yes: values.yes };
  }
  throw new Error(name === undefined ? "missing command" : `unknown command "${name}"`);
}

async function connect(port: string | undefined): Promise<Device> {
  return openDevice(port ?? (await findPort()));
}

function printChanges(changes: readonly BindingChange[], behaviors: Behavior[]): void {
  for (const change of changes) {
    console.log(formatChange(change, behaviors));
  }
}

function timestamp(date: Date): string {
  const pad = (value: number): string => value.toString().padStart(2, "0");
  const day = `${date.getFullYear()}${pad(date.getMonth() + 1)}${pad(date.getDate())}`;
  const time = `${pad(date.getHours())}${pad(date.getMinutes())}${pad(date.getSeconds())}`;
  return `${day}-${time}`;
}

async function writeBackup(state: DeviceState): Promise<string> {
  const stateHome = process.env.XDG_STATE_HOME || join(homedir(), ".local", "state");
  const dir = join(stateHome, "sofle");
  await mkdir(dir, { recursive: true });
  const path = join(dir, `backup-${timestamp(new Date())}.keymap`);
  await Bun.write(path, formatKeymap(state.layers, state.behaviors));
  console.log(`Backup written to ${path}.`);
  return path;
}

async function runDump(command: DumpCommand): Promise<void> {
  const dir = resolve(command.dir ?? KEYBOARD_DIR);
  const keymapPath = join(dir, "sofle.keymap");
  const layoutPath = join(dir, "physical-layout.json");
  const device = await connect(command.port);
  try {
    const state = await device.read();
    await Bun.write(keymapPath, formatKeymap(state.layers, state.behaviors));
    await Bun.write(layoutPath, `${JSON.stringify(state.physicalLayout, null, 2)}\n`);
    const layerNames = state.layers.map((layer) => layer.name).join(", ");
    console.log(`Dumped ${state.deviceName} (layers: ${layerNames}) to ${keymapPath} and ${layoutPath}.`);
  } finally {
    await device.close();
  }
}

async function runDiff(command: DiffCommand): Promise<void> {
  const file = resolve(command.file ?? DEFAULT_KEYMAP);
  const source = await Bun.file(file).text();
  const device = await connect(command.port);
  try {
    const state = await device.read();
    const changes = compareKeymap(state, source);
    if (changes.length === 0) {
      console.log(`Keyboard matches ${file}.`);
      return;
    }
    printChanges(changes, state.behaviors);
    process.exitCode = 1;
  } finally {
    await device.close();
  }
}

async function runApply(command: ApplyCommand): Promise<void> {
  const file = resolve(command.file ?? DEFAULT_KEYMAP);
  const source = await Bun.file(file).text();
  const device = await connect(command.port);
  try {
    const result = await applyKeymap(device, source, command.yes, writeBackup);
    switch (result.outcome) {
      case "matches":
        console.log(`Keyboard already matches ${file}.`);
        return;
      case "dry-run":
        printChanges(result.changes, result.state.behaviors);
        console.log(`Dry run. Re-run with --yes to write ${result.changes.length} binding(s) to the keyboard.`);
        return;
      case "unverified":
        printChanges(result.remaining, result.state.behaviors);
        console.log(`Verification failed. Backup: ${result.backupPath}.`);
        process.exitCode = 1;
        return;
      case "applied":
        console.log(`Applied ${result.changes.length} binding(s). Backup: ${result.backupPath}.`);
        if (file === DEFAULT_KEYMAP) {
          await Bun.write(file, formatKeymap(result.state.layers, result.state.behaviors));
          console.log(`Rewrote ${file} in canonical form.`);
        } else {
          console.log(`${DEFAULT_KEYMAP} still describes the previous keymap.`);
          console.log("`just sofle-dump` records this one and overwrites that file: commit or stash edits to it first.");
        }
        return;
    }
  } finally {
    await device.close();
  }
}

async function main(): Promise<void> {
  let command: Command;
  try {
    command = parseCommand(process.argv.slice(2));
  } catch (error) {
    console.error(`sofle: ${error instanceof Error ? error.message : String(error)}`);
    console.error(USAGE);
    process.exitCode = 2;
    return;
  }
  switch (command.name) {
    case "dump":
      return runDump(command);
    case "diff":
      return runDiff(command);
    case "apply":
      return runApply(command);
  }
}

main().catch((error: unknown) => {
  console.error(`sofle: ${error instanceof Error ? error.message : String(error)}`);
  process.exitCode = 2;
});
