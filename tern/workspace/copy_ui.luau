--!strict

type Mode = "normal" | "visual" | "line" | "search"
type CopyModel = { mode: Mode, query: string, hint: string, serial: number }

local MODES: { [Mode]: { chip: string, name: string } } = {
	normal = { chip = "COPY", name = "Copy mode" },
	visual = { chip = "VISUAL", name = "Visual mode" },
	line = { chip = "V-LINE", name = "Visual line mode" },
	search = { chip = "SEARCH", name = "Search" },
}
local LEGEND: { { cap: string, label: string? } } = {
	{ cap = "hjkl", label = "move" },
	{ cap = "w b e", label = "words" },
	{ cap = "v", label = "select" },
	{ cap = "y", label = "copy" },
	{ cap = "c", label = "comment" },
	{ cap = "/", label = "search" },
	{ cap = "Esc" },
}
local NORMAL_CHORDS = {
	"escape",
	"enter",
	"left",
	"right",
	"up",
	"down",
	"h",
	"j",
	"k",
	"l",
	"w",
	"b",
	"e",
	"v",
	"y",
	"c",
	"g",
	"n",
	"q",
	"shift+v",
	"shift+g",
	"shift+n",
	"0",
	"shift+4",
	"shift+6",
	"shift+[",
	"shift+]",
	"shift+9",
	"shift+0",
	"/",
	"ctrl+d",
	"ctrl+u",
	"ctrl+e",
	"ctrl+y",
	"ctrl+f",
	"ctrl+b",
	"ctrl+h",
	"ctrl+j",
	"ctrl+k",
	"ctrl+l",
}
local SEARCH_CHORDS = {
	"escape",
	"enter",
	"space",
	"backspace",
	"ctrl+h",
	"ctrl+j",
	"ctrl+k",
	"ctrl+l",
	"-",
	".",
	"/",
	",",
	";",
	"'",
	"=",
	"[",
	"]",
	"shift+-",
	"shift+;",
	"shift+9",
	"shift+0",
	"shift+1",
	"shift+/",
	"shift+'",
}
for code = 97, 122 do
	table.insert(SEARCH_CHORDS, string.char(code))
end
for digit = 0, 9 do
	table.insert(SEARCH_CHORDS, tostring(digit))
end

local UPPER_CHORDS: { string } = {}
for code = 97, 122 do
	table.insert(UPPER_CHORDS, "shift+" .. string.char(code))
end

local current: CopyModel? = nil
local claimed: { string } = {}

local function claim(ui: PaneUI, chords: { string })
	if claimed == chords then
		return
	end
	for _, chord in claimed do
		ui.shortcut("strip", chord, nil)
	end
	for _, chord in chords do
		ui.shortcut("strip", chord, chord)
	end
	for _, chord in UPPER_CHORDS do
		ui.shortcut("wrap", chord, if chords == SEARCH_CHORDS then chord else nil)
	end
	claimed = chords
end

local function show(ui: PaneUI, m: CopyModel)
	local prior = current
	if prior == nil or m.mode ~= prior.mode then
		claim(ui, if m.mode == "search" then SEARCH_CHORDS else NORMAL_CHORDS)
		local mode = MODES[m.mode]
		ui.text("mode", mode.chip)
		ui.attr("strip", "aria-label", mode.name)
		ui.attr(
			"strip",
			"aria-describedby",
			if m.mode == "search" then "copy-query copy-hint copy-keys" else "copy-hint copy-keys"
		)
		ui.classes("search", if m.mode == "search" then "wc-search" else "wc-search off")
	end
	if prior == nil or m.query ~= prior.query then
		ui.text("query", m.query)
		ui.attr("search", "title", m.query)
	end
	if prior == nil or m.hint ~= prior.hint then
		ui.text("hint", m.hint)
		ui.attr("hint", "title", m.hint)
		ui.classes("hint", if m.hint == "" then "wc-hint off" else "wc-hint")
	end
	current = m
end

local function mount(ui: PaneUI, m: CopyModel)
	ui.el("wrap", "", "div")
	ui.el("strip", "wrap", "button")
	ui.classes("strip", "ws-float wc")
	ui.el("mode", "strip", "span")
	ui.classes("mode", "wc-mode")
	ui.attr("mode", "aria-live", "polite")
	ui.el("search", "strip", "span")
	ui.el("query-box", "search", "span")
	ui.classes("query-box", "wc-query-box")
	ui.el("query", "query-box", "span")
	ui.attr("query", "id", "copy-query")
	ui.el("caret", "search", "span")
	ui.classes("caret", "wc-caret")
	ui.attr("caret", "aria-hidden", "true")
	ui.el("hint", "strip", "span")
	ui.attr("hint", "id", "copy-hint")
	ui.attr("hint", "role", "status")
	ui.el("keys", "strip", "span")
	ui.classes("keys", "wc-keys")
	ui.attr("keys", "id", "copy-keys")
	for at, entry in LEGEND do
		local key = "keys/" .. at
		ui.el(key, "keys", "span")
		ui.classes(key, "wc-key")
		ui.el(key .. "/cap", key, "kbd")
		ui.classes(key .. "/cap", "ws-float-cap")
		ui.text(key .. "/cap", entry.cap)
		if entry.label then
			ui.el(key .. "/label", key, "span")
			ui.classes(key .. "/label", "wc-key-label")
			ui.text(key .. "/label", entry.label)
		else
			ui.attr(key, "aria-label", "Esc to exit copy mode")
		end
	end
	ui.bind("strip", "keydown")
	current = nil
	claimed = {}
	show(ui, m)
end

local function update(ui: PaneUI, m: CopyModel)
	local prior = current
	show(ui, m)
	if prior and m.serial ~= prior.serial then
		ui.layer("wrap", "popover", { trap = "modal", focus = "strip" })
	end
end

local function event(ui: PaneUI, ev: PaneEvent)
	if ev.key ~= "strip" and ev.key ~= "wrap" then
		return
	end
	if ev.ev == "shortcut" and string.sub(ev.value, 1, 5) == "ctrl+" then
		ui.send("strip", "key", ev.value)
	elseif ev.ev == "keydown" and not (ev.primary or ev.secondary or ev.alt) then
		ui.send("strip", "key", (ev.shift and "shift+" or "") .. ev.value)
	end
end

local program: PaneProgram<CopyModel> = { mount = mount, update = update, event = event }

return program
