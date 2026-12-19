--!strict
local hints = require("./hints")
local list = require("./list")

type Session = { pane: PaneInfo, verb: list.Verb, plan: hints.Plan, typed: string }
type StripModel = { verb: string, other: string, typed: string }
type StripEvent = { key: string, ev: string, value: string, [string]: any }

local MOUNT = "xk-strip"
local SHEET = "hints"
local TOAST_CHARS = 72

local active: Session? = nil

local function strip_model(session: Session): StripModel
	if session.verb == "copy" then
		return { verb = "Copy", other = "paste", typed = session.typed }
	end
	return { verb = "Paste", other = "copy", typed = session.typed }
end

local function close()
	if active == nil then
		return
	end
	active = nil
	tern.css(SHEET, "")
	tern.ui.unmount(MOUNT)
end

local function clip(text: string): string
	local cut = utf8.offset(text, TOAST_CHARS + 1)
	if cut then
		return string.sub(text, 1, cut - 1) .. "…"
	end
	return text
end

local function deliver(cx: WindowCx, verb: list.Verb, text: string)
	if verb == "copy" then
		cx:copy(text)
		cx:toast("success", "Copied", clip(text))
	else
		cx:action("text:" .. string.gsub(text, "\\", "\\\\"))
	end
end

local function redraw(session: Session)
	tern.css(SHEET, hints.sheet(session.plan, session.typed))
	tern.ui.update(MOUNT, strip_model(session))
end

local function on_event(ev: StripEvent, cx: WindowCx)
	local session = active
	if session == nil then
		return
	end
	if ev.ev == "blur" then
		close()
	elseif ev.ev == "letter" then
		local typed = session.typed .. ev.value
		local text = hints.text(session.plan, typed)
		if text ~= nil then
			close()
			deliver(cx, session.verb, text)
			return
		end
		session.typed = if hints.live(session.plan, typed) then typed else ""
		redraw(session)
	elseif ev.ev == "key" and ev.value == "verb" then
		session.verb = if session.verb == "copy" then "paste" else "copy"
		redraw(session)
	elseif ev.ev == "key" and ev.value == "list" then
		close()
		list.open(cx, session.pane, session.verb, deliver)
	elseif ev.ev == "key" and ev.value == "close" then
		close()
	end
end

local function on_closed(reason: "dismissed" | "detached" | "failed", detail: string?, cx: WindowCx)
	active = nil
	tern.css(SHEET, "")
	if reason == "failed" then
		cx:toast("error", "Extrakto hints failed", detail)
	end
end

tern.command({
	id = "open",
	title = "Extract text from this pane",
	run = function(cx: WindowCx)
		if active ~= nil or list.busy() then
			return
		end
		local pane = cx.session:pane("@focused")
		if pane == nil or (pane.kind ~= "terminal" and pane.kind ~= "agent") then
			cx:toast("info", "Extrakto works on terminal panes")
			return
		end
		local plan = hints.plan(cx, pane)
		if #plan.items == 0 then
			list.open(cx, pane, "copy", deliver)
			return
		end
		local session: Session = { pane = pane, verb = "copy", plan = plan, typed = "" }
		local spec: UiMount = {
			ui = "strip",
			slot = "overlay.modal",
			model = strip_model(session),
			event = on_event,
			closed = on_closed,
		}
		local failure: string? = nil
		local ok = xpcall(function()
			tern.ui.mount(MOUNT, spec)
		end, function(e)
			failure = tostring(e)
		end)
		if not ok then
			cx:toast("error", "Couldn't open Extrakto hints", failure)
			return
		end
		active = session
		tern.css(SHEET, hints.sheet(plan, ""))
		tern.timer(0, function(_: WindowCx?)
			if active == session then
				tern.ui.update(MOUNT, strip_model(session))
			end
		end)
	end,
})

tern.on("focus", function(ev: FocusEvent, _: WindowCx)
	local session = active
	if session ~= nil and session.pane.pane ~= ev.pane then
		close()
	end
end)
