--!strict
local store = require("./comments/store")
local marks = require("./comments/marks")
local deliver = require("./comments/deliver")
local types = require("./comments/types")
local panel = require("./panel/window")
local screen = require("./terminal/screen")
local pick = require("./pick")
local runner = require("./runner")
local keys = require("./panel/keys")

type Comment = store.Comment
type Draft = {
	key: string,
	editing: string?,
	origin: number,
	title: string,
	quote: string,
	nodes: { string },
	probe: string,
	ranges: { store.Range },
	ref: string?,
	around: string?,
	note: string,
}

local REVIEW_BLOCK = "review.diff"
local DRAFT_ID = "draft"
local CLIP_CHARS = 8000
local ROW_QUOTE_CHARS = 300
local ROW_NOTE_CHARS = 600
local STDERR_CHARS = 200
local DRAFT_MS = 60
local RECENT_MS = 4000
local WATCH_MS = 250
local DELIVER_MS = 50
local MAX_REVEAL_PAGES = 400
local SURFACE_NODES = 5000
local ADVISOR_TIMEOUT_MS = 135000
local CAN_ADVISE = tern.runtime.os ~= "ios"

type Copy = typeof(require("./copy"))

local comments = {}

local copy: Copy? = nil
local listeners: { (cx: WindowCx) -> () } = {}
local composing: Draft? = nil
local draft_serial = 0
local draft_tick = 0
local keep_copy_closed = false
local advising = false

local selected: string? = nil
local confirm_clear = false
local dismissed = false
local hiding = false
local sent_list = ""
local list_focused = false
local hovered: { pane: number, id: string }? = nil
local cursor_on: { id: string? }? = nil
local saved = false
local recent: string? = nil
local recent_serial = 0
local lost: { [string]: boolean } = {}
local listed_lost: { [string]: boolean } = {}
local watching = false
local reveal_serial = 0

local list_event: (ev: panel.Event, cx: WindowCx) -> ()
local compose_event: (ev: panel.Event, cx: WindowCx) -> ()
local compose_closed: (replaced: boolean) -> ()

local list = panel.define({
	id = "comments",
	keep = true,
	corner = "tr",
	width = 340,
	event = function(ev: panel.Event, cx: WindowCx)
		list_event(ev, cx)
	end,
	closed = function(_cx: WindowCx?, _replaced: boolean)
		if not hiding then
			dismissed = true
		end
		sent_list = ""
		confirm_clear = false
	end,
})

local compose = panel.define({
	id = "compose",
	keep = false,
	corner = "top",
	width = 540,
	event = function(ev: panel.Event, cx: WindowCx)
		compose_event(ev, cx)
	end,
	closed = function(_cx: WindowCx?, replaced: boolean)
		compose_closed(replaced)
	end,
})

local function with_draft(): { Comment }
	local all = store.load()
	local draft = composing
	if draft == nil then
		return all
	end
	local function drafted(id: string, origin: number, title: string): Comment
		return {
			id = id,
			quote = draft.quote,
			note = draft.note,
			origin = origin,
			title = title,
			nodes = draft.nodes,
			probe = draft.probe,
			ranges = draft.ranges,
			ref = draft.ref,
			around = draft.around,
		}
	end
	for at, comment in all do
		if comment.id == draft.editing then
			all[at] = drafted(comment.id, comment.origin, comment.title)
			return all
		end
	end
	all[#all + 1] = drafted(DRAFT_ID, draft.origin, draft.title)
	return all
end

local function active_of(all: { Comment }): (string?, string)
	local draft = composing
	if draft ~= nil then
		return draft.editing or DRAFT_ID, draft.note
	end
	local id: string? = nil
	if list.shown and list.focused then
		id = selected
	elseif hovered ~= nil then
		id = hovered.id
	elseif cursor_on ~= nil then
		id = cursor_on.id
	else
		id = recent
	end
	for _, comment in all do
		if comment.id == id then
			return id, comment.note
		end
	end
	return nil, ""
end

local function paint(cx: WindowCx, held: { Comment }?)
	local focused = cx.session:focused()
	local all = held or with_draft()
	local id, note = active_of(all)
	if focused ~= nil and screen.is_grid(cx, focused) then
		lost = marks.grid(cx, focused, all, id, note)
	else
		marks.clear_grid()
		lost = {}
	end
	marks.bubble(cx, focused, id, note)
end

local function place_of(cx: WindowCx, comment: Comment): string?
	local _, path, line = string.match(comment.ref or "", store.REVIEW_REF)
	if path ~= nil and line ~= nil then
		return path .. ":" .. line
	end
	if cx.session:pane(comment.origin) == nil then
		return comment.title
	end
	return nil
end

local function hide_list(cx: WindowCx)
	if list.shown then
		hiding = true
		panel.close(list, cx)
		hiding = false
	end
end

local function own_of(cx: WindowCx, all: { Comment }): ({ Comment }, number?)
	local focused = cx.session:focused()
	if focused == nil then
		return {}, nil
	end
	local target = store.target_of(cx, focused)
	return store.for_target(cx, all, target), target
end

local function list_body(cx: WindowCx, own: { Comment }, target: number): types.ListBody
	local rows: { types.Row } = {}
	local held = false
	for index, comment in own do
		rows[index] = {
			id = comment.id,
			index = index,
			quote = (store.clip(comment.quote, ROW_QUOTE_CHARS)),
			note = (store.clip(comment.note, ROW_NOTE_CHARS)),
			place = place_of(cx, comment),
			code = comment.ref ~= nil,
			lost = lost[comment.id] == true or marks.gone(cx, comment),
		}
		held = held or comment.id == selected
	end
	if not held then
		selected = own[1].id
	end
	local title, delivers = deliver.describe(cx, target)
	return {
		target = title,
		delivers = delivers,
		rows = rows,
		selected = selected,
		confirm_clear = confirm_clear,
		add = keys.bound(cx, "plugin.workspace.annotate"),
	}
end

local function reviewing(cx: WindowCx): boolean
	local focused = cx.session:focused()
	local info = if focused then cx.session:pane(focused) else nil
	return info ~= nil and info.block == REVIEW_BLOCK
end

local function sync_list(cx: WindowCx)
	local own, target = own_of(cx, store.load())
	list_focused = list.focused
	listed_lost = lost
	if target == nil or #own == 0 then
		confirm_clear = false
		hide_list(cx)
		return
	end
	if not list.shown and (dismissed or reviewing(cx)) then
		return
	end
	local body = list_body(cx, own, target)
	local encoded = tern.json.encode(body)
	if not list.shown then
		panel.open(list, cx, body, false)
	elseif encoded ~= sent_list then
		panel.update(list, body)
	end
	sent_list = encoded
end

local function open_list(cx: WindowCx)
	local own, target = own_of(cx, store.load())
	if target == nil or #own == 0 then
		cx:toast("info", "No pending comments here")
		return
	end
	dismissed = false
	local body = list_body(cx, own, target)
	sent_list = tern.json.encode(body)
	panel.open(list, cx, body, true)
	list_focused = true
	paint(cx)
end

local function watch()
	if watching then
		return
	end
	watching = true
	tern.timer(WATCH_MS, function(cx: WindowCx?)
		watching = false
		if cx == nil then
			return
		end
		local all = with_draft()
		if #(own_of(cx, all)) == 0 then
			return
		end
		paint(cx, all)
		local moved = list.focused ~= list_focused
		for id in listed_lost do
			moved = moved or not lost[id]
		end
		for id in lost do
			moved = moved or not listed_lost[id]
		end
		if moved then
			sync_list(cx)
		end
		watch()
	end)
end

local function mark(cx: WindowCx)
	local all = with_draft()
	marks.native(cx, all)
	paint(cx, all)
	sync_list(cx)
	watch()
end

local function compose_body(cx: WindowCx, draft: Draft): types.ComposeBody
	local _, path, line = string.match(draft.ref or "", store.REVIEW_REF)
	local _, delivers = deliver.describe(cx, draft.origin)
	return {
		id = draft.key,
		quote = draft.quote,
		place = if path ~= nil and line ~= nil then path .. ":" .. line else draft.title,
		note = draft.note,
		editing = draft.editing ~= nil,
		delivers = delivers,
		can_ask = CAN_ADVISE and not advising,
		asking = advising,
	}
end

local function refresh_compose(cx: WindowCx)
	local draft = composing
	if draft ~= nil then
		panel.update(compose, compose_body(cx, draft))
	end
end

local function changed(cx: WindowCx)
	mark(cx)
	if copy then
		copy.changed(cx)
	end
	for _, listener in listeners do
		listener(cx)
	end
end

local function new_draft(quote: string, origin: number, title: string): Draft
	draft_serial += 1
	return {
		key = tostring(draft_serial),
		editing = nil,
		origin = origin,
		title = title,
		quote = (store.clip(quote, CLIP_CHARS)),
		nodes = {},
		probe = "",
		ranges = {},
		ref = nil,
		around = nil,
		note = "",
	}
end

local function open_compose(cx: WindowCx, draft: Draft)
	pick.close()
	composing = draft
	hovered = nil
	panel.open(compose, cx, compose_body(cx, draft), true)
	mark(cx)
end

local function close_compose(cx: WindowCx)
	keep_copy_closed = true
	panel.close(compose, cx)
	keep_copy_closed = false
end

function compose_closed(replaced: boolean)
	local resume = not keep_copy_closed and not replaced
	local kept = saved
	saved = false
	composing = nil
	tern.timer(0, function(next_cx: WindowCx?)
		if next_cx == nil then
			return
		end
		mark(next_cx)
		if copy == nil then
			return
		end
		if resume then
			copy.resume(next_cx, kept)
		else
			copy.release(next_cx)
		end
	end)
end

local function flash(id: string)
	recent = id
	recent_serial += 1
	local serial = recent_serial
	tern.timer(RECENT_MS, function(cx: WindowCx?)
		if serial == recent_serial then
			recent = nil
			if cx ~= nil then
				paint(cx)
			end
		end
	end)
end

local function save_note(cx: WindowCx, draft: Draft, note: string)
	local all = store.load()
	local id = ""
	for at, comment in all do
		if comment.id == draft.editing then
			id = comment.id
			all[at] = {
				id = comment.id,
				quote = draft.quote,
				note = note,
				origin = comment.origin,
				title = comment.title,
				nodes = comment.nodes,
				probe = comment.probe,
				ranges = comment.ranges,
				ref = comment.ref,
				around = comment.around,
			}
		end
	end
	if id == "" then
		id = store.new_id()
		dismissed = false
		all[#all + 1] = {
			id = id,
			quote = draft.quote,
			note = note,
			origin = draft.origin,
			title = draft.title,
			nodes = draft.nodes,
			probe = draft.probe,
			ranges = draft.ranges,
			ref = draft.ref,
			around = draft.around,
		}
	end
	flash(id)
	store.save(all)
	changed(cx)
end

local function remove(cx: WindowCx, ids: { [string]: boolean })
	local kept: { Comment } = {}
	for _, comment in store.load() do
		if not ids[comment.id] then
			kept[#kept + 1] = comment
		end
	end
	store.save(kept)
	changed(cx)
end

local function ask_advisor(cx: WindowCx, draft: Draft, question: string): boolean
	if advising then
		cx:toast("info", "The advisor is still reviewing a quote")
		return false
	end
	local answer_for = table.clone(draft)
	answer_for.editing = nil
	tern.process.run(runner.command("advisor.py", {}), {
		stdin = "Question:\n" .. question .. "\n\nQuoted text:\n" .. draft.quote .. "\n",
		timeout_ms = ADVISOR_TIMEOUT_MS,
	}, function(result: ProcessResult, next_cx: WindowCx?)
		advising = false
		if next_cx == nil then
			return
		end
		refresh_compose(next_cx)
		local answer = store.trim(result.stdout)
		if result.timed_out then
			next_cx:toast("error", "Advisor timed out")
		elseif result.status ~= 0 or answer == "" then
			next_cx:toast("error", "Advisor failed", (store.clip(store.trim(result.stderr), STDERR_CHARS)))
		else
			save_note(next_cx, answer_for, answer)
		end
	end)
	advising = true
	cx:toast("info", "Asking the advisor", "The reply will appear in pending comments")
	return true
end

local function deliver_later(target: number, send: boolean)
	tern.timer(DELIVER_MS, function(next_cx: WindowCx?)
		if next_cx ~= nil then
			deliver.comments(next_cx, target, send, remove)
		end
	end)
end

function compose_event(ev: panel.Event, cx: WindowCx)
	local draft = composing
	if draft == nil then
		return
	end
	if ev.ev == "quote" then
		if string.find(ev.value, "%S") ~= nil then
			draft.quote = ev.value
		end
	elseif ev.ev == "draft" then
		draft.note = ev.value
		draft_tick += 1
		local tick = draft_tick
		tern.timer(DRAFT_MS, function(next_cx: WindowCx?)
			if next_cx ~= nil and tick == draft_tick and composing == draft then
				paint(next_cx)
			end
		end)
	elseif ev.ev == "save" or ev.ev == "save_send" then
		local note = store.trim(draft.note)
		if note == "" then
			cx:toast("info", "A blank comment wasn't saved")
			return
		end
		if ev.ev == "save" then
			saved = true
			panel.close(compose, cx)
			save_note(cx, draft, note)
			return
		end
		close_compose(cx)
		save_note(cx, draft, note)
		if copy then
			copy.finish(cx)
		end
		deliver_later(draft.origin, true)
	elseif ev.ev == "ask" then
		local question = store.trim(draft.note)
		if not CAN_ADVISE then
			cx:toast("info", "The advisor needs desktop Tern")
		elseif question == "" then
			cx:toast("info", "Write a question first")
		elseif ask_advisor(cx, draft, question) then
			panel.close(compose, cx)
		end
	end
end

local function send_from_panel(target: number, send: boolean)
	panel.unfocus(list)
	deliver_later(target, send)
end

local function search_up(pane: number, quote: string, around: string?, serial: number, pages: number)
	tern.timer(0, function(cx: WindowCx?)
		if cx == nil or serial ~= reveal_serial or cx.session:focused() ~= pane then
			return
		end
		local rows = screen.rows(cx, pane)
		if rows == nil then
			return
		end
		local found = marks.find(rows, quote, around)
		if found ~= nil and found.starts then
			local row = found.segments[1].row
			if row < 3 or row > #rows * 2 // 3 then
				screen.scroll(cx, row - #rows // 3)
			end
			paint(cx)
			return
		end
		cx:action("scroll_page_up")
		local above = screen.rows(cx, pane)
		if above == nil or pages >= MAX_REVEAL_PAGES or table.concat(above, "\n") == table.concat(rows, "\n") then
			cx:action("scroll_bottom")
			cx:toast("info", "That quote isn't in the scrollback")
			return
		end
		search_up(pane, quote, around, serial, pages + 1)
	end)
end

local function later_turns(cx: WindowCx, pane: number, node: string): number
	local tree = cx.session:surface(pane, { depth = 2, nodes = SURFACE_NODES })
	if type(tree) ~= "table" or tree.main == nil or tree.main.c == nil then
		return 0
	end
	local later = 0
	for at = #tree.main.c, 1, -1 do
		local child = tree.main.c[at]
		if node == child.id or string.sub(node, 1, #child.id + 1) == child.id .. "/" then
			return later
		end
		if child.p and child.p.role == "omp.user" then
			later += 1
		end
	end
	return 0
end

local function reveal_in_chat(cx: WindowCx, comment: Comment)
	local node = if comment.ranges[1] then comment.ranges[1].node else comment.nodes[1]
	if node == nil then
		return
	end
	local later = later_turns(cx, comment.origin, node)
	cx:action("scroll_bottom")
	for _ = 1, later do
		cx:action("previous_prompt")
	end
	if later > 0 then
		cx:action("scroll_page_up")
	end
end

local function reveal(cx: WindowCx, comment: Comment)
	local block = tonumber((string.match(comment.ref or "", store.REVIEW_REF)))
	if block ~= nil and cx.session:pane(block) ~= nil then
		panel.unfocus(list)
		cx.layout:focus(block)
		return
	end
	local pane = comment.origin
	if cx.session:pane(pane) == nil then
		cx:toast("info", "That terminal is closed")
		return
	end
	panel.unfocus(list)
	cx.layout:focus(pane)
	flash(comment.id)
	reveal_serial += 1
	local serial = reveal_serial
	tern.timer(DELIVER_MS, function(next_cx: WindowCx?)
		if next_cx == nil or serial ~= reveal_serial then
			return
		end
		if #comment.ranges > 0 or #comment.nodes > 0 then
			reveal_in_chat(next_cx, comment)
			paint(next_cx)
			return
		end
		local rows = screen.rows(next_cx, pane)
		local found = if rows then marks.find(rows, comment.quote, comment.around) else nil
		if found == nil or not found.starts then
			next_cx:action("scroll_bottom")
		end
		search_up(pane, comment.quote, comment.around, serial, 0)
	end)
end

local function edit_draft(comment: Comment): Draft
	local draft = new_draft(comment.quote, comment.origin, comment.title)
	draft.quote = comment.quote
	draft.editing = comment.id
	draft.nodes = comment.nodes
	draft.probe = comment.probe
	draft.ranges = comment.ranges
	draft.ref = comment.ref
	draft.around = comment.around
	draft.note = comment.note
	return draft
end

local function step(own: { Comment }, by: number)
	local at = 1
	for index, comment in own do
		if comment.id == selected then
			at = index
		end
	end
	selected = own[math.clamp(at + by, 1, #own)].id
end

function list_event(ev: panel.Event, cx: WindowCx)
	local own, target = own_of(cx, store.load())
	if target == nil or #own == 0 then
		sync_list(cx)
		return
	end
	local name = ev.ev
	if name == "clear" then
		confirm_clear = true
		sync_list(cx)
		return
	end
	confirm_clear = false
	if name == "clear.confirm" then
		local ids: { [string]: boolean } = {}
		for _, comment in own do
			ids[comment.id] = true
		end
		remove(cx, ids)
		return
	elseif name == "paste" or name == "send" then
		send_from_panel(target, name == "send")
	elseif name == "down" then
		step(own, 1)
	elseif name == "up" then
		step(own, -1)
	elseif name == "select" then
		selected = ev.value
	elseif name == "edit" or name == "reveal" or name == "drop" then
		local id = if ev.value ~= "" then ev.value else selected
		for at, comment in own do
			if comment.id ~= id then
				continue
			end
			selected = comment.id
			if name == "edit" then
				open_compose(cx, edit_draft(comment))
			elseif name == "reveal" then
				reveal(cx, comment)
			else
				local neighbour = own[at + 1] or own[at - 1]
				selected = if neighbour then neighbour.id else nil
				remove(cx, { [comment.id] = true })
			end
			break
		end
	end
	paint(cx)
	sync_list(cx)
end

local function selection_draft(cx: WindowCx, pane: PaneInfo): Draft?
	local selection = cx.session:selection(pane.pane, { max_chars = CLIP_CHARS })
	if selection == nil or string.find(selection.text, "%S") == nil then
		return nil
	end
	local origin = store.target_of(cx, pane.pane)
	local draft = new_draft(selection.text, origin, deliver.title(cx, origin))
	local source = selection.source
	if source ~= nil then
		draft.ranges = store.ranges(source.ranges)
	end
	return draft
end

local function picked_draft(cx: WindowCx, picked: pick.Picked): Draft
	local draft = new_draft(picked.text, picked.origin, deliver.title(cx, picked.origin))
	draft.nodes = picked.nodes
	draft.probe = picked.probe
	draft.ranges = store.ranges(pick.ranges(cx, picked.origin, picked.nodes))
	return draft
end

local function quote_focused(cx: WindowCx, verb: string): boolean
	local copied = if copy then copy.picked() else nil
	if copied ~= nil then
		local origin = store.target_of(cx, copied.pane)
		local draft = new_draft(copied.text, origin, deliver.title(cx, origin))
		draft.ranges = store.ranges(copied.ranges)
		draft.around = if copied.rows then table.concat(copied.rows, "\n") else nil
		open_compose(cx, draft)
		return true
	end
	local pane = cx.session:pane("@focused")
	if pane == nil then
		return false
	end
	local draft = selection_draft(cx, pane)
	if draft ~= nil then
		open_compose(cx, draft)
		return true
	end
	if not deliver.is_omp(cx, pane) then
		return false
	end
	local opened = pick.open(cx, pane.pane, verb, function(next_cx: WindowCx, picked: pick.Picked)
		open_compose(next_cx, picked_draft(next_cx, picked))
	end)
	if not opened then
		cx:toast("info", "Nothing to quote in this conversation yet")
	end
	return true
end

function comments.counts(): { [number]: number }
	local counts: { [number]: number } = {}
	for _, comment in store.load() do
		counts[comment.origin] = (counts[comment.origin] or 0) + 1
	end
	return counts
end

function comments.pending(): { Comment }
	return store.load()
end

function comments.review(cx: WindowCx)
	open_list(cx)
end

function comments.leave(cx: WindowCx)
	close_compose(cx)
	panel.unfocus(list)
end

function comments.changed(fn: (cx: WindowCx) -> ())
	table.insert(listeners, fn)
end

function comments.mark(cx: WindowCx)
	mark(cx)
end

function comments.link(cx: WindowCx, pane: number, origin: number)
	store.link(cx, pane, origin)
end

function comments.comment_on(cx: WindowCx, input: store.QuoteInput)
	local draft = new_draft(input.text, input.origin, input.title or deliver.title(cx, input.origin))
	draft.ranges = store.ranges(input.ranges)
	draft.ref = input.ref
	open_compose(cx, draft)
end

pick.exclusive(close_compose)

local function pending_for(cx: WindowCx, pane: number): number
	local own = store.for_target(cx, store.load(), store.target_of(cx, pane))
	return #own
end

local function deliver_focused(cx: WindowCx, send: boolean)
	local focused = cx.session:focused()
	if focused == nil then
		cx:toast("info", "Focus a terminal first")
		return
	end
	local target = store.target_of(cx, focused)
	if copy and pending_for(cx, focused) > 0 then
		copy.finish(cx)
	end
	deliver_later(target, send)
end

function comments.attach(mode: Copy)
	copy = mode
	mode.notes({
		anchors = function(pane: number, rows: { string })
			return marks.anchors(store.load(), pane, rows)
		end,
		written = function(cx: WindowCx, pane: number)
			return store.for_target(cx, store.load(), store.target_of(cx, pane))
		end,
		count = pending_for,
		hover = function(cx: WindowCx, pane: number?, id: string?)
			cursor_on = if pane then { id = id } else nil
			recent = nil
			paint(cx)
		end,
		edit = function(cx: WindowCx, id: string)
			for _, comment in store.load() do
				if comment.id == id then
					open_compose(cx, edit_draft(comment))
					return
				end
			end
		end,
		remove = function(cx: WindowCx, id: string)
			remove(cx, { [id] = true })
		end,
		deliver = deliver_focused,
	})
end

tern.on("annotation", function(ev: AnnotationEvent, cx: WindowCx): boolean?
	if string.sub(ev.id, 1, #marks.PREFIX) ~= marks.PREFIX then
		return nil
	end
	local id = string.sub(ev.id, #marks.PREFIX + 1)
	if ev.act == "enter" then
		hovered = { pane = ev.pane, id = id }
		paint(cx)
	elseif ev.act == "leave" then
		if hovered ~= nil and hovered.id == id then
			hovered = nil
			paint(cx)
		end
	elseif id ~= DRAFT_ID then
		cx.layout:focus(ev.pane)
		selected = id
		open_list(cx)
	end
	return true
end)

local function git_comment(cx: WindowCx, info: GitFileInfo, quote: string)
	local tab = if info.pane then cx.session:tab_of(info.pane) else nil
	if tab == nil then
		local focused = cx.session:focused()
		tab = if focused then cx.session:tab_of(focused) else nil
	end
	deliver.choose(cx, tab, function(next_cx: WindowCx, pane: number)
		comments.comment_on(next_cx, {
			origin = pane,
			text = quote,
			ranges = {},
			ref = "git:" .. quote,
			title = info.path,
		})
	end)
end

tern.git.line_item({
	id = "comment",
	title = "Comment for the agent",
	icon = "workspace-rail",
	run = function(info: GitLinesInfo, cx: WindowCx)
		git_comment(cx, info, `{info.path}:{info.from}-{info.to}`)
	end,
})

tern.git.file_item({
	id = "comment",
	title = "Comment for the agent",
	icon = "workspace-rail",
	run = function(info: GitFileInfo, cx: WindowCx)
		git_comment(cx, info, info.path)
	end,
})

local function command(id: string, title: string, run: (cx: WindowCx) -> ())
	tern.command({ id = id, title = title, icon = "workspace-rail", run = run })
end

command("annotate", "Comment on the selection or a block of the conversation", function(cx: WindowCx)
	if not quote_focused(cx, "Comment") then
		cx:toast("info", "Select text in the pane first", "In an OMP conversation, pick a block instead")
	end
end)

command("advisor", "Ask the advisor about the selection or a block of the conversation", function(cx: WindowCx)
	if not CAN_ADVISE then
		cx:toast("info", "The advisor needs desktop Tern")
	elseif not quote_focused(cx, "Ask the advisor") then
		cx:toast("info", "Focus an OMP conversation", "Or select text in a pane first")
	end
end)

command("copy_block", "Copy a block of the conversation", function(cx: WindowCx)
	local pane = cx.session:pane("@focused")
	if pane == nil or not deliver.is_omp(cx, pane) then
		cx:toast("info", "Focus an OMP conversation to copy a block", "Elsewhere, select text and copy it")
		return
	end
	local opened = pick.open(cx, pane.pane, "Copy", function(next_cx: WindowCx, picked: pick.Picked)
		next_cx:copy(picked.text)
		next_cx:toast("success", "Copied", tostring(#store.lines(picked.text)) .. " lines")
	end)
	if not opened then
		cx:toast("info", "Nothing to copy in this conversation yet")
	end
end)

command("comments", "Show or hide the pending comments", function(cx: WindowCx)
	if list.shown and list.focused then
		panel.close(list, cx)
		paint(cx)
	else
		open_list(cx)
	end
end)

command("paste_comments", "Paste pending comments into the chat they belong to", function(cx: WindowCx)
	deliver_focused(cx, false)
end)

command("send_comments", "Send pending comments to the chat they belong to", function(cx: WindowCx)
	deliver_focused(cx, true)
end)

return comments
