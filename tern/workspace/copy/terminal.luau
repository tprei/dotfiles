--!strict
local doc = require("./doc")
local motion = require("./motion")
local screen = require("../terminal/screen")
local cells = require("../terminal/cells")

type Doc = doc.Doc
type Pos = doc.Pos
type Rows = { string }
export type Change = "same" | "moved" | "rebuilt"

export type Term = {
	pane: number,
	doc: Doc,
	top: number,
	height: number,
	bottom: number,
	ended: boolean,
	complete: boolean,
	unsure: boolean,
	slow: number,
	row: number,
	follow: boolean,
	origin: number,
}

local OWNER = "copy"
local SELECTION = "var(--ws-copy-sel, rgb(131 165 152 / 45%))"
local HIT = "var(--ws-copy-hit, rgb(250 189 47 / 35%))"
local NOW = "var(--ws-copy-now, var(--ws-copy-hit, rgb(250 189 47 / 60%)))"
local LOAD_SECONDS = 0.02
local SLOW_SECONDS = 0.025
local MAX_SLOW = 2
local LOAD_STEPS = 100
local HOME_STEPS = 200
local PAGE_STEPS = 9
local READ_PAGES = 12
local REACH_PAGES = 2
local COVERED = 3
local MIN_OVERLAP = 4
local RETRY_LINES = 6
local MAX_DRIFTS = 3
local MAX_CHANGED = 2
local READ_LINES = 2000
local READ_CHARS = 64000
local PROOF_LINES = 3

local terminal = {}

local function equal(a: Rows, b: Rows): boolean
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

local function uniform(rows: Rows): boolean
	for _, row in rows do
		if row ~= rows[1] then
			return false
		end
	end
	return true
end

local function visible(cx: WindowCx, t: Term): Rows?
	return screen.rows(cx, t.pane)
end

local function known(t: Term, top: number): Rows
	return table.move(t.doc.rows, top, top + t.height - 1, 1, {})
end

local function put(t: Term, top: number, rows: Rows)
	for at, row in rows do
		local index = top + at - 1
		if t.doc.rows[index] ~= row then
			t.doc.rows[index] = row
			t.doc.joins[index] = nil
			t.doc.joins[index - 1] = nil
		end
	end
end

local function fits(upper: Rows, lower: Rows, shift: number): boolean
	for at = 1, #lower - shift do
		if upper[at + shift] ~= lower[at] then
			return false
		end
	end
	return true
end

local function shift_of(upper: Rows, lower: Rows): number?
	for shift = 1, #lower - 1 do
		if fits(upper, lower, shift) then
			return shift
		end
	end
	return nil
end

local function moved(cx: WindowCx, t: Term, upper: Rows, lower: Rows, full: number, direction: number): number?
	local near = shift_of(upper, lower)
	if near == nil or near == full or not fits(upper, lower, full) then
		return near
	end
	local here = if direction > 0 then lower else upper
	screen.scroll(cx, direction, t.height)
	local beyond = visible(cx, t)
	if beyond and not equal(beyond, here) then
		screen.scroll(cx, -direction, t.height)
		return full
	end
	return if uniform(here) then full else near
end

local function overlap_of(upper: Rows, lower: Rows): number?
	local shift = shift_of(upper, lower)
	if shift == nil or shift > #lower - MIN_OVERLAP then
		return nil
	end
	for at = 1, #lower - shift do
		if string.find(lower[at], "%S") then
			return shift
		end
	end
	return nil
end

local function matches(t: Term, rows: Rows, top: number, allowed: number): boolean
	local overlap = math.min(t.height, t.doc.last - top + 1)
	if overlap < math.min(t.height, MIN_OVERLAP) then
		return false
	end
	local changed = 0
	local solid = false
	for at = 1, overlap do
		if rows[at] ~= t.doc.rows[top + at - 1] then
			changed += 1
			if changed > allowed then
				return false
			end
		elseif not solid then
			solid = string.find(rows[at], "%S") ~= nil
		end
	end
	return changed == 0 or (changed * 4 <= overlap and solid)
end

local function find(t: Term, rows: Rows, allowed: number): number?
	for away = 0, math.max(t.doc.last - t.top, t.top - t.doc.first) do
		if t.top + away <= t.doc.last and matches(t, rows, t.top + away, allowed) then
			return t.top + away
		elseif t.top - away >= t.doc.first and matches(t, rows, t.top - away, allowed) then
			return t.top - away
		end
	end
	return nil
end

type End = "top" | "bottom"

local function route(t: Term, top: number): (End?, number)
	local direct = screen.steps(top - t.top, t.height)
	if direct <= LOAD_STEPS then
		return nil, direct
	end
	local up = if t.complete then screen.steps(top - t.doc.first, t.height) + 1 else direct
	local down = if t.ended then screen.steps(t.bottom - top, t.height) + 1 else direct
	if down < direct and down <= up then
		return "bottom", down
	elseif up < direct then
		return "top", up
	end
	return nil, direct
end

local function set_out(cx: WindowCx, t: Term, from: End?)
	if from == "bottom" then
		cx:action("scroll_bottom")
		t.top = t.bottom
	elseif from == "top" then
		cx:action("scroll_top")
		t.top = t.doc.first
	end
end

local function scroll_to(cx: WindowCx, t: Term, top: number)
	set_out(cx, t, (route(t, top)))
	local lines = top - t.top
	local over = t.height - 1 - math.abs(lines)
	local beyond = if lines > 0 then top + over <= t.bottom else top - over >= t.doc.first
	if over > 0 and over + 1 < math.abs(lines) and beyond then
		cx:action(if lines > 0 then "scroll_page_down" else "scroll_page_up")
		screen.scroll(cx, if lines > 0 then -over else over, t.height)
	else
		screen.scroll(cx, lines, t.height)
	end
	t.top = top
end

local function learn(t: Term, top: number, rows: Rows)
	put(t, top, rows)
	if top > t.bottom then
		t.bottom = top
		t.doc.last = top + t.height - 1
		t.ended = false
	end
end

local function land(cx: WindowCx, t: Term, top: number)
	t.unsure = t.unsure or top ~= t.top
	scroll_to(cx, t, top)
	for _ = 1, MAX_DRIFTS do
		local rows = visible(cx, t)
		local found = if rows then find(t, rows, MAX_CHANGED) else nil
		if rows == nil or found == nil then
			return
		end
		learn(t, found, rows)
		if found == top then
			return
		end
		t.top = found
		scroll_to(cx, t, top)
	end
end

function terminal.rows(t: Term): Rows
	return known(t, t.top)
end

function terminal.following(t: Term): boolean
	return t.ended and t.top == t.bottom
end

function terminal.restless(t: Term): boolean
	return t.unsure or terminal.following(t)
end

local function go_home(cx: WindowCx, t: Term, top: number, live: boolean)
	if live then
		cx:action("scroll_bottom")
		t.top = top
	else
		land(cx, t, top)
	end
end

local function page_shift(cx: WindowCx, t: Term, before: Rows, after: Rows): (number?, Rows)
	local shift = moved(cx, t, before, after, t.height - 1, 1)
	if shift then
		return shift, after
	end
	screen.scroll(cx, -RETRY_LINES, t.height)
	local again = visible(cx, t) or after
	return shift_of(before, again), again
end

function terminal.read_down(cx: WindowCx, t: Term): boolean
	land(cx, t, t.bottom)
	local before = visible(cx, t) or known(t, t.bottom)
	put(t, t.bottom, before)
	local same = 0
	for _ = 1, READ_PAGES do
		cx:action("scroll_page_down")
		local after = visible(cx, t)
		if after == nil then
			break
		elseif equal(after, before) then
			same += 1
			if not uniform(before) then
				break
			end
			continue
		end
		for _ = 1, same do
			t.bottom += t.height - 1
			put(t, t.bottom, before)
		end
		same = 0
		local shift, rows = page_shift(cx, t, before, after)
		if shift == nil then
			break
		end
		t.bottom += shift
		put(t, t.bottom, rows)
		before = rows
	end
	t.ended = same > 0 and (same == READ_PAGES or not uniform(before))
	t.top = t.bottom
	t.doc.last = t.bottom + t.height - 1
	return t.ended
end

local function adopt(t: Term, rows: Rows)
	t.doc = doc.new(rows)
	t.height = #rows
	t.top = 1
	t.bottom = 1
	t.ended = false
	t.complete = false
	t.row = 0
	t.origin = 1
end

local function step_off(cx: WindowCx, t: Term)
	cx:action("scroll_bottom")
	cx:action("scroll_line_up")
	adopt(t, visible(cx, t) or known(t, t.bottom))
	t.unsure = true
end

function terminal.open(cx: WindowCx, pane: number): Term?
	local rows = screen.rows(cx, pane)
	if rows == nil or #rows == 0 then
		return nil
	end
	local t: Term = {
		pane = pane,
		doc = doc.new(rows),
		top = 1,
		height = #rows,
		bottom = 1,
		ended = false,
		complete = false,
		unsure = false,
		slow = 0,
		row = 0,
		follow = false,
		origin = 1,
	}
	terminal.read_down(cx, t)
	land(cx, t, 1)
	t.follow = terminal.following(t)
	return t
end

local function climb(cx: WindowCx, t: Term, step: number)
	local overlap = t.height - 1 - step
	if overlap > 0 and t.bottom - t.top >= overlap then
		screen.scroll(cx, overlap, t.height)
		cx:action("scroll_page_up")
	else
		screen.scroll(cx, -step, t.height)
	end
end

local function extend(cx: WindowCx, t: Term, live: boolean): boolean
	scroll_to(cx, t, t.doc.first)
	local before = visible(cx, t)
	local step = math.max(1, t.height - math.max(MIN_OVERLAP, t.height // 8))
	climb(cx, t, step)
	local after = visible(cx, t)
	if before == nil or after == nil then
		return false
	end
	local skipped = 0
	if uniform(before) then
		for _ = 1, READ_PAGES do
			if not equal(after, before) then
				break
			end
			skipped += step
			step = t.height - 1
			cx:action("scroll_page_up")
			after = visible(cx, t) or after
		end
	end
	local shift: number? = nil
	if not equal(after, before) then
		for _ = 1, skipped do
			t.doc.first -= 1
			t.doc.rows[t.doc.first] = before[1]
		end
		shift = moved(cx, t, after, before, step, -1)
	elseif live then
		cx:action("scroll_top")
		local highest = visible(cx, t)
		if highest and not equal(highest, before) then
			go_home(cx, t, t.bottom, true)
			scroll_to(cx, t, t.doc.first)
			climb(cx, t, step)
			after = visible(cx, t) or after
			shift = step
		end
	end
	if shift == nil then
		t.complete = true
		t.top = if equal(after, before) then t.doc.first else t.doc.first - step
		return false
	end
	t.doc.first -= shift
	table.move(after, 1, shift, t.doc.first, t.doc.rows)
	t.top = t.doc.first
	return true
end

function terminal.load(cx: WindowCx, t: Term): boolean
	local top = t.top
	local live = terminal.following(t)
	local away = screen.steps(top - t.doc.first, t.height)
	local pages = (LOAD_STEPS - (if live then away else 2 * away)) // PAGE_STEPS
	if t.complete or pages < 1 or t.slow >= MAX_SLOW then
		return false
	end
	local started = os.clock()
	scroll_to(cx, t, t.doc.first)
	local trip = os.clock() - started
	t.slow = if trip > SLOW_SECONDS then t.slow + 1 else 0
	if t.slow == 0 then
		while pages > 0 and extend(cx, t, live) and os.clock() - started + trip < LOAD_SECONDS do
			pages -= 1
		end
	end
	go_home(cx, t, top, live)
	return true
end

function terminal.reach(cx: WindowCx, t: Term, row: number)
	local top = t.top
	local live = terminal.following(t)
	local pages = 0
	while row < t.doc.first and not t.complete and pages < REACH_PAGES and extend(cx, t, live) do
		pages += 1
	end
	if t.top ~= top then
		go_home(cx, t, top, live)
	end
	if row > t.doc.last and not live then
		terminal.read_down(cx, t)
		land(cx, t, top)
	end
end

function terminal.load_down(cx: WindowCx, t: Term): boolean
	local top = t.top
	if 2 * screen.steps(t.bottom - top, t.height) > LOAD_STEPS then
		t.ended = false
		return false
	end
	terminal.read_down(cx, t)
	land(cx, t, top)
	return not t.ended
end

function terminal.skip_up(cx: WindowCx, t: Term)
	cx:action("scroll_top")
	adopt(t, visible(cx, t) or known(t, t.doc.first))
	t.complete = true
end

function terminal.skip_down(cx: WindowCx, t: Term)
	cx:action("scroll_bottom")
	adopt(t, visible(cx, t) or known(t, t.bottom))
	t.ended = true
end

local function hold(cx: WindowCx, t: Term, shown: Rows): Change
	local top, before = t.top, t.bottom
	local views: { { rows: Rows, above: number } } = { { rows = shown, above = 0 } }
	local found = find(t, shown, MAX_CHANGED)
	while found == nil and #views <= READ_PAGES do
		local below = views[#views]
		cx:action("scroll_page_up")
		local rows = visible(cx, t)
		if rows == nil or equal(rows, below.rows) then
			break
		end
		local shift = moved(cx, t, rows, below.rows, t.height - 1, -1)
		if shift == nil then
			break
		end
		views[#views + 1] = { rows = rows, above = below.above + shift }
		found = find(t, rows, MAX_CHANGED)
	end
	if found == nil then
		step_off(cx, t)
		return "rebuilt"
	end
	t.top = found
	t.bottom = found + views[#views].above
	t.doc.last = t.bottom + t.height - 1
	for _, view in views do
		put(t, t.bottom - view.above, view.rows)
	end
	land(cx, t, if t.bottom > before then math.min(top, t.bottom - 1) else t.bottom)
	return "moved"
end

local function join(t: Term, shown: Rows): number?
	local above = overlap_of(shown, known(t, t.doc.first))
	if above then
		t.doc.first -= above
		table.move(shown, 1, above, t.doc.first, t.doc.rows)
		return t.doc.first
	end
	local below = overlap_of(known(t, t.bottom), shown)
	return if below then t.bottom + below else nil
end

function terminal.sync(cx: WindowCx, t: Term): Change
	local shown = screen.rows(cx, t.pane)
	if shown and #shown == t.height + 1 then
		cx:action("scroll_line_up")
		shown = screen.rows(cx, t.pane)
	end
	if shown == nil or #shown == 0 then
		return "same"
	elseif #shown ~= t.height then
		local live = terminal.following(t)
		adopt(t, shown)
		terminal.read_down(cx, t)
		if not live then
			land(cx, t, 1)
		end
		return "rebuilt"
	end
	local unsure = t.unsure
	t.unsure = false
	if matches(t, shown, t.top, 0) then
		return "same"
	end
	local top = find(t, shown, MAX_CHANGED) or join(t, shown)
	if terminal.following(t) and (top == nil or top >= t.bottom) then
		return hold(cx, t, shown)
	elseif top == nil then
		adopt(t, shown)
		return "rebuilt"
	end
	local meant = if unsure then t.top elseif top > t.bottom then top - 1 else top
	learn(t, top, shown)
	t.top = top
	land(cx, t, meant)
	return "moved"
end

function terminal.nearest(t: Term, row: number, text: string): number
	for away = 0, t.height do
		if t.doc.rows[row - away] == text then
			return row - away
		elseif t.doc.rows[row + away] == text then
			return row + away
		end
	end
	return row
end

function terminal.far(t: Term, row: number): boolean
	local _, steps = route(t, math.clamp(row, t.doc.first, t.bottom))
	return steps > LOAD_STEPS
end

function terminal.approach(cx: WindowCx, t: Term, row: number): boolean
	if not terminal.far(t, row) then
		return false
	end
	local top = math.clamp(row, t.doc.first, t.bottom)
	set_out(cx, t, (route(t, top)))
	local most = LOAD_STEPS * math.max(1, t.height - 1)
	local lines = math.clamp(top - t.top, -most, most)
	screen.scroll(cx, lines, t.height)
	t.top += lines
	t.unsure = true
	return true
end

function terminal.clear_rows(t: Term): number
	return if t.top >= t.bottom then t.height else t.height - COVERED
end

function terminal.view(cx: WindowCx, t: Term, top: number)
	if top < t.doc.first then
		terminal.reach(cx, t, top)
	elseif top > t.bottom and not terminal.following(t) then
		terminal.read_down(cx, t)
	end
	land(cx, t, math.clamp(top, t.doc.first, t.bottom))
end

function terminal.show(cx: WindowCx, t: Term, row: number, centered: boolean)
	local before = t.row
	t.row = row
	local depth = row - t.top
	if depth >= 0 and (depth < terminal.clear_rows(t) or (depth < t.height and row <= before)) then
		return
	elseif centered then
		terminal.view(cx, t, row - t.height // 2)
	else
		terminal.view(cx, t, if depth < 0 then row else row - t.height + 1 + COVERED)
	end
end

function terminal.close(cx: WindowCx, t: Term)
	local origin = math.clamp(t.origin, t.doc.first, t.bottom)
	local _, steps = route(t, origin)
	if t.follow then
		cx:action("scroll_bottom")
	elseif steps <= HOME_STEPS then
		land(cx, t, origin)
	end
end

local function rtrim(text: string): string
	return (string.gsub(text, "[ \t]+$", ""))
end

local function joins_from(t: Term, lines: Rows, at: number, row: number): ({ [number]: string }, boolean)
	local joins: { [number]: string } = {}
	local proof = 0
	while at > 0 and row >= t.doc.first do
		local rest = rtrim(lines[at])
		local text = rtrim(t.doc.rows[row])
		if rest ~= text then
			if text == "" or string.sub(rest, -#text) ~= text then
				return joins, proof >= PROOF_LINES
			end
			rest = string.sub(rest, 1, -#text - 1)
			while rest ~= "" and row > t.doc.first do
				local head = rtrim(rest)
				local above = rtrim(t.doc.rows[row - 1])
				if above == "" or string.sub(head, -#above) ~= above then
					return joins, proof >= PROOF_LINES
				end
				row -= 1
				joins[row] = string.sub(rest, #head + 1)
				rest = string.sub(head, 1, -#above - 1)
			end
		end
		if text ~= "" then
			proof += 1
		end
		row -= 1
		at -= 1
	end
	return joins, true
end

function terminal.wraps(cx: WindowCx, t: Term)
	t.doc.joins = {}
	local read = cx.session:read(t.pane, { lines = READ_LINES, max_chars = READ_CHARS })
	if type(read) ~= "table" or (read.kind ~= "terminal" and read.kind ~= "agent") then
		return
	end
	local lines: Rows = read.lines
	local row = t.doc.last
	while row >= t.doc.first and rtrim(t.doc.rows[row]) == "" do
		row -= 1
	end
	for at = #lines, 1, -1 do
		if rtrim(lines[at]) ~= "" then
			local joins, sure = joins_from(t, lines, at, row)
			if sure then
				t.doc.joins = joins
				return
			end
		end
	end
end

function terminal.paint(t: Term, at: Pos, anchor: Pos?, linewise: boolean, hits: { motion.Match })
	local marks: { cells.Mark } = {}
	local bottom = math.min(t.doc.last, t.top + t.height - 1)
	local function mark(a: Pos, b: Pos, whole: boolean, color: string)
		for _, span in doc.cover(t.doc, a, b, whole, t.top, bottom) do
			local line = doc.line(t.doc, span.row)
			local col = doc.cells(line, span.from)
			local cols = math.max(1, doc.cells(line, math.min(#line, span.to)) - col)
			marks[#marks + 1] = { row = span.row - t.top, col = col, width = cols, color = color }
		end
	end
	if anchor then
		mark(anchor, at, linewise, SELECTION)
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
