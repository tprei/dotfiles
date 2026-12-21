--!strict
local runner = require("./runner")
local notes = require("./notes")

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

type Target = {
	pane: number,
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
local watched: { [string]: boolean } = {}
local listeners: { (cx: WindowCx) -> () } = {}
local running = false
local last_run: number? = nil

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

local function record(asked: { string }, found: { [string]: Stack? }?)
	for _, cwd in asked do
		if found ~= nil then
			answers[cwd] = { stack = found[cwd] }
		elseif answers[cwd] == nil then
			answers[cwd] = { stack = nil }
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

local function start(cx: WindowCx, asked: { string })
	running = true
	local failure: string? = nil
	local ok = xpcall(function()
		tern.process.run(runner.command("prs.py", {}), {
			stdin = tern.json.encode({ cwds = asked }),
			timeout_ms = TIMEOUT_MS,
		}, function(result: ProcessResult, next: WindowCx?)
			running = false
			record(asked, decode_reply(result, asked))
			publish(next)
		end)
	end, function(e)
		failure = tostring(e)
	end)
	if ok then
		return
	end
	running = false
	record(asked, nil)
	cx:toast("error", "Couldn't read pull requests", failure)
	publish(cx)
end

function prs.want(cx: WindowCx, cwds: { string })
	local asked: { string } = {}
	watched = {}
	for _, cwd in cwds do
		if cwd ~= "" and watched[cwd] == nil then
			watched[cwd] = true
			table.insert(asked, cwd)
		end
	end
	if running or #asked == 0 then
		return
	end
	local missing = false
	for _, cwd in asked do
		if answers[cwd] == nil then
			missing = true
		end
	end
	local now = tern.now()
	if not missing and last_run ~= nil and now - last_run < POLL_MS then
		return
	end
	last_run = now
	start(cx, asked)
end

function prs.stack(cwd: string): Stack?
	local answer = answers[cwd]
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

local function target_of(cx: WindowCx, row: string): Target?
	local kind, digits = string.match(row, "^([at])(%d+)$")
	local id = tonumber(digits)
	if kind == nil or id == nil then
		return nil
	end
	if kind == "a" then
		local info = cx.session:pane(id)
		if info == nil then
			return nil
		end
		return {
			pane = info.pane,
			cwd = info.cwd or "",
			title = info.title,
			agent = info.kind == "agent",
		}
	end
	for _, tab in cx.session:tabs() do
		if tab.id == id then
			local info = cx.session:pane(tab.pane)
			return {
				pane = tab.pane,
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
	notes.leave(cx)
	if watched[target.cwd] == nil then
		cx:toast("info", "Pull request status is only read for local terminals")
		return
	end
	local answer = answers[target.cwd]
	if answer == nil then
		cx:toast("info", "Pull request status is still loading")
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
