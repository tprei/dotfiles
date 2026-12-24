--!strict

export type Press = (cx: WindowCx, chord: string) -> ()

local KEYS: { { id: string, chord: string, title: string } } = {
	{ id = "copy_half_down", chord = "ctrl+d", title = "Copy mode: half a page down" },
	{ id = "copy_half_up", chord = "ctrl+u", title = "Copy mode: half a page up" },
	{ id = "copy_page_down", chord = "ctrl+f", title = "Copy mode: a page down" },
	{ id = "copy_page_up", chord = "ctrl+b", title = "Copy mode: a page up" },
	{ id = "copy_scroll_down", chord = "ctrl+e", title = "Copy mode: scroll down" },
}

local hold = {}

local held = false

local function hidden(): boolean
	return false
end

function hold.set(on: boolean, press: Press)
	if held == on then
		return
	end
	held = on
	for _, key in KEYS do
		tern.command({
			id = key.id,
			title = key.title,
			icon = "workspace-rail",
			keys = if on then { key.chord } else {},
			available = hidden,
			run = function(cx: WindowCx)
				press(cx, key.chord)
			end,
		})
	end
end

return hold
