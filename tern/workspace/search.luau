--!strict
local rail = require("./rail")
local nav = require("./nav")
local runner = require("./runner")

type Target = { pane: number, title: string, folder: string }
type Hit = { pane: number, title: string, role: string, snippet: string }
export type Scan = { target: Target, messages: { AgentMessage }, index: number, hits: { Hit }, total: number }

local PER_AGENT = 3
local SNIPPET_CHARS = 90
local WINDOW_BYTES = 240
local SLICE_SECONDS = 0.015
local SCAN_MESSAGES = 200
local CATALOG_MESSAGES = 40
local CATALOG_CHARS = 300
local MIN_QUERY_CHARS = 2
local FIND_TIMEOUT_MS = 60000
local FIND_RESULTS = 5
local STDERR_CHARS = 200
local MODEL = "@tiny"
local SYSTEM_PROMPT = "You match a description to one of the numbered chats you are given. "
	.. "Use only the text you are given. Answer with a JSON array and nothing else: at most "
	.. FIND_RESULTS
	.. ' objects {"n": <chat number>, "why": "<under 12 words>"}, best match first. '
	.. "Answer [] when no chat fits."
local USER_PROMPT = "Return the JSON array for the description and chats above."

local search = {}
local finding = false

local function squash(text: string): string
	local collapsed = string.gsub(text, "%s+", " ")
	return collapsed
end

local function continuation(text: string, at: number): boolean
	local byte = string.byte(text, at)
	return byte ~= nil and byte >= 0x80 and byte < 0xC0
end

function search.snippet(text: string, at: number, length: number): string
	local start = math.max(1, at - (SNIPPET_CHARS - length) // 2)
	local stop = math.min(#text, start + SNIPPET_CHARS - 1)
	while continuation(text, start) do
		start += 1
	end
	while continuation(text, stop + 1) do
		stop -= 1
	end
	local cut = string.sub(text, start, stop)
	if start > 1 then
		cut = "…" .. cut
	end
	if stop < #text then
		cut ..= "…"
	end
	return cut
end

local function clip(text: string, chars: number): string
	local flat = squash(string.sub(text, 1, chars * 8))
	local cut = utf8.offset(flat, chars + 1)
	if cut == nil then
		return flat
	end
	return string.sub(flat, 1, cut - 1)
end

local function targets(): { Target }
	local list: { Target } = {}
	local last = rail.state.last
	local built = rail.state.rail
	if last == nil or built == nil then
		return list
	end
	local folders: { [string]: string } = {}
	for _, group in built.groups do
		for _, item in group.items do
			folders[item.id] = group.name
		end
	end
	local connected: { [number]: boolean } = {}
	for _, session in last.sessions do
		for _, tab in session.tabs do
			connected[tab.id] = session.link == "ok"
		end
	end
	for _, agent in last.agents do
		if connected[agent.tab] then
			table.insert(list, { pane = agent.pane, title = agent.title, folder = folders["a" .. agent.pane] or "" })
		end
	end
	return list
end

local function each(cx: WindowCx, list: { Target }, index: number, visit: (WindowCx, Target) -> (), done: (WindowCx) -> ())
	local target = list[index]
	if target == nil then
		done(cx)
		return
	end
	visit(cx, target)
	tern.timer(0, function(next_cx: WindowCx?)
		if next_cx ~= nil then
			each(next_cx, list, index + 1, visit, done)
		end
	end)
end

local function go(cx: WindowCx, items: { PickItem }, placeholder: string)
	cx:pick({ items = items, placeholder = placeholder, action = "go" })
		:next(function(choice: PickItem?, _err: string?, picked: WindowCx?)
			if choice ~= nil and picked ~= nil then
				nav.open_item(picked, "a" .. choice.pane)
				rail.sync(picked)
			end
		end)
end

function search.begin(target: Target, messages: { AgentMessage }): Scan
	return { target = target, messages = messages, index = #messages, hits = {}, total = 0 }
end

function search.scan(scan: Scan, needle: string, deadline: number): boolean
	local target, hits = scan.target, scan.hits
	while scan.index >= 1 do
		if os.clock() >= deadline then
			return false
		end
		local message = scan.messages[scan.index]
		scan.index -= 1
		local text = message.text
		local found = string.find(string.lower(text), needle, 1, true)
		if found ~= nil then
			scan.total += 1
			if #hits < PER_AGENT then
				local from = math.max(1, found - WINDOW_BYTES)
				local to = math.min(#text, found + #needle + WINDOW_BYTES)
				while continuation(text, from) do
					from += 1
				end
				while continuation(text, to + 1) do
					to -= 1
				end
				local flat = squash(string.sub(text, from, to))
				local at = string.find(string.lower(flat), needle, 1, true) or 1
				local snippet = search.snippet(flat, at, #needle)
				if from > 1 and string.sub(snippet, 1, #"…") ~= "…" then
					snippet = "…" .. snippet
				end
				if to < #text and string.sub(snippet, -#"…") ~= "…" then
					snippet ..= "…"
				end
				table.insert(hits, {
					pane = target.pane,
					title = target.title,
					role = if message.role == "user" then "you" else "agent",
					snippet = snippet,
				})
			end
		end
	end
	return true
end

function search.text(cx: WindowCx)
	cx:prompt({ placeholder = "Search every open chat" }):next(function(query: string?, _err: string?, asked: WindowCx?)
		if query == nil or asked == nil then
			return
		end
		if #query < MIN_QUERY_CHARS then
			asked:toast("info", "Type at least " .. MIN_QUERY_CHARS .. " characters to search")
			return
		end
		local needle = string.lower(query)
		local items: { PickItem } = {}
		local matches, chats = 0, 0
		local list = targets()
		local position = 1
		local scan: Scan? = nil
		local function step(at: WindowCx)
			local running = scan
			if running == nil then
				local target = list[position]
				if target == nil then
					if #items == 0 then
						at:toast("info", 'No chat mentions "' .. query .. '"')
						return
					end
					local counted = matches .. (if matches == 1 then " match in " else " matches in ")
					go(at, items, counted .. chats .. (if chats == 1 then " chat" else " chats") .. ' for "' .. query .. '"')
					return
				end
				scan = search.begin(target, at.agents:transcript(target.pane, { last = SCAN_MESSAGES }))
			elseif search.scan(running, needle, os.clock() + SLICE_SECONDS) then
				if running.total > 0 then
					matches += running.total
					chats += 1
				end
				for _, hit in running.hits do
					table.insert(items, { label = hit.snippet, detail = hit.role, group = hit.title, pane = hit.pane })
				end
				scan = nil
				position += 1
			end
			tern.timer(0, function(next_cx: WindowCx?)
				if next_cx ~= nil then
					step(next_cx)
				end
			end)
		end
		step(asked)
	end)
end

function search.entry(number: number, target: Target, messages: { AgentMessage }): string
	local first: string? = nil
	local final: string? = nil
	for _, message in messages do
		if message.role == "user" and first == nil then
			first = message.text
		elseif message.role == "assistant" then
			final = message.text
		end
	end
	local lines: { string } = { "[" .. number .. "] " .. target.title .. " (folder: " .. target.folder .. ")" }
	if first ~= nil then
		table.insert(lines, "first request: " .. clip(first, CATALOG_CHARS))
	end
	if final ~= nil then
		table.insert(lines, "latest reply: " .. clip(final, CATALOG_CHARS))
	end
	return table.concat(lines, "\n")
end

function search.ranked(stdout: string, list: { Target }): { PickItem }?
	local from = string.find(stdout, "[", 1, true)
	local to: number? = nil
	for at = #stdout, 1, -1 do
		if string.sub(stdout, at, at) == "]" then
			to = at
			break
		end
	end
	if from == nil or to == nil or to < from then
		return nil
	end
	local decoded: any = nil
	local ok = pcall(function()
		decoded = tern.json.decode(string.sub(stdout, from, to))
	end)
	if not ok or type(decoded) ~= "table" then
		return nil
	end
	local items: { PickItem } = {}
	for _, row in decoded do
		local target = if type(row) == "table" and type(row.n) == "number" then list[row.n] else nil
		if target ~= nil and #items < FIND_RESULTS then
			table.insert(items, {
				label = target.title,
				detail = if type(row.why) == "string" then row.why else nil,
				group = target.folder,
				pane = target.pane,
			})
		end
	end
	return items
end

local function failed(cx: WindowCx, reason: string, detail: string?)
	finding = false
	cx:toast("error", reason, if detail then string.sub(squash(detail), 1, STDERR_CHARS) else nil)
end

function search.describe(cx: WindowCx)
	if finding then
		cx:toast("info", "Still searching for the last description")
		return
	end
	cx:prompt({ placeholder = "Describe the chat you are looking for" })
		:next(function(wanted: string?, _err: string?, asked: WindowCx?)
			if wanted == nil or wanted == "" or asked == nil then
				return
			end
			if finding then
				return
			end
			finding = true
			asked:toast("info", "Searching…")
			local list = targets()
			local entries: { string } = {}
			each(asked, list, 1, function(at: WindowCx, target: Target)
				local messages = at.agents:transcript(target.pane, { last = CATALOG_MESSAGES })
				table.insert(entries, search.entry(#entries + 1, target, messages))
			end, function(done: WindowCx)
				local stdin = "Description:\n" .. wanted .. "\n\nChats:\n" .. table.concat(entries, "\n\n") .. "\n"
				local failure: string? = nil
				local ok = xpcall(function()
					tern.process.run(runner.command("advisor.py", { MODEL, SYSTEM_PROMPT, USER_PROMPT }), {
						stdin = stdin,
						timeout_ms = FIND_TIMEOUT_MS,
					}, function(result: ProcessResult, next_cx: WindowCx?)
						if next_cx == nil then
							finding = false
							return
						end
						if result.timed_out then
							failed(next_cx, "The search timed out")
							return
						elseif result.status ~= 0 then
							failed(next_cx, "The search failed", result.stderr)
							return
						end
						local items = search.ranked(result.stdout, list)
						if items == nil then
							failed(next_cx, "The search gave no usable answer", result.stdout)
							return
						end
						finding = false
						if #items == 0 then
							next_cx:toast("info", "No open chat fits that description")
							return
						end
						go(next_cx, items, 'Chats that fit "' .. clip(wanted, 60) .. '"')
					end)
				end, function(e)
					failure = tostring(e)
				end)
				if not ok then
					failed(done, "Could not start the search", failure)
				end
			end)
		end)
end

function search.setup()
	tern.command({ id = "search_agents", title = "Search every open chat", icon = "workspace-rail", run = search.text })
	tern.command({ id = "find_agent", title = "Find a chat from a description", icon = "workspace-rail", run = search.describe })
end

return search
