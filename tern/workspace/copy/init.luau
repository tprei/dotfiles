--!strict
local panel = require("./panel/window")
local screen = require("./terminal/screen")
local types = require("./copy/types")
local doc = require("./copy/doc")
local motion = require("./copy/motion")
local terminal = require("./copy/terminal")
local page = require("./copy/page")
local peek = require("./copy/peek")
local reader = require("./copy/reader")
local hold = require("./copy/hold")
local store = require("./comments/store")

type Doc = doc.Doc
type Pos = doc.Pos
type Spot = page.Spot

export type Picked = { pane: number, text: string, ranges: { NoteRange }?, rows: { string }? }
export type Anchor = { id: string, spans: { { row: number, from: number, to: number } } }
export type Notes = {
	anchors: (pane: number, rows: { string }) -> { Anchor },
	written: (cx: WindowCx, pane: number) -> { store.Comment },
	count: (cx: WindowCx, pane: number) -> number,
	hover: (cx: WindowCx, pane: number?, id: string?) -> (),
	edit: (cx: WindowCx, id: string) -> (),
	remove: (cx: WindowCx, id: string) -> (),
	deliver: (cx: WindowCx, send: boolean) -> (),
}
type Anchored = { doc: Doc, first: number, last: number, list: { Anchor }, written: { store.Comment } }
type Opening = { pane: number, early: { string } }
type Origin = { at: Pos, want: number, top: number, backward: boolean }
type Carry = { at: Spot?, top: Spot?, anchor: Spot?, origin: Spot? }
type Sheet = { page: page.Page, reader: reader.Reader, cols: number, rows: number, carry: Carry? }
type Load = { at: number, run: (cx: WindowCx) -> () }

type Session = {
	pane: number,
	term: terminal.Term?,
	sheet: Sheet?,
	at: Pos,
	want: number,
	anchor: Pos?,
	linewise: boolean,
	count: string,
	scroll: number?,
	searching: boolean,
	backward: boolean,
	draft: string,
	query: string,
	origin: Origin?,
	submitted: boolean,
	hint: string,
	match: { at: number, total: number }?,
	loading: Load?,
	queue: { string },
	settling: boolean,
	commenting: boolean,
	copying: boolean,
	paused: boolean,
	rebuilds: number,
	anchored: Anchored?,
	comments: number,
	under: string?,
	run: number,
}

local POLL_MS = 150
local SETTLE_MS = 16
local MAX_MISSES = 2
local MAX_COUNT = 9999
local MAX_ROWS = 30000
local MAX_COUNTED = 1000
local MAX_RANGES = 16
local NOTE_ROWS = 4
local STALL_SECONDS = 1
local MAX_REBUILDS = 3
local SAMPLE_SECONDS = 0.05
local PRINTING_SECONDS = 0.5
local LOAD_HINT = "Loading…"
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
local NEEDS_TEXT: { [string]: boolean } = { y = true, enter = true, c = true, x = true }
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
local FAR: { [string]: boolean } = { ["{"] = true, ["("] = true }
local FORWARD: { [string]: boolean } =
	{ j = true, w = true, W = true, e = true, E = true, ["}"] = true, [")"] = true }

local copy = {}

local active: Session? = nil
local suspended: Session? = nil
local opening: Opening? = nil
local pick: Picked? = nil
local notes: Notes? = nil
local handle: (ev: panel.Event, cx: WindowCx) -> ()
local closed: (cx: WindowCx?) -> ()
local check: (cx: WindowCx, s: Session) -> ()
local command: (cx: WindowCx, s: Session, key: string) -> ()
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
	return (s.sheet :: Sheet).page.doc
end

local function height_of(s: Session): number
	local t = s.term
	return if t then t.height else (s.sheet :: Sheet).page.height
end

local function selection_text(s: Session): string
	local anchor = s.anchor
	local from = anchor or s.at
	local linewise = anchor == nil or s.linewise
	local sheet = s.sheet
	if sheet then
		return page.text(sheet.page, from, s.at, linewise)
	end
	return doc.selected(document(s), from, s.at, linewise)
end

local function body(s: Session): types.Body
	local d = document(s)
	local anchor = s.anchor
	local sheet = s.sheet
	local whole = sheet == nil or (sheet.page.complete and not sheet.page.capped)
	local line = s.at.row - d.first + 1
	local selected: { lines: number, chars: number? }? = nil
	if anchor then
		local lines = math.abs(anchor.row - s.at.row) + 1
		local text = if lines <= MAX_COUNTED then selection_text(s) else nil
		selected = { lines = lines, chars = if text then utf8.len(text) or #text else nil }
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
		lines = if whole then math.max(line, motion.last_row(d) - d.first + 1) else 0,
		selected = selected,
		match = s.match,
		comments = s.comments,
		on_comment = s.under ~= nil,
	}
end

local function on_page(p: page.Page, written: { store.Comment }): { Anchor }
	local list: { Anchor } = {}
	for _, comment in written do
		local spans = if comment.ref == nil then page.spans(p, comment.ranges) else {}
		if #spans > 0 then
			list[#list + 1] = { id = comment.id, spans = spans }
		end
	end
	return list
end

local function anchors(cx: WindowCx, s: Session): { Anchor }
	local provider = notes
	if provider == nil then
		return {}
	end
	local d = document(s)
	local held = s.anchored
	if held and held.doc == d and held.first == d.first and held.last == d.last then
		return held.list
	end
	local sheet = s.sheet
	local written = provider.written(cx, s.pane)
	local list = if sheet then on_page(sheet.page, written) else provider.anchors(s.pane, doc.list(d))
	s.anchored = { doc = d, first = d.first, last = d.last, list = list, written = written }
	return list
end

local function under(cx: WindowCx, s: Session): string?
	local t = s.term
	local provider = notes
	local list = if t and provider then provider.anchors(s.pane, terminal.rows(t)) else anchors(cx, s)
	local row = s.at.row - (if t then t.top else document(s).first) + 1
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
		s.under = under(cx, s)
		if s.term then
			provider.hover(cx, s.pane, s.under)
		end
	end
end

local function sought(s: Session): string
	return if s.searching then s.draft else s.query
end

local function marks_of(s: Session, p: page.Page): { types.Mark }
	local d = p.doc
	local low, high = p.top - p.height, p.top + 2 * p.height
	local out: { types.Mark } = {}
	local function mark(spans: { doc.Span }, class: string, above: number)
		for _, span in spans do
			local row = span.row + above
			if row >= low and row <= high then
				out[#out + 1] = { row = row, from = span.from, to = span.to, class = class }
			end
		end
	end
	local held = s.anchored
	if held then
		for _, anchor in held.list do
			mark(anchor.spans, "m-note", d.first - 1)
		end
	end
	local anchor = s.anchor
	if anchor then
		mark(doc.cover(d, anchor, s.at, s.linewise, low, high), "m-sel", 0)
	end
	for _, hit in motion.matches(d, sought(s), low, high) do
		local class = if hit.row == s.at.row and hit.col == s.at.col then "m-now" else "m-hit"
		mark(doc.cover(d, hit, { row = hit.to_row, col = hit.to_col }, false, low, high), class, 0)
	end
	mark(doc.cover(d, s.at, s.at, false, low, high), "m-cur", 0)
	return out
end

local function note_of(s: Session, p: page.Page): types.Note?
	local held = s.anchored
	if held == nil or s.under == nil then
		return nil
	end
	local first, last = s.at.row, s.at.row
	for _, anchor in held.list do
		if anchor.id == s.under then
			first = p.doc.first - 1 + anchor.spans[1].row
			last = p.doc.first - 1 + anchor.spans[#anchor.spans].row
		end
	end
	local above = s.at.row > p.top + p.height // 2
	local row = if above
		then math.max(first, p.top + NOTE_ROWS)
		else math.min(last, page.last_shown(p) - NOTE_ROWS)
	for _, comment in held.written do
		if comment.id == s.under then
			return { row = row, text = comment.note, above = above }
		end
	end
	return nil
end

local function paint(s: Session)
	local t = s.term
	local sheet = s.sheet
	if t then
		local hits = motion.matches(t.doc, sought(s), t.top, t.top + t.height - 1)
		terminal.paint(t, s.at, s.anchor, s.linewise, hits)
	elseif sheet then
		reader.show(sheet.reader, sheet.page, marks_of(s, sheet.page), note_of(s, sheet.page))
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
	s.at = pos
	s.want = doc.cells(doc.line(document(s), pos.row), pos.col)
end

local function reset(s: Session)
	s.anchor = nil
	s.match = nil
	s.hint = "Screen changed"
	place(s, doc.clamp(document(s), s.at))
end

local function sync(cx: WindowCx, s: Session): terminal.Change
	local t = s.term
	if t == nil then
		return "same"
	end
	local depth, text = s.at.row - t.top, doc.line(t.doc, s.at.row)
	local change: terminal.Change = terminal.sync(cx, t)
	if change == "rebuilt" then
		s.rebuilds += 1
		s.at = { row = terminal.nearest(t, t.top + depth, text), col = s.at.col }
		reset(s)
	elseif change == "moved" then
		s.anchored = nil
		s.at = doc.clamp(document(s), s.at)
	end
	return change
end

local function settle(s: Session)
	local t = s.term
	if t == nil or s.settling or not terminal.restless(t) then
		return
	end
	s.settling = true
	tern.timer(SETTLE_MS, function(cx: WindowCx?)
		s.settling = false
		if cx and active == s and cx.session:focused() == s.pane then
			check(cx, s)
			settle(s)
		end
	end)
end

local function later(s: Session, run: (cx: WindowCx) -> ())
	tern.timer(0, function(cx: WindowCx?)
		if cx and active == s and cx.session:focused() == s.pane then
			run(cx)
		end
	end)
end

local function halt(s: Session)
	s.loading = nil
	s.queue = {}
	s.hint = ""
end

local function pump(s: Session)
	later(s, function(cx: WindowCx)
		local key = s.queue[1]
		if s.origin then
			s.queue = {}
		elseif key and s.loading == nil then
			table.remove(s.queue, 1)
			pump(s)
			command(cx, s, key)
		end
	end)
end

local function finish(cx: WindowCx, s: Session, after: (cx: WindowCx) -> ())
	s.loading = nil
	if s.hint == LOAD_HINT then
		s.hint = ""
		panel.update(shown, body(s))
	end
	pump(s)
	after(cx)
end

local function carry_over(s: Session, p: page.Page, carry: Carry)
	local function find(spot: Spot?): Pos
		return (if spot then page.find(p, spot) else nil) or { row = p.doc.last, col = 0 }
	end
	s.at = find(carry.at)
	if s.anchor then
		s.anchor = find(carry.anchor)
	end
	page.view(p, find(carry.top).row)
	local origin = s.origin
	if origin then
		origin.at = find(carry.origin)
		origin.top = p.top
	end
end

local function fill(cx: WindowCx, s: Session, sheet: Sheet): boolean
	local p = sheet.page
	page.extend(cx, p)
	local carry = sheet.carry
	if carry and p.complete then
		sheet.carry = nil
		carry_over(s, p, carry)
		paint(s)
	elseif carry == nil and reader.short(sheet.reader, p) then
		paint(s)
	end
	return not p.complete
end

local function fill_rest(s: Session, sheet: Sheet)
	tern.timer(0, function(cx: WindowCx?)
		if cx == nil or active ~= s then
			return
		elseif fill(cx, s, sheet) then
			fill_rest(s, sheet)
		else
			panel.update(shown, body(s))
		end
	end)
end

local function pauses(cx: WindowCx, s: Session): boolean
	local change = sync(cx, s)
	s.paused = change == "lost" or (change ~= "same" and not s.paused)
	return s.paused
end

local function load_more(cx: WindowCx, s: Session): boolean
	local t = s.term
	if t then
		if s.rebuilds > MAX_REBUILDS then
			return false
		elseif pauses(cx, s) then
			return true
		elseif t.ended or t.deep then
			return terminal.load(cx, t)
		end
		terminal.load_down(cx, t)
		return true
	end
	return fill(cx, s, s.sheet :: Sheet)
end

local function next_step(s: Session, load: Load, run: (cx: WindowCx) -> ())
	later(s, function(cx: WindowCx)
		if s.loading == load then
			run(cx)
		end
	end)
end

local function load_while(
	cx: WindowCx,
	s: Session,
	more: (cx: WindowCx) -> boolean,
	after: (cx: WindowCx, load: Load) -> ()
)
	local load: Load = {
		at = os.clock(),
		run = function(next: WindowCx)
			load_while(next, s, more, after)
		end,
	}
	s.loading = load
	if not more(cx) then
		after(cx, load)
		return
	end
	if s.hint ~= LOAD_HINT then
		s.hint = LOAD_HINT
		retake(cx, s)
	end
	next_step(s, load, load.run)
end

local function when_steady(cx: WindowCx, s: Session, run: (cx: WindowCx, change: terminal.Change) -> ())
	local change: terminal.Change = sync(cx, s)
	if change == "same" or change == "moved" or change == "rebuilt" then
		run(cx, change)
		return
	end
	local checked = true
	load_while(cx, s, function(next: WindowCx): boolean
		change = if checked then "lost" else sync(next, s)
		checked = false
		return change == "lost"
	end, function(last: WindowCx)
		finish(last, s, function(next: WindowCx)
			run(next, change)
		end)
	end)
end

type Follow = "keep" | "center" | "stay"

local function present(cx: WindowCx, s: Session, follow: Follow)
	local t = s.term
	local sheet = s.sheet
	if t and follow ~= "stay" and terminal.far(t, s.at.row) then
		load_while(cx, s, function(next: WindowCx): boolean
			if pauses(next, s) then
				return true
			end
			local moved = terminal.approach(next, t, s.at.row)
			paint(s)
			return moved
		end, function(last: WindowCx)
			finish(last, s, function(next: WindowCx)
				present(next, s, follow)
			end)
		end)
		return
	elseif t and follow ~= "stay" then
		terminal.show(cx, t, s.at.row, follow == "center")
		s.at = doc.clamp(t.doc, s.at)
	elseif sheet and follow ~= "stay" then
		page.show(sheet.page, s.at.row, follow == "center")
	end
	annotate(cx, s)
	paint(s)
	retake(cx, s)
	settle(s)
end

local function find_wraps(cx: WindowCx, s: Session, load: Load, after: (cx: WindowCx) -> ())
	local t = s.term
	if t == nil then
		after(cx)
		return
	end
	terminal.wraps(cx, t)
	next_step(s, load, after)
end

local function with_wraps(cx: WindowCx, s: Session, after: (cx: WindowCx) -> ())
	load_while(cx, s, function(): boolean
		return false
	end, function(next: WindowCx, load: Load)
		find_wraps(next, s, load, function(last: WindowCx)
			finish(last, s, after)
		end)
	end)
end

local function with_all(cx: WindowCx, s: Session, after: (cx: WindowCx) -> ())
	local t = s.term
	if t then
		terminal.retry(t)
		s.rebuilds = 0
	end
	load_while(cx, s, function(next: WindowCx): boolean
		return load_more(next, s)
	end, function(_: WindowCx, load: Load)
		next_step(s, load, function(next: WindowCx)
			find_wraps(next, s, load, function(last: WindowCx)
				finish(last, s, function(steady: WindowCx)
					when_steady(steady, s, after)
				end)
			end)
		end)
	end)
end

local function not_found(s: Session, query: string): string
	local t = s.term
	local sheet = s.sheet
	local d = document(s)
	local lines = d.last - d.first + 1
	if t and not t.ended then
		return `Not in the nearest {lines} lines: {query}`
	elseif (t and not t.complete) or (sheet and sheet.page.capped) then
		return `Not in the last {lines} lines: {query}`
	end
	return "Not found: " .. query
end

local function move(cx: WindowCx, s: Session, key: string, count: number?)
	local pos, want = motion.move(document(s), s.at, s.want, key, count)
	local t = s.term
	if t and BACKWARD[key] and pos.row <= t.doc.first + 1 and not t.complete then
		terminal.reach(cx, t, t.doc.first - 1)
		pos, want = motion.move(t.doc, s.at, s.want, key, count)
	elseif t and FORWARD[key] and pos.row >= t.doc.last and not terminal.following(t) then
		terminal.reach(cx, t, t.doc.last + 1)
		pos, want = motion.move(t.doc, s.at, s.want, key, count)
	end
	s.at = pos
	s.want = want
end

local function short(s: Session, key: string, count: number?): boolean
	local t = s.term
	local d = document(s)
	if not BACKWARD[key] then
		return false
	elseif t and (t.complete or not (FAR[key] or (count or 1) > t.height)) then
		return false
	elseif t == nil and (s.sheet :: Sheet).page.complete then
		return false
	end
	return motion.move(d, s.at, s.want, key, count).row <= d.first + 1
end

local function travel(cx: WindowCx, s: Session, key: string, count: number?)
	local function go(next: WindowCx)
		move(next, s, key, count)
		present(next, s, "keep")
	end
	if short(s, key, count) then
		with_all(cx, s, go)
	else
		go(cx)
	end
end

local function busy(cx: WindowCx, s: Session): boolean
	local info = cx.session:pane(s.pane)
	return not (info and info.at_prompt)
end

local function go_down(cx: WindowCx, s: Session, t: terminal.Term)
	local total = if t.ended or s.anchor then nil else terminal.count(cx, t)
	local since = os.clock()
	local skipped = false
	terminal.retry(t)
	load_while(cx, s, function(next: WindowCx): boolean
		if pauses(next, s) then
			return true
		elseif not (t.ended or t.deep) then
			terminal.load_down(next, t)
			return true
		elseif s.anchor == nil then
			if total and os.clock() - since < SAMPLE_SECONDS then
				return true
			elseif total and total ~= terminal.count(next, t) then
				t.fed = os.clock()
			end
			terminal.skip_down(next, t, busy(next, s))
			skipped = true
			return false
		end
		local ended = terminal.read_down(next, t) or terminal.astray(t)
		local more = not ended and t.doc.last - t.doc.first < MAX_ROWS
		paint(s)
		return more
	end, function(last: WindowCx)
		finish(last, s, function(next: WindowCx)
			s.anchored = nil
			if not skipped then
				local printing = busy(next, s) and terminal.fed(t, PRINTING_SECONDS)
				terminal.view(next, t, if printing then t.bottom - 1 else t.bottom)
			end
			local pos, want = motion.move(t.doc, s.at, s.want, "G", nil)
			t.row = math.min(pos.row, t.top + t.height - 1)
			s.at = doc.clamp(t.doc, { row = t.row, col = pos.col })
			s.want = want
			present(next, s, "stay")
		end)
	end)
end

local function jump(cx: WindowCx, s: Session, key: string, count: number?)
	local t = s.term
	local function go(next: WindowCx)
		if t and key == "g" and count == nil and s.anchor == nil and not t.complete then
			terminal.skip_up(next, t)
			s.anchored = nil
		end
		move(next, s, key, count)
		present(next, s, if count then "center" else "keep")
	end
	if key == "g" or count then
		with_all(cx, s, go)
	elseif t then
		go_down(cx, s, t)
	else
		go(cx)
	end
end

local function turn(cx: WindowCx, s: Session, direction: number)
	travel(cx, s, if direction < 0 then "k" else "j", height_of(s) - 1)
end

local function scroll_half(cx: WindowCx, s: Session, direction: number, count: number?)
	s.scroll = count or s.scroll
	local rows = s.scroll or math.max(1, height_of(s) // 2)
	local key = if direction < 0 then "k" else "j"
	local function go(next: WindowCx)
		local t = s.term
		local sheet = s.sheet
		if t then
			terminal.view(next, t, t.top + direction * rows)
		elseif sheet then
			page.scroll(sheet.page, direction * rows)
		end
		move(next, s, key, rows)
		present(next, s, "keep")
	end
	if short(s, key, rows) then
		with_all(cx, s, go)
	else
		go(cx)
	end
end

local function pull_in(cx: WindowCx, s: Session, first: number, last: number)
	local row = math.clamp(s.at.row, first, last)
	if row ~= s.at.row then
		move(cx, s, if row < s.at.row then "k" else "j", math.abs(row - s.at.row))
	end
end

local function stay_within(cx: WindowCx, s: Session, first: number, last: number)
	pull_in(cx, s, first, last)
	present(cx, s, "stay")
end

function check(cx: WindowCx, s: Session)
	local t = s.term
	local change = if t and s.loading == nil then sync(cx, s) else "same"
	if t and (change == "moved" or change == "rebuilt") then
		pull_in(cx, s, t.top, t.top + t.height - 1)
		annotate(cx, s)
		paint(s)
		panel.update(shown, body(s))
	end
end

local function roll(cx: WindowCx, s: Session, direction: number, count: number)
	local sheet = s.sheet
	local t = s.term
	if sheet then
		local p = sheet.page
		page.scroll(p, direction * count)
		stay_within(cx, s, p.top, page.last_shown(p))
		return
	elseif t == nil then
		return
	end
	local function go(next: WindowCx)
		terminal.view(next, t, t.top + direction * count)
		stay_within(next, s, t.top, t.top + t.height - 1)
	end
	if direction < 0 and count > t.height and t.top - count < t.doc.first and not t.complete then
		with_all(cx, s, go)
	else
		go(cx)
	end
end

local function search(cx: WindowCx, s: Session, back: boolean, count: number)
	with_all(cx, s, function(next: WindowCx)
		local d = document(s)
		local steps = if count > 1 then (count - 1) % math.max(1, motion.tally(d, s.query, s.at).total) + 1 else 1
		for _ = 1, steps do
			local found = motion.next(d, s.query, s.at, back)
			if found == nil then
				s.hint = not_found(s, s.query)
				present(next, s, "keep")
				return
			end
			place(s, { row = found.row, col = found.col })
		end
		s.match = motion.tally(d, s.query, s.at)
		present(next, s, "center")
	end)
end

local function comment_jump(cx: WindowCx, s: Session, back: boolean)
	with_all(cx, s, function(next: WindowCx)
		s.anchored = nil
		local d = document(s)
		local found: { motion.Match } = {}
		for _, anchor in anchors(next, s) do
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

local function yank(cx: WindowCx, s: Session)
	local text = selection_text(s)
	if string.find(text, "%S") == nil then
		s.hint = "Nothing to copy here"
		present(cx, s, "keep")
		return
	end
	cx:copy(text)
	local load: Load = {
		at = os.clock(),
		run = function(next: WindowCx)
			next:toast("success", "Copied", `{utf8.len(text) or #text} characters`)
			panel.close(shown, next)
		end,
	}
	s.loading = load
	next_step(s, load, load.run)
end

local function comment(cx: WindowCx, s: Session)
	local anchor = s.anchor
	local provider = notes
	if anchor == nil and provider then
		local id = under(cx, s)
		if id then
			s.commenting = true
			present(cx, s, "keep")
			provider.edit(cx, id)
			return
		end
	end
	local text = selection_text(s)
	if string.find(text, "%S") == nil then
		s.hint = "Nothing to comment on here"
		present(cx, s, "keep")
		return
	end
	local first, last = doc.ordered(anchor or s.at, s.at)
	local sheet = s.sheet
	local ranges: { NoteRange }? = nil
	local rows: { string }? = nil
	if sheet then
		local found = page.ranges(sheet.page, first, last, anchor == nil or s.linewise)
		ranges = table.move(found, 1, math.min(#found, MAX_RANGES), 1, {})
	else
		local touched: { string } = {}
		for row = first.row, last.row do
			touched[#touched + 1] = doc.line(document(s), row)
		end
		rows = touched
	end
	pick = { pane = s.pane, text = text, ranges = ranges, rows = rows }
	s.commenting = true
	present(cx, s, "keep")
	cx:action("plugin.workspace.annotate")
end

local function uncomment(cx: WindowCx, s: Session)
	local provider = notes
	local id = if s.anchor == nil then under(cx, s) else nil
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

local function return_to(cx: WindowCx, s: Session, origin: Origin)
	s.at = doc.clamp(document(s), origin.at)
	s.want = origin.want
	s.match = nil
	local t = s.term
	local sheet = s.sheet
	if t then
		terminal.view(cx, t, origin.top)
		pull_in(cx, s, t.top, t.top + t.height - 1)
	elseif sheet then
		page.view(sheet.page, origin.top)
	end
	present(cx, s, "stay")
end

local function preview(cx: WindowCx, s: Session, origin: Origin)
	local d = document(s)
	local found = motion.next(d, s.draft, doc.clamp(d, origin.at), s.backward)
	if found == nil then
		s.hint = if s.draft == "" then "" else not_found(s, s.draft)
		return_to(cx, s, origin)
		return
	end
	s.hint = ""
	place(s, { row = found.row, col = found.col })
	s.match = motion.tally(d, s.draft, s.at)
	present(cx, s, "center")
end

local function end_search(s: Session)
	s.searching = false
	s.submitted = false
	s.origin = nil
end

local function confirm_search(cx: WindowCx, s: Session, origin: Origin)
	local draft = s.draft
	end_search(s)
	if draft ~= "" then
		s.query = draft
		s.hint = if s.match then "" else not_found(s, draft)
		present(cx, s, if s.match then "center" else "keep")
	elseif s.query ~= "" then
		search(cx, s, s.backward, 1)
	else
		s.backward = origin.backward
		present(cx, s, "keep")
	end
end

local function cancel_search(cx: WindowCx, s: Session, origin: Origin)
	end_search(s)
	if s.term then
		halt(s)
	end
	s.backward = origin.backward
	s.hint = ""
	when_steady(cx, s, function(next: WindowCx)
		return_to(next, s, origin)
	end)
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

local function start_search(cx: WindowCx, s: Session, back: boolean)
	local t = s.term
	local origin: Origin = {
		at = s.at,
		want = s.want,
		top = if t then t.top else (s.sheet :: Sheet).page.top,
		backward = s.backward,
	}
	s.origin = origin
	s.searching = true
	s.submitted = false
	s.backward = back
	s.draft = ""
	s.match = nil
	present(cx, s, "stay")
	with_all(cx, s, function(next: WindowCx)
		search_ready(next, s, origin)
	end)
end

local function search_event(cx: WindowCx, s: Session, origin: Origin, ev: panel.Event)
	if ev.ev == "search.cancel" then
		cancel_search(cx, s, origin)
	elseif ev.ev == "search.submit" then
		s.submitted = true
		if s.loading == nil then
			when_steady(cx, s, function(next: WindowCx)
				search_ready(next, s, origin)
			end)
		end
	else
		s.draft = ev.value
		if s.loading then
			panel.update(shown, body(s))
			return
		end
		when_steady(cx, s, function(next: WindowCx)
			preview(next, s, origin)
			if s.submitted then
				confirm_search(next, s, origin)
			end
		end)
	end
end

local function counting(s: Session, key: string): boolean
	return string.match(key, "^%d$") ~= nil and not (s.count == "" and key == "0")
end

local function run(cx: WindowCx, s: Session, key: string)
	s.copying = key == "y" or key == "enter"
	local count = tonumber(s.count)
	s.count = ""
	s.hint = ""
	if key ~= "n" and key ~= "N" then
		s.match = nil
	end
	if MOTIONS[key] then
		travel(cx, s, key, count)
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
		scroll_half(cx, s, if key == "ctrl+d" then 1 else -1, count)
	elseif key == "ctrl+f" or key == "ctrl+b" then
		turn(cx, s, if key == "ctrl+f" then 1 else -1)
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
	elseif s.copying then
		with_wraps(cx, s, function(next: WindowCx)
			yank(next, s)
		end)
	elseif key == "c" then
		with_wraps(cx, s, function(next: WindowCx)
			comment(next, s)
		end)
	elseif key == "x" then
		uncomment(cx, s)
	elseif key == "ctrl+enter" or key == "shift+enter" then
		deliver(cx, s, key == "ctrl+enter")
	elseif key == "escape" and s.anchor ~= nil then
		s.anchor = nil
		present(cx, s, "keep")
	else
		present(cx, s, "keep")
	end
end

function command(cx: WindowCx, s: Session, key: string)
	s.commenting = false
	if counting(s, key) then
		s.count = tostring(math.min(MAX_COUNT, tonumber(s.count .. key) :: number))
		panel.update(shown, body(s))
		return
	elseif key == "q" or (key == "escape" and s.anchor == nil) then
		sync(cx, s)
		panel.close(shown, cx)
		return
	elseif key == "/" or key == "?" then
		sync(cx, s)
		run(cx, s, key)
		return
	end
	when_steady(cx, s, function(next: WindowCx, change: terminal.Change)
		local t = s.term
		if t and change == "moved" then
			pull_in(next, s, t.top, t.top + t.height - 1)
		end
		if change == "rebuilt" and NEEDS_TEXT[key] then
			s.count = ""
			present(next, s, "keep")
		else
			run(next, s, key)
		end
	end)
end

function handle(ev: panel.Event, cx: WindowCx)
	local waiting = opening
	if waiting then
		if ev.ev == "key:escape" or ev.ev == "key:q" then
			panel.close(shown, cx)
		elseif string.sub(ev.ev, 1, 4) == "key:" then
			local chord = string.sub(ev.ev, 5)
			waiting.early[#waiting.early + 1] = ALIASES[chord] or chord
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
	elseif origin == nil and string.sub(ev.ev, 1, 4) == "key:" then
		local chord = string.sub(ev.ev, 5)
		local key = ALIASES[chord] or chord
		local waits = s.loading ~= nil or #s.queue > 0
		local copying = s.copying and s.loading ~= nil and #s.queue == 0
		if waits and not copying and chord == "escape" and (s.term or s.loading == nil) then
			halt(s)
			retake(cx, s)
		elseif waits and not copying and (chord == "escape" or chord == "q") then
			panel.close(shown, cx)
		elseif waits then
			s.queue[#s.queue + 1] = key
		else
			command(cx, s, key)
		end
	end
end

hold.install(function(cx: WindowCx, chord: string): boolean
	local holder = opening or active
	if holder and holder.pane == cx.session:focused() then
		handle({ ev = "key:" .. chord, value = "" }, cx)
		return true
	end
	return panel.holds_focus()
end)

local function fit(cx: WindowCx, s: Session, sheet: Sheet)
	local p = sheet.page
	local origin = s.origin
	local carry: Carry = sheet.carry
		or {
			at = page.spot(p, s.at),
			top = page.spot(p, { row = p.top, col = 0 }),
			anchor = if s.anchor then page.spot(p, s.anchor) else nil,
			origin = if origin then page.spot(p, origin.at) else nil,
		}
	if page.resize(p, sheet.cols, sheet.rows) then
		sheet.carry = carry
		s.anchored = nil
		reader.reset(sheet.reader)
	end
	if sheet.carry == nil and origin == nil then
		present(cx, s, "keep")
		return
	end
	local pending = s.loading
	with_all(cx, s, function(next: WindowCx)
		if origin and s.origin == origin then
			search_ready(next, s, origin)
		else
			present(next, s, "keep")
			if pending then
				pending.run(next)
			end
		end
	end)
end

local function pair(value: string): (number, number)
	local a, b = string.match(value, "^(%S+) (%S+)")
	return tonumber(a) or 0, tonumber(b) or 0
end

local function native_place(value: string): peek.Place
	local top, progress = string.match(value, "^%S+ %S+ (%S+) (%S+)$")
	return { top = tonumber(top) or 0, progress = tonumber(progress) }
end

local function on_sheet(cx: WindowCx, sheet: Sheet, name: string, value: string)
	local s = active
	local p = sheet.page
	if name == "reader.size" then
		sheet.cols, sheet.rows = pair(value)
	elseif name == "reader.wheel" then
		reader.wheeled(sheet.reader, p, tonumber(value) or p.top)
	end
	if name == "reader.closed" then
		if value ~= "" then
			cx:toast("error", "Copy mode failed to show", value)
		end
		panel.close(shown, cx)
	elseif s == nil or s.sheet ~= sheet then
		return
	elseif name == "reader.size" then
		fit(cx, s, sheet)
	elseif s.loading or s.origin then
		retake(cx, s)
	elseif name == "reader.wheel" then
		stay_within(cx, s, p.top, page.last_shown(p))
	elseif name == "reader.click" then
		local row, col = pair(value)
		local at = math.clamp(row, p.doc.first, p.doc.last)
		place(s, { row = at, col = doc.col_at(doc.line(p.doc, at), math.max(0, math.floor(col))) })
		present(cx, s, "stay")
	end
end

local function leave(cx: WindowCx?, s: Session)
	local t = s.term
	local provider = notes
	if cx and provider then
		provider.hover(cx, nil, nil)
	end
	if s.sheet then
		reader.close()
		return
	end
	terminal.clear()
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
	local s = active
	if s == nil then
		if cx then
			peek.stop(cx)
		end
		reader.close()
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
end

local function watch(s: Session, run: number, misses: number)
	tern.timer(POLL_MS, function(cx: WindowCx?)
		if cx == nil or active ~= s or s.run ~= run then
			return
		end
		local missed = if shown.focused then 0 else misses + 1
		if cx.session:focused() ~= s.pane or missed >= MAX_MISSES then
			panel.close(shown, cx)
			return
		end
		watch(s, run, missed)
		local load = s.loading
		if load == nil and #s.queue > 0 then
			pump(s)
		end
		if load and os.clock() - load.at > STALL_SECONDS then
			load.run(cx)
		elseif s.sheet then
			reader.place(cx, s.pane)
		else
			check(cx, s)
			settle(s)
		end
	end)
end

local function source_for(cx: WindowCx, pane: number): (page.Page?, terminal.Term?)
	local info = cx.session:pane(pane)
	if info == nil then
		return nil, nil
	elseif info.kind ~= "terminal" then
		local p = page.open(cx, pane)
		if p then
			return p, nil
		end
	end
	local t = if screen.is_grid(cx, pane) then terminal.open(cx, pane) else nil
	return if t then nil else page.open(cx, pane), t
end

local function last_written(d: Doc, top: number, height: number): Pos
	local row = math.min(d.last, top + height - 1)
	while row > top and string.find(doc.line(d, row), "%S") == nil do
		row -= 1
	end
	return { row = row, col = 0 }
end

local function new_session(pane: number, sheet: Sheet?, t: terminal.Term?, at: Pos): Session
	return {
		pane = pane,
		term = t,
		sheet = sheet,
		at = at,
		want = 0,
		anchor = nil,
		linewise = false,
		count = "",
		scroll = nil,
		searching = false,
		backward = false,
		draft = "",
		query = "",
		origin = nil,
		submitted = false,
		hint = "",
		match = nil,
		loading = nil,
		queue = {},
		settling = false,
		commenting = false,
		copying = false,
		paused = false,
		rebuilds = 0,
		anchored = nil,
		comments = 0,
		under = nil,
		run = 0,
	}
end

local function show(cx: WindowCx, s: Session)
	active = s
	s.run += 1
	local sheet = s.sheet
	if sheet then
		fit(cx, s, sheet)
		fill_rest(s, sheet)
	else
		present(cx, s, "keep")
	end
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

local function begin(cx: WindowCx, waiting: Opening, s: Session)
	opening = nil
	s.queue = waiting.early
	show(cx, s)
	pump(s)
end

local function find_place(p: page.Page, seen: peek.Seen?): boolean
	local below = if seen then seen.below else 0
	if below then
		page.back(p, below)
		return p.complete or p.doc.last - p.doc.first >= below + 2 * p.height
	elseif seen and seen.over then
		page.view(p, p.doc.first + seen.over)
		return p.complete
	elseif seen then
		local found = page.recognize(p, seen.texts)
		if found then
			page.view(p, found.first + seen.above)
		end
		return p.complete or (found ~= nil and found.sure)
	end
	return p.complete
end

local function still_opening(cx: WindowCx, waiting: Opening): boolean
	if opening ~= waiting then
		return false
	elseif cx.session:focused() ~= waiting.pane then
		panel.close(shown, cx)
		return false
	end
	return true
end

local function load_until(cx: WindowCx, waiting: Opening, p: page.Page, ready: () -> boolean, done: (cx: WindowCx) -> ())
	if ready() then
		done(cx)
		return
	end
	tern.timer(0, function(next: WindowCx?)
		if next and still_opening(next, waiting) then
			load_until(next, waiting, p, ready, done)
		end
	end)
	page.extend(cx, p)
end

local function arrive(cx: WindowCx, waiting: Opening, sheet: Sheet)
	local p = sheet.page
	if page.empty(p) then
		panel.close(shown, cx)
		refuse(cx)
	else
		begin(cx, waiting, new_session(waiting.pane, sheet, nil, last_written(p.doc, p.top, p.height)))
	end
end

local function open_page(cx: WindowCx, waiting: Opening, p: page.Page)
	peek.watch()
	local sheet: Sheet
	sheet = {
		page = p,
		cols = 0,
		rows = 0,
		carry = nil,
		reader = reader.open(cx, waiting.pane, function(name: string, value: string, next: WindowCx)
			local first = sheet.cols == 0
			on_sheet(next, sheet, name, value)
			if first and sheet.cols > 0 and still_opening(next, waiting) then
				page.resize(p, sheet.cols, sheet.rows)
				peek.find(next, waiting.pane, native_place(value), function(there: WindowCx, seen: peek.Seen?)
					if still_opening(there, waiting) then
						if seen then
							page.folds(there, p, seen.held, seen.short)
						end
						load_until(there, waiting, p, function(): boolean
							return find_place(p, seen)
						end, function(last: WindowCx)
							arrive(last, waiting, sheet)
						end)
					end
				end)
			end
		end),
	}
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
	local p, t = source_for(cx, pane)
	if p == nil and t == nil then
		refuse(cx)
		return
	end
	local waiting: Opening = { pane = pane, early = {} }
	opening = waiting
	if t then
		begin(cx, waiting, new_session(pane, nil, t, last_written(t.doc, t.top, terminal.clear_rows(t, t.top))))
	elseif p then
		panel.open(shown, cx, LOADING, true)
		open_page(cx, waiting, p)
	end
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
	if s.sheet and cx.session:focused() == s.pane then
		cx:action("scroll_bottom")
	end
end

function copy.release(cx: WindowCx)
	local s = suspended
	if s then
		suspended = nil
		leave(cx, s)
	end
end

function copy.resume(cx: WindowCx, saved: boolean)
	local s = suspended
	if s == nil or active ~= nil or cx.session:focused() ~= s.pane then
		return
	end
	suspended = nil
	s.commenting = false
	s.queue = {}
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
		paint(s)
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
