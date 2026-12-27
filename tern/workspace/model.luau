--!strict
local omp = require("./omp")
local prs = require("./prs")
local types = require("./agent/types")

export type State = "idle" | "working" | "waiting" | "done" | "failed" | "exited"
export type Color = "red" | "orange" | "yellow" | "green" | "aqua" | "blue" | "purple" | "gray"
export type Link = "ok" | "connecting" | "stalled" | "down"
export type Sub = omp.Sub
export type Kids = { total: number, finished: number, waiting: number, working: number, failed: number }
export type Meter = { provider: string, short: string, used: number, state: string, reset_ms: number? }
export type Usage = { day_usd: number?, hours: { number }, meters: { Meter }, stale: boolean }

export type Item = {
	id: string,
	kind: "agent" | "term",
	title: string,
	host: string,
	link: Link,
	state: State,
	busy: boolean,
	focused: boolean,
	digit: number?,
	model: string?,
	place: string?,
	branch: string?,
	changes: string?,
	stack: prs.Stack?,
	since: number?,
	ask: string?,
	preview: string?,
	gist: string?,
	subs: { Sub },
	fork_of: string?,
	notes: number,
	pinned: boolean,
	depth: number,
	last: boolean,
	guides: string,
	folded: boolean,
	hidden: boolean,
	kids: Kids?,
	context: number?,
	cost: number?,
	home: string?,
}

export type Group = {
	id: string,
	name: string,
	color: Color,
	collapsed: boolean,
	current: boolean,
	locked: boolean,
	digit: number?,
	working: number,
	waiting: number,
	done: number,
	leak: { id: string, title: string, ask: string?, since: number? }?,
	items: { Item },
}

export type Pin = { id: string, title: string, state: State, where: string, since: number?, ask: string? }
export type Chip = { id: string, title: string, state: State, digit: number? }
export type Recent = { id: string, title: string, place: string?, host: string, at: number? }

export type Rail = {
	now: number,
	clock_ms: number,
	compact: boolean,
	nested: boolean,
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
	usage: Usage?,
}

export type Order = { terminals: { string }, attention: { number } }

export type InputTab = { id: number, title: string, busy: boolean, current: boolean, stack: prs.Stack? }

export type InputSession = {
	id: number,
	name: string,
	host: string,
	link: Link,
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
	stack: prs.Stack?,
	reading: omp.Reading?,
}

export type InputRecent = { title: string, place: string?, label: string, at: number? }

export type Input = {
	now: number,
	compact: boolean,
	nested: boolean,
	hints: boolean,
	folders: {
		names: { string },
		colors: { [string]: Color },
		collapsed: { [string]: boolean },
	},
	sessions: { InputSession },
	agents: { InputAgent },
	pins: { [string]: boolean },
	lineage: { [string]: string },
	parents: { [string]: string },
	folded: { [string]: boolean },
	waits: { [number]: number },
	unseen: { [number]: "done" | "failed" },
	notes: { [number]: number },
	recent: { InputRecent },
	back: string?,
	keys: { [string]: string },
	gists: { [number]: string },
	limits: types.Limits,
	clock_ms: number,
}

type Entry = { pane: number, item: Item, where: string, group: string, order: number }
type Node = {
	item: Item,
	key: string?,
	pane: number?,
	folder: string,
	where: string,
	open: boolean,
	up: Node?,
	down: { Node },
}
type Plot = { name: string, nodes: { Node }, current: boolean, locked: boolean }

local STRIP: { [string]: boolean } = { waiting = true, failed = true, done = true, working = true }
local EMPTY_READING: omp.Reading = { subs = {} }
local PROVIDERS = {
	"anthropic",
	"openai-codex",
	"openai",
	"zai",
	"google-antigravity",
	"github-copilot",
	"cursor",
	"opencode-go",
}
local URGENCY: { [string]: number } = {
	exhausted = 1,
	run_out = 2,
	hot = 3,
	near = 4,
	on_pace = 5,
	gated = 6,
	spare = 7,
	unknown = 8,
}

local function urgency(meter: Meter): number
	return URGENCY[meter.state] or URGENCY.unknown
end

local function usage_of(limits: types.Limits, clock_ms: number): Usage?
	local read_ms = limits.read_ms
	if read_ms == nil then
		return nil
	end
	local worst: { [string]: Meter } = {}
	local meters: { Meter } = {}
	for _, window in limits.windows do
		local used = window.used
		if used == nil then
			continue
		end
		local meter: Meter = {
			provider = window.provider,
			short = window.short,
			used = used,
			state = window.state,
			reset_ms = window.reset_ms,
		}
		local held = worst[meter.provider]
		if held == nil
			or urgency(meter) < urgency(held)
			or (urgency(meter) == urgency(held) and meter.used > held.used)
		then
			worst[meter.provider] = meter
		end
	end
	for _, meter in worst do
		table.insert(meters, meter)
	end
	table.sort(meters, function(a: Meter, b: Meter): boolean
		local at_a = table.find(PROVIDERS, a.provider) or #PROVIDERS + 1
		local at_b = table.find(PROVIDERS, b.provider) or #PROVIDERS + 1
		if at_a ~= at_b then
			return at_a < at_b
		end
		return a.provider < b.provider
	end)
	local day = limits.day
	return {
		day_usd = if day then day.usd else nil,
		hours = if day then day.usd_by_hour else {},
		meters = meters,
		stale = limits.problem ~= nil
			or clock_ms - read_ms > types.STALE_MS
			or (#meters > 0 and types.quotas_old(limits, clock_ms)),
	}
end

local function digit_of(position: number): number?
	if position > 9 then
		return nil
	end
	return position
end

local function where_of(folder: string, host: string): string
	if host == "" then
		return folder
	end
	return folder .. " · " .. host
end

local function group_id_of(name: string): string
	local hex = string.gsub(name, ".", function(char: string): string
		return string.format("%02x", string.byte(char))
	end)
	return "g" .. hex
end

local function by_host(a: InputSession, b: InputSession): boolean
	local host_a, host_b = string.lower(a.host), string.lower(b.host)
	if host_a ~= host_b then
		return host_a < host_b
	end
	return a.id < b.id
end

local function one_host(sessions: { InputSession }): boolean
	for _, session in ipairs(sessions) do
		if session.host ~= sessions[1].host then
			return false
		end
	end
	return true
end

local function attention_before(a: Entry, b: Entry): boolean
	local since_a, since_b = a.item.since, b.item.since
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

local function split_pr(title: string): string
	return string.match(title, "^(.+) · #%d+$") or title
end

local function term_item(session: InputSession, tab: InputTab, host: string): Item
	return {
		id = "t" .. tab.id,
		kind = "term",
		title = tab.title,
		host = host,
		link = session.link,
		state = "idle",
		busy = tab.busy,
		focused = tab.current,
		stack = tab.stack,
		subs = {},
		notes = 0,
		pinned = false,
		depth = 0,
		last = false,
		guides = "",
		folded = false,
		hidden = false,
	}
end

local function agent_item(input: Input, ia: InputAgent, session: InputSession, host: string): Item
	local state: State = state_of(ia, input.unseen)
	local reading = ia.reading or EMPTY_READING
	local title = split_pr(ia.title)
	local since: number? = nil
	local ask: string? = nil
	if state == "waiting" then
		since = input.waits[ia.pane]
		ask = reading.ask
	end
	return {
		id = "a" .. ia.pane,
		kind = "agent",
		title = title,
		host = host,
		link = session.link,
		state = state,
		busy = false,
		focused = ia.focused,
		model = ia.model,
		place = ia.place,
		branch = reading.branch,
		changes = reading.changes,
		stack = ia.stack,
		since = since,
		ask = ask,
		preview = ia.preview,
		gist = input.gists[ia.pane],
		subs = reading.subs,
		fork_of = input.lineage[ia.key],
		context = reading.context,
		cost = reading.cost,
		notes = input.notes[ia.pane] or 0,
		pinned = input.pins[ia.key] == true,
		depth = 0,
		last = false,
		guides = "",
		folded = false,
		hidden = false,
	}
end

local function together(a: Node, b: Node): boolean
	return a.folder == b.folder and a.item.host == b.item.host
end

local function link(nodes: { Node }, parents: { [string]: string }, nested: boolean)
	local by_key: { [string]: Node } = {}
	for _, node in ipairs(nodes) do
		local key = node.key
		if key ~= nil then
			by_key[key] = node
		end
	end
	for _, node in ipairs(nodes) do
		local key = node.key
		local parent = if key then parents[key] else nil
		local up = if parent then by_key[parent] else nil
		if up ~= nil and up ~= node and (nested or together(up, node)) then
			node.up = up
		end
	end
	for _, node in ipairs(nodes) do
		local walker = node.up
		local steps = 0
		while walker ~= nil and walker ~= node and steps < #nodes do
			walker = walker.up
			steps += 1
		end
		if walker == node then
			node.up = nil
		end
	end
	for _, node in ipairs(nodes) do
		local up = node.up
		if up ~= nil then
			table.insert(up.down, node)
		end
	end
end

local function root_of(node: Node): Node
	local at = node
	while at.up ~= nil do
		at = at.up
	end
	return at
end

local function shown_in(plot: Plot): string
	local at: Node? = nil
	local rooted = #plot.nodes == 0
	for _, node in ipairs(plot.nodes) do
		if node.item.focused or (at == nil and node.open) then
			at = node
		end
		rooted = rooted or root_of(node).folder == plot.name
	end
	if at == nil and not rooted then
		at = plot.nodes[1]
	end
	return if at then root_of(at).folder else plot.name
end

local function tally(node: Node, kids: Kids)
	for _, child in ipairs(node.down) do
		local state = child.item.state
		kids.total += 1
		if state == "waiting" then
			kids.waiting += 1
		elseif state == "working" then
			kids.working += 1
		elseif state == "failed" then
			kids.failed += 1
		else
			kids.finished += 1
		end
		tally(child, kids)
	end
end

local function spend(node: Node): number?
	local total = node.item.cost
	for _, child in ipairs(node.down) do
		local below = spend(child)
		if below ~= nil then
			total = (total or 0) + below
		end
	end
	return total
end

local function build(input: Input): (Rail, Order)
	local by_name: { [string]: { InputSession } } = {}
	for _, session in ipairs(input.sessions) do
		local bucket = by_name[session.name]
		if bucket == nil then
			bucket = {}
			by_name[session.name] = bucket
		end
		table.insert(bucket, session)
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

	local single_host = one_host(input.sessions)
	local rows = 0
	local terminals: { string } = {}
	local entries: { Entry } = {}
	local groups: { Group } = {}
	local plots: { Plot } = {}
	local all: { Node } = {}

	local function place(items: { Item }, item: Item)
		rows += 1
		item.digit = digit_of(rows)
		table.insert(terminals, item.id)
		table.insert(items, item)
	end

	for _, name in ipairs(input.folders.names) do
		local bucket = by_name[name]
		if bucket ~= nil then
			table.sort(bucket, by_host)
			local nodes: { Node } = {}
			local current, locked = false, false
			for _, session in ipairs(bucket) do
				current = current or session.current
				locked = locked or session.locked
				local host = if single_host then "" else session.host
				local where = where_of(name, host)
				for _, tab in ipairs(session.tabs) do
					local agents = by_tab[tab.id]
					if agents == nil then
						table.insert(nodes, {
							item = term_item(session, tab, host),
							folder = name,
							where = where,
							open = tab.current,
							down = {},
						})
					else
						for _, ia in ipairs(agents) do
							table.insert(nodes, {
								item = agent_item(input, ia, session, host),
								key = ia.key,
								pane = ia.pane,
								folder = name,
								where = where,
								open = tab.current,
								down = {},
							})
						end
					end
				end
			end
			table.move(nodes, 1, #nodes, #all + 1, all)
			table.insert(plots, { name = name, nodes = nodes, current = current, locked = locked })
		end
	end
	link(all, input.parents, input.nested)

	local current_name: string? = nil
	for _, plot in ipairs(plots) do
		if plot.current then
			current_name = shown_in(plot)
		end
	end

	for _, plot in ipairs(plots) do
		local name, nodes = plot.name, plot.nodes
		local roots: { Node } = {}
		for _, node in ipairs(nodes) do
			if node.up == nil then
				table.insert(roots, node)
			end
		end
		if #roots > 0 or #nodes == 0 then
			local group_id = group_id_of(name)
			local items: { Item } = {}

			local function emit(node: Node, depth: number, last: boolean, hidden: boolean, guides: string)
				local item = node.item
				local key = node.key
				item.home = if node.folder ~= name then node.folder else nil
				item.depth = depth
				item.last = last or hidden
				item.guides = guides
				item.hidden = hidden and not item.focused
				if #node.down > 0 then
					local kids: Kids = { total = 0, finished = 0, waiting = 0, working = 0, failed = 0 }
					tally(node, kids)
					item.kids = kids
					item.cost = spend(node)
					item.folded = key ~= nil and input.folded[key] == true
				end
				if item.hidden then
					table.insert(items, item)
				else
					place(items, item)
				end
				local pane = node.pane
				if pane ~= nil then
					table.insert(entries, { pane = pane, item = item, where = node.where, group = group_id, order = rows })
				end
				local below = if depth == 0 then "" else guides .. (if item.last then "0" else "1")
				for index, child in ipairs(node.down) do
					emit(child, depth + 1, index == #node.down, hidden or item.folded, below)
				end
			end
			for _, node in ipairs(roots) do
				emit(node, 0, false, false, "")
			end

			local working, waiting, done = 0, 0, 0
			for _, item in ipairs(items) do
				if item.state == "working" then
					working += 1
				elseif item.state == "waiting" then
					waiting += 1
				elseif item.state == "done" then
					done += 1
				end
			end
			table.insert(groups, {
				id = group_id,
				name = name,
				color = input.folders.colors[name] or "gray",
				collapsed = input.folders.collapsed[name] == true,
				current = name == current_name,
				locked = plot.locked,
				digit = digit_of(#groups + 1),
				working = working,
				waiting = waiting,
				done = done,
				items = items,
			})
		end
	end

	local attention_list: { Entry } = {}
	for _, entry in ipairs(entries) do
		if entry.item.state == "waiting" then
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
				id = leak.item.id,
				title = leak.item.title,
				ask = leak.item.ask,
				since = leak.item.since,
			}
		end
	end

	local pinned: { Pin } = {}
	local strip: { Chip } = {}
	for _, entry in ipairs(entries) do
		local item = entry.item
		if item.pinned then
			table.insert(pinned, {
				id = item.id,
				title = item.title,
				state = item.state,
				where = entry.where,
				since = item.since,
				ask = item.ask,
			})
		end
		if STRIP[item.state] then
			table.insert(strip, { id = item.id, title = item.title, state = item.state, digit = item.digit })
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
			id = first.item.id,
			title = first.item.title,
			where = first.where,
			ask = first.item.ask,
			since = first.item.since,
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
		clock_ms = input.clock_ms,
		compact = input.compact,
		nested = input.nested,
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
		usage = usage_of(input.limits, input.clock_ms),
	}
	local order: Order = { terminals = terminals, attention = order_attention }
	return rail, order
end

return { build = build, where_of = where_of }
