--!strict
local store = require("./store")
local pick = require("../pick")

export type Receiver = "omp" | "program"
export type Done = (cx: WindowCx, ids: { [string]: boolean }) -> ()

local PASTE_CONFIRM_MS = 500
local DOCK_NODES = 5000
local DOCK_CHARS = 64000
local TRANSCRIPT_MESSAGES = 200
local MIN_MATCH_CHARS = 12
local AGENT_PROGRAMS: { [string]: boolean } = {
	omp = true,
	claude = true,
	codex = true,
	opencode = true,
	gemini = true,
	aider = true,
}

local SHELLS: { [string]: boolean } = {
	sh = true,
	bash = true,
	zsh = true,
	fish = true,
	dash = true,
	nu = true,
	pwsh = true,
	["pwsh.exe"] = true,
	["powershell.exe"] = true,
	["cmd.exe"] = true,
}

local deliver = {}

local function program_name(command: string?): string
	local word = string.match(command or "", "^%s*(%S+)") or ""
	local name = string.match(word, "([^/\\]+)$") or ""
	return (string.gsub(name, "^%-", ""))
end

local function at_shell(info: PaneInfo): boolean
	return info.at_prompt == true or (info.running == nil and SHELLS[program_name(info.program)] == true)
end

function deliver.is_omp(cx: WindowCx, pane: PaneInfo): boolean
	if pane.kind ~= "agent" or pane.exited ~= nil then
		return false
	end
	local surface = cx.session:surface(pane.pane, { depth = 1 })
	return type(surface) == "table" and surface.surface.role == "omp.session"
end

local function runs_agent(info: PaneInfo): boolean
	return info.kind == "agent"
		or AGENT_PROGRAMS[program_name(info.program)] == true
		or AGENT_PROGRAMS[program_name(if info.running then info.running.line else nil)] == true
end

function deliver.receiver(cx: WindowCx, pane: number): Receiver?
	local info = cx.session:pane(pane)
	if info == nil or info.exited ~= nil or (info.kind ~= "terminal" and info.kind ~= "agent") then
		return nil
	end
	if deliver.is_omp(cx, info) then
		return "omp"
	end
	if at_shell(info) or not runs_agent(info) then
		return nil
	end
	return "program"
end

local function agents(cx: WindowCx): { PaneInfo }
	local found: { PaneInfo } = {}
	for _, info in cx.session:panes() do
		if deliver.receiver(cx, info.pane) ~= nil then
			found[#found + 1] = info
		end
	end
	return found
end

local function in_tab(list: { PaneInfo }, tab: number?): { PaneInfo }
	local found: { PaneInfo } = {}
	for _, info in list do
		if tab ~= nil and info.tab == tab then
			found[#found + 1] = info
		end
	end
	return found
end

function deliver.title(cx: WindowCx, pane: number): string
	local info = cx.session:pane(pane)
	if info ~= nil and string.find(info.title, "%S") ~= nil then
		return info.title
	end
	return cx.sessions:current().name .. " · " .. cx.hosts:current().name
end

function deliver.describe(cx: WindowCx, origin: number): (string, boolean)
	if deliver.receiver(cx, origin) ~= nil then
		return deliver.title(cx, origin), true
	end
	local near = in_tab(agents(cx), cx.session:tab_of(origin))
	if #near == 1 then
		return deliver.title(cx, near[1].pane), true
	end
	return deliver.title(cx, origin), false
end

function deliver.choose(cx: WindowCx, tab: number?, chosen: (cx: WindowCx, pane: number) -> ())
	local all = agents(cx)
	local near = in_tab(all, tab)
	if #near == 1 then
		chosen(cx, near[1].pane)
		return
	end
	local offered: { PaneInfo } = if #near > 0 then near else all
	if #offered == 0 then
		cx:toast("info", "No agent to send to", "Start one, then try again")
		return
	end
	local items: { PickItem } = {}
	for _, info in offered do
		items[#items + 1] = { label = deliver.title(cx, info.pane), detail = info.cwd, pane = info.pane }
	end
	cx:pick({ placeholder = "Which agent?", items = items }):next(function(item: PickItem?, _err: string?, picked: WindowCx?)
		if item ~= nil and picked ~= nil then
			chosen(picked, item.pane)
		end
	end)
end

function deliver.format(comments: { store.Comment }): string
	local blocks: { string } = {}
	for index, comment in comments do
		local marker = tostring(index) .. ". "
		local indent = string.rep(" ", #marker)
		local quoted: { string } = {}
		for _, line in store.lines(comment.quote) do
			quoted[#quoted + 1] = "> " .. line
		end
		local note = string.gsub(comment.note, "\n", "\n" .. indent)
		blocks[#blocks + 1] = marker .. table.concat(quoted, "\n" .. indent) .. "\n\n" .. indent .. note
	end
	return (string.gsub(table.concat(blocks, "\n\n"), "[^%C\n\t]", ""))
end

local function normalize(text: string): string
	return (string.gsub(text, "[%s%*_`#>|]", ""))
end

local function quote_matches(quote: string, texts: { string }): boolean
	local needle = normalize(quote)
	local length = utf8.len(needle) or 0
	return length >= MIN_MATCH_CHARS and string.find(normalize(table.concat(texts, "\n")), needle, 1, true) ~= nil
end

local function belongs(cx: WindowCx, target: number, comment: store.Comment, texts: { string }): boolean
	if comment.origin ~= target then
		return false
	end
	if comment.ref ~= nil then
		return true
	end
	local first = comment.ranges[1]
	if first ~= nil then
		local node = cx.session:surface(target, { root = first.node, depth = 1 })
		return type(node) == "table" and node.main ~= nil
	end
	return quote_matches(comment.quote, texts) or pick.holds(cx, comment)
end

local function unmatched(cx: WindowCx, target: number, comments: { store.Comment }): boolean
	local texts: { string } = {}
	for _, message in cx.agents:transcript(target, { last = TRANSCRIPT_MESSAGES }) do
		texts[#texts + 1] = message.text
	end
	for _, comment in comments do
		if
			(comment.origin == target or cx.session:pane(comment.origin) == nil)
			and not belongs(cx, target, comment, texts)
		then
			return true
		end
	end
	return false
end

local function editor_has(node: TspNode, text: string): boolean
	if node.k == "editor" and node.p and type(node.p.text) == "string" then
		return string.find(node.p.text, text, 1, true) ~= nil
	end
	if node.c then
		for _, child in node.c do
			if editor_has(child, text) then
				return true
			end
		end
	end
	return false
end

local function ids_of(comments: { store.Comment }): { [string]: boolean }
	local ids: { [string]: boolean } = {}
	for _, comment in comments do
		ids[comment.id] = true
	end
	return ids
end

local function to_chat(cx: WindowCx, pane: number, comments: { store.Comment }, send: boolean, done: Done)
	local info = cx.session:pane(pane)
	if info == nil or cx.session:focused() ~= pane or not deliver.is_omp(cx, info) then
		cx:toast("error", "Target changed", "Comments kept. Focus the chat and try again.")
		return
	end
	local text = deliver.format(comments)
	local count = store.count_text(#comments)
	if send then
		local status = cx.agents:try_ask(pane, text).status
		if status == "accepted" then
			done(cx, ids_of(comments))
			cx:toast("success", "Sent " .. count)
		elseif status == "queued" then
			done(cx, ids_of(comments))
			cx:toast("info", "Queued " .. count, "The chat sends them when it is ready")
		elseif status == "busy" then
			cx:toast("error", "Comments kept", "That chat already has a prompt waiting")
		else
			cx:toast("error", "Comments kept", "That chat has ended")
		end
		return
	end
	cx:copy(text)
	cx:action("paste")
	tern.timer(PASTE_CONFIRM_MS, function(next_cx: WindowCx?)
		if next_cx == nil then
			return
		end
		local current = next_cx.session:pane(pane)
		if current and deliver.is_omp(next_cx, current) then
			local dock = next_cx.session:surface(pane, { root = "dock", nodes = DOCK_NODES, max_chars = DOCK_CHARS })
			if type(dock) == "table" and dock.main and editor_has(dock.main, text) then
				done(next_cx, ids_of(comments))
				next_cx:toast("success", "Pasted " .. count)
				return
			end
		end
		next_cx:toast("info", "Couldn't confirm the paste", "Comments kept. Check the prompt.")
	end)
end

local function to_program(cx: WindowCx, pane: number, comments: { store.Comment }, send: boolean, done: Done)
	cx:run(pane, "\27[200~" .. deliver.format(comments) .. "\27[201~" .. (if send then "\r" else ""))
	done(cx, ids_of(comments))
	cx:toast("success", (if send then "Sent " else "Pasted ") .. store.count_text(#comments))
end

local function deliver_to(cx: WindowCx, pane: number, comments: { store.Comment }, send: boolean, done: Done)
	local receiver = deliver.receiver(cx, pane)
	if receiver == nil then
		cx:toast("error", "That agent is gone", "Comments kept")
		return
	end
	if cx.session:focused() ~= pane then
		cx.layout:focus(pane)
	end
	if receiver == "program" then
		to_program(cx, pane, comments, send, done)
		return
	end
	if not unmatched(cx, pane, comments) then
		to_chat(cx, pane, comments, send, done)
		return
	end
	local verb = if send then "Send" else "Paste"
	cx:pick({
		placeholder = "Can't match these comments to this chat",
		items = {
			{ label = "Keep pending", act = "cancel" },
			{ label = `{verb} {store.count_text(#comments)} to {deliver.title(cx, pane)}`, act = "confirm" },
		},
	}):next(function(choice: PickItem?, _err: string?, picked: WindowCx?)
		if choice and choice.act == "confirm" and picked then
			to_chat(picked, pane, comments, send, done)
		end
	end)
end

function deliver.comments(cx: WindowCx, origin: number, send: boolean, done: Done)
	local comments = store.for_target(cx, store.load(), origin)
	if #comments == 0 then
		cx:toast("info", "No pending comments here")
		return
	end
	if deliver.receiver(cx, origin) ~= nil then
		deliver_to(cx, origin, comments, send, done)
		return
	end
	deliver.choose(cx, cx.session:tab_of(origin), function(chosen_cx: WindowCx, pane: number)
		deliver_to(chosen_cx, pane, comments, send, done)
	end)
end

return deliver
