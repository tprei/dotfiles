--!strict
local runner = require("./runner")
local comments = require("./comments")
local host_key = require("./hostkey")

type CheckState = "pass" | "fail" | "running" | "skipped"
type Ci = "pass" | "fail" | "running" | "none"
type Review = "approved" | "changes" | "pending" | "none"
type PrState = "open" | "draft"

export type Check = {
	name: string,
	state: CheckState,
	url: string?,
}

export type Pr = {
	number: number,
	title: string,
	url: string,
	branch: string,
	base: string,
	state: PrState,
	review: Review,
	ci: Ci,
	failed: number,
	passed: number,
	total: number,
	unpushed: boolean,
	current: boolean,
	checks: { Check },
}

export type Stack = {
	prs: { Pr },
	ci: Ci,
	label: string,
}

type Answer = { stack: Stack? }

type MountEvent = {
	key: string,
	ev: string,
	value: string,
	[string]: any,
}

type MountHandler = (event: MountEvent, next: WindowCx) -> ()

export type Want = { host: string, cwd: string }

type Target = {
	pane: number,
	host: string,
	cwd: string,
	title: string,
	agent: boolean,
}

type ChecksModel = {
	title: string,
	stack: Stack,
	selected: number,
	agent: boolean,
}

local MODAL = "ws-checks"
local POLL_MS = 60000
local TIMEOUT_MS = 60000

local CHECK_STATES: { [string]: CheckState } = {
	pass = "pass",
	fail = "fail",
	running = "running",
	skipped = "skipped",
}
local CI_STATES: { [string]: Ci } = {
	pass = "pass",
	fail = "fail",
	running = "running",
	none = "none",
}
local REVIEWS: { [string]: Review } = {
	approved = "approved",
	changes = "changes",
	pending = "pending",
	none = "none",
}
local PR_STATES: { [string]: PrState } = {
	open = "open",
	draft = "draft",
}

local prs = {}

local answers: { [string]: Answer } = {}
local listeners: { (cx: WindowCx) -> () } = {}
local running: { [string]: boolean } = {}
local last_run: { [string]: number } = {}
local problems: { [string]: string } = {}

local function key_of(host: string, cwd: string): string
	return host .. "\0" .. cwd
end

local function problem_of(result: ProcessResult): string
	if result.timed_out then
		return "Timed out"
	end
	local last = "exit " .. result.status
	for line in string.gmatch(result.stderr, "[^\r\n]+") do
		last = line
	end
	return last
end

local function decode_string(value: any): string?
	if type(value) == "string" then
		return value
	end
	return nil
end

local function decode_number(value: any): number?
	if type(value) == "number" then
		return value
	end
	return nil
end

local function decode_boolean(value: any): boolean?
	if type(value) == "boolean" then
		return value
	end
	return nil
end

local function decode_enum<T>(value: any, allowed: { [string]: T }): T?
	if type(value) ~= "string" then
		return nil
	end
	return allowed[value]
end

local function decode_list<T>(value: any, decode: (any) -> T?): { T }?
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

local function decode_check(value: any): Check?
	if type(value) ~= "table" then
		return nil
	end
	local name = decode_string(value.name)
	local state = decode_enum(value.state, CHECK_STATES)
	if name == nil or state == nil then
		return nil
	end
	return { name = name, state = state, url = decode_string(value.url) }
end

local function decode_pr(value: any): Pr?
	if type(value) ~= "table" then
		return nil
	end
	local pr_number = decode_number(value.number)
	local title = decode_string(value.title)
	local url = decode_string(value.url)
	local branch = decode_string(value.branch)
	local base = decode_string(value.base)
	local state = decode_enum(value.state, PR_STATES)
	local review = decode_enum(value.review, REVIEWS)
	local ci = decode_enum(value.ci, CI_STATES)
	local failed = decode_number(value.failed)
	local passed = decode_number(value.passed)
	local total = decode_number(value.total)
	local unpushed = decode_boolean(value.unpushed)
	local current = decode_boolean(value.current)
	local checks = decode_list(value.checks, decode_check)
	if pr_number == nil
		or title == nil
		or url == nil
		or branch == nil
		or base == nil
		or state == nil
		or review == nil
		or ci == nil
		or failed == nil
		or passed == nil
		or total == nil
		or unpushed == nil
		or current == nil
		or checks == nil
	then
		return nil
	end
	return {
		number = pr_number,
		title = title,
		url = url,
		branch = branch,
		base = base,
		state = state,
		review = review,
		ci = ci,
		failed = failed,
		passed = passed,
		total = total,
		unpushed = unpushed,
		current = current,
		checks = checks,
	}
end

local function decode_stack(value: any): Stack?
	if type(value) ~= "table" then
		return nil
	end
	local list = decode_list(value.prs, decode_pr)
	local ci = decode_enum(value.ci, CI_STATES)
	local label = decode_string(value.label)
	if list == nil or ci == nil or label == nil then
		return nil
	end
	return { prs = list, ci = ci, label = label }
end

local function decode_reply(result: ProcessResult, asked: { string }): { [string]: Stack? }?
	if result.timed_out or result.status ~= 0 then
		return nil
	end
	local ok, reply = pcall(tern.json.decode, result.stdout)
	if not ok or type(reply) ~= "table" or type(reply.stacks) ~= "table" then
		return nil
	end
	local found: { [string]: Stack? } = {}
	for _, cwd in asked do
		found[cwd] = decode_stack(reply.stacks[cwd])
	end
	return found
end

local function record(host: string, asked: { string }, found: { [string]: Stack? }?)
	for _, cwd in asked do
		local key = key_of(host, cwd)
		if found ~= nil then
			answers[key] = { stack = found[cwd] }
		elseif answers[key] == nil then
			answers[key] = { stack = nil }
		end
	end
end

local function publish(cx: WindowCx?)
	if cx == nil then
		return
	end
	for _, listener in listeners do
		listener(cx)
	end
end

local function start(cx: WindowCx, host: string, asked: { string })
	local argv: { string }?
	local stdin: string? = nil
	if host == "local" then
		argv = runner.command("prs.py", {})
		stdin = tern.json.encode({ cwds = asked })
	else
		argv = runner.remote(host, "prs.py", asked)
	end
	if argv == nil then
		problems[host] = "Link the Workspace plugin from WSL to read pull requests over SSH"
		record(host, asked, nil)
		return
	end
	running[host] = true
	local failure: string? = nil
	local ok = xpcall(function()
		tern.process.run(argv, { stdin = stdin, timeout_ms = TIMEOUT_MS }, function(result: ProcessResult, next: WindowCx?)
			running[host] = nil
			local found = decode_reply(result, asked)
			problems[host] = if found == nil then problem_of(result) else nil
			record(host, asked, found)
			publish(next)
		end)
	end, function(e)
		failure = tostring(e)
	end)
	if ok then
		return
	end
	running[host] = nil
	problems[host] = failure
	record(host, asked, nil)
	publish(cx)
end

function prs.want(cx: WindowCx, wants: { Want })
	local by_host: { [string]: { string } } = {}
	local listed: { [string]: boolean } = {}
	for _, want in wants do
		local key = key_of(want.host, want.cwd)
		if want.cwd ~= "" and listed[key] == nil then
			listed[key] = true
			local asked = by_host[want.host]
			if asked == nil then
				asked = {}
				by_host[want.host] = asked
			end
			table.insert(asked, want.cwd)
		end
	end
	local now = tern.now()
	for host, asked in by_host do
		if not running[host] then
			local missing = false
			for _, cwd in asked do
				if answers[key_of(host, cwd)] == nil then
					missing = true
				end
			end
			local last = last_run[host]
			if missing or last == nil or now - last >= POLL_MS then
				last_run[host] = now
				start(cx, host, asked)
			end
		end
	end
end

function prs.stack(host: string, cwd: string): Stack?
	local answer = answers[key_of(host, cwd)]
	if answer == nil then
		return nil
	end
	return answer.stack
end

function prs.changed(listener: (cx: WindowCx) -> ())
	table.insert(listeners, listener)
end

local function failed_url(pr: Pr): string?
	for _, check in pr.checks do
		local url = check.url
		if check.state == "fail" and url ~= nil then
			return url
		end
	end
	return nil
end

local function initial_selection(stack: Stack): number
	for _, pr in stack.prs do
		if pr.ci == "fail" then
			return pr.number
		end
	end
	for _, pr in stack.prs do
		if pr.current then
			return pr.number
		end
	end
	return stack.prs[1].number
end

local function find_pr(stack: Stack, value: string): Pr?
	local pr_number = tonumber(value)
	for _, pr in stack.prs do
		if pr.number == pr_number then
			return pr
		end
	end
	return nil
end

local function fix_text(stack: Stack): string?
	local items: { string } = {}
	for _, pr in stack.prs do
		if pr.ci == "fail" then
			local names: { string } = {}
			for _, check in pr.checks do
				if check.state == "fail" then
					table.insert(names, check.name)
				end
			end
			local url = failed_url(pr)
			local link = if url == nil then "" else " " .. url
			table.insert(items, string.format("#%d %s (%s): %s failed%s", pr.number, pr.title, pr.branch, table.concat(names, ", "), link))
		end
	end
	if #items == 0 then
		return nil
	end
	return "Fix the failing CI on this stack from the base up: " .. table.concat(items, "; ")
end

local function host_of(cx: WindowCx, pane: number): string?
	local tab_id = cx.session:tab_of(pane)
	local session_id: number? = nil
	for _, tab in cx.session:tabs() do
		if tab.id == tab_id then
			session_id = tab.session
		end
	end
	local host_id: number? = nil
	for _, session in cx.sessions:list() do
		if session.id == session_id then
			host_id = session.host
		end
	end
	for _, host in cx.hosts:list() do
		if host.id == host_id then
			return host_key(host)
		end
	end
	return nil
end

local function target_of(cx: WindowCx, row: string): Target?
	local kind, digits = string.match(row, "^([at])(%d+)$")
	local id = tonumber(digits)
	if kind == nil or id == nil then
		return nil
	end
	if kind == "a" then
		local info = cx.session:pane(id)
		local host = host_of(cx, id)
		if info == nil or host == nil then
			return nil
		end
		return {
			pane = info.pane,
			host = host,
			cwd = info.cwd or "",
			title = info.title,
			agent = info.kind == "agent",
		}
	end
	for _, tab in cx.session:tabs() do
		if tab.id == id then
			local info = cx.session:pane(tab.pane)
			local host = host_of(cx, tab.pane)
			if host == nil then
				return nil
			end
			return {
				pane = tab.pane,
				host = host,
				cwd = tab.cwd or "",
				title = tab.name or tab.title,
				agent = info ~= nil and info.kind == "agent",
			}
		end
	end
	return nil
end

local function try_mount(spec: UiMount): string?
	local message: string? = nil
	local ok = xpcall(function()
		tern.ui.mount(MODAL, spec)
	end, function(e)
		message = tostring(e)
	end)
	if ok then
		return nil
	end
	return message
end

local function checks_event(target: Target, stack: Stack, model: ChecksModel): MountHandler
	return function(event: MountEvent, next: WindowCx)
		if event.ev == "close" then
			tern.ui.unmount(MODAL)
			next.layout:focus(target.pane)
		elseif event.ev == "select" then
			local pr = find_pr(stack, event.value)
			if pr ~= nil then
				model.selected = pr.number
				tern.ui.update(MODAL, model)
			end
		elseif event.ev == "open" then
			local pr = find_pr(stack, event.value)
			if pr ~= nil then
				tern.ui.unmount(MODAL)
				next:open(pr.url)
			end
		elseif event.ev == "run" then
			local pr = find_pr(stack, event.value)
			local url = if pr == nil then nil else failed_url(pr)
			if url == nil then
				next:toast("info", "The failing check has no link")
			else
				tern.ui.unmount(MODAL)
				next:open(url)
			end
		elseif event.ev == "copy" then
			local pr = find_pr(stack, event.value)
			if pr ~= nil then
				next:copy(pr.url)
				next:toast("success", "Copied the PR link")
			end
		elseif event.ev == "fix" then
			local text = fix_text(stack)
			if text == nil then
				next:toast("info", "Nothing is failing on this stack")
				return
			end
			tern.ui.unmount(MODAL)
			next:run(target.pane, text)
			next.layout:focus(target.pane)
		end
	end
end

local function on_closed(reason: "dismissed" | "detached" | "failed", err: string?, next: WindowCx)
	if reason == "failed" then
		next:toast("error", "Checks window failed", err)
	end
end

function prs.open(cx: WindowCx, row: string)
	local target = target_of(cx, row)
	if target == nil then
		return
	end
	comments.leave(cx)
	local answer = answers[key_of(target.host, target.cwd)]
	if answer == nil then
		cx:toast("info", "Pull request status is still loading")
		return
	end
	local problem = problems[target.host]
	if problem ~= nil then
		cx:toast("error", "Couldn't read pull requests", problem)
		return
	end
	local stack = answer.stack
	if stack == nil then
		cx:toast("info", "No open pull request")
		return
	end
	local model: ChecksModel = {
		title = target.title,
		stack = stack,
		selected = initial_selection(stack),
		agent = target.agent,
	}
	local failure = try_mount({
		ui = "checks",
		slot = "overlay.modal",
		model = model,
		event = checks_event(target, stack, model),
		closed = on_closed,
	})
	if failure ~= nil then
		cx:toast("error", "Couldn't open the checks", failure)
		return
	end
	tern.timer(0, function(_: WindowCx?)
		tern.ui.update(MODAL, model)
	end)
end

tern.command({
	id = "pr_checks",
	title = "Show pull request checks for this terminal",
	icon = "workspace-rail",
	run = function(cx: WindowCx)
		local focused = cx.session:focused()
		if focused ~= nil then
			prs.open(cx, "a" .. focused)
		end
	end,
})

return prs
