--!strict
local rail = require("./rail")
local nav = require("./nav")
local store = require("./store")
local snapshot = require("./snapshot")
local switcher = require("./switcher")
local folders = require("./folders")
local launches = require("./launches")
local updates = require("./updates")
local comments = require("./comments")
local pick = require("./pick")
local questions = require("./questions")
local away = require("./away")
local search = require("./search")
local grid = require("./grid")
local whichkey = require("./whichkey")
local prs = require("./prs")
local review = require("./review")
local gist = require("./agent/gist")
local limits = require("./agent/limits")
require("./agent")
require("./scratch")

type Copy = typeof(require("./copy"))
type Extract = typeof(require("./extract"))

local state = rail.state
local POLL_MS = 1500
local KEYS_EVERY = 40

local copy: Copy? = nil
local extract: Extract? = nil

local function split_first(value: string): (string, string)
	local at = string.find(value, " ", 1, true)
	if at == nil then
		return value, ""
	end
	return string.sub(value, 1, at - 1), string.sub(value, at + 1)
end

local function number_of(row: string): number?
	return tonumber(string.sub(row, 2))
end

local function count_text(count: number, one: string, many: string): string
	if count == 1 then
		return "1 " .. one
	end
	return count .. " " .. many
end

local function sync_event(_ev: unknown, cx: WindowCx)
	rail.sync(cx)
end

local function open_switcher(cx: WindowCx)
	local current = state.rail
	if current ~= nil then
		switcher.open(cx, current)
	end
end

local function agent_act(cx: WindowCx, verb: string, pane: number)
	if verb == "pin" or verb == "unpin" then
		local last = state.last
		local seen = if last then last.seen[pane] else nil
		if seen then
			store.set_pin(seen.key, verb == "pin")
		end
	elseif verb == "fork" then
		cx.layout:focus(pane)
		nav.fork(cx, pane)
	elseif verb == "parent" then
		nav.set_parent(cx, pane)
	elseif verb == "adopt" then
		nav.adopt_peers(cx, pane)
	elseif verb == "orphan" then
		nav.leave_thread(pane)
	elseif verb == "fold_thread" then
		nav.fold_thread(cx, pane)
	elseif verb == "interrupt" then
		cx.agents:interrupt(pane)
	elseif verb == "stop" then
		cx.agents:stop(pane)
	elseif verb == "notes" then
		cx.layout:focus(pane)
		comments.review(cx)
	elseif verb == "review" then
		review.open(cx, pane)
	elseif verb == "move" then
		folders.move(cx, { pane })
	elseif verb == "rename" then
		local tab = cx.session:tab_of(pane)
		if tab ~= nil then
			folders.rename_tab(cx, tab)
		end
	elseif verb == "close" then
		cx.layout:close(pane)
	end
end

local function term_act(cx: WindowCx, verb: string, tab: number)
	if verb == "move" then
		folders.move(cx, folders.tab_panes(cx, tab))
	elseif verb == "rename" then
		folders.rename_tab(cx, tab)
	elseif verb == "close" then
		for _, pane in folders.tab_panes(cx, tab) do
			cx.layout:close(pane)
		end
	end
end

local function group_act(cx: WindowCx, verb: string, group: string)
	local name = nav.folder_of(group)
	if name == nil then
		return
	end
	if verb == "rename" then
		folders.rename(cx, name)
	elseif verb == "lock" then
		folders.set_lock(cx, name, true)
	elseif verb == "unlock" then
		folders.set_lock(cx, name, false)
	elseif verb == "close" then
		folders.close(cx, name)
	elseif string.sub(verb, 1, 6) == "color:" then
		folders.set_color(cx, name, string.sub(verb, 7))
	end
end

local function act(cx: WindowCx, value: string)
	local verb, row = split_first(value)
	local kind = string.sub(row, 1, 1)
	if kind == "a" then
		local pane = number_of(row)
		if pane ~= nil then
			agent_act(cx, verb, pane)
		end
	elseif kind == "t" then
		local tab = number_of(row)
		if tab ~= nil then
			term_act(cx, verb, tab)
		end
	elseif kind == "g" then
		group_act(cx, verb, row)
	end
end

local function row_panes(cx: WindowCx, row: string): { number }?
	local id = number_of(row)
	if id == nil then
		return nil
	end
	local kind = string.sub(row, 1, 1)
	if kind == "a" then
		return { id }
	elseif kind == "t" then
		return folders.tab_panes(cx, id)
	end
	return nil
end

local function move_item(cx: WindowCx, value: string)
	local row, group = split_first(value)
	local panes = row_panes(cx, row)
	local name = nav.folder_of(group)
	if panes ~= nil and name ~= nil then
		folders.move_to(cx, panes, name)
	end
end

local function order_folder(_cx: WindowCx, value: string)
	local first, second = split_first(value)
	local name = nav.folder_of(first)
	local target = nav.folder_of(second)
	if name == nil or (second ~= "" and target == nil) then
		return
	end
	local data = store.folders()
	store.order_folder(data, name, target)
	store.save_folders(data)
end

local function cmd_event(cx: WindowCx, value: string)
	if value == "search" then
		open_switcher(cx)
	elseif value == "review" then
		comments.review(cx)
	elseif value == "compact" then
		store.set_compact(not store.compact())
	elseif value == "nest" then
		store.set_nested(not store.nested())
	elseif value == "keys" then
		switcher.keys(cx)
	elseif value == "new_folder" then
		folders.new_folder(cx)
	elseif value == "new_terminal" then
		folders.new_terminal(cx)
	end
end

local function resume_entry(cx: WindowCx, value: string)
	local index = number_of(value)
	if index ~= nil then
		nav.resume(cx, index)
	end
end

local function close_rows(cx: WindowCx, value: string)
	for _, row in string.split(value, " ") do
		act(cx, "close " .. row)
	end
end

local rail_events: { [string]: (WindowCx, string) -> () } = {
	open = function(cx: WindowCx, value: string)
		nav.open_row(cx, value)
	end,
	fold = function(_cx: WindowCx, value: string)
		nav.toggle_fold(value)
	end,
	move = move_item,
	order = order_folder,
	act = act,
	close = close_rows,
	attention = function(cx: WindowCx)
		nav.next_attention(cx)
	end,
	back = function(cx: WindowCx)
		nav.back(cx)
	end,
	cmd = cmd_event,
	resume = resume_entry,
	prs = function(cx: WindowCx, value: string)
		prs.open(cx, value)
	end,
	usage = function(cx: WindowCx)
		cx:action("plugin.workspace.usage")
	end,
}

rail.on_event(function(ev: { ev: string, value: string }, cx: WindowCx)
	local handler = rail_events[ev.ev]
	if handler ~= nil then
		handler(cx, ev.value)
	end
	rail.sync(cx)
end)

tern.on("window_start", function(cx: WindowCx)
	state.keys = snapshot.keys(cx)
	rail.sync(cx)
	updates.window_started()
end)

tern.on("unload", function(_cx: WindowCx)
	updates.unloading()
end)

tern.on("agent_state", function(ev: AgentStateEvent, cx: WindowCx)
	if ev.new == "waiting_input" then
		state.waits[ev.pane] = tern.now()
	else
		state.waits[ev.pane] = nil
	end
	away.state(ev.pane, ev.new, cx.session:focused())
	snapshot.mark_stale(ev.pane)
	rail.sync(cx)
end)

tern.on("agent_finished", function(ev: AgentFinishedEvent, cx: WindowCx)
	if (ev.result == "done" or ev.result == "failed") and cx.session:focused() ~= ev.pane then
		state.unseen[ev.pane] = ev.result
	end
	away.finished(ev.pane, ev.result, cx.session:focused())
	snapshot.mark_stale(ev.pane)
	rail.sync(cx)
end)

tern.on("focus", function(ev: { pane: number }, cx: WindowCx)
	if copy then
		copy.left(cx, ev.pane)
	end
	if extract then
		extract.left(ev.pane)
	end
	state.unseen[ev.pane] = nil
	snapshot.mark_stale(ev.pane)
	pick.left(ev.pane)
	comments.mark(cx)
	rail.sync(cx)
	away.focus(cx, ev.pane)
end)

local function host_connected(cx: WindowCx, key: string): boolean
	for _, host in cx.hosts:list() do
		if store.host_key(host) == key then
			return host.state == "connected"
		end
	end
	return false
end

tern.on("pane_closed", function(ev: { pane: number }, cx: WindowCx)
	if copy then
		copy.closed(cx, ev.pane)
	end
	local seen = state.seen[ev.pane]
	if seen ~= nil and host_connected(cx, seen.host) then
		local entry = { title = seen.title, cwd = seen.cwd, host = seen.host, label = seen.label }
		store.push_recent(entry)
		state.recent_at[rail.recent_key(entry)] = tern.now()
		store.set_pin(seen.key, false)
		store.set_lineage(seen.key, nil)
		store.forget_thread(seen.key)
	end
	state.seen[ev.pane] = nil
	state.waits[ev.pane] = nil
	state.unseen[ev.pane] = nil
	away.closed(ev.pane)
	snapshot.forget(ev.pane)
	local back = state.back
	if back ~= nil and back.pane == ev.pane then
		state.back = nil
	end
	rail.sync(cx)
end)

for _, name in { "pane_created", "tab_created", "tab_closed", "session_ended", "title", "cwd" } do
	tern.on(name, sync_event)
end

comments.changed(rail.sync)
prs.changed(rail.sync)
folders.changed(rail.sync)
gist.changed(rail.sync)
limits.changed(rail.sync)

local function command(id: string, title: string, action: (cx: WindowCx) -> ())
	tern.command({
		id = id,
		title = title,
		icon = "workspace-rail",
		run = function(cx: WindowCx)
			action(cx)
			rail.sync(cx)
		end,
	})
end

tern.command({
	id = "overview",
	title = "Show the folder overview",
	icon = "workspace-rail",
	run = function(cx: WindowCx)
		rail.sync(cx)
		open_switcher(cx)
	end,
})

tern.command({
	id = "shortcuts",
	title = "Show keyboard shortcuts",
	icon = "workspace-rail",
	run = function(cx: WindowCx)
		rail.sync(cx)
		switcher.keys(cx)
	end,
})

command("toggle_compact", "Toggle compact sidebar", function()
	store.set_compact(not store.compact())
end)

command("toggle_nesting", "Toggle nesting agents under their parents", function()
	store.set_nested(not store.nested())
end)

command("toggle_rail", "Toggle the sidebar", rail.toggle)

command("next_folder", "Next folder", function(cx: WindowCx)
	nav.step_folder(cx, 1)
end)

command("previous_folder", "Previous folder", function(cx: WindowCx)
	nav.step_folder(cx, -1)
end)

command("next_terminal", "Next terminal", function(cx: WindowCx)
	nav.step_terminal(cx, 1)
end)

command("previous_terminal", "Previous terminal", function(cx: WindowCx)
	nav.step_terminal(cx, -1)
end)

for n = 1, 9 do
	command("folder_" .. n, "Go to folder " .. n, function(cx: WindowCx)
		nav.folder_at(cx, n)
	end)
	command("terminal_" .. n, "Go to terminal " .. n, function(cx: WindowCx)
		nav.terminal_at(cx, n)
	end)
end

command("next_attention", "Go to the next agent that needs you", nav.next_attention)

command("back", "Go back", nav.back)

command("toggle_pin", "Pin or unpin the focused agent", nav.toggle_pin)

command("fold_folder", "Fold or unfold the current folder", nav.fold_current)

command("set_parent", "Set the focused agent's parent", function(cx: WindowCx)
	nav.set_parent(cx, cx.session:focused())
end)

command("adopt_agents", "Make the focused agent the parent of this folder's agents", function(cx: WindowCx)
	nav.adopt_peers(cx, cx.session:focused())
end)

command("fold_thread", "Fold or unfold the focused agent's thread", function(cx: WindowCx)
	nav.fold_thread(cx, cx.session:focused())
end)

tern.command({
	id = "resume",
	title = "Resume a recently closed conversation",
	icon = "workspace-rail",
	run = function(cx: WindowCx)
		local entries = store.recent()
		if #entries == 0 then
			cx:toast("info", "No recently closed conversations")
			return
		end
		local items: { PickItem } = {}
		for index, entry in entries do
			table.insert(items, {
				label = entry.title,
				detail = entry.cwd .. " on " .. entry.label,
				index = index,
			})
		end
		cx:pick({ items = items }):next(function(result: PickItem?, _err: string?, picked: WindowCx?)
			if result == nil or picked == nil then
				return
			end
			nav.resume(picked, result.index)
			rail.sync(picked)
		end)
	end,
})

command("new_terminal", "New terminal", folders.new_terminal)

command("new_folder", "New folder", function(cx: WindowCx)
	folders.new_folder(cx)
end)

command("move_terminal", "Move this terminal to a folder", function(cx: WindowCx)
	local focused = cx.session:focused()
	local info = if focused then cx.session:pane(focused) else nil
	local tab = if info then info.tab else nil
	if info == nil or tab == nil then
		cx:toast("info", "Focus a terminal to move it")
		return
	end
	if info.kind == "agent" then
		folders.move(cx, { info.pane })
	else
		folders.move(cx, folders.tab_panes(cx, tab))
	end
end)

command("rename_folder", "Rename this folder", function(cx: WindowCx)
	folders.rename(cx, nil)
end)

tern.override("rename_tab", function(cx: WindowCx)
	local pane = cx.session:focused()
	local tab = if pane then cx.session:tab_of(pane) else nil
	if tab ~= nil then
		folders.unlink_name(cx, tab)
	end
	return false
end)

command("fork", "Fork the focused conversation", function(cx: WindowCx)
	nav.fork(cx, cx.session:focused())
end)

command("break_pane", "Move this pane to its own tab", nav.break_pane)

questions.setup()
away.setup(questions.open)
search.setup()
grid.setup()
whichkey.setup()

switcher.setup({
	open = function(cx: WindowCx, id: string)
		nav.open_row(cx, id)
		rail.sync(cx)
	end,
	hints = function(cx: WindowCx, on: boolean)
		state.hints = on
		if on then
			state.keys = snapshot.keys(cx)
		end
		rail.sync(cx)
	end,
})

tern.chrome.tab_title(function(tab: TabInfo): string?
	local mark = state.tab_marks[tab.id]
	if mark == nil then
		return nil
	end
	return mark .. " " .. (tab.name or tab.title)
end)

tern.chrome.status(function(_pane: StatusPaneInfo): { StatusSegment }?
	local segments: { StatusSegment } = {}
	local folder = state.folder
	if folder ~= nil then
		table.insert(segments, { icon = "folder", text = folder, command = "plugin.workspace.overview" })
	end
	local current = state.rail
	if current ~= nil and current.waiting > 0 then
		table.insert(segments, {
			text = count_text(current.waiting, "needs you", "need you"),
			tone = "warn",
			command = "plugin.workspace.next_attention",
		})
	end
	if current ~= nil and current.working > 0 then
		table.insert(segments, {
			text = count_text(current.working, "working", "working"),
			tone = "ok",
			command = "plugin.workspace.overview",
		})
	end
	if current ~= nil and current.notes > 0 then
		table.insert(segments, {
			text = count_text(current.notes, "comment", "comments"),
			command = "plugin.workspace.comments",
		})
	end
	if #segments == 0 then
		return nil
	end
	return segments
end)

local polls = 0

local function poll(cx: WindowCx?)
	if cx == nil then
		return
	end
	tern.timer(POLL_MS, poll)
	if polls % KEYS_EVERY == 0 then
		state.keys = snapshot.keys(cx)
	end
	polls += 1
	launches.adopt(cx)
	rail.sync(cx)
	updates.check(cx)
end

tern.timer(0, function(cx: WindowCx?)
	if cx == nil then
		return
	end
	cx:action("reload_config")
	comments.mark(cx)
	poll(cx)
	updates.loaded()
end)

local LATER: { () -> () } = {
	function()
		require("./copy/motion")
	end,
	function()
		require("./copy/terminal")
	end,
	function()
		require("./copy/outline")
	end,
	function()
		require("./copy/page")
	end,
	function()
		require("./copy/peek")
		require("./copy/reader")
	end,
	function()
		copy = require("./copy")
	end,
	function()
		if copy then
			comments.attach(copy)
		end
	end,
	function()
		require("./extract/chat")
	end,
	function()
		require("./extract/hints")
	end,
	function()
		extract = require("./extract")
	end,
}

local loading = false
local asked: string? = nil

local function answer(cx: WindowCx, id: string)
	if id == "copy_mode" and copy == nil then
		cx:toast("error", "Couldn't load copy mode", "Try again")
	elseif id ~= "copy_mode" and extract == nil then
		cx:toast("error", "Couldn't load Extrakto", "Try again")
	else
		cx:action("plugin.workspace." .. id)
	end
end

local function load_step(at: number)
	tern.timer(0, function(cx: WindowCx?)
		local load = LATER[at]
		if load ~= nil then
			load_step(at + 1)
			load()
			return
		end
		loading = false
		local id = asked
		asked = nil
		if cx ~= nil and id ~= nil then
			answer(cx, id)
		end
	end)
end

local function load_later()
	if not loading then
		loading = true
		load_step(1)
	end
end

local function ask_later(id: string, title: string)
	tern.command({
		id = id,
		title = title,
		icon = "workspace-rail",
		run = function()
			asked = id
			load_later()
		end,
	})
end

ask_later("copy_mode", "Copy mode")
ask_later("extract", "Extract text from the terminal")
ask_later("hints", "Pick text with letters")
load_later()
