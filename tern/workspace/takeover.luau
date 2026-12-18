--!strict

return [[
#sidebar {
	width: 268px;
	min-width: 268px;
	max-width: 268px;
}

#sidebar > nav.tn-vt,
#sidebar .tn-vt-find,
#sidebar .tn-vt-ghosts {
	display: none;
}

#sidebar .plugin-mount[data-plugin='workspace'] {
	flex: 1 1 auto;
	align-self: stretch;
	width: 100%;
	height: 100%;
	min-height: 0;
}
]]
