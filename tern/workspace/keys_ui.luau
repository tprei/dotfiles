--!strict

type Cell = { head: string?, keys: { string }?, label: string? }
type Model = { held: string, columns: { { Cell } } }

local function mount(ui: PaneUI, m: Model)
	ui.el("wk", "", "div")
	ui.classes("wk", "wk")
	ui.attr("wk", "role", "note")
	ui.attr("wk", "aria-label", "Shortcuts that start with " .. m.held)
	ui.el("head", "wk", "div")
	ui.classes("head", "wk-head")
	ui.el("held", "head", "span")
	ui.classes("held", "wk-cap")
	ui.text("held", m.held)
	ui.el("then", "head", "span")
	ui.text("then", "then")
	ui.el("cols", "wk", "div")
	ui.classes("cols", "wk-cols")
	for c, column in m.columns do
		local ck = "c" .. c
		ui.el(ck, "cols", "div")
		ui.classes(ck, "wk-col")
		for r, cell in column do
			local rk = ck .. "/" .. r
			ui.el(rk, ck, "div")
			local head = cell.head
			if head ~= nil then
				ui.classes(rk, "wk-name")
				ui.text(rk, head)
			else
				ui.classes(rk, "wk-row")
				ui.el(rk .. "/k", rk, "span")
				ui.classes(rk .. "/k", "wk-keys")
				for k, cap in cell.keys or {} do
					ui.el(rk .. "/k/" .. k, rk .. "/k", "span")
					ui.classes(rk .. "/k/" .. k, "wk-cap")
					ui.text(rk .. "/k/" .. k, cap)
				end
				ui.el(rk .. "/l", rk, "span")
				ui.classes(rk .. "/l", "wk-label")
				ui.text(rk .. "/l", cell.label or "")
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
