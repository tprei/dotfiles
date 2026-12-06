const WS_URL = 'ws://127.0.0.1:6123';
const RECONNECT_DELAY_MS = 1000;
const SUBSCRIBE_EVENTS = [
  'focus_changed',
  'focused_container_moved',
  'workspace_activated',
  'workspace_deactivated',
  'workspace_updated',
  'window_managed',
  'window_unmanaged',
  'monitor_added',
  'monitor_updated',
  'monitor_removed',
];
const SUBSCRIBE_MESSAGE = `sub --events ${SUBSCRIBE_EVENTS.join(' ')}`;
const QUERY_MONITORS_MESSAGE = 'query monitors';
const APP_NAMES = new Map([
  ['tern', 'Tern'],
  ['chrome', 'Chrome'],
  ['telegram', 'Telegram'],
  ['whatsapp', 'WhatsApp'],
  ['spotify', 'Spotify'],
]);

const focusCommand = (name) => `command focus --workspace ${name}`;
const buttons = Array.from(
  document.querySelectorAll('button.workspace[data-workspace]'),
  (button) => ({
    button,
    icon: button.querySelector('.workspace-icon'),
    label: button.querySelector('.workspace-name'),
    name: button.dataset.workspace,
  }),
);
const statusElement = document.getElementById('workspace-status');
const focusCommands = new Map(
  buttons.map(({ name }) => [focusCommand(name), name]),
);
const iconSources = new Map();

let socket = null;
let phase = 'connecting';
let subscriptionId = null;
let view = null;
let snapshotSequence = 0;
let failedWorkspace = null;

function parseMessage(text) {
  try {
    return JSON.parse(text);
  } catch {
    return null;
  }
}

function readMonitors(message) {
  const list = message.data?.monitors;
  const valid =
    Array.isArray(list) &&
    list.every(
      (monitor) =>
        Number.isFinite(monitor?.x) &&
        Number.isFinite(monitor.y) &&
        Array.isArray(monitor.children) &&
        monitor.children.every(
          (workspace) =>
            typeof workspace?.name === 'string' &&
            typeof workspace.isDisplayed === 'boolean' &&
            typeof workspace.hasFocus === 'boolean' &&
            Array.isArray(workspace.children),
        ),
    );
  return valid ? list : null;
}

function findMonitor(monitors, position) {
  return monitors.find(
    (monitor) => monitor.x === position?.x && monitor.y === position?.y,
  );
}

function workspaceApp(children) {
  let count = 0;
  let processName;
  let processKey;
  let windowHandle;

  function visit(nodes) {
    for (const node of nodes) {
      if (node.type === 'window') {
        if (typeof node.processName !== 'string') return false;
        const name = node.processName.trim().replace(/\.exe$/i, '');
        if (!name) return false;
        const key = name.toLowerCase();
        if (count === 0) {
          processName = name;
          processKey = key;
          windowHandle = node.handle;
        } else if (key !== processKey) {
          return false;
        }
        count += 1;
      } else if (Array.isArray(node.children) && !visit(node.children)) {
        return false;
      }
    }
    return true;
  }

  return visit(children) && count > 0 ? { count, processName, windowHandle } : null;
}

function displayName(processName) {
  const key = processName.toLowerCase();
  return APP_NAMES.get(key) ?? processName[0].toUpperCase() + processName.slice(1);
}

function loadIcon({ processName, windowHandle }) {
  const key = processName.toLowerCase();
  const cached = iconSources.get(key);
  if (cached !== undefined) return cached;
  if (!Number.isSafeInteger(windowHandle) || windowHandle === 0) return null;
  iconSources.set(key, null);
  fetchIcon(windowHandle).then(
    (source) => {
      if (source !== null) {
        iconSources.set(key, source);
        render();
      }
    },
    (error) => console.warn(`Could not load the workspace icon for ${processName}.`, error),
  );
  return null;
}

async function fetchIcon(windowHandle) {
  const script = `& (Join-Path ([Environment]::GetFolderPath('ApplicationData')) 'dotfiles\\workspace-icon.ps1') -WindowHandle ${windowHandle}`;
  const { code, stdout, stderr } = await window.__TAURI_INTERNALS__.invoke('shell_exec', {
    program: 'powershell.exe',
    args: ['-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'RemoteSigned', '-Command', script],
    options: {},
  });
  if (code !== 0) {
    throw new Error(stderr.trim() || `PowerShell exited with code ${code}.`);
  }
  const png = stdout.trim();
  if (!png) return null;
  if (!/^iVBORw0KGgo[A-Za-z0-9+/]*={0,2}$/.test(png)) {
    throw new Error('PowerShell returned an invalid workspace icon.');
  }
  return `data:image/png;base64,${png}`;
}

function statusMessage() {
  if (phase === 'disconnected') {
    return 'Disconnected from GlazeWM. Retrying…';
  }
  if (phase === 'unmapped') {
    return 'Could not identify this display in GlazeWM.';
  }
  if (view === null) {
    return 'Connecting to GlazeWM…';
  }
  if (failedWorkspace !== null) {
    return `Could not switch to workspace ${failedWorkspace}.`;
  }
  return null;
}

function render() {
  for (const entry of buttons) {
    const { button, icon, label, name } = entry;
    let workspace;
    let home;
    if (view !== null) {
      home = Number(name) < 5 ? view.primary : view.alternate;
      for (const monitor of view.monitors) {
        workspace = monitor.children.find((item) => item.name === name);
        if (workspace) {
          home = monitor;
          break;
        }
      }
    }
    const visible = view !== null && home === view.current;
    button.hidden = !visible;
    button.disabled = !visible;
    const displayed = visible && workspace?.isDisplayed === true;
    if (displayed) {
      button.setAttribute('aria-current', 'true');
    } else {
      button.removeAttribute('aria-current');
    }
    button.toggleAttribute('data-focused', displayed && workspace.hasFocus);

    if (!visible) continue;
    const app = workspace ? workspaceApp(workspace.children) : null;
    const appName = app ? displayName(app.processName) : '';
    const accessibleName = appName ? `Workspace ${name}: ${appName}` : `Workspace ${name}`;
    const iconSource = app ? loadIcon(app) : null;
    if (icon.getAttribute('src') !== iconSource) {
      if (iconSource === null) icon.removeAttribute('src');
      else icon.setAttribute('src', iconSource);
    }
    icon.hidden = iconSource === null;
    const labelText = app?.count === 1 ? appName : '';
    if (label.textContent !== labelText) label.textContent = labelText;
    label.hidden = !labelText;
    button.setAttribute('aria-label', accessibleName);
    button.title = accessibleName;
  }
  const message = statusMessage();
  if (statusElement.textContent !== (message ?? '')) {
    statusElement.textContent = message ?? '';
  }
  statusElement.hidden = message === null;
}

function handleSubscription(ws, message) {
  const id =
    message.success === true ? message.data?.subscriptionId : undefined;
  if (typeof id !== 'string') {
    ws.close();
    return;
  }
  subscriptionId = id;
  ws.send(QUERY_MONITORS_MESSAGE);
}

async function handleSnapshot(ws, message) {
  const monitors = message.success === true ? readMonitors(message) : null;
  if (monitors === null) {
    ws.close();
    return;
  }
  const sequence = ++snapshotSequence;
  let positions;
  try {
    const bridge = window.__TAURI_INTERNALS__;
    positions = await Promise.all([
      bridge.invoke('plugin:window|current_monitor'),
      bridge.invoke('plugin:window|primary_monitor'),
    ]);
  } catch {
    if (socket !== ws || sequence !== snapshotSequence) return;
    view = null;
    phase = 'unmapped';
    render();
    return;
  }
  if (socket !== ws || sequence !== snapshotSequence) return;
  const [currentPosition, primaryPosition] = positions;
  const current = findMonitor(monitors, currentPosition?.position);
  const primary = findMonitor(monitors, primaryPosition?.position);
  if (!current || !primary) {
    view = null;
    phase = 'unmapped';
  } else {
    const alternate = monitors.find((monitor) => monitor !== primary) ?? primary;
    view = { monitors, current, primary, alternate };
    phase = 'connected';
    failedWorkspace = null;
  }
  render();
}

function handleCommand(name, message) {
  failedWorkspace = message.success === true ? null : name;
  render();
}

function handleMessage(ws, text) {
  const message = parseMessage(text);
  if (typeof message !== 'object' || message === null) {
    return;
  }
  if (message.messageType === 'event_subscription') {
    if (message.subscriptionId === subscriptionId) {
      ws.send(QUERY_MONITORS_MESSAGE);
    }
    return;
  }
  if (message.messageType !== 'client_response') {
    return;
  }
  if (message.clientMessage === SUBSCRIBE_MESSAGE) {
    handleSubscription(ws, message);
  } else if (message.clientMessage === QUERY_MONITORS_MESSAGE) {
    handleSnapshot(ws, message);
  } else if (focusCommands.has(message.clientMessage)) {
    handleCommand(focusCommands.get(message.clientMessage), message);
  }
}

function connect() {
  phase = 'connecting';
  render();
  const ws = new WebSocket(WS_URL);
  socket = ws;
  ws.addEventListener('open', () => {
    phase = 'connected';
    render();
    ws.send(SUBSCRIBE_MESSAGE);
  });
  ws.addEventListener('message', (event) => handleMessage(ws, event.data));
  ws.addEventListener('close', () => {
    socket = null;
    subscriptionId = null;
    view = null;
    failedWorkspace = null;
    phase = 'disconnected';
    render();
    setTimeout(connect, RECONNECT_DELAY_MS);
  });
}

for (const { button, name } of buttons) {
  button.addEventListener('click', () => {
    if (!button.disabled && socket?.readyState === WebSocket.OPEN) {
      socket.send(focusCommand(name));
    }
  });
}

connect();
