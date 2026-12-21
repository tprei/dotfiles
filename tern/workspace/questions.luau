--!strict
local rail = require("./rail")
local nav = require("./nav")
local model = require("./model")

local PLACEHOLDER_CHARS = 160

local questions = {}

local function agent_of(pane: number): model.InputAgent?
	local last = rail.state.last
	if last == nil then
		return nil
	end
	for _, agent in last.agents do
		if agent.pane == pane then
			return agent
		end
	end
	return nil
end

local function clip(text: string): string
	local cut = utf8.offset(text, PLACEHOLDER_CHARS + 1)
	if cut == nil then
		return text
	end
	return string.sub(text, 1, cut - 1)
end

function questions.items(agent: model.InputAgent, later: number): { PickItem }
	local items: { PickItem } = {}
	local reading = agent.reading
	local question = if reading then reading.question else nil
	if question ~= nil and not question.multi then
		for _, option in question.options do
			table.insert(items, {
				label = option.label,
				detail = option.detail,
				group = "Answer",
				act = "answer",
				list = question.list,
				key = option.key,
			})
		end
	end
	table.insert(items, { label = "Type a reply", group = "Or", act = "reply" })
	table.insert(items, { label = "Open the chat", group = "Or", act = "open" })
	if later > 0 then
		table.insert(items, { label = "Later", detail = later .. " more waiting", group = "Or", act = "later" })
	end
	return items
end

function questions.show(cx: WindowCx, panes: { number }, index: number)
	local pane = panes[index]
	if pane == nil then
		cx:toast("success", "Queue cleared")
		rail.sync(cx)
		return
	end
	local agent = agent_of(pane)
	if agent == nil or agent.state ~= "waiting_input" then
		questions.show(cx, panes, index + 1)
		return
	end
	local reading = agent.reading
	local asked = if reading then reading.ask else nil
	local title = agent.title
	cx:pick({
		items = questions.items(agent, #panes - index),
		placeholder = clip(title .. ": " .. (asked or "needs your reply")),
		action = "answer",
	}):next(function(choice: PickItem?, _err: string?, picked: WindowCx?)
		if choice == nil or picked == nil then
			return
		end
		if choice.act == "answer" then
			picked.session:event(pane, { ev = "activate", id = choice.list, item = choice.key })
			questions.show(picked, panes, index + 1)
		elseif choice.act == "reply" then
			picked:prompt({ placeholder = "Reply to " .. title }):next(function(text: string?, _e: string?, typed: WindowCx?)
				if typed == nil then
					return
				end
				if text == nil or text == "" then
					questions.show(typed, panes, index)
					return
				end
				typed.agents:ask(pane, text)
				questions.show(typed, panes, index + 1)
			end)
		elseif choice.act == "open" then
			nav.open_item(picked, "a" .. pane)
			rail.sync(picked)
		elseif choice.act == "later" then
			questions.show(picked, panes, index + 1)
		end
	end)
end

function questions.open(cx: WindowCx)
	local panes = table.clone(rail.state.order.attention)
	if #panes == 0 then
		cx:toast("info", "No agent is waiting on you")
		return
	end
	questions.show(cx, panes, 1)
end

function questions.setup()
	tern.command({ id = "questions", title = "Answer the agents waiting on you", icon = "workspace-rail", run = questions.open })
end

return questions
