--!strict
local doc = require("./doc")

type Doc = doc.Doc
type Pos = doc.Pos
type Of = "source" | "drawn"
type Node = { id: string, text: string, of: Of, row: number, rows: number }
type Spot = { node: number, offset: number }

export type Chat = {
	pane: number,
	nodes: { Node },
	doc: Doc,
	spots: { Spot },
	heights: { number },
	height: number,
	y: number,
	selection_drawn: boolean,
	chase: number,
}

local CURSOR = "ws-copy-cursor"
local CURSOR_SHEET = [[
.tn-pane .sf-note-mark[data-tone="pending"] {
	background-color: color-mix(in srgb, var(--ws-copy-cursor) 50%, transparent) !important;
	outline: 1.5px solid var(--ws-copy-cursor);
	border-radius: 2px;
}
]]
local SELECTION = "ws-copy-sel"
local MAX_NODES = 600
local MAX_RANGES = 16
local READ_NODES = 5000
local READ_DEPTH = 8
local READ_CHARS = 64000
local READ_SECONDS = 0.03
local VIEW_NODES = 6000
local VIEW_DEPTH = 32
local FRAGMENT_BYTES = 32
local FRAGMENT_MIN = 6
local CHASE_MS = 60
local CHASE_STEPS = 200
local SLICE_LINES = 120
local VIEW_LINES = 40
local EDGE_LINES = 12
local TOP_Y = 22
local BOTTOM_Y = 34
local WRAP_BYTES = 100
local TEXT_LINES = 1.5
local BLANK_LINES = 0.75
local BLOCK_LINES = 1.25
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

local function gather(node: TspNode, found: { Node })
	local props = node.p
	if node.k == "tool" or (props ~= nil and skipped(props.role)) then
		return
	end
	local of: Of? = KINDS[node.k]
	if of ~= nil and props ~= nil then
		local text = props.text
		if type(text) == "string" and string.find(text, "%S") ~= nil then
			found[#found + 1] = { id = node.id, text = text, of = of, row = 0, rows = 0 }
		end
		return
	end
	if node.c then
		for _, child in node.c do
			gather(child, found)
		end
	end
end

local function collect(cx: WindowCx, pane: number): { Node }?
	local top = cx.session:surface(pane, { depth = 1, nodes = READ_NODES })
	if type(top) ~= "table" or top.main == nil then
		return nil
	end
	local groups: { { Node } } = {}
	local total = 0
	local started = os.clock()
	local children = top.main.c or {}
	for at = #children, 1, -1 do
		if total >= MAX_NODES or os.clock() - started > READ_SECONDS then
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
				gather(subtree.main, found)
			end
		else
			gather(child, found)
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
	return nodes
end

function chat.open(cx: WindowCx, pane: number): Chat?
	local nodes = collect(cx, pane)
	if nodes == nil or #nodes == 0 then
		return nil
	end
	local rows: { string } = {}
	local spots: { Spot } = {}
	local heights: { number } = {}
	local height = 0
	local breaks: { [number]: boolean } = {}
	for index, node in nodes do
		height += BLOCK_LINES
		node.row = #rows + 1
		local offset = 0
		local paragraph = true
		for _, line in string.split(node.text, "\n") do
			if string.find(line, "%S") then
				rows[#rows + 1] = line
				spots[#rows] = { node = index, offset = offset }
				heights[#rows] = height
				if paragraph then
					breaks[#rows] = true
					paragraph = false
				end
				height += TEXT_LINES * math.ceil(#line / WRAP_BYTES)
			else
				paragraph = true
				height += BLANK_LINES
			end
			offset += #line + 1
		end
		node.rows = #rows + 1 - node.row
	end
	local d = doc.new(rows)
	d.breaks = breaks
	return {
		pane = pane,
		nodes = nodes,
		doc = d,
		spots = spots,
		heights = heights,
		height = 0,
		y = BOTTOM_Y,
		selection_drawn = false,
		chase = 0,
	}
end

local function fragment(line: string): string
	local body = string.gsub(line, "^%s*[-+*>]%s+", "")
	body = string.gsub(body, "^%s*%d+[.)]%s+", "")
	local best = ""
	for piece in string.gmatch(body, "[^`*_~%[%]()<>|#\\]+") do
		local packed = string.gsub(piece, "%s+", "")
		if #packed > #best then
			best = packed
		end
	end
	if #best > FRAGMENT_BYTES then
		local cut = FRAGMENT_BYTES
		while cut > 0 and (string.byte(best, cut + 1) or 0) >= 0x80 and (string.byte(best, cut + 1) or 0) < 0xC0 do
			cut -= 1
		end
		best = string.sub(best, 1, cut)
	end
	return best
end

local function node_fragment(node: Node): string
	local best = ""
	for _, line in string.split(node.text, "\n") do
		local found = fragment(line)
		if #found > #best then
			best = found
		end
		if #best >= FRAGMENT_BYTES // 2 then
			break
		end
	end
	return best
end

local function labels(node: ViewNode, out: { string })
	if node.role == "Label" and type(node.value) == "string" then
		out[#out + 1] = node.value
	elseif node.role == "Button" and node.name ~= nil then
		out[#out + 1] = node.name
	end
	if node.children then
		for _, child in node.children do
			labels(child, out)
		end
	end
end

local function mounted(cx: WindowCx, c: Chat): (number?, number?)
	local view = cx.session:view(c.pane, { nodes = VIEW_NODES, depth = VIEW_DEPTH, max_chars = READ_CHARS })
	if type(view) ~= "table" then
		return nil, nil
	end
	local out: { string } = {}
	labels(view, out)
	local text = string.gsub(table.concat(out), "%s+", "")
	local fragments: { string } = {}
	local seen: { [string]: number } = {}
	for index, node in c.nodes do
		local found = node_fragment(node)
		fragments[index] = found
		seen[found] = (seen[found] or 0) + 1
	end
	local first: number? = nil
	local last: number? = nil
	for index, found in fragments do
		if #found >= FRAGMENT_MIN and seen[found] == 1 and string.find(text, found, 1, true) then
			first = first or index
			last = index
		end
	end
	return first, last
end

type Scrolled = (cx: WindowCx) -> ()

local function scroll_lines(cx: WindowCx, lines: number)
	local action = if lines < 0 then "scroll_line_up" else "scroll_line_down"
	for _ = 1, math.min(math.abs(lines), SLICE_LINES) do
		cx:action(action)
	end
end

local function chase(
	cx: WindowCx,
	c: Chat,
	target: number,
	generation: number,
	steps: number,
	direction: number,
	seen: string,
	scrolled: Scrolled
)
	if generation ~= c.chase or cx.session:focused() ~= c.pane then
		return
	end
	local first, last = mounted(cx, c)
	if first == nil or last == nil then
		return
	end
	if target >= first and target <= last then
		if direction ~= 0 and target > 1 and target < #c.nodes then
			cx:action(if direction < 0 then "scroll_page_up" else "scroll_page_down")
			c.y = VIEW_LINES // 2
			scrolled(cx)
		end
		return
	end
	local range = `{first}:{last}`
	if steps >= CHASE_STEPS or range == seen then
		return
	end
	local way = if target < first then -1 else 1
	cx:action(if way < 0 then "scroll_page_up" else "scroll_page_down")
	scrolled(cx)
	tern.timer(CHASE_MS, function(next: WindowCx?)
		if next then
			chase(next, c, target, generation, steps + 1, way, range, scrolled)
		end
	end)
end

local function travel(cx: WindowCx, c: Chat, target: number, lines: number, generation: number, scrolled: Scrolled)
	if generation ~= c.chase or cx.session:focused() ~= c.pane then
		return
	end
	if lines ~= 0 then
		scroll_lines(cx, lines)
		scrolled(cx)
	end
	local left = lines - math.clamp(lines, -SLICE_LINES, SLICE_LINES)
	tern.timer(if left ~= 0 then 0 else CHASE_MS, function(next: WindowCx?)
		if next == nil then
			return
		elseif left ~= 0 then
			travel(next, c, target, left, generation, scrolled)
		else
			chase(next, c, target, generation, 0, 0, "", scrolled)
		end
	end)
end

function chat.follow(cx: WindowCx, c: Chat, at: Pos, scrolled: Scrolled)
	c.chase += 1
	local here = c.heights[at.row]
	local travelled = here - c.height
	c.height = here
	if at.row == c.doc.first then
		c.y = TOP_Y
		cx:action("scroll_top")
		scrolled(cx)
		return
	elseif at.row == c.doc.last then
		c.y = BOTTOM_Y
		cx:action("scroll_bottom")
		scrolled(cx)
		return
	end
	local y = c.y + travelled
	local far = math.abs(travelled) > VIEW_LINES
	local aim = if far then VIEW_LINES / 2 else math.clamp(y, EDGE_LINES, VIEW_LINES - EDGE_LINES)
	local shift = math.round(y - aim)
	c.y = y - shift
	travel(cx, c, c.spots[at.row].node, shift, c.chase, scrolled)
end

function chat.roll(cx: WindowCx, c: Chat, lines: number)
	c.y -= lines
	scroll_lines(cx, lines)
end

local function starting_row(cx: WindowCx, c: Chat): Pos
	local selection = cx.session:selection(c.pane)
	local source = if selection == nil then nil else selection.source
	local range = if source == nil then nil else source.ranges[1]
	if range ~= nil then
		for index, node in c.nodes do
			if node.id == range.node then
				for row = node.row, node.row + node.rows - 1 do
					local col = range.from - c.spots[row].offset
					if col >= 0 and col <= #c.doc.rows[row] then
						return { row = row, col = doc.snap(c.doc.rows[row], col) }
					end
				end
				return { row = node.row, col = 0 }
			end
		end
	end
	local first, last = mounted(cx, c)
	local index = #c.nodes
	if first ~= nil and last ~= nil and last < #c.nodes then
		index = (first + last) // 2
	end
	return { row = c.nodes[index].row, col = 0 }
end

function chat.start(cx: WindowCx, c: Chat): Pos
	local at = starting_row(cx, c)
	c.height = c.heights[at.row]
	local _, last = mounted(cx, c)
	c.y = if last == #c.nodes
		then math.clamp(BOTTOM_Y - (c.heights[c.doc.last] - c.height), EDGE_LINES, BOTTOM_Y)
		else VIEW_LINES // 2
	return at
end

function chat.ranges(c: Chat, a: Pos, b: Pos, linewise: boolean): { NoteRange }
	local first, last = doc.ordered(a, b)
	local head, tail = c.spots[first.row], c.spots[last.row]
	local ranges: { NoteRange } = {}
	for index = head.node, tail.node do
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
	local spot = c.spots[at.row]
	local node = c.nodes[spot.node]
	local from = spot.offset + at.col
	if from >= #node.text then
		from = doc.last_col(node.text)
	end
	return { node = node.id, from = from, to = doc.after(node.text, from), of = node.of }
end

function chat.draw(cx: WindowCx, c: Chat, at: Pos, anchor: Pos?, linewise: boolean)
	tern.css(CURSOR, CURSOR_SHEET)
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
	if cx ~= nil and cx.session:pane(c.pane) ~= nil then
		cx.session:unannotate(c.pane, CURSOR)
		cx.session:unannotate(c.pane, SELECTION)
	end
end

return chat
