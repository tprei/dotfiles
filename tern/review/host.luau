--!strict
local view = require("./view")

type Line = { sign: string, old: number?, new: number?, text: string }
type Kind = "code" | "config" | "test" | "docs" | "generated"
type Hunk = { at: number, trivial: boolean }
type File = {
	path: string,
	status: string,
	added: number,
	removed: number,
	digest: string,
	lang: string?,
	kind: Kind,
	important: boolean,
	lines: { Line },
	hunks: { Hunk },
}
type Omitted = { kind: Kind, count: number }
type State = {
	cwd: string,
	origin: number,
	title: string,
	base: string,
	branch: string,
	files: { File },
	mode: "important" | "all",
	shown: { File },
	omitted: { Omitted },
	file: number,
	rows: { Line },
	jumps: { number },
	line: number,
	anchor: number?,
	top: number,
	page: number,
	reviewed: { [string]: string },
	marks: { [string]: number },
	status: "loading" | "ready" | "clean" | "error",
	error: string?,
	applied: string?,
	wanted: string,
}
type Entry = { state: State, cx: BlockCx, timer: TimerHandle?, loading: boolean, closed: boolean }

local RELOAD_MS = 10000
local RUN_TIMEOUT_MS = 20000
local QUOTE_BYTES = 4000
local CHROME_ROWS = 7
local MIN_PAGE = 3
local FROM_WINDOWS = 'file=$(wslpath -u "$1"); shift; set -- "$file" "$@"; '
local KINDS: { Kind } = { "test" :: Kind, "docs" :: Kind, "generated" :: Kind, "config" :: Kind, "code" :: Kind }

local blocks: { [number]: Entry } = {}

local function command(args: { string }): { string }
	local script = tern.plugin.dir .. "/review.py"
	local launch = 'exec python3 "$@"'
	local argv: { string }
	if tern.runtime.os == "windows" then
		local path = string.gsub(string.gsub(script, "^\\\\%?\\UNC\\", "\\\\"), "^\\\\%?\\", "")
		argv = { "wsl.exe", "--exec", "/bin/sh", "-lc", FROM_WINDOWS .. launch, "_", path }
	else
		argv = { tern.getenv("SHELL") or "/bin/sh", "-lc", launch, "_", script }
	end
	for _, arg in args do
		table.insert(argv, arg)
	end
	return argv
end

local function decode_line(value: any): Line?
	if type(value) ~= "table" or type(value.sign) ~= "string" or type(value.text) ~= "string" then
		return nil
	end
	return {
		sign = value.sign,
		old = if type(value.old) == "number" then value.old else nil,
		new = if type(value.new) == "number" then value.new else nil,
		text = value.text,
	}
end

local function decode_kind(value: any): Kind?
	for _, kind in KINDS do
		if value == kind then
			return kind
		end
	end
	return nil
end

local function decode_file(value: any): File?
	if
		type(value) ~= "table"
		or type(value.path) ~= "string"
		or type(value.status) ~= "string"
		or type(value.added) ~= "number"
		or type(value.removed) ~= "number"
		or type(value.digest) ~= "string"
		or type(value.important) ~= "boolean"
		or type(value.lines) ~= "table"
		or type(value.hunks) ~= "table"
	then
		return nil
	end
	local kind = decode_kind(value.kind)
	if kind == nil then
		return nil
	end
	local lines: { Line } = {}
	for _, raw in value.lines do
		local line = decode_line(raw)
		if line ~= nil then
			lines[#lines + 1] = line
		end
	end
	local hunks: { Hunk } = {}
	for _, raw in value.hunks do
		if
			type(raw) == "table"
			and type(raw.at) == "number"
			and type(raw.trivial) == "boolean"
			and raw.at >= 1
			and raw.at <= #lines
		then
			hunks[#hunks + 1] = { at = raw.at, trivial = raw.trivial }
		end
	end
	return {
		path = value.path,
		status = value.status,
		added = value.added,
		removed = value.removed,
		digest = value.digest,
		lang = if type(value.lang) == "string" then value.lang else nil,
		kind = kind,
		important = value.important,
		lines = lines,
		hunks = hunks,
	}
end

local function number_of(line: Line): number?
	return line.new or line.old
end

local function mark_of(line: Line): string?
	if line.new ~= nil then
		return tostring(line.new)
	end
	return if line.old ~= nil then "-" .. line.old else nil
end

local function marked(state: State, file: File, from: number, to: number): boolean
	for at = from, to do
		local mark = mark_of(file.lines[at])
		if mark ~= nil and state.marks[file.path .. ":" .. mark] ~= nil then
			return true
		end
	end
	return false
end

local function fold(state: State, file: File): ({ Line }, { number })
	local foldable = false
	if state.mode == "important" then
		for _, hunk in file.hunks do
			foldable = foldable or not hunk.trivial
		end
	end
	local rows: { Line } = {}
	local jumps: { number } = {}
	local copied = 0
	local skipped = 0
	local function copy(to: number)
		for at = copied + 1, to do
			rows[#rows + 1] = file.lines[at]
		end
		copied = to
	end
	local function flush()
		if skipped > 0 then
			local noun = if skipped == 1 then "hunk" else "hunks"
			rows[#rows + 1] = { sign = "@", old = nil, new = nil, text = `{skipped} trivial {noun} skipped` }
			skipped = 0
		end
	end
	for index, hunk in file.hunks do
		local after = file.hunks[index + 1]
		local last = if after ~= nil then after.at - 1 else #file.lines
		if after == nil and last > hunk.at and file.lines[last].sign == "@" then
			last -= 1
		end
		if foldable and hunk.trivial and not marked(state, file, hunk.at, last) then
			copy(hunk.at - 1)
			skipped += 1
			copied = last
		else
			flush()
			copy(hunk.at - 1)
			jumps[#jumps + 1] = #rows + 1
			copy(last)
		end
	end
	flush()
	copy(#file.lines)
	return rows, jumps
end

local function find_row(rows: { Line }, wanted: Line?): number?
	if wanted == nil then
		return nil
	end
	for at, line in rows do
		if line.sign == wanted.sign and line.old == wanted.old and line.new == wanted.new and line.text == wanted.text then
			return at
		end
	end
	return nil
end

local function show_file(state: State, index: number)
	local file = state.shown[index]
	if file ~= nil then
		state.file = index
		state.rows, state.jumps = fold(state, file)
		state.line = 1
		state.top = 0
		state.anchor = nil
	end
end

local function commented_paths(state: State): { [string]: boolean }
	local commented: { [string]: boolean } = {}
	for key in state.marks do
		local path = string.match(key, "^(.*):%-?%d+$")
		if path ~= nil then
			commented[path] = true
		end
	end
	return commented
end

local function listed(state: State, file: File, commented: { [string]: boolean }): boolean
	return state.mode == "all" or file.important or commented[file.path] == true
end

local function lingering(state: State): boolean
	local commented = commented_paths(state)
	for index, file in state.shown do
		if index ~= state.file and not listed(state, file, commented) then
			return true
		end
	end
	return false
end

local function refresh(state: State, pin: boolean)
	local current = state.shown[state.file]
	local line = state.rows[state.line]
	local anchor = if state.anchor ~= nil then state.rows[state.anchor] else nil
	local commented = commented_paths(state)
	local open: { File } = {}
	local done: { File } = {}
	local hidden: { [Kind]: number } = {}
	for _, file in state.files do
		local pinned = pin and current ~= nil and file.path == current.path
		if listed(state, file, commented) or pinned then
			table.insert(if state.reviewed[file.path] == file.digest then done else open, file)
		else
			hidden[file.kind] = (hidden[file.kind] or 0) + 1
		end
	end
	for _, file in done do
		table.insert(open, file)
	end
	local omitted: { Omitted } = {}
	for _, kind in KINDS do
		local count = hidden[kind]
		if count ~= nil then
			omitted[#omitted + 1] = { kind = kind, count = count }
		end
	end
	state.shown = open
	state.omitted = omitted
	for index, file in open do
		if current ~= nil and file.path == current.path then
			state.file = index
			state.rows, state.jumps = fold(state, file)
			state.line = find_row(state.rows, line) or state.line
			state.anchor = if file.digest == current.digest then find_row(state.rows, anchor) else nil
			return
		end
	end
	state.rows, state.jumps = {}, {}
	state.file = 1
	show_file(state, 1)
end

local function fit(state: State, rows: number)
	state.page = math.max(MIN_PAGE, rows - CHROME_ROWS)
	local count = #state.rows
	state.line = math.max(1, math.min(state.line, math.max(1, count)))
	if state.line <= state.top then
		state.top = state.line - 1
	elseif state.line > state.top + state.page then
		state.top = state.line - state.page
	end
	state.top = math.max(0, math.min(state.top, math.max(0, count - state.page)))
end

local function fail(state: State, message: string)
	state.status = "error"
	state.error = message
	state.applied = nil
end

local function apply(state: State, result: ProcessResult): boolean
	if result.timed_out then
		fail(state, "Timed out reading the changes")
		return true
	end
	local digest = tern.sha256(result.stdout)
	if digest == state.applied then
		if not lingering(state) then
			return false
		end
		refresh(state, true)
		return true
	end
	local ok, decoded = pcall(tern.json.decode, result.stdout)
	if not ok or type(decoded) ~= "table" then
		local detail = string.match(result.stderr, "[^\r\n]+")
		fail(state, detail or "Couldn't read the changes")
		return true
	end
	if type(decoded.error) == "string" then
		fail(state, decoded.error)
		return true
	end
	local files: { File } = {}
	if type(decoded.files) == "table" then
		for _, raw in decoded.files do
			local file = decode_file(raw)
			if file ~= nil then
				files[#files + 1] = file
			end
		end
	end
	state.files = files
	refresh(state, true)
	state.base = if type(decoded.base) == "string" then decoded.base else state.wanted
	state.branch = if type(decoded.branch) == "string" then decoded.branch else ""
	state.error = nil
	state.status = if #files == 0 then "clean" else "ready"
	state.applied = digest
	return true
end

local function load(entry: Entry)
	if entry.loading or entry.closed then
		return
	end
	local state = entry.state
	local failure: string? = nil
	local ok = xpcall(function()
		tern.process.run(command({ state.cwd, state.wanted }), { timeout_ms = RUN_TIMEOUT_MS }, function(result: ProcessResult)
			entry.loading = false
			if entry.closed then
				return
			end
			if apply(state, result) then
				fit(state, entry.cx.rows)
				entry.cx:render()
			end
		end)
	end, function(e)
		failure = tostring(e)
	end)
	if ok then
		entry.loading = true
	else
		fail(state, failure or "Couldn't start the review script")
	end
end

local function schedule(entry: Entry)
	entry.timer = tern.timer(RELOAD_MS, function()
		if entry.closed then
			return
		end
		load(entry)
		schedule(entry)
	end)
end

local function encode(text: string): string
	return (string.gsub(text, "[^%w%._~%-]", function(char: string): string
		return string.format("%%%02X", string.byte(char))
	end))
end

local function decode(text: string): string
	return (string.gsub(text, "%%(%x%x)", function(hex: string): string
		return string.char(tonumber(hex, 16) or 0)
	end))
end

local function comment(state: State, cx: BlockCx): boolean
	local file = state.shown[state.file]
	if file == nil then
		return false
	end
	local from = math.min(state.anchor or state.line, state.line)
	local to = math.max(state.anchor or state.line, state.line)
	local rows: { string } = {}
	local first: number? = nil
	local last: number? = nil
	local mark: string? = nil
	for at = from, to do
		local line = state.rows[at]
		local number = if line == nil or line.sign == "@" then nil else number_of(line)
		if line ~= nil and number ~= nil then
			mark = mark or mark_of(line)
			first = first or number
			last = number
			rows[#rows + 1] = line.sign .. line.text
		end
	end
	if first == nil or last == nil or mark == nil then
		return false
	end
	local where = if first == last then tostring(first) else first .. "-" .. last
	local text = string.sub(file.path .. ":" .. where .. "\n" .. table.concat(rows, "\n"), 1, QUOTE_BYTES)
	local cut = utf8.len(text)
	while cut == nil and #text > 0 do
		text = string.sub(text, 1, #text - 1)
		cut = utf8.len(text)
	end
	cx:open(
		"workspace://quote?origin="
			.. state.origin
			.. "&path="
			.. encode(file.path)
			.. "&line="
			.. mark
			.. "&text="
			.. encode(text)
	)
	state.anchor = nil
	return true
end

local function move_line(state: State, delta: number)
	state.line = math.max(1, math.min(#state.rows, state.line + delta))
end

local function move_hunk(state: State, forward: boolean)
	if forward then
		for _, at in state.jumps do
			if at > state.line then
				state.line = at
				return
			end
		end
	else
		for index = #state.jumps, 1, -1 do
			if state.jumps[index] < state.line then
				state.line = state.jumps[index]
				return
			end
		end
	end
end

local function toggle_reviewed(state: State)
	local file = state.shown[state.file]
	if file == nil then
		return
	end
	local was = state.reviewed[file.path] == file.digest
	local place = state.file
	if was then
		state.reviewed[file.path] = nil
		refresh(state, true)
		return
	end
	state.reviewed[file.path] = file.digest
	refresh(state, true)
	for _, index in { place, 1 } do
		local other = state.shown[index]
		if other ~= nil and state.reviewed[other.path] ~= other.digest then
			show_file(state, index)
			return
		end
	end
end

local function on_key(state: State, key: Key, cx: BlockCx): boolean?
	local entry = blocks[cx.pane]
	local char = key.text or key.name
	if key.ctrl and (key.name == "d" or key.name == "u") then
		move_line(state, if key.name == "d" then state.page // 2 else -(state.page // 2))
	elseif key.ctrl or key.alt or key.meta then
		return false
	elseif char == "j" or key.name == "down" then
		move_line(state, 1)
	elseif char == "k" or key.name == "up" then
		move_line(state, -1)
	elseif char == "]" then
		move_hunk(state, true)
	elseif char == "[" then
		move_hunk(state, false)
	elseif char == "n" then
		show_file(state, state.file + 1)
	elseif char == "p" then
		show_file(state, state.file - 1)
	elseif char == "v" then
		state.anchor = if state.anchor == nil then state.line else nil
	elseif char == "R" or (key.shift and key.name == "r") then
		if entry ~= nil then
			load(entry)
		end
	elseif char == "r" then
		toggle_reviewed(state)
	elseif char == "a" then
		state.mode = if state.mode == "all" then "important" else "all"
		refresh(state, false)
	elseif char == "m" or key.name == "enter" then
		if not comment(state, cx) then
			return false
		end
	elseif key.name == "escape" then
		if state.anchor == nil then
			return false
		end
		state.anchor = nil
	elseif char == "q" then
		cx:exit(0)
		return false
	else
		return false
	end
	fit(state, cx.rows)
	return true
end

tern.block.define("diff", {
	init = function(cx: BlockCx, args: { string }, saved: any): State
		local restored = if type(saved) == "table" then saved else {}
		local reviewed: { [string]: string } = {}
		if type(restored.reviewed) == "table" then
			for path, digest in restored.reviewed do
				if type(path) == "string" and type(digest) == "string" then
					reviewed[path] = digest
				end
			end
		end
		local cwd = args[1] or (if type(restored.cwd) == "string" then restored.cwd else cx.cwd) or ""
		local state: State = {
			cwd = cwd,
			origin = tonumber(args[2]) or (if type(restored.origin) == "number" then restored.origin else 0),
			title = args[4] or (if type(restored.title) == "string" then restored.title else "Review"),
			base = "",
			branch = "",
			files = {},
			mode = if restored.mode == "all" then "all" else "important",
			shown = {},
			omitted = {},
			file = 1,
			rows = {},
			jumps = {},
			line = 1,
			anchor = nil,
			top = 0,
			page = MIN_PAGE,
			reviewed = reviewed,
			marks = {},
			status = "loading",
			error = nil,
			applied = nil,
			wanted = args[3] or (if type(restored.base) == "string" then restored.base else ""),
		}
		fit(state, cx.rows)
		local entry: Entry = { state = state, cx = cx, timer = nil, loading = false, closed = false }
		blocks[cx.pane] = entry
		load(entry)
		schedule(entry)
		return state
	end,
	view = function(state: State, cx: BlockCx): BlockView
		return view(state, cx)
	end,
	title = function(state: State): string?
		return "Review · " .. state.title
	end,
	key = on_key,
	event = function(state: State, ev: UiEvent, cx: BlockCx)
		if ev.ev ~= "action" or ev.act ~= "marks" or type(ev.value) ~= "string" then
			return
		end
		local marks: { [string]: number } = {}
		for key in string.gmatch(decode(ev.value), "[^\n]+") do
			marks[key] = (marks[key] or 0) + 1
		end
		state.marks = marks
		refresh(state, true)
		fit(state, cx.rows)
	end,
	resize = function(state: State, _cols: number, rows: number, _cx: BlockCx)
		fit(state, rows)
	end,
	save = function(state: State): any
		return {
			cwd = state.cwd,
			origin = state.origin,
			title = state.title,
			base = state.wanted,
			mode = state.mode,
			reviewed = state.reviewed,
		}
	end,
	unmount = function(_state: State, cx: BlockCx)
		local entry = blocks[cx.pane]
		if entry ~= nil then
			entry.closed = true
			local timer = entry.timer
			if timer ~= nil then
				timer:cancel()
			end
			blocks[cx.pane] = nil
		end
	end,
})

