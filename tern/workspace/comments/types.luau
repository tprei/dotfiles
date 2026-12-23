--!strict

export type Row = {
	id: string,
	index: number,
	quote: string,
	note: string,
	place: string?,
	code: boolean,
	lost: boolean,
}
export type ListBody = {
	target: string,
	delivers: boolean,
	rows: { Row },
	selected: string?,
	confirm_clear: boolean,
	add: string?,
}
export type ComposeBody = {
	id: string,
	quote: string,
	place: string?,
	note: string,
	editing: boolean,
	delivers: boolean,
	can_ask: boolean,
	asking: boolean,
}

return {}
