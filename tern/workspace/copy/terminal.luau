--!strict
local doc = require("./doc")
local motion = require("./motion")
local screen = require("../terminal/screen")
local cells = require("../terminal/cells")

type Doc = doc.Doc
type Pos = doc.Pos

export type Term = {
	pane: number,
	doc: Doc,
	top: number,
	height: number,
	follow: boolean,
	origin: number,
	complete: boolean,
}

local OWNER = "copy"
local SELECTION = "var(--ws-copy-sel, rgb(131 165 152 / 45%))"
local HIT = "var(--ws-copy-hit, rgb(250 189 47 / 35%))"
local NOW = "var(--ws-copy-now, var(--ws-copy-hit, rgb(250 189 47 / 60%)))"
local LOAD_SECONDS = 0.016
local LOAD_STEPS = 100
local OPEN_SECONDS = 0.013
local REFRESH_STEPS = 200
local MIN_OVERLAP = 4
local READ_LINES = 2000
local READ_CHARS = 64000

local terminal = {}

local function equal(a: { string }, b: { string }): boolean
	if #a ~= #b then
		return false
	end
	for at, row in a do
		if b[at] ~= row then
			return false
		end
	end
	return true
end

local function tail(rows: { string }, height: number): { string }
	if #rows <= height then
		return rows
	end
	return table.move(rows, #rows - height + 1, #rows, 1, {})
end

local function visible(cx: WindowCx, t: Term): { string }?
	local rows = screen.rows(cx, t.pane)
	return if rows then tail(rows, t.height) else nil
end

local function expected(t: Term, top: number): { string }
	local rows: { string } = {}
	for at = 1, t.height do
		rows[at] = t.doc.rows[top + at - 1]
	end
	return rows
end

local function step_of(t: Term): number
	return math.max(1, t.height - math.max(MIN_OVERLAP, t.height // 8))
end

local function bottom_top(t: Term): number
	return t.doc.last - t.height + 1
end

local function jump(cx: WindowCx, t: Term, top: number)
	cx:action("scroll_bottom")
	screen.scroll(cx, top - bottom_top(t), t.height)
	t.top = top
end

local function scroll_to(cx: WindowCx, t: Term, top: number)
	if top == bottom_top(t) then
		cx:action("scroll_bottom")
	else
		screen.scroll(cx, top - t.top, t.height)
	end
	t.top = top
end

local function climb(cx: WindowCx, t: Term, step: number)
	local overlap = t.height - 1 - step
	if overlap > 0 and bottom_top(t) - t.top >= overlap then
		screen.scroll(cx, overlap, t.height)
		cx:action("scroll_page_up")
	else
		screen.scroll(cx, -step, t.height)
	end
end

local function shift_of(after: { string }, before: { string }, guess: number): number?
	local height = #before
	local function fits(shift: number): boolean
		for at = 1, height - shift do
			if after[at + shift] ~= before[at] then
				return false
			end
		end
		return true
	end
	for shift = guess, 1, -1 do
		if fits(shift) then
			return shift
		end
	end
	for shift = guess + 1, height - 1 do
		if fits(shift) then
			return shift
		end
	end
	return nil
end

local function prepend(t: Term, rows: { string }, shift: number)
	t.doc.first -= shift
	table.move(rows, 1, shift, t.doc.first, t.doc.rows)
end

local function extend(cx: WindowCx, t: Term): boolean
	if t.complete then
		return false
	end
	scroll_to(cx, t, t.doc.first)
	local before = visible(cx, t)
	if before == nil then
		return false
	end
	local step = step_of(t)
	climb(cx, t, step)
	local after = visible(cx, t)
	if after == nil then
		return false
	end
	local shift: number? = nil
	if equal(after, before) then
		cx:action("scroll_top")
		local highest = visible(cx, t)
		if highest == nil or equal(highest, before) then
			t.complete = true
			return false
		end
		jump(cx, t, t.doc.first)
		climb(cx, t, step)
		shift = step
	else
		shift = shift_of(after, before, step)
	end
	if shift == nil then
		t.complete = true
		jump(cx, t, t.doc.first)
		return false
	end
	prepend(t, after, shift)
	t.top = t.doc.first
	return true
end

terminal.extend = extend

function terminal.load(cx: WindowCx, t: Term): boolean
	local top = t.top
	local above = screen.steps(bottom_top(t) - top, t.height)
	local away = screen.steps(top - t.doc.first, t.height)
	if t.complete or away + math.min(away, above) > LOAD_STEPS then
		return false
	end
	local started = os.clock()
	while extend(cx, t) and os.clock() - started < LOAD_SECONDS do
	end
	if above < screen.steps(top - t.doc.first, t.height) then
		jump(cx, t, top)
	else
		scroll_to(cx, t, top)
	end
	return true
end

local function descend(cx: WindowCx, pane: number): { { string } }?
	local views: { { string } } = {}
	local before = screen.rows(cx, pane)
	local started = os.clock()
	while before ~= nil do
		views[#views + 1] = before
		cx:action("scroll_page_down")
		local after = screen.rows(cx, pane)
		if after ~= nil and equal(after, before) then
			return views
		elseif os.clock() - started > OPEN_SECONDS then
			return nil
		end
		before = after
	end
	return nil
end

function terminal.open(cx: WindowCx, pane: number): Term?
	local views = descend(cx, pane)
	cx:action("scroll_bottom")
	local live = screen.rows(cx, pane)
	if live == nil or #live == 0 then
		return nil
	end
	local t: Term = {
		pane = pane,
		doc = doc.new(live),
		top = 1,
		height = #live,
		follow = true,
		origin = 1,
		complete = false,
	}
	if views == nil or #views < 2 then
		return t
	end
	local above = tail(views[#views - 1], t.height)
	local shift = shift_of(above, live, 1)
	if shift == nil then
		return t
	end
	prepend(t, above, shift)
	for at = #views - 2, 1, -1 do
		prepend(t, tail(views[at], t.height), t.height - 1)
	end
	t.follow = false
	t.origin = t.doc.first
	jump(cx, t, t.origin)
	return t
end

local function aligned(t: Term, rows: { string }, top: number): boolean
	local overlap = math.min(t.height, t.doc.last - top + 1)
	if overlap < math.min(t.height, MIN_OVERLAP) then
		return false
	end
	local same, solid = 0, 0
	for at = 1, overlap do
		if rows[at] == t.doc.rows[top + at - 1] then
			same += 1
			if string.find(rows[at], "%S") then
				solid += 1
			end
		end
	end
	return same == overlap or (same >= overlap - 2 and same * 4 >= overlap * 3 and solid > 0)
end

local function align(t: Term, rows: { string }): number?
	local bottom = bottom_top(t)
	for top = bottom, t.doc.last do
		if aligned(t, rows, top) then
			return top
		end
	end
	for top = bottom - 1, t.doc.first, -1 do
		if aligned(t, rows, top) then
			return top
		end
	end
	return nil
end

local function rebuild(cx: WindowCx, t: Term, live: { string })
	cx:action("scroll_bottom")
	t.doc = doc.new(live)
	t.height = #live
	t.top = 1
	t.follow = true
	t.origin = 1
	t.complete = false
end

function terminal.refresh(cx: WindowCx, t: Term): boolean
	cx:action("scroll_bottom")
	local live = screen.rows(cx, t.pane)
	if live == nil then
		return true
	end
	if #live ~= t.height then
		rebuild(cx, t, live)
		return false
	end
	local rows = table.clone(live)
	local previous = live
	local found = align(t, live)
	local step = step_of(t)
	local steps = 0
	while found == nil and steps < REFRESH_STEPS do
		screen.scroll(cx, -step, t.height)
		local now = visible(cx, t)
		if now == nil or equal(now, previous) then
			break
		end
		local shift = shift_of(now, previous, step)
		if shift == nil then
			break
		end
		table.move(rows, 1, #rows, shift + 1)
		table.move(now, 1, shift, 1, rows)
		previous = now
		steps += 1
		found = align(t, now)
	end
	if found == nil then
		rebuild(cx, t, live)
		return false
	end
	for at, row in rows do
		t.doc.rows[found + at - 1] = row
	end
	for row = found + #rows, t.doc.last do
		t.doc.rows[row] = nil
	end
	t.doc.last = found + #rows - 1
	t.doc.joins = {}
	jump(cx, t, math.clamp(t.top, t.doc.first, bottom_top(t)))
	return true
end

function terminal.sync(cx: WindowCx, t: Term): "same" | "moved" | "rebuilt"
	local shown = visible(cx, t)
	if shown == nil or equal(shown, expected(t, t.top)) then
		return "same"
	end
	for top = bottom_top(t), t.doc.first, -1 do
		if equal(shown, expected(t, top)) then
			t.top = top
			return "moved"
		end
	end
	return if terminal.refresh(cx, t) then "moved" else "rebuilt"
end

function terminal.scroll(cx: WindowCx, t: Term, lines: number)
	local target = t.top + lines
	while target < t.doc.first and extend(cx, t) do
	end
	scroll_to(cx, t, math.clamp(target, t.doc.first, bottom_top(t)))
end

function terminal.view(cx: WindowCx, t: Term, top: number)
	scroll_to(cx, t, math.clamp(top, t.doc.first, bottom_top(t)))
end

function terminal.show(cx: WindowCx, t: Term, row: number, centered: boolean)
	if not centered and row >= t.top and row < t.top + t.height then
		return
	end
	local target = row - t.height // 2
	while target < t.doc.first and extend(cx, t) do
	end
	scroll_to(cx, t, math.clamp(target, t.doc.first, bottom_top(t)))
end

function terminal.close(cx: WindowCx, t: Term)
	if t.follow then
		cx:action("scroll_bottom")
	else
		jump(cx, t, math.clamp(t.origin, t.doc.first, bottom_top(t)))
	end
end

local function rtrim(text: string): string
	return (string.gsub(text, "[ \t]+$", ""))
end

function terminal.wraps(cx: WindowCx, t: Term)
	t.doc.joins = {}
	local read = cx.session:read(t.pane, { lines = READ_LINES, max_chars = READ_CHARS })
	if type(read) ~= "table" or (read.kind ~= "terminal" and read.kind ~= "agent") then
		return
	end
	local lines: { string } = read.lines
	local at = #lines
	local row = t.doc.last
	while at > 0 and rtrim(lines[at]) == "" do
		at -= 1
	end
	while row >= t.doc.first and rtrim(t.doc.rows[row]) == "" do
		row -= 1
	end
	while at > 0 and row >= t.doc.first do
		local rest = rtrim(lines[at])
		local text = rtrim(t.doc.rows[row])
		if rest ~= text then
			if text == "" or string.sub(rest, -#text) ~= text then
				return
			end
			rest = string.sub(rest, 1, -#text - 1)
			while rest ~= "" and row > t.doc.first do
				local head = rtrim(rest)
				local above = rtrim(t.doc.rows[row - 1])
				if above == "" or string.sub(head, -#above) ~= above then
					return
				end
				row -= 1
				t.doc.joins[row] = string.sub(rest, #head + 1)
				rest = string.sub(head, 1, -#above - 1)
			end
		end
		row -= 1
		at -= 1
	end
end

function terminal.paint(t: Term, at: Pos, anchor: Pos?, linewise: boolean, hits: { motion.Match })
	local marks: { cells.Mark } = {}
	local bottom = math.min(t.doc.last, t.top + t.height - 1)
	local function mark(first: Pos, last: Pos, whole: boolean, color: string)
		for row = math.max(first.row, t.top), math.min(last.row, bottom) do
			local line = doc.line(t.doc, row)
			local from = if row == first.row and not whole then first.col else 0
			local to = if row == last.row and not whole then doc.after(line, last.col) else #line
			local col = doc.cells(line, from)
			marks[#marks + 1] = { row = row - t.top, col = col, width = math.max(1, doc.cells(line, to) - col), color = color }
		end
	end
	if anchor then
		local first, last = doc.ordered(anchor, at)
		mark(first, last, linewise, SELECTION)
	end
	for _, hit in hits do
		local color = if hit.row == at.row and hit.col == at.col then NOW else HIT
		mark({ row = hit.row, col = hit.col }, { row = hit.to_row, col = hit.to_col }, false, color)
	end
	local cursor: cells.Cursor? = nil
	if at.row >= t.top and at.row <= bottom then
		local line = doc.line(t.doc, at.row)
		local glyph = if at.col < #line then string.sub(line, at.col + 1, doc.after(line, at.col)) else " "
		local col = doc.cells(line, at.col)
		cursor = {
			row = at.row - t.top,
			col = col,
			glyph = glyph,
			width = math.max(1, doc.cells(line, at.col + #glyph) - col),
		}
	end
	cells.paint(OWNER, marks, cursor, nil)
end

function terminal.clear()
	cells.clear(OWNER)
end

return terminal
