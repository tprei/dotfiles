--!strict

export type Take = (cx: WindowCx, chord: string) -> boolean

local KEYS: { { id: string, chord: string, byte: string, title: string } } = {
	{ id = "copy_half_down", chord = "ctrl+d", byte = "\x04", title = "Half a page down in copy mode, or Ctrl+D" },
	{ id = "copy_half_up", chord = "ctrl+u", byte = "\x15", title = "Half a page up in copy mode, or Ctrl+U" },
}

local hold = {}

local function hidden(): boolean
	return false
end

function hold.install(take: Take)
	for _, key in KEYS do
		tern.command({
			id = key.id,
			title = key.title,
			icon = "workspace-rail",
			available = hidden,
			run = function(cx: WindowCx)
				if take(cx, key.chord) then
					return
				end
				local pane = cx.session:pane("@focused")
				if pane ~= nil and (pane.kind == "terminal" or pane.kind == "agent") then
					cx:run(pane.pane, key.byte)
				end
			end,
		})
	end
end

return hold
