--!strict
local RGB: { [string]: string } = {
	red = "251 73 52",
	orange = "254 128 25",
	yellow = "250 189 47",
	green = "184 187 38",
	aqua = "142 192 124",
	blue = "131 165 152",
	purple = "211 134 155",
}

local ring = {}
local applied = ""

function ring.sync(color: string?)
	local rgb = if color then RGB[color] else nil
	local sheet = ""
	if rgb ~= nil then
		sheet = ".tn-pane.on {\n\tbox-shadow: inset 0 0 0 1.5px rgb(" .. rgb .. " / 55%);\n}\n"
	end
	if sheet ~= applied then
		applied = sheet
		tern.css("ring", sheet)
	end
end

return ring
