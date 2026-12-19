--!strict
local scan = require("./scan")

export type Verb = "copy" | "paste"
export type Deliver = (cx: WindowCx, verb: Verb, text: string) -> ()

type Group = { kind: scan.Kind, title: string, icon: string?, cap: number }
type Job = {
	origin: number,
	verb: Verb,
	deliver: Deliver,
	panes: { PaneInfo },
	pane_at: number,
	lines: { string },
	line_at: number,
	source: string?,
	seen: { [string]: boolean },
	found: { [scan.Kind]: { PickItem } },
	want: scan.Want,
	open: number,
}

local MAX_LINES = 2000
local MAX_CHARS = 64000
local MAX_LINE_BYTES = 8192
local SLICE_SECONDS = 0.012
local GROUPS: { Group } = {
	{ kind = "url", title = "URLs", icon = "globe", cap = 300 },
	{ kind = "path", title = "Paths", icon = "file", cap = 600 },
	{ kind = "quote", title = "Quoted", cap = 300 },
	{ kind = "word", title = "Words", cap = 1500 },
	{ kind = "line", title = "Lines", cap = 300 },
}
local GROUP_OF: { [scan.Kind]: Group } = {}
for _, group in GROUPS do
	GROUP_OF[group.kind] = group
end

local list = {}

local running = false

function list.busy(): boolean
	return running
end

local function finish(cx: WindowCx, job: Job)
	local items: { PickItem } = {}
	for _, group in GROUPS do
		for _, item in job.found[group.kind] do
			items[#items + 1] = item
		end
	end
	if #items == 0 then
		running = false
		cx:toast("info", "Nothing to extract in this tab")
		return
	end
	cx:pick({ items = items, placeholder = "Extract from this tab", action = job.verb }):next(function(choice, _, next_cx)
		running = false
		if choice ~= nil and next_cx ~= nil then
			job.deliver(next_cx, job.verb, choice.label)
		end
	end)
end

local function bounded(line: string): string
	if #line <= MAX_LINE_BYTES then
		return line
	end
	local cut = MAX_LINE_BYTES
	while cut > 0 and bit32.band(string.byte(line, cut + 1), 0xC0) == 0x80 do
		cut -= 1
	end
	return string.sub(line, 1, cut)
end

local function take(job: Job, line: string)
	for _, token in scan.tokens(bounded(line), job.want) do
		local group = GROUP_OF[token.kind]
		local found = job.found[token.kind]
		if job.seen[token.text] == nil and #found < group.cap then
			job.seen[token.text] = true
			found[#found + 1] = { label = token.text, group = group.title, icon = group.icon, detail = job.source }
			if #found == group.cap then
				job.want[token.kind] = false
				job.open -= 1
			end
		end
	end
end

local function next_pane(cx: WindowCx, job: Job): boolean
	job.pane_at += 1
	local pane = job.panes[job.pane_at]
	if pane == nil then
		return false
	end
	local read = cx.session:read(pane.pane, { lines = MAX_LINES, max_chars = MAX_CHARS })
	if type(read) == "table" and (read.kind == "terminal" or read.kind == "agent") then
		job.lines = read.lines
	else
		job.lines = {}
	end
	job.line_at = #job.lines
	job.source = if pane.pane == job.origin then nil else pane.title
	return true
end

local function advance(cx: WindowCx, job: Job, again: (cx: WindowCx, job: Job) -> ())
	local started = os.clock()
	while os.clock() - started < SLICE_SECONDS do
		if job.open == 0 then
			finish(cx, job)
			return
		end
		if job.line_at < 1 then
			if not next_pane(cx, job) then
				finish(cx, job)
				return
			end
		else
			take(job, job.lines[job.line_at])
			job.line_at -= 1
		end
	end
	tern.timer(0, function(next_cx: WindowCx?)
		if next_cx == nil then
			running = false
			return
		end
		again(next_cx, job)
	end)
end

local function step(cx: WindowCx, job: Job)
	local failure: string? = nil
	local ok = xpcall(function()
		advance(cx, job, step)
	end, function(e)
		failure = tostring(e)
	end)
	if not ok then
		running = false
		cx:toast("error", "Extrakto couldn't list this tab", failure)
	end
end

function list.open(cx: WindowCx, origin: PaneInfo, verb: Verb, deliver: Deliver)
	local panes: { PaneInfo } = { origin }
	for _, pane in cx.session:panes() do
		local text = pane.kind == "terminal" or pane.kind == "agent"
		if text and pane.pane ~= origin.pane and pane.tab == origin.tab and pane.parked ~= true then
			panes[#panes + 1] = pane
		end
	end
	local found: { [scan.Kind]: { PickItem } } = {}
	local want: scan.Want = {}
	for _, group in GROUPS do
		found[group.kind] = {}
		want[group.kind] = true
	end
	running = true
	step(cx, {
		origin = origin.pane,
		verb = verb,
		deliver = deliver,
		panes = panes,
		pane_at = 0,
		lines = {},
		line_at = 0,
		source = nil,
		seen = {},
		found = found,
		want = want,
		open = #GROUPS,
	})
end

return list
