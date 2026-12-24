--!strict
local frame = require("frame")
local types = require("types")
local keys = require("keys")

type Body = types.Body
type Send = frame.Send

local CHORDS = {
	"h", "j", "k", "l", "w", "b", "e", "shift+w", "shift+b", "shift+e",
	"left", "down", "up", "right", "0", "1", "2", "3", "4", "5", "6", "7", "8", "9",
	"shift+4", "shift+6", "shift+[", "shift+]", "shift+9", "shift+0",
	"g", "shift+g", "v", "shift+v", "o", "y", "c", "x", "n", "shift+n", "/", "shift+/", "[", "]", "q", "enter",
	"ctrl+enter", "shift+enter",
	"ctrl+d", "ctrl+u", "ctrl+f", "ctrl+b", "ctrl+e", "ctrl+y",
}
local QUERY = "panel/body/query"
local KEYS: { [string]: string } = {}
for _, chord in CHORDS do
	KEYS[chord] = "key:" .. chord
end
local SEARCH_KEYS: { [string]: string } = { enter = "search.submit" }
local MODES: { [types.Mode]: { chip: string, name: string } } = {
	normal = { chip = "COPY", name = "Copy mode" },
	visual = { chip = "VISUAL", name = "Copy mode, selecting" },
	line = { chip = "V-LINE", name = "Copy mode, selecting lines" },
	search = { chip = "SEARCH", name = "Copy mode, searching" },
}
local SELECT: frame.Hint = { cap = "V", label = "select" }
local COPY: frame.Hint = { cap = "Y", label = "copy" }
local COMMENT: frame.Hint = { cap = "C", label = "comment" }
local EDIT: frame.Hint = { cap = "C", label = "edit" }
local DELETE: frame.Hint = { cap = "X", label = "delete" }
local SEND: frame.Hint = { cap = keys.caps("ctrl+enter"), label = "send" }
local PASTE: frame.Hint = { cap = keys.caps("shift+enter"), label = "paste" }
local NEXT: frame.Hint = { cap = "N", label = "next" }
local CANCEL: frame.Hint = { cap = keys.caps("escape"), label = "cancel" }
local SELECTING: { frame.Hint } = { COPY, COMMENT, { cap = "O", label = "other end" }, CANCEL }
local MATCHED: { frame.Hint } = { NEXT, { cap = keys.caps("shift+n"), label = "previous" }, SELECT, COPY, COMMENT }
local LEGEND: { [types.Mode]: { frame.Hint } } = {
	normal = { SELECT, { cap = keys.caps("shift+v"), label = "lines" }, COPY, COMMENT, { cap = "/", label = "search" } },
	visual = SELECTING,
	line = SELECTING,
	search = { { cap = keys.caps("enter"), label = "find" }, CANCEL },
}

local typed: string? = nil

local function el(parent: any, key: string | number, tag: string, props: { [string]: any }): any
	return (tern :: any).kit.el(parent, key, tag, props)
end

local function counted(count: number, one: string, many: string): string
	return `{count} {if count == 1 then one else many}`
end

local function draw_legend(parent: any, body: Body)
	local box = el(parent, "keys", "span", { class = "cb-keys" })
	local normal = body.mode == "normal"
	local at = 0
	local function put(hint: frame.Hint)
		at += 1
		frame.hint(box, at, hint)
	end
	if normal and body.on_comment then
		put(EDIT)
		put(DELETE)
	end
	if normal and body.comments > 0 then
		if body.match then
			put(NEXT)
		end
		frame.text(box, "comments", "wp-hint", counted(body.comments, "comment", "comments"))
		put(SEND)
		put(PASTE)
		put(SELECT)
		if not body.on_comment then
			put(COMMENT)
		end
		return
	end
	local plain: { frame.Hint } = if normal and body.match then MATCHED else LEGEND[body.mode]
	for _, hint in plain do
		put(hint)
	end
end

local function draw_stat(parent: any, body: Body)
	local selected, match = body.selected, body.match
	if selected then
		local parts: { string } = {}
		if selected.lines > 1 then
			parts[1] = counted(selected.lines, "line", "lines")
		end
		if selected.chars then
			parts[#parts + 1] = counted(selected.chars, "character", "characters")
		end
		frame.text(parent, "selected", "cb-stat", table.concat(parts, ", "))
	elseif match then
		frame.text(parent, "match", "cb-stat", `{match.at} of {match.total}`)
	elseif body.lines > 0 then
		el(parent, "line", "span", {
			class = "cb-stat quiet",
			text = `{body.line}/{body.lines}`,
			["aria-label"] = `Line {body.line} of {body.lines}`,
		})
	end
end

return frame.program({
	look = function(body: Body, _focused: boolean): frame.Look
		local searching = body.mode == "search"
		return {
			title = MODES[body.mode].name,
			bare = true,
			keys = if searching then SEARCH_KEYS else KEYS,
			focus = if searching then QUERY else nil,
		}
	end,
	draw = function(parent: any, body: Body, _focused: boolean, send: Send)
		local searching = body.mode == "search"
		if not searching or typed == body.query then
			typed = nil
		end
		local chip = el(parent, "mode", "span", { class = "wp-mode m-" .. body.mode })
		frame.bufo(chip, "bufo", if searching then "search" else "copy")
		el(chip, "name", "span", { text = MODES[body.mode].chip, ["aria-live"] = "polite" })
		if body.count ~= "" then
			frame.text(parent, "count", "cb-count", body.count)
		end
		if searching then
			frame.text(parent, "slash", "cb-slash", if body.backward then "?" else "/")
			el(parent, "query", "input", {
				class = "cb-query",
				type = "text",
				autocomplete = "off",
				spellcheck = "false",
				["aria-label"] = if body.backward then "Search up" else "Search down",
				value = typed or body.query,
				on = {
					input = function(_ui: PaneUI, ev: PaneEvent)
						typed = ev.value
						send("search.query", ev.value)
					end,
				},
			})
		end
		if body.hint ~= "" then
			el(parent, "hint", "span", { class = "wp-say", role = "status", text = body.hint, title = body.hint })
		else
			draw_legend(parent, body)
		end
		draw_stat(parent, body)
	end,
	key = function(_ui: PaneUI, action: string, body: Body, send: Send): boolean
		if action ~= "panel.escape" then
			return false
		end
		send(if body.mode == "search" then "search.cancel" else "key:escape")
		return true
	end,
})
