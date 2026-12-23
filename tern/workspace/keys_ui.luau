--!strict

type Row = { keys: { string }, label: string, main: boolean }
type Group = { id: string, name: string, rows: { Row } }
type Model = { held: string, columns: { { Group } } }

local function put(ui: PaneUI, key: string, parent: string, tag: string, class: string): string
	ui.el(key, parent, tag)
	ui.classes(key, class)
	return key
end

local function mount(ui: PaneUI, m: Model)
	put(ui, "wk", "", "div", "wk")
	ui.attr("wk", "role", "note")
	ui.attr("wk", "aria-label", "Shortcuts that start with " .. m.held)
	for c, column in m.columns do
		local col = put(ui, "c" .. c, "wk", "div", "wk-col")
		for g, group in column do
			local section = put(ui, `{col}/{g}`, col, "section", "wk-group")
			ui.attr(section, "data-task", group.id)
			local head = put(ui, section .. "/h", section, "header", "wk-head")
			put(ui, head .. "/b", head, "span", "task-bufo wk-bufo")
			ui.attr(head .. "/b", "aria-hidden", "true")
			put(ui, head .. "/n", head, "span", "wk-name")
			ui.text(head .. "/n", group.name)
			for r, row in group.rows do
				local line = put(ui, `{section}/{r}`, section, "div", if row.main then "wk-row main" else "wk-row")
				local caps = put(ui, line .. "/k", line, "span", "wk-keys")
				for k, cap in row.keys do
					put(ui, `{caps}/{k}`, caps, "span", "wk-cap")
					ui.text(`{caps}/{k}`, cap)
				end
				put(ui, line .. "/l", line, "span", "wk-label")
				ui.text(line .. "/l", row.label)
			end
		end
	end
end

local function update(_ui: PaneUI, _m: Model) end

local program: PaneProgram<Model> = {
	mount = mount,
	update = update,
}

return program
