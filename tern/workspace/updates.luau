--!strict
local KEY = "checked_version"
local WAITING_KEY = "check_waiting"

local updates = {}
local waiting = false

local function two_up(path: string): string
	return (string.gsub(path, "[/\\][^/\\]+[/\\][^/\\]+$", ""))
end

local function running_version(): string?
	local path = two_up(tern.plugin.data) .. "/last-version"
	if not tern.fs.exists(path) then
		return nil
	end
	return string.match(tern.fs.read(path), "^[%w%.%+%-]+")
end

local function open_check(cx: WindowCx, before: string, version: string)
	local prompt = `Tern on this machine updated from {before} to {version}. `
		.. "Follow references/update-check.md in the tern skill."
	local pane = cx.layout:new_tab({
		cwd = if tern.runtime.os == "windows" then nil else two_up(tern.plugin.dir),
		command = `omp '{prompt}'`,
	}, { focus = false })
	if pane == nil then
		cx:toast("error", "Couldn't check what's new in Tern " .. version, "No tab opened")
		return
	end
	cx:toast("info", "Checking what's new in Tern " .. version, "In a new terminal")
end

function updates.loaded()
	if tern.kv.get(KEY) == nil then
		tern.kv.set(KEY, running_version())
	end
	if tern.kv.get(WAITING_KEY) then
		tern.kv.set(WAITING_KEY, nil)
		waiting = true
	end
end

function updates.unloading()
	if waiting then
		tern.kv.set(WAITING_KEY, true)
	end
end

function updates.window_started()
	waiting = tern.runtime.os ~= "ios"
end

function updates.check(cx: WindowCx)
	if not waiting or cx.hosts:current().kind ~= "local" then
		return
	end
	waiting = false
	local before = tern.kv.get(KEY)
	local version = running_version()
	if version == nil or version == before then
		return
	end
	tern.kv.set(KEY, version)
	if before ~= nil then
		open_check(cx, before, version)
	end
end

return updates
