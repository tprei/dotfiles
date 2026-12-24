--!strict
local store = require("./store")
local pick = require("../pick")
local cells = require("../terminal/cells")
local screen = require("../terminal/screen")
local width = require("../terminal/width")

export type Segment = { row: number, col: number, byte: number, stop: number, width: number }
export type Found = { segments: { Segment }, starts: boolean }
type Anchor = { id: string, spans: { { row: number, from: number, to: number } } }
type Run = { at: number, row: number, byte: number, size: number }
type Index = { hay: string, runs: { Run } }
type Memo = { squeezed: { [number]: string }, whole: Index? }

local NOTE_PREFIX = "c-"
local NOTE_TITLE_CHARS = 200
local BUBBLE_CHARS = 600
local PARTIAL_BYTES = 12
local OWNER = "comments"
local BUBBLE_SHEET = "comment-bubble"
local MARK_COLOR = "var(--ws-comment-mark)"
local ACTIVE_COLOR = "var(--ws-comment-now)"
local SYMBOLS: { { number } } = { { 0x2300, 0x27BF }, { 0x2B00, 0x2BFF } }

local marks = {}

marks.PREFIX = NOTE_PREFIX

local noted: { [number]: boolean } = {}

local function reach(line: string): number
	local text = (string.gsub(line, "%s+$", ""))
	local cells_used = width.cells(text, #text)
	for _, code in utf8.codes(text) do
		for _, range in SYMBOLS do
			if code >= range[1] and code <= range[2] and width.of(code) == 1 then
				cells_used += 1
			end
		end
	end
	return cells_used
end

local function squeeze(text: string): string
	return (string.gsub(text, "%s+", ""))
end

local function last_of(hay: string, needle: string): number?
	local last: number? = nil
	local from = 1
	while true do
		local at = string.find(hay, needle, from, true)
		if at == nil then
			return last
		end
		last = at
		from = at + 1
	end
end

local function partial(hay: string, needle: string): (number?, number?, boolean)
	if #needle < PARTIAL_BYTES or #hay < PARTIAL_BYTES then
		return nil, nil, false
	end
	local head = string.sub(needle, 1, PARTIAL_BYTES)
	local at = string.find(hay, head, math.max(1, #hay - #needle + 2), true)
	while at ~= nil do
		if string.sub(hay, at) == string.sub(needle, 1, #hay - at + 1) then
			return at, #hay, true
		end
		at = string.find(hay, head, at + 1, true)
	end
	local top = string.sub(hay, 1, PARTIAL_BYTES)
	at = string.find(needle, top, 2, true)
	while at ~= nil do
		local rest = #needle - at + 1
		if string.sub(needle, at) == string.sub(hay, 1, rest) then
			return 1, rest, false
		end
		at = string.find(needle, top, at + 1, true)
	end
	if string.find(needle, hay, 1, true) ~= nil then
		return 1, #hay, false
	end
	return nil, nil, false
end

local function block(rows: { string }, around: string, memo: { [number]: string }): (number?, number?)
	local lines = string.split(around, "\n")
	for at, line in lines do
		lines[at] = squeeze(line)
	end
	for shift = #rows - 1, 1 - #lines, -1 do
		local first = math.max(1, shift + 1)
		local last = math.min(#rows, shift + #lines)
		if last - first + 1 < #lines and first > 1 and last < #rows then
			continue
		end
		local solid = false
		local same = true
		for row = first, last do
			local line = lines[row - shift]
			local held = memo[row]
			if held == nil then
				held = squeeze(rows[row])
				memo[row] = held
			end
			if held ~= line then
				same = false
				break
			end
			solid = solid or line ~= ""
		end
		if same and solid then
			return first, last
		end
	end
	return nil, nil
end

local function index_of(rows: { string }, top: number, bottom: number): Index
	local words: { string } = {}
	local runs: { Run } = {}
	local total = 0
	for row = top, bottom do
		local line = rows[row]
		local at, stop = string.find(line, "%S+")
		while at ~= nil and stop ~= nil do
			words[#words + 1] = string.sub(line, at, stop)
			runs[#runs + 1] = { at = total + 1, row = row, byte = at, size = stop - at + 1 }
			total += stop - at + 1
			at, stop = string.find(line, "%S+", stop + 1)
		end
	end
	return { hay = table.concat(words), runs = runs }
end

function marks.find(rows: { string }, quote: string, around: string?, memo: Memo?): Found?
	local needle = squeeze(quote)
	if needle == "" then
		return nil
	end
	local held: Memo = memo or { squeezed = {}, whole = nil }
	local index: Index? = nil
	if around ~= nil then
		local top, bottom = block(rows, around, held.squeezed)
		if top and bottom then
			index = index_of(rows, top, bottom)
		elseif #needle < PARTIAL_BYTES then
			return nil
		end
	end
	local exact = index ~= nil
	local near: Index = index or held.whole or index_of(rows, 1, #rows)
	if not exact then
		held.whole = near
	end
	local hay = near.hay
	local first = if exact then string.find(hay, needle, 1, true) else last_of(hay, needle)
	local last: number? = if first then first + #needle - 1 else nil
	local starts = true
	if first == nil then
		first, last, starts = partial(hay, needle)
		if first == nil and exact and string.find(needle, hay, 1, true) then
			first, last, starts = 1, #hay, false
		end
	end
	if first == nil or last == nil then
		return nil
	end
	local segments: { Segment } = {}
	local row, from, to = 0, 0, 0
	local function flush()
		if row > 0 then
			local col = width.cells(rows[row], from - 1)
			local cells_wide = width.cells(rows[row], to) - col
			segments[#segments + 1] = { row = row, col = col, byte = from - 1, stop = to, width = cells_wide }
		end
	end
	for _, run in near.runs do
		if run.at > last then
			break
		elseif run.at + run.size > first then
			local begin = run.byte + math.max(0, first - run.at)
			local finish = run.byte + math.min(run.size, last - run.at + 1) - 1
			if run.row ~= row then
				flush()
				row, from = run.row, begin
			end
			to = finish
		end
	end
	flush()
	return { segments = segments, starts = starts }
end

local function on_grid(comment: store.Comment, pane: number): boolean
	return comment.origin == pane and comment.ref == nil and #comment.ranges == 0 and #comment.nodes == 0
end

function marks.anchors(comments: { store.Comment }, pane: number, rows: { string }): { Anchor }
	local out: { Anchor } = {}
	local memo: Memo = { squeezed = {}, whole = nil }
	for _, comment in comments do
		if comment.origin == pane and comment.ref == nil then
			local found = marks.find(rows, comment.quote, comment.around, memo)
			if found then
				local spans: { { row: number, from: number, to: number } } = {}
				for at, segment in found.segments do
					local lead = string.find(rows[segment.row], "%S")
					local from = if lead == segment.byte + 1 then 0 else segment.byte
					spans[at] = { row = segment.row, from = from, to = segment.stop }
				end
				out[#out + 1] = { id = comment.id, spans = spans }
			end
		end
	end
	return out
end

function marks.clear_grid()
	cells.clear(OWNER)
end

function marks.grid(
	cx: WindowCx,
	pane: number,
	comments: { store.Comment },
	active: string?,
	text: string
): { [string]: boolean }
	local lost: { [string]: boolean } = {}
	local painted: { cells.Mark } = {}
	local bubble: cells.Bubble? = nil
	local rows: { string }? = nil
	for number, comment in store.for_target(cx, comments, pane) do
		if on_grid(comment, pane) then
			rows = rows or screen.rows(cx, pane)
			if rows == nil then
				break
			end
			local found = marks.find(rows, comment.quote, comment.around)
			if found == nil then
				lost[comment.id] = true
				continue
			end
			local on = comment.id == active
			for _, segment in found.segments do
				painted[#painted + 1] = {
					row = segment.row - 1,
					col = segment.col,
					width = segment.width,
					color = if on then ACTIVE_COLOR else MARK_COLOR,
				}
			end
			if on and text ~= "" then
				local segments = found.segments
				local sides: { cells.Side } = {}
				for at = #segments, 1, -1 do
					local row = segments[at].row
					sides[#sides + 1] = { row = row - 1, stop = reach(rows[row]) }
				end
				bubble = {
					row = segments[#segments].row - 1,
					col = segments[1].col,
					rows = #rows,
					text = (store.clip(text, BUBBLE_CHARS)),
					number = number,
					sides = sides,
				}
			end
		end
	end
	if #painted == 0 then
		cells.clear(OWNER)
	else
		cells.paint(OWNER, painted, nil, bubble)
	end
	return lost
end

function marks.bubble(cx: WindowCx?, pane: number?, id: string?, text: string)
	if cx == nil or pane == nil or id == nil or text == "" then
		tern.css(BUBBLE_SHEET, "")
		return
	end
	local index: number? = nil
	local badge = ""
	for at, note in cx.session:annotations(pane) do
		if note.id == NOTE_PREFIX .. id then
			index = at - 1
			badge = note.badge or ""
		end
	end
	if index == nil then
		tern.css(BUBBLE_SHEET, "")
		return
	end
	local mark = `.sf-note-mark[data-note='{index}']`
	local last = `.tn-pane.on {mark}:not(:has(~ {mark}))`
	tern.css(
		BUBBLE_SHEET,
		`{last}::before\{content:{cells.quote(badge)};{cells.CHIP}left:9px;top:calc(100% + 14px)}\n`
			.. `{last}::after\{content:{cells.quote((store.clip(text, BUBBLE_CHARS)))};{cells.NOTE}`
			.. "left:0;top:calc(100% + 5px);max-width:380px;border-radius:3px 10px 10px 10px}\n"
			.. `.tn-pane.on {mark}\{background-color:var(--ws-comment-wash)}\n`
			.. ".tn-pane.on .sf-region.sf-main > .sf-notes{z-index:5}"
	)
end

function marks.gone(cx: WindowCx, comment: store.Comment): boolean
	local first = comment.ranges[1]
	if first == nil or cx.session:pane(comment.origin) == nil then
		return false
	end
	local tree = cx.session:surface(comment.origin, { root = first.node, depth = 1 })
	return type(tree) ~= "table" or tree.main == nil
end

local function ranges_of(cx: WindowCx, comment: store.Comment): { store.Range }
	if #comment.ranges > 0 then
		return comment.ranges
	end
	if #comment.nodes == 0 or not pick.holds(cx, comment) then
		return {}
	end
	return store.ranges(pick.ranges(cx, comment.origin, comment.nodes))
end

function marks.native(cx: WindowCx, comments: { store.Comment })
	local panes: { [number]: boolean } = {}
	for pane in noted do
		panes[pane] = true
	end
	for _, agent in cx.agents:list() do
		panes[agent.pane] = true
	end
	for _, comment in comments do
		if #comment.ranges > 0 or #comment.nodes > 0 then
			panes[comment.origin] = true
		end
	end
	for pane in panes do
		if cx.session:pane(pane) == nil then
			noted[pane] = nil
			continue
		end
		local drawn: { [string]: string } = {}
		for _, note in cx.session:annotations(pane) do
			drawn[note.id] = `{note.badge or ""}\0{note.title or ""}`
		end
		local wanted: { [string]: boolean } = {}
		for number, comment in store.for_target(cx, comments, pane) do
			if comment.origin ~= pane then
				continue
			end
			local ranges = ranges_of(cx, comment)
			if #ranges == 0 then
				continue
			end
			local id = NOTE_PREFIX .. comment.id
			local badge = tostring(number)
			local title = if string.find(comment.note, "%S") then (store.clip(comment.note, NOTE_TITLE_CHARS)) else "Comment"
			wanted[id] = true
			noted[pane] = true
			if drawn[id] ~= `{badge}\0{title}` then
				cx.session:annotate(pane, {
					id = id,
					ranges = ranges,
					tone = "warning",
					look = "highlight",
					badge = badge,
					title = title,
				})
			end
		end
		for id in drawn do
			if string.sub(id, 1, #NOTE_PREFIX) == NOTE_PREFIX and not wanted[id] then
				cx.session:unannotate(pane, id)
			end
		end
	end
end

return marks
