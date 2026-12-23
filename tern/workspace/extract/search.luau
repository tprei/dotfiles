--!strict

export type Term = { text: string, exact: boolean, chars: { string } }

type Scored = { index: number, score: number }

local search = {}

function search.terms(query: string): { Term }
	local terms: { Term } = {}
	for word in string.gmatch(query, "%S+") do
		local exact = string.find(word, "%u") ~= nil
		local text = if exact then word else string.lower(word)
		local chars: { string } = {}
		for char in string.gmatch(text, utf8.charpattern) do
			chars[#chars + 1] = char
		end
		terms[#terms + 1] = { text = text, exact = exact, chars = chars }
	end
	return terms
end

local function scattered(hay: string, term: Term, found: { number }?): number?
	local from = 1
	local first = 0
	for at, char in term.chars do
		local start, stop = string.find(hay, char, from, true)
		if start == nil or stop == nil then
			return nil
		end
		if at == 1 then
			first = start
		end
		if found then
			found[#found + 1] = start - 1
		end
		from = stop + 1
	end
	return from - first - #term.text
end

local function score(text: string, folded: string, terms: { Term }): number?
	local total = 0
	for _, term in terms do
		local hay = if term.exact then text else folded
		if string.find(hay, term.text, 1, true) == nil then
			local gap = scattered(hay, term)
			if gap == nil then
				return nil
			end
			total += 1 + gap
		end
	end
	return total
end

function search.rank(texts: { string }, folded: { string }, terms: { Term }): { number }
	local ranked: { number } = {}
	if #terms == 0 then
		for index = 1, #texts do
			ranked[index] = index
		end
		return ranked
	end
	local loose: { Scored } = {}
	for index, text in texts do
		local found = score(text, folded[index], terms)
		if found == 0 then
			ranked[#ranked + 1] = index
		elseif found ~= nil then
			loose[#loose + 1] = { index = index, score = found }
		end
	end
	table.sort(loose, function(a: Scored, b: Scored): boolean
		if a.score ~= b.score then
			return a.score < b.score
		end
		return a.index < b.index
	end)
	for _, entry in loose do
		ranked[#ranked + 1] = entry.index
	end
	return ranked
end

function search.hits(text: string, folded: string, terms: { Term }): { number }
	local found: { number } = {}
	for _, term in terms do
		local hay = if term.exact then text else folded
		local start = string.find(hay, term.text, 1, true)
		if start == nil then
			scattered(hay, term, found)
		else
			local offset = start - 1
			for _, char in term.chars do
				found[#found + 1] = offset
				offset += #char
			end
		end
	end
	table.sort(found)
	local hits: { number } = {}
	for _, offset in found do
		if offset ~= hits[#hits] then
			hits[#hits + 1] = offset
		end
	end
	return hits
end

return search
