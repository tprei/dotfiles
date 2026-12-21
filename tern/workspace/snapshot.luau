--!strict
local model = require("./model")
local omp = require("./omp")
local prs = require("./prs")
local store = require("./store")

export type Seen = { key: string, title: string, cwd: string, host: string, label: string }
export type Snapshot = {
	sessions: { model.InputSession },
	agents: { model.InputAgent },
	seen: { [number]: Seen },
	tab_panes: { [number]: number },
	focused: number?,
}

type Link = "ok" | "connecting" | "stalled" | "down"
type Titled = { raw: string, title: string? }

local snapshot = {}

local readings: { [number]: omp.Reading } = {}
local stale: { [number]: boolean } = {}
local titles: { [number]: Titled } = {}
local cursor = 0

local function basename(path: string): string
	return string.match(path, "([^/]+)/*$") or path
end

local function short_host_name(host: ManagedHost): string
	return string.match(host.name, "^([%w%-]+)%.%a") or host.name
end

local function host_names(hosts: { ManagedHost }): { [number]: string }
	local names: { [number]: string } = {}
	local first_named: { [string]: ManagedHost } = {}
	for _, host in hosts do
		local name = short_host_name(host)
		local first = first_named[name]
		if first == nil then
			first_named[name] = host
		else
			names[first.id] = first.name
			name = host.name
		end
		names[host.id] = name
	end
	return names
end

local function link_of(host: ManagedHost): Link
	if host.state == "connected" then
		return "ok"
	elseif host.state == "stalled" then
		return "stalled"
	elseif host.state == "failed" then
		return "down"
	end
	return "connecting"
end

local function one_line(text: string, limit: number): string?
	local start = string.find(text, "%S")
	if start == nil then
		return nil
	end
	local cut = utf8.offset(text, limit + 1, start)
	local excerpt = string.sub(text, start, if cut == nil then #text else cut - 1)
	local line = string.match(excerpt, "^[^\r\n]+") or ""
	local normalized = string.gsub(line, "[%s%c]+", " ")
	normalized = string.gsub(normalized, " +$", "")
	if normalized == "" then
		return nil
	end
	if cut ~= nil and cut <= #text and #line == #excerpt then
		return normalized .. "…"
	end
	return normalized
end

local function agent_model(agent: AgentBlock): string?
	local raw = agent.model
	if type(raw) ~= "string" then
		return nil
	end
	local name = basename(raw)
	local last = utf8.offset(name, -1)
	if last then
		local glyph = utf8.codepoint(name, last)
		if glyph >= 0xe000 and glyph <= 0xf8ff then
			name = string.sub(name, 1, last - 1)
		end
	end
	return one_line(name, 30)
end

local function clean_title(title: string): string
	local cleaned = string.gsub(title, "^[\128-\255]+ ", "")
	cleaned = string.gsub(cleaned, "%s+", " ")
	return string.match(cleaned, "^%s*(.-)%s*$") or ""
end

local function derived_title(cx: WindowCx, agent: AgentBlock): string?
	local recent = cx.agents:transcript(agent.pane, { last = 4 })
	for i = #recent, 1, -1 do
		local message = recent[i]
		if message.role == "user" then
			local preview = one_line(message.text, 60)
			if preview ~= nil then
				return preview
			end
		end
	end
	return nil
end

local function agent_title(cx: WindowCx, agent: AgentBlock, pane: PaneInfo?, tab_name: string?, reachable: boolean): string?
	if tab_name ~= nil and tab_name ~= "" then
		return tab_name
	end
	if pane ~= nil then
		local cleaned = clean_title(pane.title)
		if cleaned ~= ""
			and cleaned ~= pane.program
			and cleaned ~= agent.command
			and string.match(cleaned, "^[~/]") == nil
		then
			return cleaned
		end
	end
	local raw = if pane ~= nil then pane.title else ""
	local cached = titles[agent.pane]
	if reachable and (cached == nil or cached.raw ~= raw or stale[agent.pane]) then
		cached = { raw = raw, title = derived_title(cx, agent) }
		titles[agent.pane] = cached
	end
	return if cached then cached.title else nil
end

local function refresh(cx: WindowCx, agent: AgentBlock)
	local nodes: { TspNode } = {}
	for _, root in omp.roots do
		local tree = cx.session:surface(agent.pane, { root = root })
		if type(tree) == "table" and tree.main then
			table.insert(nodes, tree.main)
		end
	end
	if agent.state == "waiting_input" then
		local top = cx.session:surface(agent.pane, { root = "main", depth = 1, nodes = 5000 })
		if type(top) == "table" and top.main then
			for _, id in omp.ask_ids(top.main) do
				local card = cx.session:surface(agent.pane, { root = id, nodes = 400 })
				if type(card) == "table" and card.main then
					table.insert(nodes, card.main)
				end
			end
		end
	end
	readings[agent.pane] = omp.read(nodes)
	stale[agent.pane] = nil
end

local function prune<T>(entries: { [number]: T }, by_pane: { [number]: AgentBlock })
	for pane in entries do
		if by_pane[pane] == nil then
			entries[pane] = nil
		end
	end
end

local function refresh_readings(
	cx: WindowCx,
	list: { AgentBlock },
	by_pane: { [number]: AgentBlock },
	reachable: { [number]: boolean }
)
	local budget = 2
	local refreshed: { [number]: boolean } = {}
	local stale_panes: { number } = {}
	for pane in stale do
		table.insert(stale_panes, pane)
	end
	table.sort(stale_panes)
	for _, pane in stale_panes do
		local agent = by_pane[pane]
		if agent.state == "exited" then
			stale[pane] = nil
		elseif budget > 0 and reachable[pane] then
			refresh(cx, agent)
			refreshed[pane] = true
			budget -= 1
		end
	end
	local start = cursor
	for step = 1, #list do
		if budget == 0 then
			break
		end
		local index = ((start + step - 1) % #list) + 1
		local agent = list[index]
		if agent.state ~= "exited" and refreshed[agent.pane] == nil and reachable[agent.pane] then
			refresh(cx, agent)
			refreshed[agent.pane] = true
			cursor = index
			budget -= 1
		end
	end
end

function snapshot.gather(cx: WindowCx): Snapshot
	local hosts = cx.hosts:list()
	local labels = host_names(hosts)
	local hosts_by_id: { [number]: ManagedHost } = {}
	local host_keys: { [number]: string } = {}
	for _, host in hosts do
		hosts_by_id[host.id] = host
		host_keys[host.id] = store.host_key(host)
	end

	local focused = cx.session:focused()
	local focused_tab = if focused == nil then nil else cx.session:tab_of(focused)

	local session_list = cx.sessions:list()
	local session_hosts: { [number]: ManagedHost } = {}
	for _, session in session_list do
		local host = hosts_by_id[session.host]
		if host ~= nil then
			session_hosts[session.id] = host
		end
	end
	local wanted: { prs.Want } = {}

	local tabs = cx.session:tabs()
	table.sort(tabs, function(a, b)
		return a.position < b.position
	end)
	local tab_panes: { [number]: number } = {}
	local tabs_by_id: { [number]: TabInfo } = {}
	local input_tabs: { [number]: { model.InputTab } } = {}
	for _, tab in tabs do
		tab_panes[tab.id] = tab.pane
		tabs_by_id[tab.id] = tab
		local group = input_tabs[tab.session]
		if group == nil then
			group = {}
			input_tabs[tab.session] = group
		end
		local cwd = tab.cwd or ""
		local host = session_hosts[tab.session]
		local stack: prs.Stack? = nil
		if host ~= nil and host.state == "connected" then
			local host_key = host_keys[host.id]
			table.insert(wanted, { host = host_key, cwd = cwd })
			stack = prs.stack(host_key, cwd)
		end
		table.insert(group, {
			id = tab.id,
			title = tab.name or tab.title,
			busy = tab.busy,
			current = tab.id == focused_tab,
			stack = stack,
		})
	end

	local sessions: { model.InputSession } = {}
	for _, session in session_list do
		local host = session_hosts[session.id]
		if host ~= nil then
			table.insert(sessions, {
				id = session.id,
				name = session.name,
				host = labels[host.id],
				link = link_of(host),
				current = session.current,
				locked = session.locked,
				tabs = input_tabs[session.id] or {},
			})
		end
	end

	local list = cx.agents:list()
	local by_pane: { [number]: AgentBlock } = {}
	for _, agent in list do
		by_pane[agent.pane] = agent
	end
	prune(readings, by_pane)
	prune(stale, by_pane)
	prune(titles, by_pane)

	local tab_agents: { [number]: number } = {}
	for _, agent in list do
		local tab_id = cx.session:tab_of(agent.pane)
		if tab_id ~= nil then
			tab_agents[tab_id] = (tab_agents[tab_id] or 0) + 1
		end
	end

	local agents: { model.InputAgent } = {}
	local seen: { [number]: Seen } = {}
	local reachable: { [number]: boolean } = {}
	for _, agent in list do
		local tab_id = cx.session:tab_of(agent.pane)
		local tab = if tab_id == nil then nil else tabs_by_id[tab_id]
		local host = if tab == nil then nil else session_hosts[tab.session]
		if tab ~= nil and host ~= nil then
			local host_key = host_keys[host.id]
			local key = store.pane_key(host_key, agent.pane)
			local place = if agent.cwd == "" then nil else basename(agent.cwd)
			local tab_name = if tab_agents[tab.id] == 1 then tab.name else nil
			local connected = host.state == "connected"
			reachable[agent.pane] = connected
			local stack: prs.Stack? = nil
			if connected then
				table.insert(wanted, { host = host_key, cwd = agent.cwd })
				stack = prs.stack(host_key, agent.cwd)
			end
			local title = agent_title(cx, agent, cx.session:pane(agent.pane), tab_name, connected) or place or "agent"
			table.insert(agents, {
				pane = agent.pane,
				key = key,
				tab = tab.id,
				title = title,
				place = place,
				model = agent_model(agent),
				state = agent.state,
				focused = agent.pane == focused,
				preview = if type(agent.last_message) == "string" then one_line(agent.last_message, 160) else nil,
				stack = stack,
			})
			seen[agent.pane] = {
				key = key,
				title = title,
				cwd = agent.cwd,
				host = host_key,
				label = labels[host.id],
			}
		end
	end

	refresh_readings(cx, list, by_pane, reachable)
	for _, input in agents do
		input.reading = readings[input.pane]
	end
	prs.want(cx, wanted)

	return {
		sessions = sessions,
		agents = agents,
		seen = seen,
		tab_panes = tab_panes,
		focused = focused,
	}
end

function snapshot.keys(cx: WindowCx): { [string]: string }
	local map = cx.actions:keys()
	local chords: { string } = {}
	for chord in map do
		table.insert(chords, chord)
	end
	table.sort(chords)
	local result: { [string]: string } = {}
	for _, chord in chords do
		for _, id in map[chord] do
			local name = string.match(id, "^plugin%.workspace%.(.*)$")
			if name ~= nil and result[name] == nil then
				result[name] = chord
			end
		end
	end
	return result
end

function snapshot.mark_stale(pane: number)
	stale[pane] = true
end

function snapshot.forget(pane: number)
	readings[pane] = nil
	stale[pane] = nil
	titles[pane] = nil
end

return snapshot
