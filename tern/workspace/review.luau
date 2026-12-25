--!strict
local comment_store = require("./comments/store")
local comments = require("./comments")
local panel = require("./panel/window")
local prs = require("./prs")
local store = require("./store")

local QUOTE_URL = "workspace://quote?"
local BLOCK_KIND = "review.diff"

local review = {}

local sent: { [number]: string } = {}
local shown: { block: number, origin: number }? = nil

local function decode(text: string): string
	return (string.gsub(text, "%%(%x%x)", function(hex: string): string
		return string.char(tonumber(hex, 16) or 0)
	end))
end

local function encode(text: string): string
	return (string.gsub(text, "[^%w%._~%-]", function(char: string): string
		return string.format("%%%02X", string.byte(char))
	end))
end

local function query_of(url: string): { [string]: string }
	local query: { [string]: string } = {}
	for pair in string.gmatch(string.sub(url, #QUOTE_URL + 1), "[^&]+") do
		local key, value = string.match(pair, "^([^=]+)=(.*)$")
		if key ~= nil and value ~= nil then
			query[key] = decode(value)
		end
	end
	return query
end

local function is_review(cx: WindowCx, pane: number): boolean
	local info = cx.session:pane(pane)
	return info ~= nil and info.block == BLOCK_KIND
end

local function push_marks(cx: WindowCx, again: number?)
	local keys: { [number]: { string } } = {}
	for _, comment in comments.pending() do
		local ref = comment.ref
		if ref ~= nil then
			local pane, path, line = string.match(ref, comment_store.REVIEW_REF)
			local block = if shown ~= nil and shown.origin == comment.origin then shown.block else tonumber(pane)
			if block ~= nil and path ~= nil and line ~= nil then
				local list = keys[block] or {}
				list[#list + 1] = path .. ":" .. line
				keys[block] = list
			end
		end
	end
	for block in sent do
		keys[block] = keys[block] or {}
	end
	if again ~= nil then
		keys[again] = keys[again] or {}
		sent[again] = nil
	end
	for block, list in keys do
		if not is_review(cx, block) then
			sent[block] = nil
		else
			table.sort(list)
			local encoded = table.concat(list, "\n")
			if sent[block] ~= encoded then
				sent[block] = encoded
				cx.session:event(block, { ev = "action", id = "main", act = "marks", value = encode(encoded) })
			end
		end
	end
end

function review.open(cx: WindowCx, pane: number)
	local open = shown
	if open ~= nil and cx.session:pane(open.block) ~= nil then
		shown = nil
		cx.layout:close(open.block)
		cx.layout:focus(open.origin)
		return
	end
	local info = cx.session:pane(pane)
	if info == nil then
		return
	end
	comments.leave(cx)
	cx.layout:focus(pane)
	local host = cx.hosts:current()
	local cwd = info.cwd or ""
	if cwd == "" then
		cx:toast("info", "This terminal has no folder yet")
		return
	end
	local base = ""
	local stack = prs.stack(store.host_key(host), cwd)
	if stack ~= nil then
		for _, pr in stack.prs do
			if pr.current then
				base = pr.base
			end
		end
	end
	panel.clear(cx)
	local block = cx:new_block(BLOCK_KIND, { cwd, tostring(pane), base, info.title }, "glimpse")
	if block == nil then
		if host.kind == "local" then
			cx:toast("error", "The review block isn't available", "Run just tern-plugin, then reload plugins")
		else
			cx:toast("error", "Review isn't installed on " .. host.name, "Run just tern-review-host " .. (host.address or host.name))
		end
		return
	end
	comments.link(cx, block, pane)
	shown = { block = block, origin = pane }
	push_marks(cx, block)
end

tern.route.link(function(link: LinkRequest, cx: WindowCx): RouteDecision?
	if string.sub(link.url, 1, #QUOTE_URL) ~= QUOTE_URL then
		return nil
	end
	local query = query_of(link.url)
	local origin = tonumber(query.origin)
	local line = if query.line ~= nil then string.match(query.line, "^%-?%d+$") else nil
	local path = query.path
	local text = query.text
	if origin == nil or line == nil or path == nil or text == nil or cx.session:pane(origin) == nil then
		cx:toast("error", "That comment has no chat to go to", "Open the review from an agent's row")
		return { handled = true }
	end
	comments.link(cx, link.pane, origin)
	comments.comment_on(cx, {
		origin = origin,
		text = text,
		ranges = {},
		ref = "review:" .. link.pane .. ":" .. path .. ":" .. line,
		title = path,
	})
	return { handled = true }
end)

comments.changed(function(cx: WindowCx)
	push_marks(cx, nil)
end)

tern.on("focus", function(ev: { pane: number }, cx: WindowCx)
	if is_review(cx, ev.pane) then
		push_marks(cx, ev.pane)
	end
end)

tern.command({
	id = "review_changes",
	title = "Review the changes in this terminal's folder",
	icon = "workspace-rail",
	run = function(cx: WindowCx)
		local pane = cx.session:focused()
		if pane ~= nil then
			review.open(cx, pane)
		end
	end,
})

return review
