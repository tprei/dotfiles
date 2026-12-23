--!strict
local panel = require("./panel/window")
local rail = require("./rail")
local nav = require("./nav")
local body = require("./agent/body")
local gist = require("./agent/gist")
local limits = require("./agent/limits")
local report = require("./agent/report")
local types = require("./agent/types")

local agent = {}

local VIEWS: { types.View } = { "now", "all", "limits" }
local WORKING_EVERY_MS = 15000
local AGE_STEP_MS = 15000
local WIDGET_STYLES: { WidgetStyle } = { "ring", "bar", "text" }

local view: types.View = "now"
local selected: number? = nil
local followed: number? = nil
local asked: number? = nil
local sent = ""
local widgets: { [number]: WidgetView } = {}
local widgets_sent = ""

local shown: panel.Panel

local function request(cx: WindowCx, pane: number)
	local want = body.want(cx, pane)
	if want then
		report.request(cx, want)
	end
end

local function follow(cx: WindowCx)
	local focused = cx.session:focused()
	if focused ~= followed then
		followed = focused
		selected = nil
		asked = nil
	end
	if focused == nil then
		return
	end
	local want = body.want(cx, focused)
	if want == nil then
		return
	end
	local entry = report.get(focused)
	local due = asked ~= focused or entry == nil or entry.session ~= want.session
	if not due and entry ~= nil and not entry.loading and tern.now() - entry.asked_at >= WORKING_EVERY_MS then
		for _, block in cx.agents:list() do
			if block.pane == focused then
				due = block.state == "working"
			end
		end
	end
	if due then
		asked = focused
		report.request(cx, want)
	end
end

local function summarize(cx: WindowCx)
	local focused = cx.session:focused()
	local want = if view == "now" and focused then body.gist_want(cx, focused) else nil
	if want then
		gist.look(cx, want)
	else
		gist.hide()
	end
end

local function signature(built: types.Body): string
	local now = built.now_ms
	built.now_ms = now // AGE_STEP_MS
	local encoded = tern.json.encode(built)
	built.now_ms = now
	return encoded
end

local function render(cx: WindowCx): types.Body
	local built = body.build(cx, view, selected)
	sent = signature(built)
	return built
end

local function prepare(cx: WindowCx): types.Body
	follow(cx)
	limits.refresh(cx)
	summarize(cx)
	return render(cx)
end

local function update(cx: WindowCx)
	if not shown.shown then
		return
	end
	summarize(cx)
	local built = body.build(cx, view, selected)
	local encoded = signature(built)
	if encoded ~= sent then
		sent = encoded
		panel.update(shown, built)
	end
end

local function compact(count: number): string
	if count >= 1000000 then
		return string.format("%.1fM", count / 1000000)
	elseif count >= 1000 then
		return string.format("%.0fk", count / 1000)
	end
	return tostring(count)
end

local function money(cost: number): string
	return string.format("$%.2f", cost)
end

local function widget_of(usage: body.Usage): WidgetView?
	local context, cost, detail = usage.context, usage.cost, usage.detail
	local parts: { string } = {}
	if context then
		table.insert(parts, `{context}%`)
	end
	if cost then
		table.insert(parts, money(cost))
	end
	if #parts == 0 then
		return nil
	end
	local card: { WidgetCardRow } = {}
	if detail then
		table.insert(card, {
			label = "Context",
			text = compact(detail.context_tokens) .. " tokens",
			meter = if context then context / 100 else nil,
		})
		table.insert(card, { label = "Cost", text = money(detail.cost.total) })
		table.insert(card, {
			label = "Split",
			text = `{money(detail.cost.main)} main · {money(detail.cost.subagents)} subagents`,
		})
		local tokens = detail.tokens
		local read = tokens.input + tokens.cache_read + tokens.cache_write
		if read > 0 then
			table.insert(card, { label = "Cache", text = string.format("%.0f%% of input", tokens.cache_read / read * 100) })
		end
		local done, total = 0, 0
		for _, phase in detail.todos do
			for _, task in phase.tasks do
				if task.status ~= "abandoned" then
					total += 1
					if task.status == "completed" then
						done += 1
					end
				end
			end
		end
		if total > 0 then
			table.insert(card, { label = "Todos", text = `{done} of {total} done`, meter = done / total })
		end
	end
	return {
		text = table.concat(parts, " · "),
		value = if context then context / 100 else nil,
		command = "plugin.workspace.agent_panel",
		card = if #card > 0 then card else nil,
	}
end

local function sync_widgets(cx: WindowCx)
	local views: { [number]: WidgetView } = {}
	local parts: { string } = {}
	for _, block in cx.agents:list() do
		local built = widget_of(body.usage(block.pane))
		if built then
			views[block.pane] = built
			table.insert(parts, block.pane .. tern.json.encode(built))
		end
	end
	widgets = views
	local encoded = table.concat(parts, "\0")
	if encoded ~= widgets_sent then
		widgets_sent = encoded
		tern.chrome.refresh()
	end
end

local function refresh(cx: WindowCx)
	sync_widgets(cx)
	if shown.shown then
		limits.refresh(cx)
		follow(cx)
		update(cx)
	end
end

local function step_view(step: number)
	local at = table.find(VIEWS, view) or 1
	view = VIEWS[(at - 1 + step) % #VIEWS + 1]
end

local function step_row(cx: WindowCx, step: number)
	local built = body.build(cx, view, selected)
	for index, row in built.rows do
		if row.pane == built.selected then
			local next = built.rows[math.clamp(index + step, 1, #built.rows)]
			selected = next.pane
			return
		end
	end
end

local function open_row(cx: WindowCx, value: string)
	local pane = tonumber(value) or body.build(cx, view, selected).selected
	if pane then
		panel.unfocus(shown)
		nav.open_row(cx, "a" .. pane)
	end
end

local function run_action(cx: WindowCx, id: string)
	panel.unfocus(shown)
	cx:action(id)
end

local events: { [string]: (cx: WindowCx, value: string) -> () } = {
	["view.now"] = function()
		view = "now"
	end,
	["view.all"] = function()
		view = "all"
	end,
	["view.limits"] = function()
		view = "limits"
	end,
	["view.prev"] = function()
		step_view(-1)
	end,
	["view.next"] = function()
		step_view(1)
	end,
	up = function(cx: WindowCx)
		step_row(cx, -1)
	end,
	down = function(cx: WindowCx)
		step_row(cx, 1)
	end,
	open = open_row,
	refresh = function(cx: WindowCx)
		local focused = cx.session:focused()
		if focused then
			request(cx, focused)
		end
		limits.refresh(cx)
	end,
	comments = function(cx: WindowCx)
		run_action(cx, "plugin.workspace.comments")
	end,
	prs = function(cx: WindowCx)
		run_action(cx, "plugin.workspace.pr_checks")
	end,
}

shown = panel.define({
	id = "agent",
	keep = true,
	corner = "tr",
	width = 340,
	event = function(ev: panel.Event, cx: WindowCx)
		local handler = events[ev.ev]
		if handler then
			handler(cx, ev.value)
			update(cx)
		end
	end,
	closed = function()
		asked = nil
		sent = ""
		gist.hide()
	end,
})

tern.command({
	id = "agent_panel",
	title = "Show agent details",
	icon = "workspace-rail",
	run = function(cx: WindowCx)
		panel.toggle(shown, cx, function()
			return prepare(cx)
		end)
	end,
})

tern.command({
	id = "usage",
	title = "Show provider limits and API cost",
	icon = "workspace-rail",
	run = function(cx: WindowCx)
		if shown.focused and view == "limits" then
			panel.close(shown, cx)
		else
			view = "limits"
			panel.open(shown, cx, prepare(cx), true)
		end
	end,
})

tern.chrome.widget("agent", {
	name = "Agent",
	description = "Context and cost of the focused omp chat",
	icon = "workspace-rail",
	styles = WIDGET_STYLES,
	render = function(pane: StatusPaneInfo?): WidgetView?
		return if pane then widgets[pane.pane] else nil
	end,
})

tern.on("agent_state", function(ev: AgentStateEvent)
	body.state_changed(ev.pane)
end)

tern.on("agent_finished", function(ev: AgentFinishedEvent, cx: WindowCx)
	if ev.pane == cx.session:focused() then
		request(cx, ev.pane)
	end
end)

tern.on("pane_closed", function(ev: { pane: number })
	body.forget(ev.pane)
	report.forget(ev.pane)
	gist.forget(ev.pane)
end)

rail.synced(refresh)
report.changed(refresh)

return agent
