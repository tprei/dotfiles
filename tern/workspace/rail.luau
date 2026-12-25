--!strict
local model = require("./model")
local store = require("./store")
local snapshot = require("./snapshot")
local comments = require("./comments")
local takeover = require("./takeover")
local ring = require("./ring")
local gist = require("./agent/gist")
local limits = require("./agent/limits")

export type Back = { pane: number, title: string }
export type State = {
	waits: { [number]: number },
	unseen: { [number]: "done" | "failed" },
	recent_at: { [string]: number },
	last: snapshot.Snapshot?,
	seen: { [number]: snapshot.Seen },
	rail: model.Rail?,
	order: model.Order,
	keys: { [string]: string },
	back: Back?,
	hints: boolean,
	tab_marks: { [number]: string },
	folder: string?,
}
export type RailEvent = { key: string, ev: string, value: string, [string]: any }

local RAIL = "ws-rail"
local MARK_RANK: { [string]: number } = { ["✓"] = 1, ["●"] = 2, ["◆"] = 3 }

local state: State = {
	waits = {},
	unseen = {},
	recent_at = {},
	last = nil,
	seen = {},
	rail = nil,
	order = { terminals = {}, attention = {} },
	keys = {},
	back = nil,
	hints = false,
	tab_marks = {},
	folder = nil,
}

local rail = {}
rail.state = state

local known_names: { [number]: string } = {}
local comment_counts: { [number]: number } = {}
local mounted = false
local mount_failed = false
local sent = ""
local status_sig = ""
local event_handler: ((ev: RailEvent, cx: WindowCx) -> ())? = nil
local synced: { (cx: WindowCx) -> () } = {}

function rail.synced(listener: (cx: WindowCx) -> ())
	table.insert(synced, listener)
end

function rail.comments(pane: number): number
	return comment_counts[pane] or 0
end

function rail.recent_key(entry: store.RecentEntry): string
	return entry.host .. "\0" .. entry.cwd .. "\0" .. entry.title
end

local function recents(): { model.InputRecent }
	local list: { model.InputRecent } = {}
	for _, entry in store.recent() do
		table.insert(list, {
			title = entry.title,
			place = string.match(entry.cwd, "([^/]+)/*$"),
			label = entry.label,
			at = state.recent_at[rail.recent_key(entry)],
		})
	end
	return list
end

local function gists(cx: WindowCx, snap: snapshot.Snapshot): { [number]: string }
	local stored = gist.reader()
	local lines: { [number]: string } = {}
	for _, agent in cx.agents:list() do
		local seen = snap.seen[agent.pane]
		if seen then
			local found = stored(gist.key(agent.omp_session_file, seen.host, agent.pane))
			if found and found.now then
				lines[agent.pane] = found.now
			end
		end
	end
	return lines
end

local function mark_of(agent: model.InputAgent): string?
	if agent.state == "waiting_input" then
		return "◆"
	elseif agent.state == "working" then
		return "●"
	elseif agent.state == "idle" and state.unseen[agent.pane] == "done" then
		return "✓"
	end
	return nil
end

local function marks(snap: snapshot.Snapshot): { [number]: string }
	local result: { [number]: string } = {}
	for _, agent in snap.agents do
		local mark = mark_of(agent)
		local held = result[agent.tab]
		if mark ~= nil and (held == nil or MARK_RANK[mark] > MARK_RANK[held]) then
			result[agent.tab] = mark
		end
	end
	return result
end

local function current_folder(built: model.Rail): string?
	for _, group in built.groups do
		if group.current then
			return group.name
		end
	end
	return nil
end

local function try_mount(spec: UiMount): string?
	local message: string? = nil
	local ok = xpcall(function()
		tern.ui.mount(RAIL, spec)
	end, function(e)
		message = tostring(e)
	end)
	if ok then
		return nil
	end
	return message or "mount failed"
end

local function released()
	mounted = false
	sent = ""
	tern.css("takeover", "")
end

local function on_closed(reason: "dismissed" | "detached" | "failed", err: string?, cx: WindowCx)
	released()
	if reason == "failed" then
		mount_failed = true
		cx:toast("error", "Workspace sidebar failed", err)
	end
end

local function push(cx: WindowCx, built: model.Rail)
	if not store.rail() then
		if mounted then
			tern.ui.unmount(RAIL)
			released()
		end
		return
	end
	if mount_failed then
		return
	end
	local now, clock_ms = built.now, built.clock_ms
	built.now, built.clock_ms = 0, 0
	local encoded = tern.json.encode(built)
	built.now, built.clock_ms = now, clock_ms
	if mounted then
		if encoded ~= sent then
			sent = encoded
			tern.ui.update(RAIL, built)
		end
		return
	end
	tern.css("takeover", takeover)
	local failure = try_mount({
		ui = "sidebar",
		slot = "sidebar.panel",
		model = built,
		event = event_handler,
		closed = on_closed,
	})
	if failure ~= nil then
		mount_failed = true
		tern.css("takeover", "")
		cx:toast("error", "Workspace sidebar could not mount", failure)
		return
	end
	mounted = true
	sent = encoded
end

local function refresh_chrome(built: model.Rail)
	local parts: { string } = {
		tostring(built.waiting),
		tostring(built.working),
		tostring(built.notes),
		state.folder or "",
	}
	local ids: { number } = {}
	for id in state.tab_marks do
		table.insert(ids, id)
	end
	table.sort(ids)
	for _, id in ids do
		table.insert(parts, id .. "=" .. state.tab_marks[id])
	end
	local sig = table.concat(parts, "\0")
	if sig ~= status_sig then
		status_sig = sig
		tern.chrome.refresh()
	end
end

function rail.sync(cx: WindowCx)
	local snap = snapshot.gather(cx)
	local folders = store.folders()
	local changed = false
	local live: { [string]: boolean } = {}
	for _, session in snap.sessions do
		live[session.name] = true
	end
	for _, session in snap.sessions do
		local old = known_names[session.id]
		if old ~= nil and old ~= session.name and not live[old] then
			store.rename_folder(folders, old, session.name)
			changed = true
		end
	end
	for _, session in snap.sessions do
		if store.adopt_folder(folders, session.name) then
			changed = true
		end
	end
	if changed then
		store.save_folders(folders)
	end
	known_names = {}
	for _, session in snap.sessions do
		known_names[session.id] = session.name
	end
	if store.rail() then
		limits.refresh(cx)
	end
	comment_counts = comments.counts()
	local built, order = model.build({
		now = tern.now(),
		compact = store.compact(),
		hints = state.hints,
		folders = folders,
		sessions = snap.sessions,
		agents = snap.agents,
		pins = store.pins(),
		lineage = store.lineage(),
		parents = store.threads(),
		folded = store.folded(),
		waits = state.waits,
		unseen = state.unseen,
		notes = comment_counts,
		recent = recents(),
		back = if state.back then state.back.title else nil,
		keys = state.keys,
		gists = gists(cx, snap),
		limits = limits.get(),
		clock_ms = os.time() * 1000,
	})
	state.last = snap
	for pane, entry in snap.seen do
		state.seen[pane] = entry
	end
	state.rail = built
	state.order = order
	state.tab_marks = marks(snap)
	state.folder = current_folder(built)
	ring.sync(if state.folder then folders.colors[state.folder] else nil)
	push(cx, built)
	refresh_chrome(built)
	for _, listener in synced do
		listener(cx)
	end
end

function rail.on_event(fn: (ev: RailEvent, cx: WindowCx) -> ())
	event_handler = fn
end

function rail.toggle(cx: WindowCx)
	local on = not store.rail()
	store.set_rail(on)
	if on then
		mount_failed = false
		rail.sync(cx)
	else
		tern.ui.unmount(RAIL)
		released()
	end
end

tern.on("unload", function()
	ring.sync(nil)
	tern.css("takeover", "")
end)

return rail
