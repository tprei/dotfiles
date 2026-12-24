--!strict

type Reply = { status: string?, error: string? }

local REQUESTS = tern.plugin.data .. "/requests"
local REPLIES = tern.plugin.data .. "/replies"
local SUFFIX = ".json"
local DOCK_NODES = 5000
local DOCK_CHARS = 64000

tern.fs.mkdir(REQUESTS)
tern.fs.mkdir(REPLIES)

local function editor_text(node: TspNode): string?
	local props = node.p
	if node.k == "editor" and props ~= nil and type(props.text) == "string" then
		return props.text
	end
	for _, child in node.c or {} do
		local text = editor_text(child)
		if text ~= nil then
			return text
		end
	end
	return nil
end

local function has_draft(cx: WindowCx, pane: number): boolean
	if cx.session:pane(pane) == nil then
		return false
	end
	local dock = cx.session:surface(pane, { root = "dock", nodes = DOCK_NODES, max_chars = DOCK_CHARS })
	if type(dock) ~= "table" or dock.main == nil then
		return false
	end
	local text = editor_text(dock.main)
	return text ~= nil and string.find(text, "%S") ~= nil
end

local function ask(cx: WindowCx, body: string): Reply
	local ok, result = pcall(function(): string
		local request = tern.json.decode(body)
		if has_draft(cx, request.pane) then
			return "draft"
		end
		return cx.agents:try_ask(request.pane, request.text).status
	end)
	if ok then
		return { status = result }
	end
	return { error = tostring(result) }
end

local function deliver(cx: WindowCx)
	for _, name in tern.fs.list(REQUESTS) do
		if string.sub(name, -#SUFFIX) == SUFFIX then
			local path = REQUESTS .. "/" .. name
			local body = tern.fs.read(path)
			tern.fs.remove(path)
			tern.fs.write(REPLIES .. "/" .. name, tern.json.encode(ask(cx, body)))
		end
	end
end

tern.command({
	id = "deliver",
	title = "Deliver waiting tern-tell messages",
	icon = "send",
	available = function()
		return false
	end,
	run = deliver,
})
