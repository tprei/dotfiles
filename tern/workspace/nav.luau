--!strict
local rail = require("./rail")
local store = require("./store")

local nav = {}

local function step_in(list: { number }, current: number?, delta: number): number
	local found = if current then table.find(list, current) else nil
	local position = found or (if delta > 0 then 0 else 1)
	return list[(position - 1 + delta) % #list + 1]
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

function nav.open_row(cx: WindowCx, id: string)
	local n = tonumber(string.sub(id, 2))
	if n == nil then
		return
	end
	local kind = string.sub(id, 1, 1)
	if kind == "s" then
		cx.sessions:switch(n)
	elseif kind == "a" then
		cx.layout:focus(n)
	elseif kind == "t" then
		local last = rail.state.last
		local pane = if last then last.tab_panes[n] else nil
		if pane ~= nil then
			cx.layout:focus(pane)
		end
	elseif kind == "r" then
		nav.resume(cx, n)
	end
end

function nav.step_session(cx: WindowCx, delta: number)
	local list = rail.state.order.sessions
	if #list < 2 then
		return
	end
	cx.sessions:switch(step_in(list, cx.sessions:current().id, delta))
end

function nav.step_agent(cx: WindowCx, delta: number)
	local list = rail.state.order.agents
	if #list == 0 then
		cx:toast("info", "No agents")
		return
	end
	cx.layout:focus(step_in(list, cx.session:focused(), delta))
end

function nav.session_at(cx: WindowCx, n: number)
	local id = rail.state.order.sessions[n]
	if id == nil then
		cx:toast("info", "No session " .. n)
		return
	end
	cx.sessions:switch(id)
end

function nav.agent_at(cx: WindowCx, n: number)
	local pane = rail.state.order.agents[n]
	if pane == nil then
		cx:toast("info", "No agent " .. n)
		return
	end
	cx.layout:focus(pane)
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

function nav.folder_of(group_id: string): (boolean, string?)
	local sidebar = rail.state.rail
	if sidebar == nil then
		return false, nil
	end
	for _, group in sidebar.groups do
		if group.id == group_id then
			return true, if group.folder then group.name else nil
		end
	end
	return false, nil
end

function nav.toggle_fold(group_id: string): boolean
	local found, name = nav.folder_of(group_id)
	if not found then
		return false
	end
	local folders = store.folders()
	local key = name or ""
	if folders.collapsed[key] == true then
		folders.collapsed[key] = nil
	else
		folders.collapsed[key] = true
	end
	store.save_folders(folders)
	return true
end

function nav.fold_current(cx: WindowCx)
	local sidebar = rail.state.rail
	if sidebar ~= nil then
		for _, group in sidebar.groups do
			if group.folder then
				for _, session in group.sessions do
					if session.current then
						nav.toggle_fold(group.id)
						return
					end
				end
			end
		end
	end
	cx:toast("info", "This session is not in a folder")
end

return nav
