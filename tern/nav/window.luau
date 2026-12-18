--!strict

type Dir = "left" | "down" | "up" | "right"

local CONTROL_BYTES: { [Dir]: string } = {
	left = "\x08",
	down = "\x0a",
	up = "\x0b",
	right = "\x0c",
}

local PICKER_ACTIONS: { [Dir]: string } = {
	left = "text:\27[D",
	down = "text:\27[B",
	up = "text:\27[A",
	right = "text:\27[C",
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
	if pane ~= nil and pane.block == "extrakto.picker" then
		cx:action(PICKER_ACTIONS[dir])
		return
	end
	if pane ~= nil and owns_navigation_keys(pane) then
		cx:run(pane.pane, CONTROL_BYTES[dir])
		return
	end
	cx:action("focus_pane:" .. dir)
end

local DIRS: { Dir } = { "left", "down", "up", "right" }

for index, dir in DIRS do
	tern.command({
		id = dir,
		title = "Focus pane " .. dir .. ", or pass the key to vim",
		run = function(cx)
			navigate(cx, DIRS[index])
		end,
	})
end
