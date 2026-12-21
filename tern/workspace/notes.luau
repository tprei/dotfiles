--!strict
local pick = require("./pick")
local runner = require("./runner")

local COMMENTS_KEY = "comments"
local LINKS_KEY = "comment_links"
local MODAL_ID = "ws-notes"
local TRAY_ID = "ws-tray"
local NOTE_PREFIX = "c-"
local MAX_RANGES = 16
local NOTE_TITLE_CHARS = 200
local ROW_QUOTE_CHARS = 300
local ROW_NOTE_CHARS = 600
local CLIP_CHARS = 8000
local TRANSCRIPT_MESSAGES = 200
local MIN_MATCH_CHARS = 12
local PASTE_CONFIRM_MS = 500
local ADVISOR_TIMEOUT_MS = 135000
local STDERR_CHARS = 200
local CAN_ADVISE = tern.runtime.os ~= "ios"

export type Range = { node: string, from: number, to: number, of: "source" | "drawn" }

export type QuoteInput = {
	origin: number,
	text: string,
	ranges: { Range },
	ref: string?,
	title: string?,
}

export type Comment = {
	id: string,
	quote: string,
	note: string,
	origin: number,
	title: string,
	nodes: { string },
	probe: string,
	ranges: { Range },
	ref: string?,
}

type Quote = {
	origin: number,
	title: string,
	quote: string,
	clipped: boolean,
	nodes: { string },
	probe: string,
	ranges: { Range },
	ref: string?,
	editing: string?,
	note: string,
}

type TrayRow = { id: string, quote: string, note: string, code: boolean }

type TrayModel = {
	target: string,
	rows: { TrayRow },
	focused: boolean,
	compact: boolean,
	selected: string?,
	serial: number,
}

type ComposeModel = {
	view: "compose",
	quote: string,
	source: string,
	clipped: boolean,
	advisor: boolean,
	busy: boolean,
	note: string,
	editing: boolean,
}

type UiEvent = { key: string, ev: string, value: string, [string]: any }

local notes = {}

local listeners: { (cx: WindowCx) -> () } = {}
local comment_serial = 0
local advising = false
local composing: Quote? = nil

local tray_shown = false
local tray_focused = false
local tray_selected: string? = nil
local tray_serial = 0
local tray_pane: number? = nil
local tray_settling = false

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

local function clip(text: string, chars: number): (string, boolean)
	local cut = utf8.offset(text, chars + 1)
	if cut == nil or cut > #text then
		return text, false
	end
	return string.sub(text, 1, cut - 1), true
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

local function decode_ranges(value: any): { Range }
	local ranges: { Range } = {}
	if type(value) ~= "table" then
		return ranges
	end
	for _, entry in value do
		if
			type(entry) == "table"
			and type(entry.node) == "string"
			and type(entry.from) == "number"
			and type(entry.to) == "number"
			and entry.to > entry.from
			and #ranges < MAX_RANGES
		then
			ranges[#ranges + 1] = {
				node = entry.node,
				from = entry.from,
				to = entry.to,
				of = if entry.of == "drawn" then "drawn" else "source",
			}
		end
	end
	return ranges
end

local function decode_comments(value: any): { Comment }
	local decoded: { Comment } = {}
	if type(value) ~= "table" then
		return decoded
	end
	for _, entry in value do
		if
			type(entry) == "table"
			and type(entry.id) == "string"
			and type(entry.quote) == "string"
			and type(entry.note) == "string"
			and type(entry.origin) == "number"
			and type(entry.title) == "string"
		then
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
				ranges = decode_ranges(entry.ranges),
				ref = if type(entry.ref) == "string" then entry.ref else nil,
			}
		end
	end
	return decoded
end

local function load_comments(): { Comment }
	return decode_comments(tern.kv.get(COMMENTS_KEY))
end

local function load_links(): { [string]: number }
	local links: { [string]: number } = {}
	local stored = tern.kv.get(LINKS_KEY)
	if type(stored) == "table" then
		for key, origin in stored do
			if type(key) == "string" and type(origin) == "number" then
				links[key] = origin
			end
		end
	end
	return links
end

local function target_of(cx: WindowCx, pane: number): number
	local origin = load_links()[tostring(pane)]
	if origin ~= nil and cx.session:pane(origin) ~= nil then
		return origin
	end
	return pane
end

local function comments_for(cx: WindowCx, comments: { Comment }, target: number): { Comment }
	local own: { Comment } = {}
	for _, comment in comments do
		if comment.origin == target or cx.session:pane(comment.origin) == nil then
			own[#own + 1] = comment
		end
	end
	return own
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

local function belongs(cx: WindowCx, target: number, comment: Comment, texts: { string }): boolean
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
	return quote_matches(comment.quote, texts)
		or pick.holds(cx, { origin = comment.origin, nodes = comment.nodes, probe = comment.probe })
end

local noted: { [number]: boolean } = {}

local function apply_notes(cx: WindowCx, comments: { Comment })
	local panes: { [number]: boolean } = {}
	for pane in noted do
		panes[pane] = true
	end
	for _, agent in cx.agents:list() do
		panes[agent.pane] = true
	end
	for _, comment in comments do
		if #comment.ranges > 0 then
			panes[comment.origin] = true
		end
	end
	for pane in panes do
		if cx.session:pane(pane) == nil then
			noted[pane] = nil
		else
			local drawn: { [string]: string } = {}
			for _, note in cx.session:annotations(pane) do
				drawn[note.id] = note.title or ""
			end
			local wanted: { [string]: boolean } = {}
			for _, comment in comments do
				if comment.origin == pane and #comment.ranges > 0 then
					local id = NOTE_PREFIX .. comment.id
					local title = clip(comment.note, NOTE_TITLE_CHARS)
					wanted[id] = true
					noted[pane] = true
					if drawn[id] ~= title then
						cx.session:annotate(pane, {
							id = id,
							ranges = comment.ranges,
							tone = "warning",
							look = "highlight",
							title = title,
						})
					end
				end
			end
			for id in drawn do
				if string.sub(id, 1, #NOTE_PREFIX) == NOTE_PREFIX and not wanted[id] then
					cx.session:unannotate(pane, id)
				end
			end
		end
	end
end

local function pane_title(cx: WindowCx, pane: number): string
	local info = cx.session:pane(pane)
	if info ~= nil and string.find(info.title, "%S") ~= nil then
		return info.title
	end
	return source_title(cx)
end

local sync_tray: (cx: WindowCx) -> ()
local tray_event: (ev: UiEvent, cx: WindowCx) -> ()

local function forget_tray()
	tray_shown = false
	tray_focused = false
	tray_selected = nil
	tray_pane = nil
end

local function tray_closed(reason: "dismissed" | "detached" | "failed", detail: string?, cx: WindowCx)
	forget_tray()
	if reason == "failed" then
		cx:toast("error", "Pending comments failed to show", detail)
	end
end

local function release_tray(cx: WindowCx, refocus: boolean)
	local pane = tray_pane
	local was_focused = tray_focused
	if tray_shown then
		tern.ui.unmount(TRAY_ID)
	end
	forget_tray()
	if refocus and pane ~= nil and cx.session:pane(pane) ~= nil then
		cx.layout:focus(pane)
	end
	if not was_focused then
		return
	end
	tray_settling = true
	tern.timer(0, function(next_cx: WindowCx?)
		tray_settling = false
		if next_cx ~= nil then
			sync_tray(next_cx)
		end
	end)
end

function sync_tray(cx: WindowCx)
	if tray_settling then
		return
	end
	local focused = cx.session:focused()
	if tray_focused and focused ~= tray_pane then
		release_tray(cx, false)
		return
	end
	local target = if focused == nil then nil else target_of(cx, focused)
	local own: { Comment } = if target == nil then {} else comments_for(cx, load_comments(), target)
	if target == nil or #own == 0 then
		release_tray(cx, true)
		return
	end
	local rows: { TrayRow } = {}
	local selected_here = false
	for _, comment in own do
		rows[#rows + 1] = {
			id = comment.id,
			quote = (clip(comment.quote, ROW_QUOTE_CHARS)),
			note = (clip(comment.note, ROW_NOTE_CHARS)),
			code = comment.ref ~= nil,
		}
		if comment.id == tray_selected then
			selected_here = true
		end
	end
	if not selected_here then
		tray_selected = if tray_focused then rows[1].id else nil
	end
	local model: TrayModel = {
		target = pane_title(cx, target),
		rows = rows,
		focused = tray_focused,
		compact = target ~= focused,
		selected = tray_selected,
		serial = tray_serial,
	}
	if tray_shown then
		tern.ui.update(TRAY_ID, model)
		return
	end
	local failure: string? = nil
	local ok = xpcall(function()
		tern.ui.mount(TRAY_ID, {
			ui = "tray",
			slot = "statusbar.widget",
			model = model,
			event = tray_event,
			closed = tray_closed,
		})
	end, function(e)
		failure = tostring(e)
	end)
	if not ok then
		cx:toast("error", "Couldn't show pending comments", failure)
		return
	end
	tray_shown = true
end

local function leave_tray(cx: WindowCx)
	if tray_focused then
		release_tray(cx, true)
	end
end

local function focus_tray(cx: WindowCx, selected: string?)
	local focused = cx.session:focused()
	if focused == nil or #comments_for(cx, load_comments(), target_of(cx, focused)) == 0 then
		cx:toast("info", "No pending comments here")
		return
	end
	tray_pane = focused
	tray_focused = true
	tray_selected = selected
	tray_serial += 1
	sync_tray(cx)
	tern.timer(0, function(next_cx: WindowCx?)
		if next_cx ~= nil and tray_focused then
			tray_serial += 1
			sync_tray(next_cx)
		end
	end)
end

local function mark(cx: WindowCx)
	local comments = load_comments()
	local marks: { pick.Mark } = {}
	for _, comment in comments do
		if #comment.nodes > 0 then
			marks[#marks + 1] = { origin = comment.origin, nodes = comment.nodes, probe = comment.probe }
		end
	end
	pick.mark(cx, marks)
	apply_notes(cx, comments)
	sync_tray(cx)
end

local function compose_model(quote: Quote): ComposeModel
	return {
		view = "compose",
		quote = quote.quote,
		source = quote.title,
		clipped = quote.clipped,
		advisor = CAN_ADVISE,
		busy = advising,
		note = quote.note,
		editing = quote.editing ~= nil,
	}
end

local function refresh_view()
	local quote = composing
	if quote ~= nil then
		tern.ui.update(MODAL_ID, compose_model(quote))
	end
end

local function store_comments(cx: WindowCx, comments: { Comment })
	tern.kv.set(COMMENTS_KEY, comments)
	refresh_view()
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

local function save_note(cx: WindowCx, source: Quote, note: string)
	local comments = load_comments()
	local editing = source.editing
	local replaced = false
	if editing ~= nil then
		for at, comment in comments do
			if comment.id == editing then
				comments[at] = {
					id = comment.id,
					quote = source.quote,
					note = note,
					origin = comment.origin,
					title = comment.title,
					nodes = comment.nodes,
					probe = comment.probe,
					ranges = comment.ranges,
					ref = comment.ref,
				}
				replaced = true
			end
		end
	end
	if not replaced then
		comments[#comments + 1] = {
			id = new_comment_id(),
			quote = source.quote,
			note = note,
			origin = source.origin,
			title = source.title,
			nodes = source.nodes,
			probe = source.probe,
			ranges = source.ranges,
			ref = source.ref,
		}
	end
	store_comments(cx, comments)
	cx:toast("success", "Comment saved")
end

local function clip_message(text: string): string
	return (clip(trim(text), STDERR_CHARS))
end

local function ask_advisor(cx: WindowCx, source: Quote, question: string): boolean
	if advising then
		cx:toast("info", "The advisor is still reviewing a quote")
		return false
	end
	local answer_for: Quote = {
		origin = source.origin,
		title = source.title,
		quote = source.quote,
		clipped = source.clipped,
		nodes = source.nodes,
		probe = source.probe,
		ranges = source.ranges,
		ref = source.ref,
		editing = nil,
		note = "",
	}
	local failure: string? = nil
	local ok = xpcall(function()
		tern.process.run(runner.command("advisor.py", {}), {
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
				save_note(next_cx, answer_for, answer)
				return
			end
			refresh_view()
		end)
	end, function(e)
		failure = tostring(e)
	end)
	if not ok then
		cx:toast("error", "Couldn't start the advisor", failure)
		refresh_view()
		return false
	end
	advising = true
	cx:toast("info", "Asking the advisor", "The reply will appear in pending comments")
	return true
end

local function unmatched(cx: WindowCx, target: number, comments: { Comment }): boolean
	local texts = transcript_texts(cx, target)
	for _, comment in comments do
		if not belongs(cx, target, comment, texts) then
			return true
		end
	end
	return false
end

local function submit(cx: WindowCx, target: number, comments: { Comment }, send: boolean)
	local pane = cx.session:pane("@focused")
	if pane == nil or pane.pane ~= target or not is_omp(cx, pane) then
		cx:toast("error", "Target changed", "Comments kept. Focus the chat and try again.")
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
		cx:toast("success", "Sent " .. count_text(#comments))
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
		next_cx:toast("info", "Couldn't confirm the paste", "Comments kept. Check the prompt.")
	end)
end

local function deliver_target(cx: WindowCx, target: number, send: boolean)
	local comments = comments_for(cx, load_comments(), target)
	if #comments == 0 then
		cx:toast("info", "No pending comments here")
		return
	end
	local pane = cx.session:pane(target)
	if pane == nil or not is_omp(cx, pane) then
		cx:toast("error", "That chat is closed", "Comments kept")
		return
	end
	if cx.session:focused() ~= target then
		cx.layout:focus(target)
	end
	if not unmatched(cx, target, comments) then
		submit(cx, target, comments, send)
		return
	end
	local verb = if send then "Send" else "Paste"
	cx:pick({
		placeholder = "Can't match these comments to this chat",
		items = {
			{ label = "Keep pending", act = "cancel" },
			{ label = verb .. " " .. count_text(#comments) .. " to " .. pane_title(cx, target), act = "confirm" },
		},
	}):next(function(choice, _, picked)
		if choice and choice.act == "confirm" and picked then
			submit(picked, target, comments, send)
		end
	end)
end

local function deliver_focused(cx: WindowCx, send: boolean)
	local focused = cx.session:focused()
	if focused == nil then
		cx:toast("info", "Focus a chat first")
		return
	end
	deliver_target(cx, target_of(cx, focused), send)
end

local function on_closed(reason: "dismissed" | "detached" | "failed", detail: string?, cx: WindowCx)
	composing = nil
	if reason == "failed" then
		cx:toast("error", "Comment window failed", detail)
	end
end

local function close_view()
	composing = nil
	tern.ui.unmount(MODAL_ID)
end

pick.exclusive(function(_: WindowCx)
	close_view()
end)

local function compose_event(cx: WindowCx, quote: Quote, ev: UiEvent)
	if ev.ev == "close" then
		close_view()
	elseif ev.ev == "quote" then
		if string.find(ev.value, "%S") ~= nil then
			quote.quote = ev.value
		end
	elseif ev.ev == "save" or ev.ev == "save_paste" then
		local note = trim(ev.value)
		if note == "" then
			cx:toast("info", "A blank comment wasn't saved")
			return
		end
		close_view()
		save_note(cx, quote, note)
		if ev.ev == "save_paste" then
			deliver_target(cx, quote.origin, false)
		end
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

local function show_compose(cx: WindowCx, quote: Quote)
	pick.close()
	tern.ui.unmount(MODAL_ID)
	composing = nil
	local failure: string? = nil
	local ok = xpcall(function()
		tern.ui.mount(MODAL_ID, {
			ui = "modal",
			slot = "overlay.modal",
			model = compose_model(quote),
			event = function(ev: UiEvent, next_cx: WindowCx)
				compose_event(next_cx, quote, ev)
			end,
			closed = on_closed,
		})
	end, function(e)
		failure = tostring(e)
	end)
	if not ok then
		cx:toast("error", "Couldn't open the comment window", failure)
		return
	end
	composing = quote
	tern.timer(0, function(next_cx: WindowCx?)
		if next_cx ~= nil and composing == quote then
			refresh_view()
		end
	end)
end

function tray_event(ev: UiEvent, cx: WindowCx)
	if ev.ev == "focus" then
		focus_tray(cx, nil)
		return
	end
	local pane = tray_pane or cx.session:focused()
	if pane == nil then
		return
	end
	local target = target_of(cx, pane)
	if ev.ev == "close" then
		leave_tray(cx)
	elseif ev.ev == "select" then
		tray_selected = ev.value
		sync_tray(cx)
	elseif ev.ev == "drop" then
		remove_comments(cx, { [ev.value] = true })
	elseif ev.ev == "clear" then
		local ids: { [string]: boolean } = {}
		for _, comment in comments_for(cx, load_comments(), target) do
			ids[comment.id] = true
		end
		remove_comments(cx, ids)
	elseif ev.ev == "edit" then
		for _, comment in load_comments() do
			if comment.id == ev.value then
				leave_tray(cx)
				show_compose(cx, {
					origin = comment.origin,
					title = comment.title,
					quote = comment.quote,
					clipped = false,
					nodes = comment.nodes,
					probe = comment.probe,
					ranges = comment.ranges,
					ref = comment.ref,
					editing = comment.id,
					note = comment.note,
				})
				return
			end
		end
	elseif ev.ev == "paste" or ev.ev == "send" then
		leave_tray(cx)
		deliver_target(cx, target, ev.ev == "send")
	end
end

local function selection_quote(cx: WindowCx, pane: PaneInfo): Quote?
	local selection = cx.session:selection(pane.pane, { max_chars = CLIP_CHARS })
	if selection == nil or string.find(selection.text, "%S") == nil then
		return nil
	end
	local source = selection.source
	return {
		origin = target_of(cx, pane.pane),
		title = source_title(cx),
		quote = selection.text,
		clipped = selection.chars_clipped == true,
		nodes = {},
		probe = "",
		ranges = if source == nil then {} else decode_ranges(source.ranges),
		ref = nil,
		editing = nil,
		note = "",
	}
end

local function picked_quote(cx: WindowCx, picked: pick.Picked): Quote
	local quote, clipped = clip(picked.text, CLIP_CHARS)
	return {
		origin = picked.origin,
		title = source_title(cx),
		quote = quote,
		clipped = clipped,
		nodes = picked.nodes,
		probe = picked.probe,
		ranges = {},
		ref = nil,
		editing = nil,
		note = "",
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

function notes.pending(): { Comment }
	return load_comments()
end

function notes.review(cx: WindowCx)
	focus_tray(cx, nil)
end

function notes.leave(cx: WindowCx)
	close_view()
	leave_tray(cx)
end

function notes.changed(fn: (cx: WindowCx) -> ())
	table.insert(listeners, fn)
end

function notes.mark(cx: WindowCx)
	mark(cx)
end

function notes.link(cx: WindowCx, pane: number, origin: number)
	local links = load_links()
	for key in links do
		local id = tonumber(key)
		if id == nil or cx.session:pane(id) == nil then
			links[key] = nil
		end
	end
	links[tostring(pane)] = origin
	tern.kv.set(LINKS_KEY, links)
end

function notes.comment_on(cx: WindowCx, input: QuoteInput)
	local quote, clipped = clip(input.text, CLIP_CHARS)
	show_compose(cx, {
		origin = input.origin,
		title = input.title or source_title(cx),
		quote = quote,
		clipped = clipped,
		nodes = {},
		probe = "",
		ranges = decode_ranges(input.ranges),
		ref = input.ref,
		editing = nil,
		note = "",
	})
end

tern.on("annotation", function(ev: AnnotationEvent, cx: WindowCx): boolean?
	if ev.act ~= "click" or string.sub(ev.id, 1, #NOTE_PREFIX) ~= NOTE_PREFIX then
		return nil
	end
	cx.layout:focus(ev.pane)
	focus_tray(cx, string.sub(ev.id, #NOTE_PREFIX + 1))
	return true
end)

tern.command({
	id = "annotate",
	title = "Comment on the selection or a block of the conversation",
	icon = "workspace-rail",
	run = function(cx: WindowCx)
		if not quote_focused(cx, "Comment") then
			cx:toast("info", "Select text in the pane first", "In an OMP conversation, pick a block instead")
		end
	end,
})

tern.command({
	id = "advisor",
	title = "Ask the advisor about the selection or a block of the conversation",
	icon = "workspace-rail",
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
	icon = "workspace-rail",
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
	title = "Focus the pending comments",
	icon = "workspace-rail",
	run = function(cx: WindowCx)
		focus_tray(cx, nil)
	end,
})

tern.command({
	id = "paste_comments",
	title = "Paste pending comments into the chat they belong to",
	icon = "workspace-rail",
	run = function(cx: WindowCx)
		deliver_focused(cx, false)
	end,
})

tern.command({
	id = "send_comments",
	title = "Send pending comments to the chat they belong to",
	icon = "workspace-rail",
	run = function(cx: WindowCx)
		deliver_focused(cx, true)
	end,
})

return notes
