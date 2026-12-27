--!strict
local report = require("./report")
local types = require("./types")

type Feed = {
	windows: { types.Window },
	day: types.Day?,
	month: types.Month?,
	unread: boolean,
	quota_ms: number?,
	read_ms: number,
}

local URL = "https://openclaw.tail2fec5e.ts.net/usage/widget.json"
local KEY = "usage_limits"
local EVERY_MS = 5 * 60 * 1000
local TIMEOUT_MS = 15000
local HOUR = 60 * 60
local DAY = 24 * HOUR

local number_of = report.number
local string_of = report.string

local limits = {}

local feed: Feed? = nil
local restored = false
local loading = false
local problem: string? = nil
local asked_at: number? = nil
local listeners: { (cx: WindowCx) -> () } = {}

local function decode_window(value: any): types.Window?
	if type(value) ~= "table" then
		return nil
	end
	local provider = string_of(value.provider)
	local label = string_of(value.label)
	local short = string_of(value.short)
	local state = string_of(value.state)
	if provider == nil or label == nil or short == nil or state == nil then
		return nil
	end
	return {
		provider = provider,
		label = label,
		short = short,
		used = number_of(value.used),
		state = state,
		projected = number_of(value.projected),
		reset_ms = number_of(value.reset_ms),
		out_ms = number_of(value.cutoff_ms),
	}
end

local function decode_day(value: any): types.Day?
	if type(value) ~= "table" or type(value.total) ~= "table" then
		return nil
	end
	local usd = number_of(value.total.estimated_usd)
	local tokens = number_of(value.total.tokens)
	local hours = report.list(value.total.usd_by_hour, number_of)
	local end_ms = number_of(value.end_ms)
	if usd == nil or tokens == nil or hours == nil or end_ms == nil then
		return nil
	end
	local starts: { string } = {}
	for at = 1, #hours do
		table.insert(starts, os.date("%H:%M", end_ms // 1000 - (#hours - at + 1) * HOUR) :: string)
	end
	return { usd = usd, tokens = tokens, usd_by_hour = hours, starts = starts }
end

local function decode_month(value: any): types.Month?
	if type(value) ~= "table" or type(value.daily) ~= "table" then
		return nil
	end
	local usd = number_of(value.daily.estimated_usd)
	local tokens = number_of(value.daily.tokens)
	local days = report.list(value.daily.usd_by_day, number_of)
	local start_ms = number_of(value.daily.start_ms)
	if usd == nil or tokens == nil or days == nil or start_ms == nil then
		return nil
	end
	local dates: { string } = {}
	for at = 1, #days do
		local date = os.date("!%b %d", start_ms // 1000 + (at - 1) * DAY) :: string
		table.insert(dates, (string.gsub(date, " 0", " ")))
	end
	return { usd = usd, tokens = tokens, usd_by_day = days, dates = dates }
end

local function decode_feed(body: string): Feed?
	local ok, value = pcall(tern.json.decode, body)
	if not ok or type(value) ~= "table" or (value.schema ~= 2 and value.schema ~= 3) then
		return nil
	end
	local generated = number_of(value.generated_at_ms)
	local windows = report.list(value.windows, decode_window)
	if generated == nil or windows == nil then
		return nil
	end
	local used: { types.Window } = {}
	for _, window in windows do
		if window.used ~= nil then
			table.insert(used, window)
		end
	end
	return {
		windows = used,
		day = decode_day(value.usage),
		month = decode_month(value.usage),
		unread = type(value.lock) == "table" and string_of(value.lock.issue) ~= nil,
		quota_ms = if type(value.lock) == "table" then number_of(value.lock.updated_ms) else nil,
		read_ms = generated,
	}
end

local function restore()
	if restored then
		return
	end
	restored = true
	local stored = tern.kv.get(KEY)
	if type(stored) == "string" then
		feed = decode_feed(stored)
	end
end

local function answered(result: FetchResult)
	loading = false
	if result.error ~= nil then
		problem = if result.timed_out
			then "The usage feed took too long to answer"
			else "The usage feed could not be reached"
		return
	end
	if result.status ~= 200 then
		problem = `The usage feed answered with status {result.status}`
		return
	end
	local decoded = decode_feed(result.body)
	if decoded == nil then
		problem = "The usage feed sent something this plugin does not understand"
		return
	end
	problem = nil
	feed = decoded
	tern.kv.set(KEY, result.body)
end

function limits.reload()
	if loading then
		return
	end
	asked_at = tern.now()
	loading = true
	tern.fetch(URL, { timeout_ms = TIMEOUT_MS }, function(result: FetchResult, next: WindowCx?)
		answered(result)
		if next then
			for _, listener in listeners do
				listener(next)
			end
		end
	end)
end

function limits.refresh()
	restore()
	if asked_at == nil or tern.now() - asked_at >= EVERY_MS then
		limits.reload()
	end
end

function limits.get(): types.Limits
	restore()
	local held = feed
	return {
		windows = if held then held.windows else {},
		day = if held then held.day else nil,
		month = if held then held.month else nil,
		unread = held ~= nil and held.unread,
		quota_ms = if held then held.quota_ms else nil,
		read_ms = if held then held.read_ms else nil,
		loading = loading,
		problem = problem,
	}
end

function limits.changed(listener: (cx: WindowCx) -> ())
	table.insert(listeners, listener)
end

return limits
