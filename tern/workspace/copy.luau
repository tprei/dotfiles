--!strict
local notes = require("./notes")
local pick = require("./pick")

type Of = "source" | "drawn"
type Node = { id: string, text: string, of: Of }
type Pos = { node: number, pos: number }
type Model = { mode: "normal" | "visual" | "line" | "search", query: string, hint: string }
type StripEvent = { key: string, ev: string, value: string, [string]: any }
type Chord = { ctrl: boolean, alt: boolean, shift: boolean, key: string }

type State = {
	pane: number,
	nodes: { Node },
	at: Pos,
	anchor: Pos?,
	line: boolean,
	searching: boolean,
	query: string,
	last_query: string,
	hint: string,
	shown: string,
	selection_drawn: boolean,
}

local MOUNT = "ws-copy"
local CURSOR = "ws-copy-cursor"
local CURSOR_SHEET = [[
.tn-pane .sf-note-mark[data-tone="pending"] {
	background-color: color-mix(in srgb, var(--warning, #ffb347) 50%, transparent) !important;
	outline: 1.5px solid var(--warning, #ffb347);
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
local SCROLL_LINES = 3
local HALF_LINES = 12
local KINDS: { [string]: Of } = { md = "source", text = "drawn", code = "drawn" }
local SKIP_ROLES = { "omp.user.tools", "omp.turn", "omp.welcome", "omp.notice" }
local SHIFTED: { [string]: string } = {
	["4"] = "$",
	["6"] = "^",
	["["] = "{",
	["]"] = "}",
	["9"] = "(",
	["0"] = ")",
	["/"] = "?",
}
local ARROWS: { [string]: string } = { ArrowLeft = "h", ArrowRight = "l", ArrowUp = "k", ArrowDown = "j" }
local SCROLL: { [string]: { action: string, times: number } } = {
	["ctrl+e"] = { action = "scroll_line_down", times = SCROLL_LINES },
	["ctrl+y"] = { action = "scroll_line_up", times = SCROLL_LINES },
	["ctrl+d"] = { action = "scroll_line_down", times = HALF_LINES },
	["ctrl+u"] = { action = "scroll_line_up", times = HALF_LINES },
	["ctrl+f"] = { action = "scroll_page_down", times = 1 },
	["ctrl+b"] = { action = "scroll_page_up", times = 1 },
}

local copy = {}

local active: State? = nil

local function is_space(byte: number?): boolean
	return byte == 32 or byte == 9 or byte == 10 or byte == 13
end

local function next_char(text: string, pos: number): number?
	local at = utf8.offset(text, 2, pos + 1)
	if at == nil or at > #text then
		return nil
	end
	return at - 1
end

local function prev_char(text: string, pos: number): number?
	if pos <= 0 then
		return nil
	end
	local at = utf8.offset(text, -1, pos + 1)
	if at == nil then
		return nil
	end
	return at - 1
end

local function last_char(text: string): number
	return prev_char(text, #text) or 0
end

local function char_end(text: string, pos: number): number
	return next_char(text, pos) or #text
end

local function line_start(text: string, pos: number): number
	local at = pos
	while at > 0 and string.byte(text, at) ~= 10 do
		at -= 1
	end
	return at
end

local function line_end(text: string, pos: number): number
	local newline = string.find(text, "\n", pos + 1, true)
	if newline == nil then
		return #text
	end
	return newline - 1
end

local function line_last(text: string, pos: number): number
	local from = line_start(text, pos)
	local to = line_end(text, pos)
	if to <= from then
		return from
	end
	return prev_char(text, to) or from
end

local function column(text: string, pos: number): number
	local from = line_start(text, pos)
	if pos <= from then
		return 0
	end
	return utf8.len(text, from + 1, pos) or 0
end

local function place(text: string, from: number, col: number): number
	local to = line_end(text, from)
	if to <= from then
		return from
	end
	local at = utf8.offset(text, col + 1, from + 1)
	if at == nil or at > to then
		return prev_char(text, to) or from
	end
	return at - 1
end

local function first_word(text: string): number
	local at = 1
	while at <= #text and is_space(string.byte(text, at)) do
		at += 1
	end
	if at > #text then
		return 0
	end
	return at - 1
end

local function skipped(role: any): boolean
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
	local of = KINDS[node.k]
	if of ~= nil and props ~= nil then
		local text = props.text
		if type(text) == "string" and string.find(text, "%S") ~= nil then
			found[#found + 1] = { id = node.id, text = text, of = of }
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

local function mode_of(state: State): "normal" | "visual" | "line" | "search"
	if state.searching then
		return "search"
	elseif state.anchor == nil then
		return "normal"
	elseif state.line then
		return "line"
	end
	return "visual"
end

local function model_of(state: State): Model
	return { mode = mode_of(state), query = state.query, hint = state.hint }
end

local function shown_key(model: Model): string
	return model.mode .. "\0" .. model.query .. "\0" .. model.hint
end

local function ordered(a: Pos, b: Pos): (Pos, Pos)
	if a.node < b.node or (a.node == b.node and a.pos <= b.pos) then
		return a, b
	end
	return b, a
end

local function span(state: State): { notes.Range }
	local first, last = ordered(state.anchor or state.at, state.at)
	local whole = state.anchor == nil or state.line
	local ranges: { notes.Range } = {}
	for at = first.node, last.node do
		local node = state.nodes[at]
		local from = 0
		local to = #node.text
		if at == first.node then
			from = if whole then line_start(node.text, first.pos) else first.pos
		end
		if at == last.node then
			to = if whole then line_end(node.text, last.pos) else char_end(node.text, last.pos)
		end
		if to > from then
			ranges[#ranges + 1] = { node = node.id, from = from, to = to, of = node.of }
		end
	end
	return ranges
end

local function span_text(state: State, ranges: { notes.Range }): string
	local by_id: { [string]: string } = {}
	for _, node in state.nodes do
		by_id[node.id] = node.text
	end
	local parts: { string } = {}
	for _, range in ranges do
		parts[#parts + 1] = string.sub(by_id[range.node], range.from + 1, range.to)
	end
	return table.concat(parts, "\n\n")
end

local function draw(cx: WindowCx, state: State)
	local node = state.nodes[state.at.node]
	local from = state.at.pos
	if from >= #node.text then
		from = last_char(node.text)
	end
	local at = { { node = node.id, from = from, to = char_end(node.text, from), of = node.of } }
	cx.session:annotate(state.pane, { id = CURSOR, ranges = at, tone = "pending", look = "underline" })
	local ranges = if state.anchor == nil then {} else span(state)
	if #ranges > 0 then
		cx.session:annotate(state.pane, { id = SELECTION, ranges = ranges, tone = "info", look = "highlight" })
		state.selection_drawn = true
	elseif state.selection_drawn then
		cx.session:unannotate(state.pane, SELECTION)
		state.selection_drawn = false
	end
	local model = model_of(state)
	local key = shown_key(model)
	if key ~= state.shown then
		state.shown = key
		tern.ui.update(MOUNT, model)
	end
end

local function clear(cx: WindowCx, pane: number)
	if cx.session:pane(pane) ~= nil then
		cx.session:unannotate(pane, CURSOR)
		cx.session:unannotate(pane, SELECTION)
	end
end

function copy.close(cx: WindowCx?)
	local state = active
	if state == nil then
		return
	end
	active = nil
	tern.ui.unmount(MOUNT)
	tern.css(CURSOR, "")
	if cx ~= nil then
		clear(cx, state.pane)
		if cx.session:pane(state.pane) ~= nil then
			cx.layout:focus(state.pane)
		end
	end
end

local function step(state: State, forward: boolean)
	local at = state.at
	local text = state.nodes[at.node].text
	if forward then
		local to = next_char(text, at.pos)
		if to ~= nil then
			at.pos = to
		elseif at.node < #state.nodes then
			at.node += 1
			at.pos = 0
		end
	else
		local to = prev_char(text, at.pos)
		if to ~= nil then
			at.pos = to
		elseif at.node > 1 then
			at.node -= 1
			at.pos = last_char(state.nodes[at.node].text)
		end
	end
end

local function word_forward(state: State)
	local at = state.at
	local text = state.nodes[at.node].text
	local i = at.pos + 1
	while i <= #text and not is_space(string.byte(text, i)) do
		i += 1
	end
	while i <= #text and is_space(string.byte(text, i)) do
		i += 1
	end
	if i <= #text then
		at.pos = i - 1
	elseif at.node < #state.nodes then
		at.node += 1
		at.pos = first_word(state.nodes[at.node].text)
	else
		at.pos = last_char(text)
	end
end

local function word_start(text: string, before: number): number
	local i = before
	while i >= 1 and is_space(string.byte(text, i)) do
		i -= 1
	end
	while i >= 1 and not is_space(string.byte(text, i)) do
		i -= 1
	end
	return i
end

local function word_back(state: State)
	local at = state.at
	local text = state.nodes[at.node].text
	local i = at.pos
	while i >= 1 and is_space(string.byte(text, i)) do
		i -= 1
	end
	if i < 1 then
		if at.node > 1 then
			at.node -= 1
			local previous = state.nodes[at.node].text
			at.pos = word_start(previous, #previous)
		else
			at.pos = 0
		end
		return
	end
	at.pos = word_start(text, i)
end

local function word_end(state: State)
	local at = state.at
	local text = state.nodes[at.node].text
	local i = char_end(text, at.pos) + 1
	while i <= #text and is_space(string.byte(text, i)) do
		i += 1
	end
	if i > #text then
		if at.node >= #state.nodes then
			at.pos = last_char(text)
			return
		end
		at.node += 1
		text = state.nodes[at.node].text
		i = first_word(text) + 1
	end
	while i < #text and not is_space(string.byte(text, i + 1)) do
		i += 1
	end
	at.pos = prev_char(text, i) or 0
end

local function line_down(state: State)
	local at = state.at
	local text = state.nodes[at.node].text
	local col = column(text, at.pos)
	local to = line_end(text, at.pos)
	if to < #text then
		at.pos = place(text, to + 1, col)
	elseif at.node < #state.nodes then
		at.node += 1
		at.pos = place(state.nodes[at.node].text, 0, col)
	end
end

local function line_up(state: State)
	local at = state.at
	local text = state.nodes[at.node].text
	local col = column(text, at.pos)
	local from = line_start(text, at.pos)
	if from > 0 then
		at.pos = place(text, line_start(text, from - 1), col)
	elseif at.node > 1 then
		at.node -= 1
		local previous = state.nodes[at.node].text
		at.pos = place(previous, line_start(previous, #previous), col)
	end
end

local function sentence_starts(text: string): { number }
	local starts: { number } = { 0 }
	local from = 1
	while true do
		local _, stop = string.find(text, "[%.%?!\n]%s+", from)
		if stop == nil then
			break
		end
		if stop < #text then
			starts[#starts + 1] = stop
		end
		from = stop + 1
	end
	return starts
end

local function sentence(state: State, forward: boolean)
	local at = state.at
	local starts = sentence_starts(state.nodes[at.node].text)
	if forward then
		for _, start in starts do
			if start > at.pos then
				at.pos = start
				return
			end
		end
		if at.node < #state.nodes then
			at.node += 1
			at.pos = 0
		end
		return
	end
	for index = #starts, 1, -1 do
		if starts[index] < at.pos then
			at.pos = starts[index]
			return
		end
	end
	if at.node > 1 then
		at.node -= 1
		local previous = sentence_starts(state.nodes[at.node].text)
		at.pos = previous[#previous]
	end
end

local function find_in(text: string, needle: string, from: number): number?
	local hit = string.find(string.lower(text), needle, from, true)
	if hit == nil then
		return nil
	end
	return hit - 1
end

local function find_last(text: string, needle: string, before: number): number?
	local lowered = string.lower(text)
	local found: number? = nil
	local from = 1
	while true do
		local hit = string.find(lowered, needle, from, true)
		if hit == nil or hit - 1 >= before then
			return found
		end
		found = hit - 1
		from = hit + 1
	end
end

local function search(state: State, forward: boolean): boolean
	local needle = string.lower(state.last_query)
	if needle == "" then
		return false
	end
	local count = #state.nodes
	local at = state.at
	if forward then
		local hit = find_in(state.nodes[at.node].text, needle, at.pos + 2)
		if hit ~= nil then
			at.pos = hit
			return true
		end
		for offset = 1, count do
			local index = ((at.node - 1 + offset) % count) + 1
			hit = find_in(state.nodes[index].text, needle, 1)
			if hit ~= nil and (index ~= at.node or hit ~= at.pos) then
				at.node = index
				at.pos = hit
				return true
			end
		end
		return false
	end
	local hit = find_last(state.nodes[at.node].text, needle, at.pos)
	if hit ~= nil then
		at.pos = hit
		return true
	end
	for offset = 1, count do
		local index = ((at.node - 1 - offset) % count) + 1
		local text = state.nodes[index].text
		hit = find_last(text, needle, #text + 1)
		if hit ~= nil and (index ~= at.node or hit ~= at.pos) then
			at.node = index
			at.pos = hit
			return true
		end
	end
	return false
end

local MOVES: { [string]: (state: State) -> () } = {
	h = function(state: State)
		step(state, false)
	end,
	l = function(state: State)
		step(state, true)
	end,
	w = word_forward,
	b = word_back,
	e = word_end,
	j = line_down,
	k = line_up,
	["0"] = function(state: State)
		state.at.pos = line_start(state.nodes[state.at.node].text, state.at.pos)
	end,
	["^"] = function(state: State)
		state.at.pos = line_start(state.nodes[state.at.node].text, state.at.pos)
	end,
	["$"] = function(state: State)
		state.at.pos = line_last(state.nodes[state.at.node].text, state.at.pos)
	end,
	["}"] = function(state: State)
		if state.at.node < #state.nodes then
			state.at.node += 1
			state.at.pos = 0
		end
	end,
	["{"] = function(state: State)
		if state.at.pos > 0 then
			state.at.pos = 0
		elseif state.at.node > 1 then
			state.at.node -= 1
		end
	end,
	g = function(state: State)
		state.at.node = 1
		state.at.pos = 0
	end,
	G = function(state: State)
		state.at.node = #state.nodes
		state.at.pos = 0
	end,
	[")"] = function(state: State)
		sentence(state, true)
	end,
	["("] = function(state: State)
		sentence(state, false)
	end,
	n = function(state: State)
		if not search(state, true) then
			state.hint = "No match"
		end
	end,
	N = function(state: State)
		if not search(state, false) then
			state.hint = "No match"
		end
	end,
}

local function parse(value: string): Chord
	local chord: Chord = { ctrl = false, alt = false, shift = false, key = value }
	for _, name in { "ctrl", "alt", "shift" } do
		local prefix = name .. "+"
		if #chord.key > #prefix and string.sub(chord.key, 1, #prefix) == prefix then
			chord.key = string.sub(chord.key, #prefix + 1)
			if name == "ctrl" then
				chord.ctrl = true
			elseif name == "alt" then
				chord.alt = true
			else
				chord.shift = true
			end
		end
	end
	return chord
end

local function typed(chord: Chord): string?
	if chord.ctrl or chord.alt or utf8.len(chord.key) ~= 1 then
		return nil
	end
	if chord.shift and string.match(chord.key, "^%a$") ~= nil then
		return string.upper(chord.key)
	end
	if chord.shift then
		return SHIFTED[chord.key] or chord.key
	end
	return chord.key
end

local function command_of(chord: Chord): string
	local arrow = ARROWS[chord.key]
	if arrow ~= nil then
		return arrow
	end
	local char = typed(chord)
	if char ~= nil then
		return char
	end
	if chord.ctrl and #chord.key == 1 then
		return "ctrl+" .. string.lower(chord.key)
	end
	return chord.key
end

local function selected(state: State): ({ notes.Range }, string)
	local ranges = span(state)
	while #ranges > MAX_RANGES do
		table.remove(ranges)
	end
	return ranges, span_text(state, ranges)
end

local function search_key(cx: WindowCx, state: State, chord: Chord)
	local char = typed(chord)
	if chord.key == "Escape" then
		state.searching = false
		state.query = ""
	elseif chord.key == "Enter" then
		state.searching = false
		state.last_query = state.query
		state.query = ""
		if not search(state, true) then
			state.hint = "No match"
		end
	elseif chord.key == "Backspace" then
		local cut = utf8.offset(state.query, -1)
		state.query = if cut == nil then "" else string.sub(state.query, 1, cut - 1)
	elseif char ~= nil then
		state.query ..= char
	else
		return
	end
	draw(cx, state)
end

local function on_key(cx: WindowCx, state: State, value: string)
	local chord = parse(value)
	state.hint = ""
	if state.searching then
		search_key(cx, state, chord)
		return
	end
	local command = command_of(chord)
	local scroll = SCROLL[command]
	local move = MOVES[command]
	if scroll ~= nil then
		for _ = 1, scroll.times do
			cx:action(scroll.action)
		end
	elseif move ~= nil then
		local node, pos = state.at.node, state.at.pos
		move(state)
		local anchor = state.anchor
		if anchor ~= nil and math.abs(anchor.node - state.at.node) + 1 > MAX_RANGES then
			state.at.node, state.at.pos = node, pos
			state.hint = "Selection is limited to 16 blocks"
		end
		draw(cx, state)
	elseif command == "v" or command == "V" then
		local line = command == "V"
		if state.anchor ~= nil and state.line == line then
			state.anchor = nil
		else
			state.anchor = state.anchor or { node = state.at.node, pos = state.at.pos }
			state.line = line
		end
		draw(cx, state)
	elseif command == "/" then
		state.searching = true
		state.query = ""
		draw(cx, state)
	elseif command == "y" or command == "Enter" then
		local _, text = selected(state)
		copy.close(cx)
		cx:copy(text)
		cx:toast("success", "Copied", tostring(utf8.len(text) or #text) .. " characters")
	elseif command == "c" then
		local ranges, text = selected(state)
		local pane = state.pane
		copy.close(cx)
		notes.comment_on(cx, { origin = pane, text = text, ranges = ranges })
	elseif command == "Escape" then
		if state.anchor ~= nil then
			state.anchor = nil
			draw(cx, state)
		else
			copy.close(cx)
		end
	elseif command == "q" then
		copy.close(cx)
	end
end

local function on_event(ev: StripEvent, cx: WindowCx)
	local state = active
	if state == nil then
		return
	end
	if ev.ev == "key" then
		on_key(cx, state, ev.value)
	elseif ev.ev == "blur" then
		active = nil
		tern.ui.unmount(MOUNT)
		tern.css(CURSOR, "")
		clear(cx, state.pane)
	end
end

local function on_closed(reason: "dismissed" | "detached" | "failed", detail: string?, cx: WindowCx)
	local state = active
	active = nil
	tern.css(CURSOR, "")
	if state ~= nil then
		clear(cx, state.pane)
	end
	if reason == "failed" then
		cx:toast("error", "Copy mode failed", detail)
	end
end

local function start_of(cx: WindowCx, pane: number, nodes: { Node }): Pos
	local selection = cx.session:selection(pane)
	local source = if selection == nil then nil else selection.source
	local first = if source == nil then nil else source.ranges[1]
	if first ~= nil then
		for index, node in nodes do
			if node.id == first.node and first.from < #node.text then
				return { node = index, pos = first.from }
			end
		end
	end
	return { node = #nodes, pos = 0 }
end

local function start(cx: WindowCx)
	pick.close()
	notes.leave(cx)
	local pane = cx.session:focused()
	local nodes = if pane == nil then nil else collect(cx, pane)
	if pane == nil or nodes == nil then
		cx:toast("info", "Copy mode needs a chat or a block with text")
		return
	end
	if #nodes == 0 then
		cx:toast("info", "Nothing to copy here yet")
		return
	end
	local state: State = {
		pane = pane,
		nodes = nodes,
		at = start_of(cx, pane, nodes),
		anchor = nil,
		line = false,
		searching = false,
		query = "",
		last_query = "",
		hint = "",
		shown = "",
		selection_drawn = false,
	}
	state.shown = shown_key(model_of(state))
	local failure: string? = nil
	local ok = xpcall(function()
		tern.css(CURSOR, CURSOR_SHEET)
		tern.ui.mount(MOUNT, {
			ui = "copy",
			slot = "statusbar.widget",
			model = model_of(state),
			event = on_event,
			closed = on_closed,
		})
	end, function(e)
		failure = tostring(e)
	end)
	if not ok then
		cx:toast("error", "Couldn't start copy mode", failure)
		return
	end
	active = state
	draw(cx, state)
end

function copy.open(cx: WindowCx)
	if active == nil then
		start(cx)
		return
	end
	copy.close(cx)
	tern.timer(0, function(next: WindowCx?)
		if next ~= nil and active == nil then
			start(next)
		end
	end)
end

pick.exclusive(function(cx: WindowCx)
	copy.close(cx)
end)

tern.command({
	id = "copy_mode",
	title = "Copy text with the keyboard",
	icon = "workspace-rail",
	run = copy.open,
})

return copy
