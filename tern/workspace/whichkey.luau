--!strict

local chords_of = require("./panel/keys")
local tasks = require("./tasks")

export type Row = { keys: { string }, label: string, main: boolean }
export type Group = { id: string, name: string, rows: { Row } }
export type Model = { held: string, columns: { { Group } } }

type Bound = { chord: string, action: string, first: string?, place: tasks.Place? }

local MOUNT = "ws-keys"
local HELD = "alt"
local SHOW_ACTION = "plugin.workspace.alt_keys"
local LAST = 100
local SHOTTR: { [string]: boolean } = { ["alt+u"] = true, ["alt+shift+u"] = true }

local whichkey = {}
local shown = false
local cached: Model? = nil

local function effort(chord: string): number
	local key = string.match(chord, "([^+]+)$") or chord
	local shift = if string.find(chord, "shift+", 1, true) then 10 else 0
	return shift + (if string.match(key, "^%a$") then 0 else 1)
end

local function easier(a: string, b: string): boolean
	local left, right = effort(a), effort(b)
	if left ~= right then
		return left < right
	end
	return a < b
end

local function digit_of(chord: string): string
	return string.match(chord, "(%d)$") or ""
end

local function caps_of(bound: Bound): { string }
	local caps = string.split(chords_of.caps(string.sub(bound.chord, #HELD + 2)), " ")
	local first = bound.first
	if first and first ~= bound.chord then
		caps[#caps] = `{digit_of(first)}–{caps[#caps]}`
	end
	return caps
end

function whichkey.model(chords: { [string]: { string } }, labels: { [string]: string }, mac: boolean): Model
	local names: { string } = {}
	for chord in chords do
		if
			string.sub(chord, 1, #HELD + 1) == HELD .. "+"
			and string.find(chord, ">", 1, true) == nil
			and chords_of.pressed(chord)
			and not (mac and SHOTTR[chord])
		then
			table.insert(names, chord)
		end
	end
	table.sort(names, easier)

	local list: { Bound } = {}
	local by_action: { [string]: Bound } = {}
	for _, chord in names do
		local action = chords[chord][1]
		if action == nil or action == SHOW_ACTION then
			continue
		end
		local family = tasks.family(action)
		local held = by_action[family or action]
		if held == nil then
			local bound: Bound = {
				chord = chord,
				action = action,
				first = if family then chord else nil,
				place = tasks.place(action),
			}
			by_action[family or action] = bound
			table.insert(list, bound)
		elseif family and digit_of(chord) > digit_of(held.chord) then
			held.chord = chord
		end
	end
	table.sort(list, function(a: Bound, b: Bound): boolean
		local left = if a.place then a.place.order else LAST
		local right = if b.place then b.place.order else LAST
		if left ~= right then
			return left < right
		end
		return a.action < b.action
	end)

	local rows: { [string]: { Row } } = {}
	for _, bound in list do
		local place = bound.place
		local id = if place then place.group else tasks.REST
		rows[id] = rows[id] or {}
		table.insert(rows[id], {
			keys = caps_of(bound),
			label = if place then place.label else labels[bound.action] or bound.action,
			main = place ~= nil and place.main,
		})
	end

	local columns: { { Group } } = {}
	for _, group in tasks.GROUPS do
		local held = rows[group.id]
		if held then
			local column = columns[group.column] or {}
			columns[group.column] = column
			table.insert(column, { id = group.id, name = group.name, rows = held })
		end
	end
	local filled: { { Group } } = {}
	for at = 1, #tasks.GROUPS do
		if columns[at] then
			table.insert(filled, columns[at])
		end
	end
	return { held = chords_of.caps(HELD), columns = filled }
end

function whichkey.show(cx: WindowCx)
	if shown then
		return
	end
	local model = cached
	if model == nil then
		local labels: { [string]: string } = {}
		for _, action in cx.actions:list() do
			labels[action.id] = action.label
		end
		local chords: { [string]: { string } } = {}
		for chord, bound in cx.settings:keybinds() do
			chords[chord] = if type(bound) == "string" then { bound } else bound
		end
		model = whichkey.model(chords, labels, tern.runtime.os == "macos")
		cached = model
	end
	tern.ui.mount(MOUNT, {
		ui = "keys",
		slot = "statusbar.popover",
		model = model,
		closed = function()
			shown = false
		end,
	})
	shown = true
end

function whichkey.hide()
	if shown then
		shown = false
		tern.ui.unmount(MOUNT)
	end
end

function whichkey.setup()
	tern.command({ id = "alt_keys", title = "Show the alt shortcuts", icon = "workspace-rail", run = whichkey.show })
	tern.command({
		id = "alt_keys_hide",
		title = "Hide the alt shortcuts",
		icon = "workspace-rail",
		run = function(_cx: WindowCx)
			whichkey.hide()
		end,
	})
end

return whichkey
