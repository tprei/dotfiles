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
local LEGEND: { { key: string, caps: { string }, label: string } } = {
	{ key = "range", caps = { "V" }, label = "range" },
	{ key = "scroll", caps = { "J", "K" }, label = "scroll" },
	{ key = "close", caps = { "ESC" }, label = "close" },
}
local BUFO: { [string]: string } = { Copy = "copy", Comment = "compose", ["Ask the advisor"] = "search" }

local function show(ui: PaneUI, m: Model)
	ui.classes("mode/bufo", "bufo b-" .. (BUFO[m.verb] or "compose"))
	ui.text("mode/verb", m.verb)
	ui.text("typed", string.upper(m.typed))
	ui.text("say", if m.typed == "" then m.hint else "Type the second letter")
end

local function mount(ui: PaneUI, m: Model)
	ui.el("strip", "", "button")
	ui.classes("strip", "wp-strip")
	ui.attr("strip", "aria-label", "Pick a block")
	ui.el("mode", "strip", "span")
	ui.classes("mode", "wp-mode")
	ui.el("mode/bufo", "mode", "span")
	ui.attr("mode/bufo", "aria-hidden", "true")
	ui.el("mode/verb", "mode", "span")
	ui.el("typed", "strip", "span")
	ui.classes("typed", "wp-typed")
	ui.el("say", "strip", "span")
	ui.classes("say", "wp-say")
	for _, entry in LEGEND do
		ui.el(entry.key, "strip", "span")
		ui.classes(entry.key, "wp-hint")
		local caps = entry.key .. "/caps"
		ui.el(caps, entry.key, "span")
		ui.classes(caps, "wp-caps")
		for at, cap in entry.caps do
			local id = caps .. "/" .. at
			ui.el(id, caps, "kbd")
			ui.classes(id, "wp-cap")
			ui.text(id, cap)
		end
		ui.el(entry.key .. "/label", entry.key, "span")
		ui.text(entry.key .. "/label", entry.label)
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
