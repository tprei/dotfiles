--!strict

type TrayRow = { id: string, quote: string, note: string, code: boolean }
type TrayModel = {
	target: string,
	rows: { TrayRow },
	focused: boolean,
	compact: boolean,
	selected: string?,
	serial: number,
}

local SHORTCUTS = {
	"escape",
	"enter",
	"ctrl+enter",
	"shift+enter",
	"j",
	"k",
	"e",
	"x",
	"shift+x",
	"up",
	"down",
	"ctrl+h",
	"ctrl+j",
	"ctrl+k",
	"ctrl+l",
}
local CODE_ICON = '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="m9 6-6 6 6 6m6-12 6 6-6 6"/></svg>'

local current: TrayModel? = nil
local selection: number? = nil

local function text(ui: PaneUI, key: string, parent: string, class: string, value: string)
	ui.el(key, parent, "span")
	ui.classes(key, class)
	ui.text(key, value)
end

local function hint(ui: PaneUI, key: string, parent: string, cap: string, label: string?)
	ui.el(key, parent, "span")
	ui.classes(key, "wt-hint")
	ui.el(key .. "/cap", key, "kbd")
	ui.classes(key .. "/cap", "ws-float-cap")
	ui.text(key .. "/cap", cap)
	if label then
		text(ui, key .. "/label", key, "wt-key-label", label)
	end
end

local function row_key(at: number): string
	return "tray-row-" .. at
end

local function row_id(key: string, id: string): string
	return key .. "-" .. id
end

local function draw_row(ui: PaneUI, key: string, row: TrayRow, prior: TrayRow?)
	if prior == nil then
		ui.el(key, "rows", "span")
		ui.el(key .. "/line", key, "span")
		ui.classes(key .. "/line", "wt-line")
		text(ui, key .. "/quote", key .. "/line", "wt-quote", row.quote)
		text(ui, key .. "/note", key, "wt-note", row.note)
	else
		if row.quote ~= prior.quote then
			ui.text(key .. "/quote", row.quote)
		end
		if row.note ~= prior.note then
			ui.text(key .. "/note", row.note)
		end
	end
	if prior == nil or row.id ~= prior.id then
		ui.attr(key, "id", row_id(key, row.id))
	end
	local mark = key .. "/code"
	if row.code and (prior == nil or not prior.code) then
		ui.el(mark, key .. "/line", "span")
		ui.classes(mark, "wt-code")
		ui.attr(mark, "role", "img")
		ui.attr(mark, "aria-label", "Diff line")
		ui.svg(mark, CODE_ICON)
	elseif not row.code and prior and prior.code then
		ui.remove(mark)
	end
end

local function show(ui: PaneUI, m: TrayModel)
	local prior = current
	local old_count = if prior then #prior.rows else 0
	local count = #m.rows
	local focused_changed = prior == nil or prior.focused ~= m.focused or prior.compact ~= m.compact
	if prior == nil or count ~= old_count then
		ui.text("count", tostring(count))
		ui.attr("tray", "aria-label", string.format("Pending comments: %d", count))
		ui.classes("empty", if count == 0 then "wt-empty" else "wt-empty off")
		ui.classes("actions", if count == 0 then "wt-actions off" else "wt-actions")
	end
	if focused_changed then
		local passive = if m.compact then "ws-float wt passive compact" else "ws-float wt passive"
		ui.classes("tray", if m.focused then "ws-float wt focused" else passive)
		if m.focused then
			ui.attr("tray", "role", "listbox")
			ui.attr("tray", "aria-describedby", "tray-keys")
			ui.unset("tray", "aria-keyshortcuts")
		else
			ui.unset("tray", "role")
			ui.attr("tray", "aria-describedby", "tray-focus")
			ui.attr("tray", "aria-keyshortcuts", "Alt+Shift+M")
		end
	end
	if focused_changed or (prior and prior.target ~= m.target) then
		local target = m.focused and m.target ~= ""
		ui.classes("target", if target then "wt-target" else "wt-target off")
		ui.text("target", if target then string.format("Sends to %s", m.target) else "")
		ui.attr("target", "title", m.target)
	end

	local old_selection = selection
	selection = nil
	for at, row in m.rows do
		local key = row_key(at)
		local old_row = if prior then prior.rows[at] else nil
		draw_row(ui, key, row, old_row)
		local selected = m.focused and row.id == m.selected
		if selected then
			selection = at
		end
		if old_row == nil or focused_changed or selected ~= (at == old_selection) then
			ui.classes(key, if selected then "wt-row selected" else "wt-row")
			if m.focused then
				ui.attr(key, "role", "option")
				ui.attr(key, "aria-selected", tostring(selected))
			else
				ui.unset(key, "role")
				ui.unset(key, "aria-selected")
			end
		end
	end
	for at = count + 1, old_count do
		ui.remove(row_key(at))
	end
	if selection ~= old_selection or (m.focused and prior and m.selected ~= prior.selected) then
		if selection then
			ui.attr("tray", "aria-activedescendant", row_id(row_key(selection), m.rows[selection].id))
		else
			ui.unset("tray", "aria-activedescendant")
		end
	end
	current = m
end

local function mount(ui: PaneUI, m: TrayModel)
	ui.el("tray", "", "button")
	ui.el("head", "tray", "span")
	ui.classes("head", "wt-head")
	text(ui, "title", "head", "wt-title", "Pending comments")
	text(ui, "count", "head", "wt-count", "")
	ui.el("target", "tray", "span")
	ui.el("rows", "tray", "span")
	ui.classes("rows", "wt-rows")
	text(ui, "empty", "tray", "wt-empty", "No pending comments")

	ui.el("focus-tip", "tray", "span")
	ui.classes("focus-tip", "wt-footer wt-focus-tip")
	ui.attr("focus-tip", "id", "tray-focus")
	hint(ui, "focus-key", "focus-tip", "Alt+Shift+M", "to focus")
	ui.el("keys", "tray", "span")
	ui.classes("keys", "wt-footer wt-keys")
	ui.attr("keys", "id", "tray-keys")
	ui.el("actions", "keys", "span")
	hint(ui, "paste", "actions", "Ctrl+Enter", "Paste to prompt")
	hint(ui, "send", "actions", "Shift+Enter", "Send")
	hint(ui, "edit", "actions", "Enter", "Edit")
	hint(ui, "drop", "actions", "X", "Remove")
	hint(ui, "close", "keys", "Esc", nil)
	ui.attr("close", "aria-label", "Esc to close")

	ui.bind("tray", "click")
	for _, chord in SHORTCUTS do
		ui.shortcut("tray", chord, chord)
	end
	show(ui, m)
end

local function update(ui: PaneUI, m: TrayModel)
	local prior = current
	local old_selection = selection
	show(ui, m)
	local serial_changed = prior ~= nil and prior.serial ~= m.serial
	if serial_changed then
		if m.focused then
			ui.layer("tray", "popover", { trap = "modal", focus = "tray" })
		else
			ui.layer("tray", "popover", { trap = "none" })
		end
	end
	if selection and (serial_changed or selection ~= old_selection or (prior and m.selected ~= prior.selected)) then
		ui.scroll_into_view(row_key(selection), "nearest")
	end
end

local function move(ui: PaneUI, rows: { TrayRow }, step: number)
	local at = selection
	if at then
		at += step
	else
		at = if step == 1 then 1 else #rows
	end
	if at >= 1 and at <= #rows then
		ui.send("tray", "select", rows[at].id)
	end
end

local function event(ui: PaneUI, ev: PaneEvent)
	local m = current
	if m == nil or ev.key ~= "tray" then
		return
	end
	if ev.ev == "click" then
		if not m.focused then
			ui.send("tray", "focus", "")
		else
			local index = string.match(ev.target, "^tray%-row%-(%d+)")
			local at = if index then tonumber(index) else nil
			local row = if at then m.rows[at] else nil
			if row and row.id ~= m.selected then
				ui.send("tray", "select", row.id)
			end
		end
		return
	end
	if not m.focused then
		return
	end
	if ev.ev == "confirm" then
		if ev.value == "confirm" then
			ui.send("tray", "clear", "")
		end
		return
	end
	if ev.ev ~= "shortcut" then
		return
	end

	local chord = ev.value
	local selected = if selection then m.rows[selection] else nil
	if chord == "ctrl+enter" then
		ui.send("tray", "paste", "")
	elseif chord == "shift+enter" then
		ui.send("tray", "send", "")
	elseif chord == "escape" then
		ui.send("tray", "close", "")
	elseif chord == "shift+x" then
		ui.confirm("tray", {
			title = "Clear all comments?",
			message = "The pending comments in this chat will be deleted without being sent.",
			confirm = "Clear",
			cancel = "Cancel",
			destructive = true,
			default = "cancel",
		})
	elseif chord == "j" or chord == "down" then
		move(ui, m.rows, 1)
	elseif chord == "k" or chord == "up" then
		move(ui, m.rows, -1)
	elseif (chord == "enter" or chord == "e") and selected then
		ui.send("tray", "edit", selected.id)
	elseif chord == "x" and selected then
		ui.send("tray", "drop", selected.id)
	end
end

local program: PaneProgram<TrayModel> = { mount = mount, update = update, event = event }

return program
