--!strict

local EMOJI_SELECTOR = 0xFE0F
local WIDE: { { number } } = {
	{ 0x1100, 0x115F },
	{ 0x2E80, 0x303E },
	{ 0x3041, 0x33FF },
	{ 0x3400, 0x4DBF },
	{ 0x4E00, 0x9FFF },
	{ 0xA000, 0xA4CF },
	{ 0xAC00, 0xD7A3 },
	{ 0xF900, 0xFAFF },
	{ 0xFE30, 0xFE4F },
	{ 0xFF00, 0xFF60 },
	{ 0xFFE0, 0xFFE6 },
	{ 0x1F300, 0x1FAFF },
	{ 0x20000, 0x3FFFD },
}

local width = {}

function width.of(code: number): number
	if code < 0x1100 then
		return if code >= 0x300 and code <= 0x36F then 0 else 1
	end
	if (code >= 0x200B and code <= 0x200F) or (code >= 0xFE00 and code <= 0xFE0F) then
		return 0
	end
	for _, range in WIDE do
		if code >= range[1] and code <= range[2] then
			return 2
		end
	end
	return 1
end

function width.cells(line: string, bytes: number): number
	local total = 0
	local previous = 0
	for position, code in utf8.codes(line) do
		if position > bytes then
			break
		end
		if code == EMOJI_SELECTOR then
			if previous == 1 then
				total += 1
			end
			previous = 2
		else
			previous = width.of(code)
			total += previous
		end
	end
	return total
end

return width
