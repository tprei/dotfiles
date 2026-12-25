--!strict

local letters = {}

function letters.assign(count: number, alphabet: string): { string }
	local size = #alphabet
	local leads = if count > size then math.ceil((count - size) / (size - 1)) else 0
	local singles = size - leads
	local labels: { string } = {}
	for at = 1, math.min(count, singles) do
		labels[at] = string.sub(alphabet, at, at)
	end
	for lead = singles + 1, size do
		for tail = 1, size do
			if #labels < count then
				labels[#labels + 1] = string.sub(alphabet, lead, lead) .. string.sub(alphabet, tail, tail)
			end
		end
	end
	return labels
end

return letters
