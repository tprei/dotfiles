--!strict
local model = require("./model")
local pick = require("./pick")
local keys = require("./panel/keys")
local tasks = require("./tasks")

export type Handlers = {
	open: (cx: WindowCx, id: string) -> (),
	hints: (cx: WindowCx, on: boolean) -> (),
}

type SwitchRow = {
	id: string, kind: "folder" | "agent" | "term" | "recent", title: string, sub: string,
	state: model.State, digit: number?, current: boolean, color: model.Color?,
}
type KeyRow = { id: string, keys: string, label: string, group: string, task: string? }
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

local function folder_state(group: model.Group): model.State
	if group.waiting > 0 then
		return "waiting"
	elseif group.working > 0 then
		return "working"
	elseif group.done > 0 then
		return "done"
	end
	return "idle"
end

local function build_switch_rows(rail: model.Rail): { SwitchRow }
	local rows: { SwitchRow } = {}
	for _, group in rail.groups do
		table.insert(rows, {
			id = group.id, kind = "folder", title = group.name, sub = "",
			state = folder_state(group), digit = group.digit, current = group.current, color = group.color,
		})
		for _, item in group.items do
			table.insert(rows, {
				id = item.id, kind = item.kind, title = item.title,
				sub = model.where_of(group.name, item.host),
				state = item.state, digit = item.digit, current = item.focused, color = group.color,
			})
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
	local names: { [string]: string } = {}
	local ranks: { [string]: number } = {}
	for at, group in tasks.GROUPS do
		names[group.id] = group.name
		ranks[group.id] = at * 1000
	end
	local rows: { KeyRow } = {}
	local order: { [string]: number } = {}
	for at, action in cx.actions:list() do
		if action.available and #action.keys > 0 then
			local place = tasks.place(action.id)
			order[action.id] = if place then ranks[place.group] + place.order else 1000000 + at
			table.insert(rows, {
				id = action.id, keys = table.concat(action.keys, "  "),
				label = action.label, group = if place then names[place.group] else action.group,
				task = if place then place.group else nil,
			})
		end
	end
	table.sort(rows, function(a: KeyRow, b: KeyRow): boolean
		if order[a.id] ~= order[b.id] then
			return order[a.id] < order[b.id]
		end
		return a.id < b.id
	end)
	return rows
end

local function keys_for(id: string): string?
	for _, row in key_rows do
		if row.id == id then
			local said: { string } = {}
			for _, chord in string.split(row.keys, "  ") do
				if keys.pressed(chord) then
					said[#said + 1] = "[" .. string.gsub(keys.caps(chord), " ", "][") .. "]"
				end
			end
			return table.concat(said, "  ")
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

pick.exclusive(function(cx: WindowCx)
	if mounted ~= nil then
		tern.ui.unmount(MODAL)
		set_view(cx, nil)
	end
end)

local function mount(cx: WindowCx, model_value: ViewModel): boolean
	pick.close()
	local message = try_mount({
		ui = "modal", slot = "overlay.modal", model = model_value, event = on_event, closed = on_closed,
	})
	if message ~= nil then
		cx:toast("error", "Couldn't open the switcher", message)
		return false
	end
	set_view(cx, model_value.view)
	tern.timer(0, function(_: WindowCx?)
		if mounted == model_value.view then
			tern.ui.update(MODAL, model_value)
		end
	end)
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
