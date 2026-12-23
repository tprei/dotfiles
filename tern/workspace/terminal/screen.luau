--!strict

local screen = {}

local VIEW_NODES = 400
local VIEW_DEPTH = 16
local MAX_CHARS = 64000

local function terminal_text(node: ViewNode): string?
	if node.role == "MultilineTextInput" and type(node.value) == "string" and node.states ~= nil then
		if table.find(node.states, "readonly") ~= nil then
			return node.value
		end
	end
	if node.children then
		for _, child in node.children do
			local value = terminal_text(child)
			if value ~= nil then
				return value
			end
		end
	end
	return nil
end

function screen.rows(cx: WindowCx, pane: number): { string }?
	local view = cx.session:view(pane, { nodes = VIEW_NODES, depth = VIEW_DEPTH, max_chars = MAX_CHARS })
	if type(view) ~= "table" then
		return nil
	end
	local value = terminal_text(view)
	if value == nil then
		return nil
	end
	return string.split(value, "\n")
end

function screen.is_grid(cx: WindowCx, pane: number): boolean
	local info = cx.session:pane(pane)
	if info == nil or (info.kind ~= "terminal" and info.kind ~= "agent") then
		return false
	end
	local tree = cx.session:surface(pane, { depth = 1 })
	return type(tree) ~= "table" or tree.surface.mode == "inline"
end

function screen.scroll(cx: WindowCx, lines: number, height: number?)
	local way = if lines < 0 then "up" else "down"
	local left = math.abs(lines)
	if height ~= nil and height > 1 then
		for _ = 1, left // (height - 1) do
			cx:action("scroll_page_" .. way)
		end
		left %= height - 1
	end
	for _ = 1, left do
		cx:action("scroll_line_" .. way)
	end
end

return screen
