--!strict
local store = require("./store")

type Choice = (WindowCx) -> ()

local listeners: { (WindowCx) -> () } = {}

local folders = {}

local function trim(text: string): string
	return string.match(text, "^%s*(.-)%s*$") or ""
end

local function add(items: { PickItem }, choices: { [PickItem]: Choice }, item: PickItem, choice: Choice)
	table.insert(items, item)
	choices[item] = choice
end

local function pick_one(cx: WindowCx, placeholder: string, items: { PickItem }, choices: { [PickItem]: Choice })
	cx:pick({ items = items, placeholder = placeholder }):next(function(result: PickItem?, _err: string?, picked: WindowCx?)
		if result == nil or picked == nil then
			return
		end
		local choice = choices[result]
		if choice ~= nil then
			choice(picked)
		end
	end)
end

local function ask_name(cx: WindowCx, placeholder: string, value: string?, done: (WindowCx, string) -> ())
	cx:prompt({ value = value, placeholder = placeholder }):next(function(text: string?, _err: string?, asked: WindowCx?)
		if text == nil or asked == nil then
			return
		end
		local name = trim(text)
		if name == "" then
			asked:toast("error", "Invalid name", "Blank names are not allowed")
			return
		end
		done(asked, name)
	end)
end

local function notify(cx: WindowCx)
	for _, listener in listeners do
		listener(cx)
	end
end

local function named_sessions(cx: WindowCx, name: string): { ManagedSession }
	local found: { ManagedSession } = {}
	for _, session in cx.sessions:list() do
		if session.name == name then
			table.insert(found, session)
		end
	end
	return found
end

local function session_named(cx: WindowCx, name: string, host: number?): ManagedSession?
	for _, session in named_sessions(cx, name) do
		if host == nil or session.host == host then
			return session
		end
	end
	return nil
end

local function live_names(cx: WindowCx): { string }
	local live: { [string]: boolean } = {}
	for _, session in cx.sessions:list() do
		live[session.name] = true
	end
	local names: { string } = {}
	for _, name in store.folders().names do
		if live[name] then
			table.insert(names, name)
		end
	end
	return names
end

local function session_by_id(cx: WindowCx, id: number): ManagedSession?
	for _, session in cx.sessions:list() do
		if session.id == id then
			return session
		end
	end
	return nil
end

local function find_tab(cx: WindowCx, tab: number): TabInfo?
	for _, info in cx.session:tabs() do
		if info.id == tab then
			return info
		end
	end
	return nil
end

local function session_of_pane(cx: WindowCx, pane: number): ManagedSession?
	local tab = cx.session:tab_of(pane)
	local info = if tab then find_tab(cx, tab) else nil
	if info == nil then
		return nil
	end
	return session_by_id(cx, info.session)
end

local function host_connected(cx: WindowCx, id: number): boolean
	for _, host in cx.hosts:list() do
		if host.id == id then
			return host.state == "connected"
		end
	end
	return false
end

local function create_on(cx: WindowCx, host: number, name: string): ManagedSession
	if cx.hosts:current().id ~= host then
		cx.hosts:switch(host)
	end
	return cx.sessions:create({ name = name })
end

local function rename_to(cx: WindowCx, old: string, name: string)
	if name == old then
		return
	end
	local sessions = named_sessions(cx, old)
	if #sessions == 0 then
		cx:toast("error", "That folder no longer exists")
		return
	end
	for _, session in sessions do
		if session_named(cx, name, session.host) ~= nil then
			cx:toast("error", "There is already a folder named " .. name, "On the same machine")
			return
		end
	end
	for _, session in sessions do
		cx.sessions:rename(session.id, name)
	end
	local data = store.folders()
	store.rename_folder(data, old, name)
	store.save_folders(data)
	notify(cx)
	cx:toast("success", "Renamed " .. old .. " to " .. name)
end

local function rename_folder(cx: WindowCx, old: string)
	ask_name(cx, "Folder name", old, function(asked: WindowCx, name: string)
		rename_to(asked, old, name)
	end)
end

function folders.changed(fn: (cx: WindowCx) -> ())
	table.insert(listeners, fn)
end

local function open_terminal(cx: WindowCx, target: number)
	for _, host in cx.hosts:list() do
		if host.id == target then
			if host.state ~= "connected" then
				cx:toast("error", "That host is not connected", host.name)
				return
			end
			if host.current then
				cx.layout:new_tab()
				return
			end
			local folder = cx.sessions:current().name
			local existing = session_named(cx, folder, target)
			if existing ~= nil then
				cx.sessions:switch(existing.id)
				cx.layout:new_tab()
			else
				create_on(cx, target, folder)
			end
			return
		end
	end
	cx:toast("error", "That host is no longer attached")
end

function folders.new_terminal(cx: WindowCx)
	local hosts: { ManagedHost } = {}
	for _, host in cx.hosts:list() do
		if host.state == "connected" then
			table.insert(hosts, host)
		end
	end
	if #hosts == 0 then
		cx:toast("error", "No host is connected")
		return
	end
	if #hosts == 1 then
		open_terminal(cx, hosts[1].id)
		notify(cx)
		return
	end
	table.sort(hosts, function(a: ManagedHost, b: ManagedHost): boolean
		if a.current ~= b.current then
			return a.current
		end
		return string.lower(a.name) < string.lower(b.name)
	end)
	local items: { PickItem } = {}
	local choices: { [PickItem]: Choice } = {}
	for _, host in hosts do
		local id = host.id
		local detail: string? = nil
		if host.address ~= nil and host.address ~= "" and host.address ~= host.name then
			detail = host.address
		end
		add(items, choices, {
			label = host.name,
			detail = detail,
			icon = if host.kind == "local" then "laptop" else "server",
			current = host.current,
		}, function(picked: WindowCx)
			open_terminal(picked, id)
			notify(picked)
		end)
	end
	pick_one(cx, "New terminal on…", items, choices)
end

function folders.new_folder(cx: WindowCx)
	ask_name(cx, "Folder name", nil, function(asked: WindowCx, name: string)
		local existing = session_named(asked, name, asked.hosts:current().id)
		if existing ~= nil then
			asked.sessions:switch(existing.id)
		else
			asked.sessions:create({ name = name })
		end
		notify(asked)
	end)
end

function folders.tab_panes(cx: WindowCx, tab: number): { number }
	local panes: { number } = {}
	for _, info in cx.session:panes() do
		if info.tab == tab then
			table.insert(panes, info.pane)
		end
	end
	return panes
end

function folders.move_to(cx: WindowCx, panes: { number }, name: string)
	local first = panes[1]
	if first == nil then
		return
	end
	local source = session_of_pane(cx, first)
	if source == nil then
		cx:toast("error", "That terminal is gone")
		return
	end
	if source.name == name then
		return
	end
	if not host_connected(cx, source.host) then
		cx:toast("error", "That host is not connected")
		return
	end
	local origin = cx.session:tab_of(first)
	local before = if origin then find_tab(cx, origin) else nil
	local whole = origin ~= nil and #panes == #folders.tab_panes(cx, origin)
	local target = session_named(cx, name, source.host)
	local leftover: number? = nil
	if target == nil then
		target = create_on(cx, source.host, name)
		leftover = cx.session:focused()
	end
	local tab, failure = cx.layout:move_to_new_tab(first, target.id)
	if tab == nil then
		if leftover ~= nil then
			cx.sessions:close(target.id)
		end
		cx:toast("error", "Move failed", failure)
		return
	end
	for index = 2, #panes do
		local moved, reason = cx.layout:move_to_tab(panes[index], tab)
		if not moved then
			cx:toast("error", "Move failed", reason)
		end
	end
	if whole and before ~= nil then
		if before.name ~= nil then
			cx.layout:name_tab(tab, before.name)
		end
		if before.color ~= nil then
			cx.layout:color_tab(tab, before.color)
		end
	end
	if leftover ~= nil then
		cx.layout:close(leftover)
	end
	cx.layout:focus(first)
	notify(cx)
	cx:toast("success", "Moved to " .. name)
end

function folders.move(cx: WindowCx, panes: { number })
	local first = panes[1]
	local source = if first then session_of_pane(cx, first) else nil
	if source == nil then
		cx:toast("error", "That terminal is gone")
		return
	end
	local items: { PickItem } = {}
	local choices: { [PickItem]: Choice } = {}
	for _, name in live_names(cx) do
		add(items, choices, { label = name, current = name == source.name }, function(picked: WindowCx)
			folders.move_to(picked, panes, name)
		end)
	end
	add(items, choices, { label = "New folder…" }, function(picked: WindowCx)
		ask_name(picked, "Folder name", nil, function(asked: WindowCx, name: string)
			folders.move_to(asked, panes, name)
		end)
	end)
	pick_one(cx, "Move to folder", items, choices)
end

function folders.rename(cx: WindowCx, old: string?)
	rename_folder(cx, old or cx.sessions:current().name)
end

function folders.set_color(cx: WindowCx, name: string, value: string)
	local color = store.color(value)
	if color == nil then
		cx:toast("error", "Unknown color", value)
		return
	end
	local data = store.folders()
	data.colors[name] = color
	store.save_folders(data)
	notify(cx)
end

function folders.set_lock(cx: WindowCx, name: string, locked: boolean)
	local sessions = named_sessions(cx, name)
	if #sessions == 0 then
		cx:toast("error", "That folder no longer exists")
		return
	end
	for _, session in sessions do
		if locked then
			cx.sessions:lock(session.id)
		else
			cx.sessions:unlock(session.id)
		end
	end
	notify(cx)
end

function folders.close(cx: WindowCx, name: string)
	local sessions = named_sessions(cx, name)
	if #sessions == 0 then
		cx:toast("error", "That folder no longer exists")
		return
	end
	for _, session in sessions do
		if not session.locked then
			cx.sessions:close(session.id)
		end
	end
	if #named_sessions(cx, name) == 0 then
		local data = store.folders()
		store.forget_folder(data, name)
		store.save_folders(data)
	end
	notify(cx)
end

function folders.unlink_name(cx: WindowCx, tab: number)
	local info = find_tab(cx, tab)
	if info == nil then
		return
	end
	cx.layout:name_tab(tab, nil)
	if info.name ~= nil then
		cx.layout:name_tab(tab, info.name)
	end
end

function folders.rename_tab(cx: WindowCx, tab: number)
	local info = find_tab(cx, tab)
	if info == nil then
		cx:toast("error", "That terminal is gone")
		return
	end
	cx:prompt({ value = info.name or "", placeholder = "Terminal name" }):next(function(text: string?, _err: string?, asked: WindowCx?)
		if text == nil or asked == nil then
			return
		end
		if find_tab(asked, tab) == nil then
			asked:toast("error", "That terminal is gone")
			return
		end
		local name = trim(text)
		folders.unlink_name(asked, tab)
		asked.layout:name_tab(tab, if name == "" then nil else name)
		notify(asked)
	end)
end

return folders
