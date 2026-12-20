--!strict
local hints = require("./hints")
local list = require("./list")

type Trap = "modal" | "none"
type Session = {
	pane: PaneInfo,
	verb: list.Verb,
	plan: hints.Plan,
	typed: string,
	sheet: string,
	rows: number,
	stamp: string,
	stale: boolean,
	settle: TimerHandle?,
	grab: number,
	trap: Trap,
}
type Scroll = { action: string, times: number, half: boolean? }
type StripModel = { verb: string, other: string, typed: string, grab: number, trap: Trap }
type StripEvent = { key: string, ev: string, value: string, [string]: any }

local MOUNT = "xk-strip"
local SHEET = "hints"
local TOAST_CHARS = 72
local SETTLE_MS = 60
local REFRESH_MS = 500
local FALLBACK_ROWS = 24
local SCROLL: { [string]: Scroll } = {
	up = { action = "scroll_line_up", times = 3 },
	down = { action = "scroll_line_down", times = 3 },
	half_up = { action = "scroll_line_up", times = 1, half = true },
	half_down = { action = "scroll_line_down", times = 1, half = true },
	page_up = { action = "scroll_page_up", times = 1 },
	page_down = { action = "scroll_page_down", times = 1 },
	top = { action = "scroll_top", times = 1 },
	bottom = { action = "scroll_bottom", times = 1 },
}

local active: Session? = nil
local grabs = 0

local function strip_model(session: Session): StripModel
	local other = if session.verb == "copy" then "paste" else "copy"
	local verb = if session.verb == "copy" then "Copy" else "Paste"
	return { verb = verb, other = other, typed = session.typed, grab = session.grab, trap = session.trap }
end

local function present(session: Session, trap: Trap)
	grabs += 1
	session.grab = grabs
	session.trap = trap
	tern.ui.update(MOUNT, strip_model(session))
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

local function paint(session: Session, sheet: string)
	if sheet ~= session.sheet then
		session.sheet = sheet
		tern.css(SHEET, sheet)
	end
end

local function redraw(session: Session)
	paint(session, hints.sheet(session.plan, session.typed))
	tern.ui.update(MOUNT, strip_model(session))
end

local function refresh(cx: WindowCx, session: Session)
	session.plan = hints.plan(cx, session.pane, session.plan)
	session.stamp = hints.stamp(cx, session.pane)
	session.stale = false
	if session.plan.rows > 0 then
		session.rows = session.plan.rows
	end
	if not hints.live(session.plan, session.typed) then
		session.typed = ""
	end
	paint(session, hints.sheet(session.plan, session.typed))
end

local function reread(session: Session)
	present(session, "none")
	session.settle = tern.timer(SETTLE_MS, function(cx: WindowCx?)
		if active ~= session then
			return
		end
		session.settle = nil
		if cx ~= nil then
			local failure: string? = nil
			local ok = xpcall(function()
				refresh(cx, session)
			end, function(e)
				failure = tostring(e)
			end)
			if not ok then
				cx:toast("error", "Extrakto couldn't read the pane", failure)
			end
		end
		present(session, "modal")
	end)
end

local function watch(session: Session)
	tern.timer(REFRESH_MS, function(cx: WindowCx?)
		if active ~= session then
			return
		end
		if cx ~= nil and session.settle == nil then
			if session.trap ~= "modal" then
				present(session, "modal")
			end
			local stamp = hints.stamp(cx, session.pane)
			if stamp ~= session.stamp then
				session.stamp = stamp
				session.stale = true
				if session.plan.mode == "grid" then
					session.typed = ""
					paint(session, "")
					tern.ui.update(MOUNT, strip_model(session))
				end
			elseif session.stale and session.typed == "" then
				reread(session)
			end
		end
		watch(session)
	end)
end

local function scroll(cx: WindowCx, session: Session, move: Scroll)
	local pending = session.settle
	if pending ~= nil then
		pending:cancel()
		session.settle = nil
	end
	if session.trap ~= "modal" then
		present(session, "modal")
	end
	local rows = if session.rows > 0 then session.rows else FALLBACK_ROWS
	local times = if move.half then math.max(1, rows // 2) else move.times
	for _ = 1, times do
		cx:action(move.action)
	end
	session.plan = hints.none()
	session.typed = ""
	session.stale = true
	redraw(session)
	session.settle = tern.timer(SETTLE_MS, function(after: WindowCx?)
		if active ~= session then
			return
		end
		session.settle = nil
		if after ~= nil and hints.stamp(after, session.pane) == session.stamp then
			reread(session)
		end
	end)
end

local function on_event(ev: StripEvent, cx: WindowCx)
	local session = active
	if session == nil then
		return
	end
	if ev.ev == "blur" then
		present(session, session.trap)
	elseif ev.ev == "letter" then
		if session.stale and session.plan.mode == "grid" then
			return
		end
		local typed = session.typed .. ev.value
		local text = hints.text(session.plan, typed)
		if text ~= nil then
			close()
			cx.layout:focus(session.pane.pane)
			deliver(cx, session.verb, text)
			return
		end
		session.typed = if hints.live(session.plan, typed) then typed else ""
		redraw(session)
	elseif ev.ev == "key" and ev.value == "verb" then
		session.verb = if session.verb == "copy" then "paste" else "copy"
		tern.ui.update(MOUNT, strip_model(session))
	elseif ev.ev == "key" and ev.value == "list" then
		close()
		cx.layout:focus(session.pane.pane)
		list.open(cx, session.pane, session.verb, deliver)
	elseif ev.ev == "key" and ev.value == "close" then
		close()
		cx.layout:focus(session.pane.pane)
	elseif ev.ev == "key" then
		local move = SCROLL[ev.value]
		if move ~= nil then
			scroll(cx, session, move)
		end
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
		if list.busy() then
			return
		end
		local open = active
		if open ~= nil then
			close()
			cx.layout:focus(open.pane.pane)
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
		local session: Session = {
			pane = pane,
			verb = "copy",
			plan = plan,
			typed = "",
			sheet = hints.sheet(plan, ""),
			rows = plan.rows,
			stamp = hints.stamp(cx, pane),
			stale = false,
			settle = nil,
			grab = 0,
			trap = "modal",
		}
		local spec: UiMount = {
			ui = "strip",
			slot = "statusbar.popover",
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
		tern.css(SHEET, session.sheet)
		watch(session)
		tern.timer(0, function(_: WindowCx?)
			if active == session then
				present(session, "modal")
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
