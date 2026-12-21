--!strict
local runner = {}

local function shell(launch: string, name: string): { string }?
	local script = tern.plugin.dir .. "/" .. name
	if tern.runtime.os ~= "windows" then
		return { tern.getenv("SHELL") or "/bin/sh", "-lc", launch, "_", script }
	end
	local path = string.gsub(string.gsub(script, "\\", "/"), "^//%?/UNC/", "//")
	local distro, file = string.match(path, "^//wsl[^/]*/([^/]+)(/.*)$")
	if distro and file then
		return { "wsl.exe", "-d", distro, "--exec", "/bin/sh", "-lc", launch, "_", file }
	end
	return nil
end

function runner.command(name: string, args: { string }): { string }
	local argv = shell('PATH="$HOME/.local/bin:$HOME/.bun/bin:$PATH"; exec python3 "$@"', name)
		or { "python3", tern.plugin.dir .. "/" .. name }
	for _, arg in args do
		table.insert(argv, arg)
	end
	return argv
end

function runner.remote(address: string, name: string, args: { string }): { string }?
	local argv = shell('exec ssh -o BatchMode=yes -o ConnectTimeout=8 "$2" "$3" < "$1"', name)
	if argv == nil then
		return nil
	end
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
