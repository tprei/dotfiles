--!strict
local width = require("../terminal/width")

export type Pos = { row: number, col: number }
export type Line = { text: string, rows: { number }, offsets: { number } }
export type Held = { text: string, lower: string, stop: number, line: Line? }
export type Hits = {
	query: string,
	version: number,
	joins: { [number]: string },
	first: number,
	last: number,
	rows: { number },
	sums: { number },
}
export type Doc = {
	first: number,
	last: number,
	rows: { [number]: string },
	joins: { [number]: string },
	version: number,
	held: { [number]: Held }?,
	hits: Hits?,
}

local doc = {}

function doc.new(rows: { string }): Doc
	local held: { [number]: string } = {}
	for at, row in rows do
		held[at] = row
	end
	return { first = 1, last = #rows, rows = held, joins = {}, version = 0, held = nil, hits = nil }
end

function doc.line(d: Doc, row: number): string
	return d.rows[row] or ""
end

function doc.list(d: Doc): { string }
	local out: { string } = {}
	for row = d.first, d.last do
		out[#out + 1] = d.rows[row]
	end
	return out
end

local function codepoint(line: string, col: number): number
	return utf8.codepoint(line, col + 1)
end

local function skips(line: string, col: number): boolean
	return col < #line and string.byte(line, col + 1) >= 0x80 and width.of(codepoint(line, col)) == 0
end

local function char_after(line: string, col: number): number
	local byte = string.byte(line, col + 1)
	local size = if byte < 0x80 then 1 elseif byte < 0xE0 then 2 elseif byte < 0xF0 then 3 else 4
	return math.min(#line, col + size)
end

function doc.after(line: string, col: number): number
	if col >= #line then
		return #line
	end
	local at = char_after(line, col)
	while skips(line, at) do
		at = char_after(line, at)
	end
	return at
end

function doc.before_col(line: string, col: number): number?
	if col <= 0 then
		return nil
	end
	local at = col - 1
	while at > 0 do
		local byte = string.byte(line, at + 1)
		if (byte < 0x80 or byte >= 0xC0) and not skips(line, at) then
			break
		end
		at -= 1
	end
	return at
end

function doc.last_col(line: string): number
	return doc.before_col(line, #line) or 0
end

function doc.snap(line: string, col: number): number
	if col >= #line then
		return doc.last_col(line)
	end
	return doc.before_col(line, col + 1) or 0
end

function doc.cells(line: string, col: number): number
	return width.cells(line, col)
end

function doc.col_at(line: string, cells: number): number
	local col = 0
	local used = 0
	while true do
		local after = doc.after(line, col)
		if after >= #line then
			return col
		end
		used += width.cells(string.sub(line, col + 1, after), after - col)
		if used > cells then
			return col
		end
		col = after
	end
end

function doc.clamp(d: Doc, pos: Pos): Pos
	local row = math.clamp(pos.row, d.first, math.max(d.first, d.last))
	return { row = row, col = doc.snap(doc.line(d, row), pos.col) }
end

function doc.earlier(a: Pos, b: Pos): boolean
	return a.row < b.row or (a.row == b.row and a.col < b.col)
end

function doc.ordered(a: Pos, b: Pos): (Pos, Pos)
	if doc.earlier(b, a) then
		return b, a
	end
	return a, b
end

function doc.line_start(d: Doc, row: number): number
	while row > d.first and d.joins[row - 1] ~= nil do
		row -= 1
	end
	return row
end

function doc.logical(d: Doc, row: number): Line
	local parts: { string } = {}
	local rows: { number } = {}
	local offsets: { number } = {}
	local size = 0
	local at = doc.line_start(d, row)
	while true do
		local text = doc.line(d, at)
		rows[#rows + 1] = at
		offsets[#offsets + 1] = size
		parts[#parts + 1] = text
		size += #text
		local gap = d.joins[at]
		if gap == nil or at >= d.last then
			break
		end
		parts[#parts + 1] = gap
		size += #gap
		at += 1
	end
	return { text = table.concat(parts), rows = rows, offsets = offsets }
end

function doc.hold(d: Doc, held: { [number]: Held }, from: number, to: number)
	local row = from
	while row <= to do
		local line = if d.joins[row] ~= nil then doc.logical(d, row) else nil
		local text = if line then line.text else doc.line(d, row)
		local stop = if line then line.rows[#line.rows] else row
		held[row] = { text = text, lower = string.lower(text), stop = stop, line = line }
		row = stop + 1
	end
end

export type Span = { row: number, from: number, to: number }

function doc.cover(d: Doc, a: Pos, b: Pos, whole: boolean, low: number, high: number): { Span }
	local first, last = doc.ordered(a, b)
	local top = if whole then doc.line_start(d, first.row) else first.row
	local bottom = if whole then doc.line_end(d, last.row) else last.row
	local out: { Span } = {}
	for row = math.max(top, low, d.first), math.min(bottom, high, d.last) do
		local line = doc.line(d, row)
		local from = if row == first.row and not whole then first.col else 0
		local to = if row == last.row and not whole then doc.after(line, last.col) else #line
		out[#out + 1] = { row = row, from = from, to = math.max(from + 1, to) }
	end
	return out
end

function doc.rtrim(text: string): string
	local _, blanks = string.find(string.reverse(text), "^[ \t]*")
	return if blanks == 0 then text else string.sub(text, 1, #text - (blanks or 0))
end

function doc.line_end(d: Doc, row: number): number
	while row < d.last and d.joins[row] ~= nil do
		row += 1
	end
	return row
end

function doc.selected(d: Doc, a: Pos, b: Pos, linewise: boolean): string
	local first, last = doc.ordered(a, b)
	local top = if linewise then doc.line_start(d, first.row) else first.row
	local bottom = if linewise then doc.line_end(d, last.row) else last.row
	local out: { string } = {}
	local line = ""
	for row = top, bottom do
		local text = doc.line(d, row)
		local from = if row == first.row and not linewise then first.col else 0
		local to = if row == last.row and not linewise then doc.after(text, last.col) else #text
		local part = if from == 0 and to == #text then text else string.sub(text, from + 1, to)
		line = if line == "" then part else line .. part
		local gap = d.joins[row]
		if gap ~= nil and row ~= bottom then
			line ..= gap
		else
			out[#out + 1] = doc.rtrim(line)
			line = ""
		end
	end
	return table.concat(out, "\n")
end

return doc
