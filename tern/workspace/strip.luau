--!strict

type Model = { verb: string, typed: string, hint: string }

local LETTERS = "abcefhilmnopqrstvwxyz"
local KEYS: { [string]: string } = {
	escape = "close",
	backspace = "back",
	j = "down",
	down = "down",
	["ctrl+e"] = "down",
	k = "up",
	up = "up",
	["ctrl+y"] = "up",
	d = "half_down",
	["ctrl+d"] = "half_down",
	u = "half_up",
	["ctrl+u"] = "half_up",
	pagedown = "pgdn",
	["ctrl+f"] = "pgdn",
	pageup = "pgup",
	["ctrl+b"] = "pgup",
	g = "top",
	home = "top",
	["shift+g"] = "bottom",
	["end"] = "bottom",
}
local LEGEND: { { key: string, caps: { string }, label: string? } } = {
	{ key = "range", caps = { "V" }, label = "range" },
	{ key = "scroll", caps = { "J", "K" }, label = "scroll" },
	{ key = "half", caps = { "D", "U" }, label = "half page" },
	{ key = "close", caps = { "Esc" } },
}

local function show(ui: PaneUI, m: Model)
	ui.text("verb", m.verb)
	ui.text("typed", m.typed)
	ui.classes("typed", if m.typed == "" then "ps-typed off" else "ps-typed")
	ui.text("hint", m.hint)
end

local function mount(ui: PaneUI, m: Model)
	ui.el("strip", "", "button")
	ui.classes("strip", "ps")
	ui.attr("strip", "aria-label", "Block picker")
	ui.el("verb", "strip", "span")
	ui.classes("verb", "ps-verb")
	ui.el("typed", "strip", "span")
	ui.el("hint", "strip", "span")
	ui.classes("hint", "ps-hint")
	ui.el("keys", "strip", "span")
	ui.classes("keys", "ps-keys")
	for _, entry in LEGEND do
		local group = "keys/" .. entry.key
		ui.el(group, "keys", "span")
		ui.classes(group, "ps-k")
		for at, cap in entry.caps do
			local id = group .. "/" .. at
			ui.el(id, group, "kbd")
			ui.classes(id, "ps-cap")
			ui.text(id, cap)
		end
		local label = entry.label
		if label then
			local id = group .. "/l"
			ui.el(id, group, "span")
			ui.text(id, label)
		end
	end
	ui.bind("strip", "blur")
	for at = 1, #LETTERS do
		local letter = string.sub(LETTERS, at, at)
		ui.shortcut("strip", letter, "letter:" .. letter)
	end
	for chord, action in KEYS do
		ui.shortcut("strip", chord, "key:" .. action)
	end
	show(ui, m)
end

local function update(ui: PaneUI, m: Model)
	show(ui, m)
	ui.focus("strip")
end

local function event(ui: PaneUI, ev: PaneEvent)
	if ev.ev == "blur" then
		ui.send("strip", "blur", "")
	elseif ev.ev == "shortcut" then
		local name, value = string.match(ev.value, "^(%a+):(.+)$")
		if name and value then
			ui.send("strip", name, value)
		end
	end
end

local program: PaneProgram<Model> = {
	mount = mount,
	update = update,
	event = event,
}

return program
