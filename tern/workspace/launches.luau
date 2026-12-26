--!strict
local store = require("./store")

type Launch = { alias: string, address: string, pane: number, parent: number, at: number }

local DIR = tern.plugin.data .. "/launches"
local SUFFIX = ".json"
local KEEP_S = 24 * 60 * 60

tern.fs.mkdir(DIR)

local launches = {}

local function decode(body: string): Launch?
	local ok, value = pcall(tern.json.decode, body)
	if not ok or type(value) ~= "table" then
		return nil
	end
	local alias, address = value.alias, value.address
	local pane, parent, at = value.pane, value.parent, value.at
	if type(alias) ~= "string" or type(address) ~= "string" then
		return nil
	end
	if type(pane) ~= "number" or type(parent) ~= "number" or type(at) ~= "number" then
		return nil
	end
	return { alias = alias, address = address, pane = pane, parent = parent, at = at }
end

local function machine(address: string): string
	local host = string.match(address, "([^@]+)$") or address
	return string.lower((string.gsub(host, ":%d+$", "")))
end

local function short(name: string): string
	return string.match(name, "^([%w%-]+)%.%a") or name
end

local function is_target(host: ManagedHost, launch: Launch): boolean
	if host.kind ~= "remote" then
		return false
	end
	local alias, name = string.lower(launch.alias), string.lower(host.name)
	return (host.address ~= nil and machine(host.address) == string.lower(launch.address))
		or name == alias
		or short(name) == alias
end

local function pane_here(host: ManagedHost, pane: number): number
	return 2 ^ 52 + host.id * 2 ^ 46 + math.floor(pane / 2 ^ 32) * 2 ^ 20 + pane % 2 ^ 32
end

local function key_of(cx: WindowCx, launch: Launch): string?
	for _, host in cx.hosts:list() do
		local pane = pane_here(host, launch.pane)
		if is_target(host, launch) and cx.session:pane(pane) ~= nil then
			return store.pane_key(store.host_key(host), pane)
		end
	end
	return nil
end

function launches.adopt(cx: WindowCx)
	if not tern.fs.exists(DIR) then
		return
	end
	local threads: { [string]: string }? = nil
	local settled: { string } = {}
	for _, name in tern.fs.list(DIR) do
		if string.sub(name, -#SUFFIX) ~= SUFFIX then
			continue
		end
		local path = DIR .. "/" .. name
		local read, body = pcall(tern.fs.read, path)
		if not read then
			continue
		end
		local launch = decode(body)
		if launch == nil or os.time() - launch.at > KEEP_S then
			table.insert(settled, path)
			continue
		end
		local key = if cx.session:pane(launch.parent) then key_of(cx, launch) else nil
		if key == nil then
			continue
		end
		local known = threads or store.threads()
		if known[key] == nil then
			known[key] = store.pane_key("local", launch.parent)
			threads = known
		end
		table.insert(settled, path)
	end
	if threads ~= nil then
		store.save_threads(threads)
	end
	for _, path in settled do
		pcall(tern.fs.remove, path)
	end
end

return launches
