--!strict

export type Mode = "normal" | "visual" | "line" | "search"
export type Body = {
	mode: Mode,
	count: string,
	query: string,
	backward: boolean,
	hint: string,
	line: number,
	lines: number,
	selected: { lines: number, chars: number }?,
	match: { at: number, total: number }?,
	comments: number,
	on_comment: boolean,
}

return {}
