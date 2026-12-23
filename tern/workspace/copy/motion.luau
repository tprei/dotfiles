--!strict
local doc = require("./doc")

type Doc = doc.Doc
type Pos = doc.Pos
export type Match = { row: number, col: number, to_row: number, to_col: number }

local EMPTY = 0
local SPACE = 1
local WORD = 2
local PUNCT = 3

local PUNCT_RANGES: { { number } } = {
	{ 0x2000, 0x2BFF },
	{ 0x3001, 0x303F },
	{ 0xFF01, 0xFF0F },
	{ 0xFF1A, 0xFF20 },
}

local motion = {}

local function blank(d: Doc, row: number): boolean
	return string.find(doc.line(d, row), "%S") == nil
end

local function class_of(d: Doc, pos: Pos, big: boolean): number
	local line = doc.line(d, pos.row)
	if line == "" then
		return EMPTY
	end
	if pos.col >= #line then
		return SPACE
	end
	local code = utf8.codepoint(line, pos.col + 1)
	if code == 0x20 or code == 0x09 or code == 0xA0 or code == 0x3000 then
		return SPACE
	end
	if big then
		return WORD
	end
	if code < 0x80 then
		return if string.match(string.char(code), "[%w_]") then WORD else PUNCT
	end
	for _, range in PUNCT_RANGES do
		if code >= range[1] and code <= range[2] then
			return PUNCT
		end
	end
	return WORD
end

local function forward(d: Doc, pos: Pos): Pos?
	local line = doc.line(d, pos.row)
	if pos.col < #line then
		local col = doc.after(line, pos.col)
		if col < #line or d.joins[pos.row] ~= "" then
			return { row = pos.row, col = col }
		end
	end
	if pos.row >= d.last then
		return nil
	end
	return { row = pos.row + 1, col = 0 }
end

local function backward(d: Doc, pos: Pos): Pos?
	local col = doc.before_col(doc.line(d, pos.row), pos.col)
	if col ~= nil then
		return { row = pos.row, col = col }
	end
	if pos.row <= d.first then
		return nil
	end
	local line = doc.line(d, pos.row - 1)
	if d.joins[pos.row - 1] == "" or line == "" then
		return { row = pos.row - 1, col = doc.last_col(line) }
	end
	return { row = pos.row - 1, col = #line }
end

local function on_char(d: Doc, pos: Pos): Pos
	return { row = pos.row, col = doc.snap(doc.line(d, pos.row), pos.col) }
end

local function word_next(d: Doc, from: Pos, big: boolean): Pos
	local at = from
	local class = class_of(d, at, big)
	if class == EMPTY then
		at = forward(d, at) or at
	elseif class ~= SPACE then
		while class_of(d, at, big) == class do
			local next = forward(d, at)
			if next == nil then
				return on_char(d, at)
			end
			at = next
		end
	end
	while class_of(d, at, big) == SPACE do
		local next = forward(d, at)
		if next == nil then
			break
		end
		at = next
	end
	return on_char(d, at)
end

local function word_end(d: Doc, from: Pos, big: boolean): Pos
	local at = forward(d, from)
	while at ~= nil do
		local class = class_of(d, at, big)
		if class ~= SPACE and class ~= EMPTY then
			local next = forward(d, at)
			while next ~= nil and class_of(d, next, big) == class do
				at = next
				next = forward(d, at)
			end
			return at
		end
		at = forward(d, at)
	end
	return from
end

local function word_back(d: Doc, from: Pos, big: boolean): Pos
	local at = backward(d, from)
	while at ~= nil and class_of(d, at, big) == SPACE do
		at = backward(d, at)
	end
	if at == nil then
		return from
	end
	local class = class_of(d, at, big)
	if class ~= EMPTY then
		local prior = backward(d, at)
		while prior ~= nil and class_of(d, prior, big) == class do
			at = prior
			prior = backward(d, at)
		end
	end
	return at
end

local function boundary(d: Doc, row: number): boolean
	return blank(d, row) or d.breaks[row] == true
end

local function paragraph(d: Doc, from: Pos, step: number): Pos
	local row = from.row
	local limit = if step > 0 then d.last else d.first
	while row ~= limit and blank(d, row) do
		row += step
	end
	while row ~= limit do
		row += step
		if boundary(d, row) then
			return { row = row, col = 0 }
		end
	end
	return { row = row, col = if step > 0 then doc.last_col(doc.line(d, row)) else 0 }
end

local function starts_sentence(d: Doc, pos: Pos): boolean
	local line = doc.line(d, pos.row)
	if line == "" then
		return true
	end
	if class_of(d, pos, true) == SPACE then
		return false
	end
	local first = (string.find(line, "%S") or 1) - 1
	if pos.col == first and (pos.row == d.first or boundary(d, pos.row) or blank(d, pos.row - 1)) then
		return true
	end
	local prior = backward(d, pos)
	local spaced = false
	while prior ~= nil and class_of(d, prior, true) == SPACE do
		spaced = true
		prior = backward(d, prior)
	end
	while spaced and prior ~= nil do
		local text = doc.line(d, prior.row)
		local char = string.sub(text, prior.col + 1, prior.col + 1)
		if char == "." or char == "!" or char == "?" then
			return true
		end
		if char ~= ")" and char ~= "]" and char ~= '"' and char ~= "'" then
			break
		end
		prior = backward(d, prior)
	end
	return false
end

local function sentence(d: Doc, from: Pos, step: (Doc, Pos) -> Pos?): Pos
	local at = from
	while true do
		local next = step(d, at)
		if next == nil then
			return on_char(d, at)
		end
		at = next
		if starts_sentence(d, at) then
			return at
		end
	end
end

local function horizontal(d: Doc, from: Pos, step: number): Pos
	local line = doc.line(d, from.row)
	if step < 0 then
		local col = doc.before_col(line, from.col)
		if col ~= nil then
			return { row = from.row, col = col }
		end
		if from.row > d.first and d.joins[from.row - 1] ~= nil then
			return { row = from.row - 1, col = doc.last_col(doc.line(d, from.row - 1)) }
		end
		return from
	end
	local col = doc.after(line, from.col)
	if col < #line then
		return { row = from.row, col = col }
	end
	if d.joins[from.row] ~= nil and from.row < d.last then
		return { row = from.row + 1, col = 0 }
	end
	return from
end

local function vertical(d: Doc, row: number, want: number): Pos
	local clamped = math.clamp(row, d.first, d.last)
	local line = doc.line(d, clamped)
	local col = if want == math.huge then doc.last_col(line) else doc.col_at(line, want)
	return { row = clamped, col = col }
end

local function first_nonblank(d: Doc, row: number): number
	local found = string.find(doc.line(d, row), "%S")
	return if found then found - 1 else 0
end

function motion.last_row(d: Doc): number
	local row = d.last
	while row > d.first and blank(d, row) do
		row -= 1
	end
	return row
end

local WORDS: { [string]: (Doc, Pos, boolean) -> Pos } = { w = word_next, b = word_back, e = word_end }

function motion.move(d: Doc, at: Pos, want: number, key: string, count: number?): (Pos, number)
	local times = count or 1
	local function placed(pos: Pos): (Pos, number)
		return pos, doc.cells(doc.line(d, pos.row), pos.col)
	end
	if key == "j" then
		return vertical(d, at.row + times, want), want
	elseif key == "k" then
		return vertical(d, at.row - times, want), want
	elseif key == "0" then
		return placed({ row = at.row, col = 0 })
	elseif key == "^" then
		return placed({ row = at.row, col = first_nonblank(d, at.row) })
	elseif key == "$" then
		return vertical(d, at.row + times - 1, math.huge), math.huge
	elseif key == "g" or key == "G" then
		local row = if count
			then math.clamp(d.first + count - 1, d.first, d.last)
			elseif key == "g" then d.first
			else motion.last_row(d)
		return placed({ row = row, col = first_nonblank(d, row) })
	end
	local pos = at
	local word = WORDS[string.lower(key)]
	for _ = 1, times do
		local previous = pos
		if word then
			pos = word(d, pos, key ~= string.lower(key))
		elseif key == "h" then
			pos = horizontal(d, pos, -1)
		elseif key == "l" then
			pos = horizontal(d, pos, 1)
		elseif key == "{" then
			pos = paragraph(d, pos, -1)
		elseif key == "}" then
			pos = paragraph(d, pos, 1)
		elseif key == "(" then
			pos = sentence(d, pos, backward)
		elseif key == ")" then
			pos = sentence(d, pos, forward)
		end
		if pos.row == previous.row and pos.col == previous.col then
			break
		end
	end
	return placed(pos)
end

local function position(line: doc.Line, offset: number): (number, number)
	local at = #line.rows
	while at > 1 and line.offsets[at] > offset do
		at -= 1
	end
	return line.rows[at], offset - line.offsets[at]
end

function motion.matches(d: Doc, query: string, from_row: number?, to_row: number?): { Match }
	local out: { Match } = {}
	if query == "" then
		return out
	end
	local exact = query ~= string.lower(query)
	local last = math.min(to_row or d.last, d.last)
	local row = doc.line_start(d, math.max(from_row or d.first, d.first))
	while row <= last do
		local line = doc.logical(d, row)
		local text = if exact then line.text else string.lower(line.text)
		local from, to = string.find(text, query, 1, true)
		while from ~= nil and to ~= nil do
			local start_row, start_col = position(line, from - 1)
			local end_row, end_col = position(line, to - 1)
			out[#out + 1] = {
				row = start_row,
				col = start_col,
				to_row = end_row,
				to_col = doc.snap(doc.line(d, end_row), end_col),
			}
			from, to = string.find(text, query, from + 1, true)
		end
		row = line.rows[#line.rows] + 1
	end
	return out
end

function motion.seek(matches: { Match }, from: Pos, back: boolean): number?
	local total = #matches
	if total == 0 then
		return nil
	end
	if back then
		for at = total, 1, -1 do
			if doc.earlier(matches[at], from) then
				return at
			end
		end
		return total
	end
	for at, match in matches do
		if doc.earlier(from, match) then
			return at
		end
	end
	return 1
end

return motion
