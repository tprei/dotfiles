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

local function agents_in_order(cx: WindowCx): ({ AgentBlock }, number, number?)
	local focused = cx.session:focused()
	local focused_tab = if focused ~= nil then cx.session:tab_of(focused) else nil
	local by_tab: { [number]: { AgentBlock } } = {}
	for _, agent in cx.agents:list() do
		local tab = cx.session:tab_of(agent.pane)
		if agent.state ~= "exited" and tab ~= nil then
			local bucket = by_tab[tab] or {}
			table.insert(bucket, agent)
			by_tab[tab] = bucket
		end
	end
	local tabs_of: { [number]: { number } } = {}
	for _, info in cx.session:sessions() do
		tabs_of[info.id] = info.tabs
	end
	local agents: { AgentBlock } = {}
	local before_focus = 0
	local focus_index: number? = nil
	for _, session in cx.sessions:list() do
		local tabs = tabs_of[session.id]
		if tabs == nil then
			continue
		end
		for _, tab in tabs do
			if tab == focused_tab then
				before_focus = #agents
			end
			local bucket = by_tab[tab]
			if bucket == nil then
				continue
			end
			for _, agent in bucket do
				table.insert(agents, agent)
				if agent.pane == focused then
					focus_index = #agents
				end
			end
		end
	end
	return agents, before_focus, focus_index
end

local function step_session(cx: WindowCx, delta: number)
	local sessions = cx.sessions:list()
	local count = #sessions
	local index = 0
	for position, session in sessions do
		if session.current then
			index = position
		end
	end
	for step = 1, count - 1 do
		local session = sessions[(index - 1 + delta * step) % count + 1]
		if session.tabs > 0 then
			cx.sessions:switch(session.id)
			return
		end
	end
end

local function step_agent(cx: WindowCx, delta: number, attention: boolean)
	local agents, before_focus, focus_index = agents_in_order(cx)
	local count = #agents
	local cursor = before_focus
	if focus_index ~= nil then
		cursor = focus_index
	elseif delta < 0 then
		cursor = before_focus + 1
	end
	for step = 1, count do
		local agent = agents[(cursor - 1 + delta * step) % count + 1]
		if not attention or agent.state == "waiting_input" then
			cx.layout:focus(agent.pane)
			return
		end
	end
	cx:toast("info", if attention then "No agent needs input" else "No agents")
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

tern.command({
	id = "next_session",
	title = "Next workspace in the sidebar, skipping empty ones",
	run = function(cx)
		step_session(cx, 1)
	end,
})

tern.command({
	id = "previous_session",
	title = "Previous workspace in the sidebar, skipping empty ones",
	run = function(cx)
		step_session(cx, -1)
	end,
})

tern.command({
	id = "next_agent",
	title = "Next agent across sessions",
	run = function(cx)
		step_agent(cx, 1, false)
	end,
})

tern.command({
	id = "previous_agent",
	title = "Previous agent across sessions",
	run = function(cx)
		step_agent(cx, -1, false)
	end,
})

tern.command({
	id = "next_attention",
	title = "Next agent that needs input",
	run = function(cx)
		step_agent(cx, 1, true)
	end,
})

for n = 1, 9 do
	tern.command({
		id = "session_" .. n,
		title = "Switch to session " .. n,
		run = function(cx)
			local session = cx.sessions:list()[n]
			if session ~= nil then
				cx.sessions:switch(session.id)
			end
		end,
	})

	tern.command({
		id = "agent_" .. n,
		title = "Focus agent " .. n,
		run = function(cx)
			local agent = agents_in_order(cx)[n]
			if agent ~= nil then
				cx.layout:focus(agent.pane)
			else
				cx:toast("info", "No agent " .. n)
			end
		end,
	})
end
