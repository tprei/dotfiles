--!strict
local snapshot = require("./snapshot")
local pick = require("./pick")

local COMMENTS_KEY = "comments"
local MODAL_ID = "ws-notes"
local CLIP_CHARS = 8000
local TRANSCRIPT_MESSAGES = 200
local MIN_MATCH_CHARS = 12
local PASTE_CONFIRM_MS = 500
local ADVISOR_TIMEOUT_MS = 135000
local STDERR_CHARS = 200
local CAN_ADVISE = tern.runtime.os ~= "ios"

type Comment = {
	id: string,
	quote: string,
	note: string,
	origin: number,
	title: string,
	nodes: { string },
	probe: string,
}

type Quote = {
	origin: number,
	title: string,
	quote: string,
	clipped: boolean,
	nodes: { string },
	probe: string,
}

type CommentRow = {
	id: string,
	quote: string,
	note: string,
	source: string,
	here: boolean,
}

type ReviewModel = {
	view: "review",
	target: string?,
	comments: { CommentRow },
	busy: boolean,
	keys: { [string]: string },
}

type ComposeModel = {
	view: "compose",
	quote: string,
	source: string,
	clipped: boolean,
	advisor: boolean,
	busy: boolean,
}

type Modal = ReviewModel | ComposeModel

type ModalEvent = { ev: string, value: string }

type MountedView = { view: "review" } | { view: "compose", quote: Quote }

local notes = {}

local listeners: { (cx: WindowCx) -> () } = {}
local comment_serial = 0
local advising = false
local mounted: MountedView? = nil

local function trim(text: string): string
	return (string.gsub(text, "^%s*(.-)%s*$", "%1"))
end

local function lines_of(text: string): { string }
	local lines: { string } = {}
	for line in string.gmatch(text .. "\n", "(.-)\n") do
		lines[#lines + 1] = line
	end
	return lines
end

local function count_text(count: number): string
	if count == 1 then
		return "1 comment"
	end
	return tostring(count) .. " comments"
end

local function normalize(text: string): string
	return (string.gsub(text, "[%s%*_`#>|]", ""))
end

local function quote_matches(quote: string, texts: { string }): boolean
	local needle = normalize(quote)
	local length = utf8.len(needle) or 0
	return length >= MIN_MATCH_CHARS and string.find(normalize(table.concat(texts, "\n")), needle, 1, true) ~= nil
end

local function source_title(cx: WindowCx): string
	return cx.sessions:current().name .. " · " .. cx.hosts:current().name
end

local function is_omp(cx: WindowCx, pane: PaneInfo): boolean
	if pane.kind ~= "agent" or pane.exited ~= nil then
		return false
	end
	local surface = cx.session:surface(pane.pane, { depth = 1 })
	return type(surface) == "table" and surface.surface.role == "omp.session"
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

local function format_comments(comments: { Comment }): string
	local blocks: { string } = {}
	for index, comment in comments do
		local marker = tostring(index) .. ". "
		local indent = string.rep(" ", #marker)
		local quoted: { string } = {}
		for _, line in lines_of(comment.quote) do
			quoted[#quoted + 1] = "> " .. line
		end
		local note = string.gsub(comment.note, "\n", "\n" .. indent)
		blocks[#blocks + 1] = marker .. table.concat(quoted, "\n" .. indent) .. "\n\n" .. indent .. note
	end
	return table.concat(blocks, "\n\n")
end

local function decode_comments(value: any): { Comment }
	local decoded: { Comment } = {}
	if type(value) ~= "table" then
		return decoded
	end
	for _, entry in value do
		if type(entry) == "table" and type(entry.id) == "string" and type(entry.quote) == "string" and type(entry.note) == "string" and type(entry.origin) == "number" and type(entry.title) == "string" then
			local nodes: { string } = {}
			if type(entry.nodes) == "table" then
				for _, id in entry.nodes do
					if type(id) == "string" then
						nodes[#nodes + 1] = id
					end
				end
			end
			decoded[#decoded + 1] = {
				id = entry.id,
				quote = entry.quote,
				note = entry.note,
				origin = entry.origin,
				title = entry.title,
				nodes = nodes,
				probe = if type(entry.probe) == "string" then entry.probe else "",
			}
		end
	end
	return decoded
end

local function load_comments(): { Comment }
	return decode_comments(tern.kv.get(COMMENTS_KEY))
end

local function new_comment_id(): string
	comment_serial += 1
	return string.format("%.3f-%d", tern.now(), comment_serial)
end

local function transcript_texts(cx: WindowCx, pane: number): { string }
	local texts: { string } = {}
	for _, message in cx.agents:transcript(pane, { last = TRANSCRIPT_MESSAGES }) do
		texts[#texts + 1] = message.text
	end
	return texts
end

local function belongs(cx: WindowCx, comment: Comment, texts: { string }): boolean
	return quote_matches(comment.quote, texts)
		or pick.holds(cx, { origin = comment.origin, nodes = comment.nodes, probe = comment.probe })
end

local function mark(cx: WindowCx)
	local marks: { pick.Mark } = {}
	for _, comment in load_comments() do
		marks[#marks + 1] = { origin = comment.origin, nodes = comment.nodes, probe = comment.probe }
	end
	pick.mark(cx, marks)
end

local function review_model(cx: WindowCx): ReviewModel
	local focused = cx.session:pane("@focused")
	local chat = if focused ~= nil and is_omp(cx, focused) then focused else nil
	local texts: { string } = if chat ~= nil then transcript_texts(cx, chat.pane) else {}
	local rows: { CommentRow } = {}
	for _, comment in load_comments() do
		rows[#rows + 1] = {
			id = comment.id,
			quote = comment.quote,
			note = comment.note,
			source = comment.title,
			here = chat ~= nil and comment.origin == chat.pane and belongs(cx, comment, texts),
		}
	end
	return {
		view = "review",
		target = if chat ~= nil then source_title(cx) else nil,
		comments = rows,
		busy = advising,
		keys = snapshot.keys(cx),
	}
end

local function compose_model(quote: Quote): ComposeModel
	return {
		view = "compose",
		quote = quote.quote,
		source = quote.title,
		clipped = quote.clipped,
		advisor = CAN_ADVISE,
		busy = advising,
	}
end

local function refresh_view(cx: WindowCx)
	local current = mounted
	if current == nil then
		return
	end
	if current.view == "review" then
		tern.ui.update(MODAL_ID, review_model(cx))
	else
		tern.ui.update(MODAL_ID, compose_model(current.quote))
	end
end

local function store_comments(cx: WindowCx, comments: { Comment })
	tern.kv.set(COMMENTS_KEY, comments)
	refresh_view(cx)
	mark(cx)
	for _, listener in listeners do
		listener(cx)
	end
end

local function remove_comments(cx: WindowCx, ids: { [string]: boolean }): number
	local comments = load_comments()
	local kept: { Comment } = {}
	for _, comment in comments do
		if not ids[comment.id] then
			kept[#kept + 1] = comment
		end
	end
	store_comments(cx, kept)
	return #comments - #kept
end

local function edit_note(cx: WindowCx, value: string)
	local split = string.find(value, "\t", 1, true)
	if split == nil then
		return
	end
	local id = string.sub(value, 1, split - 1)
	local note = trim(string.sub(value, split + 1))
	if note == "" then
		cx:toast("info", "Comment not changed", "The note was empty")
		tern.ui.update(MODAL_ID, review_model(cx))
		return
	end
	local edited: { Comment } = {}
	local found = false
	for _, comment in load_comments() do
		if comment.id == id then
			found = true
			edited[#edited + 1] = {
				id = comment.id,
				quote = comment.quote,
				note = note,
				origin = comment.origin,
				title = comment.title,
				nodes = comment.nodes,
				probe = comment.probe,
			}
		else
			edited[#edited + 1] = comment
		end
	end
	if not found then
		cx:toast("info", "That comment is no longer pending")
		refresh_view(cx)
		return
	end
	tern.kv.set(COMMENTS_KEY, edited)
end

local function drop_note(cx: WindowCx, id: string)
	if remove_comments(cx, { [id] = true }) == 0 then
		cx:toast("info", "That comment is no longer pending")
		return
	end
	cx:toast("success", "Comment deleted")
end

local function save_note(cx: WindowCx, source: Quote, note: string)
	local comments = load_comments()
	comments[#comments + 1] = {
		id = new_comment_id(),
		quote = source.quote,
		note = note,
		origin = source.origin,
		title = source.title,
		nodes = source.nodes,
		probe = source.probe,
	}
	store_comments(cx, comments)
	cx:toast("success", "Comment saved", count_text(#comments) .. " pending · Alt+Shift+M to review")
end

local function advisor_command(): { string }
	local script = tern.plugin.dir .. "/advisor.py"
	local launch = 'PATH="$HOME/.local/bin:$HOME/.bun/bin:$PATH"; exec python3 "$1"'
	if tern.runtime.os == "windows" then
		local path = string.gsub(string.gsub(script, "\\", "/"), "^//%?/UNC/", "//")
		local distro, file = string.match(path, "^//wsl[^/]*/([^/]+)(/.*)$")
		if distro and file then
			return { "wsl.exe", "-d", distro, "--exec", "/bin/sh", "-lc", launch, "_", file }
		end
		return { "python3", script }
	end
	return { tern.getenv("SHELL") or "/bin/sh", "-lc", launch, "_", script }
end

local function clip_message(text: string): string
	local message = trim(text)
	local cut = utf8.offset(message, STDERR_CHARS + 1)
	if cut then
		return string.sub(message, 1, cut - 1)
	end
	return message
end

local function ask_advisor(cx: WindowCx, source: Quote, question: string): boolean
	if advising then
		cx:toast("info", "The advisor is still reviewing a quote")
		return false
	end
	local failure: string? = nil
	local ok = xpcall(function()
		tern.process.run(advisor_command(), {
			stdin = "Question:\n" .. question .. "\n\nQuoted text:\n" .. source.quote .. "\n",
			timeout_ms = ADVISOR_TIMEOUT_MS,
		}, function(result: ProcessResult, next_cx: WindowCx?)
			advising = false
			if next_cx == nil then
				return
			end
			local answer = trim(result.stdout)
			if result.timed_out then
				next_cx:toast("error", "Advisor timed out")
			elseif result.status ~= 0 or answer == "" then
				next_cx:toast("error", "Advisor failed", clip_message(result.stderr))
			else
				save_note(next_cx, source, answer)
				return
			end
			refresh_view(next_cx)
		end)
	end, function(e)
		failure = tostring(e)
	end)
	if not ok then
		cx:toast("error", "Couldn't start the advisor", failure)
		refresh_view(cx)
		return false
	end
	advising = true
	cx:toast("info", "Asking the advisor", "The reply will appear in pending comments")
	return true
end

local function delivery_problem(cx: WindowCx, target: PaneInfo, comments: { Comment }): string?
	for _, comment in comments do
		if comment.origin ~= target.pane then
			return "Includes comments from another pane"
		end
	end
	local texts = transcript_texts(cx, target.pane)
	for _, comment in comments do
		if not belongs(cx, comment, texts) then
			return "Can't match these comments to this chat"
		end
	end
	return nil
end

local function submit(cx: WindowCx, target: number, comments: { Comment }, send: boolean)
	local pane = cx.session:pane("@focused")
	if pane == nil or pane.pane ~= target or not is_omp(cx, pane) then
		cx:toast("error", "Target changed", "Comments kept. Focus OMP and try again.")
		return
	end
	local text = format_comments(comments)
	local ok, err = pcall(function()
		if send then
			cx.agents:ask(target, text)
		else
			cx:copy(text)
			cx:action("paste")
		end
	end)
	if not ok then
		cx:toast("error", "Comments kept", tostring(err))
		return
	end
	local done: { [string]: boolean } = {}
	for _, comment in comments do
		done[comment.id] = true
	end
	if send then
		remove_comments(cx, done)
		cx:toast("success", "Submitted " .. count_text(#comments))
		return
	end
	tern.timer(PASTE_CONFIRM_MS, function(next_cx: WindowCx?)
		if next_cx == nil then
			return
		end
		local current = next_cx.session:pane(target)
		if current and is_omp(next_cx, current) then
			local dock = next_cx.session:surface(target, { root = "dock" })
			if type(dock) == "table" and dock.main and editor_has(dock.main, text) then
				remove_comments(next_cx, done)
				next_cx:toast("success", "Pasted " .. count_text(#comments))
				return
			end
		end
		next_cx:toast("info", "Couldn't confirm the paste", "Comments kept. Check the OMP prompt.")
	end)
end

local function deliver(cx: WindowCx, comments: { Comment }, send: boolean)
	local pane = cx.session:pane("@focused")
	if pane == nil or not is_omp(cx, pane) then
		cx:toast("info", "Focus the OMP chat that should receive these comments", "Comments kept")
		return
	end
	local target = pane.pane
	local problem = delivery_problem(cx, pane, comments)
	if problem == nil then
		submit(cx, target, comments, send)
		return
	end
	local verb = if send then "Send" else "Paste"
	cx:pick({
		placeholder = problem,
		items = {
			{ label = "Keep pending", act = "cancel" },
			{ label = verb .. " " .. count_text(#comments) .. " to " .. source_title(cx), act = "confirm" },
		},
	}):next(function(choice, _, picked)
		if choice and choice.act == "confirm" and picked then
			submit(picked, target, comments, send)
		end
	end)
end

local function deliver_all(cx: WindowCx, send: boolean)
	local comments = load_comments()
	if #comments == 0 then
		cx:toast("info", "No pending comments")
		return
	end
	deliver(cx, comments, send)
end

local function on_closed(reason: "dismissed" | "detached" | "failed", detail: string?, cx: WindowCx)
	mounted = nil
	if reason == "failed" then
		cx:toast("error", "Comment window failed", detail)
	end
end

local function close_view()
	mounted = nil
	tern.ui.unmount(MODAL_ID)
end

pick.exclusive(function(_: WindowCx)
	close_view()
end)

local function mount_modal(cx: WindowCx, model: Modal, event: (ev: ModalEvent, cx: WindowCx) -> (), view: MountedView)
	pick.close()
	tern.ui.unmount(MODAL_ID)
	mounted = nil
	local spec: UiMount = {
		ui = "modal",
		slot = "overlay.modal",
		model = model,
		event = event,
		closed = on_closed,
	}
	local failure: string? = nil
	local ok = xpcall(function()
		tern.ui.mount(MODAL_ID, spec)
	end, function(e)
		failure = tostring(e)
	end)
	if not ok then
		cx:toast("error", "Couldn't open the comment window", failure)
		return
	end
	mounted = view
	tern.timer(0, function(next_cx: WindowCx?)
		if next_cx ~= nil and mounted == view then
			refresh_view(next_cx)
		end
	end)
end

local function review_event(ev: ModalEvent, cx: WindowCx)
	if ev.ev == "close" then
		close_view()
	elseif ev.ev == "edit" then
		edit_note(cx, ev.value)
	elseif ev.ev == "drop" then
		drop_note(cx, ev.value)
	elseif ev.ev == "paste" then
		close_view()
		deliver_all(cx, false)
	elseif ev.ev == "send" then
		close_view()
		deliver_all(cx, true)
	elseif ev.ev == "clear" then
		store_comments(cx, {})
	end
end

local function compose_event(cx: WindowCx, quote: Quote, ev: ModalEvent)
	if ev.ev == "close" then
		close_view()
	elseif ev.ev == "quote" then
		if string.find(ev.value, "%S") ~= nil then
			quote.quote = ev.value
		end
	elseif ev.ev == "save" then
		local note = trim(ev.value)
		if note == "" then
			cx:toast("info", "A blank comment wasn't saved")
			return
		end
		close_view()
		save_note(cx, quote, note)
	elseif ev.ev == "ask" then
		if not CAN_ADVISE then
			cx:toast("info", "The advisor needs desktop Tern")
			return
		end
		local question = trim(ev.value)
		if question == "" then
			cx:toast("info", "Write a question first")
			return
		end
		if ask_advisor(cx, quote, question) then
			close_view()
		end
	end
end

local function show_review(cx: WindowCx)
	mount_modal(cx, review_model(cx), review_event, { view = "review" })
end

local function show_compose(cx: WindowCx, quote: Quote)
	mount_modal(cx, compose_model(quote), function(ev, next_cx)
		compose_event(next_cx, quote, ev)
	end, { view = "compose", quote = quote })
end

local function selection_quote(cx: WindowCx, pane: PaneInfo): Quote?
	local selection = cx.session:selection(pane.pane, { max_chars = CLIP_CHARS })
	if selection == nil or string.find(selection.text, "%S") == nil then
		return nil
	end
	return {
		origin = pane.pane,
		title = source_title(cx),
		quote = selection.text,
		clipped = selection.chars_clipped == true,
		nodes = {},
		probe = "",
	}
end

local function picked_quote(cx: WindowCx, picked: pick.Picked): Quote
	local cut = utf8.offset(picked.text, CLIP_CHARS + 1)
	return {
		origin = picked.origin,
		title = source_title(cx),
		quote = if cut then string.sub(picked.text, 1, cut - 1) else picked.text,
		clipped = cut ~= nil,
		nodes = picked.nodes,
		probe = picked.probe,
	}
end

local function quote_focused(cx: WindowCx, verb: string): boolean
	local pane = cx.session:pane("@focused")
	if pane == nil then
		return false
	end
	local quote = selection_quote(cx, pane)
	if quote ~= nil then
		show_compose(cx, quote)
		return true
	end
	if not is_omp(cx, pane) then
		return false
	end
	local opened = pick.open(cx, pane.pane, verb, function(next_cx: WindowCx, picked: pick.Picked)
		show_compose(next_cx, picked_quote(next_cx, picked))
	end)
	if not opened then
		cx:toast("info", "Nothing to quote in this conversation yet")
	end
	return true
end

function notes.counts(): { [number]: number }
	local counts: { [number]: number } = {}
	for _, comment in load_comments() do
		counts[comment.origin] = (counts[comment.origin] or 0) + 1
	end
	return counts
end

function notes.total(): number
	return #load_comments()
end

function notes.review(cx: WindowCx)
	show_review(cx)
end

function notes.changed(fn: (cx: WindowCx) -> ())
	table.insert(listeners, fn)
end

function notes.mark(cx: WindowCx)
	mark(cx)
end

tern.command({
	id = "annotate",
	title = "Comment on the selection or a block of the conversation",
	run = function(cx: WindowCx)
		if not quote_focused(cx, "Comment") then
			cx:toast("info", "Select text in the pane first", "In an OMP conversation, pick a block instead")
		end
	end,
})

tern.command({
	id = "advisor",
	title = "Ask the advisor about the selection or a block of the conversation",
	run = function(cx: WindowCx)
		if not CAN_ADVISE then
			cx:toast("info", "The advisor needs desktop Tern")
			return
		end
		if not quote_focused(cx, "Ask the advisor") then
			cx:toast("info", "Focus an OMP conversation", "Or select text in a pane first")
		end
	end,
})

tern.command({
	id = "copy_block",
	title = "Copy a block of the conversation",
	run = function(cx: WindowCx)
		local pane = cx.session:pane("@focused")
		if pane == nil or not is_omp(cx, pane) then
			cx:toast("info", "Focus an OMP conversation to copy a block", "Elsewhere, select text and copy it")
			return
		end
		local opened = pick.open(cx, pane.pane, "Copy", function(next_cx: WindowCx, picked: pick.Picked)
			next_cx:copy(picked.text)
			next_cx:toast("success", "Copied", tostring(#lines_of(picked.text)) .. " lines")
		end)
		if not opened then
			cx:toast("info", "Nothing to copy in this conversation yet")
		end
	end,
})

tern.command({
	id = "comments",
	title = "Review pending comments",
	run = function(cx: WindowCx)
		notes.review(cx)
	end,
})

tern.command({
	id = "paste_comments",
	title = "Paste pending comments into the focused OMP chat",
	run = function(cx: WindowCx)
		deliver_all(cx, false)
	end,
})

tern.command({
	id = "send_comments",
	title = "Send pending comments to the focused OMP chat",
	run = function(cx: WindowCx)
		deliver_all(cx, true)
	end,
})

return notes
