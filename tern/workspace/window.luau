--!strict
local model = require("./model")
local rail = require("./rail")
local nav = require("./nav")
local store = require("./store")
local snapshot = require("./snapshot")
local switcher = require("./switcher")
local folders = require("./folders")
local notes = require("./notes")

local state = rail.state
local POLL_MS = 1500

local function split_first(value: string): (string, string)
	local at = string.find(value, " ", 1, true)
	if at == nil then
		return value, ""
	end
	return string.sub(value, 1, at - 1), string.sub(value, at + 1)
end

local function number_of(row: string): number?
	return tonumber(string.sub(row, 2))
end

local function count_text(count: number, one: string, many: string): string
	if count == 1 then
		return "1 " .. one
	end
	return count .. " " .. many
end

local function sync_event(_ev: unknown, cx: WindowCx)
	rail.sync(cx)
end

local function open_switcher(cx: WindowCx)
	local current = state.rail
	if current ~= nil then
		switcher.open(cx, current)
	end
end

local function agent_act(cx: WindowCx, verb: string, pane: number)
	if verb == "pin" or verb == "unpin" then
		local last = state.last
		local seen = if last then last.seen[pane] else nil
		if seen then
			store.set_pin(seen.key, verb == "pin")
		end
	elseif verb == "fork" then
		cx.layout:focus(pane)
		nav.fork(cx, pane)
	elseif verb == "interrupt" then
		cx.agents:interrupt(pane)
	elseif verb == "stop" then
		cx.agents:stop(pane)
	elseif verb == "notes" then
		notes.review(cx)
	end
end

local function session_act(cx: WindowCx, verb: string, id: number)
	if verb == "rename" then
		folders.rename_session(cx, id)
	elseif verb == "move" then
		folders.move(cx, id)
	elseif verb == "lock" then
		cx.sessions:lock(id)
	elseif verb == "unlock" then
		cx.sessions:unlock(id)
	elseif verb == "close" then
		cx.sessions:close(id)
	end
end

local function group_act(cx: WindowCx, verb: string, group: string)
	local _, name = nav.folder_of(group)
	if name == nil then
		return
	end
	if verb == "rename" then
		folders.rename(cx, name)
	elseif verb == "delete" then
		folders.delete(cx, name)
	elseif string.sub(verb, 1, 6) == "color:" then
		local color: model.Color? = store.color(string.sub(verb, 7))
		if color ~= nil then
			local data = store.folders()
			data.colors[name] = color
			store.save_folders(data)
		end
	end
end

local function act(cx: WindowCx, value: string)
	local verb, row = split_first(value)
	local kind = string.sub(row, 1, 1)
	if kind == "a" then
		local pane = number_of(row)
		if pane ~= nil then
			agent_act(cx, verb, pane)
		end
	elseif kind == "s" then
		local id = number_of(row)
		if id ~= nil then
			session_act(cx, verb, id)
		end
	elseif kind == "g" then
		group_act(cx, verb, row)
	end
end

local function move_session(_cx: WindowCx, value: string)
	local last = state.last
	local session, group = split_first(value)
	local id = number_of(session)
	if last == nil or id == nil then
		return
	end
	local key: string? = last.session_keys[id]
	local resolved, folder = nav.folder_of(group)
	if key == nil or not resolved then
		return
	end
	local data = store.folders()
	store.assign(data, key, folder)
	store.save_folders(data)
end

local function order_folder(_cx: WindowCx, value: string)
	local first, second = split_first(value)
	local _, name = nav.folder_of(first)
	local _, target = nav.folder_of(second)
	if name == nil or (second ~= "" and target == nil) then
		return
	end
	local data = store.folders()
	store.order_folder(data, name, target)
	store.save_folders(data)
end

local function create_session(cx: WindowCx, target: number)
	for _, host in cx.hosts:list() do
		if host.id == target then
			if host.state ~= "connected" then
				cx:toast("error", "That host is not connected", host.name)
				return
			end
			if not host.current then
				cx.hosts:switch(target)
			end
			cx.sessions:create()
			return
		end
	end
	cx:toast("error", "That host is no longer attached")
end

local function new_session(cx: WindowCx)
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
		create_session(cx, hosts[1].id)
		return
	end
	table.sort(hosts, function(a: ManagedHost, b: ManagedHost): boolean
		if a.current ~= b.current then
			return a.current
		end
		return string.lower(a.name) < string.lower(b.name)
	end)
	local items: { PickItem } = {}
	for _, host in hosts do
		local detail = count_text(#host.sessions, "session", "sessions")
		if host.address ~= nil and host.address ~= "" and host.address ~= host.name then
			detail = host.address .. " · " .. detail
		end
		table.insert(items, {
			label = host.name,
			detail = detail,
			icon = if host.kind == "local" then "laptop" else "server",
			current = host.current,
			host = host.id,
		})
	end
	cx:pick({ items = items, placeholder = "New session on…" }):next(function(result: PickItem?, _err: string?, picked: WindowCx?)
		if result == nil or picked == nil then
			return
		end
		create_session(picked, result.host)
		rail.sync(picked)
	end)
end

local function cmd_event(cx: WindowCx, value: string)
	if value == "search" then
		open_switcher(cx)
	elseif value == "review" then
		notes.review(cx)
	elseif value == "compact" then
		store.set_compact(not store.compact())
	elseif value == "keys" then
		switcher.keys(cx)
	elseif value == "new_folder" then
		folders.new_folder(cx, cx.sessions:current().id)
	elseif value == "new_session" then
		new_session(cx)
	end
end

local function resume_entry(cx: WindowCx, value: string)
	local index = number_of(value)
	if index ~= nil then
		nav.resume(cx, index)
	end
end

local rail_events: { [string]: (WindowCx, string) -> () } = {
	open = function(cx: WindowCx, value: string)
		nav.open_row(cx, value)
	end,
	fold = function(_cx: WindowCx, value: string)
		nav.toggle_fold(value)
	end,
	move = move_session,
	order = order_folder,
	act = act,
	attention = function(cx: WindowCx)
		nav.next_attention(cx)
	end,
	back = function(cx: WindowCx)
		nav.back(cx)
	end,
	cmd = cmd_event,
	resume = resume_entry,
}

rail.on_event(function(ev: { ev: string, value: string }, cx: WindowCx)
	local handler = rail_events[ev.ev]
	if handler ~= nil then
		handler(cx, ev.value)
	end
	rail.sync(cx)
end)

tern.on("window_start", function(cx: WindowCx)
	state.keys = snapshot.keys(cx)
	rail.sync(cx)
end)

tern.on("agent_state", function(ev: AgentStateEvent, cx: WindowCx)
	if ev.new == "waiting_input" then
		state.waits[ev.pane] = tern.now()
	else
		state.waits[ev.pane] = nil
	end
	snapshot.mark_stale(ev.pane)
	rail.sync(cx)
end)

tern.on("agent_finished", function(ev: AgentFinishedEvent, cx: WindowCx)
	if (ev.result == "done" or ev.result == "failed") and cx.session:focused() ~= ev.pane then
		state.unseen[ev.pane] = ev.result
	end
	snapshot.mark_stale(ev.pane)
	rail.sync(cx)
end)

tern.on("focus", function(ev: { pane: number }, cx: WindowCx)
	state.unseen[ev.pane] = nil
	snapshot.mark_stale(ev.pane)
	rail.sync(cx)
end)

local function host_connected(cx: WindowCx, key: string): boolean
	for _, host in cx.hosts:list() do
		if store.host_key(host) == key then
			return host.state == "connected"
		end
	end
	return false
end

tern.on("pane_closed", function(ev: PaneEvent, cx: WindowCx)
	local seen = state.seen[ev.pane]
	if seen ~= nil and host_connected(cx, seen.host) then
		local entry = { title = seen.title, cwd = seen.cwd, host = seen.host, label = seen.label }
		store.push_recent(entry)
		state.recent_at[rail.recent_key(entry)] = tern.now()
		store.set_pin(seen.key, false)
		store.set_lineage(seen.key, nil)
	end
	state.seen[ev.pane] = nil
	state.waits[ev.pane] = nil
	state.unseen[ev.pane] = nil
	snapshot.forget(ev.pane)
	local back = state.back
	if back ~= nil and back.pane == ev.pane then
		state.back = nil
	end
	rail.sync(cx)
end)

for _, name in { "pane_created", "tab_created", "tab_closed", "session_ended", "title", "cwd" } do
	tern.on(name, sync_event)
end

notes.changed(rail.sync)
folders.changed(rail.sync)

local function command(id: string, title: string, action: (cx: WindowCx) -> ())
	tern.command({
		id = id,
		title = title,
		run = function(cx: WindowCx)
			action(cx)
			rail.sync(cx)
		end,
	})
end

tern.command({
	id = "overview",
	title = "Show the session overview",
	run = function(cx: WindowCx)
		rail.sync(cx)
		open_switcher(cx)
	end,
})

tern.command({
	id = "shortcuts",
	title = "Show keyboard shortcuts",
	run = function(cx: WindowCx)
		rail.sync(cx)
		switcher.keys(cx)
	end,
})

command("toggle_compact", "Toggle compact sidebar", function()
	store.set_compact(not store.compact())
end)

command("toggle_rail", "Toggle the sidebar", rail.toggle)

command("next_session", "Next session", function(cx: WindowCx)
	nav.step_session(cx, 1)
end)

command("previous_session", "Previous session", function(cx: WindowCx)
	nav.step_session(cx, -1)
end)

command("next_agent", "Next agent", function(cx: WindowCx)
	nav.step_agent(cx, 1)
end)

command("previous_agent", "Previous agent", function(cx: WindowCx)
	nav.step_agent(cx, -1)
end)

for n = 1, 9 do
	command("session_" .. n, "Go to session " .. n, function(cx: WindowCx)
		nav.session_at(cx, n)
	end)
	command("agent_" .. n, "Go to agent " .. n, function(cx: WindowCx)
		nav.agent_at(cx, n)
	end)
end

command("next_attention", "Go to the next agent that needs you", nav.next_attention)

command("back", "Go back", nav.back)

command("toggle_pin", "Pin or unpin the focused agent", nav.toggle_pin)

command("fold_folder", "Fold or unfold the current folder", nav.fold_current)

tern.command({
	id = "resume",
	title = "Resume a recently closed conversation",
	run = function(cx: WindowCx)
		local entries = store.recent()
		if #entries == 0 then
			cx:toast("info", "No recently closed conversations")
			return
		end
		local items: { PickItem } = {}
		for index, entry in entries do
			table.insert(items, {
				label = entry.title,
				detail = entry.cwd .. " on " .. entry.label,
				index = index,
			})
		end
		cx:pick({ items = items }):next(function(result: PickItem?, _err: string?, picked: WindowCx?)
			if result == nil or picked == nil then
				return
			end
			nav.resume(picked, result.index)
			rail.sync(picked)
		end)
	end,
})

command("new_session", "New session on a host", new_session)

command("new_folder", "New folder for this session", function(cx: WindowCx)
	folders.new_folder(cx, cx.sessions:current().id)
end)

command("move_session", "Move this session to a folder", function(cx: WindowCx)
	folders.move(cx, cx.sessions:current().id)
end)

command("rename_folder", "Rename a folder", function(cx: WindowCx)
	folders.rename(cx, nil)
end)

command("delete_folder", "Delete a folder", function(cx: WindowCx)
	folders.delete(cx, nil)
end)

command("fork", "Fork the focused conversation", function(cx: WindowCx)
	nav.fork(cx, cx.session:focused())
end)

switcher.setup({
	open = function(cx: WindowCx, id: string)
		nav.open_row(cx, id)
		rail.sync(cx)
	end,
	hints = function(cx: WindowCx, on: boolean)
		state.hints = on
		if on then
			state.keys = snapshot.keys(cx)
		end
		rail.sync(cx)
	end,
})

tern.chrome.tab_title(function(tab: TabInfo): string?
	local mark = state.tab_marks[tab.id]
	if mark == nil then
		return nil
	end
	return mark .. " " .. (tab.name or tab.title)
end)

tern.chrome.status(function(_pane: StatusPaneInfo): { StatusSegment }?
	local segments: { StatusSegment } = {}
	local folder = state.folder
	if folder ~= nil then
		table.insert(segments, { icon = "folder", text = folder, command = "plugin.workspace.overview" })
	end
	local current = state.rail
	if current ~= nil and current.waiting > 0 then
		table.insert(segments, {
			text = count_text(current.waiting, "needs you", "need you"),
			tone = "warn",
			command = "plugin.workspace.next_attention",
		})
	end
	if current ~= nil and current.working > 0 then
		table.insert(segments, {
			text = count_text(current.working, "working", "working"),
			tone = "ok",
			command = "plugin.workspace.overview",
		})
	end
	if current ~= nil and current.notes > 0 then
		table.insert(segments, {
			text = count_text(current.notes, "comment", "comments"),
			command = "plugin.workspace.comments",
		})
	end
	if #segments == 0 then
		return nil
	end
	return segments
end)

local function poll(cx: WindowCx?)
	if cx == nil then
		return
	end
	tern.timer(POLL_MS, poll)
	rail.sync(cx)
end

tern.timer(0, function(cx: WindowCx?)
	if cx == nil then
		return
	end
	state.keys = snapshot.keys(cx)
	poll(cx)
end)
