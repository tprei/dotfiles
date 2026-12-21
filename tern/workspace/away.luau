--!strict
local rail = require("./rail")
local nav = require("./nav")

export type Kind = "asked" | "failed" | "done"
export type Record = { pane: number, kind: Kind, at: number }

local AWAY_SECONDS = 900
local RANK: { [string]: number } = { asked = 1, failed = 2, done = 3 }
local SAID: { [string]: string } = {
	asked = "asked you a question",
	failed = "stopped with an error",
	done = "finished",
}

local away = {}
local records: { [number]: Record } = {}
local last_focus: number? = nil
local open_questions: ((cx: WindowCx) -> ())? = nil

local function clock(): number
	return os.time()
end

local function ago(seconds: number): string
	if seconds < 60 then
		return "just now"
	elseif seconds < 3600 then
		return math.floor(seconds / 60) .. "m ago"
	elseif seconds < 86400 then
		return math.floor(seconds / 3600) .. "h ago"
	end
	return math.floor(seconds / 86400) .. "d ago"
end

local function span(seconds: number): string
	local count, unit = math.max(1, math.floor(seconds / 60)), "minute"
	if seconds >= 86400 then
		count, unit = math.floor(seconds / 86400), "day"
	elseif seconds >= 3600 then
		count, unit = math.floor(seconds / 3600), "hour"
	end
	return count .. " " .. unit .. (if count == 1 then "" else "s")
end

function away.finished(pane: number, result: string, focused: number?)
	if (result == "done" or result == "failed") and pane ~= focused then
		records[pane] = { pane = pane, kind = result, at = clock() }
	end
end

function away.state(pane: number, new: string, focused: number?)
	local held = records[pane]
	if new == "waiting_input" then
		if pane ~= focused then
			records[pane] = { pane = pane, kind = "asked", at = clock() }
		end
	elseif held ~= nil and held.kind == "asked" then
		records[pane] = nil
	end
end

function away.closed(pane: number)
	records[pane] = nil
end

function away.items(now: number): ({ PickItem }, number?)
	local items: { PickItem } = {}
	local oldest: number? = nil
	local last = rail.state.last
	local built = rail.state.rail
	if last == nil or built == nil then
		return items, oldest
	end
	local asked = 0
	for _, group in built.groups do
		local rows: { Record } = {}
		for _, item in group.items do
			local pane = tonumber(string.sub(item.id, 2))
			local record = if pane ~= nil and string.sub(item.id, 1, 1) == "a" then records[pane] else nil
			if record ~= nil and last.seen[record.pane] ~= nil then
				table.insert(rows, record)
			end
		end
		table.sort(rows, function(a: Record, b: Record): boolean
			if RANK[a.kind] ~= RANK[b.kind] then
				return RANK[a.kind] < RANK[b.kind]
			elseif a.at ~= b.at then
				return a.at < b.at
			end
			return a.pane < b.pane
		end)
		for _, record in rows do
			if record.kind == "asked" then
				asked += 1
			end
			if oldest == nil or record.at < oldest then
				oldest = record.at
			end
			table.insert(items, {
				label = last.seen[record.pane].title,
				detail = SAID[record.kind] .. " " .. ago(now - record.at),
				group = group.name,
				act = "go",
				pane = record.pane,
			})
		end
	end
	if asked >= 2 then
		table.insert(items, 1, { label = "Answer " .. asked .. " questions", group = "Next", act = "questions" })
	end
	return items, oldest
end

function away.open(cx: WindowCx)
	local now = clock()
	local items, oldest = away.items(now)
	if #items == 0 or oldest == nil then
		cx:toast("info", "Nothing happened while you were away")
		return
	end
	cx:pick({
		items = items,
		placeholder = "While you were away, " .. span(now - oldest),
		action = "go",
	}):next(function(choice: PickItem?, _err: string?, picked: WindowCx?)
		if choice == nil or picked == nil then
			return
		end
		if choice.act == "questions" then
			local run = open_questions
			if run ~= nil then
				run(picked)
			end
		else
			nav.open_item(picked, "a" .. choice.pane)
			rail.sync(picked)
		end
	end)
end

function away.focus(cx: WindowCx, pane: number): boolean
	records[pane] = nil
	local now = clock()
	local before = last_focus
	last_focus = now
	if before == nil or now - before < AWAY_SECONDS or next(records) == nil then
		return false
	end
	local items = away.items(now)
	if #items == 0 then
		return false
	end
	away.open(cx)
	return true
end

function away.setup(questions: (cx: WindowCx) -> ())
	open_questions = questions
	tern.command({ id = "catch_up", title = "Show what agents did while you were away", icon = "workspace-rail", run = away.open })
end

return away
