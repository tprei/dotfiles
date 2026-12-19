--!strict

type Model = { verb: string, other: string, typed: string, grab: number, trap: "modal" | "none" }

local LETTERS = "abcefhilmnopqrstvwxyz"
local KEYS: { [string]: string } = {
	space = "verb",
	["/"] = "list",
	escape = "close",
	["alt+u"] = "close",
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

local grabbed = 0

local function show(ui: PaneUI, m: Model)
	ui.text("verb", m.verb)
	ui.text("typed", m.typed)
	ui.classes("typed", if m.typed == "" then "xs-typed off" else "xs-typed")
	ui.text("keys", "Space " .. m.other .. " · / list · jk du gG scroll · Esc")
end

local function mount(ui: PaneUI, m: Model)
	ui.el("strip", "", "button")
	ui.classes("strip", "xs")
	ui.attr("strip", "aria-label", "Extrakto hints")
	ui.el("verb", "strip", "span")
	ui.classes("verb", "xs-verb")
	ui.el("typed", "strip", "span")
	ui.el("keys", "strip", "span")
	ui.classes("keys", "xs-keys")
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
