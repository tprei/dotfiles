--!strict

type Model = { verb: string, other: string, typed: string }

local LETTERS = "abcdefghijklmnopqrstuvwxyz"

local function show(ui: PaneUI, m: Model)
	ui.text("verb", m.verb)
	ui.text("typed", m.typed)
	ui.classes("typed", if m.typed == "" then "xs-typed off" else "xs-typed")
	ui.text("keys", "Space " .. m.other .. " · / list · Esc")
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
	ui.shortcut("strip", "space", "key:verb")
	ui.shortcut("strip", "/", "key:list")
	ui.shortcut("strip", "escape", "key:close")
	show(ui, m)
	ui.focus("strip")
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
