--!strict

type Model = { verb: string, other: string, typed: string, grab: number, trap: "modal" | "none" }

local LETTERS = "abcefhilmnopqrstvwxyz"
local KEYS: { [string]: string } = {
	space = "verb",
	["/"] = "list",
	escape = "close",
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
	pagedown = "page_down",
	["ctrl+f"] = "page_down",
	pageup = "page_up",
	["ctrl+b"] = "page_up",
	g = "top",
	home = "top",
	["shift+g"] = "bottom",
	["end"] = "bottom",
}

local LEGEND: { { key: string, caps: { string }, label: string } } = {
	{ key = "other", caps = { "SPACE" }, label = "" },
	{ key = "list", caps = { "/" }, label = "list" },
	{ key = "scroll", caps = { "J", "K" }, label = "scroll" },
	{ key = "close", caps = { "ESC" }, label = "close" },
}

local grabbed = 0

local function show(ui: PaneUI, m: Model)
	ui.classes("mode/bufo", if m.verb == "Copy" then "bufo b-copy" else "bufo b-send")
	ui.text("mode/verb", m.verb)
	ui.text("typed", string.upper(m.typed))
	ui.text("say", if m.typed == "" then "Type the letters" else "Type the second letter")
	ui.text("other/label", m.other)
end

local function mount(ui: PaneUI, m: Model)
	ui.el("strip", "", "button")
	ui.classes("strip", "wp-strip")
	ui.attr("strip", "aria-label", "Extract with letters")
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
	if m.grab ~= grabbed then
		grabbed = m.grab
		ui.layer("strip", "popover", { trap = m.trap, focus = "strip" })
		ui.focus("strip")
	end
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
