--!strict

type Part = { from: number, size: number, top: number, lines: number }
export type Figure = { from: number, top: number, lines: number }
type Build = { out: { string }, size: number, parts: { Part }, figures: { Figure }, y: number }

export type Layout = {
	text: string,
	parts: { Part },
	figures: { Figure },
	height: number,
	first_height: number,
	last_top: number,
	view: number,
	grid: number?,
}

local NODES = 6000
local DEPTH = 32
local CHARS = 64000
local WRAP = 120
local DEFAULT_ROWS = 44
local DOCK_ROWS = 3
local PROMPT_ROWS = 14
local PARAGRAPH_GAP = 0.5
local ITEM_GAP = 0.15
local CARD_PAD = 1.5
local TABLE_GAP = 1
local ROW_LINES = 1.42
local CELL_PAD = 3
local CODE_GAP = 1.5
local FIGURE_LINES = 20
local IMAGE_LINES = 4
local MIN_VIEW = 6
local SAVED_DEPTH = 5
local SAVED_BLOCKS = 4
local INLINE: { [string]: boolean } = { Label = true, Code = true, Link = true }
local NONE: { ViewNode } = {}

local layout = { wrap = WRAP }

local function has_state(node: ViewNode, state: string): boolean
	return node.states ~= nil and table.find(node.states, state) ~= nil
end

local function words(node: ViewNode, out: { string })
	if node.role == "Label" and node.value ~= nil then
		out[#out + 1] = tostring(node.value)
		return
	end
	if node.children then
		for _, child in node.children do
			words(child, out)
		end
	end
end

local function lines_of(text: string, wrap: number): number
	local total = 0
	for _, line in string.split(text, "\n") do
		total += math.max(1, math.ceil((utf8.len(line) or #line) / wrap))
	end
	return total
end

local function emit(b: Build, text: string, lines: number, height: number)
	local packed = string.gsub(text, "%s+", "")
	b.parts[#b.parts + 1] = { from = b.size + 1, size = #packed, top = b.y, lines = lines }
	b.out[#b.out + 1] = packed
	b.size += #packed
	b.y += height
end

local function table_rows(node: ViewNode, out: { ViewNode })
	for _, child in node.children or NONE do
		if child.role == "Row" then
			out[#out + 1] = child
		else
			table_rows(child, out)
		end
	end
end

local function column_widths(rows: { ViewNode }): { number }
	local widths: { number } = {}
	for _, row in rows do
		for at, cell in row.children or NONE do
			local name = cell.name or ""
			widths[at] = math.max(widths[at] or 1, (utf8.len(name) or #name) + CELL_PAD)
		end
	end
	local sorted = table.clone(widths)
	table.sort(sorted)
	local left = WRAP
	local share = WRAP
	for at, width in sorted do
		share = left / (#sorted - at + 1)
		if width > share then
			break
		end
		left -= width
	end
	for at, width in widths do
		widths[at] = math.max(1, math.floor(math.min(width, share)))
	end
	return widths
end

local function emit_table(b: Build, node: ViewNode)
	local rows: { ViewNode } = {}
	table_rows(node, rows)
	local widths = column_widths(rows)
	for _, row in rows do
		local found: { string } = {}
		words(row, found)
		local lines = 1
		for at, cell in row.children or NONE do
			lines = math.max(lines, lines_of(cell.name or "", math.max(1, widths[at] - CELL_PAD)))
		end
		emit(b, table.concat(found), lines, ROW_LINES + lines - 1)
	end
	b.y += TABLE_GAP
end

local function holds_text(node: ViewNode): boolean
	for _, child in node.children or NONE do
		if INLINE[child.role] then
			return true
		end
	end
	return false
end

local function emit_text(b: Build, nodes: { ViewNode }, gap: number)
	local found: { string } = {}
	for _, node in nodes do
		words(node, found)
	end
	local text = table.concat(found)
	local lines = lines_of(text, WRAP)
	emit(b, text, lines, lines + gap)
end

local function measure(b: Build, node: ViewNode)
	if node.role == "Group" and has_state(node, "collapsed") then
		emit_text(b, { node }, 0)
	elseif node.role == "Button" then
		local name = node.name or ""
		if has_state(node, "expanded") then
			local lines = lines_of(name, WRAP)
			emit(b, name, lines, lines + PARAGRAPH_GAP)
		elseif has_state(node, "collapsed") or string.match(name, "^%+%d+$") then
			emit(b, name, 1, 1)
		end
	elseif node.role == "Figure" then
		b.figures[#b.figures + 1] = { from = b.size + 1, top = b.y, lines = FIGURE_LINES }
		b.y += FIGURE_LINES
	elseif node.role == "Image" then
		b.y += IMAGE_LINES
	elseif node.role == "Table" then
		emit_table(b, node)
	elseif node.role == "Code" then
		emit_text(b, { node }, CODE_GAP)
	elseif node.role == "Label" or holds_text(node) then
		local found: { string } = {}
		words(node, found)
		local text = table.concat(found)
		if string.find(text, "^%W*%d+:%d+%W*$") ~= nil then
			b.y += CARD_PAD
		else
			local lines = lines_of(text, WRAP)
			emit(b, text, lines, lines + (if node.role == "ListItem" then ITEM_GAP else PARAGRAPH_GAP))
		end
	else
		for _, child in node.children or NONE do
			measure(b, child)
		end
	end
end

local function transcript(node: ViewNode): (ViewNode?, number?)
	local children = node.children or NONE
	for at, child in children do
		if child.role == "MultilineTextInput" then
			local main = children[at + 1]
			if not has_state(child, "readonly") or main == nil then
				return nil, nil
			end
			while main.children ~= nil and #main.children == 1 do
				main = main.children[1]
			end
			return main, #string.split(tostring(child.value or ""), "\n")
		end
	end
	for _, child in children do
		local main, rows = transcript(child)
		if main ~= nil then
			return main, rows
		end
	end
	return nil, nil
end

local function saved_transcript(node: ViewNode, depth: number): ViewNode?
	local children = node.children or NONE
	if #children >= SAVED_BLOCKS then
		return node
	elseif depth < SAVED_DEPTH then
		for _, child in children do
			local found = saved_transcript(child, depth + 1)
			if found then
				return found
			end
		end
	end
	return nil
end

local function prompt_rows(node: ViewNode): number?
	if node.role == "TextInput" then
		return lines_of(tostring(node.value or ""), WRAP)
	end
	for _, child in node.children or NONE do
		local rows = prompt_rows(child)
		if rows ~= nil then
			return rows
		end
	end
	return nil
end

function layout.read(cx: WindowCx, pane: number): Layout?
	local view = cx.session:view(pane, { nodes = NODES, depth = DEPTH, max_chars = CHARS })
	if type(view) ~= "table" then
		return nil
	end
	local main, rows = transcript(view)
	local root = main or saved_transcript(view, 0) or view
	local b: Build = { out = {}, size = 0, parts = {}, figures = {}, y = 0 }
	local first_height = 0
	local last_top = 0
	local blocks = root.children or NONE
	local at = 1
	while at <= #blocks do
		local top = b.y
		local pieces: { ViewNode } = {}
		while blocks[at] ~= nil and blocks[at].role == "Label" do
			pieces[#pieces + 1] = blocks[at]
			at += 1
		end
		if #pieces > 0 then
			emit_text(b, pieces, PARAGRAPH_GAP)
		else
			measure(b, blocks[at])
			at += 1
		end
		if b.y > top then
			last_top = top
			if first_height == 0 then
				first_height = b.y - top
			end
		end
	end
	if #b.parts == 0 then
		return nil
	end
	local prompt = prompt_rows(view)
	local dock = if prompt then DOCK_ROWS + math.min(prompt, PROMPT_ROWS) else 0
	return {
		text = table.concat(b.out),
		parts = b.parts,
		figures = b.figures,
		height = b.y,
		first_height = first_height,
		last_top = last_top,
		view = math.max(MIN_VIEW, (rows or DEFAULT_ROWS) - dock),
		grid = rows,
	}
end

function layout.resize(l: Layout, figure: Figure, lines: number)
	local more = lines - figure.lines
	figure.lines = lines
	for _, part in l.parts do
		if part.from >= figure.from and part.top > figure.top then
			part.top += more
		end
	end
	for _, other in l.figures do
		if other.top > figure.top then
			other.top += more
		end
	end
	if l.first_height > figure.top then
		l.first_height += more
	end
	if l.last_top > figure.top then
		l.last_top += more
	end
	l.height += more
end

function layout.line_at(l: Layout, offset: number): number
	local low, high = 1, #l.parts
	while low < high do
		local middle = (low + high + 1) // 2
		if l.parts[middle].from <= offset then
			low = middle
		else
			high = middle - 1
		end
	end
	local part = l.parts[low]
	local into = math.clamp((offset - part.from) / math.max(1, part.size), 0, 0.999)
	return part.top + math.floor(into * part.lines)
end

return layout
