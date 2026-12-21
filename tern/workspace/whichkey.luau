--!strict

export type Row = { keys: { string }, label: string }
export type Group = { name: string, rows: { Row } }
export type Cell = { head: string?, keys: { string }?, label: string? }
export type Model = { held: string, columns: { { Cell } } }
export type Action = { id: string, label: string, group: string }

local MOUNT = "ws-keys"
local HELD = "alt"
local SHOW_ACTION = "plugin.workspace.alt_keys"
local OTHER = "Other"
local COLUMNS = 5

local CAPS: { [string]: string } = {
	minus = "-",
	equal = "=",
	comma = ",",
	period = ".",
	semicolon = ";",
	quote = "'",
	slash = "/",
	backslash = "\\",
	bracket_left = "[",
	bracket_right = "]",
	left = "←",
	right = "→",
	up = "↑",
	down = "↓",
	enter = "⏎",
	space = "␣",
	tab = "⇥",
}

local whichkey = {}
local shown = false
local cached: Model? = nil

local function cap_of(key: string): string
	local digit = string.match(key, "^digit_(%d)$")
	if digit ~= nil then
		return digit
	end
	local letter = string.match(key, "^key_(%a)$")
	if letter ~= nil then
		return letter
	end
	return CAPS[key] or key
end

local function humanize(id: string): string
	local name = string.match(id, "^plugin%.[%w_]+%.(.+)$") or id
	local words = string.gsub(name, "[_:]", " ")
	return words
end

local function group_of(id: string, action: Action?): string
	if action ~= nil and action.group ~= "" then
		return action.group
	end
	local plugin = string.match(id, "^plugin%.([%w_]+)%.")
	if plugin ~= nil then
		return string.upper(string.sub(plugin, 1, 1)) .. string.sub(plugin, 2)
	end
	return OTHER
end

local function family_of(id: string): string?
	local family = string.match(id, "^(.-)[_:]%d$")
	return family
end

function whichkey.rows(chords: { [string]: { string } }, actions: { Action }): { Group }
	local known: { [string]: Action } = {}
	for _, action in actions do
		known[action.id] = action
	end

	local names: { string } = {}
	for chord in chords do
		if string.sub(chord, 1, #HELD + 1) == HELD .. "+" and string.find(chord, ">", 1, true) == nil then
			table.insert(names, chord)
		end
	end
	table.sort(names, function(a: string, b: string): boolean
		local shift_a = string.find(a, "shift+", 1, true) ~= nil
		local shift_b = string.find(b, "shift+", 1, true) ~= nil
		if shift_a ~= shift_b then
			return shift_b
		end
		return a < b
	end)

	local groups: { Group } = {}
	local by_name: { [string]: Group } = {}
	local families: { [string]: Row } = {}
	for _, chord in names do
		local id = chords[chord][1]
		if id ~= nil and id ~= SHOW_ACTION then
			local rest = string.sub(chord, #HELD + 2)
			local shifted = string.sub(rest, 1, 6) == "shift+"
			local key = if shifted then string.sub(rest, 7) else rest
			local cap = (if shifted then "⇧" else "") .. cap_of(key)
			local action = known[id]
			local family = family_of(id)
			local held = if family then families[(if shifted then "S" else "") .. family] else nil
			if held ~= nil then
				held.keys[2] = cap
			else
				local group_name = group_of(id, action)
				local group = by_name[group_name]
				if group == nil then
					group = { name = group_name, rows = {} }
					by_name[group_name] = group
					table.insert(groups, group)
				end
				local label = if action ~= nil then action.label else humanize(id)
				local row: Row = { keys = { cap }, label = label }
				if family ~= nil then
					row.label = humanize(family) .. " N"
					families[(if shifted then "S" else "") .. family] = row
				end
				table.insert(group.rows, row)
			end
		end
	end
	table.sort(groups, function(a: Group, b: Group): boolean
		if (a.name == OTHER) ~= (b.name == OTHER) then
			return b.name == OTHER
		end
		return #a.rows > #b.rows
	end)
	return groups
end

function whichkey.columns(groups: { Group }, count: number): { { Cell } }
	local cells: { Cell } = {}
	for _, group in groups do
		table.insert(cells, { head = group.name })
		for _, row in group.rows do
			table.insert(cells, { keys = row.keys, label = row.label })
		end
	end
	local per = math.max(2, math.ceil((#cells + count) / count))
	local columns: { { Cell } } = {}
	local heading: string? = nil
	for index, cell in cells do
		local column = columns[#columns]
		if column == nil or #column >= per then
			column = {}
			table.insert(columns, column)
			if cell.head == nil and heading ~= nil then
				table.insert(column, { head = heading })
			end
		end
		if cell.head ~= nil then
			heading = cell.head
			local following = cells[index + 1]
			if #column == per - 1 and following ~= nil and following.head == nil then
				column = {}
				table.insert(columns, column)
			end
		end
		table.insert(column, cell)
	end
	return columns
end

function whichkey.show(cx: WindowCx)
	if shown then
		return
	end
	local model = cached
	if model == nil then
		local actions: { Action } = {}
		for _, action in cx.actions:list() do
			table.insert(actions, { id = action.id, label = action.label, group = action.group })
		end
		local chords: { [string]: { string } } = {}
		for chord, bound in cx.settings:keybinds() do
			chords[chord] = if type(bound) == "string" then { bound } else bound
		end
		model = { held = HELD, columns = whichkey.columns(whichkey.rows(chords, actions), COLUMNS) }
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
