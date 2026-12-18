--!strict
local model = require("./model")

export type Handlers = {
	open: (cx: WindowCx, id: string) -> (),
	hints: (cx: WindowCx, on: boolean) -> (),
}

type SwitchRow = {
	id: string, kind: "session" | "agent" | "recent", title: string, sub: string,
	state: model.State, digit: number?, current: boolean,
}
type KeyRow = { id: string, keys: string, label: string, group: string }
type ViewModel = { view: "switch", rows: { SwitchRow } } | { view: "keys", rows: { KeyRow } }
type MountEvent = { key: string, ev: string, value: string, [string]: any }

local MODAL = "ws-switch"

local switcher = {}

local bound: Handlers? = nil
local mounted: "switch" | "keys" | nil = nil
local key_rows: { KeyRow } = {}

local function handlers(): Handlers
	return assert(bound, "switcher.setup has not run")
end

local function try_mount(spec: UiMount): string?
	local message: string? = nil
	local ok = xpcall(function()
		tern.ui.mount(MODAL, spec)
	end, function(e)
		message = tostring(e)
	end)
	if ok then
		return nil
	end
	return message or "mount failed"
end

local function build_switch_rows(rail: model.Rail): { SwitchRow }
	local rows: { SwitchRow } = {}
	for _, group in rail.groups do
		for _, session in group.sessions do
			local sub = if group.folder then group.name .. " · " .. session.host else session.host
			table.insert(rows, {
				id = session.id, kind = "session", title = session.name, sub = sub,
				state = session.state, digit = session.digit, current = session.current,
			})
			for _, agent in session.agents do
				table.insert(rows, {
					id = agent.id, kind = "agent", title = agent.title,
					sub = session.name .. " · " .. session.host,
					state = agent.state, digit = agent.digit, current = agent.focused,
				})
			end
		end
	end
	for _, recent in rail.recent do
		local sub = if recent.place then recent.place .. " · " .. recent.host else recent.host
		table.insert(rows, {
			id = recent.id, kind = "recent", title = recent.title, sub = sub,
			state = "idle", current = false,
		})
	end
	return rows
end

local function build_key_rows(cx: WindowCx): { KeyRow }
	local rows: { KeyRow } = {}
	for _, action in cx.actions:list() do
		if action.available and #action.keys > 0 then
			table.insert(rows, {
				id = action.id, keys = table.concat(action.keys, "  "),
				label = action.label, group = action.group,
			})
		end
	end
	return rows
end

local function keys_for(id: string): string?
	for _, row in key_rows do
		if row.id == id then
			return row.keys
		end
	end
	return nil
end

local function set_view(cx: WindowCx, view: "switch" | "keys" | nil)
	if mounted == "keys" and view ~= "keys" then
		handlers().hints(cx, false)
	end
	mounted = view
end

local function run_action(cx: WindowCx, id: string)
	if string.find(id, "close", 1, true) ~= nil or id == "quit" then
		cx:toast("info", "Use the shortcut to confirm", keys_for(id))
	else
		cx.actions:run(id)
	end
end

local function on_closed(reason: "dismissed" | "detached" | "failed", err: string?, cx: WindowCx)
	set_view(cx, nil)
	if reason == "failed" then
		cx:toast("error", "Switcher failed", err)
	end
end

local function on_event(ev: MountEvent, cx: WindowCx)
	if ev.ev == "open" then
		tern.ui.unmount(MODAL)
		set_view(cx, nil)
		handlers().open(cx, ev.value)
	elseif ev.ev == "run" then
		tern.ui.unmount(MODAL)
		set_view(cx, nil)
		run_action(cx, ev.value)
	elseif ev.ev == "close" then
		tern.ui.unmount(MODAL)
		set_view(cx, nil)
	end
end

local function mount(cx: WindowCx, model_value: ViewModel): boolean
	local message = try_mount({
		ui = "modal", slot = "overlay.modal", model = model_value, event = on_event, closed = on_closed,
	})
	if message ~= nil then
		cx:toast("error", "Couldn't open the switcher", message)
		return false
	end
	set_view(cx, model_value.view)
	return true
end

function switcher.setup(h: Handlers)
	bound = h
end

function switcher.open(cx: WindowCx, rail: model.Rail)
	mount(cx, { view = "switch", rows = build_switch_rows(rail) })
end

function switcher.keys(cx: WindowCx)
	local rows = build_key_rows(cx)
	if mount(cx, { view = "keys", rows = rows }) then
		key_rows = rows
		handlers().hints(cx, true)
	end
end

return switcher
