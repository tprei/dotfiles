--!strict

export type Kind = "url" | "path" | "quote" | "word" | "line"
export type Token = { kind: Kind, text: string, from: number, to: number }
export type Want = { [Kind]: boolean }

local MIN_CHARS = 5
local QUOTE_MIN_CHARS = 3
local SLASH = 47
local TILDE = 126
local LOWER_S = 115
local DOUBLE_QUOTE = 34
local SINGLE_QUOTE = 39
local HASH_MIN = 7
local HASH_MAX = 40
local EMOJI_SELECTOR = 0xFE0F

local function set(members: string): { [number]: boolean }
	local out: { [number]: boolean } = {}
	for at = 1, #members do
		out[string.byte(members, at)] = true
	end
	return out
end

local WORD_BREAK = set("][(){}=$ \t\n\r")
local WORD_LEFT = set(",:;()[]{}<>'\"|")
local WORD_RIGHT = set(",:;()[]{}<>'\"|.")
local PATH_BEFORE = set(" \t\n\"([<':")
local PATH_STOP = set(" \t\n\r|:\"'$%&)>]")
local TAIL = set('",):')
local URL_BODY = set("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789?=%/_.:,;~@!#$&()*+-")
local SCHEME_START = set("hgsf")
local SCHEMES = { "https://", "http://", "git@", "git://", "ssh://", "file:///" }
local WIDE: { { number } } = {
	{ 0x1100, 0x115F },
	{ 0x2E80, 0x303E },
	{ 0x3041, 0x33FF },
	{ 0x3400, 0x4DBF },
	{ 0x4E00, 0x9FFF },
	{ 0xA000, 0xA4CF },
	{ 0xAC00, 0xD7A3 },
	{ 0xF900, 0xFAFF },
	{ 0xFE30, 0xFE4F },
	{ 0xFF00, 0xFF60 },
	{ 0xFFE0, 0xFFE6 },
	{ 0x1F300, 0x1FAFF },
	{ 0x20000, 0x3FFFD },
}

local scan = {}

local function member(members: { [number]: boolean }, byte: number?): boolean
	return byte ~= nil and members[byte] == true
end

local function push(tokens: { Token }, kind: Kind, line: string, from: number, to: number, min: number)
	if to < from then
		return
	end
	local text = string.sub(line, from, to)
	if (utf8.len(text) or 0) >= min then
		tokens[#tokens + 1] = { kind = kind, text = text, from = from, to = to }
	end
end

local function scheme_length(lower: string, at: number, ftp: number): number?
	for _, scheme in SCHEMES do
		if string.sub(lower, at, at + #scheme - 1) == scheme then
			return #scheme
		end
	end
	if string.sub(lower, ftp, ftp + 5) == "ftp://" then
		return ftp + 6 - at
	end
	return nil
end

local function urls(line: string, tokens: { Token })
	local lower = string.lower(line)
	local size = #line
	local at = 1
	local run_stop = 1
	while at <= size do
		local length: number? = nil
		if member(SCHEME_START, string.byte(lower, at)) then
			if run_stop <= at then
				run_stop = at
				while string.byte(lower, run_stop) == LOWER_S do
					run_stop += 1
				end
			end
			length = scheme_length(lower, at, run_stop)
		end
		if length == nil then
			at += 1
		else
			local last = at + length - 1
			while last < size and member(URL_BODY, string.byte(line, last + 1)) do
				last += 1
			end
			local to = last
			while to >= at and member(TAIL, string.byte(line, to)) do
				to -= 1
			end
			push(tokens, "url", line, at, to, MIN_CHARS)
			at = last + 1
		end
	end
end

local function path_head(byte: number?): boolean
	if byte == nil then
		return false
	end
	if (byte >= 48 and byte <= 57) or (byte >= 65 and byte <= 90) or (byte >= 97 and byte <= 122) then
		return true
	end
	return byte == 45 or byte == TILDE or byte == 95 or byte == 43 or byte == 44 or byte == 46
end

local function path_last(line: string, head: number): number?
	local slash = head
	while path_head(string.byte(line, slash)) do
		slash += 1
	end
	if slash == head or string.byte(line, slash) ~= SLASH then
		return nil
	end
	local size = #line
	local last = slash
	while last < size and not member(PATH_STOP, string.byte(line, last + 1)) do
		last += 1
	end
	return last
end

local function paths(line: string, tokens: { Token })
	local size = #line
	local before = 0
	while before <= size do
		local last: number? = nil
		if before == 0 or member(PATH_BEFORE, string.byte(line, before)) then
			local first = before + 1
			local lead = string.byte(line, first)
			if lead == TILDE or lead == SLASH then
				last = path_last(line, first + 1)
			end
			if last == nil then
				last = path_last(line, first)
			end
			if last ~= nil then
				local to = last
				while to >= first and member(TAIL, string.byte(line, to)) do
					to -= 1
				end
				local text = string.sub(line, first, to)
				if string.find(text, "[kmgKMG]/[sS]$") == nil and string.find(text, "^%d+/%d+$") == nil then
					push(tokens, "path", line, first, to, MIN_CHARS)
				end
			end
		end
		before = if last ~= nil then last + 1 else before + 1
	end
end

local function quotes(line: string, mark: number, tokens: { Token })
	local glyph = string.char(mark)
	local at = 1
	while true do
		local open = string.find(line, glyph, at, true)
		if open == nil then
			return
		end
		local close = string.find(line, glyph, open + 1, true)
		if close == nil then
			return
		end
		if close == open + 1 then
			at = close
		else
			push(tokens, "quote", line, open + 1, close - 1, QUOTE_MIN_CHARS)
			at = close + 1
		end
	end
end

local function breaks_word(code: number): boolean
	if code < 128 then
		return WORD_BREAK[code] == true
	end
	return (code >= 0x2500 and code <= 0x27BF) or (code >= 0xE000 and code <= 0xF8FF) or code == 0x22C5 or code == 0x21B4
end

local function words(line: string, tokens: { Token })
	local start: number? = nil
	local function flush(stop: number)
		local from = start
		if from == nil then
			return
		end
		start = nil
		local to = stop
		while from <= to and member(WORD_LEFT, string.byte(line, from)) do
			from += 1
		end
		while to >= from and member(WORD_RIGHT, string.byte(line, to)) do
			to -= 1
		end
		push(tokens, "word", line, from, to, MIN_CHARS)
	end
	for position, code in utf8.codes(line) do
		if breaks_word(code) then
			flush(position - 1)
		elseif start == nil then
			start = position
		end
	end
	flush(#line)
end

local function whole(line: string, tokens: { Token })
	local from, to = string.find(line, "%S.*%S")
	if from ~= nil and to ~= nil then
		push(tokens, "line", line, from, to, MIN_CHARS)
	end
end

function scan.tokens(line: string, want: Want): { Token }
	local tokens: { Token } = {}
	if utf8.len(line) == nil then
		return tokens
	end
	if want.url then
		urls(line, tokens)
	end
	if want.path then
		paths(line, tokens)
	end
	if want.quote then
		quotes(line, DOUBLE_QUOTE, tokens)
		quotes(line, SINGLE_QUOTE, tokens)
	end
	if want.word then
		words(line, tokens)
	end
	if want.line then
		whole(line, tokens)
	end
	return tokens
end

function scan.is_hash(text: string): boolean
	local size = #text
	return size >= HASH_MIN and size <= HASH_MAX and string.find(text, "^%x+$") ~= nil and string.find(text, "%d") ~= nil
end

local function width(code: number): number
	if code < 0x300 then
		return 1
	end
	if (code <= 0x36F) or (code >= 0x200B and code <= 0x200F) or (code >= 0xFE00 and code <= 0xFE0F) then
		return 0
	end
	for _, range in WIDE do
		if code >= range[1] and code <= range[2] then
			return 2
		end
	end
	return 1
end

function scan.cells(line: string, bytes: number): number
	local total = 0
	local previous = 0
	for position, code in utf8.codes(line) do
		if position > bytes then
			break
		end
		if code == EMOJI_SELECTOR then
			if previous == 1 then
				total += 1
			end
			previous = 2
		else
			previous = width(code)
			total += previous
		end
	end
	return total
end

return scan
