--!strict
local scan = require("./scan")

export type GridItem = { label: string, text: string, row: number, col: number }
export type ChatItem = { label: string, text: string }
export type Plan = { mode: "grid", items: { GridItem } } | { mode: "chat", items: { ChatItem } }

type Mark = { col: number, glyph: string }
type Cells = { [number]: { Mark } }

local LETTERS = "asdfghjklqwertyuiopzxcvbnm"
local MAX_HINTS = 300
local MAX_LINES = 2000
local VIEW_NODES = 400
local VIEW_DEPTH = 16
local MAX_NODES = 5000
local MAX_DEPTH = 64
local MAX_CHARS = 64000
local CHAT_SECONDS = 0.02
local GRID_WANT: scan.Want = { url = true, path = true, quote = true, word = true }
local LINK_WANT: scan.Want = { url = true, path = true }
local SCOPE = ".tn-pane.on"
local FILL = "\\200B "
local BLOCK = "\\2588 "
local NEWLINE = "\\a "
local LAYER = "{position:absolute;left:0;top:0;white-space:pre;pointer-events:none;letter-spacing:1ch;font-weight:700}"
local LINK = "{position:relative}"
local BADGE = "{position:absolute;left:0;top:0;z-index:3;transform:translate(-45%,-70%);padding:0 4px;border-radius:4px;"
	.. "background:#fabd2f;color:#1d2021;font:700 11px/1.45 var(--mono);letter-spacing:0;white-space:nowrap;"
	.. "pointer-events:none;box-shadow:0 1px 3px rgb(0 0 0 / 35%)}"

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

local function grid(cx: WindowCx, pane: number): { GridItem }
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
	local labels = assign(#order)
	local label_of: { [string]: string } = {}
	for at, text in order do
		label_of[text] = labels[at]
	end
	local items: { GridItem } = {}
	for _, hit in found do
		items[#items + 1] = { label = label_of[hit.text], text = hit.text, row = hit.row, col = hit.col }
	end
	return items
end

local function read(cx: WindowCx, pane: number, root: string?, depth: number): TspNode?
	local tree = cx.session:surface(pane, { root = root, depth = depth, nodes = MAX_NODES, max_chars = MAX_CHARS })
	if type(tree) ~= "table" then
		return nil
	end
	return tree.main
end

local function links(node: TspNode, order: { string }, known: { [string]: boolean })
	local props = node.p
	if node.k == "md" and props ~= nil and type(props.text) == "string" then
		for code in string.gmatch(props.text, "`([^`\n]+)`") do
			local token = scan.tokens(code, LINK_WANT)[1]
			local plain = string.find(code, "%c") == nil
			if plain and token ~= nil and token.from == 1 and token.to == #code and known[code] == nil and #order < MAX_HINTS then
				known[code] = true
				order[#order + 1] = code
			end
		end
		return
	end
	if node.c then
		for _, child in node.c do
			links(child, order, known)
		end
	end
end

local function chat(cx: WindowCx, pane: number): { ChatItem }
	local order: { string } = {}
	local known: { [string]: boolean } = {}
	local main = read(cx, pane, nil, 1)
	local started = os.clock()
	if main ~= nil and main.c ~= nil then
		for at = #main.c, 1, -1 do
			if #order >= MAX_HINTS or os.clock() - started > CHAT_SECONDS then
				break
			end
			local top = main.c[at]
			if top.more ~= nil and top.more > 0 then
				local subtree = read(cx, pane, top.id, MAX_DEPTH)
				if subtree ~= nil then
					links(subtree, order, known)
				end
			else
				links(top, order, known)
			end
		end
	end
	local labels = assign(#order)
	local items: { ChatItem } = {}
	for at, text in order do
		items[at] = { label = labels[at], text = text }
	end
	return items
end

local function is_chat(cx: WindowCx, pane: PaneInfo): boolean
	if pane.kind ~= "agent" or pane.exited ~= nil then
		return false
	end
	local surface = cx.session:surface(pane.pane, { depth = 1 })
	return type(surface) == "table" and surface.surface.role == "omp.session"
end

function hints.plan(cx: WindowCx, pane: PaneInfo): Plan
	if is_chat(cx, pane) then
		return { mode = "chat", items = chat(cx, pane.pane) }
	end
	return { mode = "grid", items = grid(cx, pane.pane) }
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
			table.sort(marks, function(a: Mark, b: Mark): boolean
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

local function grid_sheet(items: { GridItem }, typed: string): string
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

local function chat_sheet(items: { ChatItem }, typed: string): string
	local hosts: { string } = {}
	local badges: { string } = {}
	local rules: { string } = {}
	for _, item in items do
		if string.sub(item.label, 1, #typed) == typed then
			local host = SCOPE .. ' [data-href="' .. string.gsub(item.text, '[\\"]', "\\%0") .. '"]'
			hosts[#hosts + 1] = host
			badges[#badges + 1] = host .. "::after"
			rules[#rules + 1] = host .. '::after{content:"' .. string.sub(item.label, #typed + 1) .. '"}'
		end
	end
	if #hosts == 0 then
		return ""
	end
	return table.concat(hosts, ",") .. LINK .. "\n" .. table.concat(badges, ",") .. BADGE .. "\n" .. table.concat(rules, "\n")
end

function hints.sheet(plan: Plan, typed: string): string
	if plan.mode == "grid" then
		return grid_sheet(plan.items, typed)
	end
	return chat_sheet(plan.items, typed)
end

return hints
