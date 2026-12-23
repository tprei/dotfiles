--!strict

type Dir = "left" | "down" | "up" | "right"

local CONTROL_BYTES: { [Dir]: string } = {
	left = "\x08",
	down = "\x0a",
	up = "\x0b",
	right = "\x0c",
}

local KEY_OWNERS: { [string]: boolean } = {
	view = true,
	fzf = true,
	ssh = true,
	mosh = true,
	tmux = true,
	herdr = true,
}

local function owns_navigation_keys(pane: PaneInfo): boolean
	if pane.program == nil or pane.exited ~= nil then
		return false
	end
	local name = string.gsub(pane.program, "^.*/", "")
	return KEY_OWNERS[name] == true or string.match(name, "^l?n?vim?x?$") ~= nil
end

local function navigate(cx: WindowCx, dir: Dir)
	local pane = cx.session:pane("@focused")
	if pane ~= nil and owns_navigation_keys(pane) then
		cx:run(pane.pane, CONTROL_BYTES[dir])
		return
	end
	cx:action("focus_pane:" .. dir)
end

local copied: { pane: number, text: string }? = nil

local function copy_or_interrupt(cx: WindowCx)
	local pane = cx.session:pane("@focused")
	if pane == nil or (pane.kind ~= "terminal" and pane.kind ~= "agent") then
		cx:action("copy")
		return
	end
	local selection = cx.session:selection(pane.pane)
	local text = if selection == nil then "" else selection.text
	if text == "" then
		copied = nil
	elseif copied == nil or copied.pane ~= pane.pane or copied.text ~= text then
		copied = { pane = pane.pane, text = text }
		cx:action("copy")
		return
	end
	cx:run(pane.pane, "\x03")
end

tern.command({
	id = "copy_or_interrupt",
	title = "Copy selection or interrupt",
	description = "Copies the selected text, or sends Ctrl+C to the terminal when nothing is selected.",
	icon = "pane-nav",
	run = copy_or_interrupt,
})

local DIRS: { Dir } = { "left", "down", "up", "right" }

for index, dir in DIRS do
	tern.command({
		id = dir,
		title = "Focus pane " .. dir,
		description = "Passes the shortcut to Vim, fzf, SSH, Mosh, tmux, or Herdr when focused.",
		icon = "pane-nav",
		run = function(cx)
			navigate(cx, DIRS[index])
		end,
	})
end
