--!strict

export type Ev = "click" | "contextmenu" | "drop" | "input"

export type Props = {
	class: string?,
	text: string?,
	attrs: { [string]: string }?,
	on: { Ev }?,
	drag: string?,
	svg: string?,
	motion: boolean?,
	field: string?,
	keys: { [string]: string }?,
}

export type Node = {
	parent: string,
	class: string,
	text: string?,
	attrs: { [string]: string? },
	binds: { [string]: boolean },
	drag: string?,
	svg: string?,
	field: string?,
	keys: { [string]: string? }?,
	kids: { string },
}

export type Tree = {
	ui: PaneUI?,
	prev: { [string]: Node },
	top: { string },
	seen: { [string]: Node },
	kids: { [string]: { string } },
	born: { [string]: boolean },
}

local MOTION: { flip: number?, bounce: number?, exit: number? } = { flip = 180, bounce = 0, exit = 140 }
local DRAG: { threshold: number?, axis: ("x" | "y" | "both")? } = { threshold = 6, axis = "y" }
local NONE: { [string]: string } = {}
local NO_EVENTS: { Ev } = {}
local EMPTY: { string } = {}

local tree = {}

function tree.new(): Tree
	return { ui = nil, prev = {}, top = {}, seen = {}, kids = {}, born = {} }
end

function tree.begin(t: Tree, ui: PaneUI)
	t.ui = ui
	t.seen = {}
	t.kids = {}
	t.born = {}
end

function tree.put(t: Tree, key: string, parent: string, tag: string, props: Props): Node
	local ui = t.ui :: PaneUI
	local rec: Node
	local old = t.prev[key]
	if old then
		old.parent = parent
		rec = old
	else
		ui.el(key, parent, tag)
		local fresh: Node = { parent = parent, class = "", attrs = {}, binds = {}, kids = {} }
		rec = fresh
		t.born[key] = true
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
	local value = props.field
	if value and value ~= rec.field then
		rec.field = value
		ui.field(key, value)
	end
	local claims = props.keys
	local held = rec.keys
	if claims then
		local claimed: { [string]: string? } = held or {}
		held = claimed
		rec.keys = claimed
		for combo, action in claims do
			if claimed[combo] ~= action then
				claimed[combo] = action
				ui.shortcut(key, combo, action)
			end
		end
	end
	if held then
		for combo in held do
			if claims == nil or claims[combo] == nil then
				held[combo] = nil
				ui.shortcut(key, combo, "")
			end
		end
	end
	t.seen[key] = rec
	local list = t.kids[parent]
	if list == nil then
		list = {}
		t.kids[parent] = list
	end
	table.insert(list, key)
	return rec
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

function tree.settle(t: Tree)
	local ui = t.ui :: PaneUI
	local rootWant = t.kids[""] or EMPTY
	arrange(ui, "", t.top, rootWant, t.born)
	t.top = rootWant
	for key, rec in t.seen do
		local want = t.kids[key] or EMPTY
		arrange(ui, key, rec.kids, want, t.born)
		rec.kids = want
	end
	for key, rec in t.prev do
		if t.seen[key] == nil and (rec.parent == "" or t.seen[rec.parent] ~= nil) then
			ui.remove(key)
		end
	end
	t.prev = t.seen
end

return tree
