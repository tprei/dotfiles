--!strict
local doc = require("./doc")
local markdown = require("./markdown")
local outline = require("./outline")
local types = require("./types")
local width = require("../terminal/width")

type Doc = doc.Doc
type Pos = doc.Pos
type Piece = markdown.Piece
type Node = outline.Node
type Shown = outline.Shown
type Part = outline.Part
type Fence = { from: number, to: number }
type Row = { node: Node?, line: number, stop: number, pieces: { Piece }, kind: types.Kind, fence: Fence? }
type Slice = { from: number, to: number, gap: string? }
type Block = { rows: { Row }, texts: { string }, joins: { [number]: string }, fence: Fence? }
export type Spot = { node: string, at: number }
export type Found = { first: number, score: number, sure: boolean }

export type Page = {
	pane: number,
	children: { TspNode },
	parts: { [number]: { Part } },
	folds: outline.Folds,
	held: { number },
	run: { Part },
	runs: number,
	ran: boolean,
	closed: boolean,
	below_at: number?,
	snap: boolean,
	left: number,
	texts: { [string]: string },
	rows: { [number]: Row },
	doc: Doc,
	searched: number,
	found: Found?,
	top: number,
	height: number,
	cut: number,
	cols: number,
	complete: boolean,
	capped: boolean,
}

local MAX_ROWS = 30000
local READ_NODES = 5000
local READ_DEPTH = 8
local READ_CHARS = 64000
local LOAD_SECONDS = 0.01
local TAB_CELLS = 4
local MIN_ROWS = 4
local MIN_COLS = 12
local MAX_COLS = 130
local MIN_KNOWN = 6
local NEARBY = 12
local OVERLAP = 4
local SURE = 0.8
local RECENT = 5
local ROW_PX = 16.5
local FRAME_PX = 41
local DRAWING_PX = 965
local DRAWING_ROWS = 14
local BLANK: Row = { node = nil, line = 0, stop = 0, pieces = {}, kind = "text" }
local ASK_BLANK: Row = { node = nil, line = 0, stop = 0, pieces = {}, kind = "ask" }

local page = {}

local function blank_doc(): Doc
	return { first = 1, last = 0, rows = {}, joins = {}, version = 0, held = {}, hits = nil }
end

local function whole(cx: WindowCx, pane: number, child: TspNode): TspNode
	if (child.more or 0) == 0 then
		return child
	end
	local subtree = cx.session:surface(pane, {
		root = child.id,
		depth = READ_DEPTH,
		nodes = READ_NODES,
		max_chars = READ_CHARS,
	})
	return if type(subtree) == "table" and subtree.main then subtree.main else child
end

local function fits(text: string, cols: number): boolean
	return #text <= cols and string.find(text, "[\t\128-\255]") == nil
end

local function limit_of(text: string, from: number, cols: number): number
	local col = from
	local used = 0
	while col < #text do
		local after = doc.after(text, col)
		local char = string.sub(text, col + 1, after)
		used += if char == "\t" then TAB_CELLS else width.cells(char, #char)
		if used > cols then
			return math.max(col, doc.after(text, from))
		end
		col = after
	end
	return #text
end

local function wrap(text: string, cols: number): { Slice }
	if fits(text, cols) then
		return { { from = 0, to = #text, gap = nil } }
	end
	local plain = string.find(text, "[\t\128-\255]") == nil
	local indent = #(string.match(text, "^%s*") or "")
	local out: { Slice } = {}
	local from = 0
	while true do
		local limit = if plain then math.min(#text, from + cols) else limit_of(text, from, cols)
		if limit >= #text then
			out[#out + 1] = { from = from, to = #text, gap = nil }
			return out
		end
		local cut = limit
		if string.sub(text, limit + 1, limit + 1) ~= " " then
			local space = limit
			while space > from and string.sub(text, space, space) ~= " " do
				space -= 1
			end
			if space > from + 1 and space > indent then
				cut = space
			end
		end
		local stop = cut
		while stop > from + 1 and string.sub(text, stop, stop) == " " do
			stop -= 1
		end
		local after = cut
		while string.sub(text, after + 1, after + 1) == " " do
			after += 1
		end
		out[#out + 1] = { from = from, to = stop, gap = string.sub(text, stop + 1, after) }
		from = after
	end
end

local function slice(pieces: { Piece }, from: number, to: number): { Piece }
	local out: { Piece } = {}
	local at = 0
	for _, piece in pieces do
		local first = math.max(from, at)
		local last = math.min(to, at + #piece.text)
		if last > first then
			out[#out + 1] = {
				raw = piece.raw + first - at,
				text = string.sub(piece.text, first - at + 1, last - at),
				class = piece.class,
			}
		end
		at += #piece.text
	end
	return out
end

local function text_of(pieces: { Piece }): string
	if #pieces == 1 then
		return pieces[1].text
	end
	local parts: { string } = {}
	for at, piece in pieces do
		parts[at] = piece.text
	end
	return table.concat(parts)
end

local function put_line(b: Block, shown: Shown, line: number, source: string, prose: boolean, cols: number)
	local pieces: { Piece }, heading = { { raw = 0, text = source, class = "" } }, false
	if prose then
		pieces, heading = markdown.pieces(source)
	end
	local kind: types.Kind = shown.kind or (if heading then "head" elseif prose then "text" else "code")
	local text = text_of(pieces)
	for _, part in wrap(text, cols) do
		b.rows[#b.rows + 1] = {
			node = if shown.kind == "fold" then nil else shown.node,
			fence = b.fence,
			line = line,
			stop = line + #source,
			pieces = slice(pieces, part.from, part.to),
			kind = kind,
		}
		b.texts[#b.texts + 1] = string.sub(text, part.from + 1, part.to)
		if part.gap then
			b.joins[#b.rows] = part.gap
		end
	end
end

local function put_blank(b: Block)
	b.rows[#b.rows + 1] = BLANK
	b.texts[#b.texts + 1] = ""
end

local function cut_rows(b: Block, count: number)
	for at = count + 1, #b.rows do
		b.rows[at], b.texts[at], b.joins[at] = nil, nil, nil
	end
	b.joins[count] = nil
	b.rows[count].kind = "cut"
end

local function closing(lines: { string }, open: number): number
	for at = open + 1, #lines do
		if markdown.fence(lines[at]) then
			return at
		end
	end
	return #lines
end

local function drawn_rows(svg: string): number
	local wide, tall = string.match(svg, 'viewBox="[%d.-]+[%s,]+[%d.-]+[%s,]+([%d.]+)[%s,]+([%d.]+)')
	local w, h = tonumber(wide or ""), tonumber(tall or "")
	if w == nil or h == nil or w <= 0 then
		return DRAWING_ROWS
	end
	return math.max(1, math.round((h * math.min(1, DRAWING_PX / w) + FRAME_PX) / ROW_PX))
end

local function put_drawing(b: Block, node: Node, from: number, svg: string, stop: number)
	for at = 1, drawn_rows(svg) do
		b.rows[#b.rows + 1] = {
			node = node,
			line = from,
			stop = stop,
			pieces = {},
			kind = if at == 1 then "art" else "text",
		}
		b.texts[#b.texts + 1] = ""
	end
end

local function put_shown(b: Block, shown: Shown, cols: number, tight: boolean)
	local node = shown.node
	local first, last = shown.first or 1, shown.last or math.huge
	local offset = 0
	local gap = not tight
	local fenced = false
	local hidden = 0
	local lines = string.split(node.text, "\n")
	if shown.first == nil then
		node.from = 0
	end
	if shown.last == nil then
		node.to = #node.text
	end
	for at, line in lines do
		local source = (string.gsub(line, "%s+$", ""))
		local fence = node.of == "source" and markdown.fence(line)
		local prose = node.of == "source" and not fenced
		if fence then
			fenced = not fenced
		end
		if at >= first and at <= last then
			node.from = math.min(node.from, offset)
			node.to = math.max(node.to, offset + #line)
		end
		if at < first or at > last then
			gap = gap and at < first
		elseif at <= hidden then
			gap = true
		elseif fence and fenced and markdown.drawing(line) then
			hidden = closing(lines, at)
			local svg = table.concat(lines, "\n", at, hidden)
			if gap then
				put_blank(b)
			end
			put_drawing(b, node, offset, svg, offset + #svg)
		elseif fence or (prose and (source == "" or markdown.rule(line))) then
			gap = true
			if fence and fenced then
				b.fence = { from = offset, to = #node.text }
			elseif fence and b.fence then
				b.fence.to = offset + #line
				b.fence = nil
			end
		else
			if gap then
				local above = b.rows[#b.rows]
				b.rows[#b.rows + 1] = if above and above.kind == "ask" and shown.kind == "ask" then ASK_BLANK else BLANK
				b.texts[#b.texts + 1] = ""
				gap = false
			end
			local before = #b.rows
			put_line(b, shown, offset, source, prose, cols)
			if shown.rows and #b.rows > before + shown.rows then
				cut_rows(b, before + shown.rows)
			end
		end
		offset += #line + 1
	end
	b.fence = nil
end

local function put_fold(b: Block, text: string)
	b.rows[#b.rows + 1] = {
		node = nil,
		line = 0,
		stop = 0,
		pieces = { { raw = 0, text = text, class = "" } },
		kind = "fold",
	}
	b.texts[#b.texts + 1] = text
end

local function put_all(b: Block, list: { Shown }, cols: number, tight: boolean)
	for at, shown in list do
		put_shown(b, shown, cols, if at == 1 then tight else shown.tight == true)
	end
end

local function worked(p: Page, steps: { Part }): string
	local from: number? = nil
	local to = p.below_at or 0
	local added, removed = 0, 0
	for _, step in steps do
		if step.work == "step" then
			from = from or step.at
			to = math.max(to, (step.at or 0) + (step.took or 0))
			added += step.added or 0
			removed += step.removed or 0
		end
	end
	local spent = if from == nil or to < from then "" else " for " .. outline.elapsed(to - from)
	return `Worked{spent}{outline.stat(added, removed)}`
end

local function put_run(cx: WindowCx, p: Page, b: Block): boolean
	local steps: { Part } = {}
	local own, ended = false, p.closed
	for at = #p.run, 1, -1 do
		local part = p.run[at]
		local before = steps[#steps]
		if part.joins and before and before.name == part.joins then
			local joined = table.clone(before)
			joined.took = (before.took or 0) + (part.took or 0)
			steps[#steps] = joined
		elseif part.work ~= "carried" then
			steps[#steps + 1] = part
			own = own or part.work == "step"
			ended = ended or part.ended == true
		elseif #steps == 0 then
			put_all(b, part.shown, p.cols, false)
		end
	end
	local working = own and not ended
	local hidden = 0
	if own and p.folds.steps then
		local all = p.folds.finished and not working
		local extra = if all then #steps else math.max(0, #steps - RECENT)
		local held = p.held[p.runs + 1] or (if extra >= 2 then extra else 0)
		hidden = if held > 0 then extra else 0
		if #b.rows > 0 then
			put_blank(b)
		end
		put_fold(b, if working then "Working" else worked(p, steps))
		if held > 0 then
			put_fold(b, `+{held} steps`)
		end
	end
	for at = hidden + 1, #steps do
		local part = steps[at]
		if not own then
			put_all(b, part.alone or part.shown, p.cols, false)
			continue
		end
		local card = part.card
		local open = p.folds.steps and working and at == #steps
		local above = b.rows[#b.rows]
		local shown = part.shown[1]
		local apart = shown.kind == "thought" and shown.rows == nil and above ~= nil and above.kind == "thought"
		local list = if card and open then outline.card(whole(cx, p.pane, card)) else part.shown
		put_all(b, list, p.cols, p.folds.steps and not apart)
	end
	return own
end

local function prepend(p: Page, b: Block)
	local first = p.doc.first - #b.rows
	for at, row in b.rows do
		p.rows[first + at - 1] = row
		p.doc.rows[first + at - 1] = b.texts[at]
		p.doc.joins[first + at - 1] = b.joins[at]
		if row.node then
			p.texts[row.node.id] = row.node.text
		end
	end
	p.doc.first = first
	doc.hold(p.doc, p.doc.held or {}, first, first + #b.rows - 1)
end

local function flush(cx: WindowCx, p: Page)
	if #p.run > 0 then
		local b: Block = { rows = {}, texts = {}, joins = {} }
		if put_run(cx, p, b) then
			p.runs += 1
		end
		prepend(p, b)
		p.run = {}
		p.ran = true
	end
end

local function read_folds(cx: WindowCx): outline.Folds
	return {
		steps = cx.settings:get("surface_fold_work") == true,
		finished = cx.settings:get("surface_fold_finished") == true,
		thoughts = cx.settings:get("surface_fold_thinking") == true,
		thought_rows = nil,
	}
end

function page.open(cx: WindowCx, pane: number): Page?
	local tree = cx.session:surface(pane, { depth = 1, nodes = READ_NODES })
	if type(tree) ~= "table" or tree.main == nil then
		return nil
	end
	local children = tree.main.c or {}
	return {
		pane = pane,
		children = children,
		parts = {},
		folds = read_folds(cx),
		held = {},
		run = {},
		runs = 0,
		ran = false,
		closed = false,
		below_at = nil,
		snap = false,
		left = #children,
		texts = {},
		rows = {},
		doc = blank_doc(),
		searched = 1,
		found = nil,
		top = 1,
		height = MIN_ROWS,
		cut = 0,
		cols = MIN_COLS,
		complete = #children == 0,
		capped = false,
	}
end

function page.folds(cx: WindowCx, p: Page, held: { number }, short: boolean)
	local rows: unknown = cx.settings:get("surface_thought_lines")
	p.held = held
	p.folds.thought_rows = if short and type(rows) == "number" then math.max(1, rows) else nil
end

function page.extend(cx: WindowCx, p: Page): boolean
	if p.complete then
		return false
	end
	local started = os.clock()
	p.doc.held = p.doc.held or {}
	while p.left > 0 and not p.capped and os.clock() - started < LOAD_SECONDS do
		local child = p.children[p.left]
		local parts = p.parts[p.left]
			or outline.read(if child.k == "tool" and p.folds.steps then child else whole(cx, p.pane, child), p.folds)
		p.parts[p.left] = parts
		for at = #parts, 1, -1 do
			local part = parts[at]
			if part.work then
				p.run[#p.run + 1] = part
				continue
			end
			flush(cx, p)
			p.closed = p.closed or part.live ~= true
			p.below_at = if part.shown[1].kind == "bad" then nil else part.at
			local b: Block = { rows = {}, texts = {}, joins = {} }
			put_all(b, part.shown, p.cols, false)
			if p.ran and part.at == nil then
				put_blank(b)
			end
			prepend(p, b)
			p.ran = false
		end
		p.left -= 1
		p.capped = p.left > 0 and p.doc.last - p.doc.first >= MAX_ROWS
	end
	p.complete = p.left == 0 or p.capped
	if p.complete then
		flush(cx, p)
	end
	return true
end

function page.empty(p: Page): boolean
	return p.doc.last < p.doc.first
end

function page.resize(p: Page, cols: number, rows: number): boolean
	local wide = math.clamp(cols, MIN_COLS, MAX_COLS)
	p.height = math.max(MIN_ROWS, rows)
	if wide == p.cols then
		return false
	end
	p.cols = wide
	p.run = {}
	p.runs = 0
	p.ran = false
	p.closed = false
	p.below_at = nil
	p.left = #p.children
	p.complete = p.left == 0
	p.capped = false
	p.rows = {}
	p.doc = blank_doc()
	p.searched = 1
	p.found = nil
	return true
end

function page.spot(p: Page, pos: Pos): Spot?
	local index, col = pos.row, pos.col
	while index < p.doc.last and p.rows[index].node == nil do
		index, col = index + 1, 0
	end
	local row = p.rows[index]
	if row == nil or row.node == nil then
		return nil
	end
	local at = 0
	local raw = row.line
	for _, piece in row.pieces do
		if col < at + #piece.text then
			return { node = row.node.id, at = row.line + piece.raw + col - at }
		end
		at += #piece.text
		raw = row.line + piece.raw + #piece.text
	end
	return { node = row.node.id, at = raw }
end

function page.find(p: Page, spot: Spot): Pos?
	local found: Pos? = nil
	for index = p.doc.first, p.doc.last do
		local row = p.rows[index]
		if row.node == nil then
			continue
		elseif row.node.id == spot.node then
			if #row.pieces == 0 and spot.at <= row.stop then
				return if spot.at < row.line and found then found else { row = index, col = 0 }
			end
			local at = 0
			for _, piece in row.pieces do
				local raw = row.line + piece.raw
				if spot.at < raw then
					return found or { row = index, col = at }
				elseif spot.at < raw + #piece.text then
					return { row = index, col = at + spot.at - raw }
				end
				at += #piece.text
				found = { row = index, col = doc.last_col(doc.line(p.doc, index)) }
			end
		elseif found then
			return found
		end
	end
	return found
end

local function bottom(p: Page): number
	return math.max(p.doc.first, p.doc.last - p.height + 1)
end

function page.view(p: Page, top: number)
	p.top = math.clamp(top, p.doc.first, bottom(p))
end

function page.back(p: Page, rows: number)
	page.view(p, bottom(p) - rows)
end

function page.scroll(p: Page, rows: number)
	if rows < 0 or p.top < bottom(p) then
		page.view(p, p.top + rows)
	end
end

function page.last_shown(p: Page): number
	return math.min(p.doc.last, p.top + p.height - 1 - p.cut)
end

function page.show(p: Page, row: number, centered: boolean)
	if row >= p.top and row <= page.last_shown(p) then
		return
	elseif centered then
		page.view(p, row - p.height // 2)
	else
		page.view(p, if row < p.top then row else row - p.height + 1)
	end
	p.snap = p.cut > 0
end

local function squeeze(text: string): string
	return (string.gsub(text, "[%s%p]+", ""))
end

local function unsearched(p: Page): ({ number }, { string })
	local heads: { number } = {}
	local texts: { string } = {}
	local row = p.doc.first
	local last = math.min(p.doc.last, p.searched + OVERLAP * p.height)
	while row <= last do
		local line = doc.logical(p.doc, row)
		local text = if p.rows[row].kind == "art" then markdown.DRAWING else line.text
		if text ~= "" then
			heads[#heads + 1] = row
			texts[#texts + 1] = squeeze(text)
		end
		row = line.rows[#line.rows] + 1
	end
	p.searched = p.doc.first
	return heads, texts
end

function page.recognize(p: Page, seen: { string }): Found?
	local wanted: { string } = {}
	local longest = ""
	for _, text in seen do
		local known = squeeze(text)
		if #known >= MIN_KNOWN then
			wanted[#wanted + 1] = known
			longest = if #known > #longest then known else longest
		end
	end
	if longest == "" then
		return nil
	end
	local anchor = table.find(wanted, longest) :: number
	local heads, texts = unsearched(p)
	local best: Found? = nil
	for at, text in texts do
		if string.find(text, longest, 1, true) then
			local score = 1
			local first, last = at, at
			for before = anchor - 1, 1, -1 do
				for near = first, math.max(1, first - NEARBY), -1 do
					if string.find(texts[near], wanted[before], 1, true) then
						score += 1
						first = near
						break
					end
				end
			end
			for after = anchor + 1, #wanted do
				for near = last, math.min(#texts, last + NEARBY) do
					if string.find(texts[near], wanted[after], 1, true) then
						score += 1
						last = near
						break
					end
				end
			end
			if best == nil or score >= best.score then
				best = { first = heads[first], score = score, sure = score >= SURE * #wanted }
			end
		end
	end
	local held = p.found
	if best and (held == nil or best.score > held.score) then
		p.found = best
	end
	return p.found
end

local function source_ends(p: Page, a: Pos, b: Pos): (number, number)
	local first, last = a.row, b.row
	while first < last and p.rows[first].node == nil do
		first += 1
	end
	while last > first and p.rows[last].node == nil do
		last -= 1
	end
	return first, last
end

local function raw_after(p: Page, start: Pos, stop: Pos): number
	local line = doc.line(p.doc, stop.row)
	local after = doc.after(line, doc.snap(line, stop.col))
	local row = p.rows[stop.row]
	local at = 0
	for index, piece in row.pieces do
		local finish = at + #piece.text
		if after <= finish then
			local whole = after == finish and piece.class ~= "" and doc.earlier(start, { row = stop.row, col = at })
			local following = row.pieces[index + 1]
			if whole and following and following.class == "" then
				return row.line + following.raw
			elseif whole and following == nil and p.doc.joins[stop.row] == nil then
				return row.stop
			end
			return row.line + piece.raw + after - at
		end
		at = finish
	end
	return row.stop
end

local function raw_before(p: Page, start: Pos, stop: Pos, spot: number): number
	local row = p.rows[start.row]
	local at = 0
	for index, piece in row.pieces do
		local finish = at + #piece.text
		if at == start.col and piece.class ~= "" then
			local before = row.pieces[index - 1]
			local past = stop.row > start.row or doc.after(doc.line(p.doc, stop.row), stop.col) > finish
			if past and before then
				return row.line + before.raw + #before.text
			end
			return if past and p.doc.joins[start.row - 1] == nil then row.line else spot
		end
		at = finish
	end
	return spot
end

local function fence_edge(p: Page, index: number, step: number): Fence?
	local fence = p.rows[index].fence
	local beside = p.rows[index + step]
	return if beside and beside.fence == fence then nil else fence
end

function page.ranges(p: Page, a: Pos, b: Pos, linewise: boolean): { NoteRange }
	local start, stop = doc.ordered(a, b)
	local first, last = source_ends(p, start, stop)
	local head, tail = p.rows[first], p.rows[last]
	if head == nil or tail == nil or head.node == nil or tail.node == nil then
		return {}
	end
	local spot = page.spot(p, { row = first, col = if first == start.row then start.col else 0 })
	local from = if linewise or spot == nil or (first ~= start.row and p.doc.joins[first - 1] == nil)
		then head.line
		elseif first == start.row then raw_before(p, start, stop, spot.at)
		else spot.at
	local to = if linewise
		then tail.stop
		else raw_after(p, start, if last == stop.row then stop else { row = last, col = #doc.line(p.doc, last) })
	if head.fence ~= tail.fence then
		local opens, closes = fence_edge(p, first, -1), fence_edge(p, last, 1)
		if opens and (linewise or first ~= start.row or start.col == 0) then
			from = opens.from
		end
		if closes and to >= tail.stop then
			to = closes.to
		end
	end
	local ranges: { NoteRange } = {}
	local held: Node? = nil
	for index = first, last do
		local node = p.rows[index].node
		if node ~= nil and node ~= held then
			held = node
			local begin = if node == head.node then from else node.from
			local finish = if node == tail.node then to else node.to
			if finish > begin then
				ranges[#ranges + 1] = { node = node.id, from = begin, to = finish, of = node.of }
			end
		end
	end
	return ranges
end

function page.text(p: Page, a: Pos, b: Pos, linewise: boolean): string
	local parts: { string } = {}
	for _, range in page.ranges(p, a, b, linewise) do
		local part = string.sub(p.texts[range.node], range.from + 1, range.to)
		if string.find(part, "[ \t]\n") then
			part = string.gsub(part, "[ \t]+\n", "\n")
		end
		local _, blanks = string.find(string.reverse(part), "^%s*")
		parts[#parts + 1] = string.sub(part, 1, #part - (blanks or 0))
	end
	return table.concat(parts, "\n\n")
end

function page.spans(p: Page, ranges: { NoteRange }): { doc.Span }
	local by_node: { [string]: { NoteRange } } = {}
	for _, range in ranges do
		if p.texts[range.node] then
			local held = by_node[range.node] or {}
			held[#held + 1] = range
			by_node[range.node] = held
		end
	end
	local out: { doc.Span } = {}
	if next(by_node) == nil then
		return out
	end
	for index = p.doc.first, p.doc.last do
		local row = p.rows[index]
		local node = row.node
		local wanted = if node then by_node[node.id] else nil
		if node == nil or wanted == nil then
			continue
		end
		for _, range in wanted do
			if range.of ~= node.of then
				continue
			end
			local at = 0
			local from: number?, to = nil, 0
			for _, piece in row.pieces do
				local raw = row.line + piece.raw
				local first = math.max(range.from, raw)
				local last = math.min(range.to, raw + #piece.text)
				if last > first then
					from = from or at + first - raw
					to = at + last - raw
				end
				at += #piece.text
			end
			if from then
				out[#out + 1] = { row = index - p.doc.first + 1, from = from, to = to }
			end
		end
	end
	return out
end

function page.painted(p: Page, first: number, last: number): { types.Painted }
	local out: { types.Painted } = {}
	for index = first, last do
		local row = p.rows[index]
		local pieces: { string } = {}
		for _, piece in row.pieces do
			pieces[#pieces + 1] = piece.text
			pieces[#pieces + 1] = piece.class
		end
		out[#out + 1] = { kind = row.kind, pieces = pieces }
	end
	return out
end

return page
