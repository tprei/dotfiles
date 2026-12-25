--!strict
local SECOND = 1000
local MINUTE = 60 * SECOND
local HOUR = 60 * MINUTE
local DAY = 24 * HOUR

local duration = {}

local function pair(big: number, big_unit: string, small: number, small_unit: string): string
	if small == 0 then
		return big .. big_unit
	end
	return `{big}{big_unit} {small}{small_unit}`
end

function duration.span(ms: number): string
	if ms < MINUTE then
		return math.max(0, ms // SECOND) .. "s"
	elseif ms < HOUR then
		return ms // MINUTE .. "m"
	elseif ms < DAY then
		return pair(ms // HOUR, "h", ms % HOUR // MINUTE, "m")
	end
	return pair(ms // DAY, "d", ms % DAY // HOUR, "h")
end

function duration.took(ms: number): string
	if ms < SECOND then
		return math.floor(ms) .. " ms"
	elseif ms < MINUTE then
		return string.format("%.1fs", ms / SECOND)
	elseif ms < HOUR then
		return pair(ms // MINUTE, "m", ms % MINUTE // SECOND, "s")
	end
	return duration.span(ms)
end

return duration
