--!strict
export type Sub = { name: string, state: "working" | "waiting" | "done" | "failed", doing: string? }
export type Reading = { ask: string?, subs: { Sub }, branch: string?, changes: string? }

local omp = {}
omp.roots = { "dock" }

local MAX_LINE = 160
local MAX_ASK_IDS = 2
local ASK_ROLE = "omp.ask.card"

type AgentState = "working" | "done" | "failed"

local function agent_state(status: any): AgentState?
	if status == "queued" or status == "running" then
		return "working"
	elseif status == "done" or status == "stopped" then
		return "done"
	elseif status == "failed" then
		return "failed"
	end
	return nil
end

local function prop(node: TspNode, key: string): any
	local props = node.p
	if props == nil then
		return nil
	end
	return props[key]
end

local function find(node: TspNode, role: string): TspNode?
	if prop(node, "role") == role then
		return node
	end
	local children = node.c
	if children then
		for _, child in children do
			local found = find(child, role)
			if found then
				return found
			end
		end
	end
	return nil
end

local function one_line(text: string): string?
	local collapsed = string.gsub(text, "%s+", " ")
	local trimmed = string.gsub(string.gsub(collapsed, "^ ", ""), " $", "")
	if trimmed == "" then
		return nil
	end
	local stop = utf8.offset(trimmed, MAX_LINE + 1)
	if stop == nil then
		return trimmed
	end
	return string.sub(trimmed, 1, stop - 1)
end

local function text_prop(node: TspNode): string?
	local text = prop(node, "text")
	if type(text) ~= "string" then
		return nil
	end
	return one_line(text)
end

local function text_under(node: TspNode, role: string): string?
	local found = find(node, role)
	if found == nil then
		return nil
	end
	return text_prop(found)
end

local function span_texts(spans: any): { string }
	local texts: { string } = {}
	if type(spans) ~= "table" then
		return texts
	end
	for _, span in spans do
		if type(span) == "table" and type(span.t) == "string" then
			table.insert(texts, span.t)
		end
	end
	return texts
end

local function add_card(card: TspNode, subs: { Sub })
	if prop(card, "item") ~= "agent" then
		return
	end
	local state: AgentState? = agent_state(prop(card, "status"))
	local name = text_under(card, "omp.tray.name")
	if state == nil or name == nil then
		return
	end
	local call = find(card, "omp.tray.call")
	local doing: string? = nil
	if call then
		doing = one_line(table.concat(span_texts(prop(call, "spans"))))
	end
	table.insert(subs, { name = name, state = state, doing = doing })
end

local function add_fact(fact: TspNode, reading: Reading)
	local icon = prop(fact, "icon")
	if icon ~= "branch" and icon ~= "git" then
		return
	end
	local texts = span_texts(prop(fact, "spans"))
	if icon == "branch" then
		reading.branch = one_line(texts[1] or "")
		reading.changes = one_line(table.concat(texts, "", 2))
	else
		reading.changes = one_line(table.concat(texts))
	end
end

local function visit(node: TspNode, reading: Reading)
	local role = prop(node, "role")
	if role == "omp.ask.question" or role == "omp.approval.title" then
		if reading.ask == nil then
			reading.ask = text_prop(node)
		end
	elseif role == "omp.tray.card" then
		add_card(node, reading.subs)
	elseif role == "omp.composer.fact" then
		add_fact(node, reading)
	end
	local children = node.c
	if children then
		for _, child in children do
			visit(child, reading)
		end
	end
end

function omp.read(nodes: { TspNode }): Reading
	local reading: Reading = { subs = {} }
	for _, node in nodes do
		visit(node, reading)
	end
	return reading
end

function omp.ask_ids(main: TspNode): { string }
	local ids: { string } = {}
	local children = main.c
	if children == nil then
		return ids
	end
	local i = #children
	while i >= 1 and #ids < MAX_ASK_IDS do
		local child = children[i]
		if prop(child, "role") == ASK_ROLE then
			table.insert(ids, child.id)
		end
		i -= 1
	end
	return ids
end

return omp
