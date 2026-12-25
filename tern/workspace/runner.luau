--!strict
local runner = {}

local FROM_WINDOWS = 'file=$(wslpath -u "$1"); shift; set -- "$file" "$@"; '

local function shell(launch: string, name: string): { string }
	local script = tern.plugin.dir .. "/" .. name
	if tern.runtime.os ~= "windows" then
		return { tern.getenv("SHELL") or "/bin/sh", "-lc", launch, "_", script }
	end
	local path = string.gsub(string.gsub(script, "^\\\\%?\\UNC\\", "\\\\"), "^\\\\%?\\", "")
	return { "wsl.exe", "--exec", "/bin/sh", "-lc", FROM_WINDOWS .. launch, "_", path }
end

function runner.command(name: string, args: { string }): { string }
	local argv = shell('PATH="$HOME/.local/bin:$HOME/.bun/bin:$PATH"; exec python3 "$@"', name)
	for _, arg in args do
		table.insert(argv, arg)
	end
	return argv
end

function runner.remote(address: string, name: string, args: { string }): { string }
	local argv = shell('exec ssh -o BatchMode=yes -o ConnectTimeout=8 "$2" "$3" < "$1"', name)
	local words = { "python3", "-" }
	for _, arg in args do
		local quoted = string.gsub(arg, "'", "'\\''")
		table.insert(words, "'" .. quoted .. "'")
	end
	local target = string.gsub(address, ":%d+$", "")
	table.insert(argv, target)
	table.insert(argv, table.concat(words, " "))
	return argv
end

return runner
