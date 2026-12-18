--!strict
local model = require("./model")

export type Folders = {
	names: { string },
	members: { [string]: string },
	colors: { [string]: model.Color },
	collapsed: { [string]: boolean },
}
export type RecentEntry = { title: string, cwd: string, host: string, label: string }

local store = {}

local RECENT_LIMIT = 8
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

function store.host_key(host: ManagedHost): string
	if host.kind == "local" then
		return "local"
	end
	return host.address or string.lower(host.name)
end

function store.session_key(host_key: string, name: string): string
	return host_key .. "\0" .. name
end

function store.pane_key(host_key: string, pane: number): string
	return host_key .. "\0" .. pane
end

function store.color(value: string): model.Color?
	return decode_color(value)
end

function store.folders(): Folders
	local value = tern.kv.get("folders")
	if type(value) ~= "table" then
		return { names = {}, members = {}, colors = {}, collapsed = {} }
	end
	return {
		names = decode_list(value.names, decode_string),
		members = decode_map(value.members, decode_string),
		colors = decode_map(value.colors, decode_color),
		collapsed = decode_map(value.collapsed, decode_true),
	}
end

function store.save_folders(folders: Folders)
	tern.kv.set("folders", folders)
end

function store.assign(folders: Folders, key: string, folder: string?)
	if folder == nil then
		folders.members[key] = nil
		return
	end
	folders.members[key] = folder
	if table.find(folders.names, folder) == nil then
		table.insert(folders.names, folder)
	end
end

function store.rename_folder(folders: Folders, old: string, new: string)
	if old == new then
		return
	end
	local index = table.find(folders.names, old)
	if index ~= nil then
		if table.find(folders.names, new) == nil then
			folders.names[index] = new
		else
			table.remove(folders.names, index)
		end
	end
	for key, folder in folders.members do
		if folder == old then
			folders.members[key] = new
		end
	end
	move_key(folders.colors, old, new)
	move_key(folders.collapsed, old, new)
end

function store.delete_folder(folders: Folders, name: string)
	local index = table.find(folders.names, name)
	if index ~= nil then
		table.remove(folders.names, index)
	end
	folders.colors[name] = nil
	folders.collapsed[name] = nil
	for key, folder in folders.members do
		if folder == name then
			folders.members[key] = nil
		end
	end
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

function store.rekey(folders: Folders, old_key: string, new_key: string): boolean
	local folder = folders.members[old_key]
	if folder == nil or old_key == new_key then
		return false
	end
	folders.members[old_key] = nil
	folders.members[new_key] = folder
	return true
end

function store.compact(): boolean
	return tern.kv.get("compact") == true
end

function store.set_compact(value: boolean)
	tern.kv.set("compact", value)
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
