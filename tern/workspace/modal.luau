--!strict

type State = "idle" | "working" | "waiting" | "done" | "failed" | "exited"

type SwitchRow = {
	id: string,
	kind: "folder" | "agent" | "term" | "recent",
	title: string,
	sub: string,
	state: State,
	digit: number?,
	current: boolean,
}
type KeyRow = { id: string, keys: string, label: string, group: string }
type CommentRow = { id: string, quote: string, note: string, source: string, here: boolean }

type SwitchModel = { view: "switch", rows: { SwitchRow } }
type KeysModel = { view: "keys", rows: { KeyRow } }
type ReviewModel = {
	view: "review",
	target: string?,
	comments: { CommentRow },
	busy: boolean,
	keys: { [string]: string },
}
type ComposeModel = { view: "compose", quote: string, source: string, clipped: boolean, advisor: boolean, busy: boolean }
type Modal = SwitchModel | KeysModel | ReviewModel | ComposeModel

type Ev = "click" | "input" | "blur"

type Props = {
	class: string?,
	text: string?,
	attrs: { [string]: string }?,
	on: { Ev }?,
	svg: string?,
	field: string?,
	debounce: number?,
	keys: { [string]: string }?,
}

type Rec = {
	parent: string,
	class: string,
	text: string?,
	attrs: { [string]: string? },
	binds: { [string]: boolean },
	svg: string?,
	field: string?,
	debounce: number?,
	keys: { [string]: string? },
	kids: { string },
}

type Click = { name: string, value: string }

type Pass = {
	ui: PaneUI,
	seen: { [string]: Rec },
	kids: { [string]: { string } },
	born: { [string]: boolean },
	clicks: { [string]: Click },
	edits: { [string]: string },
}

local GLYPH: { [string]: string } = {
	alt = "⌥",
	shift = "⇧",
	ctrl = "⌃",
	cmd = "⌘",
	super = "⌘",
	enter = "⏎",
	escape = "esc",
	tab = "⇥",
	space = "␣",
	up = "↑",
	down = "↓",
	left = "←",
	right = "→",
	backspace = "⌫",
}

local BUFO: { [string]: string } = {
	working = "work",
	waiting = "wait",
	done = "done",
	failed = "fail",
}

local WORD: { [string]: string } = {
	working = "working",
	waiting = "needs you",
	done = "done",
	failed = "failed",
}

local function svg(body: string): string
	return '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round">'
		.. body
		.. "</svg>"
end

local ICONS: { [string]: string } = {
	search = svg('<circle cx="11" cy="11" r="8"/><path d="m21 21-4.3-4.3"/>'),
	close = svg('<path d="M18 6 6 18"/><path d="m6 6 12 12"/>'),
	folder = svg(
		'<path fill="currentColor" fill-opacity="0.3" d="M20 20a2 2 0 0 0 2-2V8a2 2 0 0 0-2-2h-7.9a2 2 0 0 1-1.69-.9L9.6 3.9A2 2 0 0 0 7.93 3H4a2 2 0 0 0-2 2v13a2 2 0 0 0 2 2Z"/>'
	),
	term = svg('<path d="m4 17 6-6-6-6"/><path d="M12 19h8"/>'),
	history = svg('<path d="M3 12a9 9 0 1 0 9-9 9.75 9.75 0 0 0-6.74 2.74L3 8"/><path d="M3 3v5h5"/><path d="M12 7v5l4 2"/>'),
	trash = svg('<path d="M3 6h18"/><path d="M19 6v14c0 1-1 2-2 2H7c-1 0-2-1-2-2V6"/><path d="M8 6V4c0-1 1-2 2-2h4c1 0 2 1 2 2v2"/>'),
}

local NONE: { [string]: string } = {}
local NO_EVENTS: { Ev } = {}
local CLICK: { Ev } = { "click" }
local INPUT: { Ev } = { "input" }
local INPUT_BLUR: { Ev } = { "input", "blur" }
local EMPTY: { string } = {}
local QUOTE_COLUMNS = 70
local QUOTE_ROWS = 8
local LIST_KEYS: { [string]: string } = {
	down = "down",
	up = "up",
	["ctrl+n"] = "down",
	["ctrl+p"] = "up",
	enter = "open",
}

local prev: { [string]: Rec } = {}
local top: { string } = {}
local clicks: { [string]: Click } = {}
local edits: { [string]: string } = {}
local current: Modal? = nil
local shown = ""
local query = ""
local pick: string? = nil
local order: { string } = {}
local draft = ""
local quote_draft = ""
local awaiting_focus = false

local function chord(text: string): string
	local steps = {}
	for _, step in string.split(text, ">") do
		local out = ""
		for _, part in string.split(step, "+") do
			local glyph = GLYPH[part]
			if glyph then
				out ..= glyph
			elseif string.sub(part, 1, 6) == "digit_" then
				out ..= string.sub(part, 7)
			else
				out ..= string.upper(part)
			end
		end
		table.insert(steps, out)
	end
	return table.concat(steps, " ")
end

local function put(p: Pass, key: string, parent: string, tag: string, props: Props): Rec
	local ui = p.ui
	local rec: Rec
	local old = prev[key]
	if old then
		old.parent = parent
		rec = old
	else
		ui.el(key, parent, tag)
		local fresh: Rec = { parent = parent, class = "", attrs = {}, binds = {}, keys = {}, kids = {} }
		rec = fresh
		p.born[key] = true
	end
	local class = props.class or ""
	if class ~= rec.class then
		rec.class = class
		ui.classes(key, class)
	end
	if props.text ~= rec.text then
		rec.text = props.text
		ui.text(key, props.text or "")
	end
	local attrs = props.attrs or NONE
	for name, value in attrs do
		if rec.attrs[name] ~= value then
			rec.attrs[name] = value
			ui.attr(key, name, value)
		end
	end
	for name in rec.attrs do
		if attrs[name] == nil then
			rec.attrs[name] = nil
			ui.unset(key, name)
		end
	end
	local events: { Ev } = props.on or NO_EVENTS
	for i = 1, #events do
		local ev: Ev = events[i]
		if not rec.binds[ev] then
			rec.binds[ev] = true
			ui.bind(key, ev)
		end
	end
	local markup = props.svg
	if markup and markup ~= rec.svg then
		rec.svg = markup
		ui.svg(key, markup)
	end
	local value = props.field
	if value and value ~= rec.field then
		rec.field = value
		ui.field(key, value)
	end
	local wait = props.debounce
	if wait and wait ~= rec.debounce then
		rec.debounce = wait
		ui.debounce(key, wait)
	end
	local claims = props.keys or NONE
	for combo, action in claims do
		if rec.keys[combo] ~= action then
			rec.keys[combo] = action
			ui.shortcut(key, combo, action)
		end
	end
	for combo in rec.keys do
		if claims[combo] == nil then
			rec.keys[combo] = nil
			ui.shortcut(key, combo, "")
		end
	end
	p.seen[key] = rec
	local list = p.kids[parent]
	if list == nil then
		list = {}
		p.kids[parent] = list
	end
	table.insert(list, key)
	return rec
end

local function el(p: Pass, key: string, parent: string, tag: string, props: Props): string
	put(p, key, parent, tag, props)
	return key
end

local function arrange(ui: PaneUI, parent: string, have: { string }, want: { string }, born: { [string]: boolean })
	local wanted: { [string]: boolean } = {}
	for _, k in want do
		wanted[k] = true
	end
	local now: { string } = {}
	for _, k in have do
		if wanted[k] then
			table.insert(now, k)
		end
	end
	for _, k in want do
		if born[k] then
			table.insert(now, k)
		end
	end
	local same = #now == #want
	if same then
		for i, k in want do
			if now[i] ~= k then
				same = false
				break
			end
		end
	end
	if same then
		return
	end
	local at: { [string]: number } = {}
	for i, k in now do
		at[k] = i
	end
	local tails: { number } = {}
	local tailAt: { number } = {}
	local back: { [number]: number } = {}
	for i, k in want do
		local x = at[k]
		if x then
			local lo, hi = 1, #tails
			while lo <= hi do
				local mid = (lo + hi) // 2
				if tailAt[mid] < x then
					lo = mid + 1
				else
					hi = mid - 1
				end
			end
			tails[lo] = i
			tailAt[lo] = x
			back[i] = if lo > 1 then tails[lo - 1] else 0
		end
	end
	local stays: { [number]: boolean } = {}
	local i: number? = tails[#tails]
	while i ~= nil and i > 0 do
		stays[i] = true
		i = back[i]
	end
	for j = #want, 1, -1 do
		if not stays[j] then
			ui.insert(want[j], parent, want[j + 1])
		end
	end
end

local function settle(p: Pass)
	local rootWant = p.kids[""] or EMPTY
	arrange(p.ui, "", top, rootWant, p.born)
	top = rootWant
	for key, rec in p.seen do
		local want = p.kids[key] or EMPTY
		arrange(p.ui, key, rec.kids, want, p.born)
		rec.kids = want
	end
	for key, rec in prev do
		if p.seen[key] == nil and (rec.parent == "" or p.seen[rec.parent] ~= nil) then
			p.ui.remove(key)
		end
	end
	prev = p.seen
end

local function label(p: Pass, key: string, parent: string, class: string, text: string): string
	return el(p, key, parent, "span", { class = class, text = text })
end

local function icon(p: Pass, key: string, parent: string, name: string): string
	return el(p, key, parent, "span", { class = "ico", svg = ICONS[name], attrs = { ["aria-hidden"] = "true" } })
end

local function bufo(p: Pass, key: string, parent: string, name: string): string
	return el(p, key, parent, "span", { class = "bufo b-" .. name, attrs = { ["aria-hidden"] = "true" } })
end

local function button(p: Pass, key: string, parent: string, class: string, title: string, click: Click?): string
	local attrs: { [string]: string } = { ["aria-label"] = title }
	if click == nil then
		attrs.disabled = "true"
	end
	el(p, key, parent, "button", { class = "btn " .. class, attrs = attrs, on = CLICK })
	if click then
		p.clicks[key] = click
	end
	return key
end

local function blank(text: string): boolean
	return string.match(text, "^%s*$") ~= nil
end

local function quoteRows(text: string): number
	local rows = 0
	for line in string.gmatch(text .. "\n", "(.-)\n") do
		rows += math.max(1, math.ceil((utf8.len(line) or #line) / QUOTE_COLUMNS))
		if rows >= QUOTE_ROWS then
			return QUOTE_ROWS
		end
	end
	return math.max(rows, 2)
end

local function found(needle: string, haystack: { string }): boolean
	if needle == "" then
		return true
	end
	for _, text in haystack do
		if string.find(string.lower(text), needle, 1, true) then
			return true
		end
	end
	return false
end

local function frame(p: Pass, view: string, mascot: string, title: string, count: string?)
	if view == "switch" or view == "keys" then
		el(p, "scrim", "", "div", { class = "scrim", attrs = { ["aria-hidden"] = "true" }, on = CLICK })
		p.clicks.scrim = { name = "close", value = "" }
	end
	el(p, "wm", "", "div", { class = "wm v-" .. view, attrs = { role = "dialog", ["aria-label"] = title } })
	el(p, "wm/h", "wm", "header", { class = "mh" })
	bufo(p, "wm/h/b", "wm/h", mascot)
	label(p, "wm/h/t", "wm/h", "mt", title)
	if count then
		label(p, "wm/h/c", "wm/h", "mc", count)
	end
	button(p, "wm/x", "wm/h", "ghost close", "Close", { name = "close", value = "" })
	icon(p, "wm/x/i", "wm/x", "close")
	label(p, "wm/x/k", "wm/x", "kc", "esc")
end

local function search(p: Pass, placeholder: string)
	el(p, "wm/q", "wm", "div", { class = "well" })
	icon(p, "wm/q/i", "wm/q", "search")
	el(p, "q", "wm/q", "input", {
		class = "fld",
		field = query,
		attrs = { type = "search", autocomplete = "off", placeholder = placeholder, ["aria-label"] = placeholder },
		on = INPUT,
		keys = LIST_KEYS,
	})
end

local function hints(p: Pass, items: { { string } })
	el(p, "wm/f", "wm", "footer", { class = "mf" })
	for i, item in items do
		local k = "wm/f/" .. i
		el(p, k, "wm/f", "span", { class = "hint" })
		label(p, k .. "/k", k, "cap", item[1])
		label(p, k .. "/t", k, "ht", item[2])
	end
end

local function nothing(p: Pass, parent: string, text: string)
	local e = el(p, parent .. "/empty", parent, "div", { class = "empty" })
	bufo(p, e .. "/b", e, "shrug")
	label(p, e .. "/t", e, "et", text)
end

local function settlePick(ids: { string }, preferred: string?)
	order = ids
	if pick then
		for _, id in ids do
			if id == pick then
				return
			end
		end
	end
	pick = preferred or ids[1]
end

local function switchView(p: Pass, m: SwitchModel)
	frame(p, "switch", "search", "Jump to")
	search(p, "Folders, terminals and recently closed")
	local needle = string.lower(query)
	local ids: { string } = {}
	local visible: { SwitchRow } = {}
	local preferred: string? = nil
	for _, r in m.rows do
		if found(needle, { r.title, r.sub }) then
			table.insert(visible, r)
			table.insert(ids, r.id)
			if preferred == nil and not r.current then
				preferred = r.id
			end
		end
	end
	settlePick(ids, preferred)
	el(p, "ls", "wm", "div", { class = "opts", attrs = { role = "listbox", ["aria-label"] = "Results" } })
	for _, r in visible do
		local key = "o:" .. r.id
		local on = r.id == pick
		local look = if r.kind == "agent" then " st-" .. r.state else " k-" .. r.kind
		el(p, key, "ls", "button", {
			class = "opt" .. look .. (if on then " sel" else ""),
			attrs = { role = "option", ["aria-selected"] = tostring(on), ["aria-label"] = r.title .. ", " .. r.sub },
			on = CLICK,
		})
		p.clicks[key] = { name = "open", value = r.id }
		if r.kind == "agent" then
			local b = BUFO[r.state]
			if b then
				bufo(p, key .. "/m", key, b)
			else
				el(p, key .. "/m", key, "span", { class = "slot" })
			end
		else
			icon(p, key .. "/m", key, if r.kind == "recent" then "history" else r.kind)
		end
		label(p, key .. "/t", key, "t", r.title)
		if r.kind == "folder" and BUFO[r.state] then
			el(p, key .. "/st", key, "span", { class = "roll st-" .. r.state, attrs = { title = WORD[r.state] } })
		end
		if r.current then
			label(p, key .. "/c", key, "here", "current")
		end
		label(p, key .. "/s", key, "sub", r.sub)
		if r.digit then
			label(p, key .. "/d", key, if r.kind == "folder" then "dg" else "dg plain", tostring(r.digit))
		end
	end
	if #visible == 0 then
		nothing(p, "ls", if query == "" then "Nothing to jump to yet" else "Nothing matches “" .. query .. "”")
	end
	hints(p, { { "↑↓", "move" }, { "⏎", "open" }, { "esc", "close" } })
end

local function keysView(p: Pass, m: KeysModel)
	frame(p, "keys", "keys", "Keyboard shortcuts")
	search(p, "Filter by action, key or group")
	local needle = string.lower(query)
	local ids: { string } = {}
	local visible: { KeyRow } = {}
	for _, r in m.rows do
		if found(needle, { r.label, r.keys, chord(r.keys), r.group }) then
			table.insert(visible, r)
			table.insert(ids, r.id)
		end
	end
	settlePick(ids, nil)
	el(p, "ls", "wm", "div", { class = "opts", attrs = { role = "listbox", ["aria-label"] = "Shortcuts" } })
	local group: string? = nil
	for _, r in visible do
		if r.group ~= group then
			group = r.group
			label(p, "gh:" .. r.id, "ls", "kh", r.group)
		end
		local key = "o:" .. r.id
		local on = r.id == pick
		el(p, key, "ls", "button", {
			class = "opt krow" .. (if on then " sel" else ""),
			attrs = { role = "option", ["aria-selected"] = tostring(on), ["aria-label"] = r.label .. ", " .. chord(r.keys) },
			on = CLICK,
		})
		p.clicks[key] = { name = "run", value = r.id }
		label(p, key .. "/t", key, "t", r.label)
		label(p, key .. "/k", key, "cap", chord(r.keys))
	end
	if #visible == 0 then
		nothing(p, "ls", "No shortcut matches “" .. query .. "”")
	end
	hints(p, { { "↑↓", "move" }, { "⏎", "run" }, { "esc", "close" } })
end

local function busyLine(p: Pass, busy: boolean)
	if busy then
		el(p, "wm/busy", "wm", "div", { class = "busy", attrs = { role = "status" } })
		bufo(p, "wm/busy/b", "wm/busy", "search")
		label(p, "wm/busy/t", "wm/busy", "bt", "The advisor is reading")
	end
end

local function reviewView(p: Pass, m: ReviewModel)
	local n = #m.comments
	frame(p, "review", "notes", "Pending comments", if n > 0 then tostring(n) else nil)
	local target = m.target
	el(p, "wm/to", "wm", "div", { class = "target" })
	if target then
		label(p, "wm/to/l", "wm/to", "tl", "Sends to")
		label(p, "wm/to/t", "wm/to", "tt", target)
	else
		label(p, "wm/to/l", "wm/to", "tl", "No OMP chat focused")
	end
	busyLine(p, m.busy)
	el(p, "cms", "wm", "div", { class = "cms" })
	for _, c in m.comments do
		local key = "c:" .. c.id
		el(p, key, "cms", "article", { class = "cm" .. (if c.here then " mine" else "") })
		el(p, key .. "/h", key, "div", { class = "cm-h" })
		bufo(p, key .. "/h/b", key .. "/h", "note")
		label(p, key .. "/h/s", key .. "/h", "src", c.source)
		if c.here then
			label(p, key .. "/h/here", key .. "/h", "here", "this chat")
		end
		button(
			p,
			key .. "/drop",
			key .. "/h",
			"ghost small",
			"Remove comment",
			if m.busy then nil else { name = "drop", value = c.id }
		)
		icon(p, key .. "/drop/i", key .. "/drop", "trash")
		label(p, key .. "/drop/l", key .. "/drop", "lbl", "Remove")
		label(p, key .. "/q", key, "quote", c.quote)
		local note = key .. "/n"
		el(p, note, key, "textarea", {
			class = "fld note",
			field = c.note,
			debounce = 400,
			attrs = { rows = "2", placeholder = "Add a note", ["aria-label"] = "Note on " .. c.source },
			on = INPUT_BLUR,
		})
		p.edits[note] = c.id
	end
	if n == 0 then
		nothing(p, "cms", "No pending comments")
	end
	el(p, "wm/a", "wm", "footer", { class = "acts" })
	local idle = not m.busy and n > 0
	button(p, "clear", "wm/a", "ghost", "Clear all comments", if idle then { name = "clear", value = "" } else nil)
	label(p, "clear/l", "clear", "lbl", "Clear all")
	el(p, "wm/a/g", "wm/a", "span", { class = "grow" })
	local ready = idle and target ~= nil
	button(p, "paste", "wm/a", "ghost", "Paste to prompt", if ready then { name = "paste", value = "" } else nil)
	label(p, "paste/l", "paste", "lbl", "Paste to prompt")
	local paste_keys = m.keys.paste_comments
	if paste_keys then
		label(p, "paste/k", "paste", "kc", chord(paste_keys))
	end
	button(p, "send", "wm/a", "primary", "Send", if ready then { name = "send", value = "" } else nil)
	bufo(p, "send/b", "send", "send")
	label(p, "send/l", "send", "lbl", "Send")
	local send_keys = m.keys.send_comments
	if send_keys then
		label(p, "send/k", "send", "kc", chord(send_keys))
	end
end

local function composeView(p: Pass, m: ComposeModel)
	frame(p, "compose", "compose", "Comment on the selection")
	label(p, "wm/src", "wm", "src", m.source)
	local claims: { [string]: string } = { ["ctrl+enter"] = "save" }
	if m.advisor then
		claims["ctrl+shift+enter"] = "ask"
	end
	label(p, "wm/qcap", "wm", "qcap", "Quote · trim it to the part you mean")
	el(p, "quote", "wm", "textarea", {
		class = "fld quoted r" .. tostring(quoteRows(m.quote)),
		field = quote_draft,
		attrs = { rows = "5", ["aria-label"] = "Quoted text, trim it to what the comment is about" },
		on = INPUT,
		keys = claims,
	})
	if m.clipped then
		label(p, "wm/clip", "wm", "clip", "Shortened to fit")
	end
	el(p, "note", "wm", "textarea", {
		class = "fld note big",
		field = draft,
		attrs = {
			rows = "4",
			placeholder = if m.advisor then "Your comment, or a question for the advisor" else "Your comment",
			["aria-label"] = "Comment",
		},
		on = INPUT,
		keys = claims,
	})
	busyLine(p, m.busy)
	el(p, "wm/a", "wm", "footer", { class = "acts" })
	el(p, "wm/a/g", "wm/a", "span", { class = "grow" })
	if m.advisor then
		button(p, "ask", "wm/a", "ghost", "Ask the advisor", if m.busy then nil else { name = "ask", value = draft })
		bufo(p, "ask/b", "ask", "search")
		label(p, "ask/l", "ask", "lbl", "Ask the advisor")
		label(p, "ask/k", "ask", "kc", chord("ctrl+shift+enter"))
	end
	local savable = not m.busy and not blank(draft)
	button(p, "save", "wm/a", "primary", "Save comment", if savable then { name = "save", value = draft } else nil)
	bufo(p, "save/b", "save", "note")
	label(p, "save/l", "save", "lbl", "Save")
	label(p, "save/k", "save", "kc", chord("ctrl+enter"))
end

local function render(ui: PaneUI, m: Modal)
	local fresh = m.view ~= shown
	if fresh then
		query = ""
		pick = nil
		draft = ""
		quote_draft = if m.view == "compose" then m.quote else ""
	end
	shown = m.view
	current = m
	local p: Pass = { ui = ui, seen = {}, kids = {}, born = {}, clicks = {}, edits = {} }
	if m.view == "switch" then
		switchView(p, m)
	elseif m.view == "keys" then
		keysView(p, m)
	elseif m.view == "review" then
		reviewView(p, m)
	else
		composeView(p, m)
	end
	settle(p)
	clicks = p.clicks
	edits = p.edits
end

local function mount(ui: PaneUI, m: Modal)
	awaiting_focus = true
	render(ui, m)
end

local function update(ui: PaneUI, m: Modal)
	render(ui, m)
	if not awaiting_focus then
		return
	end
	awaiting_focus = false
	if m.view == "switch" or m.view == "keys" then
		ui.focus("q")
	elseif m.view == "compose" then
		ui.focus("note")
	end
end

local function redraw(ui: PaneUI)
	local m = current
	if m then
		render(ui, m)
	end
end

local function move(ui: PaneUI, step: number)
	if #order == 0 then
		return
	end
	local at = 1
	for i, id in order do
		if id == pick then
			at = i
		end
	end
	local chosen = order[(at - 1 + step) % #order + 1]
	pick = chosen
	redraw(ui)
	ui.scroll_into_view("o:" .. chosen, "nearest")
end

local function activate(ui: PaneUI, key: string)
	local c = clicks[key]
	if c then
		if c.name == "save" or c.name == "ask" then
			ui.send("quote", "quote", quote_draft)
		end
		ui.send(key, c.name, c.value)
	end
end

local function event(ui: PaneUI, ev: PaneEvent)
	local name = ev.ev
	if name == "click" then
		if ev.key == "clear" and clicks.clear then
			ui.confirm("clear", {
				title = "Clear all pending comments?",
				message = "They are deleted without being sent.",
				confirm = "Clear",
				cancel = "Cancel",
				destructive = true,
				default = "cancel",
			})
		else
			activate(ui, ev.key)
		end
	elseif name == "confirm" then
		if ev.value == "confirm" then
			activate(ui, "clear")
		end
	elseif name == "input" or name == "blur" then
		local rec = prev[ev.key]
		if rec then
			rec.field = ev.value
		end
		if ev.key == "q" then
			query = ev.value
			pick = nil
			redraw(ui)
		elseif ev.key == "note" then
			draft = ev.value
			redraw(ui)
		elseif ev.key == "quote" then
			quote_draft = ev.value
		else
			local id = edits[ev.key]
			if id then
				ui.send(ev.key, "edit", id .. "\t" .. ev.value)
			end
		end
	elseif name == "shortcut" then
		local action = ev.value
		if action == "down" then
			move(ui, 1)
		elseif action == "up" then
			move(ui, -1)
		elseif action == "open" then
			if pick then
				activate(ui, "o:" .. pick)
			end
		else
			activate(ui, action)
		end
	end
end

local program: PaneProgram<Modal> = {
	mount = mount,
	update = update,
	event = event,
	unmount = function()
		prev = {}
		top = {}
		clicks = {}
		edits = {}
		current = nil
		shown = ""
		query = ""
		pick = nil
		order = {}
		draft = ""
		quote_draft = ""
		awaiting_focus = false
	end,
}

return program
