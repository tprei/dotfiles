--!strict
local types = require("./types")
local page = require("./page")

type Box = { x: number, y: number, w: number, h: number }
export type Handler = (name: string, value: string, cx: WindowCx) -> ()
export type Reader = { first: number, last: number, fresh: boolean, top: number, jump: number }

local MOUNT = "ws-reader"
local SHEET = "ws-reader"
local SCOPE = ".plugin-mount[data-plugin='workspace'][data-ui='reader']"
local AROUND = 400
local NEAR = 0.1
local WHOLE: Box = { x = 0, y = 0, w = 1, h = 1 }

local reader = {}

local shown = false
local sheet_css = ""
local pending: types.Sheet? = nil

local function box_of(node: TabTree, pane: number, box: Box): Box?
	if node.pane == pane then
		return box
	end
	local ratio = node.ratio or 0.5
	for side = 1, 2 do
		local child: TabTree? = node[side]
		if child then
			local from = if side == 1 then 0 else ratio
			local share = if side == 1 then ratio else 1 - ratio
			local part: Box = if node.split == "right"
				then { x = box.x + box.w * from, y = box.y, w = box.w * share, h = box.h }
				else { x = box.x, y = box.y + box.h * from, w = box.w, h = box.h * share }
			local found = box_of(child, pane, part)
			if found then
				return found
			end
		end
	end
	return nil
end

local function placed(cx: WindowCx, pane: number): Box
	local tab = cx.session:tab_of(pane)
	local found = if tab then cx.session:layout(tab) else nil
	if found == nil or found.zoomed then
		return WHOLE
	end
	return box_of(found.root, pane, WHOLE) or WHOLE
end

function reader.place(cx: WindowCx, pane: number)
	local box = placed(cx, pane)
	local left, top = "(var(--vt-room, 0px) + 1px)", "(var(--tn-bar, 38px) / var(--tn-zoom, 1))"
	local wide = `(100vw / var(--tn-zoom, 1) - {left} - 1px)`
	local tall = `(100vh / var(--tn-zoom, 1) - {top} - 1px)`
	local gap = "var(--tn-pane-gap, 0px)"
	local function edge(at: number): string
		return if at > 0.001 and at < 0.999 then `{gap} / 2` else "0px"
	end
	local function corner(x: number, y: number): string
		local outer = (x < 0.001 or x > 0.999) and (y < 0.001 or y > 0.999)
		return if outer then "var(--tn-card-r, 0px)" else "0px"
	end
	local x, y = box.x + box.w, box.y + box.h
	local css = `{SCOPE}\{position:fixed;max-width:none;right:auto;bottom:auto;z-index:0;overflow:hidden;`
		.. `border-radius:{corner(box.x, box.y)} {corner(x, box.y)} {corner(x, y)} {corner(box.x, y)};`
		.. `left:calc({left} + {wide} * {box.x} + {edge(box.x)});`
		.. `top:calc({top} + {tall} * {box.y} + {edge(box.y)});`
		.. `width:calc({wide} * {box.w} - {edge(box.x)} - {edge(x)});`
		.. `height:calc({tall} * {box.h} - {edge(box.y)} - {edge(y)})}`
	if css ~= sheet_css then
		sheet_css = css
		tern.css(SHEET, css)
	end
end

function reader.open(cx: WindowCx, pane: number, handler: Handler): Reader
	reader.place(cx, pane)
	tern.ui.mount(MOUNT, {
		ui = "reader",
		slot = "overlay.panel",
		model = {},
		event = function(ev: { ev: string, value: string }, event_cx: WindowCx)
			handler(ev.ev, ev.value, event_cx)
		end,
		closed = function(reason: string, detail: string?, closed_cx: WindowCx)
			if shown then
				shown = false
				handler("reader.closed", if reason == "failed" then detail or "" else "", closed_cx)
			end
		end,
	})
	shown = true
	return { first = 1, last = 0, fresh = false, top = 1, jump = 0 }
end

function reader.close()
	if shown then
		shown = false
		sheet_css = ""
		pending = nil
		tern.ui.unmount(MOUNT)
		tern.css(SHEET, "")
	end
end

local function send(part: types.Sheet)
	local sheet: types.Sheet = pending or {}
	if pending == nil then
		pending = sheet
		tern.timer(0, function()
			pending = nil
		end)
	end
	sheet.fresh = part.fresh or sheet.fresh
	sheet.first = part.first or sheet.first
	sheet.rows = part.rows or sheet.rows
	sheet.view = part.view or sheet.view
	tern.ui.update(MOUNT, sheet)
end

function reader.reset(r: Reader)
	r.first, r.last = 1, 0
	r.fresh = true
end

function reader.short(r: Reader, p: page.Page): boolean
	return math.max(p.doc.first, p.top - p.height) < r.first
		or math.min(p.doc.last, p.top + 2 * p.height) > r.last
end

function reader.show(r: Reader, p: page.Page, marks: { types.Mark }, note: types.Note?)
	if reader.short(r, p) then
		r.first = math.max(p.doc.first, p.top - AROUND)
		r.last = math.min(p.doc.last, p.top + p.height + AROUND)
		send({ fresh = r.fresh, first = r.first, rows = page.painted(p, r.first, r.last) })
		r.fresh = false
	end
	if p.top ~= r.top or p.snap then
		r.top = p.top
		r.jump += 1
		p.cut = 0
		p.snap = false
	end
	send({ view = { top = p.top, jump = r.jump, marks = marks, note = note } })
end

function reader.wheeled(r: Reader, p: page.Page, position: number)
	local top = math.ceil(position - NEAR)
	p.top = math.clamp(top, p.doc.first, p.doc.last)
	p.cut = if math.abs(top - position) > NEAR then 1 else 0
	r.top = p.top
end

return reader
