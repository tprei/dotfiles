--!strict
local store = require("./store")

type Choice = (WindowCx) -> ()
type Located = { session: ManagedSession, host_key: string }

local NO_FOLDER = "No folder"
local listeners: { (WindowCx) -> () } = {}

local folders = {}

local function trim(text: string): string
	return string.match(text, "^%s*(.-)%s*$") or ""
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
		local name = trim(text)
		if name == "" or name == NO_FOLDER then
			asked:toast("error", "Invalid folder name", "Blank names and " .. NO_FOLDER .. " are reserved")
			return
		end
		done(asked, name)
	end)
end

local function resolve(cx: WindowCx, id: number): Located?
	for _, session in cx.sessions:list() do
		if session.id == id then
			for _, host in cx.hosts:list() do
				if host.id == session.host then
					return { session = session, host_key = store.host_key(host) }
				end
			end
		end
	end
	cx:toast("error", "Session changed", "Choose the folder again")
	return nil
end

local function key_of(located: Located): string
	return store.session_key(located.host_key, located.session.name)
end

local function notify(cx: WindowCx)
	for _, listener in listeners do
		listener(cx)
	end
end

local function move_session(cx: WindowCx, session: number, folder: string?)
	local located = resolve(cx, session)
	if located == nil then
		return
	end
	local state = store.folders()
	store.assign(state, key_of(located), folder)
	store.save_folders(state)
	notify(cx)
	cx:toast("success", "Moved " .. located.session.name .. " to " .. (folder or NO_FOLDER))
end

local function pick_folder(cx: WindowCx, placeholder: string, done: (WindowCx, string) -> ())
	local items: { PickItem } = {}
	local choices: { [PickItem]: Choice } = {}
	for _, name in store.folders().names do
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

local function rename_folder(cx: WindowCx, old: string)
	ask_folder(cx, function(asked: WindowCx, name: string)
		local state = store.folders()
		if not table.find(state.names, old) then
			asked:toast("error", "That folder no longer exists")
			return
		end
		if table.find(state.names, name) then
			asked:toast("error", "There is already a folder named " .. name)
			return
		end
		store.rename_folder(state, old, name)
		store.save_folders(state)
		notify(asked)
		asked:toast("success", "Renamed " .. old .. " to " .. name)
	end)
end

local function delete_folder(cx: WindowCx, name: string)
	local state = store.folders()
	if not table.find(state.names, name) then
		cx:toast("error", "That folder no longer exists")
		return
	end
	store.delete_folder(state, name)
	store.save_folders(state)
	notify(cx)
	cx:toast("success", "Deleted " .. name, "Its sessions moved to " .. NO_FOLDER)
end

function folders.changed(fn: (cx: WindowCx) -> ())
	table.insert(listeners, fn)
end

function folders.new_folder(cx: WindowCx, session: number)
	ask_folder(cx, function(asked: WindowCx, name: string)
		move_session(asked, session, name)
	end)
end

function folders.move(cx: WindowCx, session: number)
	local located = resolve(cx, session)
	if located == nil then
		return
	end
	local state = store.folders()
	local current = state.members[key_of(located)]
	local items: { PickItem } = {}
	local choices: { [PickItem]: Choice } = {}
	for _, name in state.names do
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
end

function folders.rename(cx: WindowCx, name: string?)
	if name == nil then
		pick_folder(cx, "Rename folder", rename_folder)
		return
	end
	rename_folder(cx, name)
end

function folders.delete(cx: WindowCx, name: string?)
	if name == nil then
		pick_folder(cx, "Delete folder", delete_folder)
		return
	end
	delete_folder(cx, name)
end

function folders.rename_session(cx: WindowCx, session: number)
	local before = resolve(cx, session)
	if before == nil then
		return
	end
	cx:prompt({ value = before.session.name, placeholder = "Session name" }):next(function(text: string?, _err: string?, asked: WindowCx?)
		if text == nil or asked == nil then
			return
		end
		local name = trim(text)
		if name == "" then
			asked:toast("error", "Invalid session name", "Blank names are not allowed")
			return
		end
		local located = resolve(asked, session)
		if located == nil then
			return
		end
		local old_key = key_of(located)
		local new_key = store.session_key(located.host_key, name)
		asked.sessions:rename(session, name)
		local state = store.folders()
		if store.rekey(state, old_key, new_key) then
			store.save_folders(state)
		end
		notify(asked)
	end)
end

return folders
