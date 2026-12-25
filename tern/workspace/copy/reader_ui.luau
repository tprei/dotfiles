--!strict
local types = require("types")

type Drawn = { kind: types.Kind, pieces: { string }, spans: number }

local GAUGE_MS = 200
local PAST_END = 10000000
local RULER = 100
local LINE_PX = 16.5
local FONT_PX = 13
local RANGE = 1000000
local FROM = 10
local SIDE_PX = 44
local PAD_PX = 34
local WIDEST_PX = 1040
local ANCHOR_PX = 1

local drawn: { [number]: Drawn } = {}
local first, last = 1, 0
local marked: { [number]: string } = {}
local noted = false
local jumped = 0
local wheeled = false
local nudge = PAST_END
local position = 1
local cell, line = 1, 1
local indent = 0
local size = ""
local seen: { wide: number, tall: number }? = nil
local placed: { top: number, share: number }? = nil

local function key(row: number): string
	return "r" .. row
end

local function build(ui: PaneUI)
	ui.el("box", "root", "div")
	ui.classes("box", "rd-box")
	ui.bind("box", "scroll")
	ui.bind("box", "wheel")
	ui.bind("box", "click")
	drawn = {}
	marked = {}
	noted = false
	first, last = 1, 0
end

local function plain(row: Drawn): boolean
	return #row.pieces == 0 or (#row.pieces == 2 and row.pieces[2] == "")
end

local function draw(ui: PaneUI, at: number, runs: { string })
	local row = drawn[at]
	if row.spans == 0 then
		ui.text(key(at), "")
	end
	local count = #runs // 2
	for index = 1, count do
		local run = key(at) .. "/" .. index
		if index > row.spans then
			ui.el(run, key(at), "span")
		end
		ui.text(run, runs[index * 2 - 1])
		ui.classes(run, runs[index * 2])
	end
	for index = count + 1, row.spans do
		ui.remove(key(at) .. "/" .. index)
	end
	row.spans = count
end

local function put(ui: PaneUI, at: number, row: types.Painted, before: string?)
	local name = key(at)
	ui.el(name, "box", "div")
	if before then
		ui.insert(name, "box", before)
	end
	ui.classes(name, "rd-row k-" .. row.kind)
	local held: Drawn = { kind = row.kind, pieces = row.pieces, spans = 0 }
	drawn[at] = held
	if plain(held) then
		ui.text(name, row.pieces[1] or "")
	else
		draw(ui, at, row.pieces)
	end
end

local function hold(ui: PaneUI, from: number, rows: { types.Painted })
	local to = from + #rows - 1
	for at in drawn do
		if at < from or at > to then
			ui.remove(key(at))
			drawn[at] = nil
			marked[at] = nil
		end
	end
	local kept, stop = math.max(first, from), math.min(last, to)
	if from < first and position <= first then
		ui.scroll("box", 0, ANCHOR_PX)
	end
	for index, row in rows do
		local at = from + index - 1
		if drawn[at] == nil then
			put(ui, at, row, if stop >= kept and at < kept then key(kept) else nil)
		end
	end
	first, last = from, to
end

local function runs_of(row: Drawn, marks: { types.Mark }): { string }
	local edges: { [number]: boolean } = {}
	local points: { number } = {}
	local function edge(at: number)
		if not edges[at] then
			edges[at] = true
			points[#points + 1] = at
		end
	end
	for _, mark in marks do
		edge(mark.from)
		edge(mark.to)
	end
	table.sort(points)
	local out: { string } = {}
	local at = 0
	local function cut(text: string, class: string, from: number, to: number)
		if to <= from then
			return
		end
		local names = class
		for _, mark in marks do
			if mark.from <= from and mark.to >= to then
				names ..= " " .. mark.class
			end
		end
		out[#out + 1] = string.sub(text, from - at + 1, to - at)
		out[#out + 1] = names
	end
	for index = 1, #row.pieces, 2 do
		local text, class = row.pieces[index], row.pieces[index + 1]
		local stop = at + #text
		local from = at
		for _, point in points do
			if point > from and point < stop then
				cut(text, class, from, point)
				from = point
			end
		end
		cut(text, class, from, stop)
		at = stop
	end
	local past: { string } = {}
	for _, mark in marks do
		if mark.to > at then
			past[#past + 1] = mark.class
		end
	end
	if #past > 0 then
		out[#out + 1] = " "
		out[#out + 1] = table.concat(past, " ")
	end
	return out
end

local function paint(ui: PaneUI, marks: { types.Mark })
	local by_row: { [number]: { types.Mark } } = {}
	for _, mark in marks do
		local held = by_row[mark.row] or {}
		held[#held + 1] = mark
		by_row[mark.row] = held
	end
	for row in marked do
		if by_row[row] == nil then
			marked[row] = nil
			draw(ui, row, drawn[row].pieces)
		end
	end
	for row, held in by_row do
		if drawn[row] then
			local parts: { string } = {}
			for _, mark in held do
				parts[#parts + 1] = `{mark.from}-{mark.to}{mark.class}`
			end
			local stamp = table.concat(parts, " ")
			if marked[row] ~= stamp then
				marked[row] = stamp
				draw(ui, row, runs_of(drawn[row], held))
			end
		end
	end
end

local function hide_note(ui: PaneUI)
	if noted then
		ui.remove("note")
		noted = false
	end
end

local function show_note(ui: PaneUI, note: types.Note?)
	if note and drawn[note.row] then
		ui.el("note", key(note.row), "div")
		ui.classes("note", if note.above then "rd-note above" else "rd-note")
		ui.text("note", note.text)
		noted = true
	end
end

local function measure(ui: PaneUI, ev: PaneEvent)
	local wide, tall = ev.scrollWidth or 0, ev.scrollHeight or 0
	if ev.key == "place" then
		placed = placed or { top = wide, share = tall }
	else
		cell, line = wide / (RULER * 2), tall / RULER
		seen = { wide = ev.clientWidth or 0, tall = ev.clientHeight or 0 }
	end
	if seen == nil or placed == nil then
		return
	end
	local scale = math.round(line / LINE_PX * FONT_PX) / FONT_PX
	local margin = math.max(0, (seen.wide - WIDEST_PX * scale) / 2)
	indent = margin + PAD_PX * scale
	local found = `{math.floor((seen.wide - 2 * margin - SIDE_PX * scale) / cell)} {math.floor(seen.tall / line)}`
	if found ~= size then
		size = found
		local share = placed.share / scale
		local place = if share >= FROM - 1 then `{placed.top / scale} {(share - FROM) / RANGE}` else "0 none"
		ui.send("box", "reader.size", `{found} {place}`)
	end
end

local program: PaneProgram<types.Sheet> = {
	mount = function(ui: PaneUI, _sheet: types.Sheet)
		ui.el("root", "", "div")
		ui.classes("root", "rd")
		ui.el("gauge", "root", "div")
		ui.classes("gauge", "rd-gauge")
		ui.attr("gauge", "aria-hidden", "true")
		ui.el("ruler", "gauge", "div")
		ui.classes("ruler", "rd-ruler")
		ui.bind("gauge", "scroll")
		ui.el("place", "root", "div")
		ui.classes("place", "rd-place")
		ui.attr("place", "aria-hidden", "true")
		ui.el("offset", "place", "div")
		ui.classes("offset", "rd-offset")
		ui.bind("place", "scroll")
		build(ui)
		ui.scroll("gauge", 0, nudge)
		ui.scroll("place", 0, nudge)
		ui.every(GAUGE_MS, function(again: PaneUI)
			nudge = PAST_END - nudge
			again.scroll("gauge", 0, nudge)
			if placed == nil then
				again.scroll("place", 0, nudge)
			end
		end, "gauge")
	end,
	update = function(ui: PaneUI, sheet: types.Sheet)
		if sheet.fresh then
			ui.remove("box")
			build(ui)
		end
		local view = sheet.view
		if view then
			hide_note(ui)
		end
		if sheet.first and sheet.rows then
			hold(ui, sheet.first, sheet.rows)
		end
		if view then
			paint(ui, view.marks)
			show_note(ui, view.note)
			if view.jump ~= jumped or sheet.fresh then
				jumped = view.jump
				position = view.top
				wheeled = false
				ui.scroll_into_view(key(view.top), "start")
			end
			ui.classes("root", "rd on")
		end
	end,
	event = function(ui: PaneUI, ev: PaneEvent)
		if ev.ev == "wheel" then
			wheeled = true
		elseif ev.ev == "click" then
			ui.send("box", "reader.click", `{math.floor(position + ev.y / line)} {(ev.x - indent) / cell}`)
		elseif ev.ev == "scroll" and ev.key ~= "box" then
			measure(ui, ev)
		elseif ev.ev == "scroll" and wheeled then
			position = first + (ev.scrollTop or 0) / line
			ui.send("box", "reader.wheel", tostring(position))
		end
	end,
}

return program
