--!strict
return function(host: ManagedHost): string
	if host.kind == "local" then
		return "local"
	end
	return host.address or string.lower(host.name)
end
