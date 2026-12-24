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
	selected: { lines: number, chars: number? }?,
	match: { at: number, total: number }?,
	comments: number,
	on_comment: boolean,
}

export type Kind = "text" | "ask" | "head" | "code" | "out" | "step" | "thought" | "cut" | "fold" | "note" | "bad" | "art"
export type Painted = { kind: Kind, pieces: { string } }
export type Mark = { row: number, from: number, to: number, class: string }
export type Note = { row: number, text: string, above: boolean }
export type View = { top: number, jump: number, marks: { Mark }, note: Note? }
export type Sheet = {
	fresh: boolean?,
	first: number?,
	rows: { Painted }?,
	view: View?,
}

return {}
