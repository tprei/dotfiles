--!strict
local frame = require("frame")
local types = require("types")
local keys = require("keys")

type Body = types.ComposeBody
type Send = frame.Send

local NOTE = "panel/body/note"
local KEYS: { [string]: string } = {
	["ctrl+enter"] = "save_send",
	["ctrl+shift+enter"] = "ask",
}

local held: string? = nil
local quote = ""
local note = ""
local entered = false

local function el(parent: any, key: string | number, tag: string, props: { [string]: any }): any
	return (tern :: any).kit.el(parent, key, tag, props)
end

local function breaks(text: string): number
	return #string.split(text, "\n")
end

local function allowed(action: string, body: Body): boolean
	if action == "ask" and not body.can_ask then
		return false
	end
	return not body.asking and string.match(note, "%S") ~= nil
end

return frame.program({
	live = true,
	look = function(body: Body, _focused: boolean): frame.Look
		return {
			title = if body.editing then "Edit comment" else "Comment",
			sub = body.place,
			art = if body.editing then "write" else "compose",
			grip = true,
			keys = KEYS,
			focus = NOTE,
		}
	end,
	draw = function(parent: any, body: Body, _focused: boolean, send: Send)
		if held ~= body.id then
			held = body.id
			quote = body.quote
			note = body.note
		end
		el(parent, "quote", "textarea", {
			class = "cp-quote",
			rows = "1",
			spellcheck = "false",
			["aria-label"] = "Quoted text",
			value = quote,
			on = {
				input = function(_ui: PaneUI, ev: PaneEvent)
					quote = ev.value
					send("quote", ev.value)
				end,
			},
		})
		local label = if body.can_ask then "Comment or question" else "Comment"
		el(parent, "note", "textarea", {
			class = "cp-note",
			rows = "3",
			placeholder = label,
			["aria-label"] = label,
			value = note,
			on = {
				input = function(ui: PaneUI, ev: PaneEvent)
					local extra = entered and breaks(ev.value) > breaks(note)
					entered = false
					if extra then
						ui.field(NOTE, ev.value)
					else
						note = ev.value
						send("draft", ev.value)
					end
				end,
				keydown = function(_ui: PaneUI, ev: PaneEvent)
					entered = ev.value == "Enter" and not (ev.shift or ev.primary or ev.alt or ev.secondary)
					if entered and allowed("save", body) then
						send("save")
					end
				end,
			},
		})
		local bar = el(parent, "bar", "div", { class = "cp-bar" })
		if body.asking then
			local busy = el(bar, "busy", "div", { class = "cp-busy", role = "status" })
			frame.bufo(busy, "bufo", "work")
			frame.text(busy, "text", "", "The advisor is answering…")
		elseif body.can_ask then
			frame.button(bar, "ask", {
				label = "Ask the advisor",
				cap = keys.caps("ctrl+shift+enter"),
				disabled = not allowed("ask", body),
				press = function()
					send("ask")
				end,
			})
		end
		frame.text(bar, "gap", "wp-gap", "")
		frame.button(bar, "save_send", {
			label = if body.delivers then "Save and send all" else "Save and send all to…",
			cap = keys.caps("ctrl+enter"),
			disabled = not allowed("save_send", body),
			press = function()
				send("save_send")
			end,
		})
		frame.button(bar, "save", {
			label = "Save",
			cap = keys.caps("enter"),
			bufo = "note",
			tone = "primary",
			disabled = not allowed("save", body),
			press = function()
				send("save")
			end,
		})
	end,
	key = function(_ui: PaneUI, action: string, body: Body, _send: Send): boolean
		return action ~= "panel.escape" and not allowed(action, body)
	end,
})
