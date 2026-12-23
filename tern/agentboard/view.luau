--!strict
local types = require("./types")
local ui = tern.ui

local MAX_HELPERS = 4
local STARTING_S = 60
local COLUMN_CELLS = 46
local MAX_COLUMNS = 4

local NEEDS: { [string]: boolean } = { question = true, approval = true, failed = true }
local NEEDS_TONE: { [string]: string } = { question = "pending", approval = "pending", failed = "error" }
local NEEDS_WORD: { [string]: string } = { approval = "Wants permission", failed = "Stopped" }
local PR_WORD: { [string]: { string } } = {
	ready = { "Ready", "success" },
	running = { "Checks running", "muted" },
	failing = { "Checks failing", "error" },
	changes = { "Changes requested", "warning" },
	draft = { "Draft", "muted" },
}

local function role(name: string): string
	return "agentboard." .. name
end

local function grid(key: string, columns: number, children: { Node }): Node
	return ui.node("col", { key = key, role = role("grid-" .. columns) }, children)
end

local function line(key: string, spans: { Span | string }, props: { [string]: any }?): Node
	local p: { [string]: any } = { key = key, spans = spans, lines = 1 }
	for name, value in props or {} do
		p[name] = value
	end
	return ui.node("text", p)
end

local function age(now: number, since: number?): string
	if since == nil then
		return ""
	end
	local minutes = math.max(0, now - since) // 60
	if minutes < 1 then
		return "now"
	elseif minutes < 60 then
		return string.format("%dm", minutes)
	elseif minutes < 1440 then
		return string.format("%dh", minutes // 60)
	end
	return string.format("%dd", minutes // 1440)
end

local function age_text(now: number, since: number?): Node
	return line("age", { ui.span(age(now, since), "muted mono") }, { shrink = 0, wrap = "none" })
end

local function initials(name: string): string
	local first, second = string.match(name, "^%W*(%w)%w*%W+(%w)")
	if first ~= nil and second ~= nil then
		return string.upper(first .. second)
	end
	return string.upper(string.sub(name, 1, 2))
end

local function mark(name: string, size: string): Node
	return ui.node("avatar", {
		key = "mark",
		variant = "square",
		text = initials(name),
		seed = name,
		title = name,
		size = size,
		shrink = 0,
	})
end

local function tag_of(epic: types.Epic, chat: types.Chat): string?
	return if chat.key == epic.lead then "Lead" else chat.tag
end

local function name_spans(tag: string?, chat: types.Chat, token: string): { Span | string }
	local spans: { Span | string } = {}
	if tag ~= nil then
		table.insert(spans, ui.span(tag .. "  ", "strong"))
	end
	table.insert(spans, ui.span(chat.title, token))
	return spans
end

local function needs_card(epic: types.Epic, chat: types.Chat, now: number): Node
	local about: { Span | string } = {}
	local word = NEEDS_WORD[chat.state]
	if word ~= nil then
		table.insert(about, ui.span(word .. "  ", if chat.state == "failed" then "error" else "pending"))
	end
	local tag = tag_of(epic, chat)
	table.insert(about, ui.span(if tag ~= nil then tag .. ": " .. chat.title else chat.title, "muted"))
	return ui.node("card", {
		key = chat.key,
		role = role("need"),
		tone = NEEDS_TONE[chat.state],
		actions = { click = "chat" },
	}, {
		ui.node("row", { key = "head", gap = "md" }, {
			mark(epic.name, "md"),
			line("epic", { ui.span(epic.name, "strong") }, { grow = 1 }),
			age_text(now, chat.since),
		}),
		ui.node("text", { key = "ask", role = role("ask"), text = chat.text or chat.title, lines = 4 }),
		line("about", about),
	})
end

local function helper_row(agent: types.Agent): Node
	return ui.node("row", { key = agent.name, gap = "sm" }, {
		ui.node("icon", { key = "icon", name = "corner-down-right", tone = "muted", shrink = 0 }),
		line("text", {
			ui.span(agent.name, "muted"),
			ui.span(if agent.text ~= nil then "  " .. agent.text else "", "dim"),
		}, { grow = 1 }),
	})
end

local function helpers(chat: types.Chat): { Node }
	local count = #chat.agents
	local shown = if count > MAX_HELPERS then MAX_HELPERS - 1 else count
	local rows: { Node } = {}
	for index = 1, shown do
		table.insert(rows, helper_row(chat.agents[index]))
	end
	if count > shown then
		table.insert(rows, line("more", { ui.span(string.format("%d more helpers", count - shown), "dim") }))
	end
	return rows
end

local function doing(chat: types.Chat): { Span | string }
	if chat.state == "idle" then
		return { ui.span("Finished  ", "strong"), ui.span(chat.text or "", "muted") }
	elseif chat.state == "stopped" then
		return { ui.span("Stopped by you  ", "strong"), ui.span(chat.text or "", "muted") }
	elseif chat.state == "starting" then
		return { ui.span("Starting", "muted") }
	elseif NEEDS[chat.state] then
		return { ui.span("Waiting for you", "pending") }
	end
	return { chat.text or "Working" }
end

local function chat_row(epic: types.Epic, chat: types.Chat, now: number): Node
	return ui.node("row", { key = chat.key, role = role("row"), gap = "md", align = "start", actions = { click = "chat" } }, {
		ui.node("el", { key = "dot", role = role("dot-" .. (if chat.state == "working" then "on" else "off")), shrink = 0 }),
		ui.node("col", { key = "body", gap = "xs", grow = 1 }, {
			ui.node("row", { key = "top", gap = "md" }, {
				line("name", name_spans(tag_of(epic, chat), chat, "muted"), { grow = 1 }),
				age_text(now, chat.since),
			}),
			ui.node("text", { key = "doing", role = role("doing"), spans = doing(chat), lines = 2 }),
			ui.node("col", { key = "helpers", gap = "xs" }, helpers(chat)),
		}),
	})
end

local function pr_row(pr: types.Pr): Node
	local word = PR_WORD[pr.state]
	return ui.node("row", { key = pr.key, role = role("row"), gap = "md", actions = { click = "pr" } }, {
		ui.node("icon", { key = "icon", name = "merge", tone = "muted", shrink = 0 }),
		ui.node("col", { key = "body", gap = "xs", grow = 1 }, {
			line("title", { ui.span(pr.title) }),
			line("state", { ui.span("#" .. pr.number .. "  ", "muted mono"), ui.span(word[1], word[2]) }),
		}),
	})
end

local function summary(epic: types.Epic): { Span | string }
	local working, needs, turn, stopped = 0, 0, 0, 0
	for _, chat in epic.chats do
		if NEEDS[chat.state] then
			needs += 1
		elseif chat.state == "idle" then
			turn += 1
		elseif chat.state == "stopped" then
			stopped += 1
		else
			working += 1
		end
	end
	local spans: { Span | string } = {}
	local function add(count: number, words: string, token: string)
		if count > 0 then
			table.insert(spans, ui.span(string.format("%s%d %s", if #spans > 0 then "   " else "", count, words), token))
		end
	end
	add(needs, if needs == 1 then "needs you" else "need you", "pending")
	add(working, "working", "muted")
	add(turn, "finished", "muted")
	add(stopped, "stopped", "muted")
	return spans
end

local function lead_button(epic: types.Epic, started: number?, now: number): Node
	return ui.button("Start lead", {
		key = "lead-" .. epic.key,
		role = role("start"),
		busy = started ~= nil and now - started < STARTING_S,
		aria = "Start a lead for " .. epic.name,
		shrink = 0,
		actions = { click = "lead" },
	})
end

local function task_rows(tasks: { string }): Node
	local lines: { Node } = { line("label", { ui.span("To do", "muted") }) }
	for index, task in tasks do
		table.insert(lines, ui.node("text", { key = "task-" .. index, role = role("doing"), text = task, lines = 2 }))
	end
	return ui.node("row", { key = "tasks", role = role("tasks"), gap = "md", align = "start" }, {
		ui.node("icon", { key = "icon", name = "list", tone = "muted", shrink = 0 }),
		ui.node("col", { key = "lines", gap = "xs", grow = 1 }, lines),
	})
end

local function epic_block(epic: types.Epic, started: number?, now: number): Node
	local head: { Node } = {
		mark(epic.name, "lg"),
		ui.node("col", { key = "names", grow = 1 }, {
			ui.node("text", { key = "name", role = role("name"), text = epic.name, lines = 1 }),
			line("summary", summary(epic)),
		}),
	}
	if epic.lead == nil then
		table.insert(head, lead_button(epic, started, now))
	end
	local rows: { Node } = { ui.node("row", { key = "head", role = role("head"), gap = "md" }, head) }
	for _, chat in epic.chats do
		if not NEEDS[chat.state] or #chat.agents > 0 then
			table.insert(rows, chat_row(epic, chat, now))
		end
	end
	if #epic.tasks > 0 then
		table.insert(rows, task_rows(epic.tasks))
	end
	for _, pr in epic.prs do
		table.insert(rows, pr_row(pr))
	end
	return ui.node("col", { key = epic.key, role = role("epic") }, rows)
end

local function needs_section(board: types.Board, columns: number): Node?
	local waiting: { { epic: types.Epic, chat: types.Chat } } = {}
	for _, epic in board.epics do
		for _, chat in epic.chats do
			if NEEDS[chat.state] then
				table.insert(waiting, { epic = epic, chat = chat })
			end
		end
	end
	if #waiting == 0 then
		return nil
	end
	table.sort(waiting, function(a, b): boolean
		local left, right = a.chat.since or board.now, b.chat.since or board.now
		if left == right then
			return a.chat.key < b.chat.key
		end
		return left < right
	end)
	local cards: { Node } = {}
	for _, item in waiting do
		table.insert(cards, needs_card(item.epic, item.chat, board.now))
	end
	return ui.node("col", { key = "needs", gap = "md" }, {
		ui.node("text", { key = "title", role = role("name"), text = "Needs you" }),
		ui.node("col", { key = "cards", role = role("cards") }, { grid("grid", columns, cards) }),
	})
end

local function other_prs(board: types.Board): { Node }
	local blocks: { Node } = {}
	for _, group in board.other_prs do
		local rows: { Node } = {
			line("title", { ui.span("Other pull requests  ", "strong"), ui.span(group.repo, "muted") }),
		}
		for _, pr in group.prs do
			table.insert(rows, pr_row(pr))
		end
		table.insert(blocks, ui.node("col", { key = group.key, role = role("epic") }, rows))
	end
	return blocks
end

local function notice(key: string, title: string, detail: string?): Node
	return ui.node("empty", {
		key = key,
		variant = "inline",
		icon = "warn",
		tone = "warning",
		title = title,
		text = detail,
	})
end

local function page(state: types.State, board: types.Board, columns: number): { Node }
	local blocks: { Node } = {}
	if state.error ~= nil then
		table.insert(blocks, notice("stale", "This board stopped updating", state.error))
	end
	if #board.epics == 0 and #board.other_prs == 0 then
		table.insert(blocks, ui.node("empty", { key = "none", icon = "agent", title = "No chats running" }))
	end
	local needs = needs_section(board, columns)
	if needs ~= nil then
		table.insert(blocks, needs)
	end
	local groups: { Node } = {}
	for _, epic in board.epics do
		table.insert(groups, epic_block(epic, state.starting[epic.name], board.now))
	end
	for _, block in other_prs(board) do
		table.insert(groups, block)
	end
	table.insert(blocks, ui.node("col", { key = "epics", role = role("epics") }, { grid("grid", columns, groups) }))
	if board.prs_error ~= nil then
		table.insert(blocks, notice("prs", board.prs_error))
	end
	return blocks
end

return function(state: types.State, cx: BlockCx): BlockView
	local blocks: { Node }
	if state.board ~= nil then
		blocks = page(state, state.board, math.clamp(cx.cols // COLUMN_CELLS, 1, MAX_COLUMNS))
	elseif state.error ~= nil then
		blocks = { ui.node("empty", { key = "error", tone = "error", title = "Can't read your chats", text = state.error }) }
	else
		blocks = { ui.node("skeleton", { key = "loading", shape = "rows", rows = 5, aria = "Loading your chats" }) }
	end
	return { main = ui.node("col", { key = "page" }, blocks) }
end
