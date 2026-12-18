--!strict

local CLOSE_URL = "copymode://close"
local PARK_URL = "copymode://park"
local ANNOTATE_PATTERN = "^copymode://annotate%?quote=([%w%-_]+)$"
local COPY_BLOCK = "copymode.copy"
local RECORDS_KEY = "active"
local COMMENTS_KEY = "comments"

export type Record = {
	origin: number,
	copy: number,
	tab: number,
}

type Comment = {
	id: string,
	quote: string,
	note: string,
	origin: number,
	title: string,
}

type Quote = {
	origin: number,
	title: string,
	quote: string,
}

local records: { [number]: Record } = {}
local dirty: { [number]: boolean } = {}
local last_focus: number? = nil

local function decode_records(value: any): { [number]: Record }
	local decoded: { [number]: Record } = {}
	if type(value) ~= "table" then
		return decoded
	end
	for _, entry in value do
		if
			type(entry) == "table"
			and type(entry.origin) == "number"
			and type(entry.copy) == "number"
			and type(entry.tab) == "number"
			and entry.origin > 0
			and entry.copy > 0
		then
			decoded[entry.copy] = {
				origin = entry.origin,
				copy = entry.copy,
				tab = entry.tab,
			}
		end
	end
	return decoded
end

local function persist()
	local ok, stored = pcall(function()
		return decode_records(tern.kv.get(RECORDS_KEY))
	end)
	if not ok or type(stored) ~= "table" then
		stored = {}
	end
	for copy in dirty do
		stored[copy] = records[copy]
	end
	table.clear(dirty)
	local merged: { Record } = {}
	for _, record in stored do
		merged[#merged + 1] = record
	end
	tern.kv.set(RECORDS_KEY, merged)
end

local function record_for_copy(copy: number): Record?
	return records[copy]
end

local function forget(record: Record)
	if records[record.copy] == record then
		records[record.copy] = nil
		dirty[record.copy] = true
		persist()
	end
end

local function pane_of(cx: WindowCx, pane: number): PaneInfo?
	for _, info in cx.session:panes() do
		if info.pane == pane then
			return info
		end
	end
	return nil
end

local function has_tab(cx: WindowCx, tab: number): boolean
	for _, info in cx.session:tabs() do
		if info.id == tab then
			return true
		end
	end
	return false
end

local function deal_back(cx: WindowCx, record: Record): boolean
	local info = pane_of(cx, record.origin)
	if info == nil then
		return false
	end
	if info.parked == true then
		cx.layout:unpark(record.origin, { focus = false })
		info = pane_of(cx, record.origin)
		if info == nil then
			return true
		end
		if info.parked == true then
			return false
		end
	end
	if info.tab ~= record.tab and has_tab(cx, record.tab) then
		cx.layout:move_to_tab(record.origin, record.tab, { focus = false })
	end
	return true
end

local function finish(cx: WindowCx, record: Record, focus_origin: boolean)
	forget(record)
	cx.layout:close(record.copy)
	if focus_origin then
		cx.layout:focus(record.origin)
	end
end

local function recover(cx: WindowCx, record: Record, refocus: boolean)
	if not deal_back(cx, record) then
		return
	end
	forget(record)
	if refocus and pane_of(cx, record.origin) ~= nil then
		cx.layout:focus(record.origin)
	end
end

local function recover_orphans(cx: WindowCx, previous: number?)
	for _, record in records do
		if pane_of(cx, record.copy) == nil then
			recover(cx, record, previous == record.copy)
		end
	end
end

local function restore(cx: WindowCx, record: Record)
	local info = pane_of(cx, record.origin)
	if info ~= nil and info.parked == true then
		local ok, why = cx.layout:unpark(record.origin, { focus = false })
		info = pane_of(cx, record.origin)
		if not ok and info ~= nil and info.parked == true then
			cx:toast("error", "Copy mode couldn't restore the pane", tostring(why))
			return
		end
	end
	if info == nil then
		cx:toast("error", "Copy mode's origin pane exited", "It can't be restored")
		finish(cx, record, false)
		return
	end
	if not cx.layout:move(record.origin, record.copy, "swap", { focus = false }) then
		cx:toast("error", "Copy mode couldn't put the pane back in place", "Close copy mode again to retry")
		return
	end
	finish(cx, record, true)
end

local function reconcile(cx: WindowCx)
	last_focus = cx.session:focused()
	recover_orphans(cx, nil)
end

local function park(cx: WindowCx, record: Record)
	local info = pane_of(cx, record.origin)
	if info == nil or info.parked == true then
		return
	end
	local ok, why = cx.layout:park(record.origin)
	if not ok then
		cx:toast("error", "Copy mode couldn't freeze the pane", tostring(why))
		finish(cx, record, true)
	end
end

local function trim(text: string): string
	return (string.gsub(text, "^%s*(.-)%s*$", "%1"))
end

local function lines_of(text: string): { string }
	local lines: { string } = {}
	for line in string.gmatch(text .. "\n", "(.-)\n") do
		lines[#lines + 1] = line
	end
	return lines
end

local function count_text(count: number): string
	if count == 1 then
		return "1 comment"
	end
	return tostring(count) .. " comments"
end

local function hint(cx: WindowCx)
	cx:toast("info", "Select with v, then press m to comment", "Press q to return to the original pane")
end

local function open_copy(cx: WindowCx, origin: number): number?
	local pane = cx.session:pane(origin)
	if pane == nil then
		return nil
	end
	if pane.block == COPY_BLOCK then
		cx:toast("error", "Copy mode lost track of this block", "Close it and start again")
		return nil
	end
	if pane.kind ~= "terminal" and pane.kind ~= "agent" then
		cx:toast("error", "Copy mode starts from a terminal pane")
		return nil
	end
	if pane.floating == true then
		cx:toast("error", "Copy mode can't split a picture in picture", "Dock it first")
		return nil
	end
	for _, record in records do
		if record.origin == origin then
			if pane_of(cx, record.copy) ~= nil then
				cx:toast("error", "Copy mode is already open for this pane")
				return nil
			end
			forget(record)
		end
	end
	local tab = cx.session:tab_of(origin)
	local copy = cx.layout:split(origin, "down", { block = COPY_BLOCK })
	if copy == nil then
		cx:toast("error", "Copy mode couldn't open its block", "Is the plugin enabled on the pane's host?")
		return nil
	end
	if tab == nil then
		cx.layout:close(copy)
		return nil
	end
	records[copy] = {
		origin = origin,
		copy = copy,
		tab = tab,
	}
	dirty[copy] = true
	persist()
	return copy
end

local function decode_comments(value: any): { Comment }
	local decoded: { Comment } = {}
	if type(value) ~= "table" then
		return decoded
	end
	for _, entry in value do
		if
			type(entry) == "table"
			and type(entry.id) == "string"
			and type(entry.quote) == "string"
			and type(entry.note) == "string"
			and type(entry.origin) == "number"
			and type(entry.title) == "string"
		then
			decoded[#decoded + 1] = {
				id = entry.id,
				quote = entry.quote,
				note = entry.note,
				origin = entry.origin,
				title = entry.title,
			}
		end
	end
	return decoded
end

local function load_comments(): { Comment }
	return decode_comments(tern.kv.get(COMMENTS_KEY))
end

local pending_count = #load_comments()

local function set_count(count: number)
	if count ~= pending_count then
		pending_count = count
		tern.chrome.refresh()
	end
end

local function store_comments(comments: { Comment })
	tern.kv.set(COMMENTS_KEY, comments)
	set_count(#comments)
end

tern.chrome.status(function(): { StatusSegment }?
	if pending_count == 0 then
		return nil
	end
	return { { text = count_text(pending_count), tone = "accent", command = "plugin.copymode.comments" } }
end)

local function find_comment(id: string): Comment?
	for _, comment in load_comments() do
		if comment.id == id then
			return comment
		end
	end
	return nil
end

local function drop_comments(ids: { [string]: boolean })
	local kept: { Comment } = {}
	for _, comment in load_comments() do
		if ids[comment.id] ~= true then
			kept[#kept + 1] = comment
		end
	end
	store_comments(kept)
end

local function replace_note(id: string, note: string): boolean
	local comments = load_comments()
	local found = false
	for index, comment in comments do
		if comment.id == id then
			comments[index] = {
				id = comment.id,
				quote = comment.quote,
				note = note,
				origin = comment.origin,
				title = comment.title,
			}
			found = true
		end
	end
	if found then
		store_comments(comments)
	end
	return found
end

local comment_serial = 0

local function new_comment_id(): string
	comment_serial += 1
	return string.format("%.3f-%d", tern.now(), comment_serial)
end

local function format_comments(comments: { Comment }): string
	local blocks: { string } = {}
	for index, comment in comments do
		local marker = tostring(index) .. ". "
		local indent = string.rep(" ", #marker)
		local quoted: { string } = {}
		for _, line in lines_of(comment.quote) do
			quoted[#quoted + 1] = "> " .. line
		end
		local note = string.gsub(comment.note, "\n", "\n" .. indent)
		blocks[#blocks + 1] = marker .. table.concat(quoted, "\n" .. indent) .. "\n\n" .. indent .. note
	end
	return table.concat(blocks, "\n\n")
end

local function source_title(cx: WindowCx): string
	return cx.sessions:current().name .. " · " .. cx.hosts:current().name
end

local function is_omp(cx: WindowCx, pane: PaneInfo): boolean
	if pane.kind ~= "agent" or pane.exited ~= nil then
		return false
	end
	local surface = cx.session:surface(pane.pane, { depth = 1 })
	return type(surface) == "table" and surface.surface.role == "omp.session"
end

local function editor_has(node: TspNode, text: string): boolean
	if node.k == "editor" and node.p and type(node.p.text) == "string" then
		return string.find(node.p.text, text, 1, true) ~= nil
	end
	if node.c then
		for _, child in node.c do
			if editor_has(child, text) then
				return true
			end
		end
	end
	return false
end

local function submit(cx: WindowCx, target: number, comments: { Comment }, send: boolean)
	local pane = cx.session:pane("@focused")
	if pane == nil or pane.pane ~= target or not is_omp(cx, pane) then
		cx:toast("error", "Target changed", "Comments kept. Focus OMP and try again.")
		return
	end
	local text = format_comments(comments)
	local ok, err = pcall(function()
		if send then
			cx.agents:ask(target, text)
		else
			cx:copy(text)
			cx:action("paste")
		end
	end)
	if not ok then
		cx:toast("error", "Comments kept", tostring(err))
		return
	end
	local done: { [string]: boolean } = {}
	for _, comment in comments do
		done[comment.id] = true
	end
	if send then
		drop_comments(done)
		cx:toast("success", "Submitted " .. count_text(#comments))
		return
	end
	tern.timer(500, function(next_cx: WindowCx?)
		if next_cx == nil then
			return
		end
		local current = next_cx.session:pane(target)
		if current and is_omp(next_cx, current) then
			local dock = next_cx.session:surface(target, { root = "dock" })
			if type(dock) == "table" and dock.main and editor_has(dock.main, text) then
				drop_comments(done)
				next_cx:toast("success", "Pasted " .. count_text(#comments))
				return
			end
		end
		next_cx:toast("info", "Couldn't confirm the paste", "Comments kept. Check the OMP prompt.")
	end)
end

local function deliver(cx: WindowCx, comments: { Comment }, send: boolean)
	local target = cx.session:pane("@focused")
	if target == nil or not is_omp(cx, target) then
		cx:toast("info", "Focus the OMP chat that should receive these comments", "Comments kept")
		return
	end
	local title = source_title(cx)
	for _, comment in comments do
		if comment.origin ~= target.pane or comment.title ~= title then
			local verb = if send then "Send" else "Paste"
			local pane = target.pane
			cx:pick({
				placeholder = "Includes comments from another pane",
				items = {
					{ label = "Keep pending", act = "cancel" },
					{ label = verb .. " " .. count_text(#comments) .. " to " .. title, act = "confirm" },
				},
			}):next(function(choice, _, picked)
				if choice and choice.act == "confirm" and picked then
					submit(picked, pane, comments, send)
				end
			end)
			return
		end
	end
	submit(cx, target.pane, comments, send)
end

local function deliver_all(cx: WindowCx, send: boolean)
	local comments = load_comments()
	if #comments == 0 then
		cx:toast("info", "No pending comments")
		return
	end
	deliver(cx, comments, send)
end

local function save_note(cx: WindowCx, source: Quote, note: string)
	local comments = load_comments()
	comments[#comments + 1] = {
		id = new_comment_id(),
		quote = source.quote,
		note = note,
		origin = source.origin,
		title = source.title,
	}
	store_comments(comments)
	cx:toast("success", "Comment saved", count_text(#comments) .. " pending · Alt+Shift+M to review")
end

local advising = false

local function advisor_command(): { string }
	local script = tern.plugin.dir .. "/advisor.py"
	local launch = 'PATH="$HOME/.local/bin:$HOME/.bun/bin:$PATH"; exec python3 "$1"'
	if tern.runtime.os == "windows" then
		local path = string.gsub(script, "\\", "/")
		local distro, file = string.match(path, "^//wsl[^/]*/([^/]+)(/.*)$")
		if distro and file then
			return { "wsl.exe", "-d", distro, "--exec", "/bin/sh", "-lc", launch, "_", file }
		end
		return { "python3", script }
	end
	return { tern.getenv("SHELL") or "/bin/sh", "-lc", launch, "_", script }
end

local function ask_advisor(cx: WindowCx, source: Quote, question: string)
	if advising then
		cx:toast("info", "The advisor is still reviewing a quote")
		return
	end
	local ok, err = pcall(function()
		tern.process.run(advisor_command(), {
			stdin = "Question:\n" .. question .. "\n\nQuoted text:\n" .. source.quote .. "\n",
			timeout_ms = 135000,
		}, function(result: ProcessResult, next_cx: WindowCx?)
			advising = false
			if next_cx == nil then
				return
			end
			local answer = trim(result.stdout)
			if result.timed_out then
				next_cx:toast("error", "Advisor timed out")
			elseif result.status ~= 0 or answer == "" then
				local message = trim(result.stderr)
				local cut = utf8.offset(message, 201)
				if cut then
					message = string.sub(message, 1, cut - 1)
				end
				next_cx:toast("error", "Advisor failed", message)
			else
				save_note(next_cx, source, answer)
			end
		end)
	end)
	if not ok then
		cx:toast("error", "Couldn't start the advisor", tostring(err))
		return
	end
	advising = true
	cx:toast("info", "Asking the advisor", "The reply will appear in pending comments")
end

local function compose(cx: WindowCx, source: Quote, advisor: boolean)
	local action = if advisor then "ask advisor" else "save"
	local prompt = if advisor then "Send this quote to the local OMP advisor. What should it check?" else "Note for this quote"
	cx:prompt({ placeholder = prompt, action = action }):next(function(note, err, next_cx)
		if next_cx == nil then
			return
		end
		if err ~= nil then
			next_cx:toast("error", "Comment not saved", err)
			return
		end
		if note == nil then
			return
		end
		local text = trim(note)
		if text == "" then
			next_cx:toast("info", "A blank comment wasn't saved")
		elseif advisor then
			ask_advisor(next_cx, source, text)
		else
			save_note(next_cx, source, text)
		end
	end)
end

local function choose_quote(cx: WindowCx, pane: PaneInfo, advisor: boolean)
	local items: { PickItem } = {}
	local history = cx.agents:transcript(pane.pane, { last = 12 })
	local origin = pane.pane
	local title = source_title(cx)
	for i = #history, 1, -1 do
		local message = history[i]
		local role = if message.role == "assistant" then "OMP" else "You"
		for line in string.gmatch(message.text, "[^\r\n]+") do
			if #line <= 8192 and string.find(line, "%S") then
				table.insert(items, { label = line, group = role })
				if #items == 200 then
					break
				end
			end
		end
		if #items == 200 then
			break
		end
	end
	if #items == 0 then
		cx:toast("info", "No recent text to quote", "Use Alt+[ to select text in copy mode")
		return
	end
	cx:pick({
		items = items,
		placeholder = "Find a line to quote · Alt+[ for a range",
		action = if advisor then "ask advisor" else "comment",
	}):next(function(choice, _, picked)
		if choice and picked then
			compose(picked, { origin = origin, title = title, quote = choice.label }, advisor)
		end
	end)
end

local review: (WindowCx) -> ()

local function edit_note(cx: WindowCx, comment: Comment)
	cx:prompt({ value = comment.note, placeholder = "Note for this quote" }):next(function(note, err, next_cx)
		if next_cx == nil then
			return
		end
		if err ~= nil then
			next_cx:toast("error", "Comment not changed", err)
			return
		end
		if note ~= nil then
			local text = trim(note)
			if text == "" then
				next_cx:toast("info", "Comment not changed", "The note was empty")
			elseif not replace_note(comment.id, text) then
				next_cx:toast("info", "That comment is no longer pending")
			end
		end
		review(next_cx)
	end)
end

local function comment_actions(cx: WindowCx, comment: Comment)
	cx:pick({
		items = {
			{ label = "Edit note", act = "edit" },
			{ label = "Ask advisor about this quote", act = "advisor" },
			{ label = "Delete comment", act = "delete" },
		},
		placeholder = lines_of(comment.quote)[1],
	}):next(function(choice, err, next_cx)
		if next_cx == nil then
			return
		end
		if err ~= nil then
			next_cx:toast("error", "Copy mode's comment menu failed", err)
			return
		end
		if choice == nil then
			return
		end
		if choice.act == "edit" then
			edit_note(next_cx, comment)
		elseif choice.act == "advisor" then
			compose(next_cx, comment, true)
		elseif choice.act == "delete" then
			drop_comments({ [comment.id] = true })
			next_cx:toast("success", "Comment deleted")
			review(next_cx)
		end
	end)
end

function review(cx: WindowCx)
	local comments = load_comments()
	if #comments == 0 then
		cx:toast("info", "No pending comments")
		return
	end
	local items: { PickItem } = {
		{ label = "Paste all", act = "paste" },
		{ label = "Send all", act = "send" },
	}
	for index, comment in comments do
		items[#items + 1] = {
			label = tostring(index) .. ". " .. lines_of(comment.quote)[1],
			detail = comment.note,
			group = comment.title,
			act = "comment",
			id = comment.id,
		}
	end
	cx:pick({ items = items, placeholder = "Pending comments" }):next(function(choice, err, next_cx)
		if next_cx == nil then
			return
		end
		if err ~= nil then
			next_cx:toast("error", "Copy mode's comments aren't available", err)
			return
		end
		if choice == nil then
			return
		end
		if choice.act == "paste" then
			deliver(next_cx, load_comments(), false)
		elseif choice.act == "send" then
			deliver(next_cx, load_comments(), true)
		else
			local comment = find_comment(choice.id)
			if comment == nil then
				next_cx:toast("info", "That comment is no longer pending")
				review(next_cx)
				return
			end
			comment_actions(next_cx, comment)
		end
	end)
end

local function save_annotation(cx: WindowCx, copy: number, encoded: string)
	local record = record_for_copy(copy)
	if record == nil then
		cx:toast("error", "Copy mode lost track of this block", "Close it and start again")
		return
	end
	local origin = pane_of(cx, record.origin)
	if origin == nil then
		cx:toast("error", "Copy mode's origin pane exited", "The comment was not saved")
		return
	end
	local ok, quote = pcall(tern.base64.decode, encoded)
	if not ok then
		cx:toast("error", "Copy mode couldn't read the selection", tostring(quote))
		return
	end
	compose(cx, { origin = origin.pane, title = source_title(cx), quote = quote }, false)
end

tern.command({
	id = "open",
	title = "Browse this pane's scrollback in copy mode",
	run = function(cx)
		local origin = cx.session:focused()
		if origin == nil then
			return
		end
		local active = record_for_copy(origin)
		if active ~= nil then
			restore(cx, active)
			return
		end
		open_copy(cx, origin)
	end,
})

tern.command({
	id = "close",
	title = "Exit copy mode and restore the pane",
	run = function(cx)
		local focused = cx.session:focused()
		if focused == nil then
			return
		end
		local record = record_for_copy(focused)
		if record ~= nil then
			restore(cx, record)
		end
	end,
})

tern.override("close_pane", function(cx)
	local focused = cx.session:focused()
	if focused == nil then
		return nil
	end
	local record = record_for_copy(focused)
	if record == nil then
		return nil
	end
	restore(cx, record)
	return true
end)

tern.command({
	id = "annotate",
	title = "Annotate an OMP reply or terminal selection",
	run = function(cx)
		local focused = cx.session:focused()
		if focused == nil then
			return
		end
		local info = pane_of(cx, focused)
		if info ~= nil and is_omp(cx, info) then
			choose_quote(cx, info, false)
			return
		end
		if info ~= nil and info.block == COPY_BLOCK then
			hint(cx)
			return
		end
		for _, record in records do
			if record.origin == focused and pane_of(cx, record.copy) ~= nil then
				cx.layout:focus(record.copy)
				hint(cx)
				return
			end
		end
		if open_copy(cx, focused) ~= nil then
			hint(cx)
		end
	end,
})

tern.command({
	id = "advisor",
	title = "Ask the OMP advisor about a quote",
	run = function(cx)
		local pane = cx.session:pane("@focused")
		if pane == nil or not is_omp(cx, pane) then
			cx:toast("info", "Focus an OMP conversation", "Or choose a pending quote with Alt+Shift+M")
			return
		end
		choose_quote(cx, pane, true)
	end,
})

tern.command({
	id = "comments",
	title = "Review pending comments",
	run = function(cx)
		review(cx)
	end,
})

tern.command({
	id = "paste_comments",
	title = "Paste pending comments into the focused OMP chat",
	run = function(cx)
		deliver_all(cx, false)
	end,
})

tern.command({
	id = "send_comments",
	title = "Send pending comments to the focused OMP chat",
	run = function(cx)
		deliver_all(cx, true)
	end,
})

tern.route.link(function(link, cx)
	if link.pane == nil then
		return nil
	end
	local encoded = string.match(link.url, ANNOTATE_PATTERN)
	if encoded ~= nil then
		save_annotation(cx, link.pane, encoded)
		return { handled = true }
	end
	if link.url ~= CLOSE_URL and link.url ~= PARK_URL then
		return nil
	end
	local record = record_for_copy(link.pane)
	if link.url == PARK_URL then
		if record ~= nil then
			park(cx, record)
		end
		return { handled = true }
	end
	if record ~= nil then
		restore(cx, record)
		return { handled = true }
	end
	local pane = pane_of(cx, link.pane)
	if pane ~= nil and pane.block == COPY_BLOCK then
		cx.layout:close(link.pane)
		return { handled = true }
	end
	return nil
end)

tern.on("focus", function(ev, cx)
	local previous = last_focus
	last_focus = ev.pane
	recover_orphans(cx, previous)
	set_count(#load_comments())
end)

tern.on("pane_closed", function(ev, cx)
	local record = record_for_copy(ev.pane)
	if record ~= nil then
		recover(cx, record, last_focus == ev.pane)
	end
end)

tern.on("window_start", reconcile)

records = decode_records(tern.kv.get(RECORDS_KEY))
