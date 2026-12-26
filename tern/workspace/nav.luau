--!strict
local model = require("./model")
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

local function switch_to(cx: WindowCx, name: string)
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

local function drawn_in(row: string): string?
	local sidebar = rail.state.rail
	if sidebar == nil then
		return nil
	end
	for _, group in sidebar.groups do
		for _, item in group.items do
			if item.id == row then
				return group.name
			end
		end
	end
	return nil
end

function nav.open_folder(cx: WindowCx, name: string)
	switch_to(cx, name)
	local row = nav.current_item(cx)
	local shown = if row then drawn_in(row) else nil
	local sidebar = rail.state.rail
	if sidebar == nil or shown == nil or shown == name then
		return
	end
	for _, group in sidebar.groups do
		if group.name == name then
			for _, item in group.items do
				if item.home == nil then
					nav.open_item(cx, item.id)
					return
				end
			end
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

local function quoted(word: string): string
	return "'" .. string.gsub(word, "'", "'\\''") .. "'"
end

local function fork_command(session_file: string, cwd: string): string
	local file = quoted(session_file)
	local enter = if cwd == "" then "" else `cd {quoted(cwd)} && `
	local missing = `printf 'tern-omp-fork: omp session file does not exist: %s\\n' {file} >&2`
	local script = `test -f {file} || \{ {missing}; exit 1; }; {enter}exec omp --fork {file}`
	return `exec "$SHELL" -lic {quoted(script)}`
end

local function agent_of(cx: WindowCx, pane: number): AgentBlock?
	for _, agent in cx.agents:list() do
		if agent.pane == pane then
			return agent
		end
	end
	return nil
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
	local last = rail.state.last
	local seen = if last then last.seen[info.pane] else nil
	local wsl = tern.runtime.os == "windows" and seen ~= nil and seen.host == "local"
	local command = "tern-omp-fork " .. info.pane
	if not wsl then
		local agent = agent_of(cx, info.pane)
		local session_file = if agent then agent.omp_session_file else nil
		if agent == nil or session_file == nil then
			cx:toast("info", "No session file to fork", "Tern has not reported this chat's file")
			return
		end
		command = fork_command(session_file, agent.cwd)
	end
	local new = cx.layout:new_tab({ command = command })
	if new == nil then
		cx:toast("error", "Fork could not open a tab")
		return
	end
	if seen ~= nil then
		store.set_lineage(store.pane_key(seen.host, new), seen.title)
	end
end

function nav.break_pane(cx: WindowCx)
	local focused = cx.session:focused()
	local tab = if focused then cx.session:tab_of(focused) else nil
	local layout = if tab then cx.session:layout(tab) else nil
	if focused == nil or layout == nil then
		cx:toast("info", "No pane to move")
		return
	end
	if layout.root.pane == focused then
		cx:toast("info", "This pane already has its own tab")
		return
	end
	local moved, reason = cx.layout:move_to_new_tab(focused, nil, { focus = true })
	if moved == nil then
		cx:toast("error", "Couldn't move this pane to its own tab", reason)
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

type Peer = { key: string, title: string, place: string? }

local function peers_of(pane: number?): (string?, { Peer })
	local last = rail.state.last
	local list: { Peer } = {}
	if last == nil or pane == nil then
		return nil, list
	end
	local own_tab: number? = nil
	local own_key: string? = nil
	for _, agent in last.agents do
		if agent.pane == pane then
			own_tab = agent.tab
			own_key = agent.key
		end
	end
	if own_tab == nil then
		return nil, list
	end
	local tabs: { [number]: boolean } = {}
	for _, session in last.sessions do
		local holds = false
		for _, tab in session.tabs do
			holds = holds or tab.id == own_tab
		end
		if holds then
			for _, tab in session.tabs do
				tabs[tab.id] = true
			end
		end
	end
	for _, agent in last.agents do
		if agent.pane ~= pane and tabs[agent.tab] then
			table.insert(list, { key = agent.key, title = agent.title })
		end
	end
	return own_key, list
end

local function relatives_of(pane: number?): (string?, { Peer })
	local key, peers = peers_of(pane)
	local last = rail.state.last
	if key == nil or last == nil or not store.nested() then
		return key, peers
	end
	local held: { [string]: boolean } = { [key] = true }
	for _, peer in peers do
		held[peer.key] = true
	end
	local places: { [number]: string } = {}
	for _, session in last.sessions do
		for _, tab in session.tabs do
			places[tab.id] = model.where_of(session.name, session.host)
		end
	end
	for _, agent in last.agents do
		if not held[agent.key] then
			table.insert(peers, { key = agent.key, title = agent.title, place = places[agent.tab] })
		end
	end
	return key, peers
end

local function descends(threads: { [string]: string }, key: string, ancestor: string): boolean
	local at: string? = threads[key]
	local steps = 0
	while at ~= nil and steps < 64 do
		if at == ancestor then
			return true
		end
		at = threads[at]
		steps += 1
	end
	return false
end

function nav.set_parent(cx: WindowCx, pane: number?)
	local key, peers = relatives_of(pane)
	if key == nil then
		cx:toast("info", "Focus an agent to set its parent")
		return
	end
	local threads = store.threads()
	local items: { PickItem } = {}
	if threads[key] ~= nil then
		table.insert(items, { label = "No parent", parent = "" })
	end
	for _, peer in peers do
		if not descends(threads, peer.key, key) then
			table.insert(items, {
				label = peer.title,
				detail = peer.place,
				parent = peer.key,
				current = threads[key] == peer.key,
			})
		end
	end
	if #items == 0 then
		if #peers == 0 then
			cx:toast("info", if store.nested() then "No other agent is open" else "No other agent in this folder")
		else
			cx:toast("info", "Every other agent here is already under this one")
		end
		return
	end
	cx:pick({ items = items, placeholder = "Parent agent", action = "set parent" })
		:next(function(result: PickItem?, _err: string?, picked: WindowCx?)
			if result == nil or picked == nil then
				return
			end
			local fresh = store.threads()
			fresh[key] = if result.parent == "" then nil else result.parent
			store.save_threads(fresh)
			rail.sync(picked)
		end)
end

function nav.adopt_peers(cx: WindowCx, pane: number?)
	local key, peers = peers_of(pane)
	if key == nil then
		cx:toast("info", "Focus an agent to make it a parent")
		return
	end
	local threads = store.threads()
	local _, relatives = relatives_of(pane)
	local here: { [string]: boolean } = { [key] = true }
	for _, relative in relatives do
		here[relative.key] = true
	end
	local adopted = 0
	for _, peer in peers do
		local parent = threads[peer.key]
		if (parent == nil or not here[parent]) and not descends(threads, key, peer.key) then
			threads[peer.key] = key
			adopted += 1
		end
	end
	if adopted == 0 then
		cx:toast("info", "No agent to adopt", "Every other agent in this folder already has a parent")
		return
	end
	store.save_threads(threads)
end

function nav.leave_thread(pane: number)
	local key = peers_of(pane)
	if key == nil then
		return
	end
	local threads = store.threads()
	if threads[key] ~= nil then
		threads[key] = nil
		store.save_threads(threads)
	end
end

function nav.fold_thread(cx: WindowCx, pane: number?)
	local key, peers = relatives_of(pane)
	if key == nil then
		cx:toast("info", "Focus an agent to fold its thread")
		return
	end
	local threads = store.threads()
	local parent = threads[key]
	local target: string? = nil
	for _, peer in peers do
		if threads[peer.key] == key then
			target = key
		end
	end
	if target == nil and parent ~= nil then
		for _, peer in peers do
			if peer.key == parent then
				target = parent
			end
		end
	end
	if target == nil then
		cx:toast("info", "This agent is not in a thread")
		return
	end
	store.set_folded(target, store.folded()[target] ~= true)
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
