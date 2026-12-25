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

function screen.is_omp(cx: WindowCx, pane: PaneInfo): boolean
	if pane.kind ~= "agent" or pane.exited ~= nil then
		return false
	end
	local surface = cx.session:surface(pane.pane, { depth = 1 })
	return type(surface) == "table" and surface.surface.role == "omp.session"
end

function screen.is_grid(cx: WindowCx, pane: number): boolean
	local info = cx.session:pane(pane)
	if info == nil or (info.kind ~= "terminal" and info.kind ~= "agent") then
		return false
	end
	local tree = cx.session:surface(pane, { depth = 1 })
	return type(tree) ~= "table" or tree.surface.mode == "inline"
end

type Plan = { pages: number, lines: number, back: boolean }

local function plan(lines: number, height: number?): Plan
	if height == nil or height < 2 then
		return { pages = 0, lines = lines, back = false }
	end
	local page = height - 1
	local pages = lines // page
	local rest = lines % page
	if pages > 0 and page - rest + 1 < rest then
		return { pages = pages + 1, lines = page - rest, back = true }
	end
	return { pages = pages, lines = rest, back = false }
end

function screen.steps(lines: number, height: number): number
	local route = plan(math.abs(lines), height)
	return route.pages + route.lines
end

function screen.scroll(cx: WindowCx, lines: number, height: number?)
	local way = if lines < 0 then "up" else "down"
	local other = if lines < 0 then "down" else "up"
	local route = plan(math.abs(lines), height)
	local pages = route.pages
	if route.back then
		cx:action("scroll_page_" .. way)
		pages -= 1
	end
	for _ = 1, route.lines do
		cx:action("scroll_line_" .. (if route.back then other else way))
	end
	for _ = 1, pages do
		cx:action("scroll_page_" .. way)
	end
end

return screen
