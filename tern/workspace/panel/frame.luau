--!strict

type Kit = {
	view: () -> any,
	el: (parent: any, key: string | number, tag: string, props: { [string]: any }?) -> any,
	place: (scope: any, key: string | number, parent: any, tag: string, props: { [string]: any }?) -> any,
}
export type Hint = { cap: string, label: string }
export type Action = {
	label: string,
	cap: string?,
	bufo: string?,
	tone: ("plain" | "primary" | "danger")?,
	disabled: boolean?,
	press: () -> (),
}
export type Tab = { id: string, label: string, count: number?, alert: string? }
export type Look = {
	title: string,
	sub: string?,
	art: string?,
	bare: boolean?,
	grip: boolean?,
	focus: string?,
	keys: { [string]: string }?,
	hints: { Hint }?,
}
export type Send = (name: string, value: string?) -> ()
export type Spec<Body> = {
	look: (body: Body, focused: boolean) -> Look,
	draw: (parent: any, body: Body, focused: boolean, send: Send) -> (),
	key: ((ui: PaneUI, action: string, body: Body, send: Send) -> boolean?)?,
	drawn: ((ui: PaneUI, body: Body, focused: boolean) -> ())?,
	live: boolean?,
}
type Envelope = {
	keep: boolean,
	take: number,
	release: number,
	width: number,
	height: number?,
	placed: boolean,
	body: any,
}
type Drag = { kind: "move" | "size", x: number, y: number }

local frame = {}
local kit: Kit = (tern :: any).kit
local ROOT = "panel"
local BODY = "panel/body"
local HEAD = "panel/head"
local GRIP = "panel/grip"
local MAX_CLAIMS = 56
local GRIP_PX = 16
local GRIP_LINES = '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 16 16" fill="none" stroke="currentColor" '
	.. 'stroke-width="1.5" stroke-linecap="round"><path d="M12.5 6.5l-6 6M12.5 10.5l-2 2"/></svg>'

frame.el = kit.el
frame.place = kit.place

function frame.bufo(parent: any, key: string | number, name: string): any
	return kit.el(parent, key, "span", { class = "bufo b-" .. name, ["aria-hidden"] = "true" })
end

function frame.icon(parent: any, key: string | number, name: string): any
	return kit.el(parent, key, "span", { class = "wp-ico", icon = name, ["aria-hidden"] = "true" })
end

function frame.text(parent: any, key: string | number, class: string, text: string): any
	return kit.el(parent, key, "span", { class = class, text = text })
end

function frame.caps(parent: any, key: string | number, caps: string, quiet: boolean?): any
	local box = kit.el(parent, key, "span", { class = "wp-caps", ["aria-hidden"] = if quiet then "true" else nil })
	for at, cap in string.split(caps, " ") do
		kit.el(box, at, "kbd", { class = "wp-cap", text = cap })
	end
	return box
end

function frame.hint(parent: any, key: string | number, hint: Hint): any
	local item = kit.el(parent, key, "span", { class = "wp-hint" })
	frame.caps(item, "cap", hint.cap)
	frame.text(item, "label", "wp-label", hint.label)
	return item
end

function frame.button(parent: any, key: string | number, action: Action): any
	local off = action.disabled == true
	local box = kit.el(parent, key, "button", {
		class = "wp-btn " .. (action.tone or "plain"),
		type = "button",
		disabled = off,
		on = {
			click = function()
				if not off then
					action.press()
				end
			end,
		},
	})
	if action.bufo then
		frame.bufo(box, "bufo", action.bufo)
	end
	frame.text(box, "label", "wp-label", action.label)
	if action.cap then
		frame.caps(box, "cap", action.cap, true)
	end
	return box
end

function frame.tabs(
	parent: any,
	label: string,
	tabs: { Tab },
	active: string,
	caps: string,
	pick: (id: string) -> ()
): any
	local list = kit.el(parent, "tabs", "div", { class = "wp-tabs", role = "tablist", ["aria-label"] = label })
	for _, tab in tabs do
		local on = tab.id == active
		local class = if tab.count == 0 then "wp-tab none" else "wp-tab"
		local box = kit.el(list, tab.id, "button", {
			class = if on then class .. " on" else class,
			type = "button",
			role = "tab",
			tabindex = "-1",
			["aria-selected"] = tostring(on),
			on = {
				click = function()
					pick(tab.id)
				end,
			},
		})
		frame.text(box, "label", "wp-label", tab.label)
		if tab.count then
			frame.text(box, "count", "wp-count", tostring(tab.count))
		end
		if tab.alert then
			kit.el(box, "alert", "span", { class = "wp-alert", role = "img", ["aria-label"] = tab.alert })
		end
	end
	if #tabs > 1 then
		frame.caps(list, "caps", caps, true)
	end
	return list
end

function frame.empty(parent: any, bufo: string, text: string, detail: string?): any
	local box = kit.el(parent, "empty", "div", { class = "wp-empty", role = "status" })
	frame.bufo(box, "bufo", bufo)
	frame.text(box, "text", "wp-empty-text", text)
	if detail then
		frame.text(box, "detail", "wp-empty-detail", detail)
	end
	return box
end

local function claims(look: Look): ({ [string]: string }, { [string]: string }?)
	local first: { [string]: string } = { escape = "panel.escape" }
	if look.focus == nil then
		first["ctrl+h"] = "panel.nav.left"
		first["ctrl+j"] = "panel.nav.down"
		first["ctrl+k"] = "panel.nav.up"
		first["ctrl+l"] = "panel.nav.right"
	end
	local keys = look.keys
	if keys == nil then
		return first, nil
	end
	local chords: { string } = {}
	for chord in keys do
		chords[#chords + 1] = chord
	end
	table.sort(chords)
	local rest: { [string]: string }? = nil
	for at, chord in chords do
		if at <= MAX_CLAIMS then
			first[chord] = keys[chord]
		else
			local more: { [string]: string } = rest or {}
			more[chord] = keys[chord]
			rest = more
		end
	end
	return first, rest
end

function frame.program<Body>(spec: Spec<Body>): PaneProgram<any>
	local view = kit.view()
	local held: Envelope? = nil
	local focused = false
	local drag: Drag? = nil
	local rest_x, rest_y = 0, 0
	local taken = ""

	local function sender(ui: PaneUI): Send
		return function(name: string, value: string?)
			ui.send(ROOT, name, value or "")
		end
	end

	local function target(env: Envelope): string
		local look = spec.look(env.body, true)
		local _, more_keys = claims(look)
		return look.focus or (if more_keys then BODY else ROOT)
	end

	local function take(ui: PaneUI)
		local env = held
		if env == nil then
			return
		end
		taken = target(env)
		if focused then
			ui.layer(ROOT, "hidden")
		end
		ui.layer(ROOT, "popover", { trap = "none", focus = taken })
	end

	local function release(ui: PaneUI)
		ui.attr(ROOT, "aria-modal", "false")
		ui.layer(ROOT, "hidden")
		ui.layer(ROOT, "popover", { trap = "none" })
	end

	local function render(ui: PaneUI)
		local env = held
		if env == nil then
			return
		end
		local send = sender(ui)
		local body = env.body :: Body
		local look = spec.look(body, focused)
		local keys, more_keys = claims(look)
		view.render(ui, "", nil, function(root: any)
			local class = if focused then "wp on" else "wp"
			if look.bare then
				class ..= " bare"
			end
			if env.height then
				class ..= " sized"
			end
			local box = kit.el(root, ROOT, "div", {
				class = class,
				role = "dialog",
				["aria-modal"] = tostring(focused),
				["aria-label"] = look.title,
				tabindex = "-1",
				keys = keys,
				on = {
					focusin = function() end,
					focusout = function() end,
					pointerdown = function() end,
					pointermove = function() end,
					pointerup = function() end,
					pointercancel = function() end,
					dblclick = function() end,
				},
			})
			if not look.bare then
				local head = kit.el(box, "head", "div", { class = "wp-head" })
				if look.art then
					frame.bufo(head, "art", look.art)
				end
				kit.el(head, "title", "span", { class = "wp-title", text = look.title, title = look.title })
				if look.sub then
					kit.el(head, "sub", "span", { class = "wp-sub", text = look.sub, title = look.sub })
				end
				kit.el(head, "close", "button", {
					class = "wp-close",
					type = "button",
					icon = "x",
					["aria-label"] = "Close",
					on = {
						click = function()
							send("panel.close")
						end,
					},
				})
			end
			local content = kit.el(box, "body", "div", { class = "wp-body", tabindex = "-1", keys = more_keys })
			spec.draw(content, body, focused, send)
			local hints = look.hints
			if hints and focused then
				local foot = kit.el(box, "foot", "div", { class = "wp-foot" })
				for at, hint in hints do
					frame.hint(foot, at, hint)
				end
			end
			if look.grip then
				kit.el(box, "grip", "span", {
					class = "wp-grip",
					["aria-hidden"] = "true",
					svg = GRIP_LINES,
					on = {
						pointerdown = function(_ui: PaneUI, ev: PaneEvent)
							rest_x, rest_y = GRIP_PX - ev.x, GRIP_PX - ev.y
						end,
					},
				})
			end
		end)
		local drawn = spec.drawn
		if drawn then
			drawn(ui, body, focused)
		end
		if focused and target(env) ~= taken then
			ui.after(0, take)
		end
	end

	local function set_focused(ui: PaneUI, on: boolean)
		if focused == on then
			return
		end
		focused = on
		ui.send(ROOT, "panel.focus", if on then "1" else "0")
		render(ui)
	end

	local function start_drag(ui: PaneUI, ev: PaneEvent)
		if ev.button ~= "primary" then
			return
		end
		if ev.target == GRIP then
			local left, top = ev.clientX - ev.x, ev.clientY - ev.y
			ui.send(ROOT, "panel.move", `{left} {top}`)
			drag = { kind = "size", x = left, y = top }
		elseif ev.target == HEAD or (string.sub(ev.target, 1, #HEAD + 1) == HEAD .. "/" and ev.target ~= HEAD .. "/close") then
			drag = { kind = "move", x = ev.x, y = ev.y }
		end
	end

	local function follow_drag(ui: PaneUI, ev: PaneEvent)
		local held_drag = drag
		if held_drag == nil then
			return
		end
		if held_drag.kind == "move" then
			ui.send(ROOT, "panel.move", `{ev.clientX - held_drag.x} {ev.clientY - held_drag.y}`)
		else
			ui.send(
				ROOT,
				"panel.size",
				`{ev.clientX - held_drag.x + rest_x} {ev.clientY - held_drag.y + rest_y}`
			)
		end
	end

	local function on_root(ui: PaneUI, ev: PaneEvent): boolean
		if ev.ev == "focusin" then
			set_focused(ui, true)
		elseif ev.ev == "focusout" then
			set_focused(ui, false)
		elseif ev.ev == "pointerdown" then
			start_drag(ui, ev)
		elseif ev.ev == "pointermove" then
			follow_drag(ui, ev)
		elseif ev.ev == "pointerup" or ev.ev == "pointercancel" then
			if drag ~= nil then
				drag = nil
				ui.send(ROOT, "panel.settle", "")
			end
			ui.send(ROOT, "panel.press", "")
		elseif ev.ev == "dblclick" then
			if ev.target == HEAD or ev.target == HEAD .. "/title" then
				ui.send(ROOT, "panel.reset", "")
			end
		else
			return false
		end
		return true
	end

	local function on_action(ui: PaneUI, action: string)
		local env = held
		if env == nil then
			return
		end
		local send = sender(ui)
		local key = spec.key
		if key and key(ui, action, env.body, send) then
			return
		end
		if action ~= "panel.escape" then
			send(action)
		elseif env.keep then
			release(ui)
		else
			send("panel.close")
		end
	end

	return {
		mount = function(ui: PaneUI, model: Envelope)
			held = model
			render(ui)
			if model.take > 0 then
				ui.after(0, take)
			end
		end,
		update = function(ui: PaneUI, model: Envelope)
			local prior = held
			held = model
			render(ui)
			if prior and model.take ~= prior.take then
				ui.after(0, take)
			elseif prior and model.release ~= prior.release then
				release(ui)
			end
		end,
		event = function(ui: PaneUI, ev: PaneEvent)
			if ev.ev == "shortcut" then
				on_action(ui, ev.value)
				return
			end
			if ev.key == ROOT and on_root(ui, ev) then
				return
			end
			view.event(ui, ev)
			if spec.live and ev.ev == "input" then
				render(ui)
			end
		end,
	}
end

return frame
