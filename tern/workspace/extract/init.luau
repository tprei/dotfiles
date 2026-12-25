--!strict
local panel = require("./panel/window")
local scan = require("./extract/scan")
local search = require("./extract/search")
local hints = require("./extract/hints")
local types = require("./extract/types")

local extract = {}

type Entry = { text: string, special: scan.Kind?, word: boolean, line: boolean }
type Session = {
	origin: number,
	scope: "pane" | "tab",
	panes: { number },
	pane_at: number,
	lines: { string },
	line_at: number,
	entries: { Entry },
	texts: { string },
	folded: { string },
	at: { [string]: number },
	counts: { [string]: number },
	query: string,
	filter: string,
	matches: { number },
	totals: { [string]: number },
	selected: number,
	first: number,
	loading: boolean,
}

local MAX_LINES = 2000
local MAX_CHARS = 64000
local MAX_LINE_BYTES = 8192
local MAX_SHOWN_BYTES = 512
local SLICE_SECONDS = 0.012
local TOAST_CHARS = 72
local HEIGHT = 440
local CHROME = 160
local ROW = 28
local CAPS: { [string]: number } = { special = 2000, word = 4000, line = 4000 }
local RANK: { [string]: number } = { url = 1, path = 2, hash = 3, quote = 4 }
local WANT: scan.Want = { url = true, path = true, hash = true, quote = true, word = true, line = true }
local FILTERS: { { id: string, label: string } } = {
	{ id = "all", label = "All" },
	{ id = "word", label = "Words" },
	{ id = "path", label = "Paths" },
	{ id = "url", label = "URLs" },
	{ id = "quote", label = "Quotes" },
	{ id = "hash", label = "Hashes" },
	{ id = "line", label = "Lines" },
}
local WSL_PATH = 'case $1 in "~") wslpath -w "$HOME";; "~/"*) wslpath -w "$HOME/${1#??}";; *) wslpath -w "$1";; esac'

local session: Session? = nil

local function bounded(text: string, bytes: number): string
	if #text <= bytes then
		return text
	end
	local cut = bytes
	while cut > 0 and bit32.band(string.byte(text, cut + 1), 0xC0) == 0x80 do
		cut -= 1
	end
	return string.sub(text, 1, cut)
end

local function clip(text: string): string
	local cut = utf8.offset(text, TOAST_CHARS + 1)
	if cut then
		return string.sub(text, 1, cut - 1) .. "…"
	end
	return text
end

local function belongs(entry: Entry, filter: string): boolean
	if filter == "all" then
		return entry.special ~= nil
	elseif filter == "word" then
		return entry.word
	elseif filter == "line" then
		return entry.line
	end
	return entry.special == filter
end

local function group_of(kind: scan.Kind): string
	return if kind == "word" or kind == "line" then kind else "special"
end

local function add(state: Session, kind: scan.Kind, text: string)
	local at = state.at[text]
	local entry: Entry? = if at then state.entries[at] else nil
	local group = group_of(kind)
	local fresh = entry == nil
		or (group == "word" and not entry.word)
		or (group == "line" and not entry.line)
		or (group == "special" and entry.special == nil)
	if fresh then
		if state.counts[group] >= CAPS[group] then
			return
		end
		state.counts[group] += 1
	end
	if entry == nil then
		local made: Entry = { text = text, special = nil, word = false, line = false }
		local index = #state.entries + 1
		state.entries[index] = made
		state.texts[index] = text
		state.folded[index] = string.lower(text)
		state.at[text] = index
		entry = made
	end
	local held = entry :: Entry
	if kind == "word" then
		held.word = true
	elseif kind == "line" then
		held.line = true
	elseif held.special == nil or RANK[kind] < RANK[held.special] then
		held.special = kind
	end
end

local function take(state: Session, raw: string)
	local line = bounded(raw, MAX_LINE_BYTES)
	for _, token in scan.tokens(line, WANT) do
		local text = token.text
		if token.kind == "path" then
			local position = string.match(line, "^:%d+:%d+", token.to + 1) or string.match(line, "^:%d+", token.to + 1)
			if position then
				text ..= position
			end
		end
		add(state, token.kind, text)
	end
end

local function rows_of(p: panel.Panel): number
	return math.max(1, math.floor(((p.place.h or HEIGHT) - CHROME) / ROW))
end

local function search_again(state: Session)
	local totals: { [string]: number } = {}
	for _, filter in FILTERS do
		totals[filter.id] = 0
	end
	local matches: { number } = {}
	for _, index in search.rank(state.texts, state.folded, search.terms(state.query)) do
		local entry = state.entries[index]
		if entry.special then
			totals.all += 1
			totals[entry.special] += 1
		end
		if entry.word then
			totals.word += 1
		end
		if entry.line then
			totals.line += 1
		end
		if belongs(entry, state.filter) then
			matches[#matches + 1] = index
		end
	end
	state.matches = matches
	state.totals = totals
end

local function shown_kind(entry: Entry, filter: string): string
	if filter == "word" or filter == "line" then
		return filter
	end
	return entry.special or "word"
end

local function body_of(state: Session, rows: number): types.Body
	local total = #state.matches
	state.selected = math.clamp(state.selected, 1, math.max(1, total))
	state.first = math.clamp(state.first, math.max(1, state.selected - rows + 1), state.selected)
	state.first = math.min(state.first, math.max(1, total - rows + 1))
	local terms = search.terms(state.query)
	local items: { types.Item } = {}
	for at = state.first, math.min(total, state.first + rows - 1) do
		local index = state.matches[at]
		local entry = state.entries[index]
		local text = bounded(entry.text, MAX_SHOWN_BYTES)
		local hits: { number } = {}
		for _, offset in search.hits(entry.text, state.folded[index], terms) do
			if offset < #text then
				hits[#hits + 1] = offset
			end
		end
		items[#items + 1] = { text = text, kind = shown_kind(entry, state.filter), hits = hits }
	end
	local filters: { types.Filter } = {}
	for at, filter in FILTERS do
		filters[at] = { id = filter.id, label = filter.label, count = state.totals[filter.id] }
	end
	local problem: string? = nil
	if not state.loading and #state.entries == 0 then
		problem = if state.scope == "pane" then "Nothing to extract in this pane" else "Nothing to extract in this tab"
	end
	return {
		query = state.query,
		filter = state.filter,
		filters = filters,
		scope = state.scope,
		items = items,
		first = state.first,
		total = total,
		selected = state.selected,
		loading = state.loading,
		problem = problem,
	}
end

local shown: panel.Panel

local function push(state: Session)
	panel.update(shown, body_of(state, rows_of(shown)))
end

local function next_pane(cx: WindowCx, state: Session): boolean
	state.pane_at += 1
	local pane = state.panes[state.pane_at]
	if pane == nil then
		return false
	end
	local read = cx.session:read(pane, { lines = MAX_LINES, max_chars = MAX_CHARS })
	state.lines = if type(read) == "table" and (read.kind == "terminal" or read.kind == "agent") then read.lines else {}
	state.line_at = #state.lines
	return true
end

local function load_slice(cx: WindowCx, state: Session)
	local started = os.clock()
	while os.clock() - started < SLICE_SECONDS do
		if state.line_at >= 1 then
			take(state, state.lines[state.line_at])
			state.line_at -= 1
		elseif not next_pane(cx, state) then
			state.loading = false
			break
		end
	end
end

local function reveal(state: Session)
	local held = state.matches[state.selected]
	local moved = state.selected > 1
	search_again(state)
	if moved and held then
		state.selected = table.find(state.matches, held) or state.selected
	end
end

local function continue(state: Session)
	tern.timer(0, function(cx: WindowCx?)
		if cx == nil or session ~= state then
			return
		end
		load_slice(cx, state)
		reveal(state)
		push(state)
		if state.loading then
			continue(state)
		end
	end)
end

local function panes_of(cx: WindowCx, origin: number, scope: "pane" | "tab"): { number }
	local panes: { number } = { origin }
	if scope == "pane" then
		return panes
	end
	local tab = cx.session:tab_of(origin)
	for _, pane in cx.session:panes() do
		local text = pane.kind == "terminal" or pane.kind == "agent"
		if text and pane.pane ~= origin and pane.tab == tab and pane.parked ~= true then
			panes[#panes + 1] = pane.pane
		end
	end
	return panes
end

local function collect(cx: WindowCx, origin: number, scope: "pane" | "tab", query: string, filter: string): Session
	local state: Session = {
		origin = origin,
		scope = scope,
		panes = panes_of(cx, origin, scope),
		pane_at = 0,
		lines = {},
		line_at = 0,
		entries = {},
		texts = {},
		folded = {},
		at = {},
		counts = { special = 0, word = 0, line = 0 },
		query = query,
		filter = filter,
		matches = {},
		totals = {},
		selected = 1,
		first = 1,
		loading = true,
	}
	session = state
	load_slice(cx, state)
	search_again(state)
	if state.loading then
		continue(state)
	end
	return state
end

local function open_list(cx: WindowCx, pane: PaneInfo)
	local state = collect(cx, pane.pane, "tab", "", "all")
	panel.open(shown, cx, body_of(state, rows_of(shown)), true)
end

local function letters(cx: WindowCx, pane: PaneInfo): boolean
	if not hints.start(cx, pane, open_list) then
		return false
	end
	panel.close(shown, cx)
	return true
end

local function origin_pane(cx: WindowCx, state: Session): PaneInfo?
	local pane = cx.session:pane(state.origin)
	if pane == nil then
		cx:toast("info", "That terminal is closed")
	end
	return pane
end

local function focus_origin(cx: WindowCx, state: Session): PaneInfo?
	local pane = origin_pane(cx, state)
	if pane then
		panel.close(shown, cx)
		cx.layout:focus(pane.pane)
	end
	return pane
end

local function is_url(text: string): boolean
	return string.find(text, "^%a[%w+.-]*://%S+$") ~= nil
end

local function split_position(text: string): (string, string?)
	local path, line = string.match(text, "^(.-):(%d+):%d+$")
	if path == nil then
		path, line = string.match(text, "^(.-):(%d+)$")
	end
	if path and line then
		return path, line
	end
	return text, nil
end

local function is_path(text: string): boolean
	local path = split_position(text)
	if string.find(path, "%s") ~= nil then
		return false
	end
	return string.find(path, "/", 1, true) ~= nil or string.find(path, "%.%w+$") ~= nil
end

local function absolute(path: string, cwd: string?): string
	local first = string.sub(path, 1, 1)
	if first == "/" or first == "~" or cwd == nil or cwd == "" then
		return path
	end
	return (string.gsub(cwd, "/$", "")) .. "/" .. (string.gsub(path, "^%./", ""))
end

local function in_wsl(cx: WindowCx, cwd: string?): boolean
	return tern.runtime.os == "windows"
		and cx.hosts:current().kind == "local"
		and cwd ~= nil
		and string.sub(cwd, 1, 1) == "/"
		and string.sub(cwd, 1, 2) ~= "//"
end

local function open_path(cx: WindowCx, pane: PaneInfo, text: string)
	local path, line = split_position(text)
	local target = absolute(path, pane.cwd)
	local suffix = if line then ":" .. line else ""
	if not in_wsl(cx, pane.cwd) then
		cx:open(target .. suffix)
		return
	end
	tern.process.run({ "wsl.exe", "-e", "sh", "-c", WSL_PATH, "sh", target }, function(result: ProcessResult, later: WindowCx?)
		if later == nil then
			return
		end
		if result.status ~= 0 then
			later:toast("error", "Couldn't find the path in WSL", result.stderr)
			return
		end
		later.layout:focus(pane.pane)
		later:open((string.gsub(result.stdout, "%s+$", "")) .. suffix)
	end)
end

local function open(cx: WindowCx, state: Session, text: string)
	local host, path = string.match(text, "^git@([^:]+):(.+)$")
	local url: string? = if is_url(text) then text elseif host and path then `https://{host}/{path}` else nil
	if url == nil and not is_path(text) then
		cx:toast("info", "Not a URL or a path", clip(text))
		return
	end
	local pane = focus_origin(cx, state)
	if pane == nil then
		return
	end
	if url then
		cx:open(url)
	else
		open_path(cx, pane, text)
	end
end

local function quoted(word: string): string
	return "'" .. (string.gsub(word, "'", "'\\''")) .. "'"
end

local function edit(cx: WindowCx, state: Session, text: string)
	if is_url(text) or not is_path(text) then
		cx:toast("info", "Not a path", clip(text))
		return
	end
	local pane = focus_origin(cx, state)
	if pane == nil then
		return
	end
	local path, line = split_position(text)
	local target = absolute(path, pane.cwd)
	local word = if string.sub(target, 1, 2) == "~/"
		then "~/" .. quoted(quoted(string.sub(target, 3)))
		else quoted(quoted(target))
	local command = "eval ${EDITOR:-nvim} " .. (if line then "+" .. line .. " " else "") .. word
	local cwd = pane.cwd
	if cwd ~= nil and in_wsl(cx, cwd) then
		cx.layout:new_tab({ command = `cd {quoted(cwd)} && {command}` })
	else
		cx.layout:new_tab({ cwd = if cwd ~= "" then cwd else nil, command = command })
	end
end

local function chosen(state: Session): string?
	local index = state.matches[state.selected]
	return if index then state.entries[index].text else nil
end

local function act(cx: WindowCx, state: Session, action: string)
	local text = chosen(state)
	if text == nil then
		return
	end
	if action == "copy" then
		cx:copy(text)
		cx:toast("success", "Copied", clip(text))
		panel.close(shown, cx)
	elseif action == "insert" then
		local pane = origin_pane(cx, state)
		if pane == nil then
			return
		end
		if pane.exited ~= nil then
			cx:toast("info", "The program in that terminal has ended")
			return
		end
		panel.close(shown, cx)
		cx.layout:focus(pane.pane)
		cx:run(pane.pane, text)
	elseif action == "open" then
		open(cx, state, text)
	else
		edit(cx, state, text)
	end
end

local function move(state: Session, by: number, wrap: boolean)
	local total = #state.matches
	if total == 0 then
		return
	end
	local next = state.selected + by
	state.selected = if wrap then (next - 1) % total + 1 else math.clamp(next, 1, total)
end

local function narrow(state: Session, query: string, filter: string)
	state.query = query
	state.filter = filter
	state.selected = 1
	state.first = 1
	search_again(state)
end

local function cycled(filter: string): string
	for at, entry in FILTERS do
		if entry.id == filter then
			return FILTERS[at % #FILTERS + 1].id
		end
	end
	return FILTERS[1].id
end

local function on_event(ev: panel.Event, cx: WindowCx)
	local state = session
	if state == nil then
		return
	end
	local name = ev.ev
	local picked = string.match(name, "^filter%.(%a+)$")
	if name == "copy" or name == "insert" or name == "open" or name == "edit" then
		act(cx, state, name)
		return
	elseif name == "pick" then
		local index = tonumber(ev.value)
		if index then
			state.selected = index
			act(cx, state, "copy")
		end
		return
	elseif name == "hints" then
		local pane = origin_pane(cx, state)
		if pane then
			cx.layout:focus(pane.pane)
			if not letters(cx, pane) then
				cx:toast("info", "Nothing on screen to label")
			end
		end
		return
	elseif name == "scope" then
		if cx.session:pane(state.origin) == nil then
			origin_pane(cx, state)
			return
		end
		local scope: "pane" | "tab" = if state.scope == "tab" then "pane" else "tab"
		state = collect(cx, state.origin, scope, state.query, state.filter)
	elseif name == "query" then
		narrow(state, ev.value, state.filter)
	elseif name == "filter" then
		narrow(state, state.query, cycled(state.filter))
	elseif picked then
		narrow(state, state.query, picked)
	elseif name == "up" then
		move(state, -1, true)
	elseif name == "down" then
		move(state, 1, true)
	elseif name == "page_up" then
		move(state, -rows_of(shown), false)
	elseif name == "page_down" then
		move(state, rows_of(shown), false)
	else
		return
	end
	push(state)
end

shown = panel.define({
	id = "extract",
	keep = false,
	corner = "top",
	width = 640,
	height = HEIGHT,
	event = on_event,
	closed = function(_cx: WindowCx?, _replaced: boolean)
		session = nil
	end,
	sized = function(_cx: WindowCx)
		local state = session
		if state then
			move(state, 0, false)
			push(state)
		end
	end,
})

local function focused_text_pane(cx: WindowCx): PaneInfo?
	local pane = cx.session:pane("@focused")
	if pane == nil or (pane.kind ~= "terminal" and pane.kind ~= "agent") then
		cx:toast("info", "Extract works on terminal panes")
		return nil
	end
	return pane
end

tern.command({
	id = "extract",
	title = "Extract text from the terminal",
	icon = "workspace-rail",
	run = function(cx: WindowCx)
		local labelled = hints.stop()
		if labelled then
			cx.layout:focus(labelled.pane)
			open_list(cx, labelled)
			return
		end
		local state = session
		if state and shown.shown and shown.focused then
			on_event({ ev = "hints", value = "" }, cx)
			return
		end
		local pane = focused_text_pane(cx)
		if pane == nil then
			return
		end
		if state and shown.shown and state.origin == pane.pane then
			panel.open(shown, cx, shown.body, true)
		else
			open_list(cx, pane)
		end
	end,
})

tern.command({
	id = "hints",
	title = "Pick text with letters",
	icon = "workspace-rail",
	run = function(cx: WindowCx)
		local labelled = hints.stop()
		if labelled then
			cx.layout:focus(labelled.pane)
			return
		end
		local pane = focused_text_pane(cx)
		if pane and not letters(cx, pane) then
			open_list(cx, pane)
		end
	end,
})

extract.left = hints.left

return extract
