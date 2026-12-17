import { View, div, svg, image } from "gpui-kit";
import { h_flex, v_flex, InputState, Input } from "gpui-base";
import {
  agents, checking, closeOverlay, exec, focused, hc, home, nextCommand, notify, openOverlay,
  panes, props, run, setBadge, setWindowTitle, spaces, terminals, theme, shared, settings, layout,
} from "herdr";
import {
  NAV_KEYS, TABRUN_LABEL, attentionAgent, blockedBadge, forkAction, holdOnFailure, parseCommand,
  passesThrough, previousPane, processName, recordFocus, resumePlan, scrollbackScript, settleReturns, splitAddress,
  waitOutcome, windowTitle, codexSource, namedArgs, newItemArgs, spaceMachineArg, tabRect,
} from "./logic.js";

const READER = "claude-reader";
const READER_KEY = "reader.overlay";
const NAME_BUFO = "bufo/bufo-writes-a-doc.png";
const CREATE_BUFO = "bufo/bufo-thumbsup.png";
const fail = (title, body) => notify({ title, body, level: "error", icon: "bufo/bufo-facepalm.png" });

function spaceOf(address) {
  const tab = panes().find((p) => p.terminal === address)?.tab;
  return spaces().find((s) => s.tabs.some((t) => t.id === tab)) ?? null;
}

export default class Hub extends View {
  init(_props, cx) {
    const p = props() ?? {};
    this.role = p.dialog === "name" ? p.dialog : p.float ? "float" : "bar";
    if (this.role === "name") return this.initInput("", props().kind === "space" ? "Space name" : "Tab name", () => this.submitName(), cx);
    if (this.role === "float" || checking()) return;
    this.history = new Map();
    this.returns = new Map();
    this.title = undefined;
    this.badge = undefined;
    cx.spawn(async (cx) => {
      for (;;) this.dispatch(await nextCommand(), cx);
    });
    cx.spawn(async (cx) => this.resumeTabRuns(cx));
  }

  async resumeTabRuns(cx) {
    const r = await exec("hc", ["ls", "--all", "--json", "--label", `${TABRUN_LABEL}=run`], { timeout: 15000 }).catch(() => null);
    const { remove, watch } = resumePlan(r?.stdout);
    for (const address of remove) await exec("hc", ["rm", address]).catch(() => {});
    for (const address of watch) cx.spawn(async (cx) => this.finishTabRun(address, cx));
  }

  dispatch(command, cx) {
    cx.spawn(async (cx) => {
      try {
        await this.handle(command, cx);
      } catch (e) {
        fail(`hub.${command}`, String(e?.message ?? e));
      }
    });
  }

  async close() {
    if (this.role === "name") this.input.release();
    if (this.role === "float") await hc(["kill", props().float]).catch(() => {});
  }

  async handle(command, cx) {
    const { name, arg } = parseCommand(command);
    switch (name) {
      case "nav": return this.nav(arg);
      case "last_pane": return this.lastPane();
      case "copy": return this.copy();
      case "reader": return this.reader();
      case "jump": return this.jump();
      case "edit_scrollback": return this.editScrollback(cx);
      case "fork": return this.fork(arg, cx);
      case "float": return this.float(arg);
      case "tabrun": return this.tabRun(arg, cx);
      case "new_space": return this.newItem("space", spaceMachineArg(arg));
      case "new_tab": return this.newItem("tab");
      default: fail("Unknown hub command", command);
    }
  }

  async nav(direction) {
    if (!NAV_KEYS[direction]) return fail("hub.nav", `Unknown direction "${direction}"`);
    const f = focused();
    if (!f?.terminal) return run("pane.go", { direction });
    const tabPanes = f.pane ? panes().filter((p) => p.tab === f.tab).length : 1;
    const name = processName(terminals().find((t) => t.address === f.terminal)?.foreground);
    if (passesThrough(name, tabPanes)) await hc(["keys", f.terminal, NAV_KEYS[direction]]);
    else run("pane.go", { direction });
  }

  reader() {
    const open = shared(READER_KEY);
    if (open) return closeOverlay(open);
    const zoom = Number(settings().zoom) || 1;
    const rect = this.view && tabRect(layout(), { width: this.view.width / zoom, height: this.view.height / zoom });
    if (!rect) return run("mod.open", { name: READER });
    openOverlay({
      mod: READER, kind: "popup", at: { x: rect.x * zoom, y: rect.y * zoom }, width: rect.width * zoom, height: rect.height * zoom,
      props: { inset: rect.inset },
    });
  }

  async copy() {
    const address = focused()?.terminal;
    if (!address) return;
    if (terminals().find((t) => t.address === address)?.selection) {
      run("terminal.copy");
      run("terminal.clear_selection", { terminal: address });
    } else await hc(["keys", address, "ctrl+c"]);
  }

  lastPane() {
    const f = focused();
    const live = panes().filter((p) => p.tab === f?.tab).map((p) => p.pane);
    const pane = previousPane(this.history, f?.tab, live);
    if (pane) run("pane.focus", { pane });
    else notify({ title: "No previous pane in this tab", level: "info", timeout: 2000 });
  }

  jump() {
    const agent = attentionAgent(agents());
    if (agent) run("agent.focus", { terminal: agent.address });
    else notify({ title: "No agent needs you", level: "info", timeout: 2000 });
  }

  async editScrollback(cx) {
    const address = focused()?.terminal;
    if (!address) return fail("Edit scrollback", "No terminal has focus.");
    const { machine, local } = splitAddress(address);
    const terminal = terminals().find((t) => t.address === address);
    const codex = codexSource(terminal, panes().find((p) => p.terminal === address));
    await this.openTab(cx, {
      title: "Edit scrollback",
      name: "scrollback",
      machine,
      space: spaceOf(address) ?? spaces().find((s) => s.active),
      cwd: terminal?.cwd,
      argv: ["zsh", "-lc", scrollbackScript(local, codex)],
    });
  }

  async tabRun(line, cx) {
    if (!line.trim()) return fail("hub.tabrun", "Give a shell line: hub.tabrun:<line>");
    const space = spaces().find((s) => s.active && !s.machine) ?? spaces().find((s) => !s.machine);
    const address = await this.openTab(cx, {
      title: line, name: line, machine: null, space, cwd: home(),
      argv: ["zsh", "-lic", holdOnFailure(line)], labels: [`${TABRUN_LABEL}=run`],
    });
    if (address) await this.finishTabRun(address, cx);
  }

  async finishTabRun(address, cx) {
    for (;;) {
      const r = await exec("hc", ["wait", address, "--json", "--timeout", "590"], { timeout: 600000 }).catch(() => null);
      const outcome = waitOutcome(r?.stdout);
      if (outcome.done) {
        if (!outcome.gone) await exec("hc", ["rm", address]).catch(() => {});
        return;
      }
      if (outcome.pause) await cx.sleep(outcome.pause);
    }
  }

  async openTab(cx, { title, name, machine, space, cwd, argv, labels = null }) {
    const keep = Boolean(labels);
    if (!space) return fail(title, "No space is shown.");
    const before = focused()?.tab;
    const tab = `tb${Array.from({ length: 32 }, () => Math.floor(Math.random() * 16).toString(16)).join("")}`;
    const r = await hc([
      "run", "--bg", "--json", "--no-parent", ...(keep ? [] : ["--rm"]),
      ...(machine ? ["--on", machine] : []),
      ...(cwd ? ["--cwd", cwd] : []),
      "--label", `herdr.space=${splitAddress(space.id).local}`,
      "--label", `herdr.tab=${tab}`,
      ...(labels ?? []).flatMap((label) => ["--label", label]),
      "--", ...argv,
    ]);
    if (r.code !== 0) {
      fail(title, r.stderr.trim() || r.stdout.trim());
      return null;
    }
    const id = machine ? `${machine}/${tab}` : tab;
    for (let i = 0; i < 40; i++) {
      if (spaces().some((s) => s.tabs.some((t) => t.id === id))) {
        run("tab.rename", { id, name });
        run("tab.select", { id });
        if (before) this.returns.set(id, { before, shown: true });
        break;
      }
      await cx.sleep(50);
    }
    return JSON.parse(r.stdout).address;
  }

  async fork(arg, cx) {
    const address = arg || focused()?.terminal;
    const terminal = terminals().find((t) => t.address === address);
    if (!terminal) return fail("Fork", address ? `No terminal ${address}.` : "No terminal has focus.");
    const pane = panes().find((p) => p.terminal === address);
    if (terminal.program?.key !== "claude" && pane?.app !== "claude-code") return fail("Fork", `${address} isn't a Claude session.`);
    const action = forkAction(terminal, { panes: panes(), spaces: spaces(), groups: shared("groups") });
    if (action.error) return fail("Fork", action.error);
    const before = new Set(spaces().map((s) => s.id));
    run("space.new", action.args);
    for (let i = 0; i < 40; i++) {
      const made = spaces().find((s) => !before.has(s.id) && s.name === action.args.name);
      if (made) {
        run("space.move", { id: made.id, index: action.index });
        if (action.group) run(`groups.assign:${made.id}:${action.group}`);
        return;
      }
      await cx.sleep(50);
    }
    fail("Fork", `Started ${action.args.name}, but it didn't appear in time to place it after its source.`);
  }

  async float(line) {
    if (!line.trim()) return fail("hub.float", "Give a shell line: hub.float:<line>");
    const r = await hc(["run", "--bg", "--json", "--no-parent", "--rm", "--cwd", home(), "--", "zsh", "-lic", holdOnFailure(line)]);
    if (r.code !== 0) return fail("hub.float", r.stderr.trim() || r.stdout.trim());
    const address = JSON.parse(r.stdout).address;
    openOverlay({
      kind: "window",
      width: 620,
      height: 320,
      layout: {
        type: "column",
        children: [
          { type: "block", size: { px: 30 }, content: { mod: "hub", props: { float: address, title: line } } },
          { type: "block", content: { terminal: address } },
        ],
      },
    });
  }

  initInput(value, placeholder, submit, cx) {
    this.error = "";
    this.input = InputState.new({ value, placeholder });
    if (value) this.input.set_selected_range({ start: 0, end: value.length });
    this.input.on("change", (_e, cx) => { this.error = ""; cx.notify(); });
    this.input.on("submit", (_e, cx) => submit(cx));
    this.handle = cx.focus_handle();
    this.input.focus();
    cx.timer.after(300, () => this.input.focus());
  }

  newItem(kind, machine) {
    const f = focused();
    const space = spaces().find((s) => s.id === f?.space) ?? spaces().find((s) => s.active) ?? null;
    if (kind === "tab" && !space) return run("tab.new");
    const args = newItemArgs(kind, { space, terminal: f?.terminal, cwd: f?.cwd, machine });
    openOverlay({ mod: "hub", kind: "dialog", width: 380, props: { dialog: "name", kind, args } });
  }

  submitName() {
    const { kind, args, overlay } = props();
    closeOverlay(overlay);
    run(kind === "space" ? "space.new" : "tab.new", namedArgs(args, this.input.value()));
  }

  renderDialog(t, { id, bufo, title, hint, go, goBufo, submit }) {
    const overlay = props().overlay;
    const button = (bid, text, hotkey, primary, action) => h_flex().id(bid).h(30).px(12).gap(6).items_center().rounded(7)
      .border_1().border_color(primary ? t.solid : t.input).bg(primary ? t.solid : t.raised)
      .text_color(primary ? t.solid_foreground : t.foreground).text_size(12.5).font_medium().cursor_pointer()
      .hover((s) => s.opacity(0.88)).on_click(action)
      .when(primary && Boolean(goBufo), (el) => el.child(image(goBufo).w(16).h(16).flex_none()))
      .child(text)
      .child(div().text_size(11).opacity(0.6).child(hotkey));
    return v_flex().id(id).track_focus(this.handle)
      .on_key_down((e, cx) => { if (e.key === "escape") { cx.stop_propagation(); closeOverlay(overlay); } })
      .w_full().p(18).gap(10).bg(t.popover).text_color(t.foreground)
      .child(h_flex().items_center().gap(6)
        .child(image(bufo).w(20).h(20).flex_none())
        .child(div().flex_1().text_size(15).font_semibold().child(title)))
      .child(Input.new(this.input).h(36).px(10).rounded(9).border_1().border_color(this.error ? t.blocked : t.accent)
        .bg(t.background).text_size(12.8).text_color(t.foreground))
      .child(div().text_size(11.5).text_color(this.error ? t.blocked : t.dim).child(this.error || hint))
      .child(h_flex().pt(6).gap(8).justify_end()
        .child(button(`${id}-cancel`, "Cancel", "esc", false, () => closeOverlay(overlay)))
        .child(button(`${id}-go`, go, "⏎", true, (_e, cx) => submit(cx))));
  }

  renderName(t) {
    const space = props().kind === "space";
    return this.renderDialog(t, {
      id: "hub-name", bufo: NAME_BUFO, title: space ? "New space" : "New tab", go: "Create", goBufo: CREATE_BUFO,
      hint: "Empty: an automatic name. Esc creates nothing.", submit: () => this.submitName(),
    });
  }

  renderFloat(t) {
    const { float: address, title, overlay } = props();
    return h_flex().size_full().px(10).gap(8).items_center().bg(t.chrome).border_b(1).border_color(t.border)
      .text_size(12).text_color(t.muted)
      .child(div().flex_1().truncate().font_medium().child(title))
      .child(div().id("hub-float-close").p(3).rounded(4).text_color(t.dim).cursor_pointer()
        .hover((s) => s.bg(t.hover).text_color(t.foreground))
        .tooltip("Close")
        .on_mouse_down("left", (_e, cx) => cx.stop_propagation())
        .on_click((_e, cx) => {
          cx.stop_propagation();
          run("terminal.kill", { terminal: address });
          closeOverlay(overlay);
        })
        .child(svg("mods/hub/close.svg").size(13)));
  }

  track() {
    const f = focused();
    this.history = recordFocus(this.history, f?.tab, f?.pane);
    if (this.returns.size) {
      const settled = settleReturns(this.returns, spaces().flatMap((s) => s.tabs.map((t) => t.id)), f?.tab);
      this.returns = settled.returns;
      if (settled.select) run("tab.select", { id: settled.select });
    }
    const title = windowTitle(spaces());
    if (title !== this.title) { this.title = title; setWindowTitle(title); }
    const badge = blockedBadge(agents());
    if (badge !== this.badge) { this.badge = badge; setBadge(badge); }
  }

  render() {
    const t = theme();
    if (this.role === "name") return this.renderName(t);
    if (this.role === "float") return this.renderFloat(t);
    if (!checking()) this.track();
    this.view = globalThis.window.viewport_size();
    return h_flex().size_full().bg(t.chrome).border_b(1).border_color(t.border);
  }
}
