--!strict

type Reply = { status: string?, error: string? }

local REQUESTS = tern.plugin.data .. "/requests"
local REPLIES = tern.plugin.data .. "/replies"
local SUFFIX = ".json"
local DOCK_NODES = 5000
local DOCK_CHARS = 64000

tern.fs.mkdir(REQUESTS)
tern.fs.mkdir(REPLIES)

local function editor_texts(node: TspNode, found: { string }): { string }
	if node.k == "editor" then
		local props = node.p
		table.insert(found, if props ~= nil and type(props.text) == "string" then props.text else "")
	end
	for _, child in node.c or {} do
		editor_texts(child, found)
	end
	return found
end

local function has_draft(cx: WindowCx, pane: number): boolean
	local dock = cx.session:surface(pane, { root = "dock", nodes = DOCK_NODES, max_chars = DOCK_CHARS })
	local texts = if type(dock) == "table" and dock.main ~= nil then editor_texts(dock.main, {}) else {}
	if #texts == 0 then
		error("cannot see this agent's input box, so an unsent draft could be lost; nothing was sent", 0)
	end
	for _, text in texts do
		if string.find(text, "%S") ~= nil then
			return true
		end
	end
	return false
end

local function state_of(cx: WindowCx, pane: number): string
	for _, agent in cx.agents:list() do
		if agent.pane == pane then
			return agent.state
		end
	end
	return "exited"
end

local function send(cx: WindowCx, body: string): string
	local request = tern.json.decode(body)
	if os.time() > request.expires then
		error("the request expired before Tern read it; nothing was sent", 0)
	end
	local state = state_of(cx, request.pane)
	if state == "exited" then
		return "exited"
	end
	if state == "waiting_input" then
		return "question"
	end
	if has_draft(cx, request.pane) then
		return "draft"
	end
	return cx.agents:try_ask(request.pane, request.text).status
end

local function answer(cx: WindowCx, body: string): Reply
	local ok, result = pcall(send, cx, body)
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
			tern.fs.write(REPLIES .. "/" .. name, tern.json.encode(answer(cx, body)))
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
