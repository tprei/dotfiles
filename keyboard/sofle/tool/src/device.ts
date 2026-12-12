import {
  call_rpc,
  create_rpc_connection,
  type Request as RpcRequest,
  type RequestResponse,
} from "@zmkfirmware/zmk-studio-ts-client";
import { LockState } from "@zmkfirmware/zmk-studio-ts-client/core";
import { SetLayerBindingResponse } from "@zmkfirmware/zmk-studio-ts-client/keymap";
import type { Behavior, Binding, Layer } from "./codec";

export type PhysicalKey = { x: number; y: number; width: number; height: number; r: number; rx: number; ry: number };
export type DeviceState = {
  readonly deviceName: string;
  readonly behaviors: Behavior[];
  readonly layers: Layer[];
  readonly physicalLayout: { readonly name: string; readonly keys: PhysicalKey[] };
};
export type Device = {
  read(): Promise<DeviceState>;
  setBinding(layerId: number, keyPosition: number, binding: Binding): Promise<void>;
  save(): Promise<void>;
  discard(): Promise<void>;
  close(): Promise<void>;
};

const RPC_TIMEOUT_MS = 10000;
const EXIT_GRACE_MS = 1000;
const SOFLE_NAME = "Sofle";
const SOFLE_KEY_COUNT = 60;
const WSL_ONLY = "sofle-tool talks to the keyboard through powershell.exe and only runs under WSL.";
const FIND_PORT_SCRIPT =
  "Get-CimInstance Win32_SerialPort | Where-Object { $_.PNPDeviceID -like '*VID_1D50&PID_615E*' } | ForEach-Object { $_.DeviceID }";

function assertWsl(): void {
  if (process.platform !== "linux" || process.env.WSL_DISTRO_NAME === undefined) {
    throw new Error(WSL_ONLY);
  }
}

export async function findPort(): Promise<string> {
  assertWsl();
  const result = await Bun.$`powershell.exe -NoProfile -NonInteractive -Command ${FIND_PORT_SCRIPT}`
    .nothrow()
    .quiet();
  if (result.exitCode !== 0) {
    throw new Error(`powershell.exe failed to list serial ports: ${result.stderr.toString().trim()}`);
  }
  const ports = result.stdout
    .toString()
    .split(/\r?\n/)
    .map((line) => line.trim())
    .filter((line) => line !== "");
  const [port, ...others] = ports;
  if (port === undefined) {
    throw new Error("No ZMK USB serial port found. Connect the Sofle's left half to this PC by cable.");
  }
  if (others.length > 0) {
    throw new Error(`Several ZMK USB serial ports found: ${ports.join(", ")}. Pass one with --port.`);
  }
  return port;
}

export async function openDevice(port: string): Promise<Device> {
  assertWsl();
  if (!/^COM\d+$/.test(port)) {
    throw new Error(`"${port}" is not a COM port name such as COM4.`);
  }
  const bridge = `
$ErrorActionPreference = 'Stop'
$sp = New-Object System.IO.Ports.SerialPort('${port}', 12500, [System.IO.Ports.Parity]::None, 8, [System.IO.Ports.StopBits]::One)
$sp.DtrEnable = $true
$sp.Open()
$stdin = [Console]::OpenStandardInput()
$stdout = [Console]::OpenStandardOutput()
$toSerial = $stdin.CopyToAsync($sp.BaseStream)
$toHost = $sp.BaseStream.CopyToAsync($stdout)
[System.Threading.Tasks.Task]::WaitAny(@($toSerial, $toHost)) | Out-Null
$sp.Close()
`;
  const proc = Bun.spawn(["powershell.exe", "-NoProfile", "-NonInteractive", "-Command", bridge], {
    stdin: "pipe",
    stdout: "pipe",
    stderr: "pipe",
  });
  const bridgeStderr = new Response(proc.stderr).text();
  const writable = new WritableStream<Uint8Array>({
    write(chunk) {
      proc.stdin.write(chunk);
      proc.stdin.flush();
    },
    close() {
      proc.stdin.end();
    },
  });
  const conn = create_rpc_connection({
    label: port,
    abortController: new AbortController(),
    readable: proc.stdout as ReadableStream<Uint8Array>,
    writable,
  });

  async function failure(message: string): Promise<Error> {
    await Promise.race([proc.exited, Bun.sleep(EXIT_GRACE_MS)]);
    if (proc.exitCode === null) {
      return new Error(message);
    }
    const detail = (await bridgeStderr).trim();
    return new Error(detail === "" ? message : `${message}\n${detail}`);
  }

  async function call(request: Omit<RpcRequest, "requestId">): Promise<RequestResponse> {
    const timeout = Promise.withResolvers<never>();
    const timer = setTimeout(
      () => timeout.reject(new Error(`Timed out after ${RPC_TIMEOUT_MS} ms waiting for ${JSON.stringify(request)}.`)),
      RPC_TIMEOUT_MS,
    );
    try {
      return await Promise.race([call_rpc(conn, request), timeout.promise]);
    } catch (error) {
      throw await failure(error instanceof Error ? error.message : String(error));
    } finally {
      clearTimeout(timer);
    }
  }

  async function query<T>(
    request: Omit<RpcRequest, "requestId">,
    select: (response: RequestResponse) => T | undefined,
  ): Promise<T> {
    const value = select(await call(request));
    if (value === undefined) {
      throw new Error(`Device returned no data for ${JSON.stringify(request)}.`);
    }
    return value;
  }

  return {
    async read() {
      const info = await query({ core: { getDeviceInfo: true } }, (response) => response.core?.getDeviceInfo);
      if (info.name !== SOFLE_NAME) {
        throw new Error(`The connected device is "${info.name}", not ${SOFLE_NAME}.`);
      }
      const lock = await query({ core: { getLockState: true } }, (response) => response.core?.getLockState);
      if (lock !== LockState.ZMK_STUDIO_CORE_LOCK_STATE_UNLOCKED) {
        throw new Error("The keyboard is locked. Unlock it in ZMK Studio and retry.");
      }
      const ids = await query(
        { behaviors: { listAllBehaviors: true } },
        (response) => response.behaviors?.listAllBehaviors?.behaviors,
      );
      const behaviors: Behavior[] = [];
      for (const behaviorId of ids) {
        behaviors.push(
          await query(
            { behaviors: { getBehaviorDetails: { behaviorId } } },
            (response) => response.behaviors?.getBehaviorDetails,
          ),
        );
      }
      const unsaved = await query(
        { keymap: { checkUnsavedChanges: true } },
        (response) => response.keymap?.checkUnsavedChanges,
      );
      if (unsaved) {
        throw new Error("The keyboard has unsaved keymap changes. Save or discard them in ZMK Studio, then retry.");
      }
      const keymap = await query({ keymap: { getKeymap: true } }, (response) => response.keymap?.getKeymap);
      for (const [index, layer] of keymap.layers.entries()) {
        if (layer.id !== index) {
          throw new Error("Layers were reordered in ZMK Studio; this tool does not support that.");
        }
      }
      const layouts = await query(
        { keymap: { getPhysicalLayouts: true } },
        (response) => response.keymap?.getPhysicalLayouts,
      );
      const active = layouts.layouts.at(layouts.activeLayoutIndex);
      if (active === undefined) {
        throw new Error(`The device has no physical layout at index ${layouts.activeLayoutIndex}.`);
      }
      if (active.keys.length !== SOFLE_KEY_COUNT) {
        throw new Error(
          `The active physical layout "${active.name}" has ${active.keys.length} keys; expected ${SOFLE_KEY_COUNT}.`,
        );
      }
      return {
        deviceName: info.name,
        behaviors,
        layers: keymap.layers,
        physicalLayout: { name: active.name, keys: active.keys },
      };
    },
    async setBinding(layerId, keyPosition, binding) {
      const result = await query(
        { keymap: { setLayerBinding: { layerId, keyPosition, binding } } },
        (response) => response.keymap?.setLayerBinding,
      );
      if (result !== SetLayerBindingResponse.SET_LAYER_BINDING_RESP_OK) {
        throw new Error(`The keyboard rejected layer ${layerId}, key ${keyPosition} (response ${result}).`);
      }
    },
    async save() {
      const result = await query({ keymap: { saveChanges: true } }, (response) => response.keymap?.saveChanges);
      if (result.ok !== true) {
        throw new Error("The keyboard did not save the keymap changes.");
      }
    },
    async discard() {
      const discarded = await query(
        { keymap: { discardChanges: true } },
        (response) => response.keymap?.discardChanges,
      );
      if (!discarded) {
        throw new Error("The keyboard did not discard the unsaved keymap changes.");
      }
    },
    async close() {
      proc.stdin.end();
      await Promise.race([proc.exited, Bun.sleep(EXIT_GRACE_MS)]);
      if (proc.exitCode === null) {
        proc.kill();
        await proc.exited;
      }
    },
  };
}
