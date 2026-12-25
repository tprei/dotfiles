--!strict

export type Place = "inline" | "edge" | "block"
export type Found = { text: string, selector: string, place: Place }
export type Mark = { label: string, selector: string, place: Place }

type Raw = { kind: "code" | "link" | "fence", text: string, path: string, edge: boolean }
type Source = { id: string, key: string, text: string }

local SCOPE = ".tn-pane.on"
local VIEW_NODES = 5000
local VIEW_DEPTH = 64
local MAX_NODES = 5000
local MAX_DEPTH = 64
local MAX_CHARS = 64000
local MAX_SOURCES = 400
local MAX_FOUND = 150
local READ_SECONDS = 0.02
local KEY_SCAN = 400
local KEY_CHARS = 16
local STAMP_TOPS = 3
local LEAF = ":is(code.copyable,a)"
local WRAPPED = ":not(code.copyable,a) " .. LEAF
local INLINE = ":is(code.copyable,a,:has(code.copyable,a)):not(ul,ol,p,div,blockquote)"
local PARAGRAPH = "p"
local HEADING = ":is(h1,h2,h3,h4,h5,h6)"
local LIST = ":is(ul,ol)"
local QUOTE = "blockquote"
local TABLE = ".tbl"
local FENCE = ".code"
local BADGE = "padding:0 4px;border-radius:4px;background:var(--ws-letter);color:var(--ws-paint-ink);"
	.. "font:700 11px/1.3 var(--mono);text-transform:uppercase;"
	.. "letter-spacing:0;white-space:nowrap;pointer-events:none;box-shadow:0 1px 3px rgb(0 0 0 / 35%)"
local STYLE: { [string]: string } = {
	inline = "display:inline-block;transform:translate(-50%,-60%);" .. BADGE,
	edge = "display:inline-block;transform:translate(0,-60%);" .. BADGE,
	block = "position:absolute;left:0;top:0;z-index:3;" .. BADGE,
}
local PLACES: { Place } = { "inline", "edge", "block" }

local chat = {}

local function nth(at: number, total: number, of: string?): string
	local among = if of ~= nil then " of " .. of else ""
	return ":nth-child(" .. at .. among .. "):nth-last-child(" .. (total - at + 1) .. among .. ")"
end

local function labels(node: ViewNode, parts: { string }, budget: number): number
	local left = budget
	if node.role == "Label" then
		local value = node.value
		local text: string? = if type(value) == "string" then value else node.name
		if text ~= nil then
			parts[#parts + 1] = text
			left -= #text
		end
	end
	if node.children then
		for _, child in node.children do
			if left <= 0 then
				break
			end
			left = labels(child, parts, left)
		end
	end
	return left
end

local function plain(node: ViewNode): string
	local parts: { string } = {}
	labels(node, parts, MAX_CHARS)
	return table.concat(parts)
end

local function key_of(text: string): string
	local letters = string.gsub(string.sub(text, 1, KEY_SCAN), "[^%a\128-\255]", "")
	return string.sub(letters, 1, KEY_CHARS)
end

local function source_key(text: string): string
	return key_of((string.gsub(string.sub(text, 1, KEY_SCAN), "%]%b()", "]")))
end

local function view_key(node: ViewNode): string
	local parts: { string } = {}
	labels(node, parts, KEY_SCAN)
	return key_of(table.concat(parts))
end

local function fence_code(node: ViewNode): ViewNode?
	if (node.role ~= "Group" and node.role ~= "GenericContainer") or node.children == nil then
		return nil
	end
	local button = false
	local code: ViewNode? = nil
	for _, child in node.children do
		if child.role == "Button" then
			button = true
		elseif child.role == "GenericContainer" and child.children ~= nil then
			for _, inner in child.children do
				if inner.role == "Code" then
					code = inner
				end
			end
		end
	end
	return if button then code else nil
end

local function table_of(node: ViewNode): ViewNode?
	if (node.role == "ScrollView" or node.role == "GenericContainer") and node.children ~= nil then
		for _, child in node.children do
			if child.role == "Table" then
				return child
			end
		end
	end
	return nil
end

local function kind_of(node: ViewNode): string?
	if node.role == "Paragraph" then
		return PARAGRAPH
	elseif node.role == "Heading" then
		return HEADING
	elseif node.role == "List" then
		return LIST
	elseif node.role == "Blockquote" then
		return QUOTE
	elseif table_of(node) ~= nil then
		return TABLE
	elseif fence_code(node) ~= nil then
		return FENCE
	end
	return nil
end

local function is_block(node: ViewNode): boolean
	return node.role == "Splitter" or kind_of(node) ~= nil
end

local function is_chunk(node: ViewNode): boolean
	if node.role ~= "Group" or node.children == nil then
		return false
	end
	for _, child in node.children do
		if is_block(child) then
			return true
		end
	end
	return false
end

local function is_root(node: ViewNode): boolean
	if node.children == nil then
		return false
	end
	local chunks = 0
	for _, child in node.children do
		if child.role ~= "Group" then
			return false
		end
		if is_chunk(child) then
			chunks += 1
		end
	end
	return chunks > 0
end

local function roots(node: ViewNode, found: { ViewNode })
	if is_root(node) then
		found[#found + 1] = node
		return
	end
	if node.children then
		for _, child in node.children do
			roots(child, found)
		end
	end
end

local function inline(node: ViewNode, path: string, edge: boolean, out: { Raw })
	local items: { { kind: "code" | "link", text: string } } = {}
	local function visit(child: ViewNode)
		if child.role == "Code" or child.role == "Link" then
			local kind: "code" | "link" = if child.role == "Code" then "code" else "link"
			items[#items + 1] = { kind = kind, text = plain(child) }
		elseif not is_block(child) and child.children then
			for _, inner in child.children do
				visit(inner)
			end
		end
	end
	if node.children then
		for _, child in node.children do
			visit(child)
		end
	end
	for at, item in items do
		if item.text ~= "" then
			out[#out + 1] = { kind = item.kind, text = item.text, path = path .. " > " .. nth(at, #items, INLINE), edge = edge }
		end
	end
end

local blocks: (node: ViewNode, path: string, out: { Raw }) -> ()

local function list(node: ViewNode, path: string, out: { Raw })
	local items: { ViewNode } = {}
	for _, child in node.children or ({} :: { ViewNode }) do
		if child.role == "ListItem" then
			items[#items + 1] = child
		end
	end
	for at, child in items do
		local item = path .. " > li" .. nth(at, #items) .. " > .li-t"
		inline(child, item, false, out)
		blocks(child, item, out)
	end
end

local function tabular(node: ViewNode, path: string, out: { Raw })
	local groups: { ViewNode } = node.children or {}
	for group_at, group in groups do
		local rows: { ViewNode } = group.children or {}
		for row_at, row in rows do
			local cells: { ViewNode } = row.children or {}
			for cell_at, cell in cells do
				local cell_path = path
					.. " > "
					.. nth(group_at, #groups)
					.. " > tr"
					.. nth(row_at, #rows)
					.. " > "
					.. nth(cell_at, #cells)
				inline(cell, cell_path, cell_at == 1, out)
			end
		end
	end
end

function blocks(node: ViewNode, path: string, out: { Raw })
	local totals: { [string]: number } = {}
	for _, child in node.children or ({} :: { ViewNode }) do
		local kind = kind_of(child)
		if kind ~= nil then
			totals[kind] = (totals[kind] or 0) + 1
		end
	end
	local seen: { [string]: number } = {}
	for _, child in node.children or ({} :: { ViewNode }) do
		local kind = kind_of(child)
		if kind ~= nil then
			local at = (seen[kind] or 0) + 1
			seen[kind] = at
			local here = path .. " > " .. nth(at, totals[kind], kind)
			local grid = table_of(child)
			local code = fence_code(child)
			if kind == PARAGRAPH or kind == HEADING then
				inline(child, here, false, out)
			elseif kind == LIST then
				list(child, here, out)
			elseif kind == QUOTE then
				blocks(child, here, out)
			elseif grid ~= nil then
				tabular(grid, here .. " > table", out)
			elseif code ~= nil then
				out[#out + 1] = { kind = "fence", text = plain(code), path = here, edge = false }
			end
		end
	end
end

local function walk(root: ViewNode): { Raw }
	local raws: { Raw } = {}
	local chunks: { ViewNode } = root.children or {}
	for at, chunk in chunks do
		blocks(chunk, " > .md" .. nth(at, #chunks), raws)
	end
	return raws
end

local function fenced(text: string): { string }
	local found: { string } = {}
	local fence: string? = nil
	local indent = 0
	local body: { string } = {}
	for line in string.gmatch(text .. "\n", "(.-)\n") do
		local lead, run = string.match(line, "^(%s*)([`~][`~][`~]+)")
		if fence == nil then
			if lead ~= nil and run ~= nil then
				fence = run
				indent = #lead
				body = {}
			end
		elseif
			lead ~= nil
			and run ~= nil
			and string.sub(run, 1, 1) == string.sub(fence, 1, 1)
			and #run >= #fence
			and string.match(line, "^%s*[`~]+%s*$") ~= nil
		then
			found[#found + 1] = table.concat(body, "\n")
			fence = nil
		else
			local cut = 0
			while cut < indent and string.find(line, "^%s", cut + 1) ~= nil do
				cut += 1
			end
			body[#body + 1] = string.sub(line, cut + 1)
		end
	end
	return found
end

local function destination(text: string, from: number): string?
	if string.sub(text, from, from) == "<" then
		local close = string.find(text, ">", from + 1, true)
		return if close ~= nil then string.sub(text, from + 1, close - 1) else nil
	end
	local depth = 0
	local at = from
	while at <= #text do
		local char = string.sub(text, at, at)
		if char == "(" then
			depth += 1
		elseif char == ")" then
			if depth == 0 then
				break
			end
			depth -= 1
		elseif string.find(char, "%s") ~= nil then
			break
		end
		at += 1
	end
	return if at > from then string.sub(text, from, at - 1) else nil
end

local function link_target(text: string, name: string): string
	local opener = "[" .. name .. "]("
	local first = string.find(text, opener, 1, true)
	if first == nil or string.find(text, opener, first + 1, true) ~= nil then
		return name
	end
	return destination(text, first + #opener) or name
end

local function gather(node: TspNode, found: { Source })
	local props = node.p
	if node.k == "md" then
		if props ~= nil and type(props.text) == "string" then
			found[#found + 1] = { id = node.id, key = source_key(props.text), text = props.text }
		end
		return
	end
	if node.c then
		for _, child in node.c do
			gather(child, found)
		end
	end
end

local function tops(cx: WindowCx, pane: number): { TspNode }
	local top = cx.session:surface(pane, { depth = 1, nodes = MAX_NODES, max_chars = MAX_CHARS })
	if type(top) ~= "table" or top.main == nil or top.main.c == nil then
		return {}
	end
	return top.main.c
end

local function inside(cx: WindowCx, pane: number, node: TspNode): { Source }
	local found: { Source } = {}
	if node.more ~= nil and node.more > 0 then
		local tree = cx.session:surface(pane, { root = node.id, depth = MAX_DEPTH, nodes = MAX_NODES, max_chars = MAX_CHARS })
		if type(tree) == "table" and tree.main ~= nil then
			gather(tree.main, found)
		end
	else
		gather(node, found)
	end
	return found
end

local function sources(cx: WindowCx, pane: number): { Source }
	local found: { Source } = {}
	local nodes = tops(cx, pane)
	local started = os.clock()
	for at = #nodes, 1, -1 do
		if #found >= MAX_SOURCES or os.clock() - started > READ_SECONDS then
			break
		end
		local held = inside(cx, pane, nodes[at])
		for back = #held, 1, -1 do
			found[#found + 1] = held[back]
		end
	end
	return found
end

local function holds(source: Source, raws: { Raw }): boolean
	local codes = 0
	local missing = 0
	for _, raw in raws do
		if raw.kind == "code" then
			codes += 1
			local tight = string.find(source.text, "`" .. raw.text .. "`", 1, true)
			local padded = string.find(source.text, "` " .. raw.text .. " `", 1, true)
			if tight == nil and padded == nil then
				missing += 1
			end
		end
	end
	return missing * 4 <= codes
end

local function compact(text: string): string
	return (string.gsub(text, "%s+", ""))
end

local function resolve(raws: { Raw }, source: Source, out: { Found })
	local base = SCOPE .. ' .sf[data-id="' .. string.gsub(source.id, '[\\"]', "\\%0") .. '"]'
	local bodies: { string }? = nil
	local used: { [number]: boolean } = {}
	local named: { [string]: number } = {}
	for _, raw in raws do
		if raw.kind == "link" then
			named[raw.text] = (named[raw.text] or 0) + 1
		end
	end
	for at = #raws, 1, -1 do
		local raw = raws[at]
		local text: string? = raw.text
		if raw.kind == "fence" then
			local loaded = bodies or fenced(source.text)
			bodies = loaded
			local shown = compact(raw.text)
			text = nil
			for back = #loaded, 1, -1 do
				if not used[back] and compact(loaded[back]) == shown then
					used[back] = true
					text = loaded[back]
					break
				end
			end
		elseif raw.kind == "link" and named[raw.text] == 1 then
			text = link_target(source.text, raw.text)
		end
		if text ~= nil and text ~= "" and #out < MAX_FOUND then
			local place: Place = if raw.kind == "fence" then "block" elseif raw.edge then "edge" else "inline"
			out[#out + 1] = { text = text, selector = base .. raw.path, place = place }
		end
	end
end

function chat.scan(cx: WindowCx, pane: number): { Found }
	local found: { Found } = {}
	local view = cx.session:view(pane, { nodes = VIEW_NODES, depth = VIEW_DEPTH, max_chars = MAX_CHARS })
	if type(view) ~= "table" then
		return found
	end
	local shown: { ViewNode } = {}
	roots(view, shown)
	if #shown == 0 then
		return found
	end
	local known = sources(cx, pane)
	local from = 1
	for at = #shown, 1, -1 do
		local root = shown[at]
		local key = view_key(root)
		local raws = walk(root)
		if key ~= "" and #raws > 0 then
			for candidate = from, #known do
				local source = known[candidate]
				if source.key == key and holds(source, raws) then
					from = candidate + 1
					resolve(raws, source, found)
					break
				end
			end
		end
	end
	return found
end

function chat.stamp(cx: WindowCx, pane: number): string
	local nodes = tops(cx, pane)
	local size = 0
	for at = #nodes, math.max(1, #nodes - STAMP_TOPS + 1), -1 do
		for _, source in inside(cx, pane, nodes[at]) do
			size += #source.text
		end
	end
	local last = nodes[#nodes]
	return #nodes .. ":" .. (if last ~= nil then last.id else "") .. ":" .. size
end

function chat.sheet(marks: { Mark }, typed: string): string
	local groups: { [string]: { [string]: { string } } } = { inline = {}, edge = {}, block = {} }
	local hosts: { string } = {}
	local order: { string } = {}
	local seen: { [string]: boolean } = {}
	for _, mark in marks do
		if string.sub(mark.label, 1, #typed) == typed then
			local rest = string.sub(mark.label, #typed + 1)
			if not seen[rest] then
				seen[rest] = true
				order[#order + 1] = rest
			end
			local members = groups[mark.place][rest]
			if members == nil then
				members = {}
				groups[mark.place][rest] = members
			end
			if mark.place == "block" then
				members[#members + 1] = mark.selector .. "::before"
				hosts[#hosts + 1] = mark.selector
			else
				members[#members + 1] = mark.selector .. LEAF .. "::before"
				members[#members + 1] = mark.selector .. WRAPPED .. "::before"
			end
		end
	end
	local rules: { string } = {}
	if #hosts > 0 then
		rules[#rules + 1] = table.concat(hosts, ",") .. "{position:relative}"
	end
	for _, rest in order do
		for _, place in PLACES do
			local members = groups[place][rest]
			if members ~= nil then
				local pull = if place == "block" then "" else "margin-right:calc(-" .. #rest .. "ch - 8px);"
				rules[#rules + 1] = table.concat(members, ",") .. '{content:"' .. rest .. '";' .. pull .. STYLE[place] .. "}"
			end
		end
	end
	return table.concat(rules, "\n")
end

return chat
