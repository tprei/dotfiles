--!strict
local doc = require("./doc")

export type Span = { from: number, to: number }
export type Drawing = { from: number, lines: number }

local LEADS = { "^%s+", "^[-+*]%s+", "^>%s*", "^#+%s+", "^%d+[.)]%s+", "^%[[ xX]%]%s+", "^|%s*" }
local MARKS = { "%*+", "~~", "__" }
local LINE_PX = 16.5
local FRAME_PX = 41
local MAX_WIDTH_PX = 1000

local markdown = {}

function markdown.fence(line: string): boolean
	return string.find(line, "^%s*```") ~= nil or string.find(line, "^%s*~~~") ~= nil
end

function markdown.rule(line: string): boolean
	return string.find(line, "^[%s|:=%-]+$") ~= nil
end

function markdown.drawings(text: string): { Drawing }
	local out: { Drawing } = {}
	local from = string.find(text, "```svg", 1, true)
	while from ~= nil do
		local stop = string.find(text, "\n```", from, true) or #text
		local box = string.match(string.sub(text, from, stop), "viewBox=[\"']([^\"']+)")
		local width, height = string.match(box or "", "^%s*%S+[%s,]+%S+[%s,]+([%d.]+)[%s,]+([%d.]+)")
		local wide, tall = tonumber(width), tonumber(height)
		if wide and tall and wide > 0 then
			local shown = tall * math.min(1, MAX_WIDTH_PX / wide)
			out[#out + 1] = { from = from - 1, lines = (shown + FRAME_PX) / LINE_PX }
		end
		from = string.find(text, "```svg", stop, true)
	end
	return out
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

local function sweep(out: { Span }, line: string, from: number, to: number, pattern: string)
	local at = from
	while at <= to do
		local first, last = string.find(line, pattern, at)
		if first == nil or last == nil or last > to then
			return
		end
		out[#out + 1] = { from = first - 1, to = last }
		at = last + 1
	end
end

local function prose(out: { Span }, line: string, from: number, to: number, cells: boolean)
	for _, pattern in MARKS do
		sweep(out, line, from, to, pattern)
	end
	if cells then
		sweep(out, line, from, to, "%s*|%s*")
	end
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
		out[#out + 1] = { from = open - 1, to = bracket }
		out[#out + 1] = { from = close - 1, to = last }
		at = last + 1
	end
end

function markdown.veiled(line: string): { Span }
	local out: { Span } = {}
	local start = lead(line)
	if start > 0 then
		out[1] = { from = 0, to = start }
	end
	local cells = string.find(line, "^%s*|") ~= nil
	local at = start + 1
	while at <= #line do
		local open, open_end = string.find(line, "`+", at)
		local close: number?, close_end: number? = nil, nil
		if open and open_end then
			close, close_end = string.find(line, string.sub(line, open, open_end), open_end + 1, true)
		end
		if open == nil or open_end == nil or close == nil or close_end == nil then
			prose(out, line, at, #line, cells)
			break
		end
		prose(out, line, at, open - 1, cells)
		out[#out + 1] = { from = open - 1, to = open_end }
		out[#out + 1] = { from = close - 1, to = close_end }
		at = close_end + 1
	end
	local trail = string.find(line, "%s+$")
	if trail then
		out[#out + 1] = { from = trail - 1, to = #line }
	end
	return out
end

function markdown.drawn(line: string, spans: { Span }): doc.Drawn
	if #spans == 0 then
		return { text = line, folded = string.lower(line), cuts = { { at = 0, col = 0 } } }
	end
	table.sort(spans, function(a: Span, b: Span): boolean
		return a.from < b.from
	end)
	local parts: { string } = {}
	local cuts: { { at: number, col: number } } = {}
	local size = 0
	local col = 0
	local function keep(to: number)
		if to > col then
			parts[#parts + 1] = string.sub(line, col + 1, to)
			cuts[#cuts + 1] = { at = size, col = col }
			size += to - col
		end
	end
	for _, span in spans do
		keep(span.from)
		col = math.max(col, span.to)
	end
	keep(#line)
	if #cuts == 0 then
		cuts[1] = { at = 0, col = 0 }
	end
	local text = table.concat(parts)
	return { text = text, folded = string.lower(text), cuts = cuts }
end

function markdown.over(spans: { Span }, col: number): Span?
	for _, span in spans do
		if col >= span.from and col < span.to then
			return span
		end
	end
	return nil
end

function markdown.land(spans: { Span }, line: string, col: number): number?
	local at = col
	local span = markdown.over(spans, at)
	while span ~= nil do
		at = span.to
		span = markdown.over(spans, at)
	end
	if at < #line then
		return at
	end
	at = col
	span = markdown.over(spans, at)
	while span ~= nil do
		at = span.from - 1
		span = markdown.over(spans, at)
	end
	return if at >= 0 and at < #line then at else nil
end

return markdown
