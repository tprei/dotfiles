--!strict
local markdown = require("./markdown")
local types = require("./types")

export type Node = { id: string, text: string, of: "source" | "drawn", from: number, to: number }
export type Shown = {
	node: Node,
	kind: types.Kind?,
	first: number?,
	last: number?,
	rows: number?,
	tight: boolean?,
}
export type Part = {
	work: ("step" | "event" | "carried")?,
	shown: { Shown },
	alone: { Shown }?,
	card: TspNode?,
	at: number?,
	took: number?,
	ended: boolean?,
	live: boolean?,
	added: number?,
	removed: number?,
	name: string?,
	joins: string?,
}
export type Folds = {
	steps: boolean,
	finished: boolean,
	thoughts: boolean,
	thought_rows: number?,
}

local TOOL = "omp.tool."
local NOTICE = "omp.notice"
local FOOTER = "omp.turn.usage"
local FAILED = "omp.assistant.abort"
local BUTTONS = "omp.error.actions"
local IRC = "omp.irc."
local RECEIPT = "omp.fleet.receipt"
local WELCOME = "omp.welcome"
local SILENT = { "omp.user.tools", FOOTER, "omp.usage.turn", "omp.reads" }
local INLINE = { "text", "icon", "kbd", "badge", "elapsed" }
local BLOCK = { "^%s*[-+*]%s", "^%s*%d+[.)]%s", "^%s*[>|#]" }
local ESCAPES = { "\27%[[%d;:?]*%a", "\27%][^\7\27]*\7", "\27%][^\7\27]*\27\\", "[^\n]*\r" }
local THOUGHT = "\0thought"

local outline = {}

local function starts(role: string, prefix: string): boolean
	return string.sub(role, 1, #prefix) == prefix
end

local function any(role: string, prefixes: { string }): boolean
	for _, prefix in prefixes do
		if starts(role, prefix) then
			return true
		end
	end
	return false
end

local function props_of(node: TspNode): { [string]: any }
	return node.p or {}
end

local function children_of(node: TspNode): { TspNode }
	local children: { TspNode }? = node.c
	return if children then children else {}
end

type Span = { t: string?, s: string? }

local function role_of(node: TspNode): string
	local role: unknown = props_of(node).role
	return if type(role) == "string" then role else ""
end

local function number_of(value: unknown): number?
	return if type(value) == "number" then value else nil
end

local function words(value: unknown): string
	if type(value) == "string" then
		return value
	elseif type(value) ~= "table" then
		return ""
	end
	local parts: { string } = {}
	for _, span in value :: { Span } do
		if not string.find(span.s or "", "icon", 1, true) then
			parts[#parts + 1] = span.t or ""
		end
	end
	return table.concat(parts)
end

local function text_of(node: TspNode): string
	local props = props_of(node)
	local text = words(props.text)
	return if text ~= "" then text else words(props.spans)
end

local function capitalized(text: string): string
	return string.upper(string.sub(text, 1, 1)) .. string.sub(text, 2)
end

local function one_line(text: string): string
	return (string.gsub(string.match(text, "^%s*(.-)%s*$") or "", "%s+", " "))
end

local function count_lines(text: string): number
	local _, breaks = string.gsub(text, "\n", "")
	return breaks + 1
end

local function printed(text: string): string
	local out = string.gsub(text, "\r+\n", "\n")
	for _, pattern in ESCAPES do
		out = string.gsub(out, pattern, "")
	end
	return out
end

local function diff_text(hunks: unknown): string
	local lines: { string } = {}
	if type(hunks) == "table" then
		for _, hunk in hunks :: { { lines: { string } } } do
			table.move(hunk.lines, 1, #hunk.lines, #lines + 1, lines)
		end
	end
	return table.concat(lines, "\n")
end

local function shown_of(id: string, text: string, of: "source" | "drawn", kind: types.Kind?): Shown
	return { node = { id = id, text = text, of = of, from = #text, to = 0 }, kind = kind }
end

local function failed(node: TspNode): boolean
	local spans: unknown = props_of(node).spans
	local first: Span? = if type(spans) == "table" then (spans :: { Span })[1] else nil
	return starts(role_of(node), FAILED) or (first ~= nil and string.find(first.s or "", "error", 1, true) ~= nil)
end

local function inline(node: TspNode, out: { string }): boolean
	if node.k == "row" then
		for _, child in children_of(node) do
			if not inline(child, out) then
				return false
			end
		end
		return true
	end
	local text = one_line(text_of(node))
	if text ~= "" then
		out[#out + 1] = text
	end
	return table.find(INLINE, node.k) ~= nil
end

local function named(node: TspNode, role: string): string
	for _, child in children_of(node) do
		local text = if role_of(child) == role then one_line(text_of(child)) else named(child, role)
		if text ~= "" then
			return text
		end
	end
	return ""
end

local function gather(node: TspNode, kind: types.Kind?, out: { Shown })
	local role = role_of(node)
	if any(role, SILENT) then
		return
	end
	local source = node.k == "md"
	local text = ""
	local line: { string } = {}
	local children = children_of(node)
	if node.k == "row" and inline(node, line) then
		local bad = children[1] ~= nil and failed(children[1])
		if role == BUTTONS then
			out[#out + 1] = shown_of(node.id, table.concat(line, "  ") .. "\n", "drawn", "fold")
		elseif #line > 0 then
			out[#out + 1] = shown_of(node.id, table.concat(line, " "), "drawn", if bad then "bad" else kind or "text")
		end
		return
	elseif role == WELCOME then
		local mark: { string } = {}
		for _, part in { ".wordmark", ".version" } do
			mark[#mark + 1] = named(node, WELCOME .. part)
		end
		out[#out + 1] = shown_of(node.id, `\n\n\n{table.concat(mark, " ")}\n\n\n\n\n\n\n`, "drawn", "fold")
		return
	elseif node.k == "card" or node.k == "section" then
		local props = props_of(node)
		local head = if type(props.head) == "table" then one_line(words(props.head)) else ""
		local from = #out + 1
		if head ~= "" then
			out[from] = shown_of(node.id, head, "drawn", if node.k == "section" then "fold" else kind)
		end
		if node.k == "card" or props.collapsed ~= true then
			for _, child in children do
				gather(child, kind, out)
			end
		end
		for at = from + 1, #out do
			out[at].tight = node.k == "card"
		end
		return
	elseif source or node.k == "text" or node.k == "code" then
		text = text_of(node)
	elseif node.k == "ansi" then
		text = printed(text_of(node))
	elseif node.k == "diff" and props_of(node).hunks ~= nil then
		text = diff_text(props_of(node).hunks)
	elseif #children == 0 and table.find(INLINE, node.k) == nil then
		text = text_of(node)
	else
		for _, child in children do
			gather(child, kind, out)
		end
		return
	end
	if string.find(text, "%S") then
		local drawn: types.Kind = if failed(node)
			then "bad"
			elseif node.k == "text" then "text"
			elseif node.k == "code" then "code"
			else "out"
		out[#out + 1] = if source
			then shown_of(node.id, text, "source", kind)
			else shown_of(node.id, (string.gsub(text, "%s+$", "")), "drawn", kind or drawn)
	end
end

local function preview_of(value: unknown): number?
	return if type(value) == "table" then number_of((value :: { lines: number? }).lines) else nil
end

local function clip(shown: Shown, limit: number?, follow: boolean)
	local total = count_lines(shown.node.text)
	if limit == nil or total <= limit then
		return
	elseif follow then
		shown.first = total - limit + 1
	else
		shown.last = limit
	end
end

local function tool_body(node: TspNode, limit: number?, command: string, out: { Shown })
	for _, child in children_of(node) do
		local props = props_of(child)
		local from = #out + 1
		if child.k == "shell" then
			out[from] = shown_of(child.id, command, "drawn", "code")
		elseif child.k == "col" or child.k == "section" then
			tool_body(child, limit, command, out)
			continue
		else
			gather(child, nil, out)
		end
		for at = from, #out do
			out[at].tight = child.k ~= "ansi"
			clip(out[at], preview_of(props.preview) or limit, props.follow == true)
		end
	end
end

local function command_of(node: TspNode): string
	local props = props_of(node)
	local command = words(props.command)
	return if command ~= "" then command else words(props.target)
end

local function title_of(node: TspNode): string
	local title = one_line(words(props_of(node).title))
	return if title ~= "" then title else capitalized((string.gsub(role_of(node), "^omp%.tool%.", "")))
end

local function changes(node: TspNode): (number, number)
	local added, removed = 0, 0
	local meta: unknown = props_of(node).meta
	local entries: { unknown } = if type(meta) == "table" then meta :: { unknown } else {}
	for _, entry in entries do
		for word in string.gmatch(if type(entry) == "string" then entry else "", "%S+") do
			added += tonumber(string.match(word, "^%+(%d+)$") or "0") or 0
			removed += tonumber(string.match(word, "^%-(%d+)$") or string.match(word, "^−(%d+)$") or "0") or 0
		end
	end
	return added, removed
end

function outline.stat(added: number, removed: number): string
	return (if added > 0 then ` +{added}` else "") .. (if removed > 0 then ` −{removed}` else "")
end

function outline.card(node: TspNode): { Shown }
	local props = props_of(node)
	local out: { Shown } = { shown_of(node.id, title_of(node), "drawn", "step") }
	if props.collapsed ~= true or (props.preview ~= nil and props.preview ~= "none") then
		tool_body(node, preview_of(props.preview), command_of(node), out)
	end
	return out
end

local function job_of(node: TspNode): string
	local title: unknown = props_of(node).title
	local first = if type(title) == "table" then (title :: { Span })[1] else nil
	return capitalized(one_line(if first then first.t or "" else words(title)))
end

local function tool(node: TspNode, folds: Folds): Part
	local props = props_of(node)
	local waits = props.name == "wait" and props.preview == "none" and props.collapsible == true
	local intent = if waits then "" else capitalized(one_line(words(props.intent)))
	local added, removed = changes(node)
	local stat = outline.stat(added, removed)
	local line = if intent ~= "" then intent .. stat else one_line(`{title_of(node)}{stat} {command_of(node)}`)
	return {
		work = "step",
		shown = if folds.steps then { shown_of(node.id, line, "drawn", "step") } else outline.card(node),
		card = node,
		at = number_of(props.at),
		took = number_of(props.took),
		ended = props.status == "cancelled",
		added = added,
		removed = removed,
		name = intent,
		joins = if waits then job_of(node) else nil,
	}
end

local function receipts(node: TspNode): { TspNode }
	local role = role_of(node)
	local children = children_of(node)
	if role == RECEIPT then
		return { node }
	elseif role == "omp.activity" and #children == 1 then
		return receipts(children[1])
	end
	local out: { TspNode } = {}
	if role == "omp.status-block" then
		for _, child in children do
			if role_of(child) == RECEIPT then
				out[#out + 1] = child
			end
		end
	end
	return out
end

local function message(node: TspNode): TspNode?
	local children = children_of(node)
	if node.k == "card" and starts(role_of(node), IRC) then
		return node
	elseif role_of(node) == "omp.activity" and #children == 1 then
		return message(children[1])
	end
	return nil
end

local function irc(card: TspNode): Part
	local spans: unknown = props_of(card).head
	local list: { Span } = if type(spans) == "table" then spans :: { Span } else {}
	local head: { string } = {}
	for _, span in list do
		head[#head + 1] = if string.find(span.s or "", "icon", 1, true) then "←" else span.t or ""
	end
	local title = one_line(table.concat(head, " "))
	local body = ""
	for _, child in children_of(card) do
		if child.k == "md" and body == "" then
			body = " " .. one_line(text_of(child))
		end
	end
	local whole = shown_of(card.id, title .. body, "drawn", "text")
	whole.rows = 1
	return { work = "event", shown = { shown_of(card.id, title, "drawn", "step") }, alone = { whole } }
end

local function finished(node: TspNode): string
	local list = receipts(node)
	if #list == 1 then
		return one_line(named(list[1], RECEIPT .. ".name") .. " " .. named(list[1], RECEIPT .. ".verb"))
	end
	local verbs: { string } = {}
	local counts: { [string]: number } = {}
	for _, receipt in list do
		local verb = named(receipt, RECEIPT .. ".verb")
		if counts[verb] == nil then
			verbs[#verbs + 1] = verb
		end
		counts[verb] = (counts[verb] or 0) + 1
	end
	for at, verb in verbs do
		verbs[at] = `{counts[verb]} {verb}`
	end
	return table.concat(verbs, ", ")
end

local function is_block(line: string): boolean
	for _, pattern in BLOCK do
		if string.find(line, pattern) then
			return true
		end
	end
	return false
end

local function same_words(line: string): string
	local plain = string.gsub(line, "^Still ", "")
	return (string.gsub(string.lower(plain), "[%s%.]+$", ""))
end

local function thought_steps(text: string): { { first: number, last: number } }
	local out: { { first: number, last: number } } = {}
	local fenced, open, titled = false, false, false
	local said = ""
	for at, line in string.split(text, "\n") do
		local fence = markdown.fence(line)
		if string.find(line, "%S") == nil and not fenced then
			open = false
		else
			local held = out[#out]
			local title = string.find(line, "^%s*%*%*[^*]+%*%*%s*$") ~= nil
			local inside = open or fenced or fence or is_block(line) or (titled and not title)
			local again = not open and same_words(line) == said
			if held and (inside or again) then
				held.last = if again then held.last else at
			else
				out[#out + 1] = { first = at, last = at }
				titled = title
				said = same_words(line)
			end
			open = true
		end
		if fence then
			fenced = not fenced
		end
	end
	return out
end

local function thought(section: TspNode, folds: Folds, out: { Part })
	if folds.thoughts then
		local children = children_of(section)
		local head = if children[1] then text_of(children[1]) else ""
		local line = shown_of(section.id, if head ~= "" then head else "Thought", "drawn", "step")
		out[#out + 1] = { work = "step", shown = { line }, name = THOUGHT, joins = THOUGHT }
		return
	end
	local bodies: { Shown } = {}
	for _, child in children_of(section) do
		if child.k == "md" then
			gather(child, "thought", bodies)
		end
	end
	for _, body in bodies do
		for _, step in thought_steps(body.node.text) do
			local line: Shown = {
				node = body.node,
				kind = "thought",
				first = step.first,
				last = if folds.thought_rows then step.first else step.last,
				rows = folds.thought_rows,
			}
			out[#out + 1] = { work = "step", shown = { line } }
		end
	end
end

local function reply(node: TspNode, folds: Folds, out: { Part })
	local said: Part? = nil
	local took, ended, live = 0, false, false
	for _, child in children_of(node) do
		local role = role_of(child)
		live = live or props_of(child).stream == true
		if child.k == "section" and starts(role, "omp.thinking") then
			took += number_of(props_of(child).took) or 0
			thought(child, folds, out)
			said = nil
		else
			local part: Part = said or { shown = {} }
			gather(child, nil, part.shown)
			if said == nil and #part.shown > 0 then
				out[#out + 1] = part
				said = part
			end
			ended = ended or starts(role, FOOTER)
		end
	end
	for _, part in out do
		part.at = number_of(props_of(node).at)
		part.took = if part.work then took else nil
		part.ended = ended
		part.live = live
	end
end

function outline.read(node: TspNode, folds: Folds): { Part }
	local out: { Part } = {}
	local role = role_of(node)
	local children = children_of(node)
	local first = if children[1] then role_of(children[1]) else ""
	local received = message(node)
	local ended = finished(node)
	if props_of(node).hidden == true or node.k == "toast" then
		return out
	elseif received then
		local part = irc(received)
		out[1] = if received == node then part else { work = "carried", shown = part.alone or part.shown }
	elseif ended ~= "" then
		local alone: { Shown } = {}
		gather(node, nil, alone)
		out[1] = { work = "event", shown = { shown_of(node.id, ended, "drawn", "step") }, alone = alone }
	elseif node.k == "tool" or (node.k == "card" and starts(role, TOOL)) then
		out[1] = tool(node, folds)
	elseif role == "omp.compact" then
		for _, child in children do
			for _, part in outline.read(child, folds) do
				out[#out + 1] = part
			end
		end
	elseif starts(role, "omp.assistant") then
		reply(node, folds, out)
	else
		local notice = starts(role, NOTICE) or starts(first, NOTICE)
		local carried = notice or first == "omp.usage.turn" or props_of(node).chatPart == "note"
		local kind: types.Kind? = if notice then "note" elseif string.find(role, "%.user$") then "ask" else nil
		local shown: { Shown } = {}
		gather(node, kind, shown)
		if #shown > 0 then
			out[1] = { work = if carried then "carried" else nil, shown = shown }
		end
	end
	return out
end

function outline.elapsed(ms: number): string
	local seconds = ms // 1000
	if seconds < 60 then
		return string.format("%.1fs", ms // 100 / 10)
	end
	local minutes = seconds // 60
	return if minutes < 60
		then string.format("%dm %02ds", minutes, seconds % 60)
		else string.format("%dh %02dm", minutes // 60, minutes % 60)
end

return outline
