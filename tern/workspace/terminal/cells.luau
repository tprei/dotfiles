--!strict

export type Mark = { row: number, col: number, width: number, color: string }
export type Cursor = { row: number, col: number, glyph: string, width: number }
export type Bubble = { row: number, col: number, rows: number, text: string, number: number }
type Layer = { marks: { Mark }, cursor: Cursor?, bubble: Bubble? }

local cells = {}

cells.CHIP = "position:absolute;z-index:6;pointer-events:none;box-sizing:border-box;min-width:18px;height:18px;"
	.. "padding:0 4px;border-radius:5px;background:var(--ws-comment);color:var(--ws-paint-ink);"
	.. "font:700 11px/18px var(--sans);text-align:center;"
cells.NOTE = "position:absolute;z-index:5;pointer-events:none;box-sizing:border-box;width:max-content;max-width:min(380px, 90%);"
	.. "min-height:36px;padding:8px 38px 8px 35px;white-space:pre-wrap;overflow-wrap:anywhere;"
	.. "background:url(bufo/bufo-left-a-comment.png) right 9px bottom 7px / 20px 20px no-repeat, var(--ws-comment-face);"
	.. "border:1px solid var(--ws-comment);color:var(--t1);font:400 13px/18px var(--sans);"
	.. "box-shadow:0 1px 2px rgb(0 0 0 / 20%),0 8px 24px rgb(0 0 0 / 28%);"

local SHEET = "cells"
local SCOPE = ".tn-pane.on "
local MAX_MARKS = 240
local BUBBLE_ROWS = 7

local layers: { [string]: Layer } = {}
local order: { string } = {}
local suspended = false
local drawn = ""

function cells.quote(text: string): string
	local out: { string } = { '"' }
	for _, code in utf8.codes(text) do
		if code < 0x20 or code == 0x22 or code == 0x5C or code == 0x7F then
			out[#out + 1] = string.format("\\%x ", code)
		else
			out[#out + 1] = utf8.char(code)
		end
	end
	out[#out + 1] = '"'
	return table.concat(out)
end

local function marks_rule(marks: { Mark }): string
	local images: { string } = {}
	local sizes: { string } = {}
	local places: { string } = {}
	for at = 1, math.min(#marks, MAX_MARKS) do
		local mark = marks[at]
		images[at] = `linear-gradient({mark.color},{mark.color})`
		sizes[at] = `{mark.width}ch 1lh`
		places[at] = `{mark.col}ch {mark.row}lh`
	end
	return SCOPE
		.. ".tv-grid::before{content:'';position:absolute;inset:0;z-index:3;pointer-events:none;background-repeat:no-repeat;background-image:"
		.. table.concat(images, ",")
		.. ";background-size:"
		.. table.concat(sizes, ",")
		.. ";background-position:"
		.. table.concat(places, ",")
		.. "}"
end

local function cursor_rule(cursor: Cursor): string
	return SCOPE
		.. `.tv-grid::after\{content:{cells.quote(cursor.glyph)};position:absolute;z-index:4;pointer-events:none;white-space:pre;`
		.. `left:{cursor.col}ch;top:{cursor.row}lh;width:{cursor.width}ch;height:1lh;overflow:hidden;`
		.. "background:var(--ws-copy-cursor);color:var(--ws-copy-cursor-ink)}"
end

local function bubble_rule(bubble: Bubble): string
	local above = bubble.row + BUBBLE_ROWS > bubble.rows
	local row = if above then bubble.row else bubble.row + 1
	local side = if above
		then "transform:translateY(calc(-100% - 5px));border-radius:10px 10px 10px 3px;"
		else "margin-top:5px;border-radius:3px 10px 10px 10px;"
	local chip = if above then "transform:translateY(calc(-100% - 14px));" else "margin-top:14px;"
	return SCOPE
		.. `.tv-flashes\{z-index:5;box-sizing:border-box;padding:{row}lh 0 0 max(0px, min({bubble.col}ch, 100% - 400px))}\n`
		.. SCOPE
		.. `.tv-flashes::before\{content:"{bubble.number}";margin-left:9px;{chip}{cells.CHIP}}\n`
		.. SCOPE
		.. `.tv-flashes::after\{content:{cells.quote(bubble.text)};{side}{cells.NOTE}}`
end

local function draw()
	local marks: { Mark } = {}
	local cursor: Cursor? = nil
	local bubble: Bubble? = nil
	if not suspended then
		for _, owner in order do
			local layer = layers[owner]
			table.move(layer.marks, 1, #layer.marks, #marks + 1, marks)
			cursor = layer.cursor or cursor
			bubble = layer.bubble or bubble
		end
	end
	local rules: { string } = {}
	if #marks > 0 then
		rules[#rules + 1] = marks_rule(marks)
	end
	if cursor then
		rules[#rules + 1] = cursor_rule(cursor)
	end
	if bubble then
		rules[#rules + 1] = bubble_rule(bubble)
	end
	local sheet = table.concat(rules, "\n")
	if sheet ~= drawn then
		drawn = sheet
		tern.css(SHEET, sheet)
	end
end

function cells.paint(owner: string, marks: { Mark }, cursor: Cursor?, bubble: Bubble?)
	if layers[owner] == nil then
		order[#order + 1] = owner
		table.sort(order)
	end
	layers[owner] = { marks = marks, cursor = cursor, bubble = bubble }
	draw()
end

function cells.clear(owner: string)
	if layers[owner] == nil then
		return
	end
	layers[owner] = nil
	local at = table.find(order, owner)
	if at then
		table.remove(order, at)
	end
	draw()
end

function cells.suspend(on: boolean)
	suspended = on
	draw()
end

return cells
