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

local function host_of(hosts: { ManagedHost }, launch: Launch): ManagedHost?
	for _, host in hosts do
		if host.kind == "remote" and host.address ~= nil and machine(host.address) == string.lower(launch.address) then
			return host
		end
	end
	for _, host in hosts do
		if host.kind == "remote" and string.lower(host.name) == string.lower(launch.alias) then
			return host
		end
	end
	return nil
end

local function pane_here(host: ManagedHost, pane: number): number
	return 2 ^ 52 + host.id * 2 ^ 46 + math.floor(pane / 2 ^ 32) * 2 ^ 20 + pane % 2 ^ 32
end

function launches.adopt(cx: WindowCx)
	local threads: { [string]: string }? = nil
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
			tern.fs.remove(path)
			continue
		end
		local host = host_of(cx.hosts:list(), launch)
		local pane = if host then pane_here(host, launch.pane) else nil
		if host == nil or pane == nil or cx.session:pane(pane) == nil or cx.session:pane(launch.parent) == nil then
			continue
		end
		local known = threads or store.threads()
		local key = store.pane_key(store.host_key(host), pane)
		if known[key] == nil then
			known[key] = store.pane_key("local", launch.parent)
			threads = known
		end
		tern.fs.remove(path)
	end
	if threads ~= nil then
		store.save_threads(threads)
	end
end

return launches
