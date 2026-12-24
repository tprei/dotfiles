--!strict
local panel = require("./panel/window")
local screen = require("./terminal/screen")
local types = require("./copy/types")
local doc = require("./copy/doc")
local motion = require("./copy/motion")
local terminal = require("./copy/terminal")
local chat = require("./copy/chat")
local hold = require("./copy/hold")

type Doc = doc.Doc
type Pos = doc.Pos

export type Picked = { pane: number, text: string, ranges: { NoteRange }?, rows: { string }? }
export type Anchor = { id: string, spans: { { row: number, from: number, to: number } } }
export type Notes = {
	anchors: (pane: number, rows: { string }) -> { Anchor },
	count: (cx: WindowCx, pane: number) -> number,
	hover: (cx: WindowCx, pane: number?, id: string?) -> (),
	edit: (cx: WindowCx, id: string) -> (),
	remove: (cx: WindowCx, id: string) -> (),
	deliver: (cx: WindowCx, send: boolean) -> (),
}
type Anchored = { doc: Doc, first: number, last: number, list: { Anchor } }
type Opening = { pane: number, early: { string } }
type Origin = { at: Pos, line: number?, want: number, top: number, place: chat.Place?, backward: boolean }
type Hunt = { query: string, back: boolean }

type Session = {
	pane: number,
	term: terminal.Term?,
	chat: chat.Chat?,
	at: Pos,
	want: number,
	anchor: Pos?,
	linewise: boolean,
	count: string,
	searching: boolean,
	backward: boolean,
	draft: string,
	query: string,
	origin: Origin?,
	submitted: boolean,
	hunt: Hunt?,
	hint: string,
	match: { at: number, total: number }?,
	loading: boolean,
	commenting: boolean,
	anchored: Anchored?,
	comments: number,
	under: string?,
	run: number,
}

local POLL_MS = 150
local MAX_MISSES = 2
local MAX_COUNT = 9999
local CHAT_STEP = 3
local ALIASES: { [string]: string } = {
	left = "h",
	right = "l",
	up = "k",
	down = "j",
	["shift+w"] = "W",
	["shift+b"] = "B",
	["shift+e"] = "E",
	["shift+g"] = "G",
	["shift+v"] = "V",
	["shift+n"] = "N",
	["shift+4"] = "$",
	["shift+6"] = "^",
	["shift+["] = "{",
	["shift+]"] = "}",
	["shift+9"] = "(",
	["shift+0"] = ")",
	["shift+/"] = "?",
}
local MOTIONS: { [string]: boolean } = {
	h = true,
	j = true,
	k = true,
	l = true,
	w = true,
	b = true,
	e = true,
	W = true,
	B = true,
	E = true,
	["0"] = true,
	["^"] = true,
	["$"] = true,
	["{"] = true,
	["}"] = true,
	["("] = true,
	[")"] = true,
}
local BACKWARD: { [string]: boolean } = { h = true, k = true, b = true, B = true, ["{"] = true, ["("] = true }
local LEFTWARD: { [string]: boolean } = { h = true, b = true, B = true }

local copy = {}

local active: Session? = nil
local suspended: Session? = nil
local opening: Opening? = nil
local pick: Picked? = nil
local notes: Notes? = nil
local handle: (ev: panel.Event, cx: WindowCx) -> ()
local pressed: hold.Press
local closed: (cx: WindowCx?) -> ()
local LOADING: types.Body = {
	mode = "normal",
	count = "",
	query = "",
	backward = false,
	hint = "",
	line = 0,
	lines = 0,
	selected = nil,
	match = nil,
	comments = 0,
	on_comment = false,
}

local shown = panel.define({
	id = "copy",
	keep = false,
	corner = "bottom",
	width = 560,
	event = function(ev: panel.Event, cx: WindowCx)
		handle(ev, cx)
	end,
	closed = function(cx: WindowCx?)
		closed(cx)
	end,
})

local function document(s: Session): Doc
	local t = s.term
	if t then
		return t.doc
	end
	return (s.chat :: chat.Chat).doc
end

local function selection_text(s: Session): string
	local anchor = s.anchor
	local from = anchor or s.at
	local linewise = anchor == nil or s.linewise
	local c = s.chat
	if c then
		return chat.text(c, from, s.at, linewise)
	end
	return doc.selected(document(s), from, s.at, linewise)
end

local function body(s: Session): types.Body
	local d = document(s)
	local anchor = s.anchor
	local line = s.at.row - d.first + 1
	local selected: { lines: number, chars: number }? = nil
	if anchor then
		local text = selection_text(s)
		selected = { lines = math.abs(anchor.row - s.at.row) + 1, chars = utf8.len(text) or #text }
	end
	local mode: types.Mode = if s.searching
		then "search"
		elseif anchor == nil then "normal"
		elseif s.linewise then "line"
		else "visual"
	return {
		mode = mode,
		count = s.count,
		query = if s.searching then s.draft else s.query,
		backward = s.backward,
		hint = s.hint,
		line = line,
		lines = math.max(line, motion.last_row(d) - d.first + 1),
		selected = selected,
		match = s.match,
		comments = s.comments,
		on_comment = s.under ~= nil,
	}
end

local function anchors(s: Session): { Anchor }
	local provider = notes
	if provider == nil then
		return {}
	end
	local d = document(s)
	local held = s.anchored
	if held and held.doc == d and held.first == d.first and held.last == d.last then
		return held.list
	end
	local list = provider.anchors(s.pane, doc.list(d))
	s.anchored = { doc = d, first = d.first, last = d.last, list = list }
	return list
end

local function under(s: Session): string?
	local list = anchors(s)
	local row = s.at.row - document(s).first + 1
	for at = #list, 1, -1 do
		for _, span in list[at].spans do
			if span.row == row and s.at.col >= span.from and s.at.col < span.to then
				return list[at].id
			end
		end
	end
	return nil
end

local function annotate(cx: WindowCx, s: Session)
	local provider = notes
	if provider then
		s.comments = provider.count(cx, s.pane)
		s.under = under(s)
		provider.hover(cx, s.pane, s.under)
	end
end

local function sought(s: Session): string
	return if s.searching then s.draft else s.query
end

local function paint(s: Session)
	local t = s.term
	if t then
		local hits = motion.matches(t.doc, sought(s), t.top, t.top + t.height - 1)
		terminal.paint(t, s.at, s.anchor, s.linewise, hits)
	end
end

local function retake(cx: WindowCx, s: Session)
	if shown.focused then
		panel.update(shown, body(s))
	else
		panel.open(shown, cx, body(s), true)
	end
end

local function place(s: Session, pos: Pos)
	local c = s.chat
	local at = if c then chat.land(c, pos) else pos
	s.at = at
	s.want = doc.cells(doc.line(document(s), at.row), at.col)
end

local function seek_again(s: Session, hunt: Hunt)
	local d = document(s)
	local here = motion.matches(d, hunt.query, s.at.row, s.at.row)
	for _, match in here do
		if match.col == s.at.col then
			return
		end
	end
	local edge = if hunt.back then #doc.line(d, s.at.row) + 1 else -1
	local found = motion.next(d, hunt.query, { row = s.at.row, col = edge }, hunt.back)
	if found then
		place(s, { row = found.row, col = found.col })
	else
		s.hunt = nil
		s.hint = "Not found: " .. hunt.query
	end
end

local function resync(cx: WindowCx, s: Session, c: chat.Chat)
	local held = c.doc
	local hunt = s.hunt
	local same: boolean
	s.at, s.anchor, same = chat.sync(cx, c, s.at, s.anchor, if hunt == nil then nil elseif hunt.back then -1 else 1)
	if c.doc == held then
		return
	end
	s.anchored = nil
	if hunt then
		seek_again(s, hunt)
	elseif not same then
		s.want = 0
	end
	if s.match then
		s.match = motion.tally(c.doc, sought(s), s.at)
	end
end

local function settled(s: Session, c: chat.Chat): chat.Settle
	return function(cx: WindowCx): Pos?
		if active ~= s then
			return nil
		end
		resync(cx, s, c)
		chat.draw(cx, c, s.at, s.anchor, s.linewise, sought(s))
		annotate(cx, s)
		retake(cx, s)
		return s.at
	end
end

type Follow = "keep" | "center" | "stay"

local function present(cx: WindowCx, s: Session, follow: Follow)
	local t = s.term
	local c = s.chat
	if t then
		if follow ~= "stay" then
			terminal.show(cx, t, s.at.row, follow == "center")
		end
		paint(s)
	elseif c then
		chat.draw(cx, c, s.at, s.anchor, s.linewise, sought(s))
		if follow ~= "stay" then
			chat.follow(cx, c, s.at, follow, settled(s, c))
		else
			chat.check(c, settled(s, c))
		end
	end
	annotate(cx, s)
	retake(cx, s)
end

local function reset(s: Session)
	s.anchor = nil
	s.match = nil
	s.hint = "Screen changed"
	place(s, doc.clamp(document(s), s.at))
end

local function refresh(cx: WindowCx, s: Session): boolean
	s.anchored = nil
	local t = s.term
	if t and not terminal.refresh(cx, t) then
		reset(s)
		return false
	end
	return true
end

local function sync(cx: WindowCx, s: Session): boolean
	local c = s.chat
	if c then
		resync(cx, s, c)
	end
	local t = s.term
	if t == nil then
		return false
	end
	local found = terminal.sync(cx, t)
	if found == "rebuilt" then
		reset(s)
	end
	return found ~= "same"
end

local function later(s: Session, run: (cx: WindowCx) -> ())
	tern.timer(0, function(cx: WindowCx?)
		if cx == nil or active ~= s then
			return
		elseif cx.session:focused() == s.pane then
			run(cx)
		else
			s.loading = false
			s.hint = ""
		end
	end)
end

local function with_all(cx: WindowCx, s: Session, after: (cx: WindowCx) -> ())
	local t = s.term
	if t == nil then
		after(cx)
		return
	end
	sync(cx, s)
	if terminal.load(cx, t) then
		s.loading = true
		s.hint = "Loading…"
		retake(cx, s)
		later(s, function(next: WindowCx)
			with_all(next, s, after)
		end)
		return
	end
	if s.loading then
		s.loading = false
		s.hint = ""
	end
	refresh(cx, s)
	later(s, function(next: WindowCx)
		terminal.wraps(next, t)
		later(s, after)
	end)
end

local function not_found(s: Session, query: string): string
	local t = s.term
	if t and not t.complete then
		return `Not in the last {t.doc.last - t.doc.first + 1} lines: {query}`
	end
	return "Not found: " .. query
end

local function move(cx: WindowCx, s: Session, key: string, count: number?)
	local function compute(): (Pos, number)
		return motion.move(document(s), s.at, s.want, key, count)
	end
	local pos, want = compute()
	local t = s.term
	if t and BACKWARD[key] then
		while pos.row <= t.doc.first + 1 and terminal.extend(cx, t) do
			pos, want = compute()
		end
	end
	local c = s.chat
	if c then
		while LEFTWARD[key] and chat.veiled(c, pos) do
			local further, further_want = motion.move(c.doc, pos, want, key)
			if further.row == pos.row and further.col == pos.col then
				break
			end
			pos, want = further, further_want
		end
		pos = chat.land(c, pos)
	end
	s.at = pos
	s.want = want
end

local function jump(cx: WindowCx, s: Session, key: string, count: number?)
	local function go(next: WindowCx)
		move(next, s, key, count)
		present(next, s, "center")
	end
	if key == "G" and count == nil then
		local t = s.term
		if t then
			terminal.view(cx, t, t.doc.last)
		end
		refresh(cx, s)
		go(cx)
		return
	end
	with_all(cx, s, go)
end

local function page(cx: WindowCx, s: Session, direction: number, full: boolean)
	local t = s.term
	local c = s.chat
	local from = s.at.row
	local rows = if t
		then if full then t.height - 1 else t.height // 2
		elseif c then math.abs(chat.page(c, s.at, direction, full) - from)
		else 0
	move(cx, s, if direction < 0 then "k" else "j", rows)
	present(cx, s, "center")
end

local function roll(cx: WindowCx, s: Session, direction: number, count: number)
	local t = s.term
	if t == nil then
		local held = chat.roll(cx, s.chat :: chat.Chat, s.at, direction * count * CHAT_STEP)
		if held ~= s.at.row then
			move(cx, s, if held < s.at.row then "k" else "j", math.abs(held - s.at.row))
		end
		present(cx, s, "stay")
		return
	end
	terminal.scroll(cx, t, direction * count)
	local row = math.clamp(s.at.row, t.top, t.top + t.height - 1)
	if row ~= s.at.row then
		move(cx, s, if row < s.at.row then "k" else "j", math.abs(row - s.at.row))
	end
	present(cx, s, "stay")
end

local function search(cx: WindowCx, s: Session, back: boolean, count: number)
	with_all(cx, s, function(next: WindowCx)
		local d = document(s)
		local total = motion.tally(d, s.query, s.at).total
		if total == 0 then
			s.hint = not_found(s, s.query)
			present(next, s, "keep")
			return
		end
		for _ = 1, (count - 1) % total + 1 do
			local found = motion.next(d, s.query, s.at, back)
			if found then
				place(s, { row = found.row, col = found.col })
			end
		end
		s.hunt = { query = s.query, back = back }
		s.match = motion.tally(d, s.query, s.at)
		present(next, s, "center")
	end)
end

local function comment_jump(cx: WindowCx, s: Session, back: boolean)
	with_all(cx, s, function(next: WindowCx)
		s.anchored = nil
		local d = document(s)
		local found: { motion.Match } = {}
		for _, anchor in anchors(s) do
			local span = anchor.spans[1]
			local row = d.first + span.row - 1
			local line = doc.line(d, row)
			local col = math.max(span.from, (string.find(line, "%S") or 1) - 1)
			found[#found + 1] = { row = row, col = col, to_row = row, to_col = col }
		end
		table.sort(found, doc.earlier)
		local index = motion.seek(found, s.at, back)
		if index then
			place(s, doc.clamp(d, found[index]))
		else
			s.hint = "No comments yet"
		end
		present(next, s, if index then "center" else "keep")
	end)
end

local function prepare(cx: WindowCx, s: Session): boolean
	local t = s.term
	if t == nil then
		return true
	end
	if not refresh(cx, s) then
		present(cx, s, "keep")
		return false
	end
	terminal.wraps(cx, t)
	return true
end

local function yank(cx: WindowCx, s: Session)
	if not prepare(cx, s) then
		return
	end
	local text = selection_text(s)
	panel.close(shown, cx)
	cx:copy(text)
	cx:toast("success", "Copied", `{utf8.len(text) or #text} characters`)
end

local function comment(cx: WindowCx, s: Session)
	if not prepare(cx, s) then
		return
	end
	local anchor = s.anchor
	local provider = notes
	if anchor == nil and provider then
		local id = under(s)
		if id then
			s.commenting = true
			present(cx, s, "keep")
			provider.edit(cx, id)
			return
		end
	end
	if anchor == nil and string.find(doc.line(document(s), s.at.row), "%S") == nil then
		s.hint = "Nothing to comment on this line"
		present(cx, s, "keep")
		return
	end
	local first, last = doc.ordered(anchor or s.at, s.at)
	local c = s.chat
	local ranges: { NoteRange }? = nil
	local rows: { string }? = nil
	if c then
		local found = chat.ranges(c, first, last, anchor == nil or s.linewise)
		ranges = table.move(found, 1, math.min(#found, 16), 1, {})
	else
		local touched: { string } = {}
		for row = first.row, last.row do
			touched[#touched + 1] = doc.line(document(s), row)
		end
		rows = touched
	end
	pick = { pane = s.pane, text = selection_text(s), ranges = ranges, rows = rows }
	s.commenting = true
	present(cx, s, "keep")
	cx:action("plugin.workspace.annotate")
end

local function uncomment(cx: WindowCx, s: Session)
	local provider = notes
	local id = if s.anchor == nil then under(s) else nil
	if provider and id then
		provider.remove(cx, id)
	else
		s.hint = "No comment here"
	end
	present(cx, s, "keep")
end

local function deliver(cx: WindowCx, s: Session, send: boolean)
	local provider = notes
	if provider == nil or provider.count(cx, s.pane) == 0 then
		s.hint = "No comments yet"
		present(cx, s, "keep")
		return
	end
	provider.deliver(cx, send)
end

local function visual(cx: WindowCx, s: Session, linewise: boolean)
	if s.anchor ~= nil and s.linewise == linewise then
		s.anchor = nil
	else
		s.anchor = s.anchor or s.at
		s.linewise = linewise
	end
	present(cx, s, "keep")
end

local function starting_at(s: Session, origin: Origin): Pos
	local c = s.chat
	if c and origin.line then
		return chat.at_line(c, origin.line, origin.at.col)
	end
	return doc.clamp(document(s), origin.at)
end

local function return_to(cx: WindowCx, s: Session, origin: Origin)
	s.at = starting_at(s, origin)
	s.want = origin.want
	s.match = nil
	s.hunt = nil
	local t = s.term
	local c = s.chat
	if t then
		terminal.view(cx, t, origin.top)
		paint(s)
	elseif c and origin.place then
		chat.draw(cx, c, s.at, s.anchor, s.linewise, sought(s))
		chat.back(cx, c, origin.place, settled(s, c))
	end
	annotate(cx, s)
	retake(cx, s)
end

local function preview(cx: WindowCx, s: Session, origin: Origin)
	local d = document(s)
	local found = motion.next(d, s.draft, starting_at(s, origin), s.backward)
	if found == nil then
		s.hint = if s.draft == "" then "" else not_found(s, s.draft)
		return_to(cx, s, origin)
		return
	end
	s.hint = ""
	s.hunt = { query = s.draft, back = s.backward }
	place(s, { row = found.row, col = found.col })
	s.match = motion.tally(d, s.draft, s.at)
	present(cx, s, "center")
end

local function end_search(s: Session)
	s.searching = false
	s.submitted = false
	s.origin = nil
	hold.set(true, pressed)
end

local function confirm_search(cx: WindowCx, s: Session, origin: Origin)
	local draft = s.draft
	end_search(s)
	if draft ~= "" then
		s.query = draft
		s.hint = if s.hunt then "" else not_found(s, draft)
		present(cx, s, if s.hunt then "center" else "keep")
	elseif s.query ~= "" then
		search(cx, s, s.backward, 1)
	else
		s.backward = origin.backward
		present(cx, s, "keep")
	end
end

local function cancel_search(cx: WindowCx, s: Session, origin: Origin)
	end_search(s)
	s.backward = origin.backward
	s.hint = ""
	return_to(cx, s, origin)
end

local function search_ready(cx: WindowCx, s: Session, origin: Origin)
	if s.origin ~= origin then
		return
	elseif s.draft ~= "" then
		preview(cx, s, origin)
	end
	if s.submitted then
		confirm_search(cx, s, origin)
	end
end

local function warm_chat(cx: WindowCx, s: Session, c: chat.Chat, origin: Origin)
	s.loading = not chat.warm(c)
	if not s.loading then
		search_ready(cx, s, origin)
		return
	end
	tern.timer(0, function(next: WindowCx?)
		if next and active == s and s.origin == origin then
			warm_chat(next, s, c, origin)
		end
	end)
end

local function start_search(cx: WindowCx, s: Session, back: boolean)
	local c = s.chat
	local t = s.term
	local origin: Origin = {
		at = s.at,
		line = if c then chat.line_of(c, s.at) else nil,
		want = s.want,
		top = if t then t.top else 0,
		place = if c then chat.place(c, s.at) else nil,
		backward = s.backward,
	}
	s.origin = origin
	s.searching = true
	s.submitted = false
	hold.set(false, pressed)
	s.backward = back
	s.draft = ""
	s.match = nil
	s.hunt = nil
	present(cx, s, "stay")
	if c then
		warm_chat(cx, s, c, origin)
		return
	end
	with_all(cx, s, function(next: WindowCx)
		search_ready(next, s, origin)
	end)
end

local function search_event(cx: WindowCx, s: Session, origin: Origin, ev: panel.Event)
	if ev.ev == "search.cancel" then
		if s.chat then
			s.loading = false
		end
		cancel_search(cx, s, origin)
	elseif ev.ev == "search.submit" then
		if s.loading then
			s.submitted = true
		else
			confirm_search(cx, s, origin)
		end
	else
		s.draft = ev.value
		if s.loading then
			panel.update(shown, body(s))
		else
			preview(cx, s, origin)
		end
	end
end

local function counting(s: Session, key: string): boolean
	return string.match(key, "^%d$") ~= nil and not (s.count == "" and key == "0")
end

local function command(cx: WindowCx, s: Session, key: string)
	if counting(s, key) then
		s.count = tostring(math.min(MAX_COUNT, tonumber(s.count .. key) :: number))
		panel.update(shown, body(s))
		return
	end
	local count = tonumber(s.count)
	s.count = ""
	s.hint = ""
	s.hunt = nil
	if key ~= "n" and key ~= "N" then
		s.match = nil
	end
	sync(cx, s)
	if MOTIONS[key] then
		move(cx, s, key, count)
		present(cx, s, "keep")
	elseif key == "g" or key == "G" then
		jump(cx, s, key, count)
	elseif key == "v" or key == "V" then
		visual(cx, s, key == "V")
	elseif key == "o" then
		local anchor = s.anchor
		if anchor then
			s.anchor = s.at
			place(s, anchor)
			present(cx, s, "keep")
		end
	elseif key == "ctrl+d" or key == "ctrl+u" then
		page(cx, s, if key == "ctrl+d" then 1 else -1, false)
	elseif key == "ctrl+f" or key == "ctrl+b" then
		page(cx, s, if key == "ctrl+f" then 1 else -1, true)
	elseif key == "ctrl+e" or key == "ctrl+y" then
		roll(cx, s, if key == "ctrl+e" then 1 else -1, count or 1)
	elseif key == "/" or key == "?" then
		start_search(cx, s, key == "?")
	elseif key == "n" or key == "N" then
		if s.query ~= "" then
			search(cx, s, s.backward ~= (key == "N"), count or 1)
		end
	elseif key == "[" or key == "]" then
		comment_jump(cx, s, key == "[")
	elseif key == "y" or key == "enter" then
		yank(cx, s)
	elseif key == "c" then
		comment(cx, s)
	elseif key == "x" then
		uncomment(cx, s)
	elseif key == "ctrl+enter" or key == "shift+enter" then
		deliver(cx, s, key == "ctrl+enter")
	elseif key == "escape" and s.anchor ~= nil then
		s.anchor = nil
		present(cx, s, "keep")
	elseif key == "escape" or key == "q" then
		panel.close(shown, cx)
	else
		present(cx, s, "keep")
	end
end

function handle(ev: panel.Event, cx: WindowCx)
	local waiting = opening
	if waiting then
		if ev.ev == "key:escape" or ev.ev == "key:q" then
			panel.close(shown, cx)
		elseif string.sub(ev.ev, 1, 4) == "key:" then
			waiting.early[#waiting.early + 1] = ev.ev
		end
		return
	end
	local s = active
	if s == nil or cx.session:focused() ~= s.pane then
		return
	end
	local origin = s.origin
	if string.sub(ev.ev, 1, 7) == "search." then
		if origin then
			search_event(cx, s, origin, ev)
		end
	elseif not s.loading and origin == nil and string.sub(ev.ev, 1, 4) == "key:" then
		s.commenting = false
		local chord = string.sub(ev.ev, 5)
		command(cx, s, ALIASES[chord] or chord)
	end
end

function pressed(cx: WindowCx, chord: string)
	handle({ ev = "key:" .. chord, value = "" }, cx)
end

local function leave(cx: WindowCx?, s: Session)
	local t = s.term
	local c = s.chat
	if c then
		chat.clear(cx, c)
		return
	end
	terminal.clear()
	if cx then
		local provider = notes
		if provider then
			provider.hover(cx, nil, nil)
		end
	end
	if t == nil or cx == nil or cx.session:pane(t.pane) == nil then
		return
	end
	local focused = cx.session:focused()
	if focused == t.pane then
		terminal.close(cx, t)
		return
	end
	cx.layout:focus(t.pane)
	terminal.close(cx, t)
	if focused then
		cx.layout:focus(focused)
	end
end

function closed(cx: WindowCx?)
	opening = nil
	hold.set(false, pressed)
	local s = active
	if s == nil then
		return
	end
	active = nil
	if not s.commenting or cx == nil then
		leave(cx, s)
		return
	end
	suspended = s
	terminal.clear()
	local provider = notes
	if provider then
		provider.hover(cx, nil, nil)
	end
	local c = s.chat
	if c then
		chat.clear(cx, c)
	end
end

local function watch(s: Session, run: number, misses: number)
	tern.timer(POLL_MS, function(cx: WindowCx?)
		if cx == nil or active ~= s or s.run ~= run then
			return
		end
		local t = s.term
		local missed = if shown.focused then 0 else misses + 1
		if cx.session:focused() ~= s.pane or missed >= MAX_MISSES then
			panel.close(shown, cx)
			return
		end
		watch(s, run, missed)
		if t ~= nil and not s.loading and sync(cx, s) then
			paint(s)
			annotate(cx, s)
			panel.update(shown, body(s))
		end
	end)
end

local function session_for(cx: WindowCx, pane: number): Session?
	local info = cx.session:pane(pane)
	if info == nil then
		return nil
	end
	local tree = cx.session:surface(pane, { depth = 1 })
	local talking = info.kind ~= "terminal" and type(tree) == "table" and tree.main ~= nil
	local c = if talking then chat.open(cx, pane) else nil
	local t = if c == nil and screen.is_grid(cx, pane) then terminal.open(cx, pane) else nil
	if c == nil and t == nil then
		c = chat.open(cx, pane)
	end
	local at: Pos
	if c then
		at = chat.start(cx, c)
	elseif t then
		local row = t.top + t.height - 1
		while row > t.top and string.find(doc.line(t.doc, row), "%S") == nil do
			row -= 1
		end
		at = { row = row, col = 0 }
	else
		return nil
	end
	return {
		pane = pane,
		term = t,
		chat = c,
		at = at,
		want = 0,
		anchor = nil,
		linewise = false,
		count = "",
		searching = false,
		backward = false,
		draft = "",
		query = "",
		origin = nil,
		submitted = false,
		hunt = nil,
		hint = "",
		match = nil,
		loading = false,
		commenting = false,
		anchored = nil,
		comments = 0,
		under = nil,
		run = 0,
	}
end

local function show(cx: WindowCx, s: Session)
	active = s
	s.run += 1
	hold.set(true, pressed)
	present(cx, s, "keep")
	watch(s, s.run, 0)
end

local function copyable(cx: WindowCx, pane: number): boolean
	if screen.is_grid(cx, pane) then
		return true
	end
	local tree = cx.session:surface(pane, { depth = 1 })
	return type(tree) == "table" and tree.main ~= nil
end

local function refuse(cx: WindowCx)
	cx:toast("info", "Copy mode needs a terminal or a chat with text")
end

local function replay(s: Session, early: { string }, at: number)
	local name = early[at]
	if name == nil then
		return
	end
	tern.timer(0, function(cx: WindowCx?)
		if cx and active == s then
			handle({ ev = name, value = "" }, cx)
			replay(s, early, at + 1)
		end
	end)
end

local function finish_opening(cx: WindowCx, waiting: Opening)
	local s = if cx.session:focused() == waiting.pane then session_for(cx, waiting.pane) else nil
	if s == nil then
		panel.close(shown, cx)
		refuse(cx)
		return
	end
	opening = nil
	show(cx, s)
	replay(s, waiting.early, 1)
end

local function start(cx: WindowCx)
	local held = suspended
	if held then
		suspended = nil
		leave(cx, held)
	end
	local pane = cx.session:focused()
	if pane == nil or not copyable(cx, pane) then
		refuse(cx)
		return
	end
	hold.set(true, pressed)
	panel.open(shown, cx, LOADING, true)
	local waiting: Opening = { pane = pane, early = {} }
	opening = waiting
	tern.timer(0, function(next: WindowCx?)
		if next and opening == waiting then
			finish_opening(next, waiting)
		end
	end)
end

function copy.finish(cx: WindowCx)
	local s = active or suspended
	if s == nil then
		return
	end
	local t = s.term
	if t then
		t.follow = true
	end
	if s == suspended then
		suspended = nil
		leave(cx, s)
	else
		panel.close(shown, cx)
	end
	if s.chat and cx.session:focused() == s.pane then
		cx:action("scroll_bottom")
	end
end

function copy.resume(cx: WindowCx, saved: boolean)
	local s = suspended
	if s == nil or active ~= nil or cx.session:focused() ~= s.pane then
		return
	end
	suspended = nil
	s.commenting = false
	s.hint = ""
	s.count = ""
	if saved then
		s.anchor = nil
	end
	s.anchored = nil
	sync(cx, s)
	show(cx, s)
end

function copy.changed(cx: WindowCx)
	local s = active
	if s then
		s.anchored = nil
		annotate(cx, s)
		panel.update(shown, body(s))
	end
end

function copy.picked(): Picked?
	local held = pick
	pick = nil
	return held
end

function copy.notes(provider: Notes)
	notes = provider
end

tern.on("focus", function(ev: { pane: number }, cx: WindowCx)
	local s = active
	if s and ev.pane ~= s.pane then
		panel.close(shown, cx)
	end
	local held = suspended
	if held and ev.pane ~= held.pane then
		suspended = nil
		leave(cx, held)
	end
end)

tern.on("pane_closed", function(ev: { pane: number }, cx: WindowCx)
	local held = suspended
	if held and held.pane == ev.pane then
		suspended = nil
	end
	local s = active
	if s and s.pane == ev.pane then
		panel.close(shown, cx)
	end
end)

tern.command({
	id = "copy_mode",
	title = "Copy mode",
	icon = "workspace-rail",
	run = function(cx: WindowCx)
		if active == nil and opening == nil then
			start(cx)
		else
			panel.close(shown, cx)
		end
	end,
})

return copy
