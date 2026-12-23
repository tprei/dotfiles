--!strict

export type Corner = "tl" | "tr" | "bl" | "br" | "top" | "bottom"
export type Place = { x: number?, y: number?, w: number?, h: number? }
export type Event = { ev: string, value: string }
export type Spec = {
	id: string,
	keep: boolean,
	corner: Corner,
	width: number,
	height: number?,
	min_width: number?,
	min_height: number?,
	event: (ev: Event, cx: WindowCx) -> (),
	closed: ((cx: WindowCx?, replaced: boolean) -> ())?,
	sized: ((cx: WindowCx) -> ())?,
}
export type Panel = {
	spec: Spec,
	shown: boolean,
	focused: boolean,
	take: number,
	release: number,
	body: any,
	place: Place,
	over: number?,
}
export type Envelope = {
	keep: boolean,
	take: number,
	release: number,
	width: number,
	height: number?,
	placed: boolean,
	body: any,
}

local panel = {}

local PLACES_KEY = "panel_places"
local EDGE = 12
local BAR = 48
local GAP = 8
local NAV = "panel.nav."
local TOP_SHARE = 0.55
local COLUMN: { [Corner]: { other: Corner, share: number } } = {
	tl = { other = "bl", share = TOP_SHARE },
	bl = { other = "tl", share = 1 - TOP_SHARE },
	tr = { other = "br", share = TOP_SHARE },
	br = { other = "tr", share = 1 - TOP_SHARE },
}

local panels: { [string]: Panel } = {}
local places: { [string]: Place }? = nil

local function decode_places(stored: any): { [string]: Place }
	local out: { [string]: Place } = {}
	if type(stored) ~= "table" then
		return out
	end
	for id, entry in stored do
		if type(id) == "string" and type(entry) == "table" then
			out[id] = {
				x = tonumber(entry.x),
				y = tonumber(entry.y),
				w = tonumber(entry.w),
				h = tonumber(entry.h),
			}
		end
	end
	return out
end

local function load_places(): { [string]: Place }
	local held = places
	if held then
		return held
	end
	local loaded = decode_places(tern.kv.get(PLACES_KEY))
	places = loaded
	return loaded
end

local function save_place(p: Panel)
	local all = load_places()
	all[p.spec.id] = p.place
	tern.kv.set(PLACES_KEY, all)
end

local function px(value: number): string
	return string.format("calc(%dpx / var(--tn-zoom, 1))", math.round(value))
end

local function width_of(p: Panel): number
	return p.place.w or p.spec.width
end

local CORNERS: { [Corner]: string } = {
	tl = `left:{EDGE}px;top:{BAR}px;right:auto;bottom:auto`,
	tr = `right:{EDGE}px;top:{BAR}px;left:auto;bottom:auto`,
	bl = `left:{EDGE}px;bottom:{EDGE}px;right:auto;top:auto`,
	br = `right:{EDGE}px;bottom:{EDGE}px;left:auto;top:auto`,
	top = `top:{BAR}px;right:auto;bottom:auto`,
	bottom = `bottom:{EDGE}px;right:auto;top:auto`,
}

local function position(p: Panel): string
	local x, y = p.place.x, p.place.y
	if x == nil or y == nil then
		local corner = CORNERS[p.spec.corner]
		if p.spec.corner ~= "top" and p.spec.corner ~= "bottom" then
			return corner
		end
		return `left:max(8px, calc(50vw / var(--tn-zoom, 1) - {width_of(p) / 2}px));{corner}`
	end
	return `left:clamp(8px, {px(x)}, calc(100vw / var(--tn-zoom, 1) - {width_of(p)}px - 8px));`
		.. `top:clamp(8px, {px(y)}, calc(100vh / var(--tn-zoom, 1) - 72px));right:auto;bottom:auto`
end

local function docked(p: Panel): boolean
	return p.place.x == nil and p.place.h == nil
end

local function height_limit(p: Panel): string
	local column = COLUMN[p.spec.corner]
	if column ~= nil and docked(p) then
		for _, other in panels do
			if other.shown and other.spec.corner == column.other and docked(other) then
				return `max-height:calc((100vh / var(--tn-zoom, 1) - {BAR + EDGE + GAP}px) * {column.share})`
			end
		end
	end
	return `max-height:calc(100vh / var(--tn-zoom, 1) - {BAR + EDGE}px)`
end

local function draw_place(p: Panel)
	local scope = `.plugin-mount[data-plugin='workspace'][data-ui='{p.spec.id}']`
	local height = p.place.h or p.spec.height
	tern.css(
		"panel-" .. p.spec.id,
		`{scope}\{position:fixed;width:{width_of(p)}px;max-width:calc(100vw / var(--tn-zoom, 1) - 16px);{position(p)}}\n`
			.. `{scope} .wp\{{if height then `height:{height}px` else "height:auto"};{height_limit(p)}}`
	)
end

local function draw_places()
	for _, p in panels do
		if p.shown then
			draw_place(p)
		end
	end
end

local function envelope(p: Panel): Envelope
	return {
		keep = p.spec.keep,
		take = p.take,
		release = p.release,
		width = width_of(p),
		height = p.place.h or p.spec.height,
		placed = p.place.x ~= nil,
		body = p.body,
	}
end

local function push(p: Panel)
	if p.shown then
		tern.ui.update("wp-" .. p.spec.id, envelope(p))
	end
end

local function numbers(value: string): (number?, number?)
	local a, b = string.match(value, "^(%S+) (%S+)$")
	return tonumber(a), tonumber(b)
end

local function forget(p: Panel, cx: WindowCx?, replaced: boolean)
	p.shown = false
	p.focused = false
	p.take = 0
	draw_places()
	local closed = p.spec.closed
	if closed then
		closed(cx, replaced)
	end
end

local function remove(p: Panel, cx: WindowCx?, replaced: boolean)
	if p.shown then
		tern.ui.unmount("wp-" .. p.spec.id)
		forget(p, cx, replaced)
	end
end

local function holder_beside(p: Panel): Panel?
	for _, other in panels do
		if other ~= p and other.focused then
			return other
		end
	end
	return nil
end

local function pressed(p: Panel, cx: WindowCx?, before: Panel?)
	if cx == nil or not p.shown then
		return
	end
	local holder = holder_beside(p)
	if holder ~= nil and holder ~= before then
		return
	end
	p.take += 1
	p.over = cx.session:focused()
	push(p)
	p.focused = true
end

local function on_event(p: Panel, ev: Event, cx: WindowCx)
	if ev.ev == "panel.focus" then
		p.focused = ev.value == "1"
	elseif ev.ev == "panel.press" then
		local before = holder_beside(p)
		tern.timer(0, function(next_cx: WindowCx?)
			pressed(p, next_cx, before)
		end)
	elseif string.sub(ev.ev, 1, #NAV) == NAV then
		if p.spec.keep then
			panel.unfocus(p)
		else
			panel.close(p, cx)
		end
		cx:action("plugin.nav." .. string.sub(ev.ev, #NAV + 1))
	elseif ev.ev == "panel.close" then
		panel.close(p, cx)
	elseif ev.ev == "panel.move" then
		local was_docked = docked(p)
		p.place.x, p.place.y = numbers(ev.value)
		if was_docked then
			draw_places()
		else
			draw_place(p)
		end
	elseif ev.ev == "panel.size" then
		local w, h = numbers(ev.value)
		if w and h then
			p.place.w = math.max(p.spec.min_width or 240, w)
			p.place.h = math.max(p.spec.min_height or 120, h)
			draw_place(p)
			push(p)
			local sized = p.spec.sized
			if sized then
				sized(cx)
			end
		end
	elseif ev.ev == "panel.settle" then
		save_place(p)
	elseif ev.ev == "panel.reset" then
		p.place = {}
		save_place(p)
		draw_places()
		push(p)
		local sized = p.spec.sized
		if sized then
			sized(cx)
		end
	else
		p.spec.event(ev, cx)
	end
end

function panel.define(spec: Spec): Panel
	local p: Panel = {
		spec = spec,
		shown = false,
		focused = false,
		take = 0,
		release = 0,
		body = nil,
		place = load_places()[spec.id] or {},
	}
	panels[spec.id] = p
	return p
end

function panel.close(p: Panel, cx: WindowCx?)
	remove(p, cx, false)
end

function panel.close_transient(cx: WindowCx, except: string?)
	for id, p in panels do
		if id ~= except and not p.spec.keep then
			remove(p, cx, true)
		end
	end
end

function panel.clear(cx: WindowCx)
	for _, p in panels do
		remove(p, cx, true)
	end
end

function panel.open(p: Panel, cx: WindowCx, body: any, focus: boolean)
	p.body = body
	if focus then
		p.take += 1
		p.over = cx.session:focused()
	end
	if p.shown then
		push(p)
		p.focused = p.focused or focus
		return
	end
	if not p.spec.keep then
		panel.close_transient(cx, p.spec.id)
	end
	draw_place(p)
	tern.ui.mount("wp-" .. p.spec.id, {
		ui = p.spec.id,
		slot = "overlay.panel",
		model = envelope(p),
		event = function(ev, event_cx: WindowCx)
			on_event(p, ev, event_cx)
		end,
		closed = function(reason, detail: string?, closed_cx: WindowCx)
			forget(p, closed_cx, false)
			if reason == "failed" then
				closed_cx:toast("error", "The panel failed to show", detail)
			end
		end,
	})
	p.shown = true
	p.focused = focus
	draw_places()
end

function panel.update(p: Panel, body: any)
	p.body = body
	push(p)
end

function panel.unfocus(p: Panel)
	if p.shown and p.focused then
		p.release += 1
		push(p)
		p.focused = false
	end
end

function panel.toggle(p: Panel, cx: WindowCx, body: () -> any)
	if p.shown and p.focused then
		panel.close(p, cx)
	else
		panel.open(p, cx, body(), true)
	end
end

tern.on("focus", function(ev: FocusEvent, cx: WindowCx)
	for _, p in panels do
		if p.focused and p.spec.keep and p.over ~= ev.pane then
			panel.unfocus(p)
			cx.layout:focus(ev.pane)
		end
	end
end)

return panel
