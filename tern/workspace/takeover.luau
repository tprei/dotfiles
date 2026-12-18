--!strict

return [[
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
	min-width: 0;
	min-height: 0;
	overflow: hidden;
}
]]
