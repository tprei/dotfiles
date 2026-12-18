--!strict
local rail = require("./rail")
local store = require("./store")

local nav = {}

local function step_in<T>(list: { T }, current: T?, delta: number): T
	local found = if current ~= nil then table.find(list, current) else nil
	local position = found or (if delta > 0 then 0 else 1)
	return list[(position - 1 + delta) % #list + 1]
end

local function toggle_name(name: string)
	local data = store.folders()
	if data.collapsed[name] == true then
		data.collapsed[name] = nil
	else
		data.collapsed[name] = true
	end
	store.save_folders(data)
end

function nav.resume(cx: WindowCx, index: number)
	local entry = store.recent()[index]
	if entry == nil then
		return
	end
	for _, host in cx.hosts:list() do
		if host.state == "connected" and store.host_key(host) == entry.host then
			cx.hosts:terminal(host.id, { cwd = entry.cwd, command = "omp --resume" })
			store.remove_recent(index)
			return
		end
	end
	cx:toast("error", "That host is not connected", entry.label)
end

function nav.folder_of(group_id: string): string?
	local sidebar = rail.state.rail
	if sidebar == nil then
		return nil
	end
	for _, group in sidebar.groups do
		if group.id == group_id then
			return group.name
		end
	end
	return nil
end

function nav.open_folder(cx: WindowCx, name: string)
	if cx.sessions:current().name == name then
		return
	end
	for _, session in cx.sessions:list() do
		if session.name == name then
			cx.sessions:switch(session.id)
			return
		end
	end
end

function nav.open_item(cx: WindowCx, id: string)
	local n = tonumber(string.sub(id, 2))
	if n == nil then
		return
	end
	if string.sub(id, 1, 1) == "a" then
		cx.layout:focus(n)
		return
	end
	local last = rail.state.last
	local pane = if last then last.tab_panes[n] else nil
	if pane ~= nil then
		cx.layout:focus(pane)
	end
end

function nav.open_row(cx: WindowCx, id: string)
	local kind = string.sub(id, 1, 1)
	if kind == "g" then
		local name = nav.folder_of(id)
		if name ~= nil then
			nav.open_folder(cx, name)
		end
	elseif kind == "r" then
		local index = tonumber(string.sub(id, 2))
		if index ~= nil then
			nav.resume(cx, index)
		end
	elseif kind == "a" or kind == "t" then
		nav.open_item(cx, id)
	end
end

function nav.folder_at(cx: WindowCx, n: number)
	local sidebar = rail.state.rail
	local group = if sidebar then sidebar.groups[n] else nil
	if group == nil then
		cx:toast("info", "No folder " .. n)
		return
	end
	nav.open_folder(cx, group.name)
end

function nav.terminal_at(cx: WindowCx, n: number)
	local id = rail.state.order.terminals[n]
	if id == nil then
		cx:toast("info", "No terminal " .. n)
		return
	end
	nav.open_item(cx, id)
end

function nav.current_item(cx: WindowCx): string?
	local focused = cx.session:focused()
	if focused == nil then
		return nil
	end
	local last = rail.state.last
	if last ~= nil and last.seen[focused] ~= nil then
		return "a" .. focused
	end
	local tab = cx.session:tab_of(focused)
	if tab == nil then
		return nil
	end
	if last ~= nil then
		local first: number? = nil
		for _, agent in last.agents do
			if agent.tab == tab and (first == nil or agent.pane < first) then
				first = agent.pane
			end
		end
		if first ~= nil then
			return "a" .. first
		end
	end
	return "t" .. tab
end

function nav.step_folder(cx: WindowCx, delta: number)
	local names: { string } = {}
	local sidebar = rail.state.rail
	if sidebar ~= nil then
		for _, group in sidebar.groups do
			table.insert(names, group.name)
		end
	end
	if #names < 2 then
		return
	end
	nav.open_folder(cx, step_in(names, rail.state.folder, delta))
end

function nav.step_terminal(cx: WindowCx, delta: number)
	local list = rail.state.order.terminals
	if #list == 0 then
		cx:toast("info", "No terminals")
		return
	end
	nav.open_item(cx, step_in(list, nav.current_item(cx), delta))
end

function nav.next_attention(cx: WindowCx)
	local state = rail.state
	local list = state.order.attention
	if #list == 0 then
		cx:toast("info", "No agent is waiting")
		return
	end
	local focused = cx.session:focused()
	local i = if focused then table.find(list, focused) else nil
	if i ~= nil then
		cx.layout:focus(list[i % #list + 1])
		return
	end
	if focused ~= nil then
		local last = state.last
		local seen = if last then last.seen[focused] else nil
		state.back = { pane = focused, title = if seen then seen.title else "previous pane" }
	end
	cx.layout:focus(list[1])
end

function nav.back(cx: WindowCx)
	local state = rail.state
	local back = state.back
	if back == nil then
		cx:toast("info", "Nothing to return to")
		return
	end
	if cx.session:pane(back.pane) ~= nil then
		cx.layout:focus(back.pane)
	end
	state.back = nil
end

function nav.fork(cx: WindowCx, pane: number?)
	local info = if pane == nil then nil else cx.session:pane(pane)
	if info == nil then
		cx:toast("error", "No focused pane to fork")
		return
	end
	if info.kind ~= "agent" or info.exited ~= nil then
		cx:toast("info", "Focus an OMP conversation to fork it")
		return
	end
	if #cx.agents:transcript(info.pane, { last = 1 }) == 0 then
		cx:toast("info", "No conversation to fork yet", "Send a message in OMP first")
		return
	end
	if info.floating == true then
		cx:toast("error", "Fork needs a docked pane", "Dock it first")
		return
	end
	local new = cx.layout:split(info.pane, "right", { command = 'exec "$SHELL" -lic tern-omp-fork' })
	if new == nil then
		cx:toast("error", "Fork split failed")
		return
	end
	local last = rail.state.last
	local seen = if last then last.seen[info.pane] else nil
	if seen ~= nil then
		store.set_lineage(store.pane_key(seen.host, new), seen.title)
	end
end

function nav.toggle_pin(cx: WindowCx)
	local focused = cx.session:focused()
	local last = rail.state.last
	local seen = if focused and last then last.seen[focused] else nil
	if seen == nil then
		cx:toast("info", "Focus an agent to pin it")
		return
	end
	store.set_pin(seen.key, store.pins()[seen.key] ~= true)
end

function nav.toggle_fold(group_id: string)
	local name = nav.folder_of(group_id)
	if name ~= nil then
		toggle_name(name)
	end
end

function nav.fold_current(cx: WindowCx)
	local name = rail.state.folder
	if name == nil then
		cx:toast("info", "No current folder")
		return
	end
	toggle_name(name)
end

return nav
