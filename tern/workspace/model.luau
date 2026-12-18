--!strict
local omp = require("./omp")

export type State = "idle" | "working" | "waiting" | "done" | "failed" | "exited"
export type Color = "red" | "orange" | "yellow" | "green" | "aqua" | "blue" | "purple" | "gray"
export type Sub = omp.Sub

export type Agent = {
	id: string,
	title: string,
	state: State,
	focused: boolean,
	digit: number?,
	model: string?,
	place: string?,
	branch: string?,
	changes: string?,
	pr: string?,
	since: number?,
	ask: string?,
	preview: string?,
	subs: { Sub },
	fork_of: string?,
	notes: number,
	pinned: boolean,
}

export type Tab = { id: string, title: string, busy: boolean, current: boolean }

export type Session = {
	id: string,
	name: string,
	host: string,
	remote: boolean,
	link: "ok" | "connecting" | "stalled" | "down",
	current: boolean,
	locked: boolean,
	digit: number?,
	state: State,
	since: number?,
	tabs: { Tab },
	agents: { Agent },
}

export type Group = {
	id: string,
	name: string,
	color: Color,
	folder: boolean,
	collapsed: boolean,
	working: number,
	waiting: number,
	done: number,
	leak: { id: string, title: string, ask: string?, since: number? }?,
	sessions: { Session },
}

export type Pin = { id: string, title: string, state: State, where: string, since: number?, ask: string? }
export type Chip = { id: string, title: string, state: State, digit: number? }
export type Recent = { id: string, title: string, place: string?, host: string, at: number? }

export type Rail = {
	now: number,
	compact: boolean,
	hints: boolean,
	working: number,
	waiting: number,
	done: number,
	notes: number,
	attention: { id: string, title: string, where: string, ask: string?, since: number? }?,
	back: string?,
	pinned: { Pin },
	groups: { Group },
	strip: { Chip },
	recent: { Recent },
	keys: { [string]: string },
}

export type Order = { sessions: { number }, agents: { number }, attention: { number } }

export type InputTab = { id: number, title: string, busy: boolean, current: boolean }

export type InputSession = {
	id: number,
	key: string,
	name: string,
	host: string,
	remote: boolean,
	link: "ok" | "connecting" | "stalled" | "down",
	current: boolean,
	locked: boolean,
	tabs: { InputTab },
}

export type InputAgent = {
	pane: number,
	key: string,
	tab: number,
	title: string,
	place: string?,
	model: string?,
	state: "idle" | "working" | "waiting_input" | "exited",
	focused: boolean,
	preview: string?,
	reading: omp.Reading?,
}

export type InputRecent = { title: string, place: string?, label: string, at: number? }

export type Input = {
	now: number,
	compact: boolean,
	hints: boolean,
	ungrouped: { name: string, collapsed: boolean },
	folders: {
		names: { string },
		members: { [string]: string },
		colors: { [string]: Color },
		collapsed: { [string]: boolean },
	},
	sessions: { InputSession },
	agents: { InputAgent },
	pins: { [string]: boolean },
	lineage: { [string]: string },
	waits: { [number]: number },
	unseen: { [number]: "done" | "failed" },
	notes: { [number]: number },
	recent: { InputRecent },
	back: string?,
	keys: { [string]: string },
}

type Entry = { pane: number, agent: Agent, where: string, group: string, order: number }

local PALETTE: { Color } = { "red", "orange", "yellow", "green", "aqua", "blue", "purple" }
local PRECEDENCE: { [string]: number } = { waiting = 1, failed = 2, done = 3, working = 4, idle = 5, exited = 6 }
local STRIP: { [string]: boolean } = { waiting = true, failed = true, done = true, working = true }
local EMPTY_READING: omp.Reading = { subs = {} }

local function digit_of(position: number): number?
	if position > 9 then
		return nil
	end
	return position
end

local function by_label(a: InputSession, b: InputSession): boolean
	local host_a, host_b = string.lower(a.host), string.lower(b.host)
	if host_a ~= host_b then
		return host_a < host_b
	end
	local name_a, name_b = string.lower(a.name), string.lower(b.name)
	if name_a ~= name_b then
		return name_a < name_b
	end
	return a.id < b.id
end

local function attention_before(a: Entry, b: Entry): boolean
	local since_a, since_b = a.agent.since, b.agent.since
	if since_a ~= nil and since_b ~= nil then
		if since_a ~= since_b then
			return since_a < since_b
		end
		return a.order < b.order
	end
	if since_a ~= nil then
		return true
	end
	if since_b ~= nil then
		return false
	end
	return a.order < b.order
end

local function state_of(agent: InputAgent, unseen: { [number]: "done" | "failed" }): State
	if agent.state == "waiting_input" then
		return "waiting"
	end
	if agent.state == "working" then
		return "working"
	end
	if agent.state == "exited" then
		return "exited"
	end
	return unseen[agent.pane] or "idle"
end

local function rollup(agents: { Agent }): State
	local best: State? = nil
	for _, agent in ipairs(agents) do
		if best == nil or PRECEDENCE[agent.state] < PRECEDENCE[best] then
			best = agent.state
		end
	end
	return best or "idle"
end

local function oldest(agents: { Agent }): number?
	local first: number? = nil
	for _, agent in ipairs(agents) do
		local since = agent.since
		if since ~= nil and (first == nil or since < first) then
			first = since
		end
	end
	return first
end

local function split_pr(title: string): (string, string?)
	local name, digits = string.match(title, "^(.+) · #(%d+)$")
	if name == nil or digits == nil then
		return title, nil
	end
	return name, "#" .. digits
end

local function make_agent(input: Input, ia: InputAgent): Agent
	local state: State = state_of(ia, input.unseen)
	local reading = ia.reading or EMPTY_READING
	local title, pr = split_pr(ia.title)
	local since: number? = nil
	local ask: string? = nil
	if state == "waiting" then
		since = input.waits[ia.pane]
		ask = reading.ask
	end
	return {
		id = "a" .. ia.pane,
		title = title,
		state = state,
		focused = ia.focused,
		model = ia.model,
		place = ia.place,
		branch = reading.branch,
		changes = reading.changes,
		pr = pr,
		since = since,
		ask = ask,
		preview = ia.preview,
		subs = reading.subs,
		fork_of = input.lineage[ia.key],
		notes = input.notes[ia.pane] or 0,
		pinned = input.pins[ia.key] == true,
	}
end

local function session_tabs(session: InputSession, by_tab: { [number]: { InputAgent } }): { Tab }
	local tabs: { Tab } = {}
	if #session.tabs < 2 then
		return tabs
	end
	for _, tab in ipairs(session.tabs) do
		if by_tab[tab.id] == nil then
			table.insert(tabs, { id = "t" .. tab.id, title = tab.title, busy = tab.busy, current = tab.current })
		end
	end
	return tabs
end

local function build(input: Input): (Rail, Order)
	local names = input.folders.names
	local index_of: { [string]: number } = {}
	for i, name in ipairs(names) do
		index_of[name] = i
	end

	local buckets: { [number]: { InputSession } } = { [0] = {} }
	for i = 1, #names do
		buckets[i] = {}
	end
	for _, session in ipairs(input.sessions) do
		local member = input.folders.members[session.key]
		local g = 0
		if member ~= nil then
			g = index_of[member] or 0
		end
		table.insert(buckets[g], session)
	end

	local by_tab: { [number]: { InputAgent } } = {}
	for _, agent in ipairs(input.agents) do
		local list = by_tab[agent.tab]
		if list == nil then
			list = {}
			by_tab[agent.tab] = list
		end
		table.insert(list, agent)
	end
	for _, list in pairs(by_tab) do
		table.sort(list, function(a: InputAgent, b: InputAgent): boolean
			return a.pane < b.pane
		end)
	end

	local walk: { number } = {}
	for i = 1, #names do
		table.insert(walk, i)
	end
	if #buckets[0] > 0 then
		table.insert(walk, 0)
	end

	local entries: { Entry } = {}
	local order_sessions: { number } = {}
	local groups: { Group } = {}
	for _, g in ipairs(walk) do
		local bucket = buckets[g]
		table.sort(bucket, by_label)
		local name = input.ungrouped.name
		local color: Color = "gray"
		local collapsed = input.ungrouped.collapsed
		if g > 0 then
			name = names[g]
			color = input.folders.colors[name] or PALETTE[(g - 1) % #PALETTE + 1]
			collapsed = input.folders.collapsed[name] == true
		end
		local group_id = "g" .. g
		local sessions: { Session } = {}
		for _, source in ipairs(bucket) do
			local where = source.name .. " · " .. source.host
			local agents: { Agent } = {}
			for _, tab in ipairs(source.tabs) do
				for _, ia in ipairs(by_tab[tab.id] or {}) do
					local agent = make_agent(input, ia)
					local order = #entries + 1
					agent.digit = digit_of(order)
					table.insert(entries, { pane = ia.pane, agent = agent, where = where, group = group_id, order = order })
					table.insert(agents, agent)
				end
			end
			local position = #order_sessions + 1
			table.insert(order_sessions, source.id)
			table.insert(sessions, {
				id = "s" .. source.id,
				name = source.name,
				host = source.host,
				remote = source.remote,
				link = source.link,
				current = source.current,
				locked = source.locked,
				digit = digit_of(position),
				state = rollup(agents),
				since = oldest(agents),
				tabs = session_tabs(source, by_tab),
				agents = agents,
			})
		end

		local working, waiting, done = 0, 0, 0
		for _, session in ipairs(sessions) do
			for _, agent in ipairs(session.agents) do
				if agent.state == "working" then
					working += 1
				elseif agent.state == "waiting" then
					waiting += 1
				elseif agent.state == "done" then
					done += 1
				end
			end
		end
		table.insert(groups, {
			id = group_id,
			name = name,
			color = color,
			folder = g > 0,
			collapsed = collapsed,
			working = working,
			waiting = waiting,
			done = done,
			sessions = sessions,
		})
	end

	local attention_list: { Entry } = {}
	for _, entry in ipairs(entries) do
		if entry.agent.state == "waiting" then
			table.insert(attention_list, entry)
		end
	end
	table.sort(attention_list, attention_before)

	local leaks: { [string]: Entry } = {}
	for _, entry in ipairs(attention_list) do
		if leaks[entry.group] == nil then
			leaks[entry.group] = entry
		end
	end

	local working_total, waiting_total, done_total = 0, 0, 0
	for _, group in ipairs(groups) do
		working_total += group.working
		waiting_total += group.waiting
		done_total += group.done
		local leak = leaks[group.id]
		if group.collapsed and leak ~= nil then
			group.leak = {
				id = leak.agent.id,
				title = leak.agent.title,
				ask = leak.agent.ask,
				since = leak.agent.since,
			}
		end
	end

	local pinned: { Pin } = {}
	local strip: { Chip } = {}
	local order_agents: { number } = {}
	for _, entry in ipairs(entries) do
		local agent = entry.agent
		table.insert(order_agents, entry.pane)
		if agent.pinned then
			table.insert(pinned, {
				id = agent.id,
				title = agent.title,
				state = agent.state,
				where = entry.where,
				since = agent.since,
				ask = agent.ask,
			})
		end
		if STRIP[agent.state] then
			table.insert(strip, { id = agent.id, title = agent.title, state = agent.state, digit = agent.digit })
		end
	end

	local order_attention: { number } = {}
	for _, entry in ipairs(attention_list) do
		table.insert(order_attention, entry.pane)
	end
	local attention: { id: string, title: string, where: string, ask: string?, since: number? }? = nil
	local first = attention_list[1]
	if first ~= nil then
		attention = {
			id = first.agent.id,
			title = first.agent.title,
			where = first.where,
			ask = first.agent.ask,
			since = first.agent.since,
		}
	end

	local notes = 0
	for _, count in pairs(input.notes) do
		notes += count
	end

	local recent: { Recent } = {}
	for i, item in ipairs(input.recent) do
		table.insert(recent, { id = "r" .. i, title = item.title, place = item.place, host = item.label, at = item.at })
	end

	local rail: Rail = {
		now = input.now,
		compact = input.compact,
		hints = input.hints,
		working = working_total,
		waiting = waiting_total,
		done = done_total,
		notes = notes,
		attention = attention,
		back = input.back,
		pinned = pinned,
		groups = groups,
		strip = strip,
		recent = recent,
		keys = input.keys,
	}
	local order: Order = {
		sessions = order_sessions,
		agents = order_agents,
		attention = order_attention,
	}
	return rail, order
end

return { build = build }
