--!strict
local runner = require("../runner")
local types = require("./types")

export type Want = { pane: number, host: string, session: string? }
export type Entry = {
	detail: types.Detail?,
	loading: boolean,
	problem: string?,
	session: string?,
	asked_at: number,
}

type Answer = { detail: types.Detail?, problem: string? }

local SCRIPT = "agent/usage.py"
local TIMEOUT_MS = 60000

type Status = "pending" | "in_progress" | "completed" | "abandoned"

local STATUSES: { [string]: Status } = {
	pending = "pending",
	in_progress = "in_progress",
	completed = "completed",
	abandoned = "abandoned",
}

local report = {}

local entries: { [number]: Entry } = {}
local pending: { [string]: { [number]: Want } } = {}
local running: { [string]: boolean } = {}
local listeners: { (cx: WindowCx) -> () } = {}

local function number_of(value: any): number?
	if type(value) == "number" then
		return value
	end
	return nil
end

local function string_of(value: any): string?
	if type(value) == "string" then
		return value
	end
	return nil
end

local function list_of<T>(value: any, decode: (any) -> T?): { T }?
	if type(value) ~= "table" then
		return nil
	end
	local list: { T } = {}
	for _, item in value do
		local decoded = decode(item)
		if decoded == nil then
			return nil
		end
		table.insert(list, decoded)
	end
	return list
end

report.number = number_of
report.string = string_of
report.list = list_of

local function decode_cost(value: any): types.Cost?
	if type(value) ~= "table" then
		return nil
	end
	local total, main, subagents = number_of(value.total), number_of(value.main), number_of(value.subagents)
	if total == nil or main == nil or subagents == nil then
		return nil
	end
	return { total = total, main = main, subagents = subagents }
end

local function decode_tokens(value: any): types.Tokens?
	if type(value) ~= "table" then
		return nil
	end
	local input, output = number_of(value.input), number_of(value.output)
	local cache_read, cache_write = number_of(value.cache_read), number_of(value.cache_write)
	if input == nil or output == nil or cache_read == nil or cache_write == nil then
		return nil
	end
	return { input = input, output = output, cache_read = cache_read, cache_write = cache_write }
end

local function decode_turn(value: any): types.Turn?
	if type(value) ~= "table" then
		return nil
	end
	local cost, context = number_of(value.cost), number_of(value.context)
	if cost == nil or context == nil then
		return nil
	end
	return { cost = cost, context = context }
end

local function decode_model(value: any): types.ModelSpend?
	if type(value) ~= "table" then
		return nil
	end
	local name = string_of(value.name)
	local cost, tokens = number_of(value.cost), number_of(value.tokens)
	if name == nil or cost == nil or tokens == nil then
		return nil
	end
	return { name = name, cost = cost, tokens = tokens }
end

local function decode_sub(value: any): types.Sub?
	if type(value) ~= "table" then
		return nil
	end
	local name = string_of(value.name)
	local cost, tokens = number_of(value.cost), number_of(value.tokens)
	if name == nil or cost == nil or tokens == nil then
		return nil
	end
	return { name = name, model = string_of(value.model), cost = cost, tokens = tokens }
end

local function decode_task(value: any): types.Task?
	if type(value) ~= "table" then
		return nil
	end
	local text = string_of(value.text)
	local status = STATUSES[string_of(value.status) or ""]
	if text == nil or status == nil then
		return nil
	end
	return { text = text, status = status :: Status }
end

local function decode_phase(value: any): types.Phase?
	if type(value) ~= "table" then
		return nil
	end
	local name = string_of(value.name)
	local tasks = list_of(value.tasks, decode_task)
	if name == nil or tasks == nil then
		return nil
	end
	return { name = name, tasks = tasks }
end

local function decode_detail(value: any): types.Detail?
	local context_tokens = number_of(value.context_tokens)
	local cost = decode_cost(value.cost)
	local tokens = decode_tokens(value.tokens)
	local requests = number_of(value.requests)
	local compactions = number_of(value.compactions)
	local started_ms = number_of(value.started_ms)
	local updated_ms = number_of(value.updated_ms)
	local turns = list_of(value.turns, decode_turn)
	local models = list_of(value.models, decode_model)
	local subs = list_of(value.subs, decode_sub)
	local todos = list_of(value.todos, decode_phase)
	if context_tokens == nil
		or cost == nil
		or tokens == nil
		or requests == nil
		or compactions == nil
		or started_ms == nil
		or updated_ms == nil
		or turns == nil
		or models == nil
		or subs == nil
		or todos == nil
	then
		return nil
	end
	return {
		context_tokens = context_tokens,
		cost = cost,
		tokens = tokens,
		requests = requests,
		compactions = compactions,
		effort = string_of(value.effort),
		started_ms = started_ms,
		updated_ms = updated_ms,
		turns = turns,
		models = models,
		subs = subs,
		todos = todos,
	}
end

local function decode_reply(stdout: string): { [string]: Answer }?
	local ok, reply = pcall(tern.json.decode, stdout)
	if not ok or type(reply) ~= "table" or reply.v ~= 1 or type(reply.sessions) ~= "table" then
		return nil
	end
	local answers: { [string]: Answer } = {}
	for _, session in reply.sessions do
		if type(session) ~= "table" or type(session.key) ~= "string" then
			return nil
		end
		local failure = string_of(session.error)
		if failure ~= nil then
			answers[session.key] = { problem = failure }
		else
			local detail = decode_detail(session)
			answers[session.key] = {
				detail = detail,
				problem = if detail == nil then "The usage report could not be read" else nil,
			}
		end
	end
	return answers
end

local function failure_of(result: ProcessResult): string
	if result.timed_out then
		return "Reading the session timed out"
	end
	local last = "The usage report could not be read"
	for line in string.gmatch(result.stderr, "[^\r\n]+") do
		last = line
	end
	return last
end

local function publish(cx: WindowCx)
	for _, listener in listeners do
		listener(cx)
	end
end

local function settle(host: string, asked: { [string]: Want }, answers: { [string]: Answer }?, failure: string)
	local queued = pending[host]
	for key, want in asked do
		local entry = entries[want.pane]
		if entry == nil or entry.session ~= want.session then
			continue
		end
		local answer = if answers then answers[key] else nil
		if answer == nil then
			entry.problem = failure
		else
			entry.problem = answer.problem
			entry.detail = answer.detail or entry.detail
		end
		entry.loading = queued ~= nil and queued[want.pane] ~= nil
	end
end

local function start(cx: WindowCx, host: string)
	local batch = pending[host]
	if batch == nil or running[host] then
		return
	end
	pending[host] = nil
	local args: { string } = {}
	local asked: { [string]: Want } = {}
	for pane, want in batch do
		local session = want.session
		if session then
			table.insert(args, session)
			asked[session] = want
		else
			table.insert(args, "--pane")
			table.insert(args, tostring(pane))
			asked["pane:" .. pane] = want
		end
	end
	local argv: { string }? = if host == "local"
		then runner.command(SCRIPT, args)
		else runner.remote(host, SCRIPT, args)
	if argv == nil then
		settle(host, asked, nil, "Link the Workspace plugin from WSL to read sessions over SSH")
		publish(cx)
		return
	end
	running[host] = true
	local failure: string? = nil
	local ok = xpcall(function()
		tern.process.run(argv, { timeout_ms = TIMEOUT_MS }, function(result: ProcessResult, next: WindowCx?)
			running[host] = nil
			local answers: { [string]: Answer }? = nil
			if not result.timed_out and result.status == 0 then
				answers = decode_reply(result.stdout)
			end
			settle(host, asked, answers, failure_of(result))
			if next then
				publish(next)
				start(next, host)
			end
		end)
	end, function(e)
		failure = tostring(e)
	end)
	if ok then
		return
	end
	running[host] = nil
	settle(host, asked, nil, failure or "python3 did not start")
	publish(cx)
end

function report.get(pane: number): Entry?
	return entries[pane]
end

function report.request(cx: WindowCx, want: Want)
	local entry = entries[want.pane]
	if entry == nil or entry.session ~= want.session then
		entry = { loading = false, session = want.session, asked_at = 0 }
		entries[want.pane] = entry
	end
	local held = entry :: Entry
	held.asked_at = tern.now()
	if want.session == nil and want.host ~= "local" then
		held.problem = "Tern does not report this chat's session file"
		return
	end
	held.loading = true
	local queue = pending[want.host]
	if queue == nil then
		queue = {}
		pending[want.host] = queue
	end
	queue[want.pane] = want
	start(cx, want.host)
end

function report.changed(listener: (cx: WindowCx) -> ())
	table.insert(listeners, listener)
end

function report.forget(pane: number)
	entries[pane] = nil
	for _, queue in pending do
		queue[pane] = nil
	end
end

return report
