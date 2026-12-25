--!strict
local keystrip = require("keystrip")

type Model = { verb: string, typed: string, hint: string }

local BUFO: { [string]: string } = { Copy = "copy", Comment = "compose", ["Ask the advisor"] = "search" }

local function show(ui: PaneUI, m: Model)
	ui.classes("mode/bufo", "bufo b-" .. (BUFO[m.verb] or "compose"))
	ui.text("mode/verb", m.verb)
	ui.text("typed", string.upper(m.typed))
	ui.text("say", if m.typed == "" then m.hint else "Type the second letter")
end

local function focus(ui: PaneUI)
	ui.focus("strip")
end

local strip: keystrip.Strip<Model> = {
	label = "Pick a block",
	keys = { backspace = "back" },
	legend = {
		{ key = "range", caps = { "V" }, label = "range" },
		{ key = "scroll", caps = { "J", "K" }, label = "scroll" },
		{ key = "close", caps = { "ESC" }, label = "close" },
	},
	show = show,
	mounted = function(ui: PaneUI)
		ui.after(0, function()
			focus(ui)
		end)
	end,
	updated = function(ui: PaneUI, _: Model)
		focus(ui)
	end,
}

return keystrip.program(strip)
