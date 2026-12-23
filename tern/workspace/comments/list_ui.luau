--!strict
local frame = require("frame")
local types = require("types")
local keys = require("keys")

type Body = types.ListBody
type Send = frame.Send

local KEYS: { [string]: string } = {
	j = "down",
	down = "down",
	k = "up",
	up = "up",
	e = "edit",
	enter = "edit",
	o = "reveal",
	x = "drop",
	["shift+x"] = "clear",
	["ctrl+enter"] = "send",
	["shift+enter"] = "paste",
	q = "panel.close",
}
local CONFIRM_KEYS: { [string]: string } = {
	y = "clear.confirm",
	["shift+x"] = "clear.confirm",
	n = "clear.cancel",
	q = "clear.cancel",
}

local selected_key: string? = nil
local seen_key: string? = nil

local function el(parent: any, key: string | number, tag: string, props: { [string]: any }): any
	return (tern :: any).kit.el(parent, key, tag, props)
end

local function sends(send: Send, event: string, value: string?): () -> ()
	return function()
		send(event, value)
	end
end

local function on_row(send: Send, event: string, id: string): (ui: PaneUI, ev: PaneEvent) -> ()
	return function(_ui: PaneUI, ev: PaneEvent)
		if string.find(ev.target, "/acts/", 1, true) == nil then
			send(event, id)
		end
	end
end

local function draw_row(parent: any, row: types.Row, on: boolean, confirming: boolean, send: Send)
	local class = if on then "wp-row cm-row on" else "wp-row cm-row"
	local item = el(parent, row.id, "div", {
		class = if row.lost then class .. " lost" else class,
		role = "option",
		["aria-selected"] = tostring(on),
		on = { click = on_row(send, "select", row.id), dblclick = on_row(send, "edit", row.id) },
	})
	if on then
		selected_key = item.key
	end
	frame.text(item, "index", "cm-index", tostring(row.index))
	local main = el(item, "main", "div", { class = "cm-main" })
	el(main, "quote", "div", { class = if row.code then "cm-quote code" else "cm-quote", text = row.quote })
	el(main, "note", "div", { class = "cm-note", text = row.note })
	if row.place or row.lost then
		local meta = el(main, "meta", "div", { class = "cm-meta" })
		if row.place then
			el(meta, "place", "span", { class = "cm-place", text = row.place, title = row.place })
		end
		if row.lost then
			frame.text(meta, "lost", "cm-lost", "Not on screen")
		end
	end
	if on then
		local acts = el(main, "acts", "div", { class = "cm-acts" })
		frame.button(acts, "edit", {
			label = "Edit",
			cap = "E",
			disabled = confirming,
			press = sends(send, "edit", row.id),
		})
		frame.button(acts, "reveal", {
			label = "Show",
			cap = "O",
			disabled = confirming,
			press = sends(send, "reveal", row.id),
		})
		frame.button(acts, "drop", {
			label = "Delete",
			cap = "X",
			disabled = confirming,
			press = sends(send, "drop", row.id),
		})
	end
end

local function draw_bar(parent: any, body: Body, send: Send)
	local bar = el(parent, "bar", "div", { class = "wp-bar cm-bar" })
	if body.confirm_clear then
		local count = #body.rows
		frame.bufo(bar, "bufo", "trash")
		el(bar, "ask", "span", {
			class = "cm-ask",
			role = "alert",
			text = if count == 1 then "Delete this comment?" else `Delete all {count} comments?`,
		})
		frame.button(bar, "keep", { label = "Keep", cap = keys.cap("n"), press = sends(send, "clear.cancel") })
		frame.button(bar, "delete", {
			label = "Delete",
			cap = "Y",
			tone = "danger",
			press = sends(send, "clear.confirm"),
		})
		return
	end
	frame.button(bar, "clear", { label = "Clear", cap = keys.caps("shift+x"), press = sends(send, "clear") })
	frame.text(bar, "gap", "wp-gap", "")
	local suffix = if body.delivers then "" else "…"
	frame.button(bar, "paste", { label = "Paste" .. suffix, cap = keys.caps("shift+enter"), press = sends(send, "paste") })
	frame.button(bar, "send", {
		label = "Send" .. suffix,
		cap = keys.caps("ctrl+enter"),
		bufo = if body.delivers then "send" else nil,
		tone = "primary",
		press = sends(send, "send"),
	})
end

return frame.program({
	look = function(body: Body, _focused: boolean): frame.Look
		return {
			title = if #body.rows > 0 then `Comments {#body.rows}` else "Comments",
			sub = if body.target ~= "" then "for " .. body.target else nil,
			art = "notes",
			grip = true,
			keys = if body.confirm_clear then CONFIRM_KEYS else KEYS,
		}
	end,
	draw = function(parent: any, body: Body, _focused: boolean, send: Send)
		selected_key = nil
		if #body.rows == 0 then
			local add = body.add
			local detail = if add then "Select text, then press" else "Select text and run Comment."
			local box = frame.empty(parent, "shrug", "No comments yet", detail)
			if add then
				frame.caps(box, "add", add)
			end
			return
		end
		local list = el(parent, "rows", "div", {
			class = "wp-scroll cm-rows",
			role = "listbox",
			["aria-label"] = "Comments",
		})
		for _, row in body.rows do
			draw_row(list, row, row.id == body.selected, body.confirm_clear, send)
		end
		draw_bar(parent, body, send)
	end,
	key = function(_ui: PaneUI, action: string, body: Body, send: Send): boolean
		if body.confirm_clear and action == "panel.escape" then
			send("clear.cancel")
			return true
		end
		return false
	end,
	drawn = function(ui: PaneUI, _body: Body, _focused: boolean)
		if selected_key and selected_key ~= seen_key then
			ui.scroll_into_view(selected_key, "nearest")
		end
		seen_key = selected_key
	end,
})
