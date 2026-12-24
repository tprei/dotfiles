--!strict

export type Piece = { raw: number, text: string, class: string }
type Span = { from: number, to: number }
type Cut = { from: number, to: number, on: string?, off: string? }
type Opener = { mark: string, at: number, left: number }

local LEADS = { "^%s+", "^[-+*]%s+", "^>%s*", "^%d+[.)]%s+", "^%[[ xX]%]%s+" }
local STYLES = { "b", "i", "s", "c", "a" }
local WORD = "[%w\128-\255]"

local markdown = { DRAWING = "Drawing" }

function markdown.drawing(line: string): boolean
	local kind = string.match(line, "^%s*```+%s*(%a+)%s*$") or string.match(line, "^%s*~~~+%s*(%a+)%s*$")
	return kind == "svg" or kind == "mermaid"
end

function markdown.fence(line: string): boolean
	return string.find(line, "^%s*```") ~= nil or string.find(line, "^%s*~~~") ~= nil
end

function markdown.rule(line: string): boolean
	return string.find(line, "^[%s|:=%-]+$") ~= nil
end

local function lead(line: string): number
	local at = 1
	local found = true
	while found do
		found = false
		for _, pattern in LEADS do
			local from, to = string.find(string.sub(line, at), pattern)
			if from ~= nil and to ~= nil then
				at += to
				found = true
			end
		end
	end
	return at - 1
end

local function style_of(mark: string, size: number): string
	if mark == "~" then
		return "s"
	end
	return if size > 1 then "b" else "i"
end

local function close_marks(out: { Cut }, open: { Opener }, mark: string, first: number, size: number): number
	local used = 0
	while used < size do
		local at = #open
		while at > 0 and open[at].mark ~= mark do
			at -= 1
		end
		local held = open[at]
		if held == nil then
			break
		end
		local pair = math.min(held.left, size - used)
		local style = style_of(mark, pair)
		out[#out + 1] = { from = held.at + held.left - pair - 1, to = held.at + held.left - 1, on = style }
		out[#out + 1] = { from = first + used - 1, to = first + used + pair - 1, off = style }
		held.left -= pair
		used += pair
		for above = #open, if held.left > 0 then at + 1 else at, -1 do
			table.remove(open, above)
		end
	end
	return used
end

local function emphasis(out: { Cut }, line: string, from: number, codes: { Span })
	local open: { Opener } = {}
	local code = 1
	local at = from
	while true do
		local first = string.find(line, "[*_~\\]", at)
		if first == nil then
			return
		end
		while codes[code] ~= nil and codes[code].to < first do
			code += 1
		end
		local mark = string.sub(line, first, first)
		if codes[code] ~= nil and first > codes[code].from then
			at = codes[code].to + 1
		elseif mark == "\\" then
			if string.find(line, "^%p", first + 1) then
				out[#out + 1] = { from = first - 1, to = first }
				at = first + 2
			else
				at = first + 1
			end
		else
			local last = first
			while string.sub(line, last + 1, last + 1) == mark do
				last += 1
			end
			local before = string.sub(line, first - 1, first - 1)
			local after = string.sub(line, last + 1, last + 1)
			local word_before = string.find(before, WORD) ~= nil
			local word_after = string.find(after, WORD) ~= nil
			local opens = after ~= "" and string.find(after, "%s") == nil and (word_after or not word_before)
			local closes = first > 1 and string.find(before, "%s") == nil and (word_before or not word_after)
			if mark == "_" then
				opens = opens and not word_before
				closes = closes and not word_after
			end
			local size = last - first + 1
			local used = if closes then close_marks(out, open, mark, first, size) else 0
			if opens and used < size then
				open[#open + 1] = { mark = mark, at = first + used, left = size - used }
			end
			at = last + 1
		end
	end
end

local function links(out: { Cut }, line: string, from: number, to: number)
	local at = from
	while at <= to do
		local open = string.find(line, "!?%[[^%]]*%]%b()", at)
		if open == nil then
			return
		end
		local bracket = string.find(line, "[", open, true)
		local close, last = string.find(line, "%]%b()", open)
		if bracket == nil or close == nil or last == nil or last > to then
			return
		end
		out[#out + 1] = { from = open - 1, to = bracket, on = "a" }
		out[#out + 1] = { from = close - 1, to = last, off = "a" }
		at = last + 1
	end
end

local function cuts_of(line: string, start: number): { Cut }
	local out: { Cut } = {}
	local codes: { Span } = {}
	local at = start + 1
	while at <= #line do
		local open, open_end = string.find(line, "`+", at)
		local close: number?, close_end: number? = nil, nil
		if open and open_end then
			close, close_end = string.find(line, string.sub(line, open, open_end), open_end + 1, true)
		end
		if open == nil or open_end == nil or close == nil or close_end == nil then
			links(out, line, at, #line)
			break
		end
		links(out, line, at, open - 1)
		out[#out + 1] = { from = open - 1, to = open_end, on = "c" }
		out[#out + 1] = { from = close - 1, to = close_end, off = "c" }
		codes[#codes + 1] = { from = open - 1, to = close_end }
		at = close_end + 1
	end
	emphasis(out, line, start + 1, codes)
	table.sort(out, function(a: Cut, b: Cut): boolean
		return a.from < b.from
	end)
	return out
end

local function class_of(on: { [string]: boolean }): string
	local names: { string } = {}
	for _, style in STYLES do
		if on[style] then
			names[#names + 1] = style
		end
	end
	return table.concat(names, " ")
end

function markdown.pieces(line: string): ({ Piece }, boolean)
	local out: { Piece } = {}
	local start = lead(line)
	if start > 0 then
		out[1] = { raw = 0, text = string.sub(line, 1, start), class = "q" }
	end
	local _, marks = string.find(line, "^#+%s+", start + 1)
	local at = marks or start
	local on: { [string]: boolean } = {}
	local function put(to: number)
		if to > at then
			out[#out + 1] = { raw = at, text = string.sub(line, at + 1, to), class = class_of(on) }
			at = to
		end
	end
	for _, cut in cuts_of(line, at) do
		put(cut.from)
		at = math.max(at, cut.to)
		if cut.on then
			on[cut.on] = true
		elseif cut.off then
			on[cut.off] = nil
		end
	end
	put(#line)
	return out, marks ~= nil
end

return markdown
