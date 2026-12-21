--!strict
local runner = {}

function runner.command(name: string, args: { string }): { string }
	local script = tern.plugin.dir .. "/" .. name
	local launch = 'PATH="$HOME/.local/bin:$HOME/.bun/bin:$PATH"; exec python3 "$@"'
	local argv: { string }
	if tern.runtime.os == "windows" then
		local path = string.gsub(string.gsub(script, "\\", "/"), "^//%?/UNC/", "//")
		local distro, file = string.match(path, "^//wsl[^/]*/([^/]+)(/.*)$")
		if distro and file then
			argv = { "wsl.exe", "-d", distro, "--exec", "/bin/sh", "-lc", launch, "_", file }
		else
			argv = { "python3", script }
		end
	else
		argv = { tern.getenv("SHELL") or "/bin/sh", "-lc", launch, "_", script }
	end
	for _, arg in args do
		table.insert(argv, arg)
	end
	return argv
end

return runner
