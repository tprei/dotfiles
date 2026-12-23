--!strict
local frame = require("frame")
local types = require("types")
local keys = require("keys")

type Body = types.Body
type Send = frame.Send

local QUERY = "panel/body/query"
local KEYS: { [string]: string } = {
	enter = "copy",
	["ctrl+enter"] = "insert",
	["ctrl+o"] = "open",
	["ctrl+e"] = "edit",
	["ctrl+f"] = "filter",
	["ctrl+g"] = "scope",
	up = "up",
	["ctrl+p"] = "up",
	down = "down",
	["ctrl+n"] = "down",
	pageup = "page_up",
	pagedown = "page_down",
	["ctrl+l"] = "hints",
}
local LETTERS: frame.Hint = { cap = keys.caps("ctrl+l"), label = "letters on screen" }
local HINTS: { frame.Hint } = {
	{ cap = keys.caps("enter"), label = "copy" },
	{ cap = keys.caps("ctrl+enter"), label = "paste" },
	{ cap = keys.caps("ctrl+o"), label = "open" },
	{ cap = keys.caps("ctrl+e"), label = "edit" },
	LETTERS,
}
local EMPTY_HINTS: { frame.Hint } = { LETTERS }

local FAR_HIT = 56
local LEAD_IN = 20

local typed: string? = nil

local function el(parent: any, key: string | number, tag: string, props: { [string]: any }): any
	return (tern :: any).kit.el(parent, key, tag, props)
end

local function char_end(text: string, at: number): number
	local stop = at + 1
	while stop <= #text and bit32.band(string.byte(text, stop), 0xC0) == 0x80 do
		stop += 1
	end
	return stop - 1
end

local function draw_text(parent: any, item: types.Item)
	local text = item.text
	if #item.hits == 0 then
		local class = if item.kind == "path" then "ex-text path" else "ex-text"
		el(parent, "text", "span", { class = class, text = text, title = text })
		return
	end
	local box = el(parent, "text", "span", { class = "ex-text", title = text })
	local part, from, at = 0, 1, 1
	if item.hits[1] > FAR_HIT then
		from = char_end(text, item.hits[1] - LEAD_IN) + 1
		frame.text(box, "cut", "ex-cut", "…")
	end
	local function put(class: string, first: number, last: number)
		if last >= first then
			part += 1
			frame.text(box, part, class, string.sub(text, first, last))
		end
	end
	while at <= #item.hits do
		local first = item.hits[at] + 1
		local last = char_end(text, first)
		while item.hits[at + 1] == last do
			at += 1
			last = char_end(text, last + 1)
		end
		put("", from, first - 1)
		put("ex-hit", first, last)
		from = last + 1
		at += 1
	end
	put("", from, #text)
end

local function draw_row(parent: any, at: number, body: Body, item: types.Item, send: Send)
	local index = body.first + at - 1
	local on = index == body.selected
	local row = el(parent, at, "button", {
		class = if on then "wp-row ex-row on" else "wp-row ex-row",
		type = "button",
		role = "option",
		tabindex = "-1",
		["aria-selected"] = tostring(on),
		on = {
			click = function()
				send("pick", tostring(index))
			end,
		},
	})
	draw_text(row, item)
	if body.filter == "all" then
		frame.text(row, "kind", "ex-kind", item.kind)
	end
end

local function draw_list(parent: any, body: Body, send: Send)
	if body.problem then
		frame.empty(parent, "shrug", body.problem)
	elseif body.loading and #body.items == 0 then
		frame.empty(parent, "search", "Reading the terminal…")
	elseif #body.items == 0 then
		local place = if body.scope == "tab" then "this tab" else "this pane"
		local said = if body.query ~= "" then `Nothing in {place} matches “{body.query}”` else `Nothing to extract from {place}`
		frame.empty(parent, "shrug", said)
	else
		local list = el(parent, "rows", "div", {
			class = "ex-rows",
			role = "listbox",
			["aria-label"] = "Matches",
			on = {
				wheel = function(_ui: PaneUI, ev: PaneEvent)
					if ev.dy ~= 0 then
						send(if ev.dy > 0 then "down" else "up")
					end
				end,
			},
		})
		for at, item in body.items do
			draw_row(list, at, body, item, send)
		end
		if body.total > #body.items then
			el(list, "thumb", "span", {
				class = "ex-thumb",
				["aria-hidden"] = "true",
				["--at"] = string.format("%.4g%%", (body.first - 1) / body.total * 100),
				["--len"] = string.format("%.4g%%", #body.items / body.total * 100),
			})
		end
	end
end

return frame.program({
	look = function(body: Body, _focused: boolean): frame.Look
		return {
			title = "Extract",
			art = "search",
			grip = true,
			keys = KEYS,
			focus = QUERY,
			hints = if #body.items > 0 then HINTS else EMPTY_HINTS,
		}
	end,
	draw = function(parent: any, body: Body, _focused: boolean, send: Send)
		local kit = (tern :: any).kit
		if typed == body.query then
			typed = nil
		end
		local well = el(parent, "well", "label", { class = "ex-well" })
		frame.icon(well, "icon", "search")
		kit.place(parent, "query", well, "input", {
			class = "ex-query",
			type = "text",
			autocomplete = "off",
			spellcheck = "false",
			placeholder = "Filter matches",
			["aria-label"] = "Filter matches",
			value = typed or body.query,
			on = {
				input = function(_ui: PaneUI, ev: PaneEvent)
					typed = ev.value
					send("query", ev.value)
				end,
			},
		})
		local bar = el(parent, "bar", "div", { class = "ex-bar" })
		local tabs: { frame.Tab } = {}
		for _, filter in body.filters do
			table.insert(tabs, { id = filter.id, label = filter.label, count = filter.count })
		end
		frame.tabs(bar, "Kinds", tabs, body.filter, keys.caps("ctrl+f"), function(id: string)
			send("filter." .. id)
		end)
		frame.button(bar, "scope", {
			label = if body.scope == "tab" then "Whole tab" else "This pane",
			cap = keys.caps("ctrl+g"),
			press = function()
				send("scope")
			end,
		})
		draw_list(parent, body, send)
	end,
})
