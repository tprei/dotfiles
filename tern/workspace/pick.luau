--!strict

export type Picked = { origin: number, nodes: { string }, text: string, probe: string }
export type Mark = { origin: number, nodes: { string }, probe: string }

type Block = { id: string, tool: boolean }

type State = {
	pane: number,
	verb: string,
	blocks: { Block },
	labels: { string },
	index: { [string]: number },
	typed: string,
	ranging: boolean,
	anchor: number?,
	half: number,
	done: (cx: WindowCx, picked: Picked) -> (),
}

type StripModel = { verb: string, typed: string, hint: string }
type StripEvent = { key: string, ev: string, value: string, [string]: any }

local MOUNT = "ws-pick"
local SHEET = "pick"
local MARK_SHEET = "pick-marks"
local SCOPE = ".tn-pane.on"
local LETTERS = "asfhlqwertyiopzxcbnm"
local RANGE_KEY = "v"
local MAX_BLOCKS = 240
local MAX_NODES = 5000
local MAX_DEPTH = 64
local MAX_CHARS = 64000
local SCROLL_LINES = 3
local VIEW_NODES = 400
local VIEW_DEPTH = 16
local FALLBACK_ROWS = 24
local PROBE_CHARS = 48
local MIN_PROBE_BYTES = 12
local BLOCK_KINDS: { [string]: boolean } = { md = true, tool = true, ansi = true, code = true, diff = true }
local OUTPUT_KINDS: { [string]: boolean } = { ansi = true, code = true, diff = true }
local SCROLL: { [string]: { action: string, times: number, half: boolean? } } = {
	pgup = { action = "scroll_page_up", times = 1 },
	pgdn = { action = "scroll_page_down", times = 1 },
	up = { action = "scroll_line_up", times = SCROLL_LINES },
	down = { action = "scroll_line_down", times = SCROLL_LINES },
	half_up = { action = "scroll_line_up", times = 1, half = true },
	half_down = { action = "scroll_line_down", times = 1, half = true },
	top = { action = "scroll_top", times = 1 },
	bottom = { action = "scroll_bottom", times = 1 },
}

local BADGE_REPEATS = 16
local BADGE_CHIPS = "linear-gradient(#fabd2f 0 16px,transparent 16px) 0 152px / 100% 320px repeat-y"
local HOST_STYLE = "{position:relative}"
local BADGE_STYLE = "{position:absolute;top:-152px;bottom:0;right:100%;z-index:3;margin-right:3px;"
	.. "box-sizing:border-box;min-width:14px;padding:0 2px;overflow:hidden;"
	.. "background:"
	.. BADGE_CHIPS
	.. ",linear-gradient(transparent 152px,var(--warn) 152px) 100% 0 / 1px 100% no-repeat;"
	.. "color:#1d2021;font:700 11px/320px var(--mono);text-align:center;text-transform:uppercase;"
	.. "white-space:pre;pointer-events:none}"
local ANCHOR_STYLE = "{background:rgb(from var(--accent) r g b / 12%);"
	.. "box-shadow:0 0 0 4px rgb(from var(--accent) r g b / 12%);border-radius:2px}"
local ANCHOR_BADGE_STYLE = "{background:"
	.. BADGE_CHIPS
	.. ",linear-gradient(transparent 152px,var(--accent) 152px) 100% 0 / 2px 100% no-repeat}"
local MARK_STYLE = "{position:relative;background:rgb(168 106 244 / 9%);"
	.. "box-shadow:0 0 0 4px rgb(168 106 244 / 9%);border-radius:2px}"
local MARK_BADGE_STYLE = '{content:"";position:absolute;top:-1px;right:100%;z-index:2;width:18px;height:18px;'
	.. "margin-right:2px;background:url(bufo/bufo-left-a-comment.png) 50% 50% / contain no-repeat;pointer-events:none}"

local pick = {}

local active: State? = nil
local closers: { (cx: WindowCx) -> () } = {}

local function selector(id: string): string
	return SCOPE .. ' .sf[data-id="' .. string.gsub(id, '[\\"]', "\\%0") .. '"]'
end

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

local function read(cx: WindowCx, pane: number, root: string?, depth: number): TspNode?
	local tree = cx.session:surface(pane, { root = root, depth = depth, nodes = MAX_NODES, max_chars = MAX_CHARS })
	if type(tree) ~= "table" then
		return nil
	end
	return tree.main
end

local function gather(node: TspNode, found: { Block })
	if BLOCK_KINDS[node.k] then
		found[#found + 1] = { id = node.id, tool = node.k == "tool" }
		return
	end
	if node.c then
		for _, child in node.c do
			gather(child, found)
		end
	end
end

local function collect(cx: WindowCx, pane: number): { Block }
	local blocks: { Block } = {}
	local main = read(cx, pane, nil, 1)
	if main == nil or main.c == nil then
		return blocks
	end
	for at = #main.c, 1, -1 do
		if #blocks >= MAX_BLOCKS then
			break
		end
		local top = main.c[at]
		local found: { Block } = {}
		if top.k == "tool" then
			found[1] = { id = top.id, tool = true }
		elseif BLOCK_KINDS[top.k] then
			found[1] = { id = top.id, tool = false }
		elseif top.more ~= nil and top.more > 0 then
			local subtree = read(cx, pane, top.id, MAX_DEPTH)
			if subtree ~= nil then
				gather(subtree, found)
			end
		end
		for back = #found, 1, -1 do
			if #blocks < MAX_BLOCKS then
				blocks[#blocks + 1] = found[back]
			end
		end
	end
	return blocks
end

local function label_all(blocks: { Block }): { string }
	local order: { number } = {}
	for at, block in blocks do
		if not block.tool then
			order[#order + 1] = at
		end
	end
	for at, block in blocks do
		if block.tool then
			order[#order + 1] = at
		end
	end
	local pool = assign(#blocks)
	local labels: { string } = table.create(#blocks, "")
	for rank, at in order do
		labels[at] = pool[rank]
	end
	return labels
end

local function span_text(spans: any): string
	local parts: { string } = {}
	if type(spans) == "table" then
		for _, span in spans do
			if type(span) == "table" and type(span.t) == "string" then
				parts[#parts + 1] = span.t
			end
		end
	end
	return table.concat(parts)
end

local function own_text(node: TspNode): string
	local props = node.p
	if props == nil then
		return ""
	end
	if type(props.text) == "string" then
		return props.text
	end
	return span_text(props.spans)
end

local function outputs(node: TspNode, kinds: { [string]: boolean }, into: { string })
	if kinds[node.k] then
		local text = own_text(node)
		if text ~= "" then
			into[#into + 1] = text
		end
		return
	end
	if node.c then
		for _, child in node.c do
			outputs(child, kinds, into)
		end
	end
end

local function tool_text(node: TspNode): string
	local props = node.p or {}
	local parts: { string } = {}
	if type(props.command) == "string" then
		parts[1] = "$ " .. props.command
	elseif type(props.title) == "string" then
		parts[1] = if type(props.target) == "string" then props.title .. " " .. props.target else props.title
	end
	local found: { string } = {}
	outputs(node, OUTPUT_KINDS, found)
	if #found == 0 and node.c then
		for _, child in node.c do
			outputs(child, { text = true }, found)
		end
	end
	for _, text in found do
		parts[#parts + 1] = text
	end
	return table.concat(parts, "\n")
end

local function block_text(cx: WindowCx, pane: number, id: string): string
	local node = read(cx, pane, id, MAX_DEPTH)
	if node == nil then
		return ""
	end
	if node.k == "tool" then
		return tool_text(node)
	end
	return own_text(node)
end

local function sheet(state: State): string
	local hosts: { string } = {}
	local badges: { string } = {}
	local rules: { string } = {}
	local typed = #state.typed
	for at, block in state.blocks do
		local label = state.labels[at]
		if string.sub(label, 1, typed) == state.typed then
			local host = selector(block.id)
			hosts[#hosts + 1] = host
			badges[#badges + 1] = host .. "::before"
			local chips = table.concat(table.create(BADGE_REPEATS, string.sub(label, typed + 1)), "\\A ")
			rules[#rules + 1] = host .. '::before{content:"' .. chips .. '"}'
		end
	end
	if #hosts == 0 then
		return ""
	end
	local out: { string } = {
		table.concat(hosts, ",") .. HOST_STYLE,
		table.concat(badges, ",") .. BADGE_STYLE,
		table.concat(rules, "\n"),
	}
	local anchor = state.anchor
	if anchor ~= nil then
		local host = selector(state.blocks[anchor].id)
		out[#out + 1] = host .. ANCHOR_STYLE
		out[#out + 1] = host .. "::before" .. ANCHOR_BADGE_STYLE
	end
	return table.concat(out, "\n")
end

local function strip_model(state: State): StripModel
	local hint = "type a block's letters"
	if state.ranging then
		hint = if state.anchor == nil then "range: first block" else "range: last block"
	end
	return { verb = state.verb, typed = state.typed, hint = hint }
end

local function redraw(state: State)
	tern.css(SHEET, sheet(state))
	tern.ui.update(MOUNT, strip_model(state))
end

function pick.close()
	if active == nil then
		return
	end
	active = nil
	tern.css(SHEET, "")
	tern.ui.unmount(MOUNT)
end

local function choose(cx: WindowCx, state: State, hit: number)
	if state.ranging and state.anchor == nil then
		state.anchor = hit
		state.typed = ""
		redraw(state)
		return
	end
	local oldest = math.max(hit, state.anchor or hit)
	local newest = math.min(hit, state.anchor or hit)
	local with_tools = state.blocks[oldest].tool or state.blocks[newest].tool
	local nodes: { string } = {}
	local texts: { string } = {}
	for at = oldest, newest, -1 do
		local block = state.blocks[at]
		local text = if block.tool and not with_tools then "" else block_text(cx, state.pane, block.id)
		if string.find(text, "%S") ~= nil then
			nodes[#nodes + 1] = block.id
			texts[#texts + 1] = text
		end
	end
	pick.close()
	cx.layout:focus(state.pane)
	if #texts == 0 then
		cx:toast("info", "That block has no text")
		return
	end
	state.done(cx, {
		origin = state.pane,
		nodes = nodes,
		text = table.concat(texts, "\n\n"),
		probe = pick.probe(texts[1]),
	})
end

local function type_letter(cx: WindowCx, state: State, letter: string)
	if letter == RANGE_KEY then
		state.ranging = not state.ranging
		state.anchor = nil
		state.typed = ""
		redraw(state)
		return
	end
	local typed = state.typed .. letter
	local hit = state.index[typed]
	if hit ~= nil then
		choose(cx, state, hit)
		return
	end
	local live = false
	for _, label in state.labels do
		if string.sub(label, 1, #typed) == typed then
			live = true
			break
		end
	end
	state.typed = if live then typed else ""
	redraw(state)
end

local function terminal_rows(node: ViewNode): number?
	if node.role == "MultilineTextInput" and type(node.value) == "string" and node.states ~= nil then
		if table.find(node.states, "readonly") ~= nil then
			local _, breaks = string.gsub(node.value, "\n", "")
			return breaks + 1
		end
	end
	if node.children then
		for _, child in node.children do
			local rows = terminal_rows(child)
			if rows ~= nil then
				return rows
			end
		end
	end
	return nil
end

local function half_page(cx: WindowCx, pane: number): number
	local view = cx.session:view(pane, { nodes = VIEW_NODES, depth = VIEW_DEPTH })
	local rows = if type(view) == "table" then terminal_rows(view) else nil
	return math.max(1, (rows or FALLBACK_ROWS) // 2)
end

local function on_event(ev: StripEvent, cx: WindowCx)
	local state = active
	if state == nil then
		return
	end
	if ev.ev == "blur" then
		pick.close()
	elseif ev.ev == "key" and ev.value == "close" then
		pick.close()
		cx.layout:focus(state.pane)
	elseif ev.ev == "letter" then
		type_letter(cx, state, ev.value)
	elseif ev.ev == "key" and ev.value == "back" then
		if state.typed ~= "" then
			state.typed = ""
		elseif state.anchor ~= nil then
			state.anchor = nil
		else
			state.ranging = false
		end
		redraw(state)
	elseif ev.ev == "key" then
		local scroll = SCROLL[ev.value]
		if scroll ~= nil then
			local times = if scroll.half then state.half else scroll.times
			for _ = 1, times do
				cx:action(scroll.action)
			end
		end
	end
end

local function on_closed(reason: "dismissed" | "detached" | "failed", detail: string?, cx: WindowCx)
	active = nil
	tern.css(SHEET, "")
	if reason == "failed" then
		cx:toast("error", "Block picker failed", detail)
	end
end

function pick.exclusive(close: (cx: WindowCx) -> ())
	closers[#closers + 1] = close
end

function pick.open(cx: WindowCx, pane: number, verb: string, done: (cx: WindowCx, picked: Picked) -> ()): boolean
	pick.close()
	for _, close in closers do
		close(cx)
	end
	local blocks = collect(cx, pane)
	if #blocks == 0 then
		return false
	end
	local labels = label_all(blocks)
	local index: { [string]: number } = {}
	for at, label in labels do
		index[label] = at
	end
	local state: State = {
		pane = pane,
		verb = verb,
		blocks = blocks,
		labels = labels,
		index = index,
		typed = "",
		ranging = false,
		anchor = nil,
		half = half_page(cx, pane),
		done = done,
	}
	local spec: UiMount = {
		ui = "strip",
		slot = "overlay.modal",
		model = strip_model(state),
		event = on_event,
		closed = on_closed,
	}
	local failure: string? = nil
	local ok = xpcall(function()
		tern.ui.mount(MOUNT, spec)
	end, function(e)
		failure = tostring(e)
	end)
	if not ok then
		cx:toast("error", "Couldn't open the block picker", failure)
		return true
	end
	active = state
	tern.css(SHEET, sheet(state))
	tern.timer(0, function(_: WindowCx?)
		if active == state then
			tern.ui.update(MOUNT, strip_model(state))
		end
	end)
	return true
end

function pick.left(pane: number)
	local state = active
	if state ~= nil and state.pane ~= pane then
		pick.close()
	end
end

function pick.probe(text: string): string
	local cut = utf8.offset(text, PROBE_CHARS + 1)
	if cut then
		return string.sub(text, 1, cut - 1)
	end
	return text
end

function pick.holds(cx: WindowCx, mark: Mark): boolean
	local first = mark.nodes[1]
	local probe = mark.probe
	if first == nil or probe == "" then
		return false
	end
	local text = block_text(cx, mark.origin, first)
	return string.sub(text, 1, #probe) == probe and (#probe >= MIN_PROBE_BYTES or #text == #probe)
end

function pick.mark(cx: WindowCx, marks: { Mark })
	local focused = cx.session:focused()
	local hosts: { string } = {}
	local badges: { string } = {}
	for _, mark in marks do
		if mark.origin == focused and pick.holds(cx, mark) then
			for _, id in mark.nodes do
				hosts[#hosts + 1] = selector(id)
			end
			badges[#badges + 1] = selector(mark.nodes[1]) .. "::after"
		end
	end
	if #hosts == 0 then
		tern.css(MARK_SHEET, "")
		return
	end
	tern.css(MARK_SHEET, table.concat(hosts, ",") .. MARK_STYLE .. "\n" .. table.concat(badges, ",") .. MARK_BADGE_STYLE)
end

return pick
