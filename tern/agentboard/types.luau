--!strict
export type Agent = { name: string, text: string?, since: number? }

export type ChatState = "question" | "approval" | "failed" | "working" | "idle" | "stopped" | "starting"

export type Chat = {
	key: string,
	link: string,
	cwd: string?,
	session: string,
	tag: string?,
	title: string,
	state: ChatState,
	text: string?,
	since: number?,
	agents: { Agent },
}

export type PrState = "draft" | "failing" | "changes" | "running" | "ready"

export type Pr = { key: string, repo: string, number: number, title: string, url: string, state: PrState }

export type Epic = {
	key: string,
	name: string,
	folder: string,
	cwd: string?,
	chats: { Chat },
	prs: { Pr },
	lead: string?,
	tasks: { string },
}

export type RepoPrs = { key: string, repo: string, prs: { Pr } }

export type Board = { now: number, epics: { Epic }, other_prs: { RepoPrs }, prs_error: string? }

export type State = { board: Board?, error: string?, placed: boolean, starting: { [string]: number } }

local function starting(state: State, epic: Epic, now: number): boolean
	local since = state.starting[epic.name]
	return since ~= nil and now - since < 60
end

return { starting = starting }
