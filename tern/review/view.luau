--!strict
local ui = tern.ui

type Line = { sign: string, old: number?, new: number?, text: string }
type Kind = "code" | "config" | "test" | "docs" | "generated"
type Hunk = { at: number, trivial: boolean }
type File = {
	path: string, status: string, added: number, removed: number, digest: string,
	lang: string?, kind: Kind, important: boolean, lines: { Line }, hunks: { Hunk },
}
type Omitted = { kind: Kind, count: number }
type State = {
	cwd: string, origin: number, title: string,
	base: string, branch: string,
	files: { File }, mode: "important" | "all", shown: { File }, omitted: { Omitted },
	file: number, rows: { Line }, jumps: { number },
	line: number, anchor: number?, top: number, page: number,
	reviewed: { [string]: string },
	marks: { [string]: number },
	status: "loading" | "ready" | "clean" | "error", error: string?,
}

type Runs = { Span | string }
type Decor = { from: number, to: number, s: string }

local RAIL_MIN_COLS = 70
local KIND_LABELS: { [Kind]: { string } } = {
	code = { "code", "code" },
	config = { "config", "config" },
	test = { "test", "tests" },
	docs = { "doc", "docs" },
	generated = { "generated", "generated" },
}
local FILES_ID = "main.review.files.list."
local PATH_ESCAPES = { ["\n"] = "\\n", ["\r"] = "\\r", ["\t"] = "\\t" }

local function pathLabel(path: string): string
	return (string.gsub(path, "[\n\r\t]", PATH_ESCAPES))
end

local function compactPath(path: string, cols: number): string
	if #path <= cols then
		return path
	end
	local start = utf8.offset(path, 1 - cols)
	if not start or start == 1 then
		return path
	end
	return "…" .. string.sub(path, string.find(path, "/", start, true) or start)
end

local function totals(added: number, removed: number): Runs
	return { ui.span("+" .. added, "success mono"), " ", ui.span("-" .. removed, "error mono") }
end

local function pending(count: number): string
	return string.format(if count == 1 then "%d pending comment" else "%d pending comments", count)
end

local function summary(state: State): string
	if #state.omitted == 0 then
		return `{#state.shown} of {#state.files} files`
	end
	local parts: { string } = {}
	for _, omitted in state.omitted do
		local label = KIND_LABELS[omitted.kind][if omitted.count == 1 then 1 else 2]
		parts[#parts + 1] = `{omitted.count} {label}`
	end
	return `{#state.shown} of {#state.files} files · left out {table.concat(parts, ", ")}`
end

local function fileMark(file: File, state: State): (string, string, string)
	local reviewed = state.reviewed[file.path]
	if reviewed == file.digest then
		return "✓", "success", "Reviewed"
	end
	if reviewed then
		return "!", "warning", "Changed since review"
	end
	return " ", "muted", ""
end

local function lineText(key: string, spans: Runs, grow: number?, title: string?): Node
	return ui.node("text", { key = key, spans = spans, truncate = "middle", grow = grow, title = title })
end

local function headerRow(key: string, lead: Runs, tail: Runs, title: string?): Node
	return ui.node("row", { key = key, gap = "sm" }, {
		lineText("lead", lead, 1, title),
		ui.node("text", { key = "tail", spans = tail, wrap = "none", shrink = 0, max = { w = 0.6 } }),
	})
end

local function fileDescription(file: File, path: string, mark: string, comments: number): string
	local text = string.format("%s %s, +%d -%d", file.status, path, file.added, file.removed)
	if mark ~= "" then
		text ..= ", " .. mark
	end
	if comments > 0 then
		text ..= ", " .. pending(comments)
	end
	return text
end

local function commentTotals(marks: { [string]: number }): { [string]: number }
	local counts: { [string]: number } = {}
	for key, count in marks do
		local path = string.match(key, "^(.*):%-?%d+$")
		if path ~= nil then
			counts[path] = (counts[path] or 0) + count
		end
	end
	return counts
end

local function fileRail(state: State, cx: BlockCx, comments: { [string]: number }, changed: boolean): Node
	local cols = math.clamp(math.floor(cx.cols * 0.39), 28, 44)
	local width = string.format("%dch", cols)
	local items = table.create(#state.shown) :: { Node }
	for i, file in state.shown do
		local mark, tone, review = fileMark(file, state)
		local count = comments[file.path] or 0
		local countText = if count > 0 then tostring(count) .. "c " else ""
		local path = pathLabel(file.path)
		local pathCols = math.max(3, cols - 13 - #tostring(file.added) - #tostring(file.removed) - #countText)
		local description = fileDescription(file, path, review, count)
		items[i] = ui.node("item", {
			key = file.path,
			label = {
				ui.span(mark .. " ", tone),
				ui.span(file.status .. " ", "muted"),
				ui.span(countText, "accent mono"),
				ui.span(compactPath(path, pathCols), "path"),
			},
			value = totals(file.added, file.removed),
			title = description,
			aria = description,
		})
	end
	return ui.node("col", { key = "files", gap = "xs", min = { w = width }, max = { w = width } }, {
		lineText("heading", { ui.span(if changed then "! Changed since review" else "Files", if changed then "warning" else "muted") }),
		ui.node("list", {
			key = "list",
			aria = "Changed files",
			selected = FILES_ID .. state.shown[state.file].path,
			max = { lines = math.max(1, math.floor(math.min(state.page, cx.rows - 6) * 0.72)) },
		}, items),
	})
end

local function fileHeader(state: State, file: File, path: string, comments: number, cx: BlockCx): Node
	if cx.cols >= RAIL_MIN_COLS then
		local hunk = 0
		for i, row in state.jumps do
			if row > state.line then
				break
			end
			hunk = i
		end
		local label = if hunk > 0 then string.format("Hunk %d of %d", hunk, #state.jumps) else ""
		return headerRow("file", { ui.span(path, "path strong") }, { ui.span(label, "muted mono") }, path)
	end

	local mark, tone, review = fileMark(file, state)
	local detail = totals(file.added, file.removed)
	if comments > 0 then
		table.insert(detail, ui.span("  " .. comments .. "c", "accent mono"))
	end
	if review ~= "" then
		table.insert(detail, ui.span("  " .. (if cx.cols >= 55 then review else mark), tone))
	end
	return headerRow("file", {
		ui.span(string.format("%d/%d %s  ", state.file, #state.shown, file.status), "muted mono"),
		ui.span(path, "path strong"),
	}, detail, fileDescription(file, path, review, comments))
end

local function utf16Length(text: string): number
	if not string.find(text, "[\128-\255]") then
		return #text
	end
	local units = 0
	for _, codepoint in utf8.codes(text) do
		units += if codepoint > 0xFFFF then 2 else 1
	end
	return units
end

local function diff(state: State, file: File, path: string): Node
	local count = #state.rows
	local text = table.create(count) :: { string }
	local gutter = table.create(count) :: { Runs }
	local virt = table.create(count) :: { string | Runs }
	local decor: { Decor } = {}
	local anchor = state.anchor or state.line
	local first, last = math.min(anchor, state.line), math.max(anchor, state.line)
	local largest = 0
	for _, line in state.rows do
		largest = math.max(largest, line.old or 0, line.new or 0)
	end
	local digits = math.max(3, #tostring(largest))
	local numbers = string.format("%%%ds %%%ds ", digits, digits)
	local separator = string.rep("─", 2 * digits + 1) .. " "
	local prefix = file.path .. ":"
	local offset = 0
	local name = "Diff for " .. path
	if first ~= last then
		name ..= string.format(", rows %d to %d selected", first, last)
	end
	for i, line in state.rows do
		local inRange = first <= i and i <= last
		local pointer = if i == state.line then "> " elseif inRange then "| " else "  "
		local tint = if line.sign == "+" then "success" elseif line.sign == "-" then "error" elseif line.sign == "@" then "muted" else ""
		local columns = if line.sign == "@" then separator else string.format(numbers, line.old or "", line.new or "")
		gutter[i] = {
			ui.span(pointer, "accent"),
			ui.span(columns, "muted mono"),
			ui.span(line.sign .. "  ", tint),
		}
		local lineNumber: string? = nil
		if line.new then
			lineNumber = tostring(line.new)
		elseif line.old then
			lineNumber = "-" .. line.old
		end
		local marks = if lineNumber then state.marks[prefix .. lineNumber] else nil
		virt[i] = if marks and marks > 0 then { ui.span("  [" .. pending(marks) .. "]", "accent") } else ""
		if i == state.line then
			if line.sign == "@" then
				name ..= ", hunk header"
			end
			if line.old then
				name ..= ", old line " .. line.old
			end
			if line.new then
				name ..= ", new line " .. line.new
			end
			if marks and marks > 0 then
				name ..= ", " .. pending(marks)
			end
		end
		text[i] = line.text
		local finish = offset + utf16Length(line.text)
		local fade = if line.sign == "+" then "" else tint
		if finish > offset and (inRange or fade ~= "") then
			local style = fade
			if inRange then
				style = if fade == "" then "mark" else fade .. " mark"
			end
			table.insert(decor, { from = offset, to = finish, s = style })
		end
		offset = finish + 1
	end
	return ui.node("editor", {
		key = "diff", aria = name, readonly = true, lang = file.lang, nowrap = true,
		placeholder = if count == 0 then "No line changes" else nil,
		maxLines = state.page, topline = state.top, followCursor = false,
		text = table.concat(text, "\n"), gutter = gutter, virt = virt, decor = decor,
	})
end

local function hint(keys: { string }, action: string): Node
	return ui.node("row", { gap = "xs", basis = "content", align = "center" }, {
		ui.node("kbd", { keys = keys }),
		ui.node("text", { wrap = "none", spans = { ui.span(action, "muted") } }),
	})
end

local function dock(state: State, file: File?): Node
	local hints: { Node } = {}
	if file then
		if #state.rows > 1 then
			table.insert(hints, hint({ "j", "k" }, "line"))
		end
		if #state.jumps > 0 then
			table.insert(hints, hint({ "]", "[" }, "hunk"))
		end
		if #state.shown > 1 then
			table.insert(hints, hint({ "n", "p" }, "file"))
		end
		table.insert(hints, hint({ "a" }, if state.mode == "all" then "important only" else "all files"))
		if #state.rows > 0 then
			table.insert(hints, hint({ "v" }, if state.anchor then "clear range" else "select range"))
		end
		local line = state.rows[state.line]
		if line and (line.new or line.old) then
			table.insert(hints, hint({ "m" }, "comment"))
		end
		table.insert(hints, hint({ "r" }, if state.reviewed[file.path] == file.digest then "unmark reviewed" else "mark reviewed"))
	end
	if state.status ~= "loading" then
		table.insert(hints, hint({ "shift", "r" }, "reload"))
	end
	table.insert(hints, hint({ "q" }, "close"))
	return ui.col({ ui.node("row", { gap = "md", wrap = true }, hints) })
end

return function(state: State, cx: BlockCx): BlockView
	if state.status ~= "ready" then
		local heading: Runs = { ui.span(state.title, "strong") }
		local message: Span
		if state.status == "clean" then
			message = ui.span("No changes against " .. state.base, "muted")
		elseif state.status == "error" then
			message = ui.span(state.error or "Couldn’t load changes", "error")
		else
			message = ui.span("Loading changes…", "muted")
		end
		local header = if state.status == "clean" and state.branch ~= ""
			then headerRow("title", heading, { ui.span(state.branch, "muted") })
			else lineText("title", heading)
		return { main = ui.col({ header, ui.text(message) }), dock = dock(state, nil) }
	end

	local file = state.shown[state.file]
	local added, removed, reviewed, changed = 0, 0, 0, false
	for _, item in state.files do
		added += item.added
		removed += item.removed
	end
	for _, item in state.shown do
		local digest = state.reviewed[item.path]
		if digest == item.digest then
			reviewed += 1
		elseif digest then
			changed = true
		end
	end
	local comments = commentTotals(state.marks)
	local path = pathLabel(file.path)
	local code = ui.node("col", { key = "code", gap = "xs", grow = 1 }, {
		fileHeader(state, file, path, comments[file.path] or 0, cx),
		diff(state, file, path),
	})
	local body = { code }
	if cx.cols >= RAIL_MIN_COLS then
		table.insert(body, 1, fileRail(state, cx, comments, changed))
	end
	return {
		main = ui.col({
			ui.node("col", { key = "header", gap = "none" }, {
				headerRow("title", { ui.span(state.title, "strong") }, {
					ui.span(string.format("%d of %d reviewed", reviewed, #state.shown), "muted mono"),
				}),
				headerRow("comparison", { state.branch, ui.span(" against ", "muted"), state.base }, totals(added, removed)),
				lineText("summary", { ui.span(summary(state), "muted") }),
			}),
			ui.node("row", { key = "review", gap = "md", align = "start" }, body),
		}),
		dock = dock(state, file),
	}
end
