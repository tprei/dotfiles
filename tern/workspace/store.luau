--!strict
local model = require("./model")
local host_key = require("./hostkey")

export type Folders = {
	names: { string },
	colors: { [string]: model.Color },
	collapsed: { [string]: boolean },
}
export type RecentEntry = { title: string, cwd: string, host: string, label: string }

local store = {}

local RECENT_LIMIT = 30
local COLORS: { model.Color } = { "red", "orange", "yellow", "green", "aqua", "blue", "purple", "gray" }

local function decode_string(value: any): string?
	if type(value) == "string" then
		return value
	end
	return nil
end

local function decode_boolean(value: any): boolean?
	if type(value) == "boolean" then
		return value
	end
	return nil
end

local function decode_true(value: any): boolean?
	if value == true then
		return true
	end
	return nil
end

local function decode_color(value: any): model.Color?
	local index = table.find(COLORS, value)
	if index == nil then
		return nil
	end
	return COLORS[index]
end

local function decode_recent(value: any): RecentEntry?
	if type(value) ~= "table" then
		return nil
	end
	local title = decode_string(value.title)
	local cwd = decode_string(value.cwd)
	local host = decode_string(value.host)
	local label = decode_string(value.label)
	if title == nil or cwd == nil or host == nil or label == nil then
		return nil
	end
	return { title = title, cwd = cwd, host = host, label = label }
end

local function decode_list<T>(value: any, decode: (any) -> T?): { T }
	local list: { T } = {}
	if type(value) == "table" then
		for _, item in value do
			local decoded = decode(item)
			if decoded ~= nil then
				table.insert(list, decoded)
			end
		end
	end
	return list
end

local function decode_map<T>(value: any, decode: (any) -> T?): { [string]: T }
	local map: { [string]: T } = {}
	if type(value) == "table" then
		for key, item in value do
			local decoded = decode(item)
			if type(key) == "string" and decoded ~= nil then
				map[key] = decoded
			end
		end
	end
	return map
end

local function move_key<T>(map: { [string]: T }, old: string, new: string)
	local value = map[old]
	if value ~= nil then
		map[old] = nil
		map[new] = value
	end
end

store.host_key = host_key

function store.pane_key(host_key: string, pane: number): string
	return host_key .. "\0" .. pane
end

function store.color(value: string): model.Color?
	return decode_color(value)
end

function store.folders(): Folders
	local value = tern.kv.get("folders")
	if type(value) ~= "table" then
		return { names = {}, colors = {}, collapsed = {} }
	end
	return {
		names = decode_list(value.names, decode_string),
		colors = decode_map(value.colors, decode_color),
		collapsed = decode_map(value.collapsed, decode_true),
	}
end

function store.save_folders(folders: Folders)
	tern.kv.set("folders", folders)
end

function store.adopt_folder(folders: Folders, name: string): boolean
	local changed = false
	local index = table.find(folders.names, name)
	if index == nil then
		table.insert(folders.names, name)
		index = #folders.names
		changed = true
	end
	if folders.colors[name] == nil then
		folders.colors[name] = COLORS[(index - 1) % (#COLORS - 1) + 1]
		changed = true
	end
	return changed
end

function store.rename_folder(folders: Folders, old: string, new: string)
	if old == new then
		return
	end
	local index = table.find(folders.names, old)
	if table.find(folders.names, new) ~= nil then
		if index ~= nil then
			table.remove(folders.names, index)
		end
		folders.colors[old] = nil
		folders.collapsed[old] = nil
		return
	end
	if index ~= nil then
		folders.names[index] = new
	end
	move_key(folders.colors, old, new)
	move_key(folders.collapsed, old, new)
end

function store.forget_folder(folders: Folders, name: string)
	local index = table.find(folders.names, name)
	if index ~= nil then
		table.remove(folders.names, index)
	end
	folders.colors[name] = nil
	folders.collapsed[name] = nil
end

function store.order_folder(folders: Folders, name: string, before: string?)
	if name == before then
		return
	end
	local from = table.find(folders.names, name)
	if from == nil then
		return
	end
	table.remove(folders.names, from)
	local to = if before then table.find(folders.names, before) else nil
	table.insert(folders.names, to or #folders.names + 1, name)
end

function store.compact(): boolean
	return tern.kv.get("compact") == true
end

function store.set_compact(value: boolean)
	tern.kv.set("compact", value)
end

function store.nested(): boolean
	return tern.kv.get("nested") ~= false
end

function store.set_nested(value: boolean)
	tern.kv.set("nested", value)
end

function store.rail(): boolean
	return tern.kv.get("rail") ~= false
end

function store.set_rail(value: boolean)
	tern.kv.set("rail", value)
end

function store.pins(): { [string]: boolean }
	return decode_map(tern.kv.get("pins"), decode_boolean)
end

function store.set_pin(key: string, on: boolean)
	local pins = store.pins()
	if on then
		pins[key] = true
	else
		pins[key] = nil
	end
	tern.kv.set("pins", pins)
end

function store.lineage(): { [string]: string }
	return decode_map(tern.kv.get("lineage"), decode_string)
end

function store.set_lineage(key: string, title: string?)
	local lineage = store.lineage()
	if title == nil then
		lineage[key] = nil
	else
		lineage[key] = title
	end
	tern.kv.set("lineage", lineage)
end

function store.threads(): { [string]: string }
	return decode_map(tern.kv.get("threads"), decode_string)
end

function store.save_threads(threads: { [string]: string })
	tern.kv.set("threads", threads)
	local parents: { [string]: boolean } = {}
	for _, parent in threads do
		parents[parent] = true
	end
	local folded = store.folded()
	local stale = false
	for key in folded do
		if not parents[key] then
			folded[key] = nil
			stale = true
		end
	end
	if stale then
		tern.kv.set("threads_folded", folded)
	end
end

function store.folded(): { [string]: boolean }
	return decode_map(tern.kv.get("threads_folded"), decode_true)
end

function store.set_folded(key: string, on: boolean)
	local folded = store.folded()
	if on then
		folded[key] = true
	else
		folded[key] = nil
	end
	tern.kv.set("threads_folded", folded)
end

function store.forget_thread(key: string)
	local threads = store.threads()
	local changed = false
	for child, parent in threads do
		if child == key or parent == key then
			threads[child] = nil
			changed = true
		end
	end
	if changed then
		store.save_threads(threads)
	end
end

function store.recent(): { RecentEntry }
	return decode_list(tern.kv.get("recent"), decode_recent)
end

function store.push_recent(entry: RecentEntry)
	local entries: { RecentEntry } = { entry }
	for _, item in store.recent() do
		if #entries == RECENT_LIMIT then
			break
		end
		if item.host ~= entry.host or item.cwd ~= entry.cwd or item.title ~= entry.title then
			table.insert(entries, item)
		end
	end
	tern.kv.set("recent", entries)
end

function store.remove_recent(index: number)
	local entries = store.recent()
	if entries[index] == nil then
		return
	end
	table.remove(entries, index)
	tern.kv.set("recent", entries)
end

return store
