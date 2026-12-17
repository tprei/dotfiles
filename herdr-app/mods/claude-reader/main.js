import { View, div, image } from "gpui-kit";
import { v_flex, h_flex, ScrollHandle, TextareaState, Textarea, TextView } from "gpui-base";
import {
  props, focused, terminals, panes, agents, terminalRows, theme, settings, exec, readTextFile, watchFolder, appHome,
  shared, setShared, nextCommand, run, closeOverlay, openOverlay, notify, checking, window,
} from "herdr";
import {
  buildDocument, linkify, shortenQuote, parseKeymap, matchKey, stepByHeight,
  activitySummary, headingText,
  REVIEW_KEY, reviewItems, withReviewItems, orderReviewItems, composeReview,
  activeBranch, rewindPresses, promptText, pickerOpen, countPlaceholders, shouldExpand,
  sessionKind, sessionLabel, sessionShortId, pickedIndexes, pickedText,
  searchTargets, findMatches, stepMatch, searchKey, lineSegments,
} from "./lib.js";
import { BUFO, NOTICE_BUFO } from "./bufo.js";

const MOD = "claude-reader";
const WINDOW_ITEMS = 120;
const WINDOW_TURNS = 10;
const REMOTE_POLL_MS = 3000;
const PROMPT_LINES = 40;
const TEXT_COLUMNS = 110;
const GUTTER_COLUMNS = 3;
const AGENT_INDENT_COLUMNS = 2;
const OVERLAY_KEY = "reader.overlay";
const LINE_HEIGHT = 1.4;
const KEY_GUARD_MS = 250;
const CONFIRM_MS = 1200;
const LOOSE_VISIBLE = 4;
const LOOSE_HEIGHT = 220;
const SCREEN_ROWS = 60;
const EXPAND_POLL_MS = 100;
const EXPAND_WAIT_MS = 700;
const EXPAND_SETTLE_MS = 400;
const TARGET_KEY = "target";
const PICKER_WAIT_MS = 4000;
const PICKER_POLL_MS = 150;
const PICKER_BLIND_MS = 1200;
const KEY_STEP_MS = 60;
const COMMAND_SETTLE_MS = 300;
const ACTIONS = new Set([
  "next", "prev", "half_down", "half_up", "top", "bottom", "comment", "next_comment", "prev_comment",
  "edit_comment", "delete_comment", "toggle", "copy", "select", "mark", "paste", "split", "reload", "help", "close", "load_earlier", "rewind",
  "search_forward", "search_backward", "search_next", "search_prev",
]);

const machineOf = (address) => (address && address.includes("/") ? address.split("/")[0] : null);
const dirname = (path) => String(path ?? "").replace(/\/[^/]*$/, "");
const isCtrlEnter = (event) => event.key === "enter" && (event.modifiers?.control || event.modifiers?.platform);

export default class Reader extends View {
  init(_props, cx) {
    this.handle = cx.focus_handle();
    this.scroll = ScrollHandle.new();
    this.keymap = new Map();
    this.entries = [];
    this.links = [];
    this.doc = { turns: [], blocks: [] };
    this.cursor = -1;
    this.firstTurn = 0;
    this.follow = true;
    this.draft = null;
    this.draftClosedAt = 0;
    this.selection = null;
    this.anchor = null;
    this.marks = new Set();
    this.pickedSet = new Set();
    this.activeComment = null;
    this.expanded = new Set();
    this.expandAll = false;
    this.source = null;
    this.error = null;
    this.loading = true;
    this.generation = 0;
    this.resetSearch();
    this.target = props()?.terminal ?? localStorage.getItem(TARGET_KEY) ?? focused()?.terminal ?? null;
    if (this.target && props()?.overlay) localStorage.setItem(TARGET_KEY, this.target);
    if (props()?.overlay) setShared(OVERLAY_KEY, props().overlay);
    this.handle.focus();
    cx.timer.after(600, () => { if (!this.draft) this.handle.focus(); });
    if (checking()) return;
    cx.spawn(async (cx) => {
      const text = await readTextFile(`${appHome()}/mods/${MOD}/keys.json`).catch(() => null);
      try { this.keymap = parseKeymap(JSON.parse(text ?? "[]")); } catch { this.keymap = new Map(); }
      cx.notify();
    });
    cx.spawn(async (cx) => {
      for (;;) {
        const command = await nextCommand();
        if (command === "focus") { if (!this.draft) this.handle.focus(); continue; }
        if (command.startsWith("target:")) { this.retarget(command.slice(7), cx); cx.notify(); continue; }
        if (!ACTIONS.has(command)) continue;
        try { this.act(command, cx); } catch (error) { this.say(String(error?.message ?? error), "error"); }
        cx.notify();
      }
    });
    this.load(cx);
  }

  async close() {
    if (props()?.overlay) localStorage.removeItem(TARGET_KEY);
    if (props()?.overlay && shared(OVERLAY_KEY) === props().overlay) setShared(OVERLAY_KEY, null);
    this.generation++;
    this.watch?.cancel();
    this.draft?.state.release();
  }

  terminal() {
    return terminals().find((t) => t.address === this.target) ?? null;
  }

  retarget(address, cx) {
    if (!address || address === this.target) return;
    this.target = address;
    if (props()?.overlay) localStorage.setItem(TARGET_KEY, address);
    this.source = null;
    this.doc = { turns: [], blocks: [] };
    this.cursor = -1;
    this.resetSearch();
    this.load(cx);
  }

  session() {
    return sessionKind(this.terminal());
  }

  labelPath() {
    const { kind } = this.session();
    return kind ? sessionLabel(this.terminal(), kind) : null;
  }

  comments() {
    return this.target ? reviewItems(shared(REVIEW_KEY), this.target) : [];
  }

  saveComments(list) {
    if (this.target) setShared(REVIEW_KEY, withReviewItems(shared(REVIEW_KEY), this.target, list));
  }

  blockOrder() {
    return new Map(this.doc.blocks.map((b) => [b.key, b.index]));
  }

  orderedComments(list = this.comments()) {
    return orderReviewItems(list, this.source?.path, this.blockOrder());
  }

  blockOf(comment) {
    const anchor = comment.anchor;
    if (!anchor || anchor.transcript !== this.source?.path) return null;
    return this.doc.blocks.find((b) => b.key === anchor.block) ?? null;
  }

  async helper(args, machine) {
    this.helperSource ??= await readTextFile(`${appHome()}/mods/${MOD}/transcript.py`);
    if (!this.helperSource) throw new Error("transcript.py is missing from the mod folder");
    const result = await exec("python3", ["-I", "-c", this.helperSource, ...args], { on: machine, timeout: 60000 });
    if (result.code !== 0) throw new Error(result.stderr.trim() || `python3 exited with ${result.code}`);
    const data = JSON.parse(result.stdout);
    if (data.error) throw new Error(data.error);
    return data;
  }

  load(cx) {
    const generation = ++this.generation;
    this.watch?.cancel();
    this.loading = true;
    this.error = null;
    this.unsupported = null;
    cx.spawn(async (cx) => {
      try {
        const terminal = this.terminal();
        if (!this.target) throw new Error("No terminal to read: focus a Claude or Codex pane and open the Reader again");
        const { kind, name } = this.session();
        if (!kind) {
          this.unsupported = `The Reader shows Claude and Codex sessions; this terminal runs ${name}`;
          this.loading = false;
          cx.notify();
          return;
        }
        const machine = machineOf(this.target);
        let path = this.labelPath();
        let fallback = false;
        if (!path) {
          const cwd = terminal?.cwd ?? panes().find((p) => p.terminal === this.target)?.cwd;
          if (!cwd) throw new Error(`No ${kind}.transcript label or folder for ${this.target}`);
          const found = await this.helper([kind === "codex" ? "latest-codex" : "latest", cwd], machine);
          if (!found.path) throw new Error(kind === "codex" ? `No Codex session for ${cwd} in ${found.dir}` : `No transcripts in ${found.dir}`);
          path = found.path;
          fallback = true;
        }
        if (generation !== this.generation) return;
        this.source = { path, machine, fallback, kind, label: this.labelPath() };
        this.entries = [];
        this.links = [];
        this.offset = 0;
        await this.read(generation);
        if (generation !== this.generation) return;
        this.firstTurn = this.windowStart(this.doc.turns.length);
        this.cursor = this.doc.blocks.length - 1;
        this.follow = true;
        this.loading = false;
        this.scrollToCursor();
        cx.notify();
        this.followChanges(generation, cx);
      } catch (error) {
        if (generation !== this.generation) return;
        this.error = String(error?.message ?? error);
        this.loading = false;
        cx.notify();
      }
    });
  }

  async read(generation) {
    const data = await this.helper(["read", this.source.path, String(this.offset), this.source.kind], this.source.machine);
    if (generation !== this.generation) return false;
    if (data.reset && this.offset > 0) {
      this.entries = [];
      this.links = [];
    }
    this.offset = data.offset;
    this.links = this.links.concat(data.links ?? []);
    if (!data.entries.length && !data.reset) return false;
    this.entries = this.entries.concat(data.entries);
    this.doc = buildDocument(this.entries);
    return true;
  }

  followChanges(generation, cx) {
    const refresh = async (cx) => {
      const atEnd = this.follow && this.cursor === this.doc.blocks.length - 1;
      const changed = await this.read(generation).catch((error) => { this.error = String(error?.message ?? error); return true; });
      if (!changed || generation !== this.generation) return;
      if (atEnd) { this.cursor = this.doc.blocks.length - 1; this.scrollToCursor(); }
      cx.notify();
    };
    if (this.source.machine) {
      cx.timer.every(REMOTE_POLL_MS, (cx) => {
        if (generation !== this.generation || window()?.visible === false || this.polling) return;
        this.polling = true;
        cx.spawn(async (cx) => { try { await refresh(cx); } finally { this.polling = false; } });
      });
      return;
    }
    const dir = dirname(this.source.path);
    cx.spawn(async (cx) => {
      while (generation === this.generation) {
        this.watch = watchFolder(dir);
        let paths;
        try { paths = await this.watch; } catch { await cx.sleep(REMOTE_POLL_MS); paths = [dir]; }
        if (generation !== this.generation) return;
        if (!paths.some((p) => p === this.source.path || p === dir)) continue;
        await cx.sleep(250);
        await refresh(cx);
      }
    });
  }

  windowStart(end) {
    let start = end;
    let items = 0;
    while (start > 0 && (end - start < WINDOW_TURNS) && items < WINDOW_ITEMS) {
      start--;
      items += this.doc.turns[start].items.length + 1;
    }
    return start;
  }

  rows() {
    const rows = [];
    if (this.firstTurn > 0) rows.push({ type: "earlier", key: "earlier" });
    this.doc.turns.slice(this.firstTurn).forEach((turn, i) => {
      if (turn.prompt !== null) rows.push({ type: "prompt", key: `p-${turn.id}`, text: turn.prompt, turn: this.firstTurn + i });
      rows.push(...turn.items);
    });
    return rows;
  }

  scrollToCursor(after = 0) {
    const block = this.doc.blocks[this.cursor];
    if (!block) return;
    if (block.turn < this.firstTurn) this.firstTurn = block.turn;
    const rows = this.rows();
    const index = rows.findIndex((r) => r.key === block.key);
    if (index >= 0) this.scroll.scroll_to_item(Math.min(index + after, rows.length - 1));
  }

  moveTo(index) {
    if (!this.doc.blocks.length) return;
    this.cursor = Math.max(0, Math.min(this.doc.blocks.length - 1, index));
    this.follow = this.cursor === this.doc.blocks.length - 1;
    this.selection = null;
    this.activeComment = null;
    this.missing = null;
    this.scrollToCursor();
  }

  fontSize() {
    return Number(settings().font_size) || 14;
  }

  halfPage() {
    const height = this.scroll.viewport_size().height;
    return (height > 0 ? height : 600) / 2;
  }

  cursorComment() {
    const active = this.comments().find((c) => c.id === this.activeComment);
    if (active && !this.blockOf(active)) return active;
    const block = this.doc.blocks[this.cursor];
    const list = block ? this.orderedComments().filter((c) => this.blockOf(c) === block) : [];
    return list.find((c) => c.id === this.activeComment) ?? list[0] ?? null;
  }

  act(action, cx) {
    if (this.draft && action !== "close") return;
    const blocks = this.doc.blocks;
    const lineHeight = this.fontSize() * LINE_HEIGHT;
    switch (action) {
      case "next": return this.moveTo(this.cursor + 1);
      case "prev": return this.moveTo(this.cursor - 1);
      case "half_down": return this.moveTo(stepByHeight(blocks, this.cursor, 1, this.halfPage(), lineHeight));
      case "half_up": return this.moveTo(stepByHeight(blocks, this.cursor, -1, this.halfPage(), lineHeight));
      case "top": {
        const first = blocks.findIndex((b) => b.turn >= this.firstTurn);
        if (this.firstTurn > 0 && (first < 0 || this.cursor <= first)) return this.loadEarlier(true);
        return this.moveTo(first < 0 ? 0 : first);
      }
      case "bottom": return this.moveTo(blocks.length - 1);
      case "load_earlier": return this.loadEarlier(false);
      case "comment": return this.startComment(null);
      case "edit_comment": { const c = this.cursorComment(); return c ? this.startComment(c) : this.say("No comment on this block"); }
      case "delete_comment": return this.deleteComment(this.cursorComment());
      case "next_comment": return this.jumpComment(1);
      case "prev_comment": return this.jumpComment(-1);
      case "toggle": return this.toggle();
      case "copy": return this.copyBlock(cx);
      case "select": this.anchor = this.anchor === null && this.cursor >= 0 ? this.cursor : null; return;
      case "mark": return this.mark();
      case "paste": return this.paste(cx);
      case "split": return this.split();
      case "reload": return this.load(cx);
      case "help": return openOverlay({ mod: "cheatsheet", kind: "dialog", width: 640, height: 0.8, props: { section: MOD } });
      case "close": return this.escape();
      case "rewind": return this.rewind(this.cursorTurn(), cx);
      case "search_forward": return this.startSearch(1);
      case "search_backward": return this.startSearch(-1);
      case "search_next": return this.repeatSearch(this.direction);
      case "search_prev": return this.repeatSearch(-this.direction);
    }
  }

  resetSearch() {
    this.search = null;
    this.query = "";
    this.direction = 1;
    this.found = null;
    this.missing = null;
    this.highlight = false;
    this.searchCache = null;
  }

  searchState(query) {
    if (!query) return null;
    const cached = this.searchCache;
    if (cached?.doc === this.doc && cached.query === query) return cached;
    const targets = searchTargets(this.doc);
    const list = findMatches(targets, query);
    const byKey = new Map();
    list.forEach((match, index) => {
      const key = targets[match.target].key;
      if (!byKey.has(key)) byKey.set(key, []);
      byKey.get(key).push({ ...match, index });
    });
    this.searchCache = { doc: this.doc, query, targets, list, byKey };
    return this.searchCache;
  }

  cursorPosition(state, cursor = this.cursor) {
    return { target: state.targets.findIndex((t) => t.block === cursor), start: -1 };
  }

  foundIndex(state) {
    const found = this.found;
    if (!state || !found || found.query !== state.query) return -1;
    return state.list.findIndex((m) => state.targets[m.target].key === found.key && m.start === found.start);
  }

  startSearch(direction) {
    this.search = {
      direction, draft: "", cursor: this.cursor, firstTurn: this.firstTurn, follow: this.follow,
      expanded: new Set(this.expanded), found: this.found, missing: this.missing,
    };
    this.missing = null;
  }

  searchInput(input) {
    const search = this.search;
    if (input.kind === "type") return this.previewSearch(search.draft + input.text);
    if (input.kind === "backspace") return search.draft ? this.previewSearch([...search.draft].slice(0, -1).join("")) : this.cancelSearch();
    if (input.kind === "cancel") return this.cancelSearch();
    this.submitSearch();
  }

  restoreSearchOrigin() {
    const origin = this.search;
    this.cursor = origin.cursor;
    this.firstTurn = origin.firstTurn;
    this.follow = origin.follow;
    this.expanded = new Set(origin.expanded);
    this.scrollToCursor();
  }

  previewSearch(draft) {
    this.search.draft = draft;
    this.restoreSearchOrigin();
    this.found = null;
    const state = this.searchState(draft);
    const step = state && stepMatch(state.list, this.cursorPosition(state, this.search.cursor), this.search.direction);
    if (step) this.land(state, step);
  }

  cancelSearch() {
    this.restoreSearchOrigin();
    this.found = this.search.found;
    this.missing = this.search.missing;
    this.search = null;
  }

  submitSearch() {
    const { draft, direction } = this.search;
    this.restoreSearchOrigin();
    this.search = null;
    if (draft) this.query = draft;
    this.direction = direction;
    if (!this.query) return;
    this.found = null;
    this.highlight = true;
    this.jump(direction);
  }

  repeatSearch(direction) {
    if (!this.query) return this.say("No previous search");
    this.highlight = true;
    this.jump(direction);
  }

  jump(direction) {
    const state = this.searchState(this.query);
    const at = this.found?.cursor === this.cursor ? this.foundIndex(state) : -1;
    const step = stepMatch(state.list, at >= 0 ? state.list[at] : this.cursorPosition(state), direction);
    if (!step) {
      this.found = null;
      this.missing = this.query;
      return;
    }
    this.land(state, step);
  }

  land(state, { index, wrapped }) {
    const match = state.list[index];
    const target = state.targets[match.target];
    if (target.block !== null) {
      this.moveTo(target.block);
      const block = this.doc.blocks[target.block];
      if (block.kind === "activity" && !this.isExpanded(block)) this.toggleItem(block);
    } else {
      const first = this.doc.turns[target.turn].items[0];
      if (first) this.moveTo(first.index);
      if (target.turn < this.firstTurn) this.firstTurn = target.turn;
      const row = this.rows().findIndex((r) => r.key === target.key);
      if (row >= 0) this.scroll.scroll_to_item(row);
    }
    this.missing = null;
    this.found = { query: state.query, key: target.key, start: match.start, cursor: this.cursor, wrapped };
  }

  shownQuery() {
    return this.search ? this.search.draft : this.highlight ? this.query : "";
  }

  hitsFor(key) {
    const state = this.searchState(this.shownQuery());
    if (!state) return [];
    const found = this.found?.query === state.query ? this.found : null;
    return (state.byKey.get(key) ?? []).map((m) => ({ start: m.start, end: m.end, current: Boolean(found) && found.key === key && found.start === m.start }));
  }

  hitColor(hit, t) {
    return hit.current ? t.selection : t.accent + "40";
  }

  marked(id, segments, t) {
    if (segments.length === 1 && !segments[0].hit) return div().id(id).child(segments[0].text || " ");
    return h_flex().id(id).flex_wrap().children(segments.map((s, i) => div().id(`${id}-${i}`)
      .when(Boolean(s.hit), (el) => el.rounded(2).bg(this.hitColor(s, t)))
      .child(s.text)));
  }

  say(title, level = "info") {
    notify({ title, level, timeout: 2500, ...(NOTICE_BUFO[level] ? { icon: NOTICE_BUFO[level] } : {}) });
  }

  confirm(title, icon) {
    notify({ title, icon, timeout: CONFIRM_MS });
  }

  isExpanded(item) {
    return this.expandAll ? !this.expanded.has(item.key) : this.expanded.has(item.key);
  }

  toggleItem(item) {
    if (this.expanded.has(item.key)) this.expanded.delete(item.key); else this.expanded.add(item.key);
  }

  toggle() {
    const block = this.doc.blocks[this.cursor];
    if (block?.kind === "activity") return this.toggleItem(block);
    this.expandAll = !this.expandAll;
    this.expanded.clear();
  }

  loadEarlier(moveCursor) {
    if (this.firstTurn === 0) return;
    this.firstTurn = this.windowStart(this.firstTurn);
    if (moveCursor) {
      const first = this.doc.blocks.findIndex((b) => b.turn >= this.firstTurn);
      if (first >= 0) this.moveTo(first);
    }
  }

  jumpComment(direction) {
    const ordered = this.orderedComments();
    if (!ordered.length) return this.say("No pending comments");
    const indexOf = (c) => this.blockOf(c)?.index ?? Number.MAX_SAFE_INTEGER;
    const current = ordered.findIndex((c) => c.id === this.activeComment);
    let next;
    if (current >= 0) next = ordered[(current + direction + ordered.length) % ordered.length];
    else if (direction > 0) next = ordered.find((c) => indexOf(c) > this.cursor) ?? ordered[0];
    else next = [...ordered].reverse().find((c) => indexOf(c) < this.cursor) ?? ordered[ordered.length - 1];
    const block = this.blockOf(next);
    if (block) this.moveTo(block.index);
    this.activeComment = next.id;
  }

  draftBody(draft) {
    const inserted = Date.now() - draft.changedAt < 100 && draft.now.length > draft.before.length
      && draft.now.split("\n").length === draft.before.split("\n").length + 1;
    return { inserted, body: inserted ? draft.before : draft.state.value() };
  }

  startComment(comment) {
    const block = comment ? this.blockOf(comment) : this.doc.blocks[this.cursor];
    if (!comment && !block) return;
    const quote = comment?.quote ?? (this.selection?.block === block.key ? this.selection.text : shortenQuote(block.text));
    const note = String(comment?.note ?? "");
    this.draft?.state.release();
    const state = TextareaState.new({ value: note, placeholder: "Comment" });
    state.set_auto_grow(2, 10);
    const draft = { block: block?.key ?? null, quote, id: comment?.id ?? null, state, before: note, now: note, changedAt: 0 };
    state.on("change", () => {
      draft.before = draft.now;
      draft.now = state.value();
      draft.changedAt = Date.now();
    });
    state.on("submit", (event, cx) => {
      if (this.draft !== draft) return;
      const { inserted, body } = this.draftBody(draft);
      if (event?.shift) {
        if (!inserted) state.replace("\n");
        return;
      }
      const list = this.saveDraft(body);
      if (event?.secondary) this.paste(cx, list);
      cx.notify();
    });
    this.draft = draft;
    this.selection = null;
    this.activeComment = comment?.id ?? null;
    if (block) {
      this.cursor = block.index;
      this.scrollToCursor(1);
    }
    state.focus();
  }

  saveDraft(body) {
    const draft = this.draft;
    if (!draft) return this.comments();
    const note = String(body ?? "").trim();
    let list = this.comments();
    if (draft.id) {
      list = list.map((c) => (c.id === draft.id ? { ...c, note } : c));
    } else if (note) {
      const at = Date.now();
      const id = `reader-${at.toString(36)}-${Math.random().toString(36).slice(2, 8)}`;
      list = [...list, { id, quote: draft.quote, note, at, anchor: { transcript: this.source.path, block: draft.block } }];
      this.activeComment = id;
    }
    this.saveComments(list);
    this.closeDraft();
    return list;
  }

  closeDraft() {
    this.draft?.state.release();
    this.draft = null;
    this.draftClosedAt = Date.now();
    this.handle.focus();
  }

  deleteComment(comment) {
    if (!comment) return this.say("No comment on this block");
    this.saveComments(this.comments().filter((c) => c.id !== comment.id));
    this.activeComment = null;
  }

  escape() {
    if (this.draft) return this.closeDraft();
    if (this.selection) { this.selection = null; return; }
    if (this.highlight || this.missing) { this.highlight = false; this.missing = null; return; }
    if (this.picked().length) return this.clearPicked();
    this.closeSelf();
  }

  closeSelf() {
    const overlay = props()?.overlay;
    if (overlay) return closeOverlay(overlay);
    const pane = panes().find((p) => p.mod === MOD && p.focused);
    if (pane) run("pane.close", { pane: pane.pane });
  }

  picked() {
    return pickedIndexes(this.marks, this.anchor, this.cursor);
  }

  clearPicked() {
    this.anchor = null;
    this.marks = new Set();
  }

  mark() {
    if (this.cursor < 0) return;
    if (this.marks.has(this.cursor)) this.marks.delete(this.cursor); else this.marks.add(this.cursor);
    this.moveTo(this.cursor + 1);
  }

  copyBlock(cx) {
    const picked = this.picked();
    const text = pickedText(this.doc.blocks, picked.length ? picked : [this.cursor]);
    if (!text) return;
    cx.write_to_clipboard(text);
    this.clearPicked();
    this.confirm(picked.length > 1 ? `Copied ${picked.length} blocks` : "Copied", BUFO.copied);
  }

  split() {
    const overlay = props()?.overlay;
    if (!overlay) return this.say("The Reader is already a split");
    const pane = panes().find((p) => p.terminal === this.target)?.pane;
    run("pane.split", { direction: "right", ...(pane ? { pane } : {}), mod: MOD, props: { terminal: this.target } });
    closeOverlay(overlay);
  }

  paste(cx, list = this.comments()) {
    const text = composeReview(this.orderedComments(list));
    if (!text) return this.say("No pending comments");
    if (!this.target) return this.say("No terminal to paste into", "error");
    const saved = cx.read_from_clipboard();
    const target = this.target;
    const before = countPlaceholders(this.screenLines());
    cx.write_to_clipboard(text);
    run("pane.focus", { terminal: target });
    run("terminal.paste", {});
    this.saveComments([]);
    this.activeComment = null;
    this.confirm("Pasted to prompt", BUFO.pasted);
    cx.spawn(async (cx) => {
      await this.expandPaste(cx, target, before);
      if (saved !== undefined) cx.write_to_clipboard(saved);
      const overlay = props()?.overlay;
      if (overlay) closeOverlay(overlay);
    });
  }

  async expandPaste(cx, target, before) {
    for (let waited = 0; waited < EXPAND_WAIT_MS; waited += EXPAND_POLL_MS) {
      await cx.sleep(EXPAND_POLL_MS);
      if (!shouldExpand(before, countPlaceholders(this.screenLines()))) continue;
      run("pane.focus", { terminal: target });
      run("terminal.paste", {});
      await cx.sleep(EXPAND_SETTLE_MS);
      return;
    }
  }

  onKey(event, cx) {
    if (this.draft) {
      if (event.key === "escape") {
        this.closeDraft();
      } else if (isCtrlEnter(event)) {
        const list = this.saveDraft(this.draftBody(this.draft).body);
        this.paste(cx, list);
      } else {
        return;
      }
      cx.stop_propagation();
      cx.notify();
      return;
    }
    if (this.search) {
      const input = searchKey(event);
      if (!input) return;
      cx.stop_propagation();
      this.searchInput(input);
      cx.notify();
      return;
    }
    if (event.key === "enter" && Date.now() - this.draftClosedAt < KEY_GUARD_MS) { cx.stop_propagation(); return; }
    const action = matchKey(this.keymap, event);
    if (!action) return;
    cx.stop_propagation();
    this.act(action, cx);
    cx.notify();
  }

  layout() {
    const size = this.fontSize();
    const column = size * 0.6;
    const gutter = Math.round(column * GUTTER_COLUMNS);
    const inset = props()?.inset;
    const pad = typeof inset === "number" ? Math.max(0, Math.round(inset + column * AGENT_INDENT_COLUMNS - gutter)) : 0;
    return { size, gutter, pad, text: Math.round(column * TEXT_COLUMNS), gap: Math.round(size * LINE_HEIGHT * 0.7) };
  }

  line(id, t, l, { cursor = false, picked = false, glyph = "", glyphColor = t.muted, top = 0 }, content) {
    return h_flex().id(id).w_full().items_start().pt(top)
      .when(picked, (el) => el.bg(t.accent + "24"))
      .child(div().relative().w(l.gutter).flex_none().self_stretch()
        .child(div().absolute().left(0).top(0).bottom(0).w(2).rounded(1).bg(cursor ? t.accent : t.background))
        .child(div().pl(Math.round(l.gutter * 0.35)).text_color(glyphColor).child(glyph)))
      .child(div().flex_1().min_w(0).max_w(l.text).pr(l.gutter).child(content));
  }

  renderPrompt(row, t, l) {
    const hits = this.hitsFor(row.key);
    const lines = lineSegments(row.text, hits);
    const current = hits.find((hit) => hit.current);
    const limit = current && row.text.slice(0, current.start).split("\n").length > PROMPT_LINES ? lines.length : PROMPT_LINES;
    const shown = lines.slice(0, limit);
    if (lines.length > limit) shown.push([{ text: `… ${lines.length - limit} more lines`, hit: null }]);
    const rewindable = this.rewindPresses(row.turn) !== null;
    return v_flex().id(row.key).w_full().mt(l.gap * 2).pt(l.gap).border_t(1).border_color(t.border)
      .child(this.line(`${row.key}-line`, t, l, { glyph: "❯", glyphColor: t.accent },
        v_flex().px(8).py(2).rounded(3).bg(t.raised).text_color(t.foreground)
          .children(shown.map((segments, i) => this.marked(`${row.key}-${i}`, segments, t)))))
      .when(rewindable, (el) => el.child(this.line(`${row.key}-actions`, t, l, { top: 2 },
        h_flex().justify_end().child(this.link(`${row.key}-rewind`, "rewind to here", t, (cx) => this.rewind(row.turn, cx),
          { key: "⇧R", pic: this.bufo(BUFO.rewind) })))));
  }

  rewindPresses(turnIndex) {
    if (this.source?.kind !== "claude") return null;
    return rewindPresses(this.doc.turns, turnIndex, activeBranch(this.links));
  }

  cursorTurn() {
    const block = this.doc.blocks[this.cursor];
    return block ? block.turn : this.doc.turns.length - 1;
  }

  screenLines() {
    const head = terminalRows(this.target, 0, 1);
    if (!head) return null;
    const count = Math.min(SCREEN_ROWS, head.total);
    const rows = terminalRows(this.target, head.total - count, count)?.rows ?? [];
    return rows.map((row) => row.cells.map((cell) => cell.text || " ").join("").replace(/\s+$/, ""));
  }

  rewind(turnIndex, cx) {
    if (this.source?.kind !== "claude") return this.say("Rewind works in Claude sessions");
    const presses = this.rewindPresses(turnIndex);
    if (presses === null) return this.say("Rewind only goes back to your own prompts");
    const status = agents().find((a) => a.address === this.target)?.status;
    if (!status || status === "working" || status === "blocked") return this.say("Rewind needs Claude idle at an empty prompt", "warning");
    const terminal = this.target;
    const press = (keys) => run("terminal.send_key", { keys, terminal });
    cx.spawn(async (cx) => {
      for (const key of "/rewind") {
        press(key);
        await cx.sleep(KEY_STEP_MS);
      }
      await cx.sleep(COMMAND_SETTLE_MS);
      const typed = this.screenLines();
      if (typed && promptText(typed) !== "/rewind") {
        for (let i = 0; i < "/rewind".length; i++) press("backspace");
        return this.say("Clear Claude's prompt first, then rewind", "warning");
      }
      press("enter");
      let open = false;
      for (let waited = 0; waited < PICKER_WAIT_MS; waited += PICKER_POLL_MS) {
        await cx.sleep(PICKER_POLL_MS);
        const lines = this.screenLines();
        if (!lines) { open = waited >= PICKER_BLIND_MS; if (open) break; continue; }
        if (pickerOpen(lines)) { open = true; break; }
      }
      if (!open) return this.say("The rewind picker didn't open", "warning");
      for (let i = 0; i < presses; i++) {
        press("up");
        await cx.sleep(KEY_STEP_MS);
      }
      run("pane.focus", { terminal });
      notify({ title: "Check the highlighted prompt", body: "Press Enter to choose it, Esc to cancel", icon: BUFO.rewind, timeout: 4000 });
      const overlay = props()?.overlay;
      if (overlay) closeOverlay(overlay);
    });
  }

  renderNotes(item, t, numbers) {
    const comments = this.comments().filter((c) => this.blockOf(c) === item).sort((a, b) => numbers.get(a.id) - numbers.get(b.id));
    const notes = comments.map((c) => this.renderComment(c, numbers.get(c.id), t, c.quote !== shortenQuote(item.text)));
    if (this.draft?.block === item.key) notes.push(this.renderDraft(t));
    return notes;
  }

  renderTerminalItems(t, l, numbers) {
    const loose = this.orderedComments().filter((c) => !this.blockOf(c));
    if (!loose.length) return null;
    return v_flex().id("from-terminal").flex_none().pl(l.pad).pb(l.gap / 2).border_b(1).border_color(t.border)
      .when(loose.length > LOOSE_VISIBLE, (el) => el.h(LOOSE_HEIGHT).overflow_y_scrollbar())
      .child(this.line("from-terminal-title", t, l, { top: Math.round(l.gap / 2) }, h_flex().gap(6).items_center().text_color(t.dim).child(this.bufo(BUFO.comments)).child("From the terminal")))
      .children(loose.map((c) => this.line(`loose-${c.id}`, t, l, {},
        v_flex().child(this.renderComment(c, numbers.get(c.id), t, true))
          .when(this.draft?.id === c.id, (el) => el.child(this.renderDraft(t))))));
  }

  renderActivity(item, t, l, numbers) {
    const expandable = item.lines.length > 1 || item.lines.some((line) => line.detail);
    const open = this.isExpanded(item) && expandable;
    return this.line(item.key, t, l, { cursor: item.index === this.cursor, picked: this.pickedSet.has(item.index), top: Math.round(l.gap / 2) },
      v_flex().id(`${item.key}-body`).text_color(t.dim)
        .child(h_flex().id(`${item.key}-toggle`).gap(6).cursor_pointer().hover((s) => s.text_color(t.muted))
          .on_click((_e, cx) => { this.toggleItem(item); this.cursor = item.index; this.follow = false; cx.notify(); })
          .child(div().flex_none().child("⎿"))
          .child(div().min_w(0).truncate().child(activitySummary(item)))
          .when(expandable, (row) => row.child(div().flex_none().child(open ? "▾" : "▸")).child(this.keyHint("o"))))
        .when(open, (el) => el.children(item.lines.map((line, i) =>
          v_flex().id(`${item.key}-${i}`).pl(l.gutter)
            .child(h_flex().gap(8)
              .when(line.tool, (row) => row.child(div().flex_none().text_color(t.muted).child(line.name)))
              .child(div().flex_1().min_w(0).truncate().child(line.text)))
            .when(Boolean(line.detail), (row) => row.child(v_flex().pl(l.gutter).pb(4).opacity(0.8)
              .children(line.detail.split("\n").map((text, j) => div().id(`${item.key}-${i}-${j}`).truncate().child(text || " "))))))))
        .children(this.renderNotes(item, t, numbers)));
  }

  renderComment(comment, number, t, showQuote) {
    const quote = String(comment.quote ?? "").trim().split("\n")[0];
    const note = String(comment.note ?? "").trim();
    return h_flex().id(`cm-${comment.id}`).mt(6).gap(8).items_start().pl(8).py(2)
      .border_l_2().border_color(comment.id === this.activeComment ? t.accent : t.border)
      .child(h_flex().flex_none().gap(6).items_center()
        .child(this.bufo(BUFO.comment))
        .child(div().text_color(t.accent).child(`#${number}`)))
      .child(v_flex().flex_1().min_w(0)
        .when(showQuote && Boolean(quote), (el) => el.child(div().truncate().text_color(t.dim).child(`“${quote}”`)))
        .when(Boolean(note), (el) => el.child(div().text_color(t.foreground).child(note))))
      .child(h_flex().flex_none().gap(12)
        .child(this.link(`cm-edit-${comment.id}`, "edit", t, () => this.startComment(comment), { key: "e" }))
        .child(this.link(`cm-del-${comment.id}`, "delete", t, () => this.deleteComment(comment), { key: "x" })));
  }

  renderDraft(t) {
    return v_flex().id("draft").mt(6).gap(2)
      .child(h_flex().gap(6).items_start()
        .child(div().flex_none().pt(6).child(this.bufo(BUFO.addComment)))
        .child(Textarea.new(this.draft.state).flex_1().min_w(0).px(8).py(4).rounded(3).border_1().border_color(t.accent)
          .bg(t.surface).text_color(t.foreground)))
      .child(h_flex().pl(22).gap(16)
        .child(this.link("draft-save", "save", t, () => this.saveDraft(this.draftBody(this.draft).body), { key: "⏎" }))
        .child(this.link("draft-paste", "save and paste to prompt", t, (cx) => this.paste(cx, this.saveDraft(this.draftBody(this.draft).body)), { key: "⌃⏎" }))
        .child(this.link("draft-cancel", "cancel", t, () => this.closeDraft(), { key: "esc" })));
  }

  bufo(file, size = 16) {
    return image(file).w(size).h(size).flex_none();
  }

  emptyState(file, text, color) {
    return v_flex().id("state").flex_1().p(16).gap(6).items_start().text_color(color)
      .child(this.bufo(file, 28))
      .child(div().min_w(0).child(text));
  }

  keyHint(key) {
    return div().flex_none().text_size(Math.round(this.fontSize() * 0.85)).opacity(0.6).child(key);
  }

  link(id, label, t, action, { pic = null, key = null } = {}) {
    return h_flex().id(id).flex_none().gap(6).items_center().text_color(t.dim).cursor_pointer().hover((s) => s.text_color(t.accent))
      .when(Boolean(key), (el) => el.tooltip(`${label} (${key})`))
      .on_click((_e, cx) => { cx.stop_propagation(); action(cx); cx.notify(); })
      .when(Boolean(pic), (el) => el.child(pic))
      .child(label)
      .when(Boolean(key), (el) => el.child(this.keyHint(key)));
  }

  renderBlock(block, t, l, numbers, font) {
    const cursor = block.index === this.cursor;
    const selected = this.selection?.block === block.key;
    const hits = this.hitsFor(block.key);
    const text = block.kind === "heading"
      ? div().font_bold().text_color(t.accent).child(this.marked(`${block.key}-heading`, lineSegments(headingText(block.text), hits)[0], t))
      : hits.reduce((view, hit) => view.highlight_range(hit.start, hit.end, this.hitColor(hit, t)),
        TextView.markdown(`md-${block.key}`, linkify(block.text)).selectable(true).raw_html(false)
          .font_family(font).text_size(l.size).line_height(LINE_HEIGHT).text_color(t.foreground)
          .on_selection_change((s, cx) => {
            if (!s?.text?.trim()) return;
            this.selection = { block: block.key, text: s.text };
            this.cursor = block.index;
            cx.notify();
          }));
    return this.line(block.key, t, l, { cursor, picked: this.pickedSet.has(block.index), glyph: block.lead ? "●" : "", glyphColor: t.foreground, top: l.gap },
      v_flex().id(`${block.key}-body`)
        .on_click((_e, cx) => { if (this.cursor !== block.index) { this.cursor = block.index; this.follow = false; cx.notify(); } })
        .child(text)
        .when(selected, (el) => el.child(h_flex().gap(16).pt(2)
          .child(this.link(`sel-${block.key}`, "comment on selection", t, () => this.startComment(null), { key: "c", pic: this.bufo(BUFO.addComment) }))))
        .children(this.renderNotes(block, t, numbers)));
  }

  renderHeader(t, pending) {
    const source = this.source;
    const where = source ? `${source.kind === "codex" ? "Codex " : ""}${source.machine ? `${source.machine}:` : ""}${sessionShortId(source.path)}` : this.target ?? "";
    return h_flex().id("header").flex_none().h(28).px(12).gap(8).items_center().border_b(1).border_color(t.border).bg(t.chrome).text_color(t.dim)
      .child(h_flex().flex_none().gap(6).items_center()
        .child(this.bufo(BUFO.logo, 20))
        .child(div().font_bold().text_color(t.foreground).child("Reader")))
      .child(div().id("header-source").flex_none().tooltip(source?.path ?? "").child(where))
      .when(Boolean(source?.fallback), (el) => el.child(div().flex_1().min_w(0).truncate()
        .child(source.kind === "codex" ? `no session label: newest rollout for this folder in ${dirname(source.path)}` : `no session label: newest file in ${dirname(source.path)}`)))
      .when(!source?.fallback, (el) => el.child(div().flex_1()))
      .child(h_flex().flex_none().gap(6).items_center()
        .when(pending > 0, (el) => el.child(this.bufo(BUFO.comments)))
        .child(div().text_color(pending ? t.accent : t.dim).child(`${pending} pending`)));
  }

  hints() {
    const pending = this.comments().length;
    if (this.draft) return [["⏎", "save"], ["⇧⏎", "new line"], ["⌃⏎", "save and paste to prompt"], ["esc", "cancel comment"]];
    if (this.search) return [["⏎", "search"], ["esc", "cancel"]];
    const count = this.pickedSet.size;
    if (count) return [["y", `copy ${count} block${count === 1 ? "" : "s"}`], ["j/k", this.anchor === null ? "move" : "extend"], ["space", "mark"], ["v", this.anchor === null ? "select range" : "end range"], ["esc", "clear"]];
    const lead = this.selection ? [["c", "comment on selection"]] : [];
    if (pending) {
      return [...lead, ["⌃⏎", "paste to prompt"], ["]/[", "next/prev"], ["e", "edit"], ["x", "delete"], ["c", "comment"], ["q", "close (keeps comments)"]];
    }
    const rewind = this.source?.kind === "claude" ? [["⇧R", "rewind"]] : [];
    const search = this.highlight ? ["n/N", "next/prev"] : ["/ ?", "search"];
    return [...lead, ["j/k", "move"], ["c", "comment"], ["y", "copy"], ["v", "select"], ["o", "tool calls"], ...rewind, search, ["⌃/", "keys"], ["q", "close"]];
  }

  renderSearchStatus(t) {
    if (this.search) {
      const { draft, direction } = this.search;
      const state = this.searchState(draft);
      const at = this.foundIndex(state);
      const count = !state ? "" : !state.list.length ? "no match" : at >= 0 ? `${at + 1} of ${state.list.length}` : `${state.list.length} matches`;
      return h_flex().id("search").flex_shrink(1).min_w(0).gap(6).items_center()
        .child(this.bufo(BUFO.search))
        .child(div().min_w(0).truncate().text_color(t.foreground).child(`${direction > 0 ? "/" : "?"}${draft}▏`))
        .when(Boolean(count), (el) => el.child(div().flex_none().text_color(state.list.length ? t.dim : t.muted).child(count)));
    }
    if (this.missing) {
      return h_flex().id("search").flex_shrink(1).min_w(0).gap(6).items_center()
        .child(this.bufo(BUFO.empty))
        .child(div().min_w(0).truncate().text_color(t.muted).child(`not found: ${this.missing}`));
    }
    if (!this.highlight) return null;
    const state = this.searchState(this.query);
    const at = this.foundIndex(state);
    const where = at >= 0 ? `${at + 1} of ${state.list.length}${this.found.wrapped ? ", wrapped" : ""}` : `${state.list.length} matches`;
    return h_flex().id("search").flex_shrink(1).min_w(0).gap(6).items_center()
      .child(this.bufo(BUFO.search))
      .child(div().min_w(0).truncate().text_color(t.foreground).child(`${this.direction > 0 ? "/" : "?"}${this.query}`))
      .child(div().flex_none().text_color(t.dim).child(where));
  }

  renderFooter(t, pending) {
    const status = this.draft ? null : this.renderSearchStatus(t);
    return h_flex().id("footer").flex_none().h(32).px(12).gap(14).items_center().border_t(1).border_color(t.border).bg(t.chrome)
      .when(pending > 0 && !this.draft, (el) => el.child(div().flex_none().text_color(t.accent).child(`${pending} pending`)))
      .when(Boolean(status), (el) => el.child(status))
      .children(this.hints().map(([key, about], i) => h_flex().id(`hint-${i}`).flex_none().gap(6)
        .child(div().text_color(t.foreground).child(key))
        .child(div().text_color(t.dim).child(about))))
      .child(div().flex_1())
      .when(pending > 0 && !this.draft, (el) => el.child(h_flex().id("paste").flex_none().pl(6).pr(10).py(2).gap(6).items_center().rounded(4).cursor_pointer()
        .bg(t.solid).text_color(t.solid_foreground).hover((s) => s.opacity(0.85))
        .on_click((_e, cx) => { cx.stop_propagation(); this.paste(cx); cx.notify(); })
        .child(this.bufo(BUFO.comments))
        .child(div().child("Paste to prompt"))
        .child(this.keyHint("⌃⏎"))));
  }

  render(cx) {
    const label = this.labelPath();
    if (this.source && label && label !== this.source.label && !this.loading) this.load(cx);
    const t = theme();
    this.pickedSet = new Set(this.picked());
    const font = settings().font_family ?? "JetBrains Mono";
    const l = this.layout();
    const ordered = this.orderedComments();
    const numbers = new Map(ordered.map((c, i) => [c.id, i + 1]));
    const rows = this.rows();
    const loose = this.error || this.unsupported ? null : this.renderTerminalItems(t, l, numbers);
    const body = this.unsupported
      ? this.emptyState(BUFO.empty, this.unsupported, t.muted)
      : this.error
      ? this.emptyState(BUFO.error, this.error, t.blocked)
      : this.loading && !this.doc.blocks.length
        ? div().flex_1().p(16).text_color(t.dim).child("Reading the transcript…")
        : v_flex().id("reader-scroll").flex_1().min_h(0).overflow_y_scrollbar().track_scroll(this.scroll).pl(l.pad).pb(l.gap * 2)
          .children(rows.map((row) => {
            if (row.type === "earlier") {
              return this.line("earlier", t, l, { top: l.gap },
                this.link("earlier-btn", `↑ load ${this.firstTurn} earlier turns`, t, () => this.loadEarlier(false), { key: "g" }));
            }
            if (row.type === "prompt") return this.renderPrompt(row, t, l);
            if (row.type === "activity") return this.renderActivity(row, t, l, numbers);
            return this.renderBlock(row, t, l, numbers, font);
          }))
          .when(!rows.length, (el) => el.child(this.emptyState(BUFO.empty, "No messages yet", t.dim)));
    return v_flex().id("root").size_full().min_h(0).bg(t.background).text_color(t.foreground)
      .font_family(font).text_size(l.size).line_height(LINE_HEIGHT)
      .track_focus(this.handle).on_key_down((e, cx) => this.onKey(e, cx))
      .child(this.renderHeader(t, ordered.length))
      .when(Boolean(loose), (el) => el.child(loose))
      .child(body)
      .child(this.renderFooter(t, ordered.length));
  }
}
