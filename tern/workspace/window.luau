--!strict

type Choice = (cx: WindowCx) -> ()

local STORE_KEY = "folders"
local NO_FOLDER = "No folder"
local POLL_MS = 1000
local MARK_TEXT: { [string]: string } = { attention = "◆", working = "●", done = "✓" }
local MARK_RANK: { [string]: number } = { attention = 3, working = 2, done = 1 }
local STATE_ORDER = { "waiting_input", "working", "idle", "exited" }
local STATE_TEXT: { [string]: string } = {
	waiting_input = "needs input",
	working = "working",
	idle = "idle",
	exited = "exited",
}

local compact = tern.kv.get("compact") == true
local unseen: { [number]: boolean } = {}
local tab_marks: { [number]: string } = {}
local rail_labels: { [number]: string } = {}
local known_keys: { [number]: string } = {}
local current_label: string? = nil
local attention_count = 0
local working_count = 0

local function basename(path: string): string
	return string.match(path, "([^/]+)/*$") or path
end

type Folders = { names: { string }, members: { [string]: string } }

local function load_folders(): Folders
	local value = tern.kv.get(STORE_KEY)
	local folders: Folders = { names = {}, members = {} }
	if value == nil then
		return folders
	end
	if type(value) ~= "table" or type(value.names) ~= "table" or type(value.members) ~= "table" then
		error("Invalid Tern folder store")
	end
	for _, name in value.names do
		if type(name) ~= "string" then
			error("Invalid Tern folder name")
		end
		table.insert(folders.names, name)
	end
	for key, folder in value.members do
		if type(key) ~= "string" or type(folder) ~= "string" then
			error("Invalid Tern folder membership")
		end
		folders.members[key] = folder
	end
	return folders
end

local function save_folders(folders: Folders)
	table.sort(folders.names)
	tern.kv.set(STORE_KEY, folders)
end

local function host_keys(attached: { ManagedHost }): { [number]: string }
	local keys: { [number]: string } = {}
	for _, host in attached do
		keys[host.id] = if host.kind == "local" then "local" else (host.address or string.lower(host.name))
	end
	return keys
end

local function session_key(hosts: { [number]: string }, session: ManagedSession): string?
	local host: string? = hosts[session.host]
	if host == nil then
		return nil
	end
	return host .. "\0" .. session.name
end

local function session_folders(sessions: { ManagedSession }, keys: { [number]: string }): Folders
	local folders = load_folders()
	local live: { [number]: string } = {}
	local moves: { [string]: string } = {}
	for _, session in sessions do
		local key = session_key(keys, session)
		if key == nil then
			continue
		end
		live[session.id] = key
		local old = known_keys[session.id]
		if old and old ~= key and folders.members[old] then
			moves[key] = folders.members[old]
			folders.members[old] = nil
		end
	end
	if next(moves) then
		for key, folder in moves do
			folders.members[key] = folder
		end
		save_folders(folders)
	end
	known_keys = live
	return folders
end

local function folder_of(hosts: { [number]: string }, members: { [string]: string }, session: ManagedSession): string?
	local key = session_key(hosts, session)
	if key == nil then
		return nil
	end
	return members[key]
end

local function add(items: { PickItem }, choices: { [PickItem]: Choice }, item: PickItem, choice: Choice)
	table.insert(items, item)
	choices[item] = choice
end

local function pick_one(cx: WindowCx, placeholder: string, items: { PickItem }, choices: { [PickItem]: Choice })
	cx:pick({ items = items, placeholder = placeholder }):next(function(result: PickItem?, _err: string?, picked: WindowCx?)
		if result == nil or picked == nil then
			return
		end
		local choice = choices[result]
		if choice ~= nil then
			choice(picked)
		end
	end)
end

local function ask_folder(cx: WindowCx, done: (WindowCx, string) -> ())
	cx:prompt({ placeholder = "Folder name" }):next(function(text: string?, _err: string?, asked: WindowCx?)
		if text == nil or asked == nil then
			return
		end
		local name = string.match(text, "^%s*(.-)%s*$") or ""
		if name == "" or name == NO_FOLDER then
			asked:toast("error", "Invalid folder name", "Blank names and " .. NO_FOLDER .. " are reserved")
			return
		end
		done(asked, name)
	end)
end

local function move_session(cx: WindowCx, session: ManagedSession, folder: string?)
	local current = cx.sessions:current()
	local keys = host_keys(cx.hosts:list())
	local key = session_key(keys, current)
	if key == nil or current.id ~= session.id then
		cx:toast("error", "Session changed", "Choose the folder again")
		return
	end
	local folders = session_folders(cx.sessions:list(), keys)
	if folder == nil then
		folders.members[key] = nil
	else
		if not table.find(folders.names, folder) then
			table.insert(folders.names, folder)
		end
		folders.members[key] = folder
	end
	save_folders(folders)
	cx:toast("success", "Moved " .. session.name .. " to " .. (folder or NO_FOLDER))
end

type SessionAgent = { agent: AgentBlock, tab: TabInfo }
type NumberedSession = { session: ManagedSession, number: number }

local function short_host_name(host: ManagedHost): string
	return string.match(host.name, "^([%w%-]+)%.%a") or host.name
end

local function host_names(attached: { ManagedHost }): { [number]: string }
	local names: { [number]: string } = {}
	local first_named: { [string]: ManagedHost } = {}
	for _, host in attached do
		local name = short_host_name(host)
		local first = first_named[name]
		if first == nil then
			first_named[name] = host
		else
			names[first.id] = first.name
			name = host.name
		end
		names[host.id] = name
	end
	return names
end

local function one_line(text: string, limit: number): string?
	local start = string.find(text, "%S")
	if start == nil then
		return nil
	end
	local cut = utf8.offset(text, limit + 1, start)
	local excerpt = string.sub(text, start, if cut == nil then #text else cut - 1)
	local line = string.match(excerpt, "^[^\r\n]+") or ""
	local normalized = string.gsub(line, "[%s%c]+", " ")
	normalized = string.gsub(normalized, " +$", "")
	if normalized == "" then
		return nil
	end
	if cut ~= nil and cut <= #text and #line == #excerpt then
		return normalized .. "…"
	end
	return normalized
end

local function task_title(text: string?, cwd: string): string?
	if text == nil or text == cwd then
		return nil
	end
	local title = one_line(text, 60)
	if title == nil then
		return nil
	end
	local lower = string.lower(title)
	local first = string.match(lower, "^[%w_%-]+")
	if first == "exec" or first == "tern-omp-fork" or string.match(lower, "^omp%s+%-%-?%w") ~= nil
		or lower == "omp" or lower == "agent" or lower == "shell" or lower == "terminal"
		or lower == string.lower(basename(cwd)) or string.match(title, "^[~/]") ~= nil then
		return nil
	end
	return title
end

local function agent_task(cx: WindowCx, entry: SessionAgent): string?
	local agent = entry.agent
	local named = task_title(entry.tab.name, agent.cwd)
	if named ~= nil then
		return named
	end
	local pane = cx.session:pane(agent.pane)
	if pane ~= nil and pane.title ~= pane.program and pane.title ~= agent.command then
		local title = task_title(pane.title, agent.cwd)
		if title ~= nil then
			return title
		end
	end
	local recent = cx.agents:transcript(agent.pane, { last = 4 })
	for i = #recent, 1, -1 do
		local message = recent[i]
		if message.role == "user" then
			local preview = one_line(message.text, 60)
			if preview ~= nil then
				return preview
			end
		end
	end
	return nil
end

local function agent_model(agent: AgentBlock): string?
	local model = agent.model
	if type(model) ~= "string" then
		return nil
	end
	local name = basename(model)
	local last = utf8.offset(name, -1)
	if last then
		local glyph = utf8.codepoint(name, last)
		if glyph >= 0xe000 and glyph <= 0xf8ff then
			name = string.sub(name, 1, last - 1)
		end
	end
	return one_line(name, 30)
end

local function with_model(state: string, model: string?): string
	return if model == nil then state else state .. ", " .. model
end

local function needs_input(count: number): string
	return count .. (if count == 1 then " needs input" else " need input")
end

local function agent_summary(agents: { SessionAgent }): string
	local counts: { [string]: number } = { waiting_input = 0, working = 0, idle = 0, exited = 0 }
	for _, entry in agents do
		counts[entry.agent.state] += 1
	end
	local parts: { string } = {}
	for _, state in STATE_ORDER do
		local count = counts[state]
		if count > 0 then
			table.insert(parts, if state == "waiting_input" then needs_input(count) else count .. " " .. STATE_TEXT[state])
		end
	end
	return table.concat(parts, ", ")
end

local function session_detail(session: ManagedSession, agents: { SessionAgent }?): string
	if agents == nil then
		return if session.tabs == 1 then "1 tab" else session.tabs .. " tabs"
	end
	if compact then
		return agent_summary(agents)
	end
	return if #agents == 1 then "1 agent" else #agents .. " agents"
end

local function session_agents(cx: WindowCx): { [number]: { SessionAgent } }
	local result: { [number]: { SessionAgent } } = {}
	local agents = cx.agents:list()
	if #agents == 0 then
		return result
	end
	local tabs: { [number]: TabInfo } = {}
	for _, tab in cx.session:tabs() do
		tabs[tab.id] = tab
	end
	for _, agent in agents do
		local id = cx.session:tab_of(agent.pane)
		local tab = if id == nil then nil else tabs[id]
		if tab ~= nil and agent.state ~= "exited" then
			local entries = result[tab.session]
			if entries == nil then
				entries = {}
				result[tab.session] = entries
			end
			table.insert(entries, { agent = agent, tab = tab })
		end
	end
	return result
end

local function overview_items(cx: WindowCx): ({ PickItem }, { [PickItem]: Choice })
	local attached = cx.hosts:list()
	local names = host_names(attached)
	local hosts = host_keys(attached)
	local sessions = cx.sessions:list()
	local members = session_folders(sessions, hosts).members
	local by_folder: { [string]: { NumberedSession } } = {}
	local groups: { string } = {}
	for number, session in sessions do
		local folder = folder_of(hosts, members, session) or NO_FOLDER
		local entries = by_folder[folder]
		if entries == nil then
			entries = {}
			by_folder[folder] = entries
			table.insert(groups, folder)
		end
		table.insert(entries, { session = session, number = number })
	end
	table.sort(groups, function(left: string, right: string): boolean
		if right == NO_FOLDER then
			return left ~= NO_FOLDER
		end
		return left ~= NO_FOLDER and left < right
	end)

	local agents = session_agents(cx)
	local items: { PickItem } = {}
	local choices: { [PickItem]: Choice } = {}
	for _, group in groups do
		for _, entry in by_folder[group] do
			local session = entry.session
			local children = agents[session.id]
			add(items, choices, {
				label = string.format("%d  %s (%s)", entry.number, session.name, names[session.host]),
				detail = session_detail(session, children),
				group = group,
				icon = "tabs-h",
				current = session.current,
			}, function(picked: WindowCx)
				picked.sessions:switch(session.id)
			end)
			if not compact and children ~= nil then
				local seen_tasks: { [string]: boolean } = {}
				for number, child in children do
					local task = agent_task(cx, child)
					local model = agent_model(child.agent)
					local ordinal = "agent " .. number
					local label: string
					if task == nil then
						label = if model == nil then "Agent " .. number else model .. " (" .. ordinal .. ")"
					elseif seen_tasks[task] then
						label = task .. " (" .. ordinal .. ")"
					else
						label = task
						seen_tasks[task] = true
					end
					add(items, choices, {
						label = "\u{2002}" .. label,
						detail = with_model(STATE_TEXT[child.agent.state], if task == nil then nil else model),
						group = group,
						icon = "corner-down-right",
					}, function(picked: WindowCx)
						picked.layout:focus(child.agent.pane)
					end)
				end
			end
		end
	end
	return items, choices
end

local function overview(cx: WindowCx)
	local items, choices = overview_items(cx)
	pick_one(cx, "Jump to a session or agent", items, choices)
end

tern.command({
	id = "overview",
	title = "Workspace overview of sessions and agents",
	run = overview,
})

tern.command({
	id = "toggle_compact",
	title = "Toggle compact agent summaries in the workspace overview",
	run = function(cx: WindowCx)
		compact = not compact
		tern.kv.set("compact", compact)
		overview(cx)
	end,
})

tern.command({
	id = "shortcuts",
	title = "Search keyboard shortcuts",
	run = function(cx: WindowCx)
		local items: { PickItem } = {}
		local choices: { [PickItem]: Choice } = {}
		for _, action in cx.actions:list() do
			if action.available and #action.keys > 0 and action.id ~= "plugin.workspace.shortcuts" then
				local keys = table.concat(action.keys, "  ")
				add(items, choices, { label = action.label .. "    " .. keys, group = action.group }, function(picked)
					if string.find(action.id, "close", 1, true) or action.id == "quit" then
						picked:toast("info", "Use the shortcut to confirm", keys)
						return
					end
					picked.actions:run(action.id)
				end)
			end
		end
		pick_one(cx, "Find a shortcut or command", items, choices)
	end,
})

tern.command({
	id = "new_folder",
	title = "Create a folder and move the current session into it",
	run = function(cx: WindowCx)
		local session = cx.sessions:current()
		ask_folder(cx, function(asked: WindowCx, name: string)
			move_session(asked, session, name)
		end)
	end,
})

tern.command({
	id = "move_session",
	title = "Move the current session to a folder",
	run = function(cx: WindowCx)
		local session = cx.sessions:current()
		local keys = host_keys(cx.hosts:list())
		local folders = session_folders(cx.sessions:list(), keys)
		local current = folder_of(keys, folders.members, session)
		local items: { PickItem } = {}
		local choices: { [PickItem]: Choice } = {}
		for _, name in folders.names do
			add(items, choices, { label = name, current = name == current }, function(picked: WindowCx)
				move_session(picked, session, name)
			end)
		end
		if current ~= nil then
			add(items, choices, { label = NO_FOLDER }, function(picked: WindowCx)
				move_session(picked, session, nil)
			end)
		end
		add(items, choices, { label = "New folder…" }, function(picked: WindowCx)
			ask_folder(picked, function(asked: WindowCx, name: string)
				move_session(asked, session, name)
			end)
		end)
		pick_one(cx, "Move session to folder", items, choices)
	end,
})

local function pick_folder(cx: WindowCx, placeholder: string, done: (WindowCx, string) -> ())
	local items: { PickItem } = {}
	local choices: { [PickItem]: Choice } = {}
	for _, name in load_folders().names do
		add(items, choices, { label = name }, function(picked: WindowCx)
			done(picked, name)
		end)
	end
	if #items == 0 then
		cx:toast("info", "No folders yet", "Alt+Shift+G creates one")
		return
	end
	pick_one(cx, placeholder, items, choices)
end

local function replace_folder(cx: WindowCx, old: string, new: string?)
	local folders = load_folders()
	local index = table.find(folders.names, old)
	if not index then
		cx:toast("error", "That folder no longer exists")
		return
	end
	if new == nil then
		table.remove(folders.names, index)
	elseif table.find(folders.names, new) then
		cx:toast("error", "There is already a folder named " .. new)
		return
	else
		folders.names[index] = new
	end
	for key, folder in folders.members do
		if folder == old then
			if new == nil then
				folders.members[key] = nil
			else
				folders.members[key] = new
			end
		end
	end
	save_folders(folders)
	if new == nil then
		cx:toast("success", "Deleted " .. old, "Its sessions moved to " .. NO_FOLDER)
	else
		cx:toast("success", "Renamed " .. old .. " to " .. new)
	end
end

tern.command({
	id = "rename_folder",
	title = "Rename a folder",
	run = function(cx: WindowCx)
		pick_folder(cx, "Rename folder", function(picked: WindowCx, old: string)
			ask_folder(picked, function(asked: WindowCx, name: string)
				replace_folder(asked, old, name)
			end)
		end)
	end,
})

tern.command({
	id = "delete_folder",
	title = "Delete a folder and keep its sessions",
	run = function(cx: WindowCx)
		pick_folder(cx, "Delete folder", function(picked: WindowCx, old: string)
			replace_folder(picked, old, nil)
		end)
	end,
})

tern.command({
	id = "fork",
	title = "Fork the focused OMP conversation into a split",
	run = function(cx: WindowCx)
		local pane = cx.session:pane("@focused")
		if pane == nil then
			cx:toast("error", "No focused pane to fork")
			return
		end
		if pane.kind ~= "agent" or pane.exited ~= nil then
			cx:toast("info", "Focus an OMP conversation to fork it")
			return
		end
		if #cx.agents:transcript(pane.pane, { last = 1 }) == 0 then
			cx:toast("info", "No conversation to fork yet", "Send a message in OMP first")
			return
		end
		if pane.floating == true then
			cx:toast("error", "Fork needs a docked pane", "Dock it first")
			return
		end
		if cx.layout:split(pane.pane, "right", { command = 'exec "$SHELL" -lic tern-omp-fork' }) == nil then
			cx:toast("error", "Fork split failed")
		end
	end,
})

local function mark_of(agent: AgentBlock): string?
	if agent.state == "waiting_input" then
		return "attention"
	end
	if agent.state == "working" then
		return "working"
	end
	if agent.state == "idle" and unseen[agent.pane] == true then
		return "done"
	end
	return nil
end

local function changed(old: { [number]: string }, new: { [number]: string }): boolean
	for id, value in new do
		if old[id] ~= value then
			return true
		end
	end
	for id in old do
		if new[id] == nil then
			return true
		end
	end
	return false
end

local function session_labels(cx: WindowCx): { [number]: string }
	local hosts = cx.hosts:list()
	local keys = host_keys(hosts)
	local labels: { [number]: string } = {}
	local remotes = host_names(hosts)
	for _, host in hosts do
		if host.kind == "local" then
			remotes[host.id] = nil
		end
	end
	local sessions = cx.sessions:list()
	local folders = session_folders(sessions, keys)
	for _, session in sessions do
		local folder = folder_of(keys, folders.members, session)
		local remote = remotes[session.host]
		if folder and remote then
			labels[session.id] = folder .. " · " .. remote
		elseif folder then
			labels[session.id] = folder
		elseif remote then
			labels[session.id] = remote
		end
	end
	return labels
end

local function sync(cx: WindowCx)
	local attention = 0
	local busy = 0
	local marks: { [number]: string } = {}
	local pending: { [number]: boolean } = {}
	for _, agent in cx.agents:list() do
		local mark = mark_of(agent)
		if mark == "attention" then
			attention += 1
		elseif mark == "working" then
			busy += 1
		elseif mark == "done" then
			pending[agent.pane] = true
		end
		local tab = if mark ~= nil then cx.session:tab_of(agent.pane) else nil
		if tab ~= nil and mark ~= nil then
			local current = marks[tab]
			if current == nil or MARK_RANK[mark] > MARK_RANK[current] then
				marks[tab] = mark
			end
		end
	end
	unseen = pending

	local labels = session_labels(cx)
	local label = labels[cx.sessions:current().id]
	if attention == attention_count and busy == working_count and label == current_label
		and not changed(rail_labels, labels) and not changed(tab_marks, marks) then
		return
	end
	attention_count = attention
	working_count = busy
	tab_marks = marks
	rail_labels = labels
	current_label = label
	tern.chrome.refresh()
end

local function poll(cx: WindowCx?)
	if cx == nil then
		return
	end
	sync(cx)
	tern.timer(POLL_MS, poll)
end

tern.chrome.tab_title(function(tab: TabInfo): string?
	local mark = tab_marks[tab.id]
	local label = rail_labels[tab.session]
	if mark == nil and label == nil then
		return nil
	end
	local title = tab.name or tab.title
	if label ~= nil then
		title = label .. " / " .. title
	end
	if mark ~= nil then
		title = MARK_TEXT[mark] .. " " .. title
	end
	return title
end)

tern.chrome.status(function(_pane: StatusPaneInfo): { StatusSegment }?
	local segments: { StatusSegment } = {}
	if current_label then
		table.insert(segments, {
			icon = "folder",
			text = current_label,
			command = "plugin.workspace.overview",
		})
	end
	if attention_count > 0 then
		table.insert(segments, {
			text = needs_input(attention_count),
			tone = "warn",
			command = "plugin.nav.next_attention",
		})
	end
	if working_count > 0 then
		table.insert(segments, {
			text = working_count .. " working",
			tone = "ok",
			command = "plugin.workspace.overview",
		})
	end
	if #segments == 0 then
		return nil
	end
	return segments
end)

tern.timer(0, poll)

tern.on("focus", function(ev: { pane: number, tab: number }, cx: WindowCx)
	unseen[ev.pane] = nil
	sync(cx)
end)

tern.on("agent_finished", function(ev: AgentFinishedEvent, cx: WindowCx)
	if ev.result == "done" and cx.session:focused() ~= ev.pane then
		unseen[ev.pane] = true
	end
	sync(cx)
end)
