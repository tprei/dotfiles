--!strict
local scan = require("./scan")
local chat = require("./chat")

export type Item = { label: string, text: string }
export type Cell = { label: string, row: number, col: number }
export type Plan = {
	mode: "grid" | "chat",
	items: { Item },
	pool: { string },
	cells: { Cell },
	marks: { chat.Mark },
	rows: number,
}

type Glyph = { col: number, glyph: string }
type Cells = { [number]: { Glyph } }

local LETTERS = "asfhlqwertyiopzxcvbnm"
local MAX_HINTS = 300
local SPARE_LABELS = 20
local STAMP_LINES = 80
local MAX_LINES = 2000
local VIEW_NODES = 400
local VIEW_DEPTH = 16
local MAX_CHARS = 64000
local GRID_WANT: scan.Want = { url = true, path = true, quote = true, word = true }
local SCOPE = ".tn-pane.on"
local FILL = "\\200B "
local BLOCK = "\\2588 "
local NEWLINE = "\\a "
local LAYER = "{position:absolute;left:0;top:0;white-space:pre;pointer-events:none;letter-spacing:1ch;font-weight:700}"

local hints = {}

local function assign(count: number): { string }
	local size = #LETTERS
	local leads = if count > size then math.ceil((count - size) / (size - 1)) else 0
	local singles = size - leads
	local labels: { string } = {}
	for at = 1, math.min(count, singles) do
		labels[at] = string.sub(LETTERS, at, at)
	end
	for lead = singles + 1, size do
		for tail = 1, size do
			if #labels < count then
				labels[#labels + 1] = string.sub(LETTERS, lead, lead) .. string.sub(LETTERS, tail, tail)
			end
		end
	end
	return labels
end

local function label(order: { string }, previous: Plan?): ({ Item }, { [string]: string }, { string })
	local label_of: { [string]: string } = {}
	local shown: { [string]: boolean } = {}
	local kept = previous ~= nil and #previous.pool > 0
	local pool = if previous ~= nil and kept then previous.pool else assign(math.min(MAX_HINTS, #order + SPARE_LABELS))
	local carried = 0
	if previous ~= nil and kept then
		local wanted: { [string]: boolean } = {}
		for _, text in order do
			wanted[text] = true
		end
		for _, item in previous.items do
			shown[item.label] = true
			if wanted[item.text] then
				label_of[item.text] = item.label
				carried += 1
			end
		end
	end
	local unused: { string } = {}
	for _, candidate in pool do
		if not shown[candidate] then
			unused[#unused + 1] = candidate
		end
	end
	if #order - carried > #unused then
		return label(order, nil)
	end
	local free = 0
	local items: { Item } = {}
	for _, text in order do
		local chosen = label_of[text]
		if chosen == nil then
			free += 1
			chosen = unused[free]
			label_of[text] = chosen
		end
		items[#items + 1] = { label = chosen, text = text }
	end
	return items, label_of, pool
end

local function terminal_text(node: ViewNode): string?
	if node.role == "MultilineTextInput" and type(node.value) == "string" and node.states ~= nil then
		if table.find(node.states, "readonly") ~= nil then
			return node.value
		end
	end
	if node.children then
		for _, child in node.children do
			local value = terminal_text(child)
			if value ~= nil then
				return value
			end
		end
	end
	return nil
end

local function screen(cx: WindowCx, pane: number): { string }
	local rows: { string } = {}
	local view = cx.session:view(pane, { nodes = VIEW_NODES, depth = VIEW_DEPTH, max_chars = MAX_CHARS })
	if type(view) ~= "table" then
		return rows
	end
	local value = terminal_text(view)
	if value == nil then
		return rows
	end
	for row in string.gmatch(value .. "\n", "(.-)\n") do
		rows[#rows + 1] = row
	end
	return rows
end

local function row_tokens(line: string): { scan.Token }
	local kept: { scan.Token } = {}
	for _, token in scan.tokens(line, GRID_WANT) do
		if token.kind ~= "word" or scan.is_hash(token.text) then
			local clash = false
			for _, other in kept do
				if token.from <= other.to and other.from <= token.to then
					clash = true
					break
				end
			end
			if not clash then
				kept[#kept + 1] = token
			end
		end
	end
	table.sort(kept, function(a: scan.Token, b: scan.Token): boolean
		return a.from < b.from
	end)
	return kept
end

local function unwrapped(cx: WindowCx, pane: number): { string }
	local read = cx.session:read(pane, { lines = MAX_LINES, max_chars = MAX_CHARS })
	if type(read) == "table" and (read.kind == "terminal" or read.kind == "agent") then
		return read.lines
	end
	return {}
end

local function locate(lines: { string }, needle: string): (string?, number)
	for at = #lines, 1, -1 do
		local found = string.find(lines[at], needle, 1, true)
		if found ~= nil then
			return lines[at], found
		end
	end
	return nil, 0
end

local function cover(skip: { [number]: number }, rows: { string }, row: number, covered: number, last: number)
	local below = row
	local offset = covered
	while below <= #rows and last >= offset do
		skip[below] = math.min(#rows[below], last - offset + 1)
		offset += #rows[below]
		below += 1
	end
end

local function wraps(
	cx: WindowCx,
	pane: number,
	rows: { string },
	tokens: { { scan.Token } }
): ({ [number]: string }, { [number]: number })
	local whole: { [number]: string } = {}
	local skip: { [number]: number } = {}
	local width = 0
	for _, row in rows do
		width = math.max(width, scan.cells(row, #row))
	end
	local lines: { string }? = nil
	local function source(): { string }
		local loaded = lines or unwrapped(cx, pane)
		lines = loaded
		return loaded
	end
	local function full(row: number): boolean
		return scan.cells(rows[row], #rows[row]) == width
	end
	local first = if tokens[1] ~= nil then tokens[1][1] else nil
	if first ~= nil and first.from == 1 then
		local top = rows[1]
		local origin: string? = nil
		local found = 0
		if full(1) and rows[2] ~= nil then
			origin, found = locate(source(), top .. rows[2])
		end
		local tail = false
		if origin == nil then
			origin, found = locate(source(), top)
			tail = origin ~= nil and found + #top - 1 == #origin
		else
			tail = true
		end
		if origin == nil then
			skip[1] = first.to
		elseif found > 1 and tail then
			for _, token in row_tokens(origin) do
				if token.from < found and token.to >= found then
					cover(skip, rows, 1, found, token.to)
				end
			end
		end
	end
	for row = 1, #rows do
		local line = rows[row]
		local last = tokens[row][#tokens[row]]
		if last ~= nil and last.to == #line and full(row) and rows[row + 1] ~= "" then
			local origin, found = locate(source(), line .. (rows[row + 1] or ""))
			if origin ~= nil then
				whole[row] = ""
				for _, token in row_tokens(origin) do
					if token.from == found + last.from - 1 then
						whole[row] = token.text
						cover(skip, rows, row + 1, found + #line, token.to)
					end
				end
			elseif locate(source(), line) == nil then
				whole[row] = ""
			end
		end
	end
	return whole, skip
end

local function grid(cx: WindowCx, pane: number, previous: Plan?): Plan
	local rows = screen(cx, pane)
	local tokens: { { scan.Token } } = {}
	for row, line in rows do
		tokens[row] = row_tokens(line)
	end
	local whole, skip = wraps(cx, pane, rows, tokens)
	local order: { string } = {}
	local known: { [string]: boolean } = {}
	local found: { { text: string, row: number, col: number } } = {}
	for row = #rows, 1, -1 do
		local line = rows[row]
		local continued = skip[row] or 0
		for at, token in tokens[row] do
			local text = if at == #tokens[row] and whole[row] ~= nil then whole[row] else token.text
			if token.from > continued and text ~= "" then
				if known[text] == nil and #order < MAX_HINTS then
					known[text] = true
					order[#order + 1] = text
				end
				if known[text] then
					found[#found + 1] = { text = text, row = row, col = scan.cells(line, token.from - 1) }
				end
			end
		end
	end
	local items, label_of, pool = label(order, previous)
	local cells: { Cell } = {}
	for _, hit in found do
		local chosen = label_of[hit.text]
		if chosen ~= nil then
			cells[#cells + 1] = { label = chosen, row = hit.row, col = hit.col }
		end
	end
	return { mode = "grid", items = items, pool = pool, cells = cells, marks = {}, rows = #rows }
end

local function chat_plan(cx: WindowCx, pane: number, previous: Plan?): Plan
	local found = chat.scan(cx, pane)
	local order: { string } = {}
	local known: { [string]: boolean } = {}
	for _, hit in found do
		if known[hit.text] == nil and #order < MAX_HINTS then
			known[hit.text] = true
			order[#order + 1] = hit.text
		end
	end
	local items, label_of, pool = label(order, previous)
	local marks: { chat.Mark } = {}
	for _, hit in found do
		local chosen = label_of[hit.text]
		if chosen ~= nil then
			marks[#marks + 1] = { label = chosen, selector = hit.selector, place = hit.place }
		end
	end
	return { mode = "chat", items = items, pool = pool, cells = {}, marks = marks, rows = #screen(cx, pane) }
end

local function is_chat(cx: WindowCx, pane: PaneInfo): boolean
	if pane.kind ~= "agent" or pane.exited ~= nil then
		return false
	end
	local surface = cx.session:surface(pane.pane, { depth = 1 })
	return type(surface) == "table" and surface.surface.role == "omp.session"
end

function hints.none(): Plan
	return { mode = "grid", items = {}, pool = {}, cells = {}, marks = {}, rows = 0 }
end

function hints.stamp(cx: WindowCx, pane: PaneInfo): string
	if is_chat(cx, pane) then
		return chat.stamp(cx, pane.pane)
	end
	local read = cx.session:read(pane.pane, { lines = STAMP_LINES, max_chars = MAX_CHARS })
	if type(read) == "table" and (read.kind == "terminal" or read.kind == "agent") then
		return table.concat(read.lines, "\n")
	end
	return ""
end

function hints.plan(cx: WindowCx, pane: PaneInfo, previous: Plan?): Plan
	if is_chat(cx, pane) then
		return chat_plan(cx, pane.pane, if previous ~= nil and previous.mode == "chat" then previous else nil)
	end
	return grid(cx, pane.pane, if previous ~= nil and previous.mode == "grid" then previous else nil)
end

function hints.text(plan: Plan, label: string): string?
	for _, item in plan.items do
		if item.label == label then
			return item.text
		end
	end
	return nil
end

function hints.live(plan: Plan, typed: string): boolean
	for _, item in plan.items do
		if string.sub(item.label, 1, #typed) == typed then
			return true
		end
	end
	return false
end

local function put(cells: Cells, row: number, col: number, glyph: string)
	local marks = cells[row]
	if marks == nil then
		marks = {}
		cells[row] = marks
	end
	marks[#marks + 1] = { col = col, glyph = glyph }
end

local function layer(cells: Cells, rows: number, block: boolean): string
	local lines: { string } = {}
	for row = 1, rows do
		local marks = cells[row]
		local parts: { string } = {}
		if marks ~= nil then
			table.sort(marks, function(a: Glyph, b: Glyph): boolean
				return a.col < b.col
			end)
			local previous: number? = nil
			for _, mark in marks do
				local gap = if previous == nil then mark.col else mark.col - previous - 2
				if gap >= 0 then
					parts[#parts + 1] = string.rep(FILL, gap) .. (if block then BLOCK else mark.glyph)
					previous = mark.col
				end
			end
		end
		lines[row] = table.concat(parts)
	end
	return table.concat(lines, NEWLINE)
end

local function grid_sheet(items: { Cell }, typed: string): string
	local first: Cells = {}
	local second: Cells = {}
	local rows = 0
	for _, item in items do
		if string.sub(item.label, 1, #typed) == typed then
			local rest = string.sub(item.label, #typed + 1)
			put(first, item.row, item.col, string.sub(rest, 1, 1))
			if #rest > 1 then
				put(second, item.row, item.col + 1, string.sub(rest, 2, 2))
			end
			rows = math.max(rows, item.row)
		end
	end
	if rows == 0 then
		return ""
	end
	local grid_node = SCOPE .. " .tv-grid"
	local rows_node = SCOPE .. " .tv-rows"
	return table.concat({
		grid_node .. "," .. rows_node .. "{position:relative}",
		grid_node .. "::before," .. grid_node .. "::after," .. rows_node .. "::before," .. rows_node .. "::after" .. LAYER,
		grid_node .. '::before{z-index:6;color:#fabd2f;content:"' .. layer(first, rows, true) .. '"}',
		grid_node .. '::after{z-index:7;color:#1d2021;content:"' .. layer(first, rows, false) .. '"}',
		rows_node .. '::before{z-index:6;color:#fabd2f;content:"' .. layer(second, rows, true) .. '"}',
		rows_node .. '::after{z-index:7;color:#1d2021;content:"' .. layer(second, rows, false) .. '"}',
	}, "\n")
end

function hints.sheet(plan: Plan, typed: string): string
	if plan.mode == "grid" then
		return grid_sheet(plan.cells, typed)
	end
	return chat.sheet(plan.marks, typed)
end

return hints
