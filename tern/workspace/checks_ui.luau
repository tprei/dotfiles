--!strict

type Check = { name: string, state: "pass" | "fail" | "running" | "skipped", url: string? }
type Pr = {
	number: number,
	title: string,
	url: string,
	branch: string,
	base: string,
	state: "open" | "draft",
	review: "approved" | "changes" | "pending" | "none",
	ci: "pass" | "fail" | "running" | "none",
	failed: number,
	passed: number,
	total: number,
	unpushed: boolean,
	current: boolean,
	checks: { Check },
}
type Stack = { prs: { Pr }, ci: "pass" | "fail" | "running" | "none", label: string }
type ChecksModel = { title: string, stack: Stack, selected: number, agent: boolean }

local ROOT = "checks"
local FOLD_OVER = 8
local SHORTCUTS = { "escape", "enter", "j", "k", "e", "o", "f", "y", "up", "down", "ctrl+h", "ctrl+j", "ctrl+k", "ctrl+l" }
local REVIEW = { approved = "Approved", changes = "Changes requested", pending = "Review pending", none = "No review" }
local CHECK = { pass = "Passed", fail = "Failed", running = "Running", skipped = "Skipped" }
local TONE = { pass = "st-done", fail = "st-failed", running = "st-working", none = "st-idle", skipped = "st-idle" }

local function svg(body: string): string
	return '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round">'
		.. body
		.. "</svg>"
end

local ICON = {
	fail = svg('<circle cx="12" cy="12" r="9"/><path d="m9 9 6 6m0-6-6 6"/>'),
	running = svg('<circle cx="12" cy="12" r="9"/><path d="M12 7v5l3 2"/>'),
	pass = svg('<path d="m5 12 4 4L19 6"/>'),
	none = svg('<circle cx="12" cy="12" r="9"/><path d="M9 12h6"/>'),
	open = svg('<path d="M13 5h6v6m0-6-8 8m5 0v5a1 1 0 0 1-1 1H6a1 1 0 0 1-1-1V9a1 1 0 0 1 1-1h5"/>'),
	more = svg('<path d="m9 6 6 6-6 6"/>'),
	less = svg('<path d="m6 9 6 6 6-6"/>'),
	close = svg('<path d="M18 6 6 18M6 6l12 12"/>'),
}

local current: ChecksModel? = nil
local indices: { [number]: number } = {}
local pendingFocus = false
local canRun = false
local canFix = false
local canFold = false
local unfolded = false

local function element(ui: PaneUI, key: string, parent: string, tag: string, class: string): string
	ui.el(key, parent, tag)
	ui.classes(key, class)
	return key
end

local function text(ui: PaneUI, key: string, parent: string, class: string, value: string)
	element(ui, key, parent, "span", class)
	ui.text(key, value)
end

local function icon(ui: PaneUI, key: string, parent: string, markup: string)
	element(ui, key, parent, "span", "pc-icon")
	ui.attr(key, "aria-hidden", "true")
	ui.svg(key, markup)
end

local function hide(ui: PaneUI, key: string, class: string, hidden: boolean)
	ui.classes(key, if hidden then class .. " pc-off" else class)
end

local function hint(ui: PaneUI, key: string, cap: string, label: string, clickable: boolean)
	element(ui, key, "keys", if clickable then "button" else "span", "pc-hint")
	element(ui, key .. "/cap", key, "kbd", "pc-cap")
	ui.text(key .. "/cap", cap)
	text(ui, key .. "/label", key, "pc-key-label", label)
	if clickable then
		ui.attr(key, "aria-label", label)
		ui.attr(key, "aria-keyshortcuts", cap)
		ui.bind(key, "click")
	end
end

local function rowKey(number: number): string
	return "pr:" .. number
end

local function createRow(ui: PaneUI, key: string, number: number)
	element(ui, key, "rows", "li", "pc-entry")
	local head = element(ui, key .. "/head", key, "span", "pc-head")
	local select = element(ui, key .. "/select", head, "button", "pc-select")
	ui.bind(select, "click")
	ui.bind(select, "dblclick")
	local heading = element(ui, key .. "/heading", select, "span", "pc-heading")
	text(ui, key .. "/number", heading, "pc-number", "#" .. number)
	element(ui, key .. "/title", heading, "span", "pc-pr-title")
	element(ui, key .. "/branch", select, "span", "pc-branch")
	local meta = element(ui, key .. "/meta", select, "span", "pc-meta")
	local ci = element(ui, key .. "/ci", meta, "span", "pc-ci")
	element(ui, key .. "/ci/i", ci, "span", "pc-icon")
	ui.attr(key .. "/ci/i", "aria-hidden", "true")
	element(ui, key .. "/ci/summary", ci, "span", "pc-summary")
	text(ui, key .. "/draft", meta, "pc-detail", "Draft")
	element(ui, key .. "/review", meta, "span", "pc-detail")
	text(ui, key .. "/unpushed", meta, "pc-mark", "Not pushed")
	text(ui, key .. "/current", heading, "pc-current", "You are here")
	local open = element(ui, key .. "/open", head, "button", "pc-open")
	local openLabel = "Open pull request #" .. number
	ui.attr(open, "aria-label", openLabel)
	ui.attr(open, "title", openLabel)
	ui.bind(open, "click")
	icon(ui, open .. "/i", open, ICON.open)
end

local function runningChecks(pr: Pr): number
	local running = 0
	for _, check in pr.checks do
		if check.state == "running" then
			running += 1
		end
	end
	return running
end

local function ciSummary(pr: Pr, running: number): string
	if pr.ci == "fail" then
		return string.format("%d of %d failed", pr.failed, pr.total)
	elseif pr.ci == "running" then
		return string.format("%d of %d passed, %d running", pr.passed, pr.total, running)
	elseif pr.ci == "pass" then
		return "Passed"
	end
	return "No checks"
end

local function showRow(ui: PaneUI, key: string, pr: Pr, prior: Pr?, selected: boolean, wasSelected: boolean)
	if prior == nil then
		createRow(ui, key, pr.number)
	end
	if prior == nil or selected ~= wasSelected or pr.ci ~= prior.ci or pr.current ~= prior.current then
		ui.classes(
			key,
			"pc-entry " .. TONE[pr.ci] .. (if selected then " selected" else "") .. (if pr.current then " here" else "")
		)
	end
	local hasChecks = #pr.checks > 0
	if prior == nil or selected ~= wasSelected or hasChecks ~= (#prior.checks > 0) then
		if hasChecks then
			ui.attr(key .. "/select", "aria-expanded", tostring(selected))
		else
			ui.unset(key .. "/select", "aria-expanded")
		end
	end
	if prior == nil or pr.title ~= prior.title then
		ui.text(key .. "/title", pr.title)
	end
	if prior == nil or pr.branch ~= prior.branch then
		ui.text(key .. "/branch", pr.branch)
		ui.attr(key .. "/branch", "title", pr.branch)
	end
	if prior == nil or pr.state ~= prior.state then
		hide(ui, key .. "/draft", "pc-detail", pr.state ~= "draft")
	end
	if prior == nil or pr.review ~= prior.review then
		ui.text(key .. "/review", REVIEW[pr.review])
		ui.classes(key .. "/review", "pc-detail rv-" .. pr.review)
	end
	if prior == nil or pr.current ~= prior.current then
		hide(ui, key .. "/current", "pc-current", not pr.current)
	end
	if prior == nil or pr.unpushed ~= prior.unpushed then
		hide(ui, key .. "/unpushed", "pc-mark", not pr.unpushed)
	end
	if prior == nil or pr.ci ~= prior.ci then
		ui.classes(key .. "/ci", "pc-ci " .. TONE[pr.ci])
		ui.svg(key .. "/ci/i", ICON[pr.ci])
	end
	local running = if pr.ci == "running" then runningChecks(pr) else 0
	if prior == nil
		or pr.ci ~= prior.ci
		or pr.failed ~= prior.failed
		or pr.passed ~= prior.passed
		or pr.total ~= prior.total
		or (pr.ci == "running" and running ~= runningChecks(prior))
	then
		ui.text(key .. "/ci/summary", ciSummary(pr, running))
	end
end

local function sameChecks(old: { Check }, new: { Check }): boolean
	if #old ~= #new then
		return false
	end
	for at, check in new do
		local prior = old[at]
		if check.name ~= prior.name or check.state ~= prior.state then
			return false
		end
	end
	return true
end

local function quiet(check: Check): boolean
	return check.state == "pass" or check.state == "skipped"
end

local function foldable(pr: Pr): boolean
	return #pr.checks > FOLD_OVER
end

local function quietSummary(pr: Pr): string
	local passed, skipped = 0, 0
	for _, check in pr.checks do
		if check.state == "pass" then
			passed += 1
		elseif check.state == "skipped" then
			skipped += 1
		end
	end
	if skipped == 0 then
		return passed .. " passed"
	elseif passed == 0 then
		return skipped .. " skipped"
	end
	return `{passed} passed, {skipped} skipped`
end

local function checkRow(ui: PaneUI, list: string, at: number, check: Check)
	local line = element(ui, list .. "/" .. at, list, "li", "pc-check " .. TONE[check.state])
	icon(ui, line .. "/i", line, ICON[if check.state == "skipped" then "none" else check.state])
	text(ui, line .. "/name", line, "pc-check-name", check.name)
	text(ui, line .. "/state", line, "pc-check-state", CHECK[check.state])
end

local function showChecks(ui: PaneUI, pr: Pr, prior: Pr?, again: boolean)
	local key = rowKey(pr.number) .. "/checks"
	if not again and prior and sameChecks(prior.checks, pr.checks) then
		return
	end
	if prior and #prior.checks > 0 then
		ui.remove(key)
	end
	if #pr.checks == 0 then
		return
	end
	element(ui, key, rowKey(pr.number), "ul", "pc-checks")
	ui.attr(key, "aria-label", "Checks for pull request #" .. pr.number)
	local calm = 0
	for _, state in { "fail", "running" } do
		for at, check in pr.checks do
			if check.state == state then
				checkRow(ui, key, at, check)
			end
		end
	end
	for _, check in pr.checks do
		if quiet(check) then
			calm += 1
		end
	end
	if calm == 0 then
		return
	end
	if foldable(pr) then
		local line = element(ui, key .. "/fold", key, "li", "pc-check st-done")
		element(ui, "fold", line, "button", "pc-fold")
		ui.attr("fold", "aria-expanded", tostring(unfolded))
		ui.bind("fold", "click")
		icon(ui, "fold/i", "fold", if unfolded then ICON.less else ICON.more)
		text(ui, "fold/name", "fold", "pc-check-name", quietSummary(pr))
		element(ui, "fold/cap", "fold", "kbd", "pc-cap")
		ui.text("fold/cap", "E")
	end
	if unfolded or not foldable(pr) then
		for at, check in pr.checks do
			if quiet(check) then
				checkRow(ui, key, at, check)
			end
		end
	end
end

local function verdict(prs: { Pr }): (string, string)
	local failing, running, passing = 0, 0, 0
	local broken: number? = nil
	for _, pr in prs do
		if pr.ci == "fail" then
			failing += 1
			broken = broken or pr.number
		elseif pr.ci == "running" then
			running += 1
		elseif pr.ci == "pass" then
			passing += 1
		end
	end
	if failing == 1 and broken then
		return "fail", `#{broken} is failing`
	elseif failing > 1 then
		return "fail", `{failing} of {#prs} pull requests are failing`
	elseif running > 0 then
		return "running", "Checks are running"
	elseif passing > 0 then
		return "pass", "Everything passes"
	end
	return "none", "No checks yet"
end

local function show(ui: PaneUI, model: ChecksModel)
	local prior = current
	local prs = model.stack.prs
	local hadActive = prior ~= nil and indices[prior.selected] ~= nil
	local sameOrder = prior ~= nil and #prior.stack.prs == #prs
	if prior == nil or model.title ~= prior.title then
		ui.text("title", model.title)
		ui.attr("title", "title", model.title)
	end
	local tone, said = verdict(prs)
	ui.classes("bufo", "pc-bufo ci-" .. tone)
	ui.classes("verdict", "pc-verdict ci-" .. tone)
	ui.text("verdict", said)
	ui.text("base", if prs[1] then prs[1].base else "")
	if prior == nil or #prs ~= #prior.stack.prs then
		ui.classes("base", if #prs > 0 then "pc-base" else "pc-base pc-off")
		hide(ui, "empty", "pc-empty", #prs > 0)
		hide(ui, "move", "pc-hint", #prs < 2)
	end
	local active: Pr? = nil
	local activePrior: Pr? = nil
	for at, pr in prs do
		local oldAt = indices[pr.number]
		local old = if prior and oldAt then prior.stack.prs[oldAt] else nil
		local wasSelected = prior ~= nil and prior.selected == pr.number
		local selected = model.selected == pr.number
		local key = rowKey(pr.number)
		showRow(ui, key, pr, old, selected, wasSelected)
		if selected then
			active = pr
			activePrior = if wasSelected then old else nil
		elseif old and wasSelected and #old.checks > 0 then
			ui.remove(key .. "/checks")
		end
		sameOrder = sameOrder and oldAt == at
	end
	if not sameOrder then
		local nextIndices: { [number]: number } = {}
		for at, pr in prs do
			nextIndices[pr.number] = at
		end
		for number in indices do
			if nextIndices[number] == nil then
				ui.remove(rowKey(number))
			end
		end
		if prior then
			local before: string? = nil
			for at = #prs, 1, -1 do
				local key = rowKey(prs[at].number)
				ui.insert(key, "rows", before)
				before = key
			end
		end
		indices = nextIndices
	end
	local failing = false
	local folds = active ~= nil and foldable(active)
	if active then
		if activePrior == nil then
			unfolded = false
		end
		showChecks(ui, active, activePrior, false)
		for _, check in active.checks do
			if check.state == "fail" then
				failing = true
				break
			end
		end
	end
	local fix = model.agent and model.stack.ci == "fail"
	if prior == nil or failing ~= canRun then
		hide(ui, "run", "pc-hint", not failing)
	end
	if prior == nil or fix ~= canFix then
		hide(ui, "fix", "pc-hint", not fix)
	end
	if prior == nil or hadActive ~= (active ~= nil) then
		hide(ui, "open", "pc-hint", active == nil)
		hide(ui, "copy", "pc-hint", active == nil)
	end
	if active and (not hadActive or prior == nil or model.selected ~= prior.selected) then
		ui.text("selection", ("Selected pull request #%d: %s"):format(active.number, active.title))
	elseif not active and hadActive then
		ui.text("selection", "")
	end
	canRun = failing
	canFix = fix
	canFold = folds
	current = model
end

local function fold(ui: PaneUI, model: ChecksModel)
	local at = indices[model.selected]
	local pr = if at then model.stack.prs[at] else nil
	if pr and canFold then
		unfolded = not unfolded
		showChecks(ui, pr, pr, true)
	end
end

local function mount(ui: PaneUI, model: ChecksModel)
	pendingFocus = true
	element(ui, ROOT, "", "button", "wm")
	ui.attr(ROOT, "role", "dialog")
	ui.attr(ROOT, "aria-modal", "true")
	ui.attr(ROOT, "aria-labelledby", "ws-checks-title")
	ui.bind(ROOT, "keydown")
	for _, chord in SHORTCUTS do
		ui.shortcut(ROOT, chord, chord)
	end
	element(ui, "top", ROOT, "header", "pc-top")
	element(ui, "bufo", "top", "span", "pc-bufo")
	ui.attr("bufo", "aria-hidden", "true")
	element(ui, "names", "top", "div", "pc-names")
	element(ui, "title", "names", "h1", "pc-title")
	ui.attr("title", "id", "ws-checks-title")
	element(ui, "verdict", "names", "span", "pc-verdict")
	element(ui, "close", "top", "button", "pc-close")
	ui.attr("close", "aria-label", "Close")
	ui.bind("close", "click")
	icon(ui, "close/i", "close", ICON.close)
	element(ui, "close/cap", "close", "kbd", "pc-cap")
	ui.text("close/cap", "ESC")
	element(ui, "selection", ROOT, "span", "pc-sr")
	ui.attr("selection", "role", "status")
	ui.attr("selection", "aria-live", "polite")
	element(ui, "body", ROOT, "div", "pc-body")
	element(ui, "base", "body", "div", "pc-base")
	element(ui, "rows", "body", "ol", "pc-rows")
	ui.attr("rows", "aria-label", "Pull requests, base to tip")
	text(ui, "empty", "body", "pc-empty", "No pull requests")
	element(ui, "keys", ROOT, "footer", "pc-keys")
	hint(ui, "move", "K", "move", false)
	element(ui, "move/next", "move", "kbd", "pc-cap")
	ui.text("move/next", "J")
	ui.insert("move/next", "move", "move/cap")
	hint(ui, "open", "⏎", "open", false)
	hint(ui, "run", "O", "failing check", true)
	hint(ui, "fix", "F", "ask the agent to fix it", true)
	hint(ui, "copy", "Y", "copy link", true)
	show(ui, model)
end

local function update(ui: PaneUI, model: ChecksModel)
	local prior = current
	local oldAt = if prior then indices[prior.selected] else nil
	show(ui, model)
	local focus = pendingFocus
	if focus then
		pendingFocus = false
		ui.layer(ROOT, "modal", { trap = "modal", focus = ROOT })
	end
	local selected = indices[model.selected]
	if selected and (focus or prior == nil or model.selected ~= prior.selected or selected ~= oldAt) then
		ui.scroll_into_view(rowKey(model.selected) .. "/select", "nearest")
	end
end

local function activate(ui: PaneUI, model: ChecksModel, action: string)
	if action == "close" or (action == "fix" and canFix) then
		ui.send(ROOT, action, "")
	elseif indices[model.selected] and (action == "open" or action == "copy" or (action == "run" and canRun)) then
		ui.send(ROOT, action, tostring(model.selected))
	end
end

local function move(ui: PaneUI, model: ChecksModel, step: number)
	local at = indices[model.selected]
	local prs = model.stack.prs
	local target = prs[if at then at + step elseif step == 1 then 1 else #prs]
	if target then
		ui.send(ROOT, "select", tostring(target.number))
	end
end

local function event(ui: PaneUI, ev: PaneEvent)
	local model = current
	if model == nil then
		return
	end
	if ev.ev == "keydown" and ev.key == ROOT then
		if ev.alt or ev.primary or ev.secondary or ev.shift then
			return
		end
		local key = ev.value
		if key == "j" or key == "ArrowDown" then
			move(ui, model, 1)
		elseif key == "k" or key == "ArrowUp" then
			move(ui, model, -1)
		elseif key == "Enter" and ev.target == ROOT then
			activate(ui, model, "open")
		elseif key == "e" then
			fold(ui, model)
		elseif key == "o" then
			activate(ui, model, "run")
		elseif key == "f" then
			activate(ui, model, "fix")
		elseif key == "y" then
			activate(ui, model, "copy")
		elseif key == "Escape" then
			activate(ui, model, "close")
		end
	elseif ev.ev == "click" or ev.ev == "dblclick" then
		local value, action = string.match(ev.key, "^pr:(%d+)/(%a+)$")
		if value then
			local number = tonumber(value)
			if number and indices[number] then
				if action == "open" or ev.ev == "dblclick" then
					ui.send(ROOT, "open", value)
				elseif ev.clicks <= 1 then
					ui.focus(ROOT)
					if number ~= model.selected then
						ui.send(ROOT, "select", value)
					end
				end
			end
		elseif ev.ev == "click" and ev.key == "fold" then
			ui.focus(ROOT)
			fold(ui, model)
		elseif ev.ev == "click" then
			activate(ui, model, ev.key)
		end
	end
end

local program: PaneProgram<ChecksModel> = {
	mount = mount,
	update = update,
	event = event,
	unmount = function()
		current = nil
		indices = {}
		pendingFocus = false
		canRun = false
		canFix = false
		canFold = false
		unfolded = false
	end,
}

return program
