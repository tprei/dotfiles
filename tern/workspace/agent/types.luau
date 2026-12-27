--!strict

export type View = "now" | "all" | "limits"
export type State = "working" | "waiting" | "idle" | "exited"
export type Cost = { total: number, main: number, subagents: number }
export type Tokens = { input: number, output: number, cache_read: number, cache_write: number }
export type Turn = { cost: number, context: number }
export type ModelSpend = { name: string, cost: number, tokens: number }
export type Sub = { name: string, model: string?, state: State?, cost: number?, tokens: number?, doing: string? }
export type Task = { text: string, status: "pending" | "in_progress" | "completed" | "abandoned" }
export type Phase = { name: string, tasks: { Task } }
export type Pr = { number: number, state: string, ci: string? }
export type Gist = { asked: string, now: string? }
export type Detail = {
	context_tokens: number,
	cost: Cost,
	tokens: Tokens,
	requests: number,
	compactions: number,
	effort: string?,
	started_ms: number,
	updated_ms: number,
	turns: { Turn },
	models: { ModelSpend },
	subs: { Sub },
	todos: { Phase },
}
export type Chat = {
	pane: number,
	title: string,
	cwd: string,
	host: string?,
	model: string?,
	state: State,
	since_ms: number?,
	branch: string?,
	changes: string?,
	pr: Pr?,
	comments: number,
	context: number?,
	cost: number?,
	detail: Detail?,
	loading: boolean,
	problem: string?,
	gist: Gist?,
	gist_loading: boolean,
}
export type Shell = {
	pane: number,
	title: string,
	cwd: string,
	host: string?,
	program: string?,
	running: { line: string, ms: number }?,
	last: { line: string, status: number, took_ms: number }?,
	branch: string?,
	pr: Pr?,
	comments: number,
}
export type Row = {
	pane: number,
	title: string,
	folder: string,
	host: string?,
	state: State,
	context: number?,
	cost: number?,
	since_ms: number?,
}
export type Window = {
	provider: string,
	label: string,
	short: string,
	used: number?,
	state: string,
	projected: number?,
	reset_ms: number?,
	out_ms: number?,
}
export type Day = { usd: number, tokens: number, usd_by_hour: { number }, starts: { string } }
export type Month = { usd: number, tokens: number, usd_by_day: { number }, dates: { string } }
export type Limits = {
	windows: { Window },
	day: Day?,
	month: Month?,
	unread: boolean,
	quota_ms: number?,
	read_ms: number?,
	loading: boolean,
	problem: string?,
}
export type Body = {
	view: View,
	now_ms: number,
	chat: Chat?,
	shell: Shell?,
	rows: { Row },
	selected: number?,
	limits: Limits,
}

local STALE_MS = 30 * 60 * 1000

local function quotas_old(limits: Limits, now_ms: number): boolean
	local quota_ms = limits.quota_ms
	return limits.unread or (quota_ms ~= nil and now_ms - quota_ms > STALE_MS)
end

return { STALE_MS = STALE_MS, quotas_old = quotas_old }
