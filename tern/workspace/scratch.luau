--!strict
local rail = require("./rail")

local SIZE = { 0.72, 0.7 }
local SCRATCH_KEY = "scratch"
local PILE_SHEET = "scratch-pile"
local NO_PILE = ".pk-clip .pk-pile.has .pk-card { visibility: hidden; }"

local pile_hidden = false

local function key_of(cx: WindowCx, session: number): string
	return cx.hosts:current().name .. "/" .. tostring(session)
end

local function held(cx: WindowCx, key: string): PaneInfo?
	local stored = tern.kv.get(SCRATCH_KEY)
	local pane = if type(stored) == "table" then stored[key] else nil
	if type(pane) ~= "number" then
		return nil
	end
	return cx.session:pane(pane)
end

local function hold(cx: WindowCx, key: string, pane: number)
	local kept: { [string]: number } = {}
	local stored = tern.kv.get(SCRATCH_KEY)
	if type(stored) == "table" then
		for other, id in stored do
			if type(other) == "string" and type(id) == "number" and cx.session:pane(id) ~= nil then
				kept[other] = id
			end
		end
	end
	kept[key] = pane
	tern.kv.set(SCRATCH_KEY, kept)
end

local function sync_pile(cx: WindowCx)
	local own: { [number]: boolean } = {}
	local stored = tern.kv.get(SCRATCH_KEY)
	if type(stored) == "table" then
		for _, id in stored do
			if type(id) == "number" then
				own[id] = true
			end
		end
	end
	local parked, others = false, false
	for _, info in cx.session:panes() do
		if info.parked then
			parked = true
			others = others or not own[info.pane]
		end
	end
	local hide = parked and not others
	if hide ~= pile_hidden then
		pile_hidden = hide
		tern.css(PILE_SHEET, if hide then NO_PILE else "")
	end
end

local function show(cx: WindowCx, pane: number, over: number)
	local ok, reason = cx.layout:float(pane, over, "br", { focus = true, size = SIZE })
	if not ok then
		cx:toast("error", "Couldn't float the scratch terminal", reason)
		return
	end
	cx.layout:focus(pane)
end

local function toggle(cx: WindowCx)
	local focused = cx.session:focused()
	local info = if focused then cx.session:pane(focused) else nil
	if focused == nil or info == nil or info.tab == nil then
		cx:toast("info", "Focus a terminal first")
		return
	end
	local key = key_of(cx, cx.sessions:current().id)
	local scratch = held(cx, key)
	if scratch == nil then
		local cwd = if info.cwd and info.cwd ~= "" then info.cwd else nil
		local pane = cx.layout:split(focused, "down", { cwd = cwd }, { focus = true })
		if pane == nil then
			cx:toast("error", "Couldn't open a scratch terminal")
			return
		end
		hold(cx, key, pane)
		show(cx, pane, focused)
	elseif scratch.pane == focused then
		local ok, reason = cx.layout:park(focused)
		if not ok then
			cx:toast("error", "Couldn't put the scratch terminal away", reason)
		end
	elseif scratch.parked then
		local ok, reason = cx.layout:unpark(scratch.pane, { focus = true })
		if not ok then
			cx:toast("error", "Couldn't bring the scratch terminal back", reason)
			return
		end
		show(cx, scratch.pane, focused)
	elseif scratch.tab == info.tab then
		cx.layout:focus(scratch.pane)
	else
		local ok, reason = cx.layout:move_to_tab(scratch.pane, info.tab, { focus = true })
		if not ok then
			cx:toast("error", "Couldn't move the scratch terminal here", reason)
			return
		end
		show(cx, scratch.pane, focused)
	end
end

tern.command({
	id = "scratch",
	title = "Show or hide the scratch terminal",
	icon = "workspace-rail",
	run = function(cx: WindowCx)
		toggle(cx)
		sync_pile(cx)
	end,
})

rail.synced(sync_pile)

return {}
