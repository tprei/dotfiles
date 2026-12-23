--!strict

local keys = {}

local MODIFIER_CAPS = { "CTRL", "ALT", "⇧", "CMD" }
local MODIFIERS: { [string]: number } = { ctrl = 1, alt = 2, shift = 3, cmd = 4, super = 4 }
local NAMED: { [string]: string } = {
	enter = "⏎",
	escape = "ESC",
	esc = "ESC",
	backspace = "⌫",
	left = "←",
	right = "→",
	up = "↑",
	down = "↓",
	minus = "-",
	equal = "=",
	comma = ",",
	period = ".",
	semicolon = ";",
	quote = "'",
	slash = "/",
	backslash = "\\",
	bracket_left = "[",
	bracket_right = "]",
	pageup = "PGUP",
	pagedown = "PGDN",
}

function keys.cap(key: string): string
	return NAMED[key] or string.match(key, "^digit_(%d)$") or string.upper(string.match(key, "^key_(%a)$") or key)
end

local function step(chord: string): string
	local held: { boolean } = { false, false, false, false }
	local caps: { string } = {}
	local last = ""
	for _, part in string.split(chord, "+") do
		local modifier = MODIFIERS[part]
		if modifier then
			held[modifier] = true
		else
			last = part
		end
	end
	for at, cap in MODIFIER_CAPS do
		if held[at] then
			caps[#caps + 1] = cap
		end
	end
	if last ~= "" then
		caps[#caps + 1] = keys.cap(last)
	end
	return table.concat(caps, " ")
end

function keys.steps(chord: string): { string }
	local steps: { string } = {}
	for _, part in string.split(chord, ">") do
		steps[#steps + 1] = step(part)
	end
	return steps
end

function keys.caps(chord: string): string
	return table.concat(keys.steps(chord), " ")
end

function keys.pressed(chord: string): boolean
	return string.match(chord, "f%d+$") == nil and string.match(chord, "f%d+>") == nil
end

function keys.bound(cx: WindowCx, action: string): string?
	local found: string? = nil
	for chord, ids in cx.actions:keys() do
		if keys.pressed(chord) and table.find(ids, action) and (found == nil or chord < found) then
			found = chord
		end
	end
	return if found then keys.caps(found) else nil
end

return keys
