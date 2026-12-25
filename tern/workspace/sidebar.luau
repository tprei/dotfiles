--!strict
local chords = require("keys")
local duration = require("duration")

type State = "idle" | "working" | "waiting" | "done" | "failed" | "exited"
type Color = "red" | "orange" | "yellow" | "green" | "aqua" | "blue" | "purple" | "gray"

type Link = "ok" | "connecting" | "stalled" | "down"
type Sub = { name: string, state: "working" | "waiting" | "done" | "failed", doing: string? }
type Kids = { total: number, finished: number, waiting: number, working: number, failed: number }

type Check = { name: string, state: "pass" | "fail" | "running" | "skipped", url: string? }
type Pr = {
	number: number,
	title: string,
	url: string,
	branch: string,
	base: string,
	state: "open" | "draft",
	review: "approved" | "changes" | "pending" | "none",
	ci: "pass" | "fail" | "running" | "none",
	failed: number,
	passed: number,
	total: number,
	unpushed: boolean,
	current: boolean,
	checks: { Check },
}
type Stack = { prs: { Pr }, ci: "pass" | "fail" | "running" | "none", label: string }

type Item = {
	id: string,
	kind: "agent" | "term",
	title: string,
	host: string,
	link: Link,
	state: State,
	busy: boolean,
	focused: boolean,
	digit: number?,
	model: string?,
	place: string?,
	branch: string?,
	changes: string?,
	stack: Stack?,
	since: number?,
	ask: string?,
	preview: string?,
	gist: string?,
	subs: { Sub },
	fork_of: string?,
	notes: number,
	pinned: boolean,
	depth: number,
	last: boolean,
	guides: string,
	folded: boolean,
	hidden: boolean,
	kids: Kids?,
	context: number?,
	cost: number?,
}

type Group = {
	id: string,
	name: string,
	color: Color,
	collapsed: boolean,
	current: boolean,
	locked: boolean,
	digit: number?,
	working: number,
	waiting: number,
	done: number,
	leak: { id: string, title: string, ask: string?, since: number? }?,
	items: { Item },
}

type Pin = { id: string, title: string, state: State, where: string, since: number?, ask: string? }
type Chip = { id: string, title: string, state: State, digit: number? }
type Recent = { id: string, title: string, place: string?, host: string, at: number? }
type Attention = { id: string, title: string, where: string, ask: string?, since: number? }
type Meter = { provider: string, short: string, used: number, state: string, reset_ms: number? }
type Usage = { day_usd: number?, hours: { number }, meters: { Meter }, stale: boolean }

type Rail = {
	now: number,
	clock_ms: number,
	compact: boolean,
	hints: boolean,
	working: number,
	waiting: number,
	done: number,
	notes: number,
	attention: Attention?,
	back: string?,
	pinned: { Pin },
	groups: { Group },
	strip: { Chip },
	recent: { Recent },
	keys: { [string]: string },
	usage: Usage?,
}

type Ev = "click" | "contextmenu" | "drop"

type Props = {
	class: string?,
	text: string?,
	attrs: { [string]: string }?,
	on: { Ev }?,
	drag: string?,
	svg: string?,
	motion: boolean?,
}

type Rec = {
	parent: string,
	class: string,
	text: string?,
	attrs: { [string]: string? },
	binds: { [string]: boolean },
	drag: string?,
	svg: string?,
	kids: { string },
}

type Click = { name: string, value: string }
type Target =
	{ kind: "agent", id: string, title: string, pinned: boolean, child: boolean, parent: boolean, folded: boolean }
	| { kind: "term" | "pin", id: string, title: string }
	| { kind: "folder", id: string, title: string, locked: boolean, color: Color }
type Timer = { read: () -> string, rec: Rec }
type MenuRow = { id: string, label: string, keys: string?, disabled: boolean?, destructive: boolean? }

type Pass = {
	ui: PaneUI,
	model: Rail,
	seen: { [string]: Rec },
	kids: { [string]: { string } },
	born: { [string]: boolean },
	clicks: { [string]: Click },
	targets: { [string]: Target },
	folders: { [string]: string },
	homes: { [string]: string },
	timers: { [string]: Timer },
}

local BUFO: { [string]: string } = {
	working = "work",
	waiting = "wait",
	done = "done",
	failed = "fail",
}

local WORD: { [string]: string } = {
	idle = "idle",
	working = "working",
	waiting = "needs you",
	done = "done",
	failed = "failed",
	exited = "exited",
}

local PROVIDER: { [string]: string } = {
	anthropic = "Claude",
	["openai-codex"] = "Codex",
	openai = "OpenAI",
	zai = "Z.ai",
	["google-antigravity"] = "Antigravity",
	["github-copilot"] = "Copilot",
	cursor = "Cursor",
	["opencode-go"] = "OpenCode",
}

local METER_TONE: { [string]: string } = {
	exhausted = "bad",
	run_out = "bad",
	hot = "warm",
	near = "warm",
	on_pace = "fine",
	spare = "fine",
}

local LINK: { [string]: string } = {
	connecting = "connecting",
	stalled = "stalled",
	down = "offline",
}

local COLORS: { Color } = { "red", "orange", "yellow", "green", "aqua", "blue", "purple", "gray" }

local COLOR_NAME: { [string]: string } = {
	red = "Red",
	orange = "Orange",
	yellow = "Yellow",
	green = "Green",
	aqua = "Aqua",
	blue = "Blue",
	purple = "Purple",
	gray = "Gray",
}

type Ask = { title: string, message: string?, confirm: string }

local STOP: Ask = { title = "Stop %s? Its work in progress is lost.", confirm = "Stop" }
local CLOSE_ITEM: Ask = { title = "Close %s? What runs in it ends.", confirm = "Close" }
local CLOSE_FOLDER: Ask = {
	title = "Close %s and every terminal in it?",
	message = "On every machine that has this folder.",
	confirm = "Close",
}

local function svg(body: string): string
	return '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round">'
		.. body
		.. "</svg>"
end

local ICONS: { [string]: string } = {
	search = svg('<circle cx="11" cy="11" r="8"/><path d="m21 21-4.3-4.3"/>'),
	more = svg('<circle cx="12" cy="12" r="1"/><circle cx="19" cy="12" r="1"/><circle cx="5" cy="12" r="1"/>'),
	open = svg('<path d="m6 9 6 6 6-6"/>'),
	shut = svg('<path d="m9 18 6-6-6-6"/>'),
	pin = svg(
		'<path d="M12 17v5"/><path d="M9 10.76a2 2 0 0 1-1.11 1.79l-1.78.9A2 2 0 0 0 5 15.24V16a1 1 0 0 0 1 1h12a1 1 0 0 0 1-1v-.76a2 2 0 0 0-1.11-1.79l-1.78-.9A2 2 0 0 1 15 10.76V7a1 1 0 0 1 1-1 2 2 0 0 0 0-4H8a2 2 0 0 0 0 4 1 1 0 0 1 1 1z"/>'
	),
	lock = svg('<rect width="18" height="11" x="3" y="11" rx="2" ry="2"/><path d="M7 11V7a5 5 0 0 1 10 0v4"/>'),
	fork = svg(
		'<circle cx="12" cy="18" r="3"/><circle cx="6" cy="6" r="3"/><circle cx="18" cy="6" r="3"/><path d="M18 9v2c0 .6-.4 1-1 1H7c-.6 0-1-.4-1-1V9"/><path d="M12 12v3"/>'
	),
	subs = svg(
		'<path d="M21 12h-8"/><path d="M21 6H8"/><path d="M21 18h-8"/><path d="M3 6v4c0 1.1.9 2 2 2h3"/><path d="M3 10v6c0 1.1.9 2 2 2h3"/>'
	),
	note = svg('<path d="M21 15a2 2 0 0 1-2 2H7l-4 4V5a2 2 0 0 1 2-2h14a2 2 0 0 1 2 2z"/>'),
	back = svg('<path d="M9 14 4 9l5-5"/><path d="M4 9h10.5a5.5 5.5 0 0 1 5.5 5.5a5.5 5.5 0 0 1-5.5 5.5H11"/>'),
	plus = svg('<path d="M5 12h14"/><path d="M12 5v14"/>'),
	term = svg('<path d="m4 17 6-6-6-6"/><path d="M12 19h8"/>'),
	branch = svg('<path d="M6 3v12"/><circle cx="18" cy="6" r="3"/><circle cx="6" cy="18" r="3"/><path d="M18 9a9 9 0 0 1-9 9"/>'),
	ci_fail = svg('<circle cx="12" cy="12" r="9"/><path d="m9 9 6 6m0-6-6 6"/>'),
	ci_running = svg('<circle cx="12" cy="12" r="9"/><path d="M12 7v5l3 2"/>'),
	ci_pass = svg('<path d="m5 12 4 4L19 6"/>'),
	ci_none = svg('<circle cx="12" cy="12" r="9"/><path d="M9 12h6"/>'),
	unpushed = svg('<path d="M12 16V4m-5 5 5-5 5 5M5 19h14"/>'),
	clear = svg('<path d="M18 6 6 18"/><path d="m6 6 12 12"/>'),
	folder = svg(
		'<path fill="currentColor" fill-opacity="0.3" d="M20 20a2 2 0 0 0 2-2V8a2 2 0 0 0-2-2h-7.9a2 2 0 0 1-1.69-.9L9.6 3.9A2 2 0 0 0 7.93 3H4a2 2 0 0 0-2 2v13a2 2 0 0 0 2 2Z"/>'
	),
	folderOpen = svg(
		'<path d="m6 14 1.5-2.9A2 2 0 0 1 9.24 10H20a2 2 0 0 1 1.94 2.5l-1.54 6a2 2 0 0 1-1.95 1.5H4a2 2 0 0 1-2-2V5a2 2 0 0 1 2-2h3.9a2 2 0 0 1 1.69.9l.81 1.2a2 2 0 0 0 1.67.9H18a2 2 0 0 1 2 2v2"/>'
	),
}

local MORE = "hd/more"
local RECENT = "rec/h"
local CLOSE_PICKED = "sel/close"
local CLEAR_PICKED = "sel/clear"
local CATCHER = "sel/keys"
local CLICK_SETTLE_MS = 50
local NAMED = 3
local TOPIC = 14

local MOTION: { flip: number?, bounce: number?, exit: number? } = { flip = 180, bounce = 0, exit = 140 }
local DRAG: { threshold: number?, axis: ("x" | "y" | "both")? } = { threshold = 6, axis = "y" }
local NONE: { [string]: string } = {}
local NO_EVENTS: { Ev } = {}
local CLICK: { Ev } = { "click" }
local MENU: { Ev } = { "click", "contextmenu" }
local DROP: { Ev } = { "drop" }
local EMPTY: { string } = {}

local prev: { [string]: Rec } = {}
local top: { string } = {}
local clicks: { [string]: Click } = {}
local targets: { [string]: Target } = {}
local folders: { [string]: string } = {}
local homes: { [string]: string } = {}
local timers: { [string]: Timer } = {}
local pending: { [string]: Click } = {}
local visible: { Item } = {}
local picked: { [string]: boolean } = {}
local anchor: string? = nil
local catching = false
local keys: { [string]: string } = {}
local clock = 0
local last: Rail? = nil
local recentOpen = false

local function elapsed(ms: number): string
	local s = math.max(0, math.floor(ms / 1000))
	if s < 60 then
		return s .. "s"
	end
	if s < 3600 then
		return math.floor(s / 60) .. "m"
	end
	return math.floor(s / 3600) .. "h " .. string.format("%02dm", math.floor(s % 3600 / 60))
end

local function put(p: Pass, key: string, parent: string, tag: string, props: Props): Rec
	local ui = p.ui
	local rec: Rec
	local old = prev[key]
	if old then
		old.parent = parent
		rec = old
	else
		ui.el(key, parent, tag)
		local fresh: Rec = { parent = parent, class = "", attrs = {}, binds = {}, kids = {} }
		rec = fresh
		p.born[key] = true
		if props.motion then
			ui.motion(key, MOTION)
		end
	end
	local class = props.class or ""
	if class ~= rec.class then
		rec.class = class
		ui.classes(key, class)
	end
	if props.text ~= rec.text then
		rec.text = props.text
		ui.text(key, props.text or "")
	end
	local attrs = props.attrs or NONE
	for name, value in attrs do
		if rec.attrs[name] ~= value then
			rec.attrs[name] = value
			ui.attr(key, name, value)
		end
	end
	for name in rec.attrs do
		if attrs[name] == nil then
			rec.attrs[name] = nil
			ui.unset(key, name)
		end
	end
	local events: { Ev } = props.on or NO_EVENTS
	for i = 1, #events do
		local ev: Ev = events[i]
		if not rec.binds[ev] then
			rec.binds[ev] = true
			ui.bind(key, ev)
			if ev == "contextmenu" then
				ui.shortcut(key, "shift+f10", "menu")
			end
		end
	end
	local payload = props.drag
	if payload and payload ~= rec.drag then
		rec.drag = payload
		ui.drag(key, payload, DRAG)
	end
	local markup = props.svg
	if markup and markup ~= rec.svg then
		rec.svg = markup
		ui.svg(key, markup)
	end
	p.seen[key] = rec
	local list = p.kids[parent]
	if list == nil then
		list = {}
		p.kids[parent] = list
	end
	table.insert(list, key)
	return rec
end

local function el(p: Pass, key: string, parent: string, tag: string, props: Props): string
	put(p, key, parent, tag, props)
	return key
end

local function arrange(ui: PaneUI, parent: string, have: { string }, want: { string }, born: { [string]: boolean })
	local wanted: { [string]: boolean } = {}
	for _, k in want do
		wanted[k] = true
	end
	local now: { string } = {}
	for _, k in have do
		if wanted[k] then
			table.insert(now, k)
		end
	end
	for _, k in want do
		if born[k] then
			table.insert(now, k)
		end
	end
	local same = #now == #want
	if same then
		for i, k in want do
			if now[i] ~= k then
				same = false
				break
			end
		end
	end
	if same then
		return
	end
	local at: { [string]: number } = {}
	for i, k in now do
		at[k] = i
	end
	local tails: { number } = {}
	local tailAt: { number } = {}
	local back: { [number]: number } = {}
	for i, k in want do
		local x = at[k]
		if x then
			local lo, hi = 1, #tails
			while lo <= hi do
				local mid = (lo + hi) // 2
				if tailAt[mid] < x then
					lo = mid + 1
				else
					hi = mid - 1
				end
			end
			tails[lo] = i
			tailAt[lo] = x
			back[i] = if lo > 1 then tails[lo - 1] else 0
		end
	end
	local stays: { [number]: boolean } = {}
	local i: number? = tails[#tails]
	while i ~= nil and i > 0 do
		stays[i] = true
		i = back[i]
	end
	for j = #want, 1, -1 do
		if not stays[j] then
			ui.insert(want[j], parent, want[j + 1])
		end
	end
end

local function settle(p: Pass)
	local rootWant = p.kids[""] or EMPTY
	arrange(p.ui, "", top, rootWant, p.born)
	top = rootWant
	for key, rec in p.seen do
		local want = p.kids[key] or EMPTY
		arrange(p.ui, key, rec.kids, want, p.born)
		rec.kids = want
	end
	for key, rec in prev do
		if p.seen[key] == nil and (rec.parent == "" or p.seen[rec.parent] ~= nil) then
			p.ui.remove(key)
		end
	end
	prev = p.seen
end

local function label(p: Pass, key: string, parent: string, class: string, text: string): string
	return el(p, key, parent, "span", { class = class, text = text })
end

local function icon(p: Pass, key: string, parent: string, name: string, class: string?): string
	return el(p, key, parent, "span", {
		class = "ico" .. (if class then " " .. class else ""),
		svg = ICONS[name],
		attrs = { ["aria-hidden"] = "true" },
	})
end

local function bufo(p: Pass, key: string, parent: string, name: string): string
	return el(p, key, parent, "span", { class = "bufo b-" .. name, attrs = { ["aria-hidden"] = "true" } })
end

local function keycap(p: Pass, key: string, parent: string, id: string)
	local bound = p.model.keys[id]
	if bound then
		el(p, key, parent, "span", { class = "kcs" })
		for at, cap in string.split(chords.caps(bound), " ") do
			label(p, `{key}/{at}`, key, "kc", cap)
		end
	end
end

local function hint(p: Pass, key: string, parent: string, id: string)
	if p.model.hints then
		keycap(p, key, parent, id)
	end
end

local function ticking(p: Pass, key: string, parent: string, class: string, read: () -> string)
	p.timers[key] = { read = read, rec = put(p, key, parent, "span", { class = class, text = read() }) }
end

local function timer(p: Pass, key: string, parent: string, class: string, since: number, suffix: string)
	ticking(p, key, parent, class, function(): string
		return elapsed(clock - since) .. suffix
	end)
end

local function countdown(p: Pass, key: string, parent: string, reset_ms: number, lead: string)
	local due = reset_ms - p.model.clock_ms + p.model.now
	ticking(p, key, parent, "pr", function(): string
		local left = due - clock
		return if left > 0 then lead .. duration.span(left) else "reset due"
	end)
end

local function waited(p: Pass, key: string, parent: string, state: State, since: number?)
	if state == "waiting" and since then
		el(p, key, parent, "span", { class = "slot" })
		timer(p, key .. "/w", key, "wait", since, "")
	end
end

local function avatar(p: Pass, key: string, parent: string, state: State)
	el(p, key, parent, "span", { class = "av", attrs = { ["aria-hidden"] = "true" } })
	local b = BUFO[state]
	if b then
		bufo(p, key .. "/b", key, b)
	else
		el(p, key .. "/b", key, "span", { class = "dot st-" .. state })
	end
end

local function topic(title: string): (string?, string)
	local head, rest = string.match(title, "^([%u%d%-]+): (.+)$")
	if head and rest and #head <= TOPIC and string.find(head, "%u") ~= nil then
		return head, rest
	end
	return nil, title
end

local function titled(p: Pass, key: string, parent: string, title: string)
	local head, rest = topic(title)
	if head then
		label(p, key .. "/tp", parent, "tp", head)
	end
	label(p, key .. "/t", parent, "t", rest)
end

local function glyph(p: Pass, key: string, parent: string, name: string, title: string, n: number?)
	el(p, key, parent, "span", { class = "gl", attrs = { title = title } })
	icon(p, key .. "/i", key, name)
	if n then
		label(p, key .. "/n", key, "gn", tostring(n))
	end
end

local function button(p: Pass, key: string, parent: string, class: string, title: string, click: Click): string
	el(p, key, parent, "button", { class = class, attrs = { ["aria-label"] = title, title = title }, on = CLICK })
	p.clicks[key] = click
	return key
end

local function header(p: Pass)
	local m = p.model
	el(p, "hd", "ws", "header", { class = "hd" })
	button(p, "hd/find", "hd", "btn find", "Jump to a folder or terminal", { name = "cmd", value = "search" })
	icon(p, "hd/find/i", "hd/find", "search")
	label(p, "hd/find/l", "hd/find", "lbl", "Jump to…")
	hint(p, "hd/find/k", "hd/find", "overview")
	if m.notes > 0 then
		local said = if m.notes == 1 then "1 comment to send" else m.notes .. " comments to send"
		button(p, "hd/notes", "hd", "btn icon notes", said, { name = "cmd", value = "review" })
		icon(p, "hd/notes/i", "hd/notes", "note")
		label(p, "hd/notes/c", "hd/notes", "badge", tostring(m.notes))
		hint(p, "hd/notes/k", "hd/notes", "comments")
	end
	el(p, MORE, "hd", "button", {
		class = "btn icon",
		attrs = { ["aria-label"] = "More", title = "More", ["aria-haspopup"] = "menu" },
		on = CLICK,
	})
	icon(p, MORE .. "/i", MORE, "more")
end

local function attention(p: Pass)
	local a = p.model.attention
	if a == nil then
		return
	end
	local n = p.model.waiting
	local text = if n == 1 then "1 needs you" else n .. " need you"
	button(p, "att", "ws", "line att", text, { name = "attention", value = "" })
	bufo(p, "att/b", "att", "wait")
	label(p, "att/t", "att", "t", text)
	if a.since then
		timer(p, "att/w", "att", "since", a.since, "")
	end
	hint(p, "att/k", "att", "next_attention")
end

local function returnLine(p: Pass)
	local back = p.model.back
	if back == nil then
		return
	end
	local text = "Back to " .. back
	button(p, "back", "ws", "line back", text, { name = "back", value = "" })
	icon(p, "back/i", "back", "back")
	label(p, "back/t", "back", "t", text)
	hint(p, "back/k", "back", "back")
end

local function sectionHead(p: Pass, key: string, parent: string, text: string, chordId: string)
	el(p, key, parent, "div", { class = "sec-h" })
	label(p, key .. "/t", key, "sec-t", text)
	hint(p, key .. "/k", key, chordId)
end

local function pinned(p: Pass)
	local pins = p.model.pinned
	if #pins == 0 then
		return
	end
	el(p, "pins", "list", "section", { class = "sec", attrs = { ["aria-label"] = "Pinned" } })
	sectionHead(p, "pins/h", "pins", "Pinned", "toggle_pin")
	for _, pin in pins do
		local key = "p:" .. pin.id
		el(p, key, "pins", "button", {
			class = "row arow st-" .. pin.state,
			attrs = { ["aria-label"] = pin.title .. ", " .. WORD[pin.state] },
			on = MENU,
			motion = true,
		})
		p.clicks[key] = { name = "open", value = pin.id }
		local target: Target = { kind = "pin", id = pin.id, title = pin.title }
		p.targets[key] = target
		local l1 = el(p, key .. "/1", key, "span", { class = "l1" })
		avatar(p, key .. "/av", l1, pin.state)
		titled(p, key, l1, pin.title)
		waited(p, key .. "/s", l1, pin.state, pin.since)
	end
end

local function details(p: Pass, a: Item, key: string)
	local code = a.branch ~= nil or a.changes ~= nil
	local run = a.model ~= nil or a.fork_of ~= nil or a.pinned or a.notes > 0
	if code or run then
		local m = el(p, key .. "/m", key, "span", { class = "meta" })
		if code then
			local c = el(p, m .. "/c", m, "span", { class = "ml ml-code" })
			local branch = a.branch
			if branch then
				el(p, c .. "/b", c, "span", { class = "mb", attrs = { title = branch } })
				icon(p, c .. "/b/i", c .. "/b", "branch")
				label(p, c .. "/b/t", c .. "/b", "mt", branch)
			end
			local changes = a.changes
			if changes then
				label(p, c .. "/x", c, "mf", changes)
			end
		end
		if run then
			local r = el(p, m .. "/r", m, "span", { class = "ml ml-run" })
			local model = a.model
			if model then
				label(p, r .. "/m", r, "mf", model)
			end
			local fork = a.fork_of
			if fork then
				local f = el(p, key .. "/fork", r, "span", { class = "mf mk", attrs = { title = "Fork of " .. fork } })
				icon(p, f .. "/i", f, "fork")
				label(p, f .. "/t", f, "mt", fork)
			end
			if a.pinned then
				glyph(p, key .. "/pin", r, "pin", "Pinned")
			end
			if a.notes > 0 then
				glyph(p, key .. "/n", r, "note", a.notes .. (if a.notes == 1 then " pending comment" else " pending comments"), a.notes)
			end
		end
	end
	if #a.subs == 0 then
		return
	end
	local tree = el(p, key .. "/tree", key, "span", { class = "tree" })
	for i, s in a.subs do
		local k = key .. "/sub/" .. i
		el(p, k, tree, "span", { class = "sub st-" .. s.state })
		el(p, k .. "/dot", k, "span", { class = "dot st-" .. s.state, attrs = { title = WORD[s.state] } })
		label(p, k .. "/n", k, "sn", s.name)
		if s.doing then
			label(p, k .. "/d", k, "sd", s.doing)
		end
	end
end

local KID_SEGMENTS = 6
local HOT_CONTEXT = 80
local GUIDE_LEVELS = 2

local function plural(n: number, one: string, many: string): string
	return n .. " " .. (if n == 1 then one else many)
end

local CI_TONE = { fail = "st-failed", running = "st-working", pass = "st-done", none = "st-idle" }
local UNPUSHED = "Local commits not pushed"

local function prChip(p: Pass, key: string, l1: string, item: Item, stack: Stack)
	local count = #stack.prs
	local unpushed = false
	local failing = 0
	for _, pr in stack.prs do
		unpushed = unpushed or pr.unpushed
		if pr.ci == "fail" then
			failing += 1
		end
	end
	local title = if count == 1 then "Pull request " .. stack.label else plural(count, "pull request", "pull requests")
	if stack.ci == "fail" then
		title ..= if count == 1 then ", checks failing" else ", " .. failing .. " failing"
	elseif stack.ci == "running" then
		title ..= ", checks running"
	elseif stack.ci == "pass" then
		title ..= ", checks passed"
	else
		title ..= ", no checks"
	end
	if unpushed then
		title ..= ". " .. UNPUSHED
	end
	local chip = el(p, key .. "/prs", l1, "button", {
		class = "pr-chip " .. CI_TONE[stack.ci],
		attrs = { ["aria-label"] = title, ["aria-haspopup"] = "dialog", title = title },
		on = CLICK,
	})
	p.clicks[chip] = { name = "prs", value = item.id }
	icon(p, chip .. "/i", chip, "ci_" .. stack.ci, "pr-state")
	label(p, chip .. "/label", chip, "pr-label", stack.label)
	if unpushed then
		local mark = el(p, chip .. "/unpushed", chip, "span", {
			class = "pr-unpushed",
			attrs = { title = UNPUSHED, ["aria-hidden"] = "true" },
		})
		icon(p, mark .. "/i", mark, "unpushed")
	end
end

local function rollup(p: Pass, key: string, l1: string, kids: Kids)
	local said = kids.finished .. " of " .. plural(kids.total, "agent", "agents") .. " finished"
	local k = el(p, key .. "/kids", l1, "span", { class = "kids", attrs = { title = said } })
	local bar = el(p, k .. "/bar", k, "span", { class = "kbar" })
	local parts: { { name: string, n: number } } = {
		{ name = "finished", n = kids.finished },
		{ name = "waiting", n = kids.waiting },
		{ name = "failed", n = kids.failed },
		{ name = "working", n = kids.working },
	}
	local scale = math.min(1, KID_SEGMENTS / kids.total)
	local index = 0
	for _, part in parts do
		local segments = if part.n == 0 then 0 else math.max(1, math.floor(part.n * scale + 0.5))
		for _ = 1, segments do
			index += 1
			el(p, bar .. "/" .. index, bar, "span", { class = "ks ks-" .. part.name })
		end
	end
end

local function money(cost: number): string
	if cost >= 9.95 then
		return string.format("$%.0f", cost)
	end
	return string.format("$%.1f", cost)
end

local function exact(cost: number): string
	return string.format("$%.2f", cost)
end

local function usage(p: Pass, key: string, l1: string, a: Item)
	local cost, context = a.cost, a.context
	local hot = if context ~= nil and context >= HOT_CONTEXT then context else nil
	if cost == nil and hot == nil then
		return
	end
	local said: { string } = {}
	if context ~= nil then
		table.insert(said, "Context " .. context .. "% used")
	end
	if cost ~= nil then
		table.insert(said, exact(cost) .. (if a.kids then " across this thread" else " this session"))
	end
	local u = el(p, key .. "/use", l1, "span", {
		class = if hot then "use hot" else "use",
		attrs = { title = table.concat(said, ", ") },
	})
	if cost ~= nil then
		label(p, u .. "/c", u, "uc", money(cost))
	end
	if hot then
		label(p, u .. "/p", u, "up", hot .. "%")
	end
end

local function gauge(p: Pass, key: string, a: Item)
	local cost, context = a.cost, a.context
	if cost == nil and context == nil then
		return
	end
	local g = el(p, key .. "/gauge", key, "span", {
		class = if context ~= nil and context >= HOT_CONTEXT then "gauge hot" else "gauge",
	})
	if context ~= nil then
		label(p, g .. "/p", g, "gp", context .. "%")
		local bar = el(p, g .. "/b", g, "span", { class = "gb" })
		el(p, bar .. "/f", bar, "span", { class = "cxf cx-" .. math.floor(context / 10 + 0.5) })
	end
	if cost ~= nil then
		label(p, g .. "/c", g, "gc", exact(cost))
	end
end

local function threadSummary(p: Pass, key: string, kids: Kids)
	local s = el(p, key .. "/ksum", key, "span", { class = "ksum" })
	if kids.waiting > 0 then
		label(p, s .. "/w", s, "kw kw-waiting", plural(kids.waiting, "needs you", "need you"))
	end
	if kids.failed > 0 then
		label(p, s .. "/f", s, "kw kw-failed", kids.failed .. " failed")
	end
	if kids.working > 0 then
		label(p, s .. "/r", s, "kw", kids.working .. " working")
	end
	if kids.finished > 0 then
		label(p, s .. "/d", s, "kw", kids.finished .. " done")
	end
end

local function hostTag(p: Pass, key: string, parent: string, item: Item)
	local tag = el(p, key .. "/at", parent, "span", { class = "at", attrs = { ["aria-hidden"] = "true" } })
	label(p, tag .. "/name", tag, "host", item.host)
	local link = LINK[item.link]
	if link then
		label(p, tag .. "/link", tag, "link link-" .. item.link, link)
	end
end

local function agentContent(p: Pass, a: Item, key: string, l1: string, tagged: boolean)
	local open = not p.model.compact
	local card = a.focused and open
	local kids = a.kids
	avatar(p, key .. "/av", l1, a.state)
	if kids then
		icon(p, key .. "/kc", l1, if a.folded then "shut" else "open", "chev")
	end
	titled(p, key, l1, a.title)
	if kids then
		rollup(p, key, l1, kids)
		if a.folded and open then
			threadSummary(p, key, kids)
		end
	end
	if not card and a.state ~= "waiting" then
		usage(p, key, l1, a)
	end
	local n = #a.subs
	if not card and (a.pinned or a.fork_of or a.notes > 0 or n > 0) then
		local marks = el(p, key .. "/marks", l1, "span", { class = "marks" })
		if a.notes > 0 then
			glyph(p, key .. "/n", marks, "note", a.notes .. (if a.notes == 1 then " pending comment" else " pending comments"), a.notes)
		end
		if n > 0 then
			glyph(p, key .. "/subs", marks, "subs", n .. (if n == 1 then " subagent" else " subagents"), n)
		end
		if a.pinned then
			glyph(p, key .. "/pin", marks, "pin", "Pinned")
		end
		if a.fork_of then
			glyph(p, key .. "/fork", marks, "fork", "Fork of " .. a.fork_of)
		end
	end
	local question = if open and a.state == "waiting" then a.ask or a.preview else nil
	waited(p, key .. "/s", l1, a.state, a.since)
	local said = question or (if open then a.gist else nil)
	local stack = a.stack
	local chip = stack ~= nil and open
	if said or chip then
		local line = el(p, key .. "/2", key, "span", { class = if question then "say asks" else "say" })
		label(p, key .. "/x", line, "sx", said or "")
		if tagged then
			hostTag(p, key, line, a)
		end
		if stack and chip then
			prChip(p, key, line, a, stack)
		end
	elseif tagged then
		hostTag(p, key, l1, a)
	end
	if card then
		gauge(p, key, a)
		details(p, a, key)
	end
end

local function hostText(item: Item): string
	local link = LINK[item.link]
	return if link then item.host .. ", " .. link else item.host
end

local function itemRow(p: Pass, item: Item, parent: string, group: string, tagged: boolean)
	local key = "i:" .. item.id
	local agent = item.kind == "agent"
	local said = item.title
	if agent then
		said ..= ", " .. WORD[item.state]
	elseif item.busy then
		said ..= ", busy terminal"
	else
		said ..= ", terminal"
	end
	local title = item.title
	if item.host ~= "" then
		local host = hostText(item)
		said ..= ", " .. host
		title ..= "\n" .. host
	end
	local kids = item.kids
	if kids then
		said ..= ", parent of " .. plural(kids.total, "agent", "agents")
		if item.folded then
			said ..= ", folded"
		end
	end
	local class = "row item " .. (if agent then "arow st-" .. item.state else "trow")
	if item.focused then
		class ..= " cur"
	end
	if item.depth > 0 then
		class ..= if item.last then " kid kid-last" else " kid"
	end
	if picked[item.id] then
		class ..= " sel"
	end
	p.homes[item.id] = group
	el(p, key, parent, "button", {
		class = class,
		attrs = {
			["aria-label"] = said,
			["aria-current"] = tostring(item.focused),
			["aria-pressed"] = tostring(picked[item.id] == true),
			["aria-haspopup"] = "menu",
			["aria-level"] = tostring(item.depth + 1),
			["data-depth"] = tostring(math.min(item.depth, 3)),
			title = title,
		},
		on = MENU,
		drag = item.id,
		motion = true,
	})
	p.clicks[key] = { name = "open", value = item.id }
	local l1 = el(p, key .. "/1", key, "span", { class = "l1" })
	for level = 1, math.min(#item.guides, GUIDE_LEVELS) do
		if string.sub(item.guides, level, level) == "1" then
			el(p, key .. "/kg" .. level, key, "span", { class = "kg kg-" .. level, attrs = { ["aria-hidden"] = "true" } })
		end
	end
	if agent then
		p.targets[key] = {
			kind = "agent",
			id = item.id,
			title = item.title,
			pinned = item.pinned,
			child = item.depth > 0,
			parent = kids ~= nil,
			folded = item.folded,
		}
		agentContent(p, item, key, l1, tagged)
	else
		p.targets[key] = { kind = "term", id = item.id, title = item.title }
		local box = el(p, key .. "/av", l1, "span", { class = "av" })
		icon(p, key .. "/i", box, "term", "prompt")
		label(p, key .. "/t", l1, "t", item.title)
		if item.busy then
			el(p, key .. "/busy", l1, "span", { class = "dot busy-term", attrs = { title = "Busy" } })
		end
		if tagged then
			hostTag(p, key, l1, item)
		end
	end
	local stack = item.stack
	if stack and (not agent or p.model.compact) then
		prChip(p, key, l1, item, stack)
	end
	if p.model.hints and item.digit then
		keycap(p, key .. "/d", l1, "terminal_" .. item.digit)
	end
end

local function sharedHost(g: Group): Item?
	local first = g.items[1]
	if first == nil or first.host == "" then
		return nil
	end
	for _, item in g.items do
		if item.host ~= first.host or item.link ~= first.link then
			return nil
		end
	end
	return first
end

local function groupHead(p: Pass, g: Group, key: string)
	local h = key .. "/h"
	local shared = sharedHost(g)
	local said = g.name
	if shared then
		said ..= ", " .. hostText(shared)
	end
	if g.locked then
		said ..= ", locked"
	end
	if g.waiting > 0 then
		said ..= ", " .. g.waiting .. " waiting"
	end
	local failing = 0
	if g.collapsed then
		for _, item in g.items do
			local stack = item.stack
			if stack and stack.ci == "fail" then
				failing += 1
			end
		end
	end
	local failedTitle: string? = nil
	if failing > 0 then
		failedTitle = plural(failing, "terminal row", "terminal rows") .. " with failing checks"
		said ..= ", " .. failedTitle
	end
	el(p, h, key, "button", {
		class = if g.current then "gtag on" else "gtag",
		attrs = {
			["aria-expanded"] = tostring(not g.collapsed),
			["aria-haspopup"] = "menu",
			["aria-label"] = said,
			title = said,
		},
		on = MENU,
		drag = g.id,
	})
	p.clicks[h] = { name = "fold", value = g.id }
	p.targets[h] = { kind = "folder", id = g.id, title = g.name, locked = g.locked, color = g.color }
	icon(p, h .. "/i", h, if g.collapsed then "folder" else "folderOpen", "fold")
	label(p, h .. "/n", h, "gname", g.name)
	if g.locked then
		icon(p, h .. "/lock", h, "lock", "lock")
	end
	if failedTitle then
		local mark = el(p, h .. "/ci", h, "span", {
			class = "pr-folder",
			attrs = { title = failedTitle, ["aria-hidden"] = "true" },
		})
		icon(p, mark .. "/i", mark, "ci_fail")
	end
	if shared then
		local where = el(p, h .. "/host", h, "span", { class = "ghost", attrs = { ["aria-hidden"] = "true" } })
		label(p, where .. "/name", where, "host", shared.host)
		local link = LINK[shared.link]
		if link then
			label(p, where .. "/link", where, "link link-" .. shared.link, link)
		end
	end
	if g.waiting > 0 then
		el(p, h .. "/w", h, "span", { class = "gwait", text = tostring(g.waiting), attrs = { title = g.waiting .. " waiting" } })
	end
	if p.model.hints then
		if g.digit then
			keycap(p, h .. "/d", h, "folder_" .. g.digit)
		end
		if g.current then
			keycap(p, h .. "/kc", h, "fold_folder")
		end
	end
end

local function groupBlock(p: Pass, g: Group)
	local key = "g:" .. g.id
	p.folders[key] = g.id
	el(p, key, "groups", "section", {
		class = "grp",
		attrs = { ["data-color"] = g.color, ["data-drop-accept"] = "a t", ["aria-label"] = g.name },
		on = DROP,
		motion = true,
	})
	groupHead(p, g, key)
	local mixed = sharedHost(g) == nil
	if g.collapsed then
		local leak = g.leak
		if leak then
			local body = el(p, key .. "/items", key, "div", { class = "items" })
			local l = key .. "/leak"
			local said = leak.title .. ", needs you"
			local shown: Item? = nil
			for _, item in g.items do
				if item.id == leak.id then
					shown = item
					if item.host ~= "" and mixed then
						said ..= ", " .. hostText(item)
					end
					break
				end
			end
			el(p, l, body, "button", {
				class = "row arow st-waiting",
				attrs = { ["aria-label"] = said, title = said },
				on = CLICK,
			})
			p.clicks[l] = { name = "open", value = leak.id }
			local l1 = el(p, l .. "/1", l, "span", { class = "l1" })
			avatar(p, l .. "/av", l1, "waiting")
			titled(p, l, l1, leak.title)
			if shown then
				if mixed and shown.host ~= "" then
					hostTag(p, l, l1, shown)
				end
				local stack = shown.stack
				if stack then
					prChip(p, l, l1, shown, stack)
				end
			end
			waited(p, l .. "/s", l1, "waiting", leak.since)
		end
		return
	end
	if #g.items == 0 then
		return
	end
	local body = el(p, key .. "/items", key, "div", { class = "items" })
	for _, item in g.items do
		if not item.hidden then
			itemRow(p, item, body, g.id, mixed and item.host ~= "")
		end
	end
end

local function groups(p: Pass)
	local hasItems = false
	for _, g in p.model.groups do
		if #g.items > 0 then
			hasItems = true
			break
		end
	end
	if not hasItems then
		local e = el(p, "empty", "list", "div", { class = "empty" })
		local said = el(p, "empty/1", e, "div", { class = "said" })
		bufo(p, "empty/b", said, "shrug")
		label(p, "empty/t", said, "t", "No terminals yet")
		button(p, "empty/new", e, "btn primary", "New terminal", { name = "cmd", value = "new_terminal" })
		icon(p, "empty/new/i", "empty/new", "plus")
		label(p, "empty/new/l", "empty/new", "lbl", "New terminal")
		hint(p, "empty/new/k", "empty/new", "new_terminal")
	end
	el(p, "groups", "list", "div", { class = "groups", attrs = { ["data-drop-accept"] = "g" }, on = DROP })
	for _, g in p.model.groups do
		groupBlock(p, g)
	end
end

local function recent(p: Pass)
	local list = p.model.recent
	if #list == 0 then
		return
	end
	el(p, "rec", "list", "section", { class = "sec rec", attrs = { ["aria-label"] = "Recently closed" } })
	el(p, RECENT, "rec", "button", { class = "gh", attrs = { ["aria-expanded"] = tostring(recentOpen) }, on = CLICK })
	icon(p, RECENT .. "/c", RECENT, if recentOpen then "open" else "shut", "chev")
	label(p, RECENT .. "/t", RECENT, "gname", "Recently closed (" .. #list .. ")")
	hint(p, RECENT .. "/k", RECENT, "resume")
	if not recentOpen then
		return
	end
	for _, r in list do
		local key = "r:" .. r.id
		local where = if r.place then r.place .. " on " .. r.host else r.host
		el(p, key, "rec", "button", {
			class = "row arow rrow",
			attrs = { ["aria-label"] = "Reopen " .. r.title .. ", " .. where, title = where },
			on = CLICK,
			motion = true,
		})
		p.clicks[key] = { name = "resume", value = r.id }
		local l1 = el(p, key .. "/1", key, "span", { class = "l1" })
		titled(p, key, l1, r.title)
		if r.place then
			label(p, key .. "/p", l1, "plc", r.place)
		end
		local at = r.at
		if at then
			timer(p, key .. "/at", l1, "ago", at, " ago")
		end
	end
end

local function strip(p: Pass)
	local chips = p.model.strip
	if #chips == 0 then
		return
	end
	el(p, "strip", "ws", "nav", {
		class = if p.model.usage then "strip perch" else "strip",
		attrs = { ["aria-label"] = "Agents at work" },
	})
	for _, c in chips do
		local key = "c:" .. c.id
		el(p, key, "strip", "button", {
			class = "chip st-" .. c.state,
			attrs = { ["aria-label"] = c.title .. ", " .. WORD[c.state], title = c.title },
			on = CLICK,
			motion = true,
		})
		p.clicks[key] = { name = "open", value = c.id }
		local b = BUFO[c.state]
		if b then
			bufo(p, key .. "/b", key, b)
		end
		if p.model.hints and c.digit then
			label(p, key .. "/d", key, "dg", tostring(c.digit))
		end
	end
end

local function spend(p: Pass)
	local u = p.model.usage
	if u == nil then
		return
	end
	button(p, "use", "ws", if u.stale then "purse stale" else "purse", "Provider limits and API cost", {
		name = "usage",
		value = "",
	})
	local day = u.day_usd
	if day then
		local top = el(p, "use/d", "use", "span", { class = "pd" })
		label(p, "use/d/n", top, "pn", exact(day))
		label(p, "use/d/l", top, "pl", "last 24h")
		local peak = 0
		for _, usd in u.hours do
			peak = math.max(peak, usd)
		end
		if peak > 0 then
			local chart = el(p, "use/h", top, "span", { class = "ph", attrs = { ["aria-hidden"] = "true" } })
			for at, usd in u.hours do
				local step = if usd == 0 then 0 else math.max(1, math.ceil(usd / peak * 8))
				el(p, "use/h/" .. at, chart, "span", { class = "pb h-" .. step })
			end
		end
	end
	for _, meter in u.meters do
		local key = "use/" .. meter.provider
		local used = math.floor(meter.used + 0.5)
		local tone = METER_TONE[meter.state] or "calm"
		local reset_ms = if tone == "bad" or tone == "warm" then meter.reset_ms else nil
		local spent = reset_ms ~= nil and meter.state == "exhausted"
		el(p, key, "use", "span", { class = "pm " .. (if spent then "spent" else tone) })
		label(p, key .. "/n", key, "pw", PROVIDER[meter.provider] or meter.provider)
		label(p, key .. "/s", key, "ps", meter.short)
		if reset_ms and spent then
			countdown(p, key .. "/r", key, reset_ms, "back in ")
			continue
		end
		local bar = el(p, key .. "/b", key, "span", { class = "gb" })
		el(p, bar .. "/f", bar, "span", { class = "cxf cx-" .. math.clamp(math.floor(used / 10 + 0.5), 0, 10) })
		label(p, key .. "/p", key, "pp", used .. "%")
		if reset_ms then
			countdown(p, key .. "/r", key, reset_ms, "· ")
		end
	end
	hint(p, "use/k", "use", "usage")
end

local function picks(): { Item }
	local items: { Item } = {}
	for _, item in visible do
		if picked[item.id] then
			table.insert(items, item)
		end
	end
	return items
end

local function selection(p: Pass)
	local count = #picks()
	el(p, CATCHER, "ws", "div", { class = "sel-keys", attrs = { tabindex = "-1" } })
	if count == 0 then
		return
	end
	local said = "Close " .. plural(count, "terminal", "terminals")
	el(p, "sel", "ws", "div", { class = "sel-bar" })
	el(p, CLOSE_PICKED, "sel", "button", { class = "btn danger", on = CLICK })
	label(p, CLOSE_PICKED .. "/l", CLOSE_PICKED, "lbl", said)
	el(p, CLEAR_PICKED, "sel", "button", {
		class = "btn icon",
		attrs = { ["aria-label"] = "Clear selection", title = "Clear selection (Esc)" },
		on = CLICK,
	})
	icon(p, CLEAR_PICKED .. "/i", CLEAR_PICKED, "clear")
end

local function view(p: Pass)
	local m = p.model
	el(p, "ws", "", "div", {
		class = "ws" .. (if m.hints then " hints" else "") .. (if m.compact then " compact" else ""),
	})
	header(p)
	attention(p)
	returnLine(p)
	el(p, "list", "ws", "div", { class = "list" })
	pinned(p)
	groups(p)
	recent(p)
	selection(p)
	strip(p)
	spend(p)
end

local function keep_picked(m: Rail)
	local rows: { Item } = {}
	local kept: { [string]: boolean } = {}
	for _, g in m.groups do
		for _, item in g.items do
			if not g.collapsed and not item.hidden then
				table.insert(rows, item)
				if picked[item.id] then
					kept[item.id] = true
				end
			end
		end
	end
	visible = rows
	picked = kept
end

local function catch_keys(ui: PaneUI, on: boolean)
	if catching then
		ui.layer(CATCHER, "hidden")
	end
	catching = on
	if on then
		ui.shortcut(CATCHER, "escape", "clear")
		ui.layer(CATCHER, "popover", { trap = "none", focus = CATCHER })
	end
end

local function draw(ui: PaneUI, m: Rail)
	last = m
	keys = m.keys
	keep_picked(m)
	local p: Pass = {
		ui = ui,
		model = m,
		seen = {},
		kids = {},
		born = {},
		clicks = {},
		targets = {},
		folders = {},
		homes = {},
		timers = {},
	}
	view(p)
	settle(p)
	clicks = p.clicks
	targets = p.targets
	folders = p.folders
	homes = p.homes
	timers = p.timers
	if catching and next(picked) == nil then
		catch_keys(ui, false)
	end
end

local function render(ui: PaneUI, m: Rail)
	clock = m.now
	draw(ui, m)
end

local function tick(ui: PaneUI)
	clock += 1000
	for key, t in timers do
		local text = t.read()
		if t.rec.text ~= text then
			t.rec.text = text
			ui.text(key, text)
		end
	end
end

local function menuRows(t: Target): { MenuRow | string }
	local rows: { MenuRow | string } = {}
	if t.kind == "agent" or t.kind == "pin" then
		local pinned = t.kind == "pin" or t.pinned
		table.insert(rows, { id = if pinned then "unpin" else "pin", label = if pinned then "Unpin" else "Pin", keys = keys.toggle_pin })
		table.insert(rows, { id = "fork", label = "Fork", keys = keys.fork })
		table.insert(rows, { id = "notes", label = "Comments…", keys = keys.comments })
		if t.kind == "agent" then
			table.insert(rows, { id = "review", label = "Review changes", keys = keys.review_changes })
		end
		table.insert(rows, "-")
	end
	if t.kind == "agent" then
		table.insert(rows, { id = "parent", label = "Set parent…", keys = keys.set_parent })
		if t.child then
			table.insert(rows, { id = "orphan", label = "Remove from thread" })
		else
			table.insert(rows, { id = "adopt", label = "Adopt this folder's agents", keys = keys.adopt_agents })
		end
		if t.parent then
			table.insert(rows, { id = "fold_thread", label = if t.folded then "Unfold thread" else "Fold thread", keys = keys.fold_thread })
		end
		table.insert(rows, "-")
	end
	if t.kind == "folder" then
		table.insert(rows, { id = "rename", label = "Rename…", keys = keys.rename_folder })
		table.insert(rows, "-")
		for _, c in COLORS do
			table.insert(rows, { id = "color:" .. c, label = COLOR_NAME[c], disabled = c == t.color })
		end
		table.insert(rows, "-")
		table.insert(rows, { id = if t.locked then "unlock" else "lock", label = if t.locked then "Unlock" else "Lock" })
		table.insert(rows, { id = "close", label = "Close folder…", disabled = t.locked, destructive = true })
		return rows
	end
	if t.kind ~= "pin" then
		table.insert(rows, { id = "move", label = "Move to folder…", keys = keys.move_terminal })
		table.insert(rows, { id = "rename", label = "Rename…" })
		table.insert(rows, "-")
	end
	if t.kind ~= "term" then
		table.insert(rows, { id = "interrupt", label = "Interrupt" })
		table.insert(rows, { id = "stop", label = "Stop…", destructive = true })
	end
	if t.kind ~= "pin" then
		table.insert(rows, { id = "close", label = "Close terminal…", destructive = true })
	end
	return rows
end

local function moreRows(compact: boolean): { MenuRow | string }
	return {
		{ id = "compact", label = if compact then "Show details" else "Compact rows", keys = keys.toggle_compact },
		{ id = "new_terminal", label = "New terminal", keys = keys.new_terminal },
		{ id = "new_folder", label = "New folder", keys = keys.new_folder },
		"-",
		{ id = "keys", label = "Keyboard shortcuts", keys = keys.shortcuts },
	}
end

local function choose(ui: PaneUI, key: string, t: Target, verb: string)
	local act = verb .. " " .. t.id
	local ask: Ask
	if verb == "stop" then
		ask = STOP
	elseif verb == "close" then
		if t.kind == "folder" and t.locked then
			return
		end
		ask = if t.kind == "folder" then CLOSE_FOLDER else CLOSE_ITEM
	else
		ui.send(key, "act", act)
		return
	end
	pending[key] = { name = "act", value = act }
	ui.confirm(key, {
		title = string.format(ask.title, t.title),
		message = ask.message,
		confirm = ask.confirm,
		cancel = "Cancel",
		destructive = true,
		default = "cancel",
	})
end

local function clear_picked(ui: PaneUI, m: Rail)
	if next(picked) ~= nil then
		picked = {}
		draw(ui, m)
	end
end

local function row_at(id: string?): number?
	for at, item in visible do
		if item.id == id then
			return at
		end
	end
	return nil
end

local function focused_row(): number?
	for at, item in visible do
		if item.focused then
			return at
		end
	end
	return nil
end

local function keep_keys(ui: PaneUI)
	ui.after(CLICK_SETTLE_MS, function(after: PaneUI)
		if next(picked) ~= nil then
			catch_keys(after, true)
		end
	end)
end

local function pick_to(ui: PaneUI, m: Rail, to: number)
	local from = row_at(anchor) or focused_row() or to
	anchor = visible[from].id
	picked = {}
	for at = math.min(from, to), math.max(from, to) do
		picked[visible[at].id] = true
	end
	draw(ui, m)
	keep_keys(ui)
end

local function in_progress(item: Item): boolean
	if item.kind == "agent" then
		return item.state == "working" or item.state == "waiting"
	end
	return item.busy
end

local function ask_close(ui: PaneUI, key: string)
	local items = picks()
	local ids: { string } = {}
	local busy: { string } = {}
	for _, item in items do
		table.insert(ids, item.id)
		if in_progress(item) then
			table.insert(busy, item.title)
		end
	end
	if #ids == 0 then
		return
	end
	local message = if #ids == 1 then "What runs in it ends." else "What runs in them ends."
	if #busy > 0 then
		local named = table.concat(busy, ", ", 1, math.min(#busy, NAMED))
		if #busy > NAMED then
			named ..= ` and {#busy - NAMED} more`
		end
		message = if #busy == 1
			then `{named} is still running. What it was doing is lost.`
			else `{#busy} of them are still running: {named}. What they were doing is lost.`
	end
	local what = plural(#ids, "terminal", "terminals")
	pending[key] = { name = "close", value = table.concat(ids, " ") }
	ui.confirm(key, {
		title = `Close {what}?`,
		message = message,
		confirm = `Close {what}`,
		cancel = "Cancel",
		destructive = true,
		default = "cancel",
	})
end

local function picked_menu(ui: PaneUI, ev: PaneEvent)
	local what = plural(#picks(), "terminal", "terminals")
	local rows: { MenuRow | string } = {
		{ id = "clear_picked", label = "Clear selection" },
		"-",
		{ id = "close_picked", label = `Close {what}…`, destructive = true },
	}
	if ev.ev == "contextmenu" then
		ui.menu(ev.key, rows, { x = ev.clientX, y = ev.clientY })
	else
		ui.menu(ev.key, rows)
	end
end

local function click(ui: PaneUI, ev: PaneEvent, m: Rail)
	if ev.key == CLOSE_PICKED then
		ask_close(ui, CLOSE_PICKED)
		return
	end
	local c = clicks[ev.key]
	local chip = ev.key .. "/prs"
	if c and clicks[chip] and string.sub(ev.target, 1, #chip) == chip then
		return
	end
	local row = if c and ev.key == "i:" .. c.value then row_at(c.value) else nil
	if row and ev.shift then
		pick_to(ui, m, row)
		return
	end
	clear_picked(ui, m)
	if row and c then
		anchor = c.value
	end
	if ev.key == MORE then
		ui.menu(MORE, moreRows(m.compact))
	elseif ev.key == RECENT then
		recentOpen = not recentOpen
		draw(ui, m)
	elseif c then
		ui.send(ev.key, c.name, c.value)
	end
end

local function drop(ui: PaneUI, ev: PaneEvent)
	local parts = string.split(ev.value, "\t")
	local payload = parts[1]
	if ev.key == "groups" then
		local before = folders[parts[3]] or ""
		if before ~= payload then
			ui.send(ev.key, "order", payload .. " " .. before)
		end
		return
	end
	local into = folders[ev.key]
	local from = homes[payload]
	if into and from and from ~= into then
		ui.send(ev.key, "move", payload .. " " .. into)
	end
end

local function event(ui: PaneUI, ev: PaneEvent)
	local name = ev.ev
	local m = last
	if m == nil then
		return
	elseif name == "click" then
		click(ui, ev, m)
	elseif name == "shortcut" and ev.value == "clear" then
		clear_picked(ui, m)
	elseif name == "contextmenu" or (name == "shortcut" and ev.value == "menu") then
		local t = targets[ev.key]
		if t and picked[t.id] and #picks() > 1 then
			picked_menu(ui, ev)
		elseif t then
			clear_picked(ui, m)
			local rows = menuRows(t)
			if name == "contextmenu" then
				ui.menu(ev.key, rows, { x = ev.clientX, y = ev.clientY })
			else
				ui.menu(ev.key, rows)
			end
		end
	elseif name == "menu" then
		local t = targets[ev.key]
		if ev.value == "" then
			keep_keys(ui)
		elseif ev.value == "close_picked" then
			ask_close(ui, ev.key)
		elseif ev.value == "clear_picked" then
			clear_picked(ui, m)
		elseif ev.key == MORE then
			ui.send(ev.key, "cmd", ev.value)
		elseif t then
			choose(ui, ev.key, t, ev.value)
		end
	elseif name == "confirm" then
		local act = pending[ev.key]
		pending[ev.key] = nil
		if act and ev.value == "confirm" then
			clear_picked(ui, m)
			ui.send(ev.key, act.name, act.value)
		else
			keep_keys(ui)
		end
	elseif name == "drop" then
		drop(ui, ev)
	end
end

local program: PaneProgram<Rail> = {
	mount = function(ui: PaneUI, m: Rail)
		render(ui, m)
		ui.every(1000, tick)
	end,
	update = render,
	event = event,
	unmount = function()
		prev = {}
		top = {}
		clicks = {}
		targets = {}
		folders = {}
		homes = {}
		timers = {}
		pending = {}
		visible = {}
		picked = {}
		anchor = nil
		catching = false
		last = nil
		recentOpen = false
	end,
}

return program
