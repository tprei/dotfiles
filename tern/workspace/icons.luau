--!strict

local function svg(body: string): string
	return '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round">'
		.. body
		.. "</svg>"
end

local icons: { [string]: string } = {
	search = svg('<circle cx="11" cy="11" r="8"/><path d="m21 21-4.3-4.3"/>'),
	more = svg('<circle cx="12" cy="12" r="1"/><circle cx="19" cy="12" r="1"/><circle cx="5" cy="12" r="1"/>'),
	open = svg('<path d="m6 9 6 6 6-6"/>'),
	shut = svg('<path d="m9 18 6-6-6-6"/>'),
	pin = svg(
		'<path d="M12 17v5"/><path d="M9 10.76a2 2 0 0 1-1.11 1.79l-1.78.9A2 2 0 0 0 5 15.24V16a1 1 0 0 0 1 1h12a1 1 0 0 0 1-1v-.76a2 2 0 0 0-1.11-1.79l-1.78-.9A2 2 0 0 1 15 10.76V7a1 1 0 0 1 1-1 2 2 0 0 0 0-4H8a2 2 0 0 0 0 4 1 1 0 0 1 1 1z"/>'
	),
	lock = svg('<rect width="18" height="11" x="3" y="11" rx="2" ry="2"/><path d="M7 11V7a5 5 0 0 1 10 0v4"/>'),
	fork = svg(
		'<circle cx="12" cy="18" r="3"/><circle cx="6" cy="6" r="3"/><circle cx="18" cy="6" r="3"/><path d="M18 9v2c0 .6-.4 1-1 1H7c-.6 0-1-.4-1-1V9"/><path d="M12 12v3"/>'
	),
	subs = svg(
		'<path d="M21 12h-8"/><path d="M21 6H8"/><path d="M21 18h-8"/><path d="M3 6v4c0 1.1.9 2 2 2h3"/><path d="M3 10v6c0 1.1.9 2 2 2h3"/>'
	),
	note = svg('<path d="M21 15a2 2 0 0 1-2 2H7l-4 4V5a2 2 0 0 1 2-2h14a2 2 0 0 1 2 2z"/>'),
	back = svg('<path d="M9 14 4 9l5-5"/><path d="M4 9h10.5a5.5 5.5 0 0 1 5.5 5.5a5.5 5.5 0 0 1-5.5 5.5H11"/>'),
	plus = svg('<path d="M5 12h14"/><path d="M12 5v14"/>'),
	term = svg('<path d="m4 17 6-6-6-6"/><path d="M12 19h8"/>'),
	history = svg('<path d="M3 12a9 9 0 1 0 9-9 9.75 9.75 0 0 0-6.74 2.74L3 8"/><path d="M3 3v5h5"/><path d="M12 7v5l4 2"/>'),
	branch = svg('<path d="M6 3v12"/><circle cx="18" cy="6" r="3"/><circle cx="6" cy="18" r="3"/><path d="M18 9a9 9 0 0 1-9 9"/>'),
	ci_fail = svg('<circle cx="12" cy="12" r="9"/><path d="m9 9 6 6m0-6-6 6"/>'),
	ci_running = svg('<circle cx="12" cy="12" r="9"/><path d="M12 7v5l3 2"/>'),
	ci_pass = svg('<path d="m5 12 4 4L19 6"/>'),
	ci_none = svg('<circle cx="12" cy="12" r="9"/><path d="M9 12h6"/>'),
	unpushed = svg('<path d="M12 16V4m-5 5 5-5 5 5M5 19h14"/>'),
	clear = svg('<path d="M18 6 6 18"/><path d="m6 6 12 12"/>'),
	close = svg('<path d="M18 6 6 18M6 6l12 12"/>'),
	external = svg('<path d="M13 5h6v6m0-6-8 8m5 0v5a1 1 0 0 1-1 1H6a1 1 0 0 1-1-1V9a1 1 0 0 1 1-1h5"/>'),
	expand = svg('<path d="m9 6 6 6-6 6"/>'),
	folder = svg(
		'<path fill="currentColor" fill-opacity="0.3" d="M20 20a2 2 0 0 0 2-2V8a2 2 0 0 0-2-2h-7.9a2 2 0 0 1-1.69-.9L9.6 3.9A2 2 0 0 0 7.93 3H4a2 2 0 0 0-2 2v13a2 2 0 0 0 2 2Z"/>'
	),
	folderOpen = svg(
		'<path d="m6 14 1.5-2.9A2 2 0 0 1 9.24 10H20a2 2 0 0 1 1.94 2.5l-1.54 6a2 2 0 0 1-1.95 1.5H4a2 2 0 0 1-2-2V5a2 2 0 0 1 2-2h3.9a2 2 0 0 1 1.69.9l.81 1.2a2 2 0 0 0 1.67.9H18a2 2 0 0 1 2 2v2"/>'
	),
}

return icons
