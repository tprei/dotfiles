--!strict
local markdown = require("./markdown")
local screen = require("../terminal/screen")

export type Seen = {
	below: number?,
	over: number?,
	texts: { string },
	above: number,
	held: { number },
	short: boolean,
}
export type Place = { top: number, progress: number? }
type Folds = { heads: { number }, short: number }
type Shown = { texts: { string }, rows: number, first: string, held: { number }, short: boolean }
type Search = {
	pane: number,
	at: number,
	page: number,
	short: boolean,
	done: (cx: WindowCx, seen: Seen?) -> (),
}

local SHEET = "ws-peek"
local LINE_PX = 16.5
local RANGE_PX = 1000000
local NODES = 6000
local DEPTH = 32
local CHARS = 64000
local DOCK_ROWS = 3
local PROMPT_ROWS = 14
local WRAP = 120
local TEXTS = 14
local MARK_TEXTS = 3
local MIN_NAME = 12
local SLACK = 2
local NONE: { ViewNode } = {}
local WATCH = [[
:root { timeline-scope: --ws-chat; }
.tn-pane.on .tv { scroll-timeline-name: --ws-chat; }
]]
local HOLD = WATCH
	.. `@keyframes ws-peek-run \{ from \{ transform: translateY(0px); } to \{ transform: translateY({RANGE_PX}px); } }\n`
	.. `@keyframes ws-peek-hold \{ from \{ translate: 0px 0px; } to \{ translate: 0px -{RANGE_PX}px; } }\n`
	.. `.tn-pane.on .tv-block \{ animation: ws-peek-run 1s linear both, ws-peek-hold 1s linear both;`
	.. `animation-timeline: --ws-chat, --ws-chat; animation-range: 0px {RANGE_PX}px, 0px {RANGE_PX}px;`

local peek = {}

local running: Search? = nil

local function transcript(node: ViewNode): (ViewNode?, number)
	local children = node.children or NONE
	for at, child in children do
		if child.role == "MultilineTextInput" then
			local main = children[at + 1]
			if child.states == nil or table.find(child.states, "readonly") == nil or main == nil then
				return nil, 0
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
	return nil, 0
end

local function prompt_rows(node: ViewNode): number?
	if node.role == "TextInput" then
		local total = 0
		for _, line in string.split(tostring(node.value or ""), "\n") do
			total += math.max(1, math.ceil((utf8.len(line) or #line) / WRAP))
		end
		return total
	end
	for _, child in node.children or NONE do
		local rows = prompt_rows(child)
		if rows then
			return rows
		end
	end
	return nil
end

local function has(node: ViewNode, state: string): boolean
	return node.states ~= nil and table.find(node.states, state) ~= nil
end

local function toggles(node: ViewNode): boolean
	return node.role == "Button" and (has(node, "collapsed") or has(node, "expanded"))
end

local function all_toggle(nodes: { ViewNode }): boolean
	for _, node in nodes do
		if not toggles(node) then
			return false
		end
	end
	return #nodes > 0
end

local function survey(node: ViewNode, out: Folds)
	local children = node.children or NONE
	for at, child in children do
		local inner = child.children or NONE
		if child.role ~= "Group" or not all_toggle(inner) then
			survey(child, out)
		elseif child.name == nil then
			for _, thought in inner do
				out.short += if has(thought, "collapsed") then 1 else -1
			end
		elseif #inner == 1 then
			local after = children[at + 1]
			local count = if after and after.role == "Button" then string.match(after.name or "", "^%+(%d+)$") else nil
			out.heads[#out.heads + 1] = tonumber(count or "0") or 0
		end
	end
end

local function from_end(list: { number }): { number }
	local out: { number } = {}
	for at = #list, 1, -1 do
		out[#out + 1] = list[at]
	end
	return out
end

local function labels(node: ViewNode, out: { string })
	if #out >= TEXTS then
		return
	elseif node.role == "Figure" then
		out[#out + 1] = markdown.DRAWING
		return
	elseif node.role == "Label" and node.value ~= nil then
		out[#out + 1] = tostring(node.value)
	elseif toggles(node) and node.name then
		local name = string.match(node.name, "^(.-), ") or ""
		out[#out + 1] = if #name >= MIN_NAME then name else node.name
	end
	for _, child in node.children or NONE do
		labels(child, out)
	end
end

local function look(cx: WindowCx, pane: number): Shown?
	local view = cx.session:view(pane, { nodes = NODES, depth = DEPTH, max_chars = CHARS })
	if type(view) ~= "table" then
		return nil
	end
	local main, grid = transcript(view)
	if main == nil then
		return nil
	end
	local texts: { string } = {}
	labels(main, texts)
	local folds: Folds = { heads = {}, short = 0 }
	survey(main, folds)
	local prompt = prompt_rows(view)
	return {
		texts = texts,
		rows = grid - (if prompt then DOCK_ROWS + math.min(prompt, PROMPT_ROWS) else 0),
		first = table.concat(texts, "\0", 1, math.min(MARK_TEXTS, #texts)),
		held = from_end(folds.heads),
		short = folds.short > 0,
	}
end

local function go(cx: WindowCx, s: Search, to: number)
	screen.scroll(cx, to - s.at, s.page)
	s.at = to
end

function peek.watch()
	tern.css(SHEET, WATCH)
end

function peek.stop(cx: WindowCx)
	local s = running
	running = nil
	if s then
		local focused = cx.session:focused()
		if focused == s.pane then
			go(cx, s, 0)
		elseif cx.session:pane(s.pane) then
			cx.layout:focus(s.pane)
			go(cx, s, 0)
			if focused then
				cx.layout:focus(focused)
			end
		end
	end
	tern.css(SHEET, "")
end

local function finish(cx: WindowCx, s: Search, seen: Seen?)
	peek.stop(cx)
	s.done(cx, seen)
end

local function next_turn(s: Search, run: (cx: WindowCx, shown: Shown) -> ())
	tern.timer(0, function(cx: WindowCx?)
		if cx == nil or running ~= s then
			return
		end
		local shown = if cx.session:focused() == s.pane then look(cx, s.pane) else nil
		if shown then
			run(cx, shown)
		else
			finish(cx, s, nil)
		end
	end)
end

local function hold(s: Search, held: (cx: WindowCx, shown: Shown) -> ())
	tern.css(SHEET, HOLD .. "animation-play-state: running, running; }")
	next_turn(s, function()
		tern.css(SHEET, HOLD .. "animation-play-state: running, paused; }")
		next_turn(s, held)
	end)
end

local function climb(cx: WindowCx, s: Search, crossing: Shown, above: number)
	go(cx, s, s.at - 1)
	next_turn(s, function(next: WindowCx, shown: Shown)
		if shown.first ~= crossing.first or above >= crossing.rows then
			finish(next, s, {
				below = nil,
				over = nil,
				texts = crossing.texts,
				above = above,
				held = {},
				short = s.short,
			})
		else
			climb(next, s, crossing, above + 1)
		end
	end)
end

function peek.find(cx: WindowCx, pane: number, place: Place, done: (cx: WindowCx, seen: Seen?) -> ())
	local start = look(cx, pane)
	local progress = place.progress
	if start == nil then
		peek.stop(cx)
		done(cx, nil)
		return
	end
	local below = if progress == nil
		then 0
		elseif progress > 0 then (place.top / progress - place.top) / LINE_PX
		else math.huge
	local far = 2 * start.rows + SLACK
	local short = start.short
	if below < far then
		peek.stop(cx)
		done(cx, {
			below = math.round(below),
			over = nil,
			texts = {},
			above = 0,
			held = start.held,
			short = short,
		})
		return
	elseif place.top < start.rows * LINE_PX then
		peek.stop(cx)
		done(cx, {
			below = nil,
			over = math.round(place.top / LINE_PX),
			texts = {},
			above = 0,
			held = {},
			short = short,
		})
		return
	end
	local rows = screen.rows(cx, pane)
	local s: Search = {
		pane = pane,
		at = 0,
		page = if rows then #rows else start.rows,
		short = short,
		done = done,
	}
	running = s
	hold(s, function(next: WindowCx)
		go(next, s, far)
		next_turn(s, function(there: WindowCx)
			go(there, s, start.rows)
			next_turn(s, function(back: WindowCx, crossing: Shown)
				climb(back, s, crossing, 0)
			end)
		end)
	end)
end

return peek
