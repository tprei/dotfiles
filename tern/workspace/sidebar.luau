--!strict

type State = "idle" | "working" | "waiting" | "done" | "failed" | "exited"
type Color = "red" | "orange" | "yellow" | "green" | "aqua" | "blue" | "purple" | "gray"

type Sub = { name: string, state: "working" | "waiting" | "done" | "failed", doing: string? }

type Agent = {
	id: string,
	title: string,
	state: State,
	focused: boolean,
	digit: number?,
	model: string?,
	place: string?,
	branch: string?,
	changes: string?,
	pr: string?,
	since: number?,
	ask: string?,
	preview: string?,
	subs: { Sub },
	fork_of: string?,
	notes: number,
	pinned: boolean,
}

type Tab = { id: string, title: string, busy: boolean, current: boolean }

type Session = {
	id: string,
	name: string,
	host: string,
	remote: boolean,
	link: "ok" | "connecting" | "stalled" | "down",
	current: boolean,
	locked: boolean,
	digit: number?,
	state: State,
	since: number?,
	tabs: { Tab },
	agents: { Agent },
}

type Leak = { id: string, title: string, ask: string?, since: number? }

type Group = {
	id: string,
	name: string,
	color: Color,
	folder: boolean,
	collapsed: boolean,
	working: number,
	waiting: number,
	done: number,
	leak: Leak?,
	sessions: { Session },
}

type Pin = { id: string, title: string, state: State, where: string, since: number?, ask: string? }
type Chip = { id: string, title: string, state: State, digit: number? }
type Recent = { id: string, title: string, place: string?, host: string, at: number? }
type Attention = { id: string, title: string, where: string, ask: string?, since: number? }

type Rail = {
	now: number,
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
	attrs: { [string]: string },
	binds: { [string]: boolean },
	drag: string?,
	svg: string?,
	kids: { string },
}

type Click = { name: string, value: string }
type Target = { kind: "agent" | "session" | "folder", id: string, title: string, pinned: boolean, locked: boolean, color: Color? }
type Timer = { since: number, suffix: string, rec: Rec }
type MenuRow = { id: string, label: string, keys: string?, disabled: boolean?, destructive: boolean? }

type Pass = {
	ui: PaneUI,
	model: Rail,
	seen: { [string]: Rec },
	kids: { [string]: { string } },
	born: { [string]: boolean },
	clicks: { [string]: Click },
	targets: { [string]: Target },
	zones: { [string]: string },
	blocks: { [string]: string },
	homes: { [string]: string },
	timers: { [string]: Timer },
}

local GLYPH: { [string]: string } = {
	alt = "⌥",
	shift = "⇧",
	ctrl = "⌃",
	cmd = "⌘",
	super = "⌘",
	enter = "⏎",
	escape = "esc",
	tab = "⇥",
	space = "␣",
	up = "↑",
	down = "↓",
	left = "←",
	right = "→",
	backspace = "⌫",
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

local CONFIRM: { [string]: { title: string, message: string, confirm: string } } = {
	stop = { title = "Stop %s?", message = "Its work in progress is lost.", confirm = "Stop" },
	close = { title = "Close %s?", message = "Every pane in this session closes.", confirm = "Close" },
	delete = { title = "Delete folder %s?", message = "Its sessions move out of the folder.", confirm = "Delete" },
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
	branch = svg('<path d="M6 3v12"/><circle cx="18" cy="6" r="3"/><circle cx="6" cy="18" r="3"/><path d="M18 9a9 9 0 0 1-9 9"/>'),
	folder = svg(
		'<path fill="currentColor" fill-opacity="0.3" d="M20 20a2 2 0 0 0 2-2V8a2 2 0 0 0-2-2h-7.9a2 2 0 0 1-1.69-.9L9.6 3.9A2 2 0 0 0 7.93 3H4a2 2 0 0 0-2 2v13a2 2 0 0 0 2 2Z"/>'
	),
	folderOpen = svg(
		'<path d="m6 14 1.5-2.9A2 2 0 0 1 9.24 10H20a2 2 0 0 1 1.94 2.5l-1.54 6a2 2 0 0 1-1.95 1.5H4a2 2 0 0 1-2-2V5a2 2 0 0 1 2-2h3.9a2 2 0 0 1 1.69.9l.81 1.2a2 2 0 0 0 1.67.9H18a2 2 0 0 1 2 2v2"/>'
	),
}

local MORE = "hd/more"
local RECENT = "rec/h"
local TOPIC = 14

local MOTION = { flip = 180, bounce = 0, exit = 140 }
local DRAG = { threshold = 6, axis = "y" :: "y" }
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
local zones: { [string]: string } = {}
local blocks: { [string]: string } = {}
local homes: { [string]: string } = {}
local timers: { [string]: Timer } = {}
local pending: { [string]: string } = {}
local keys: { [string]: string } = {}
local clock = 0
local last: Rail? = nil
local recentOpen = false

local function chord(text: string): string
	local steps = {}
	for _, step in string.split(text, ">") do
		local out = ""
		for _, part in string.split(step, "+") do
			local glyph = GLYPH[part]
			if glyph then
				out ..= glyph
			elseif string.sub(part, 1, 6) == "digit_" then
				out ..= string.sub(part, 7)
			else
				out ..= string.upper(part)
			end
		end
		table.insert(steps, out)
	end
	return table.concat(steps, " ")
end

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
		rec = { parent = parent, class = "", attrs = {}, binds = {}, kids = {} }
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
		label(p, key, parent, "kc", chord(bound))
	end
end

local function hint(p: Pass, key: string, parent: string, id: string)
	if p.model.hints then
		keycap(p, key, parent, id)
	end
end

local function timer(p: Pass, key: string, parent: string, class: string, since: number, suffix: string)
	local rec = put(p, key, parent, "span", { class = class, text = elapsed(clock - since) .. suffix })
	p.timers[key] = { since = since, suffix = suffix, rec = rec }
end

local function slot(p: Pass, key: string, parent: string, state: State, since: number?)
	el(p, key, parent, "span", { class = "slot" })
	if state == "waiting" and since then
		timer(p, key .. "/w", key, "wait", since, "")
		return
	end
	local b = BUFO[state]
	if b then
		bufo(p, key .. "/b", key, b)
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

local function count(p: Pass, parent: string, state: State, n: number, word: string)
	if n == 0 then
		return
	end
	local said = n .. " " .. word
	el(p, parent .. "/" .. state, parent, "span", {
		class = "cnt st-" .. state,
		text = tostring(n),
		attrs = { role = "img", title = said, ["aria-label"] = said },
	})
end

local function header(p: Pass)
	local m = p.model
	el(p, "hd", "ws", "header", { class = "hd" })
	button(p, "hd/find", "hd", "btn find", "Jump to a session or agent", { name = "cmd", value = "search" })
	icon(p, "hd/find/i", "hd/find", "search")
	label(p, "hd/find/l", "hd/find", "lbl", "Jump to…")
	hint(p, "hd/find/k", "hd/find", "overview")
	if m.waiting + m.working + m.done > 0 then
		el(p, "hd/n", "hd", "div", { class = "counts" })
		count(p, "hd/n", "waiting", m.waiting, "waiting")
		count(p, "hd/n", "working", m.working, "working")
		count(p, "hd/n", "done", m.done, "done")
	end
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
		p.targets[key] = { kind = "agent", id = pin.id, title = pin.title, pinned = true, locked = false }
		local l1 = el(p, key .. "/1", key, "span", { class = "l1" })
		titled(p, key, l1, pin.title)
		slot(p, key .. "/s", l1, pin.state, pin.since)
	end
end

local function details(p: Pass, a: Agent, key: string)
	local code = a.branch ~= nil or a.pr ~= nil or a.changes ~= nil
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
			local pr = a.pr
			if pr then
				label(p, c .. "/p", c, "mf", pr)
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

local function agentRow(p: Pass, a: Agent, parent: string)
	local m = p.model
	local key = "a:" .. a.id
	local open = not m.compact
	el(p, key, parent, "button", {
		class = "row arow st-" .. a.state .. (if a.focused then " cur" else ""),
		attrs = { ["aria-label"] = a.title .. ", " .. WORD[a.state] },
		on = MENU,
		motion = true,
	})
	p.clicks[key] = { name = "open", value = a.id }
	p.targets[key] = { kind = "agent", id = a.id, title = a.title, pinned = a.pinned, locked = false }
	local l1 = el(p, key .. "/1", key, "span", { class = "l1" })
	titled(p, key, l1, a.title)
	local n = #a.subs
	if not (a.focused and open) and (a.pinned or a.fork_of or a.notes > 0 or n > 0) then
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
	local since = a.since
	if not (question and since) then
		slot(p, key .. "/s", l1, a.state, since)
	end
	if m.hints and a.digit then
		keycap(p, key .. "/d", l1, "agent_" .. a.digit)
	end
	if question then
		local ask = el(p, key .. "/ask", key, "span", { class = "ask" })
		label(p, key .. "/x", ask, "t", question)
		if since then
			slot(p, key .. "/s", ask, a.state, since)
		end
	end
	if a.focused and open then
		details(p, a, key)
	end
end

local function sessionBlock(p: Pass, s: Session, g: Group, parent: string)
	local m = p.model
	local key = "s:" .. s.id
	p.homes[s.id] = g.id
	el(p, key, parent, "div", { class = "ses", drag = s.id, motion = true })
	local here = s.current
	for _, a in s.agents do
		if a.focused then
			here = false
		end
	end
	local said = s.name .. ", " .. (if s.remote then s.host .. ", remote" else s.host) .. ", " .. WORD[s.state]
	local link = LINK[s.link]
	if link then
		said ..= ", " .. link
	end
	local r = key .. "/r"
	el(p, r, key, "button", {
		class = "row srow" .. (if here then " cur" else "") .. (if s.link == "down" then " down" else ""),
		attrs = { ["aria-label"] = said },
		on = MENU,
	})
	p.clicks[r] = { name = "open", value = s.id }
	p.targets[r] = { kind = "session", id = s.id, title = s.name, pinned = false, locked = s.locked }
	label(p, r .. "/t", r, "t", s.name)
	if BUFO[s.state] then
		el(p, r .. "/st", r, "span", { class = "dot st-" .. s.state, attrs = { title = WORD[s.state] } })
	end
	if s.locked then
		glyph(p, r .. "/lock", r, "lock", "Locked")
	end
	if link then
		label(p, r .. "/link", r, "link link-" .. s.link, link)
	end
	label(p, r .. "/h", r, "host", s.host)
	if m.hints and s.digit then
		keycap(p, r .. "/d", r, "session_" .. s.digit)
	end
	if not m.compact and #s.tabs > 0 then
		local tabs = el(p, key .. "/tabs", key, "div", { class = "tabs" })
		for _, t in s.tabs do
			local k = "t:" .. t.id
			el(p, k, tabs, "button", {
				class = "tab" .. (if t.current then " cur" else ""),
				text = t.title,
				attrs = { ["aria-label"] = "Tab " .. t.title },
				on = CLICK,
			})
			p.clicks[k] = { name = "open", value = t.id }
		end
	end
	for _, a in s.agents do
		agentRow(p, a, key)
	end
end

local function groupHead(p: Pass, g: Group, key: string, holdsCurrent: boolean)
	local row = el(p, key .. "/top", key, "div", { class = "fh" })
	local h = key .. "/h"
	local said = g.name .. ", " .. #g.sessions .. (if #g.sessions == 1 then " session" else " sessions")
	if g.waiting > 0 then
		said ..= ", " .. g.waiting .. " waiting"
	end
	el(p, h, row, "button", {
		class = "gtag",
		attrs = { ["aria-expanded"] = tostring(not g.collapsed), ["aria-label"] = said },
		on = if g.folder then MENU else CLICK,
		drag = if g.folder then g.id else nil,
	})
	p.clicks[h] = { name = "fold", value = g.id }
	if g.folder then
		p.targets[h] = { kind = "folder", id = g.id, title = g.name, pinned = false, locked = false, color = g.color }
	end
	if g.folder then
		icon(p, h .. "/i", h, if g.collapsed then "folder" else "folderOpen", "fold")
	end
	label(p, h .. "/n", h, if g.folder then "gchip" else "gname", g.name)
	if not g.folder then
		icon(p, h .. "/c", h, if g.collapsed then "shut" else "open", "chev")
	end
	if g.waiting > 0 then
		el(p, row .. "/w", row, "span", { class = "gwait", text = tostring(g.waiting), attrs = { title = g.waiting .. " waiting" } })
	end
	if p.model.hints and holdsCurrent then
		keycap(p, row .. "/kc", row, "fold_folder")
	end
end

local function groupBlock(p: Pass, g: Group, holdsCurrent: boolean, headed: boolean)
	local key = "g:" .. g.id
	local color: string = g.color
	local collapsed = g.collapsed and headed
	p.blocks[key] = g.id
	p.zones[key] = g.id
	el(p, key, "groups", "section", {
		class = "grp" .. (if g.folder then " folder" else " loose") .. (if collapsed then " shut" else ""),
		attrs = { ["data-color"] = color, ["data-drop-accept"] = "s", ["aria-label"] = g.name },
		on = DROP,
		motion = true,
	})
	if headed then
		groupHead(p, g, key, holdsCurrent)
	end
	if collapsed then
		local leak = g.leak
		if leak then
			local body = el(p, key .. "/s", key, "div", { class = "sessions" })
			local l = key .. "/leak"
			el(p, l, body, "button", {
				class = "row arow st-waiting",
				attrs = { ["aria-label"] = leak.title .. ", needs you" },
				on = CLICK,
			})
			p.clicks[l] = { name = "open", value = leak.id }
			local l1 = el(p, l .. "/1", l, "span", { class = "l1" })
			titled(p, l, l1, leak.title)
			slot(p, l .. "/s", l1, "waiting", leak.since)
		end
		return
	end
	local body = el(p, key .. "/s", key, "div", { class = "sessions" })
	if #g.sessions == 0 and g.folder then
		label(p, key .. "/e", body, "gempty", "Drag a session here")
	end
	for _, s in g.sessions do
		sessionBlock(p, s, g, body)
	end
end

local function groups(p: Pass)
	local total = 0
	local folders = 0
	for _, g in p.model.groups do
		total += #g.sessions
		if g.folder then
			folders += 1
		end
	end
	if total == 0 then
		local e = el(p, "empty", "list", "div", { class = "empty" })
		local said = el(p, "empty/1", e, "div", { class = "said" })
		bufo(p, "empty/b", said, "shrug")
		label(p, "empty/t", said, "t", "No sessions yet")
		button(p, "empty/new", e, "btn primary", "New session", { name = "cmd", value = "new_session" })
		icon(p, "empty/new/i", "empty/new", "plus")
		label(p, "empty/new/l", "empty/new", "lbl", "New session")
		hint(p, "empty/new/k", "empty/new", "new_session")
	end
	el(p, "groups", "list", "div", { class = "groups", attrs = { ["data-drop-accept"] = "g" }, on = DROP })
	for _, g in p.model.groups do
		if g.folder or #g.sessions > 0 or folders > 0 then
			local holds = false
			for _, s in g.sessions do
				if s.current then
					holds = true
				end
			end
			groupBlock(p, g, holds, g.folder or folders > 0)
		end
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
	el(p, "strip", "ws", "nav", { class = "strip", attrs = { ["aria-label"] = "Agents at work" } })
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

local function view(p: Pass)
	local m = p.model
	el(p, "ws", "", "div", {
		class = "ws" .. (if m.compact then " compact" else "") .. (if m.hints then " hints" else ""),
	})
	header(p)
	attention(p)
	returnLine(p)
	el(p, "list", "ws", "div", { class = "list" })
	pinned(p)
	groups(p)
	recent(p)
	strip(p)
end

local function draw(ui: PaneUI, m: Rail)
	last = m
	keys = m.keys
	local p: Pass = {
		ui = ui,
		model = m,
		seen = {},
		kids = {},
		born = {},
		clicks = {},
		targets = {},
		zones = {},
		blocks = {},
		homes = {},
		timers = {},
	}
	view(p)
	settle(p)
	clicks = p.clicks
	targets = p.targets
	zones = p.zones
	blocks = p.blocks
	homes = p.homes
	timers = p.timers
end

local function render(ui: PaneUI, m: Rail)
	clock = m.now
	draw(ui, m)
end

local function tick(ui: PaneUI)
	clock += 1000
	for key, t in timers do
		local text = elapsed(clock - t.since) .. t.suffix
		if t.rec.text ~= text then
			t.rec.text = text
			ui.text(key, text)
		end
	end
end

local function menuRows(t: Target): { MenuRow | string }
	local rows: { MenuRow | string } = {}
	if t.kind == "agent" then
		table.insert(rows, { id = if t.pinned then "unpin" else "pin", label = if t.pinned then "Unpin" else "Pin", keys = keys.toggle_pin })
		table.insert(rows, { id = "fork", label = "Fork", keys = keys.fork })
		table.insert(rows, { id = "notes", label = "Comments…", keys = keys.comments })
		table.insert(rows, "-")
		table.insert(rows, { id = "interrupt", label = "Interrupt" })
		table.insert(rows, { id = "stop", label = "Stop…", destructive = true })
	elseif t.kind == "session" then
		table.insert(rows, { id = "rename", label = "Rename…" })
		table.insert(rows, { id = "move", label = "Move to folder…", keys = keys.move_session })
		table.insert(rows, { id = if t.locked then "unlock" else "lock", label = if t.locked then "Unlock" else "Lock" })
		table.insert(rows, "-")
		table.insert(rows, { id = "close", label = "Close session…", disabled = t.locked, destructive = true })
	else
		table.insert(rows, { id = "rename", label = "Rename…", keys = keys.rename_folder })
		table.insert(rows, "-")
		for _, c in COLORS do
			table.insert(rows, { id = "color:" .. c, label = COLOR_NAME[c], disabled = c == t.color })
		end
		table.insert(rows, "-")
		table.insert(rows, { id = "delete", label = "Delete folder…", keys = keys.delete_folder, destructive = true })
	end
	return rows
end

local function moreRows(compact: boolean): { MenuRow | string }
	local rows: { MenuRow | string } = {}
	table.insert(rows, { id = "compact", label = if compact then "Show details" else "Compact rows", keys = keys.toggle_compact })
	table.insert(rows, { id = "new_folder", label = "New folder", keys = keys.new_folder })
	table.insert(rows, { id = "new_session", label = "New session", keys = keys.new_session })
	table.insert(rows, "-")
	table.insert(rows, { id = "keys", label = "Keyboard shortcuts", keys = keys.shortcuts })
	return rows
end

local function choose(ui: PaneUI, key: string, t: Target, verb: string)
	local act = verb .. " " .. t.id
	local ask = CONFIRM[verb]
	if ask == nil then
		ui.send(key, "act", act)
		return
	end
	pending[key] = act
	ui.confirm(key, {
		title = string.format(ask.title, t.title),
		message = ask.message,
		confirm = ask.confirm,
		cancel = "Cancel",
		destructive = true,
		default = "cancel",
	})
end

local function drop(ui: PaneUI, ev: PaneEvent)
	local parts = string.split(ev.value, "\t")
	local payload = parts[1]
	if ev.key == "groups" then
		local before = blocks[parts[3] or ""] or ""
		if before == "g0" then
			before = ""
		end
		if before ~= payload then
			ui.send(ev.key, "order", payload .. " " .. before)
		end
		return
	end
	local into = zones[ev.key]
	if into and homes[payload] ~= into then
		ui.send(ev.key, "move", payload .. " " .. into)
	end
end

local function event(ui: PaneUI, ev: PaneEvent)
	local name = ev.ev
	local m = last
	if name == "click" then
		if ev.key == MORE and m then
			ui.menu(MORE, moreRows(m.compact))
		elseif ev.key == RECENT and m then
			recentOpen = not recentOpen
			draw(ui, m)
		else
			local c = clicks[ev.key]
			if c then
				ui.send(ev.key, c.name, c.value)
			end
		end
	elseif name == "contextmenu" then
		local t = targets[ev.key]
		if t then
			ui.menu(ev.key, menuRows(t), { x = ev.clientX, y = ev.clientY })
		end
	elseif name == "menu" then
		local t = targets[ev.key]
		if ev.value == "" then
			return
		elseif ev.key == MORE then
			ui.send(ev.key, "cmd", ev.value)
		elseif t then
			choose(ui, ev.key, t, ev.value)
		end
	elseif name == "confirm" then
		local act = pending[ev.key]
		pending[ev.key] = nil
		if act and ev.value == "confirm" then
			ui.send(ev.key, "act", act)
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
		zones = {}
		blocks = {}
		homes = {}
		timers = {}
		pending = {}
		last = nil
		recentOpen = false
	end,
}

return program
