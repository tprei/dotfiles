--!strict
local rail = require("./rail")
local store = require("./store")
local snapshot = require("./snapshot")

local grid = {}
local held: LayoutSnapshot? = nil
local origin: number? = nil

function grid.candidates(
	snap: snapshot.Snapshot,
	threads: { [string]: string },
	unseen: { [number]: "done" | "failed" },
	focused: number?
): ({ number }, number?)
	local panes: { number } = {}
	if focused == nil then
		return panes, nil
	end
	local own_tab: number? = nil
	local own_key: string? = nil
	for _, agent in snap.agents do
		if agent.pane == focused then
			own_tab = agent.tab
			own_key = agent.key
		end
	end
	if own_tab == nil then
		for tab, pane in snap.tab_panes do
			if pane == focused then
				own_tab = tab
			end
		end
	end
	if own_tab == nil then
		return panes, nil
	end
	local session: number? = nil
	local tabs: { [number]: boolean } = {}
	for _, entry in snap.sessions do
		local holds = false
		for _, tab in entry.tabs do
			holds = holds or tab.id == own_tab
		end
		if holds then
			session = entry.id
			for _, tab in entry.tabs do
				tabs[tab.id] = true
			end
		end
	end
	if own_key ~= nil then
		for _, agent in snap.agents do
			if tabs[agent.tab] and threads[agent.key] == own_key then
				table.insert(panes, agent.pane)
			end
		end
	end
	if #panes > 0 then
		return panes, session
	end
	for _, agent in snap.agents do
		if tabs[agent.tab] and (agent.state == "waiting_input" or unseen[agent.pane] ~= nil) then
			table.insert(panes, agent.pane)
		end
	end
	return panes, session
end

function grid.active(): boolean
	return held ~= nil
end

function grid.toggle(cx: WindowCx)
	local before = held
	if before ~= nil then
		held = nil
		local back = origin
		origin = nil
		local ok, err = cx.layout:restore(before)
		if not ok then
			cx:toast("error", "Could not restore the layout", err)
		elseif back ~= nil and cx.session:pane(back) ~= nil then
			cx.layout:focus(back)
		end
		return
	end
	local last = rail.state.last
	if last == nil then
		cx:toast("info", "Nothing to review")
		return
	end
	local focused = cx.session:focused()
	local panes, session = grid.candidates(last, store.threads(), rail.state.unseen, focused)
	if #panes < 2 or session == nil then
		cx:toast("info", "Nothing to review", "Fewer than two agents here need you")
		return
	end
	local taken = cx.layout:snapshot()
	local blocks: { number | string } = {}
	for _, pane in panes do
		table.insert(blocks, pane)
	end
	local arranged, err = cx.layout:arrange({
		session = session,
		tabs = { { name = "Review", blocks = blocks, split = "grid" } },
		rest = "keep",
	})
	if arranged == nil then
		cx:toast("error", "Could not build the review grid", err)
		return
	end
	held = taken
	origin = focused
	cx.layout:focus(panes[1])
	cx:toast("info", "Review grid", "Run the command again to put the layout back")
end

function grid.setup()
	tern.command({ id = "review_grid", title = "Tile the agents that need you, or put the layout back", icon = "workspace-rail", run = grid.toggle })
end

return grid
