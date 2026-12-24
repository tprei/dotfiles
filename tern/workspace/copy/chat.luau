--!strict
local doc = require("./doc")
local layout = require("./layout")
local markdown = require("./markdown")
local motion = require("./motion")
local screen = require("../terminal/screen")

type Doc = doc.Doc
type Pos = doc.Pos
type Layout = layout.Layout
type Of = "source" | "drawn"
type Node = { id: string, text: string, of: Of, asked: boolean }
type Spot = { node: number, offset: number }
type Row = {
	node: number,
	offset: number,
	text: string,
	starts: boolean,
	veils: { markdown.Span }?,
	drawn: doc.Drawn?,
	needles: { string }?,
	gone: boolean,
	height: number,
}
type Found = { row: number, at: number, stop: number }
type Stretch = { found: { Found }, fits: boolean }
type Since = "top" | "bottom" | "search"
type Drawing = { after: number, lines: number }

export type Chat = {
	pane: number,
	nodes: { Node },
	whole: boolean,
	rows: { Row },
	heads: { [string]: number },
	drawings: { Drawing },
	doc: Doc,
	lines: { number },
	shown: { [number]: boolean },
	tops: { [number]: number },
	low: number,
	high: number,
	layout: Layout?,
	top: number,
	least: number,
	most: number,
	floor: number,
	ceiling: number,
	pin: ("top" | "bottom")?,
	moved: number,
	went_up: boolean,
	went_down: boolean,
	scrolled_at: number,
	unsettled: number,
	head: string,
	tail: string,
	fresh_above: boolean,
	fresh_below: boolean,
	stale: boolean,
	selection_drawn: boolean,
	hits: string,
	hit_notes: number,
	warmed: number,
	travel: number,
	since: Since?,
	chase: number,
}

export type Settle = (cx: WindowCx) -> Pos?
export type Place = { y: number?, edge: ("top" | "bottom")?, since: Since, travel: number }
export type Goal = "keep" | "center" | Place

local CURSOR = "ws-copy-cursor"
local CURSOR_SHEET = [[
.tn-pane .sf-note-mark[data-tone="pending"] {
	background-color: color-mix(in srgb, var(--ws-copy-cursor) 50%, transparent) !important;
	outline: 1.5px solid var(--ws-copy-cursor);
	border-radius: 2px;
}
.tn-pane .sf-note-mark[data-tone="user"] {
	background-color: var(--ws-copy-hit) !important;
}
.tn-pane .sf-note-mark[data-tone="neutral"] {
	background-color: rgb(from var(--ws-hit) r g b / 55%) !important;
	outline: 1px solid var(--ws-hit);
	border-radius: 2px;
}
]]
local SELECTION = "ws-copy-sel"
local HIT = "ws-copy-hit-"
local NOW = "ws-copy-now"
local MAX_HIT_NOTES = 40
local WARM_SECONDS = 0.008
local MAX_NODES = 600
local MAX_RANGES = 16
local READ_NODES = 5000
local READ_DEPTH = 8
local READ_CHARS = 64000
local READ_SECONDS = 0.015
local HEAD_BYTES = 160
local KEY_BYTES = 12
local NEEDLE_BYTES = 32
local NEEDLES = 3
local ALONE_BYTES = 8
local REPEATED = 0
local MISSING_BYTES = 400
local EDGE_NODES = 8
local EDGE_CHARS = 80
local SETTLE_SECONDS = 0.03
local CHASE_MS = 45
local CHASE_STEPS = 200
local STUCK_STEPS = 4
local MAX_LEAP = 6
local TRACKED_LEAP = 2
local EDGE_LINES = 3
local NEAR_LINES = 2
local MAX_LANDINGS = 16
local LOOSE_LINES = 6
local CAREFUL_LINES = 12
local DRIFT_LINES = 1
local HEAD_ROWS = 40
local MAX_SINGLE_LINES = 90
local ROUGH_GAP = 0.5
local KINDS: { [string]: Of } = { md = "source", text = "drawn", code = "drawn" }
local SKIP_ROLES = { "omp.user.tools", "omp.turn", "omp.welcome", "omp.notice" }

local chat = {}

local function skipped(role: unknown): boolean
	if type(role) ~= "string" then
		return false
	end
	for _, prefix in SKIP_ROLES do
		if string.sub(role, 1, #prefix) == prefix then
			return true
		end
	end
	return false
end

local function gather(node: TspNode, within: boolean, found: { Node })
	local props = node.p
	local role: unknown = if props then props.role else nil
	if node.k == "tool" or skipped(role) then
		return
	end
	local asked = within or (type(role) == "string" and string.find(role, "%.user$") ~= nil)
	local of: Of? = KINDS[node.k]
	if of ~= nil and props ~= nil then
		local text = props.text
		if type(text) == "string" and string.find(text, "%S") ~= nil then
			found[#found + 1] = { id = node.id, text = text, of = of, asked = asked }
		end
		return
	end
	if node.c then
		for _, child in node.c do
			gather(child, asked, found)
		end
	end
end

local function collect(cx: WindowCx, pane: number): ({ Node }?, boolean)
	local top = cx.session:surface(pane, { depth = 1, nodes = READ_NODES })
	if type(top) ~= "table" or top.main == nil then
		return nil, false
	end
	local groups: { { Node } } = {}
	local total = 0
	local whole = true
	local started = os.clock()
	local children = top.main.c or {}
	for at = #children, 1, -1 do
		if total >= MAX_NODES or os.clock() - started > READ_SECONDS then
			whole = false
			break
		end
		local found: { Node } = {}
		local child = children[at]
		if child.k ~= "tool" and (child.more or 0) > 0 then
			local subtree = cx.session:surface(pane, {
				root = child.id,
				depth = READ_DEPTH,
				nodes = READ_NODES,
				max_chars = READ_CHARS,
			})
			if type(subtree) == "table" and subtree.main ~= nil then
				gather(subtree.main, false, found)
			end
		else
			gather(child, false, found)
		end
		if #found > 0 then
			groups[#groups + 1] = found
			total += #found
		end
	end
	local nodes: { Node } = {}
	for at = #groups, 1, -1 do
		for _, node in groups[at] do
			nodes[#nodes + 1] = node
		end
	end
	return nodes, whole
end

local function cut(text: string): string
	if #text <= NEEDLE_BYTES then
		return text
	end
	local size = NEEDLE_BYTES
	while size > 0 and (string.byte(text, size + 1) or 0) >= 0x80 and (string.byte(text, size + 1) or 0) < 0xC0 do
		size -= 1
	end
	return string.sub(text, 1, size)
end

local function unlisted(text: string): string
	local body = string.gsub(string.sub(text, 1, HEAD_BYTES), "^%s*[-+*>]%s+", "")
	return (string.gsub(body, "^%s*%d+[.)]%s+", ""))
end

local function key(text: string): string
	return string.sub((string.gsub(text, "%W+", "")), 1, KEY_BYTES)
end

local function index_heads(c: Chat)
	for index, row in c.rows do
		local head = key(unlisted(row.text))
		if #head >= ALONE_BYTES then
			c.heads[head] = if c.heads[head] then REPEATED else index
		end
	end
end

local function needles(row: Row): { string }
	local held = row.needles
	if held then
		return held
	end
	local body = string.gsub(unlisted(row.text), "%]%b()", "]")
	local pieces: { string } = {}
	for piece in string.gmatch(body, "[^`*_~%[%]()<>|#\\]+") do
		local packed = string.gsub(piece, "%s+", "")
		if packed ~= "" then
			pieces[#pieces + 1] = cut(packed)
		end
	end
	table.sort(pieces, function(a: string, b: string): boolean
		return #a > #b
	end)
	local kept = table.move(pieces, 1, math.min(NEEDLES, #pieces), 1, {})
	row.needles = kept
	return kept
end

local function veils(row: Row): { markdown.Span }
	local held = row.veils
	if held then
		return held
	end
	local spans = markdown.veiled(row.text)
	row.veils = spans
	return spans
end

local function drawn(row: Row): doc.Drawn
	local held = row.drawn
	if held then
		return held
	end
	local fresh = markdown.drawn(row.text, veils(row))
	row.drawn = fresh
	return fresh
end

function chat.warm(c: Chat): boolean
	local started = os.clock()
	while c.warmed < #c.rows do
		c.warmed += 1
		drawn(c.rows[c.warmed])
		if c.warmed % 16 == 0 and os.clock() - started > WARM_SECONDS then
			return false
		end
	end
	return true
end

local function rebuild(c: Chat)
	local texts: { string } = {}
	local lines: { number } = {}
	local breaks: { [number]: boolean } = {}
	local shown: { [number]: boolean } = {}
	local starts = false
	for index, row in c.rows do
		starts = starts or row.starts
		if not row.gone then
			texts[#texts + 1] = row.text
			lines[#lines + 1] = index
			shown[row.node] = true
			if starts then
				breaks[#texts] = true
				starts = false
			end
		end
	end
	c.doc = doc.new(texts)
	c.doc.breaks = breaks
	c.doc.drawn = function(row: number): doc.Drawn
		return drawn(c.rows[lines[row]])
	end
	c.lines = lines
	c.shown = shown
	c.stale = false
end

function chat.open(cx: WindowCx, pane: number): Chat?
	local nodes, whole = collect(cx, pane)
	if nodes == nil then
		return nil
	end
	local rows: { Row } = {}
	local drawings: { Drawing } = {}
	for index, node in nodes do
		local offset = 0
		local starts = true
		local prose = node.of == "source"
		local fenced = false
		local drawn = if prose then markdown.drawings(node.text) else {}
		local next_drawn = 1
		for _, line in string.split(node.text, "\n") do
			while drawn[next_drawn] ~= nil and drawn[next_drawn].from <= offset do
				drawings[#drawings + 1] = { after = #rows, lines = drawn[next_drawn].lines }
				next_drawn += 1
			end
			local fence = prose and markdown.fence(line)
			if fence then
				fenced = not fenced
			end
			if fence or string.find(line, "%S") == nil or (prose and not fenced and markdown.rule(line)) then
				starts = true
			else
				rows[#rows + 1] = {
					node = index,
					offset = offset,
					text = line,
					starts = starts,
					veils = if prose and not fenced then nil else {},
					drawn = nil,
					needles = nil,
					gone = false,
					height = math.ceil(#line / layout.wrap) + (if starts then ROUGH_GAP else 0),
				}
				starts = false
			end
			offset += #line + 1
		end
	end
	if #rows == 0 then
		return nil
	end
	local c: Chat = {
		pane = pane,
		nodes = nodes,
		whole = whole,
		rows = rows,
		heads = {},
		drawings = drawings,
		doc = doc.new({}),
		lines = {},
		shown = {},
		tops = {},
		low = 0,
		high = 0,
		layout = nil,
		top = 0,
		least = -math.huge,
		most = math.huge,
		floor = -math.huge,
		ceiling = math.huge,
		pin = nil,
		moved = 0,
		went_up = false,
		went_down = false,
		scrolled_at = 0,
		unsettled = 0,
		head = "",
		tail = "",
		fresh_above = false,
		fresh_below = false,
		stale = false,
		selection_drawn = false,
		hits = "",
		hit_notes = 0,
		warmed = 0,
		travel = 0,
		since = nil,
		chase = 0,
	}
	index_heads(c)
	rebuild(c)
	return c
end

local function rising(found: { Found }): { Found }
	local best: { number } = {}
	local prior: { number } = {}
	local last = 0
	for at, item in found do
		best[at] = 1
		prior[at] = 0
		for before = 1, at - 1 do
			if found[before].stop < item.at and best[before] >= best[at] then
				best[at] = best[before] + 1
				prior[at] = before
			end
		end
		if last == 0 or best[at] > best[last] then
			last = at
		end
	end
	local kept: { Found } = {}
	while last ~= 0 do
		table.insert(kept, 1, found[last])
		last = prior[last]
	end
	return kept
end

local function seek(text: string, index: number, row: Row, from: number): Found?
	local wanted = needles(row)
	local first, last = math.huge, 0
	local hits = 0
	for _, needle in wanted do
		local at = string.find(text, needle, from, true)
		if at ~= nil then
			hits += 1
			first = math.min(first, at)
			last = math.max(last, at + #needle - 1)
		end
	end
	return if hits * 2 > #wanted then { row = index, at = first, stop = last } else nil
end

local function fit_drawings(c: Chat, l: Layout, marks: { Found })
	local at = 1
	for _, figure in l.figures do
		local above, below = 0, #c.rows + 1
		for _, mark in marks do
			if mark.at < figure.from then
				above = mark.row
			else
				below = mark.row
				break
			end
		end
		while c.drawings[at] ~= nil and c.drawings[at].after < above do
			at += 1
		end
		local drawing = c.drawings[at]
		if drawing ~= nil and drawing.after < below then
			layout.resize(l, figure, drawing.lines)
			at += 1
		end
	end
end

local function find_marks(c: Chat, l: Layout): { Found }
	local marks: { Found } = {}
	for _, part in l.parts do
		local index = c.heads[key(string.sub(l.text, part.from, part.from + math.min(part.size, HEAD_BYTES) - 1))]
		if index ~= nil and index ~= REPEATED then
			local first = needles(c.rows[index])[1]
			local at = string.find(string.sub(l.text, part.from, part.from + part.size - 1), first, 1, true)
			if at ~= nil then
				marks[#marks + 1] = { row = index, at = part.from, stop = part.from + at + #first - 2 }
			end
		end
	end
	return rising(marks)
end

local function between(c: Chat, l: Layout, mark: Found, following: Found): Stretch
	local gap = string.sub(l.text, mark.stop + 1, following.at - 1)
	local folded = string.find(gap, "%+%d") ~= nil
	local found: { Found } = {}
	local missing = 0
	local from = 1
	for index = mark.row + 1, following.row - 1 do
		local row = c.rows[index]
		local hit = seek(gap, index, row, from)
		if hit then
			from = hit.stop + 1
			found[#found + 1] = { row = index, at = mark.stop + hit.at, stop = mark.stop + hit.stop }
		else
			missing += math.min(#row.text, HEAD_BYTES)
			local said = c.nodes[row.node].asked and #(needles(row)[1] or "") >= ALONE_BYTES
			if said or (not folded and missing > #gap + MISSING_BYTES) then
				return { found = {}, fits = false }
			end
		end
	end
	return { found = found, fits = true }
end

local function trusted(c: Chat, l: Layout, marks: { Found }): ({ Found }, { Stretch })
	local stretches: { Stretch } = {}
	local first, last = 1, 0
	local start = 1
	for at = 1, #marks do
		local following = marks[at + 1]
		if following then
			stretches[at] = between(c, l, marks[at], following)
		end
		if following == nil or not stretches[at].fits then
			if at - start > last - first then
				first, last = start, at
			end
			start = at + 1
		end
	end
	return table.move(marks, first, last, 1, {}), table.move(stretches, first, last - 1, 1, {})
end

local function set_gone(c: Chat, index: number, gone: boolean)
	local row = c.rows[index]
	if row.gone ~= gone then
		row.gone = gone
		c.stale = true
	end
end

local function locate(c: Chat, l: Layout)
	local marks, stretches = trusted(c, l, find_marks(c, l))
	local tops: { [number]: number } = {}
	c.tops = tops
	c.low = 0
	c.high = 0
	if #marks == 0 then
		return
	end
	fit_drawings(c, l, marks)
	local first, last = marks[1], marks[#marks]
	local head = string.sub(l.text, 1, first.at - 1)
	local from = 1
	for index = math.max(1, first.row - HEAD_ROWS), first.row - 1 do
		local found = seek(head, index, c.rows[index], from)
		if found then
			tops[index] = layout.line_at(l, found.at)
			from = found.stop + 1
		end
	end
	for at, mark in marks do
		tops[mark.row] = layout.line_at(l, mark.at)
		set_gone(c, mark.row, false)
		local stretch = stretches[at]
		if stretch then
			for _, found in stretch.found do
				tops[found.row] = layout.line_at(l, found.at)
			end
			for index = mark.row + 1, marks[at + 1].row - 1 do
				set_gone(c, index, tops[index] == nil)
			end
		end
	end
	local tail = string.sub(l.text, last.stop + 1)
	from = 1
	for index = last.row + 1, #c.rows do
		local found = seek(tail, index, c.rows[index], from)
		if found == nil then
			break
		end
		tops[index] = layout.line_at(l, last.stop + found.at)
		set_gone(c, index, false)
		from = found.stop + 1
	end
	c.low = first.row
	c.high = last.row
	while tops[c.high + 1] ~= nil do
		c.high += 1
	end
	while tops[c.low - 1] ~= nil do
		c.low -= 1
	end
end

local function track_edges(c: Chat, l: Layout)
	local head = string.sub(l.text, 1, EDGE_CHARS)
	local tail = string.sub(l.text, -EDGE_CHARS)
	if c.went_up then
		c.fresh_below = false
		c.fresh_above = not c.went_down and (c.fresh_above or head ~= c.head)
	elseif c.went_down then
		c.fresh_above = false
		c.fresh_below = c.fresh_below or tail ~= c.tail
	end
	c.went_up = false
	c.went_down = false
	c.head = head
	c.tail = tail
end

local function shifted(c: Chat, before: { [number]: number }): number?
	for index, line in c.tops do
		local was = before[index]
		if was ~= nil then
			return line - was
		end
	end
	return nil
end

local function narrow(c: Chat, least: number, most: number, shift: number?)
	local low = if shift then c.least + shift - DRIFT_LINES else -math.huge
	local high = if shift then c.most + shift + DRIFT_LINES else math.huge
	if low > most then
		low, high = most - DRIFT_LINES, most
	elseif high < least then
		low, high = least, least + DRIFT_LINES
	else
		low, high = math.max(low, least), math.min(high, most)
	end
	c.least = low
	c.most = high
	c.top = if shift then math.clamp(c.top + shift, low, high) else (low + high) / 2
end

local function calibrate(c: Chat, l: Layout, before: { [number]: number })
	local view = l.view
	local starts = c.low == 0 or (c.whole and c.rows[c.low].node <= EDGE_NODES)
	local ends = c.high == 0 or #c.nodes - c.rows[c.high].node <= EDGE_NODES
	local settled = os.clock() - c.scrolled_at >= SETTLE_SECONDS
	local slack = if settled then 0 else c.unsettled
	if settled then
		track_edges(c, l)
	end
	c.moved = 0
	c.floor = if starts then 0 else -math.huge
	c.ceiling = if ends then math.max(0, l.height - view) else math.huge
	local least = math.max(if starts then 0 else view, l.last_top - view * (if c.fresh_below then 2 else 3)) - slack
	local most = math.min(
		if ends then l.height - view else l.height - view * 2,
		l.first_height + view * (if c.fresh_above and not starts then 1 else 2)
	) + slack
	if least > most then
		least, most = most, least
	end
	if c.pin then
		c.top = if c.pin == "top" then 0 else math.max(0, l.height - view)
		c.least = c.top
		c.most = c.top
	elseif c.layout == nil and ends then
		c.top = most
		c.least = least
		c.most = most
	else
		narrow(c, least, most, shifted(c, before))
	end
	if settled then
		c.pin = nil
	end
	c.layout = l
end

function chat.veiled(c: Chat, at: Pos): boolean
	return markdown.over(veils(c.rows[c.lines[at.row]]), at.col) ~= nil
end

function chat.land(c: Chat, at: Pos): Pos
	local row = c.rows[c.lines[at.row]]
	local col = markdown.land(veils(row), row.text, at.col)
	return { row = at.row, col = doc.snap(row.text, col or at.col) }
end

local function remap(c: Chat, index: number, col: number, way: number): Pos
	local low, high = 1, #c.lines
	while low < high do
		local middle = (low + high) // 2
		if c.lines[middle] >= index then
			high = middle
		else
			low = middle + 1
		end
	end
	if c.lines[low] == index then
		return doc.clamp(c.doc, { row = low, col = col })
	end
	if way < 0 and low > 1 and c.lines[low] > index then
		low -= 1
	end
	return chat.land(c, { row = low, col = 0 })
end

function chat.line_of(c: Chat, at: Pos): number
	return c.lines[at.row]
end

function chat.at_line(c: Chat, line: number, col: number): Pos
	return remap(c, line, col, 0)
end

function chat.sync(cx: WindowCx, c: Chat, at: Pos, anchor: Pos?, toward: number?): (Pos, Pos?, boolean)
	local l = layout.read(cx, c.pane)
	if l == nil then
		return at, anchor, true
	end
	local way = toward or c.moved
	local row = c.lines[at.row]
	local anchor_row = if anchor then c.lines[anchor.row] else nil
	local before = c.tops
	locate(c, l)
	calibrate(c, l, before)
	if not c.stale then
		return at, anchor, true
	end
	rebuild(c)
	local landed = remap(c, row, at.col, way)
	local held_anchor = if anchor and anchor_row then remap(c, anchor_row, anchor.col, way) else nil
	return landed, held_anchor, c.lines[landed.row] == row
end

local function mark_scroll(c: Chat, lines: number)
	local now = os.clock()
	c.unsettled = math.abs(lines) + (if now - c.scrolled_at < SETTLE_SECONDS then c.unsettled else 0)
	c.scrolled_at = now
	c.moved = lines
	c.went_up = c.went_up or lines < 0
	c.went_down = c.went_down or lines > 0
end

local function scroll_lines(cx: WindowCx, c: Chat, l: Layout, lines: number)
	if l.grid == nil then
		lines = math.clamp(lines, -MAX_SINGLE_LINES, MAX_SINGLE_LINES)
	end
	if lines == 0 then
		return
	end
	screen.scroll(cx, lines, l.grid)
	c.top += lines
	c.least += lines
	c.most += lines
	c.travel += lines
	if c.top < c.floor or c.top > c.ceiling then
		c.since = nil
	end
	c.pin = nil
	mark_scroll(c, lines)
end

local function scroll_edge(cx: WindowCx, c: Chat, edge: "top" | "bottom")
	cx:action(if edge == "top" then "scroll_top" else "scroll_bottom")
	local l = c.layout
	if l then
		c.top = if edge == "top" then 0 else math.max(0, l.height - l.view)
		c.least = c.top
		c.most = c.top
	end
	c.pin = edge
	c.since = edge
	c.travel = 0
	mark_scroll(c, if edge == "top" then -1 else 1)
end

local function held(l: Layout, y: number): number
	local edge = math.min(EDGE_LINES, (l.view - 1) // 2)
	return math.clamp(y, edge, l.view - 1 - edge)
end

local function height(c: Chat, at: Pos): number?
	local line = c.tops[c.lines[at.row]]
	return if line then line + at.col // layout.wrap - c.top else nil
end

local function bring(cx: WindowCx, c: Chat, l: Layout, y: number, to: number, near: number): boolean
	local wanted = c.top + y - to
	local shift = math.round(math.max(c.floor, math.min(c.ceiling, wanted)) - c.top)
	if math.abs(shift) <= near and (near == 0 or held(l, y) == y) then
		return false
	end
	if c.most - c.least > LOOSE_LINES then
		shift = math.clamp(shift, -CAREFUL_LINES, CAREFUL_LINES)
	end
	scroll_lines(cx, c, l, shift)
	return shift ~= 0
end

local function aimed(l: Layout, goal: Goal): number
	return if type(goal) == "table" and goal.y ~= nil then goal.y else l.view // 2
end

local function leap(c: Chat, l: Layout, index: number): number
	local from = if index > c.high then c.high else index
	local to = if index > c.high then index else c.low
	local total = 0
	for row = math.max(1, from), math.min(#c.rows, to) do
		if not c.rows[row].gone then
			total += c.rows[row].height
		end
	end
	local far = total // (l.view * 2)
	local lines = ((l.grid or l.view) - 1) * (if far > MAX_LEAP then MAX_LEAP else TRACKED_LEAP)
	return if index > c.high then lines else -lines
end

local function at_end(c: Chat, below: boolean): boolean
	if below then
		return c.top >= c.ceiling - NEAR_LINES
	end
	return c.top <= c.floor + NEAR_LINES
end

local function give_up(c: Chat, index: number)
	local below = index > c.high
	for row = if below then c.high + 1 else index, if below then index else c.low - 1 do
		c.rows[row].gone = true
	end
	c.stale = true
	c.moved = if below then -1 else 1
end

type Hunt = { run: number, goal: Goal, steps: number, landings: number, seen: string, still: number, settle: Settle }

local function chase(cx: WindowCx, c: Chat, h: Hunt)
	local function again()
		h.steps += 1
		tern.timer(CHASE_MS, function(next: WindowCx?)
			if next then
				chase(next, c, h)
			end
		end)
	end
	if h.run ~= c.chase or cx.session:focused() ~= c.pane then
		return
	end
	local at = h.settle(cx)
	local l = c.layout
	if at == nil or l == nil or h.steps >= CHASE_STEPS then
		return
	end
	local range = `{c.low}:{c.high}`
	h.still = if range == h.seen then h.still + 1 else 0
	h.seen = range
	if c.low == 0 then
		if h.still < STUCK_STEPS then
			again()
		end
		return
	end
	local y = height(c, at)
	if y ~= nil then
		if h.goal == "keep" and held(l, y) == y then
			return
		end
		h.landings += 1
		local near = if type(h.goal) == "table" and h.goal.y ~= nil then 0 else NEAR_LINES
		if h.landings > MAX_LANDINGS or not bring(cx, c, l, y, aimed(l, h.goal), near) then
			return
		end
		h.goal = if h.goal == "keep" then "center" else h.goal
	elseif h.still < STUCK_STEPS then
		scroll_lines(cx, c, l, leap(c, l, c.lines[at.row]))
	elseif at_end(c, c.lines[at.row] > c.high) then
		give_up(c, c.lines[at.row])
	else
		return
	end
	again()
end

local function check(c: Chat, goal: Goal, settle: Settle)
	c.chase += 1
	local h: Hunt = { run = c.chase, goal = goal, steps = 0, landings = 0, seen = "", still = 0, settle = settle }
	tern.timer(CHASE_MS, function(next: WindowCx?)
		if next then
			chase(next, c, h)
		end
	end)
end

function chat.check(c: Chat, settle: Settle)
	check(c, "keep", settle)
end

function chat.follow(cx: WindowCx, c: Chat, at: Pos, goal: "keep" | "center", settle: Settle)
	local l = c.layout
	local y = height(c, at)
	if l ~= nil and y ~= nil and goal == "keep" and held(l, y) == y then
		check(c, goal, settle)
		return
	end
	if at.row == c.doc.first and c.whole then
		scroll_edge(cx, c, "top")
	elseif at.row == c.doc.last then
		scroll_edge(cx, c, "bottom")
	elseif l ~= nil and y ~= nil then
		bring(cx, c, l, y, l.view // 2, NEAR_LINES)
	end
	check(c, if y == nil then "center" else goal, settle)
end

function chat.place(c: Chat, at: Pos): Place
	local since: Since = c.since or "search"
	if c.since == nil then
		c.since = since
		c.travel = 0
	end
	return {
		y = height(c, at),
		edge = if c.top >= c.ceiling - 1 then "bottom" elseif c.top <= c.floor + 1 then "top" else nil,
		since = since,
		travel = c.travel,
	}
end

function chat.back(cx: WindowCx, c: Chat, place: Place, settle: Settle)
	local l = c.layout
	local since = place.since
	if math.abs(place.travel) < math.abs(place.travel - c.travel) then
		if since == "top" then
			scroll_edge(cx, c, "top")
		elseif since == "bottom" then
			scroll_edge(cx, c, "bottom")
		end
	end
	local exact = c.since == since
	if exact and l then
		scroll_lines(cx, c, l, place.travel - c.travel)
	elseif place.edge then
		scroll_edge(cx, c, place.edge)
	end
	check(c, if exact or place.edge then "keep" else place, settle)
end

function chat.page(c: Chat, at: Pos, way: number, full: boolean): number
	local l = c.layout
	local here = c.tops[c.lines[at.row]]
	local row = math.clamp(at.row + way, c.doc.first, c.doc.last)
	if l == nil or here == nil then
		return row
	end
	local span = if full then l.view - 2 else l.view // 2
	while row + way >= c.doc.first and row + way <= c.doc.last do
		local line = c.tops[c.lines[row + way]]
		if line == nil or math.abs(line - here) > span then
			break
		end
		row += way
	end
	return row
end

local function nearest(c: Chat, y: number): number?
	local found: number? = nil
	local gap = math.huge
	for row, index in c.lines do
		local line = c.tops[index]
		if line ~= nil and math.abs(line - c.top - y) < gap then
			gap = math.abs(line - c.top - y)
			found = row
		end
	end
	return found
end

function chat.roll(cx: WindowCx, c: Chat, at: Pos, lines: number): number
	local l = c.layout
	if l == nil then
		return at.row
	end
	scroll_lines(cx, c, l, lines)
	local y = height(c, at)
	if y == nil or held(l, y) == y then
		return at.row
	end
	return nearest(c, held(l, y)) or at.row
end

local function selected_row(cx: WindowCx, c: Chat): Pos?
	local selection = cx.session:selection(c.pane)
	local source = if selection == nil then nil else selection.source
	local range = if source == nil then nil else source.ranges[1]
	if range == nil then
		return nil
	end
	local found: Pos? = nil
	for row, index in c.lines do
		local line = c.rows[index]
		if c.nodes[line.node].id == range.node and (found == nil or line.offset <= range.from) then
			local col = range.from - line.offset
			found = { row = row, col = if col >= 0 and col <= #line.text then doc.snap(line.text, col) else 0 }
		end
	end
	return found
end

function chat.start(cx: WindowCx, c: Chat): Pos
	chat.sync(cx, c, { row = c.doc.last, col = 0 }, nil)
	local selected = selected_row(cx, c)
	if selected ~= nil then
		return chat.land(c, selected)
	end
	local l = c.layout
	local row = c.doc.last
	if l ~= nil and c.tops[c.lines[row]] == nil then
		row = nearest(c, l.view // 2) or row
	end
	return chat.land(c, { row = row, col = 0 })
end

local function spot(c: Chat, row: number): Spot
	local line = c.rows[c.lines[row]]
	return { node = line.node, offset = line.offset }
end

function chat.ranges(c: Chat, a: Pos, b: Pos, linewise: boolean): { NoteRange }
	local first, last = doc.ordered(a, b)
	local head, tail = spot(c, first.row), spot(c, last.row)
	local ranges: { NoteRange } = {}
	for index = head.node, tail.node do
		if not c.shown[index] then
			continue
		end
		local node = c.nodes[index]
		local from = 0
		local to = #node.text
		if index == head.node then
			from = head.offset + (if linewise then 0 else first.col)
		end
		if index == tail.node then
			local line = c.doc.rows[last.row]
			to = tail.offset + (if linewise then #line else doc.after(line, last.col))
		end
		if to > from then
			ranges[#ranges + 1] = { node = node.id, from = from, to = to, of = node.of }
		end
	end
	return ranges
end

function chat.text(c: Chat, a: Pos, b: Pos, linewise: boolean): string
	local by_id: { [string]: string } = {}
	for _, node in c.nodes do
		by_id[node.id] = node.text
	end
	local parts: { string } = {}
	for _, range in chat.ranges(c, a, b, linewise) do
		local part = string.sub(by_id[range.node], range.from + 1, range.to)
		parts[#parts + 1] = (string.gsub((string.gsub(part, "[ \t]+\n", "\n")), "%s+$", ""))
	end
	return table.concat(parts, "\n\n")
end

local function cursor_range(c: Chat, at: Pos): NoteRange
	local place = spot(c, at.row)
	local node = c.nodes[place.node]
	local from = place.offset + at.col
	if from >= #node.text then
		from = doc.last_col(node.text)
	end
	return { node = node.id, from = from, to = doc.after(node.text, from), of = node.of }
end

local function draw_hits(cx: WindowCx, c: Chat, at: Pos, query: string)
	local l = c.layout
	local ranges: { NoteRange } = {}
	local beyond: { NoteRange } = {}
	local now: NoteRange? = nil
	local marks: { string } = { query }
	if query ~= "" and l ~= nil and c.low > 0 then
		for row, index in c.lines do
			local line = c.tops[index]
			if line ~= nil and line >= c.top - l.view and line <= c.top + l.view * 2 then
				for _, match in motion.matches(c.doc, query, row, row) do
					local place = c.rows[index]
					local node = c.nodes[place.node]
					local range: NoteRange = {
						node = node.id,
						from = place.offset + match.col,
						to = place.offset + doc.after(place.text, match.to_col),
						of = node.of,
					}
					if match.row == at.row and match.col == at.col then
						now = range
						marks[#marks + 1] = "*"
					elseif line + 1 >= c.top and line <= c.top + l.view then
						ranges[#ranges + 1] = range
					else
						beyond[#beyond + 1] = range
					end
					marks[#marks + 1] = `{range.node}:{range.from}`
				end
			end
		end
	end
	local room = MAX_HIT_NOTES * MAX_RANGES
	table.move(beyond, 1, math.max(0, math.min(#beyond, room - #ranges)), #ranges + 1, ranges)
	local stamp = table.concat(marks, " ")
	if stamp == c.hits then
		return
	end
	c.hits = stamp
	local notes = math.min(MAX_HIT_NOTES, math.ceil(#ranges / MAX_RANGES))
	for note = 1, notes do
		local first = (note - 1) * MAX_RANGES + 1
		cx.session:annotate(c.pane, {
			id = HIT .. note,
			ranges = table.move(ranges, first, math.min(#ranges, first + MAX_RANGES - 1), 1, {}),
			tone = "user",
			look = "highlight",
		})
	end
	for note = notes + 1, c.hit_notes do
		cx.session:unannotate(c.pane, HIT .. note)
	end
	c.hit_notes = notes
	if now then
		cx.session:annotate(c.pane, { id = NOW, ranges = { now }, tone = "neutral", look = "highlight" })
	else
		cx.session:unannotate(c.pane, NOW)
	end
end

function chat.draw(cx: WindowCx, c: Chat, at: Pos, anchor: Pos?, linewise: boolean, query: string)
	tern.css(CURSOR, CURSOR_SHEET)
	draw_hits(cx, c, at, query)
	cx.session:annotate(c.pane, { id = CURSOR, ranges = { cursor_range(c, at) }, tone = "pending", look = "underline" })
	local ranges: { NoteRange } = if anchor then chat.ranges(c, anchor, at, linewise) else {}
	if anchor and #ranges > MAX_RANGES then
		local start = if doc.earlier(at, anchor) then 1 else #ranges - MAX_RANGES + 1
		ranges = table.move(ranges, start, start + MAX_RANGES - 1, 1, {})
	end
	if #ranges > 0 then
		cx.session:annotate(c.pane, { id = SELECTION, ranges = ranges, tone = "info", look = "highlight" })
		c.selection_drawn = true
	elseif c.selection_drawn then
		cx.session:unannotate(c.pane, SELECTION)
		c.selection_drawn = false
	end
end

function chat.clear(cx: WindowCx?, c: Chat)
	c.chase += 1
	c.selection_drawn = false
	tern.css(CURSOR, "")
	local notes = c.hit_notes
	c.hits = ""
	c.hit_notes = 0
	if cx ~= nil and cx.session:pane(c.pane) ~= nil then
		cx.session:unannotate(c.pane, CURSOR)
		cx.session:unannotate(c.pane, SELECTION)
		cx.session:unannotate(c.pane, NOW)
		for note = 1, notes do
			cx.session:unannotate(c.pane, HIT .. note)
		end
	end
end

return chat
