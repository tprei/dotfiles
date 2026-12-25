--!strict
local frame = require("frame")
local types = require("types")

type Body = types.Body
type Chat = types.Chat
type Detail = types.Detail
type Send = frame.Send

local KEYS: { [string]: string } = {
	h = "view.prev",
	left = "view.prev",
	l = "view.next",
	right = "view.next",
	["1"] = "view.now",
	["2"] = "view.all",
	["3"] = "view.limits",
	j = "down",
	down = "down",
	k = "up",
	up = "up",
	enter = "open",
	r = "refresh",
	c = "comments",
	p = "prs",
	q = "panel.close",
}
local WARM_CONTEXT = 70
local HOT_CONTEXT = 85
local MAX_TURNS = 32
local MAX_SUBS = 6
local MAX_MODELS = 4
local MAX_TICKS = 24
local SECOND = 1000
local MINUTE = 60 * SECOND
local HOUR = 60 * MINUTE
local DAY = 24 * HOUR
local STATE_BUFO: { [types.State]: string } = { working = "work", waiting = "wait", idle = "done", exited = "eyes" }
local STATE_WORD: { [types.State]: string } =
	{ working = "Working", waiting = "Needs you", idle = "Idle", exited = "Exited" }
local CI_WORD: { [string]: string } = { pass = "passing", fail = "failing", running = "running" }
local PROVIDERS: { [string]: { name: string, icon: string? } } = {
	["anthropic"] = { name = "Claude", icon = "provider-anthropic" },
	["openai-codex"] = { name = "Codex", icon = "provider-openai" },
	["openai"] = { name = "OpenAI", icon = "provider-openai" },
	["zai"] = { name = "Z.ai", icon = "provider-zai" },
	["google-antigravity"] = { name = "Antigravity", icon = "provider-google-antigravity" },
	["github-copilot"] = { name = "Copilot", icon = "provider-github-copilot" },
	["cursor"] = { name = "Cursor", icon = "provider-cursor" },
	["opencode-go"] = { name = "OpenCode" },
}
local URGENT_LIMITS: { [string]: boolean } = { exhausted = true, run_out = true }
local SHELLS: { [string]: boolean } = {
	zsh = true,
	bash = true,
	fish = true,
	sh = true,
	dash = true,
	ksh = true,
	nu = true,
	pwsh = true,
	powershell = true,
	cmd = true,
}

local selected_key: string? = nil
local seen_key: string? = nil
local seen_focused = false

local function el(parent: any, key: string | number, tag: string, props: { [string]: any }): any
	return (tern :: any).kit.el(parent, key, tag, props)
end

local function box(parent: any, key: string | number, class: string): any
	return el(parent, key, "div", { class = class })
end

local function grouped(value: number): string
	local digits = string.format("%.0f", value)
	local head = #digits % 3
	local out = string.sub(digits, 1, head)
	for at = head + 1, #digits, 3 do
		out ..= (if out == "" then "" else ",") .. string.sub(digits, at, at + 2)
	end
	return out
end

local function money(usd: number): string
	if usd >= 1000 then
		return "$" .. grouped(usd)
	elseif usd >= 0.01 or usd == 0 then
		return string.format("$%.2f", usd)
	elseif usd >= 0.001 then
		return string.format("$%.3f", usd)
	end
	return "<$0.001"
end

local function amount(count: number): string
	if count >= 999.5e6 then
		return string.format("%.1fB", count / 1e9)
	elseif count >= 999.5e3 then
		return string.format("%.1fM", count / 1e6)
	elseif count >= 99.95e3 then
		return string.format("%.0fk", count / 1e3)
	elseif count >= 1000 then
		return string.format("%.1fk", count / 1e3)
	end
	return string.format("%.0f", count)
end

local function pair(big: number, big_unit: string, small: number, small_unit: string): string
	if small == 0 then
		return big .. big_unit
	end
	return `{big}{big_unit} {small}{small_unit}`
end

local function span(ms: number): string
	if ms < MINUTE then
		return math.max(0, ms // SECOND) .. "s"
	elseif ms < HOUR then
		return ms // MINUTE .. "m"
	elseif ms < DAY then
		return pair(ms // HOUR, "h", ms % HOUR // MINUTE, "m")
	end
	return pair(ms // DAY, "d", ms % DAY // HOUR, "h")
end

local function clock(ms: number): string
	if ms < SECOND then
		return math.floor(ms) .. " ms"
	elseif ms < MINUTE then
		return string.format("%.1fs", ms / SECOND)
	elseif ms < HOUR then
		return pair(ms // MINUTE, "m", ms % MINUTE // SECOND, "s")
	end
	return span(ms)
end

local function counted(count: number, one: string, many: string): string
	return `{grouped(count)} {if count == 1 then one else many}`
end

local function short_path(path: string): string
	local home = string.match(path, "^/Users/[^/]+") or string.match(path, "^/home/[^/]+") or string.match(path, "^/root")
	return if home then "~" .. string.sub(path, #home + 1) else path
end

local function folder(path: string): string
	return string.match(path, "([^/\\]+)[/\\]*$") or path
end

local function model_name(model: string): string
	local name = string.match(model, "([^/]+)$") or model
	return (string.gsub(name, "^claude%-", ""))
end

local function heat(context: number): string
	if context >= HOT_CONTEXT then
		return "bad"
	elseif context >= WARM_CONTEXT then
		return "warn"
	end
	return "calm"
end

local function percent(value: number): string
	return string.format("%.4g%%", math.clamp(value, 0, 100))
end

local function last_turn(detail: Detail?): number
	if detail == nil then
		return 0
	end
	local turns = detail.turns
	local last, before = turns[#turns], turns[#turns - 1]
	if last == nil or before == nil then
		return 0
	end
	return math.max(0, last.context - before.context)
end

local function draw_gist(parent: any, chat: Chat)
	local gist = chat.gist
	if gist == nil and not chat.gist_loading then
		return
	end
	local block = box(parent, "gist", if gist then "ag-gist" else "ag-gist ag-wait")
	if gist == nil then
		frame.text(block, "wait", "ag-asked", "Reading the chat…")
		return
	end
	frame.text(block, "asked-k", "ag-when", "You asked")
	frame.text(block, "asked", "ag-asked", gist.asked)
	local now = gist.now
	if now then
		frame.text(block, "now-k", "ag-when", if chat.state == "idle" or chat.state == "exited" then "Last" else "Now")
		frame.text(block, "now", "ag-lately st-" .. chat.state, now)
	end
end

local function draw_state(parent: any, body: Body, chat: Chat)
	local row = box(parent, "state", "ag-state")
	frame.text(row, "word", "ag-word st-" .. chat.state, STATE_WORD[chat.state])
	if chat.since_ms and chat.state ~= "exited" then
		frame.text(row, "since", "ag-dim", span(body.now_ms - chat.since_ms))
	end
	if chat.model then
		el(row, "model", "span", { class = "ag-model", text = model_name(chat.model), title = chat.model })
	end
	local detail = chat.detail
	if detail and detail.effort then
		frame.text(row, "effort", "ag-dim", detail.effort .. " effort")
	end
end

local function draw_context(parent: any, chat: Chat)
	local context = chat.context
	local detail = chat.detail
	if context == nil then
		if detail then
			local line = box(parent, "context", "ag-line")
			frame.text(line, "figure", "ag-figure", amount(detail.context_tokens))
			frame.text(line, "name", "ag-name", "tokens in context")
		else
			frame.text(parent, "context", "ag-note", "Context not known yet")
		end
		return
	end
	local group = box(parent, "context", "ag-gauge " .. heat(context))
	local line = box(group, "line", "ag-line")
	frame.text(line, "figure", "ag-figure", string.format("%.0f%%", context))
	frame.text(line, "name", "ag-name", "of context")
	local grown = last_turn(detail)
	if detail then
		local said = amount(detail.context_tokens) .. " tokens"
		frame.text(line, "tokens", "ag-side", if grown > 0 then `{said}, +{amount(grown)} last turn` else said)
	end
	local meter = el(group, "meter", "div", {
		class = "ag-meter",
		role = "meter",
		["aria-label"] = "Context used",
		["aria-valuemin"] = "0",
		["aria-valuemax"] = "100",
		["aria-valuenow"] = string.format("%.0f", context),
	})
	local fill = el(meter, "fill", "span", { class = "ag-fill", ["--w"] = percent(context) })
	if detail and grown > 0 then
		local share = math.min(1, grown / detail.context_tokens)
		el(fill, "last", "span", { class = "ag-last", ["--w"] = percent(share * 100) })
	end
	el(meter, "warm", "span", { class = "ag-mark", ["--at"] = WARM_CONTEXT .. "%" })
	el(meter, "hot", "span", { class = "ag-mark", ["--at"] = HOT_CONTEXT .. "%" })
end

local function draw_bars(parent: any, key: string, class: string, label: string, values: { number })
	local top = 0
	for _, value in values do
		top = math.max(top, value)
	end
	local chart = el(parent, key, "div", { class = "ag-bars " .. class, role = "img", ["aria-label"] = label, title = label })
	for at, value in values do
		el(chart, at, "span", {
			class = if at == #values then "ag-bar last" else "ag-bar",
			["--h"] = percent(if top > 0 then value / top * 100 else 0),
		})
	end
end

local function draw_cost(parent: any, chat: Chat)
	local detail = chat.detail
	local total = if detail then detail.cost.total else chat.cost
	if total == nil then
		frame.text(parent, "cost", "ag-note", "Cost not known yet")
		return
	end
	local group = box(parent, "cost", "ag-cost")
	local line = box(group, "line", "ag-line")
	frame.text(line, "figure", "ag-figure", money(total))
	frame.text(line, "name", "ag-name", "spent")
	if detail == nil then
		return
	end
	if #detail.turns > 1 then
		local costs: { number } = {}
		local dearest = 0
		for at = math.max(1, #detail.turns - MAX_TURNS + 1), #detail.turns do
			table.insert(costs, detail.turns[at].cost)
			dearest = math.max(dearest, detail.turns[at].cost)
		end
		draw_bars(line, "turns", "ag-turns", `Cost of the last {#costs} turns, up to {money(dearest)} each`, costs)
	end
	if detail.cost.subagents > 0 then
		local split = box(group, "split", "ag-split")
		frame.text(split, "main", "ag-num", money(detail.cost.main))
		frame.text(split, "main_name", "ag-dim", "this chat")
		frame.text(split, "subs", "ag-num", money(detail.cost.subagents))
		frame.text(split, "subs_name", "ag-dim", "subagents")
	end
end

local function draw_models(parent: any, detail: Detail)
	if #detail.models < 2 then
		return
	end
	local group = box(parent, "models", "ag-group ag-models")
	frame.text(group, "name", "ag-title", "Models")
	for at, spend in detail.models do
		if at <= MAX_MODELS then
			local row = box(group, at, "ag-fact")
			el(row, "name", "span", { class = "ag-key", text = model_name(spend.name), title = spend.name })
			frame.text(row, "tokens", "ag-dim", amount(spend.tokens))
			frame.text(row, "cost", "ag-num", money(spend.cost))
		end
	end
end

local function draw_fact(parent: any, name: string, count: number)
	local cell = box(parent, name, "ag-fact")
	frame.text(cell, "name", "ag-key", name)
	frame.text(cell, "value", "ag-num", amount(count))
end

local function draw_tokens(parent: any, detail: Detail)
	local tokens = detail.tokens
	local read = tokens.input + tokens.cache_read + tokens.cache_write
	local group = box(parent, "tokens", "ag-group")
	local head = box(group, "head", "ag-head")
	frame.text(head, "name", "ag-title", "Tokens")
	if read > 0 then
		frame.text(head, "cache", "ag-side", string.format("%.0f%% from cache", tokens.cache_read / read * 100))
	end
	local grid = box(group, "grid", "ag-grid")
	draw_fact(grid, "Input", tokens.input)
	draw_fact(grid, "Cache read", tokens.cache_read)
	draw_fact(grid, "Output", tokens.output)
	draw_fact(grid, "Cache write", tokens.cache_write)
	local said = `{counted(detail.requests, "request", "requests")} in {span(detail.updated_ms - detail.started_ms)}`
	if detail.compactions > 0 then
		said ..= `, compacted {if detail.compactions == 1 then "once" else detail.compactions .. " times"}`
	end
	frame.text(group, "note", "ag-note", said)
end

type Progress = { phase: types.Phase, done: number, total: number, task: types.Task? }

local function progress_of(phase: types.Phase): Progress
	local done, total = 0, 0
	local current: types.Task? = nil
	local waiting: types.Task? = nil
	for _, task in phase.tasks do
		if task.status ~= "abandoned" then
			total += 1
		end
		if task.status == "completed" then
			done += 1
		elseif task.status == "in_progress" then
			current = current or task
		elseif task.status == "pending" then
			waiting = waiting or task
		end
	end
	return { phase = phase, done = done, total = total, task = current or waiting }
end

local function current_phase(phases: { types.Phase }): Progress?
	local open: Progress? = nil
	local last: Progress? = nil
	for _, phase in phases do
		local progress = progress_of(phase)
		if progress.task and progress.task.status == "in_progress" then
			return progress
		end
		if progress.task then
			open = open or progress
		end
		last = progress
	end
	return open or last
end

local function draw_todos(parent: any, detail: Detail)
	local at = current_phase(detail.todos)
	if at == nil or at.total == 0 then
		return
	end
	local group = box(parent, "todos", "ag-group")
	local head = box(group, "head", "ag-head")
	el(head, "name", "span", { class = "ag-title", text = at.phase.name, title = at.phase.name })
	frame.text(head, "count", "ag-side", `{at.done} of {at.total} done`)
	local steps = box(group, "steps", "ag-steps")
	if at.total <= MAX_TICKS then
		for index = 1, at.total do
			local class = "ag-step"
			if index <= at.done then
				class = "ag-step done"
			elseif index == at.done + 1 and at.task and at.task.status == "in_progress" then
				class = "ag-step now"
			end
			frame.text(steps, index, class, "")
		end
	else
		local whole = frame.text(steps, "whole", "ag-step whole", "")
		el(whole, "fill", "span", { class = "ag-step done", ["--w"] = percent(at.done / at.total * 100) })
	end
	if at.task then
		el(group, "task", "span", { class = "ag-task", text = at.task.text, title = at.task.text })
	end
end

local function is_live(sub: types.Sub): boolean
	return sub.state == "working" or sub.state == "waiting"
end

local function draw_sub(parent: any, key: string | number, sub: types.Sub)
	local live = is_live(sub)
	local row = box(parent, key, if live then "ag-sub live" else "ag-sub")
	local line = box(row, "line", "ag-subline")
	frame.text(line, "dot", "ag-dot st-" .. (sub.state or "idle"), "")
	el(line, "name", "span", { class = "ag-subname", text = sub.name, title = sub.name })
	if sub.state == "exited" then
		frame.text(line, "failed", "ag-failed", "failed")
	elseif sub.model then
		frame.text(line, "model", "ag-submodel", model_name(sub.model))
	end
	if sub.cost then
		frame.text(line, "cost", "ag-num", money(sub.cost))
	end
	if live and sub.doing then
		el(row, "doing", "span", { class = "ag-doing", text = sub.doing, title = sub.doing })
	end
end

local function draw_subs(parent: any, detail: Detail)
	if #detail.subs == 0 then
		return
	end
	local ordered: { types.Sub } = {}
	local finished: { types.Sub } = {}
	for _, sub in detail.subs do
		if is_live(sub) then
			table.insert(ordered, sub)
		end
	end
	local active = #ordered
	for _, sub in detail.subs do
		if sub.state == "exited" then
			table.insert(ordered, sub)
		elseif not is_live(sub) then
			table.insert(finished, sub)
		end
	end
	local urgent = #ordered
	table.move(finished, 1, #finished, urgent + 1, ordered)
	local group = box(parent, "subs", "ag-group")
	local head = box(group, "head", "ag-head")
	frame.text(head, "name", "ag-title", "Subagents")
	frame.text(head, "count", "ag-side", if active > 0 then `{active} of {#ordered} active` else `{#ordered} done`)
	local shown = math.max(urgent, math.min(#ordered, MAX_SUBS))
	local rest, rest_cost = 0, 0
	for at, sub in ordered do
		if at <= shown then
			draw_sub(group, at, sub)
		else
			rest += 1
			rest_cost += sub.cost or 0
		end
	end
	if rest > 0 then
		local more = box(group, "more", "ag-fact ag-more")
		frame.text(more, "name", "ag-key", `{rest} more finished`)
		frame.text(more, "cost", "ag-num", money(rest_cost))
	end
end

local function draw_place(
	parent: any,
	branch: string?,
	changes: string?,
	pr: types.Pr?,
	comments: number,
	send: Send
)
	if branch == nil and pr == nil and comments == 0 then
		return
	end
	local row = box(parent, "place", "wp-bar ag-place")
	if branch then
		local held = box(row, "branch", "ag-branch")
		frame.icon(held, "icon", "branch")
		el(held, "name", "span", {
			class = "ag-clip",
			text = branch,
			title = if changes and changes ~= "" then `{branch} {changes}` else branch,
		})
	else
		frame.text(row, "gap", "wp-gap", "")
	end
	if pr then
		local ci = if pr.ci then CI_WORD[pr.ci] else nil
		local link = el(row, "pr", "button", {
			class = "wp-btn",
			type = "button",
			title = "Show pull request checks",
			on = {
				click = function()
					send("prs")
				end,
			},
		})
		frame.icon(link, "icon", "merge")
		frame.text(link, "number", "", "#" .. pr.number)
		if ci then
			frame.text(link, "ci", "ci-" .. pr.ci :: string, ci)
		elseif pr.state == "draft" then
			frame.text(link, "ci", "ag-dim", "draft")
		end
		frame.caps(link, "cap", "P", true)
	end
	if comments > 0 then
		local link = el(row, "comments", "button", {
			class = "wp-btn",
			type = "button",
			title = "Show comments",
			["aria-label"] = counted(comments, "comment", "comments"),
			on = {
				click = function()
					send("comments")
				end,
			},
		})
		frame.icon(link, "icon", "message")
		frame.text(link, "count", "", tostring(comments))
		frame.caps(link, "cap", "C", true)
	end
end

local function draw_problem(parent: any, text: string, detail: string?, send: Send)
	local row = el(parent, "problem", "div", { class = "ag-problem", role = "status" })
	frame.bufo(row, "bufo", "fail")
	local said = box(row, "said", "ag-said")
	frame.text(said, "text", "ag-problem-text", text)
	local recover = box(said, "recover", "ag-recover")
	frame.text(recover, "detail", "ag-dim", detail or "")
	frame.button(recover, "retry", {
		label = "Try again",
		cap = "R",
		press = function()
			send("refresh")
		end,
	})
end

local function draw_chat(parent: any, body: Body, chat: Chat, send: Send)
	local scroll = box(parent, "chat", "wp-scroll ag-now")
	draw_gist(scroll, chat)
	draw_state(scroll, body, chat)
	draw_context(scroll, chat)
	draw_cost(scroll, chat)
	local detail = chat.detail
	if chat.problem then
		local age = if detail then `Last read {span(body.now_ms - detail.updated_ms)} ago` else nil
		draw_problem(scroll, chat.problem, age, send)
	end
	if detail then
		draw_todos(scroll, detail)
		draw_subs(scroll, detail)
		draw_models(scroll, detail)
		draw_tokens(scroll, detail)
	elseif chat.loading then
		el(scroll, "loading", "span", { class = "ag-note", role = "status", text = "Reading the session…" })
	end
	draw_place(parent, chat.branch, chat.changes, chat.pr, chat.comments, send)
end

local function foreground(program: string?): string?
	if program == nil then
		return nil
	end
	local name = string.gsub(folder(program), "%.exe$", "")
	return if SHELLS[(string.gsub(name, "^%-", ""))] then nil else name
end

local function draw_shell(parent: any, shell: types.Shell, send: Send)
	local scroll = box(parent, "shell", "wp-scroll ag-now")
	local running, last = shell.running, shell.last
	local program = foreground(shell.program)
	if running then
		local group = box(scroll, "running", "ag-command live")
		local head = box(group, "head", "ag-head")
		frame.text(head, "name", "ag-word st-working", "Running")
		frame.text(head, "took", "ag-num", clock(running.ms))
		el(group, "line", "span", { class = "ag-code", text = running.line, title = running.line })
	elseif program then
		frame.text(scroll, "running", "ag-word st-working", program .. " is running")
	end
	if last then
		local group = box(scroll, "last", "ag-command")
		local head = box(group, "head", "ag-head")
		local good = last.status == 0
		frame.text(head, "name", "ag-title", "Last command")
		frame.text(head, "status", if good then "ag-exit good" else "ag-exit bad", if good then "succeeded" else `exit {last.status}`)
		frame.text(head, "took", "ag-num", clock(last.took_ms))
		el(group, "line", "span", { class = "ag-code", text = last.line, title = last.line })
	elseif running == nil and program == nil then
		frame.text(scroll, "none", "ag-note", "No command has run here yet")
	end
	local where = box(scroll, "where", "ag-where")
	frame.icon(where, "icon", "folder")
	el(where, "path", "span", { class = "ag-path", text = short_path(shell.cwd), title = shell.cwd })
	draw_place(parent, shell.branch, nil, shell.pr, shell.comments, send)
end

local function draw_row(parent: any, body: Body, row: types.Row, send: Send)
	local on = row.pane == body.selected
	local item = el(parent, row.pane, "button", {
		class = if on then "wp-row ag-row on" else "wp-row ag-row",
		type = "button",
		role = "option",
		tabindex = "-1",
		["aria-selected"] = tostring(on),
		on = {
			click = function()
				send("open", tostring(row.pane))
			end,
		},
	})
	if on then
		selected_key = item.key
	end
	local lead = frame.text(item, "lead", "ag-lead", "")
	if row.state == "working" or row.state == "waiting" then
		frame.bufo(lead, "bufo", STATE_BUFO[row.state])
	else
		frame.text(lead, "dot", "ag-dot st-" .. row.state, "")
	end
	local main = box(item, "main", "ag-main")
	el(main, "title", "span", { class = "ag-rowtitle", text = row.title, title = row.title })
	local meta = box(main, "meta", "ag-meta")
	local place = if row.host then `{row.host}: {row.folder}` else row.folder
	frame.text(meta, "place", "ag-clip", place)
	local since = if row.since_ms and row.state ~= "exited" then " " .. span(body.now_ms - row.since_ms) else ""
	frame.text(meta, "state", "ag-rowstate st-" .. row.state, STATE_WORD[row.state] .. since)
	frame.text(
		item,
		"context",
		if row.context and row.state ~= "exited" then "ag-rowcontext " .. heat(row.context) else "ag-rowcontext",
		if row.context then string.format("%.0f%%", row.context) else "–"
	)
	frame.text(item, "cost", "ag-rowcost", if row.cost then money(row.cost) else "–")
end

local function draw_all(parent: any, body: Body, send: Send)
	if #body.rows == 0 then
		frame.empty(parent, "shrug", "No agents are running")
		return
	end
	local head = box(parent, "columns", "ag-columns")
	frame.text(head, "agent", "ag-main", "Agent")
	frame.text(head, "context", "ag-rowcontext", "Context")
	frame.text(head, "cost", "ag-rowcost", "Cost")
	local list = el(parent, "rows", "div", { class = "wp-scroll ag-rows", role = "listbox", ["aria-label"] = "Agents" })
	local total, waiting = 0, 0
	for _, row in body.rows do
		total += row.cost or 0
		if row.state == "waiting" then
			waiting += 1
		end
		draw_row(list, body, row, send)
	end
	local foot = box(parent, "total", "wp-bar ag-total")
	frame.button(foot, "open", {
		label = "Go to",
		cap = "⏎",
		press = function()
			send("open")
		end,
	})
	frame.text(foot, "gap", "wp-gap", "")
	if waiting > 0 then
		frame.text(foot, "waiting", "st-waiting", `{waiting} {if waiting == 1 then "needs" else "need"} you`)
	end
	frame.text(foot, "cost", "ag-rowcost", money(total))
end

local function limit_said(window: types.Window, now_ms: number): string
	local state = window.state
	local reset = if window.reset_ms and window.reset_ms > now_ms then span(window.reset_ms - now_ms) else nil
	if state == "exhausted" then
		return if reset then "Used up, back in " .. reset else "Used up"
	elseif state == "gated" then
		return "A longer limit runs out first"
	end
	local word: string? = nil
	if state == "run_out" then
		word = if window.out_ms and window.out_ms > now_ms then "Runs out in " .. span(window.out_ms - now_ms) else "Runs out early"
	elseif state == "hot" then
		word = "Heavy use"
	elseif state == "near" then
		word = "Almost used up"
	elseif state == "on_pace" then
		word = "On pace"
	elseif state == "spare" then
		word = "Room to spare"
	end
	if word and reset then
		return `{word}, resets in {reset}`
	elseif reset then
		return "Resets in " .. reset
	end
	return word or "No reset time"
end

local function draw_window(parent: any, key: string | number, window: types.Window, now_ms: number)
	local row = el(parent, key, "div", { class = "ag-limit lm-" .. window.state, title = window.label })
	local line = box(row, "line", "ag-line")
	frame.text(line, "name", "ag-limitname", window.short)
	frame.text(line, "said", "ag-limitsaid", limit_said(window, now_ms))
	local used = window.used
	frame.text(line, "used", "ag-num", if used then string.format("%.0f%%", used) else "–")
	local meter = el(row, "meter", "div", {
		class = "ag-meter thin",
		role = "meter",
		["aria-label"] = window.label,
		["aria-valuemin"] = "0",
		["aria-valuemax"] = "100",
		["aria-valuenow"] = if used then string.format("%.0f", used) else nil,
	})
	if window.projected and used and window.projected > used then
		el(meter, "projected", "span", { class = "ag-projected", ["--w"] = percent(window.projected) })
	end
	if used then
		el(meter, "fill", "span", { class = "ag-fill", ["--w"] = percent(used) })
	end
end

type Spend = {
	usd: number,
	tokens: number,
	unit: string,
	bars: { number },
	labels: { string },
	from: string,
	to: string,
}

local function draw_spend(parent: any, key: string, spend: Spend)
	local top = 0
	for _, usd in spend.bars do
		top = math.max(top, usd)
	end
	local group = box(parent, key, "ag-group ag-spend")
	local line = box(group, "line", "ag-line")
	frame.text(line, "figure", "ag-figure", money(spend.usd))
	frame.text(line, "name", "ag-name", `in the last {#spend.bars} {spend.unit}s`)
	frame.text(line, "tokens", "ag-side", amount(spend.tokens) .. " tokens")
	local label = `Spend by {spend.unit}, up to {money(top)}`
	local chart = el(group, "chart", "div", { class = "ag-chart", role = "img", ["aria-label"] = label })
	for at, usd in spend.bars do
		local slot = box(chart, at, if at == #spend.bars then "ag-slot last" else "ag-slot")
		el(slot, "bar", "span", { class = "ag-bar", ["--h"] = percent(if top > 0 then usd / top * 100 else 0) })
		local read = el(slot, "read", "span", { class = "ag-read", text = spend.labels[at] })
		frame.text(read, "usd", "ag-num", money(usd))
	end
	local axis = box(group, "axis", "ag-axis")
	frame.text(axis, "from", "", spend.from)
	frame.text(axis, "to", "", spend.to)
end

local function draw_day(parent: any, day: types.Day)
	local labels: { string } = {}
	for at, start in day.starts do
		table.insert(labels, `{start} to {day.starts[at + 1] or "now"}`)
	end
	draw_spend(parent, "day", {
		usd = day.usd,
		tokens = day.tokens,
		unit = "hour",
		bars = day.usd_by_hour,
		labels = labels,
		from = `{#day.usd_by_hour}h ago`,
		to = "now",
	})
end

local function draw_month(parent: any, month: types.Month)
	draw_spend(parent, "month", {
		usd = month.usd,
		tokens = month.tokens,
		unit = "day",
		bars = month.usd_by_day,
		labels = month.dates,
		from = month.dates[1],
		to = "today",
	})
end

local function draw_unread(parent: any, key: string, class: string, text: string)
	frame.empty(box(parent, key, class), "fail", text, "The usage reporter tries again every minute or two.")
end

local function cost_unread(limits: types.Limits): string?
	if limits.day == nil and limits.month == nil then
		return "Couldn't read your API cost"
	elseif limits.day == nil then
		return "Couldn't read the last 24 hours of cost"
	elseif limits.month == nil then
		return "Couldn't read the last 30 days of cost"
	end
	return nil
end

local function draw_providers(parent: any, windows: { types.Window }, now_ms: number)
	local order: { string } = {}
	local by_provider: { [string]: { types.Window } } = {}
	for _, window in windows do
		local held = by_provider[window.provider]
		if held == nil then
			held = {}
			by_provider[window.provider] = held
			table.insert(order, window.provider)
		end
		table.insert(held, window)
	end
	for _, provider in order do
		local known = PROVIDERS[provider]
		local group = box(parent, "p-" .. provider, "ag-provider")
		local head = box(group, "head", "ag-head")
		if known and known.icon then
			frame.icon(head, "icon", known.icon)
		end
		frame.text(head, "name", "ag-title", if known then known.name else provider)
		for at, window in by_provider[provider] do
			draw_window(group, at, window, now_ms)
		end
	end
end

local function draw_limits(parent: any, body: Body, send: Send)
	local limits = body.limits
	local now_ms = body.now_ms
	local read_ms = limits.read_ms
	if read_ms == nil then
		if limits.problem then
			local empty = frame.empty(parent, "fail", limits.problem)
			frame.button(empty, "retry", {
				label = "Try again",
				cap = "R",
				press = function()
					send("refresh")
				end,
			})
		else
			frame.empty(parent, "search", "Reading usage…")
		end
		return
	end
	local age = span(now_ms - read_ms)
	local scroll = box(parent, "limits", "wp-scroll ag-now")
	if limits.problem then
		draw_problem(scroll, limits.problem, `Last read {age} ago`, send)
	end
	local no_cost = cost_unread(limits)
	if limits.unread and limits.day == nil and limits.month == nil then
		draw_unread(scroll, "unread", "ag-unread", "Couldn't read your limits or API cost")
		no_cost = nil
	elseif limits.unread then
		draw_unread(scroll, "unread", "ag-unread", "Couldn't read your limits")
	elseif #limits.windows == 0 then
		frame.empty(box(scroll, "unread", "ag-unread"), "shrug", "No provider reports a limit")
	else
		draw_providers(scroll, limits.windows, now_ms)
	end
	if limits.day then
		draw_day(scroll, limits.day)
	end
	if limits.month then
		draw_month(scroll, limits.month)
	end
	if no_cost then
		draw_unread(scroll, "no-cost", "ag-group ag-unread", no_cost)
	end
	if limits.problem == nil then
		local foot = box(parent, "age", "wp-bar ag-age")
		local said = if limits.loading then "Reading usage…" else `Read {age} ago`
		frame.text(foot, "said", "ag-main ag-dim", said)
		frame.button(foot, "refresh", {
			label = "Refresh",
			cap = "R",
			disabled = limits.loading,
			press = function()
				send("refresh")
			end,
		})
	end
end

local function limits_alert(limits: types.Limits): string?
	for _, window in limits.windows do
		if URGENT_LIMITS[window.state] then
			return "A limit is used up or about to be"
		end
	end
	return nil
end

local function shell_bufo(shell: types.Shell): string
	if shell.running or foreground(shell.program) then
		return "cook"
	elseif shell.last then
		return if shell.last.status == 0 then "done" else "fail"
	end
	return "eyes"
end

return frame.program({
	look = function(body: Body, _focused: boolean): frame.Look
		local chat, shell = body.chat, body.shell
		local title, sub, art = "Agents", nil :: string?, "eyes"
		if chat then
			title, art = chat.title, STATE_BUFO[chat.state]
			sub = if chat.host then `{chat.host}: {folder(chat.cwd)}` else folder(chat.cwd)
		elseif shell then
			title, sub, art = shell.title, shell.host, shell_bufo(shell)
		end
		return {
			title = title,
			sub = sub,
			art = art,
			grip = true,
			keys = KEYS,
		}
	end,
	draw = function(parent: any, body: Body, _focused: boolean, send: Send)
		selected_key = nil
		frame.tabs(parent, "Views", {
			{ id = "now", label = if body.chat then "This chat" else "This terminal" },
			{ id = "all", label = "All agents", count = #body.rows },
			{ id = "limits", label = "Limits", alert = limits_alert(body.limits) },
		}, body.view, "H L", function(id: string)
			send("view." .. id)
		end)
		if body.view == "all" then
			draw_all(parent, body, send)
		elseif body.view == "limits" then
			draw_limits(parent, body, send)
		elseif body.chat then
			draw_chat(parent, body, body.chat, send)
		elseif body.shell then
			draw_shell(parent, body.shell, send)
		else
			frame.empty(parent, "eyes", "No terminal in focus")
		end
	end,
	drawn = function(ui: PaneUI, _body: Body, focused: boolean)
		if selected_key and (selected_key ~= seen_key or focused ~= seen_focused) then
			ui.scroll_into_view(selected_key, "nearest")
		end
		seen_key = selected_key
		seen_focused = focused
	end,
})
