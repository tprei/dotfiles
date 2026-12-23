--!strict
local types = require("./types")
local view = require("./view")

type Entry = {
	state: types.State,
	cx: BlockCx,
	timers: { TimerHandle },
	reading: boolean,
	fetching: boolean,
	closed: boolean,
}

local BOARD_MS = 5000
local PRS_MS = 60000
local BOARD_TIMEOUT_MS = 20000
local PRS_TIMEOUT_MS = 50000
local OPEN_TIMEOUT_MS = 10000

local entries: { [number]: Entry } = {}

local function run(args: { string }, timeout_ms: number, done: (ProcessResult) -> ()): string?
	local argv = { "/bin/sh", "-c", 'PATH="$HOME/.local/bin:$PATH" exec "$@"', "_" }
	table.move(args, 1, #args, #argv + 1, argv)
	local ok, failure = pcall(tern.process.run, argv, { timeout_ms = timeout_ms }, done)
	return if ok then nil else tostring(failure)
end

local function script(command: string): { string }
	return { "python3", tern.plugin.dir .. "/board.py", command }
end

local function last_line(text: string): string?
	return string.match(text, "([^\r\n]+)%s*$")
end

local function apply(state: types.State, result: ProcessResult)
	if result.timed_out then
		state.error = "Reading the chats took too long"
		return
	end
	local ok, decoded = pcall(tern.json.decode, result.stdout)
	if result.status ~= 0 or not ok or type(decoded) ~= "table" or type(decoded.epics) ~= "table" then
		state.error = last_line(result.stderr) or "The board script returned nothing"
		return
	end
	state.board = decoded
	state.error = nil
end

local function own_tab(entry: Entry)
	local pane = tostring(entry.cx.pane)
	local here = "TERN_PANE=" .. pane
	run({ "env", here, "tern", "move", pane, "new-tab" }, OPEN_TIMEOUT_MS, function(result: ProcessResult)
		entry.state.placed = result.status == 0
		if entry.state.placed then
			run({ "env", here, "tern", "focus", pane }, OPEN_TIMEOUT_MS, function() end)
		end
	end)
end

local function read_board(entry: Entry)
	if entry.reading or entry.closed then
		return
	end
	entry.reading = true
	local failure = run(script("snapshot"), BOARD_TIMEOUT_MS, function(result: ProcessResult)
		entry.reading = false
		if not entry.closed then
			apply(entry.state, result)
			entry.cx:render()
			if not entry.state.placed then
				own_tab(entry)
			end
		end
	end)
	if failure ~= nil then
		entry.reading = false
		entry.state.error = failure
	end
end

local function fetch_prs(entry: Entry)
	if entry.fetching or entry.closed then
		return
	end
	entry.fetching = true
	local failure = run(script("refresh-prs"), PRS_TIMEOUT_MS, function(_result: ProcessResult)
		entry.fetching = false
		read_board(entry)
	end)
	if failure ~= nil then
		entry.fetching = false
	end
end

local function every(entry: Entry, slot: number, ms: number, work: (Entry) -> ())
	entry.timers[slot] = tern.timer(ms, function()
		if not entry.closed then
			work(entry)
			every(entry, slot, ms, work)
		end
	end)
end

local function start_lead(entry: Entry, epic: types.Epic, now: number)
	if epic.cwd == nil or types.starting(entry.state, epic, now) then
		return
	end
	entry.state.starting[epic.name] = now
	local script_text = 'exec tern new tab "$1" --cwd "$2" -- "$(command -v omp)" /skill:lead'
	local args = { "sh", "-c", script_text, "lead", epic.folder, epic.cwd }
	local failure = run(args, OPEN_TIMEOUT_MS, function(result: ProcessResult)
		if result.timed_out or result.status ~= 0 then
			entry.state.starting[epic.name] = nil
			entry.cx:toast("error", "Couldn't start a lead", last_line(result.stderr) or "Tern didn't answer")
			entry.cx:render()
		end
	end)
	if failure ~= nil then
		entry.state.starting[epic.name] = nil
		entry.cx:toast("error", "Couldn't start a lead", failure)
	end
end

local function hit(id: string, key: string): boolean
	return id == key or string.sub(id, -(#key + 1)) == "." .. key
end

local function find_chat(board: types.Board, id: string): types.Chat?
	for _, epic in board.epics do
		for _, chat in epic.chats do
			if hit(id, chat.key) then
				return chat
			end
		end
	end
	return nil
end

local function find_pr(board: types.Board, id: string): types.Pr?
	for _, group in { board.epics, board.other_prs } :: { any } do
		for _, owner in group do
			for _, pr in owner.prs do
				if hit(id, pr.key) then
					return pr
				end
			end
		end
	end
	return nil
end

tern.block.define("board", {
	font = "sans",
	init = function(cx: BlockCx, _args: { string }, saved: any): types.State
		local state: types.State =
			{ board = nil, error = nil, placed = saved ~= nil and saved.placed == true, starting = {} }
		local entry: Entry =
			{ state = state, cx = cx, timers = {}, reading = false, fetching = false, closed = false }
		entries[cx.pane] = entry
		read_board(entry)
		fetch_prs(entry)
		every(entry, 1, BOARD_MS, read_board)
		every(entry, 2, PRS_MS, fetch_prs)
		return state
	end,
	view = function(state: types.State, cx: BlockCx): BlockView
		return view(state, cx)
	end,
	event = function(state: types.State, ev: UiEvent, cx: BlockCx)
		local board = state.board
		if ev.ev ~= "action" or board == nil then
			return
		end
		if ev.act == "chat" then
			local chat = find_chat(board, ev.id)
			if chat ~= nil then
				cx:open(chat.link)
			end
		elseif ev.act == "lead" then
			for _, epic in board.epics do
				if hit(ev.id, "lead-" .. epic.key) then
					start_lead(entries[cx.pane], epic, board.now)
				end
			end
		elseif ev.act == "pr" then
			local pr = find_pr(board, ev.id)
			if pr ~= nil then
				cx:open(pr.url)
			end
		end
	end,
	save = function(state: types.State): any
		return { placed = state.placed }
	end,
	unmount = function(_state: types.State, cx: BlockCx)
		local entry = entries[cx.pane]
		if entry ~= nil then
			entry.closed = true
			for _, timer in entry.timers do
				timer:cancel()
			end
			entries[cx.pane] = nil
		end
	end,
})
