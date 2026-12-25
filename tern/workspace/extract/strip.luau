--!strict
local keystrip = require("keystrip")

type Model = { verb: string, other: string, typed: string, grab: number, trap: "modal" | "none" }

local grabbed = 0

local function show(ui: PaneUI, m: Model)
	ui.classes("mode/bufo", if m.verb == "Copy" then "bufo b-copy" else "bufo b-send")
	ui.text("mode/verb", m.verb)
	ui.text("typed", string.upper(m.typed))
	ui.text("say", if m.typed == "" then "Type the letters" else "Type the second letter")
	ui.text("other/label", m.other)
end

local function updated(ui: PaneUI, m: Model)
	if m.grab ~= grabbed then
		grabbed = m.grab
		ui.layer("strip", "popover", { trap = m.trap, focus = "strip" })
		ui.focus("strip")
	end
end

local strip: keystrip.Strip<Model> = {
	label = "Extract with letters",
	keys = { space = "verb", ["/"] = "list" },
	legend = {
		{ key = "other", caps = { "SPACE" }, label = "" },
		{ key = "list", caps = { "/" }, label = "list" },
		{ key = "scroll", caps = { "J", "K" }, label = "scroll" },
		{ key = "close", caps = { "ESC" }, label = "close" },
	},
	show = show,
	updated = updated,
}

return keystrip.program(strip)
