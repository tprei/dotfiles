--!strict

export type Legend = { key: string, caps: { string }, label: string }
export type Strip<M> = {
	label: string,
	keys: { [string]: string },
	legend: { Legend },
	show: (ui: PaneUI, model: M) -> (),
	mounted: ((ui: PaneUI) -> ())?,
	updated: (ui: PaneUI, model: M) -> (),
}

local LETTERS = "abcefhilmnopqrstvwxyz"
local SHARED_KEYS: { [string]: string } = {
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

local keystrip = {}

local function claim(ui: PaneUI, keys: { [string]: string })
	for chord, action in keys do
		ui.shortcut("strip", chord, "key:" .. action)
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

function keystrip.program<M>(strip: Strip<M>): PaneProgram<M>
	local function mount(ui: PaneUI, model: M)
		ui.el("strip", "", "button")
		ui.classes("strip", "wp-strip")
		ui.attr("strip", "aria-label", strip.label)
		ui.el("mode", "strip", "span")
		ui.classes("mode", "wp-mode")
		ui.el("mode/bufo", "mode", "span")
		ui.attr("mode/bufo", "aria-hidden", "true")
		ui.el("mode/verb", "mode", "span")
		ui.el("typed", "strip", "span")
		ui.classes("typed", "wp-typed")
		ui.el("say", "strip", "span")
		ui.classes("say", "wp-say")
		for _, entry in strip.legend do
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
		claim(ui, SHARED_KEYS)
		claim(ui, strip.keys)
		strip.show(ui, model)
		local mounted = strip.mounted
		if mounted ~= nil then
			mounted(ui)
		end
	end

	local function update(ui: PaneUI, model: M)
		strip.show(ui, model)
		strip.updated(ui, model)
	end

	return { mount = mount, update = update, event = event }
end

return keystrip
