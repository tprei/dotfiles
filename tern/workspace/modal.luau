--!strict
local keys = require("keys")
local tree = require("tree")
local ICONS = require("icons")

type State = "idle" | "working" | "waiting" | "done" | "failed" | "exited"

type SwitchRow = {
	id: string,
	kind: "folder" | "agent" | "term" | "recent",
	title: string,
	sub: string,
	state: State,
	digit: number?,
	current: boolean,
	color: string?,
}
type KeyRow = { id: string, keys: string, label: string, group: string, task: string? }

type SwitchModel = { view: "switch", rows: { SwitchRow } }
type KeysModel = { view: "keys", rows: { KeyRow } }
type Modal = SwitchModel | KeysModel

type Ev = tree.Ev
type Props = tree.Props

type Click = { name: string, value: string }

type Pass = { clicks: { [string]: Click } }

local BUFO: { [string]: string } = {
	working = "work",
	waiting = "wait",
	done = "done",
	failed = "fail",
}

local WORD: { [string]: string } = {
	working = "working",
	waiting = "needs you",
	done = "done",
	failed = "failed",
}

local CLICK: { Ev } = { "click" }
local INPUT: { Ev } = { "input" }
local LIST_KEYS: { [string]: string } = {
	down = "down",
	up = "up",
	["ctrl+n"] = "down",
	["ctrl+p"] = "up",
	enter = "open",
}

local nodes = tree.new()
local clicks: { [string]: Click } = {}
local current: Modal? = nil
local shown = ""
local query = ""
local pick: string? = nil
local order: { string } = {}

local function chords_in(row: KeyRow): { string }
	local chords: { string } = {}
	for _, chord in string.split(row.keys, "  ") do
		if keys.pressed(chord) then
			chords[#chords + 1] = chord
		end
	end
	return chords
end

local function spoken(chords: { string }): string
	local said: { string } = {}
	for _, chord in chords do
		said[#said + 1] = table.concat(keys.steps(chord), " then ")
	end
	return table.concat(said, " or ")
end

local function el(p: Pass, key: string, parent: string, tag: string, props: Props): string
	tree.put(nodes, key, parent, tag, props)
	return key
end

local function label(p: Pass, key: string, parent: string, class: string, text: string): string
	return el(p, key, parent, "span", { class = class, text = text })
end

local function icon(p: Pass, key: string, parent: string, name: string): string
	return el(p, key, parent, "span", { class = "ico", svg = ICONS[name], attrs = { ["aria-hidden"] = "true" } })
end

local function bufo(p: Pass, key: string, parent: string, name: string): string
	return el(p, key, parent, "span", { class = "bufo b-" .. name, attrs = { ["aria-hidden"] = "true" } })
end

local function marked(p: Pass, key: string, parent: string, text: string, needle: string)
	el(p, key, parent, "span", { class = "t" })
	local from, to = nil, nil
	if needle ~= "" then
		from, to = string.find(string.lower(text), needle, 1, true)
	end
	if from == nil or to == nil then
		label(p, key .. "/a", key, "", text)
		return
	end
	label(p, key .. "/a", key, "", string.sub(text, 1, from - 1))
	label(p, key .. "/b", key, "hit", string.sub(text, from, to))
	label(p, key .. "/c", key, "", string.sub(text, to + 1))
end

local function keycaps(p: Pass, key: string, parent: string, chords: { { string } })
	el(p, key, parent, "span", { class = "kcs", attrs = { ["aria-hidden"] = "true" } })
	for c, steps in chords do
		if c > 1 then
			label(p, `{key}/or{c}`, key, "then", "or")
		end
		for at, step in steps do
			if at > 1 then
				label(p, `{key}/{c}then{at}`, key, "then", "then")
			end
			for n, cap in string.split(step, " ") do
				label(p, `{key}/{c}.{at}.{n}`, key, "cap", cap)
			end
		end
	end
end

local function button(p: Pass, key: string, parent: string, class: string, title: string, click: Click): string
	el(p, key, parent, "button", { class = "btn " .. class, attrs = { ["aria-label"] = title }, on = CLICK })
	p.clicks[key] = click
	return key
end

local function found(needle: string, haystack: { string }): boolean
	if needle == "" then
		return true
	end
	for _, text in haystack do
		if string.find(string.lower(text), needle, 1, true) then
			return true
		end
	end
	return false
end

local function frame(p: Pass, view: string, title: string, task: string?, group: string?)
	if view == "switch" or view == "keys" then
		el(p, "scrim", "", "div", { class = "scrim", attrs = { ["aria-hidden"] = "true" }, on = CLICK })
		p.clicks.scrim = { name = "close", value = "" }
	end
	el(p, "wm", "", "div", { class = "wm v-" .. view, attrs = { role = "dialog", ["aria-label"] = title } })
	el(p, "wm/h", "wm", "header", { class = "mh", attrs = if task then { ["data-task"] = task } else nil })
	el(p, "wm/h/b", "wm/h", "span", {
		class = if task then "bufo task-bufo" else "bufo b-search",
		attrs = { ["aria-hidden"] = "true" },
	})
	el(p, "wm/h/n", "wm/h", "div", { class = "mn" })
	label(p, "wm/h/t", "wm/h/n", "mt", title)
	if group then
		label(p, "wm/h/g", "wm/h/n", "mg", group)
	end
	button(p, "wm/x", "wm/h", "ghost close", "Close", { name = "close", value = "" })
	icon(p, "wm/x/i", "wm/x", "clear")
	label(p, "wm/x/k", "wm/x", "kc", keys.caps("escape"))
end

local function search(p: Pass, placeholder: string)
	el(p, "wm/q", "wm", "div", { class = "well" })
	icon(p, "wm/q/i", "wm/q", "search")
	el(p, "q", "wm/q", "input", {
		class = "fld",
		field = query,
		attrs = { type = "search", autocomplete = "off", placeholder = placeholder, ["aria-label"] = placeholder },
		on = INPUT,
		keys = LIST_KEYS,
	})
end

local function hints(p: Pass, verb: string)
	el(p, "wm/f", "wm", "footer", { class = "mf" })
	local items = {
		{ keys.caps("up") .. " " .. keys.caps("down"), "move" },
		{ keys.caps("enter"), verb },
		{ keys.caps("escape"), "close" },
	}
	for i, item in items do
		local k = "wm/f/" .. i
		el(p, k, "wm/f", "span", { class = "hint" })
		keycaps(p, k .. "/k", k, { { item[1] } })
		label(p, k .. "/t", k, "ht", item[2])
	end
end

local function nothing(p: Pass, parent: string, text: string)
	local e = el(p, parent .. "/empty", parent, "div", { class = "empty" })
	bufo(p, e .. "/b", e, "shrug")
	label(p, e .. "/t", e, "et", text)
end

local function settlePick(ids: { string }, preferred: string?)
	order = ids
	if pick then
		for _, id in ids do
			if id == pick then
				return
			end
		end
	end
	pick = preferred or ids[1]
end

local function switchView(p: Pass, m: SwitchModel)
	frame(p, "switch", "Jump to")
	search(p, "Folders, terminals and recently closed")
	local needle = string.lower(query)
	local ids: { string } = {}
	local visible: { SwitchRow } = {}
	local preferred: string? = nil
	for _, r in m.rows do
		if found(needle, { r.title, r.sub }) then
			table.insert(visible, r)
			table.insert(ids, r.id)
			if preferred == nil and not r.current then
				preferred = r.id
			end
		end
	end
	settlePick(ids, preferred)
	el(p, "ls", "wm", "div", { class = "opts", attrs = { role = "listbox", ["aria-label"] = "Results" } })
	for _, r in visible do
		local key = "o:" .. r.id
		local on = r.id == pick
		local look = if r.kind == "agent" then " st-" .. r.state else " k-" .. r.kind
		el(p, key, "ls", "button", {
			class = "opt" .. look .. (if on then " sel" else ""),
			attrs = {
				role = "option",
				["aria-selected"] = tostring(on),
				["aria-label"] = r.title .. ", " .. r.sub,
				["data-color"] = r.color or "gray",
			},
			on = CLICK,
		})
		p.clicks[key] = { name = "open", value = r.id }
		if r.kind == "agent" then
			local b = BUFO[r.state]
			if b then
				bufo(p, key .. "/m", key, b)
			else
				el(p, key .. "/m", key, "span", { class = "slot" })
			end
		else
			icon(p, key .. "/m", key, if r.kind == "recent" then "history" else r.kind)
		end
		marked(p, key .. "/t", key, r.title, needle)
		if WORD[r.state] then
			label(p, key .. "/st", key, "say st-" .. r.state, WORD[r.state])
		end
		if r.current then
			label(p, key .. "/c", key, "here", "current")
		end
		label(p, key .. "/s", key, "sub", r.sub)
		if r.digit then
			label(p, key .. "/d", key, if r.kind == "folder" then "dg" else "dg plain", tostring(r.digit))
		end
	end
	if #visible == 0 then
		nothing(p, "ls", if query == "" then "Nothing to jump to yet" else "Nothing matches “" .. query .. "”")
	end
	hints(p, "open")
end

local function keysView(p: Pass, m: KeysModel)
	local needle = string.lower(query)
	local ids: { string } = {}
	local visible: { KeyRow } = {}
	for _, r in m.rows do
		local chords = chords_in(r)
		if #chords > 0 and found(needle, { r.label, r.keys, spoken(chords), r.group }) then
			table.insert(visible, r)
			table.insert(ids, r.id)
		end
	end
	settlePick(ids, nil)
	local at = table.find(ids, pick or "")
	local chosen = if at then visible[at] else nil
	frame(
		p,
		"keys",
		"Keyboard shortcuts",
		if chosen then chosen.task or "other" else "rest",
		if chosen then chosen.group else nil
	)
	search(p, "Filter by action, key or group")
	el(p, "ls", "wm", "div", { class = "opts", attrs = { role = "listbox", ["aria-label"] = "Shortcuts" } })
	local group: string? = nil
	for _, r in visible do
		if r.group ~= group then
			group = r.group
			local head = "gh:" .. r.id
			el(p, head, "ls", "div", { class = "kh", attrs = { ["data-task"] = r.task or "other" } })
			el(p, head .. "/b", head, "span", { class = "task-bufo", attrs = { ["aria-hidden"] = "true" } })
			label(p, head .. "/n", head, "kn", r.group)
		end
		local key = "o:" .. r.id
		local on = r.id == pick
		local chords = chords_in(r)
		local shown_steps: { { string } } = {}
		for _, chord in chords do
			shown_steps[#shown_steps + 1] = keys.steps(chord)
		end
		el(p, key, "ls", "button", {
			class = "opt krow" .. (if on then " sel" else ""),
			attrs = {
				role = "option",
				["aria-selected"] = tostring(on),
				["aria-label"] = r.label .. ", " .. spoken(chords),
				["data-task"] = r.task or "other",
			},
			on = CLICK,
		})
		p.clicks[key] = { name = "run", value = r.id }
		marked(p, key .. "/t", key, r.label, needle)
		keycaps(p, key .. "/k", key, shown_steps)
	end
	if #visible == 0 then
		nothing(p, "ls", "No shortcut matches “" .. query .. "”")
	end
	hints(p, "run")
end

local function render(ui: PaneUI, m: Modal)
	local fresh = m.view ~= shown
	if fresh then
		query = ""
		pick = nil
	end
	shown = m.view
	current = m
	local p: Pass = { clicks = {} }
	tree.begin(nodes, ui)
	if m.view == "switch" then
		switchView(p, m)
	else
		keysView(p, m)
	end
	tree.settle(nodes)
	clicks = p.clicks
end

local function take_focus(ui: PaneUI)
	ui.focus("q")
end

local function mount(ui: PaneUI, m: Modal)
	render(ui, m)
	ui.after(0, take_focus)
end

local function redraw(ui: PaneUI)
	local m = current
	if m then
		render(ui, m)
	end
end

local function move(ui: PaneUI, step: number)
	if #order == 0 then
		return
	end
	local at = 1
	for i, id in order do
		if id == pick then
			at = i
		end
	end
	local chosen = order[(at - 1 + step) % #order + 1]
	pick = chosen
	redraw(ui)
	ui.scroll_into_view("o:" .. chosen, "nearest")
end

local function activate(ui: PaneUI, key: string)
	local c = clicks[key]
	if c then
		ui.send(key, c.name, c.value)
	end
end

local function event(ui: PaneUI, ev: PaneEvent)
	local name = ev.ev
	if name == "click" then
		activate(ui, ev.key)
	elseif name == "input" then
		local rec = nodes.prev[ev.key]
		if rec then
			rec.field = ev.value
		end
		if ev.key == "q" then
			query = ev.value
			pick = nil
			redraw(ui)
		end
	elseif name == "shortcut" then
		local action = ev.value
		if action == "down" then
			move(ui, 1)
		elseif action == "up" then
			move(ui, -1)
		elseif action == "open" then
			if pick then
				activate(ui, "o:" .. pick)
			end
		else
			activate(ui, action)
		end
	end
end

local program: PaneProgram<Modal> = {
	mount = mount,
	update = render,
	event = event,
	unmount = function()
		nodes = tree.new()
		clicks = {}
		current = nil
		shown = ""
		query = ""
		pick = nil
		order = {}
	end,
}

return program
