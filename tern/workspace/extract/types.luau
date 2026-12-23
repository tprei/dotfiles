--!strict

export type Filter = { id: string, label: string, count: number }
export type Item = { text: string, kind: string, hits: { number } }
export type Body = {
	query: string,
	filter: string,
	filters: { Filter },
	scope: "pane" | "tab",
	items: { Item },
	first: number,
	total: number,
	selected: number,
	loading: boolean,
	problem: string?,
}

return {}
