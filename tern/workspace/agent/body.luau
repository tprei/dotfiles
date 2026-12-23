--!strict
local model = require("../model")
local prs = require("../prs")
local rail = require("../rail")
local store = require("../store")
local gist = require("./gist")
local limits = require("./limits")
local report = require("./report")
local types = require("./types")

export type Usage = { context: number?, cost: number?, detail: types.Detail? }

type Seat = { folder: string, host: ManagedHost?, label: string? }

local RANK: { [types.State]: number } = { waiting = 1, working = 2, idle = 3, exited = 4 }
local AGENT_STATES: { [string]: types.State } = {
	working = "working",
	waiting_input = "waiting",
	idle = "idle",
	exited = "exited",
}
local CLOCK_DRIFT_MS = 2000

local body = {}

local changed_at: { [number]: number } = {}
local clock_offset: number? = nil

local function epoch(at: number): number
	local current = os.time() * 1000 - tern.now()
	local offset = clock_offset
	if offset == nil or math.abs(current - offset) > CLOCK_DRIFT_MS then
		offset = current
		clock_offset = current
	end
	return math.floor(at + offset :: number)
end

local function agent_at(cx: WindowCx, pane: number): AgentBlock?
	for _, agent in cx.agents:list() do
		if agent.pane == pane then
			return agent
		end
	end
	return nil
end

local function seated(cx: WindowCx): (pane: number) -> Seat
	local tab_sessions: { [number]: number } = {}
	for _, tab in cx.session:tabs() do
		tab_sessions[tab.id] = tab.session
	end
	local hosts: { [number]: ManagedHost } = {}
	for _, host in cx.hosts:list() do
		hosts[host.id] = host
	end
	local sessions: { [number]: ManagedSession } = {}
	for _, session in cx.sessions:list() do
		sessions[session.id] = session
	end
	local labels: { [number]: string } = {}
	local last = rail.state.last
	if last then
		for _, session in last.sessions do
			labels[session.id] = session.host
		end
	end
	return function(pane: number): Seat
		local tab = cx.session:tab_of(pane)
		local session_id = if tab then tab_sessions[tab] else nil
		local session = if session_id then sessions[session_id] else nil
		if session == nil then
			return { folder = "" }
		end
		local host = hosts[session.host]
		local remote = host ~= nil and host.kind == "remote"
		return {
			folder = session.name,
			host = host,
			label = if remote then labels[session.id] or host.name else nil,
		}
	end
end

local function inputs(): { [number]: model.InputAgent }
	local by_pane: { [number]: model.InputAgent } = {}
	local last = rail.state.last
	if last then
		for _, agent in last.agents do
			by_pane[agent.pane] = agent
		end
	end
	return by_pane
end

local function usage_of(pane: number, input: model.InputAgent?): Usage
	local reading = if input then input.reading else nil
	local entry = report.get(pane)
	local detail = if entry then entry.detail else nil
	return {
		context = if reading then reading.context else nil,
		cost = if detail then detail.cost.total elseif reading then reading.cost else nil,
		detail = detail,
	}
end

local function pull_request(stack: prs.Stack?): (types.Pr?, string?)
	if stack then
		for _, pr in stack.prs do
			if pr.current then
				local found: types.Pr = {
					number = pr.number,
					state = pr.state,
					ci = if pr.ci == "none" then nil else pr.ci,
				}
				return found, pr.branch
			end
		end
	end
	return nil, nil
end

local SUB_STATES: { [string]: types.State } = {
	working = "working",
	waiting = "waiting",
	done = "idle",
	failed = "exited",
}

local function with_live_subs(detail: types.Detail?, input: model.InputAgent?): types.Detail?
	local reading = if input then input.reading else nil
	if detail == nil or reading == nil or #reading.subs == 0 then
		return detail
	end
	local live: { [string]: model.Sub } = {}
	for _, sub in reading.subs do
		live[sub.name] = sub
	end
	local subs: { types.Sub } = {}
	for _, sub in detail.subs do
		local now = live[sub.name]
		if now then
			live[sub.name] = nil
			local merged = table.clone(sub)
			merged.state = SUB_STATES[now.state]
			merged.doing = now.doing
			table.insert(subs, merged)
		else
			table.insert(subs, sub)
		end
	end
	for _, sub in reading.subs do
		if live[sub.name] then
			table.insert(subs, { name = sub.name, state = SUB_STATES[sub.state], doing = sub.doing })
		end
	end
	local merged = table.clone(detail)
	merged.subs = subs
	return merged
end

local function since_of(pane: number, state: types.State): number?
	local at = if state == "waiting" then rail.state.waits[pane] else changed_at[pane]
	return if at then epoch(at) else nil
end

local function gist_key(agent: AgentBlock, seat: Seat): string?
	local host = seat.host
	return if host then gist.key(agent.omp_session_file, store.host_key(host), agent.pane) else nil
end

local function chat_of(cx: WindowCx, info: PaneInfo, agent: AgentBlock, seat: Seat, input: model.InputAgent?): types.Chat
	local usage = usage_of(info.pane, input)
	local reading = if input then input.reading else nil
	local entry = report.get(info.pane)
	local state: types.State = AGENT_STATES[agent.state]
	local pr = pull_request(if input then input.stack else nil)
	local key = gist_key(agent, seat)
	return {
		pane = info.pane,
		title = if input then input.title else info.title,
		cwd = if agent.cwd ~= "" then agent.cwd else info.cwd or "",
		host = seat.label,
		model = if input then input.model else agent.model,
		state = state,
		since_ms = since_of(info.pane, state),
		branch = if reading then reading.branch else nil,
		changes = if reading then reading.changes else nil,
		pr = pr,
		comments = rail.comments(info.pane),
		context = usage.context,
		cost = usage.cost,
		detail = with_live_subs(usage.detail, input),
		loading = entry ~= nil and entry.loading,
		problem = if entry then entry.problem else nil,
		gist = if key then gist.reader()(key) else nil,
		gist_loading = key ~= nil and gist.loading(key),
	}
end

local function task_of(detail: types.Detail?): string?
	if detail then
		for _, phase in detail.todos do
			for _, task in phase.tasks do
				if task.status == "in_progress" then
					return task.text
				end
			end
		end
	end
	return nil
end

local function shell_of(cx: WindowCx, info: PaneInfo, seat: Seat): types.Shell
	local tab = cx.session:tab_of(info.pane)
	local title = info.title
	for _, held in cx.session:tabs() do
		if held.id == tab and held.name ~= nil and held.name ~= "" then
			title = held.name
		end
	end
	local cwd = info.cwd or ""
	local host = seat.host
	local pr, branch = pull_request(if host then prs.stack(store.host_key(host), cwd) else nil)
	return {
		pane = info.pane,
		title = title,
		cwd = cwd,
		host = seat.label,
		program = info.program,
		running = info.running,
		last = info.last,
		branch = branch,
		pr = pr,
		comments = rail.comments(info.pane),
	}
end

local function rows_of(cx: WindowCx, seat: (pane: number) -> Seat, by_pane: { [number]: model.InputAgent }): { types.Row }
	local rows: { types.Row } = {}
	for _, agent in cx.agents:list() do
		local input = by_pane[agent.pane]
		if input == nil then
			continue
		end
		local usage = usage_of(agent.pane, input)
		local state: types.State = AGENT_STATES[agent.state]
		local place = seat(agent.pane)
		table.insert(rows, {
			pane = agent.pane,
			title = input.title,
			folder = place.folder,
			host = place.label,
			state = state,
			context = usage.context,
			cost = usage.cost,
			since_ms = since_of(agent.pane, state),
		})
	end
	table.sort(rows, function(a: types.Row, b: types.Row): boolean
		if RANK[a.state] ~= RANK[b.state] then
			return RANK[a.state] < RANK[b.state]
		end
		local cost_a, cost_b = a.cost or -1, b.cost or -1
		if cost_a ~= cost_b then
			return cost_a > cost_b
		end
		return a.pane < b.pane
	end)
	return rows
end

function body.want(cx: WindowCx, pane: number): report.Want?
	local agent = agent_at(cx, pane)
	if agent == nil then
		return nil
	end
	local host = seated(cx)(pane).host
	if host == nil then
		return nil
	end
	return { pane = pane, host = store.host_key(host), session = agent.omp_session_file }
end

function body.gist_want(cx: WindowCx, pane: number): gist.Want?
	local agent = agent_at(cx, pane)
	if agent == nil then
		return nil
	end
	local key = gist_key(agent, seated(cx)(pane))
	if key == nil then
		return nil
	end
	local input = inputs()[pane]
	local reading = if input then input.reading else nil
	return {
		pane = pane,
		key = key,
		state = AGENT_STATES[agent.state],
		ask = if reading then reading.ask else nil,
		todo = task_of(usage_of(pane, input).detail),
	}
end

function body.usage(pane: number): Usage
	return usage_of(pane, inputs()[pane])
end

function body.build(cx: WindowCx, view: types.View, selected: number?): types.Body
	local seat = seated(cx)
	local by_pane = inputs()
	local rows = rows_of(cx, seat, by_pane)
	local held: number? = nil
	for _, row in rows do
		if row.pane == selected then
			held = selected
		end
	end
	local chat: types.Chat? = nil
	local shell: types.Shell? = nil
	local focused = cx.session:focused()
	local info = if focused then cx.session:pane(focused) else nil
	if info then
		local agent = agent_at(cx, info.pane)
		if agent then
			chat = chat_of(cx, info, agent, seat(info.pane), by_pane[info.pane])
		elseif info.kind == "terminal" then
			shell = shell_of(cx, info, seat(info.pane))
		end
	end
	local first = rows[1]
	return {
		view = view,
		now_ms = epoch(tern.now()),
		chat = chat,
		shell = shell,
		rows = rows,
		selected = held or (if first then first.pane else nil),
		limits = limits.get(),
	}
end

function body.state_changed(pane: number)
	changed_at[pane] = tern.now()
end

function body.forget(pane: number)
	changed_at[pane] = nil
end

return body
