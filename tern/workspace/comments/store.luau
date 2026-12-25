--!strict

export type Range = { node: string, from: number, to: number, of: "source" | "drawn" }

export type QuoteInput = {
	origin: number,
	text: string,
	ranges: { Range },
	ref: string?,
	title: string?,
}

export type Comment = {
	id: string,
	quote: string,
	note: string,
	origin: number,
	title: string,
	nodes: { string },
	probe: string,
	ranges: { Range },
	ref: string?,
	around: string?,
}

local COMMENTS_KEY = "comments"
local LINKS_KEY = "comment_links"
local MAX_RANGES = 16

local store = {}

store.REVIEW_REF = "^review:(%d+):(.+):(%-?%d+)$"

local serial = 0

function store.clip(text: string, chars: number): (string, boolean)
	local cut = utf8.offset(text, chars + 1)
	if cut == nil or cut > #text then
		return text, false
	end
	return string.sub(text, 1, cut - 1), true
end

function store.trim(text: string): string
	return (string.gsub(text, "^%s*(.-)%s*$", "%1"))
end

function store.lines(text: string): { string }
	return string.split(text, "\n")
end

function store.count_text(count: number): string
	if count == 1 then
		return "1 comment"
	end
	return tostring(count) .. " comments"
end

function store.ranges(value: any): { Range }
	local ranges: { Range } = {}
	if type(value) ~= "table" then
		return ranges
	end
	for _, entry in value do
		if
			type(entry) == "table"
			and type(entry.node) == "string"
			and type(entry.from) == "number"
			and type(entry.to) == "number"
			and entry.to > entry.from
			and #ranges < MAX_RANGES
		then
			ranges[#ranges + 1] = {
				node = entry.node,
				from = entry.from,
				to = entry.to,
				of = if entry.of == "drawn" then "drawn" else "source",
			}
		end
	end
	return ranges
end

local function decode(value: any): { Comment }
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
			local nodes: { string } = {}
			if type(entry.nodes) == "table" then
				for _, id in entry.nodes do
					if type(id) == "string" then
						nodes[#nodes + 1] = id
					end
				end
			end
			decoded[#decoded + 1] = {
				id = entry.id,
				quote = entry.quote,
				note = entry.note,
				origin = entry.origin,
				title = entry.title,
				nodes = nodes,
				probe = if type(entry.probe) == "string" then entry.probe else "",
				ranges = store.ranges(entry.ranges),
				ref = if type(entry.ref) == "string" then entry.ref else nil,
				around = if type(entry.around) == "string" then entry.around else nil,
			}
		end
	end
	return decoded
end

function store.load(): { Comment }
	return decode(tern.kv.get(COMMENTS_KEY))
end

function store.save(comments: { Comment })
	tern.kv.set(COMMENTS_KEY, comments)
end

function store.new_id(): string
	serial += 1
	return string.format("%.3f-%d", tern.now(), serial)
end

local function load_links(): { [string]: number }
	local links: { [string]: number } = {}
	local stored = tern.kv.get(LINKS_KEY)
	if type(stored) == "table" then
		for key, origin in stored do
			if type(key) == "string" and type(origin) == "number" then
				links[key] = origin
			end
		end
	end
	return links
end

function store.link(cx: WindowCx, pane: number, origin: number)
	local links = load_links()
	for key in links do
		local id = tonumber(key)
		if id == nil or cx.session:pane(id) == nil then
			links[key] = nil
		end
	end
	links[tostring(pane)] = origin
	tern.kv.set(LINKS_KEY, links)
end

function store.target_of(cx: WindowCx, pane: number): number
	local origin = load_links()[tostring(pane)]
	if origin ~= nil and cx.session:pane(origin) ~= nil then
		return origin
	end
	return pane
end

function store.for_target(cx: WindowCx, comments: { Comment }, target: number): { Comment }
	local own: { Comment } = {}
	for _, comment in comments do
		if comment.origin == target or cx.session:pane(comment.origin) == nil then
			own[#own + 1] = comment
		end
	end
	return own
end

return store
