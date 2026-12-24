--!strict

export type Group = { id: string, name: string, column: number }
export type Place = { group: string, label: string, order: number, main: boolean }

type Entry = { action: string, label: string }
type Section = { id: string, name: string, column: number, main: number, entries: { Entry } }

local tasks = {}

tasks.REST = "rest"

local SECTIONS: { Section } = {
	{
		id = "agents",
		name = "Agents",
		column = 1,
		main = 6,
		entries = {
			{ action = "plugin.workspace.next_attention", label = "Next one waiting" },
			{ action = "plugin.workspace.agent_panel", label = "Agent details" },
			{ action = "plugin.workspace.usage", label = "Limits and API cost" },
			{ action = "plugin.workspace.review_changes", label = "Review changes" },
			{ action = "plugin.workspace.pr_checks", label = "Pull request checks" },
			{ action = "plugin.workspace.questions", label = "Answer questions" },
			{ action = "plugin.workspace.back", label = "Go back" },
			{ action = "plugin.workspace.catch_up", label = "While you were away" },
			{ action = "plugin.workspace.search_agents", label = "Search all chats" },
			{ action = "plugin.workspace.find_agent", label = "Find chat by topic" },
			{ action = "plugin.workspace.advisor", label = "Ask the advisor" },
			{ action = "plugin.workspace.fork", label = "Fork this chat" },
			{ action = "plugin.workspace.review_grid", label = "Tile waiting agents" },
			{ action = "plugin.workspace.toggle_pin", label = "Pin this agent" },
		},
	},
	{
		id = "comment",
		name = "Copy and comment",
		column = 2,
		main = 6,
		entries = {
			{ action = "plugin.workspace.copy_mode", label = "Copy mode" },
			{ action = "plugin.workspace.annotate", label = "Comment" },
			{ action = "plugin.workspace.comments", label = "List comments" },
			{ action = "plugin.workspace.send_comments", label = "Send comments" },
			{ action = "plugin.workspace.paste_comments", label = "Paste comments" },
			{ action = "plugin.workspace.extract", label = "Extrakto" },
			{ action = "find", label = "Find in scrollback" },
			{ action = "open_scrollback", label = "Scrollback in editor" },
			{ action = "plugin.workspace.copy_block", label = "Copy a chat block" },
		},
	},
	{
		id = "move",
		name = "Move around",
		column = 3,
		main = 5,
		entries = {
			{ action = "plugin.workspace.overview", label = "Jump to anything" },
			{ action = "plugin.workspace.next_terminal", label = "Next terminal" },
			{ action = "plugin.workspace.previous_terminal", label = "Previous terminal" },
			{ action = "plugin.workspace.next_folder", label = "Next folder" },
			{ action = "plugin.workspace.previous_folder", label = "Previous folder" },
			{ action = "plugin.workspace.folder", label = "Folder by number" },
			{ action = "goto_tab", label = "Tab by number" },
			{ action = "next_tab", label = "Next tab" },
			{ action = "toggle_sidebar", label = "Sidebar" },
			{ action = "files", label = "Files" },
			{ action = "plugin.workspace.shortcuts", label = "All shortcuts" },
		},
	},
	{
		id = "terminals",
		name = "Terminals",
		column = 4,
		main = 6,
		entries = {
			{ action = "new_tab", label = "New terminal" },
			{ action = "plugin.workspace.scratch", label = "Scratch terminal" },
			{ action = "split_right", label = "Split right" },
			{ action = "split_down", label = "Split down" },
			{ action = "zoom", label = "Zoom" },
			{ action = "plugin.workspace.break_pane", label = "Move to its own tab" },
			{ action = "close_pane", label = "Close" },
			{ action = "plugin.workspace.new_terminal", label = "New on another host" },
			{ action = "rename_tab", label = "Rename" },
			{ action = "resize_split:left", label = "Narrower" },
			{ action = "resize_split:right", label = "Wider" },
			{ action = "move_pane:left", label = "Move left" },
			{ action = "move_pane:right", label = "Move right" },
		},
	},
	{
		id = "folders",
		name = "Folders",
		column = 2,
		main = 2,
		entries = {
			{ action = "plugin.workspace.new_folder", label = "New folder" },
			{ action = "plugin.workspace.move_terminal", label = "Move to a folder" },
			{ action = "plugin.workspace.rename_folder", label = "Rename folder" },
			{ action = "plugin.workspace.fold_folder", label = "Fold folder" },
			{ action = "plugin.workspace.fold_thread", label = "Fold subagents" },
			{ action = "plugin.workspace.toggle_compact", label = "Compact sidebar" },
		},
	},
	{
		id = tasks.REST,
		name = "Everything else",
		column = 3,
		main = 0,
		entries = {
			{ action = "palette", label = "Command palette" },
			{ action = "new_task_manager_block", label = "Task manager" },
			{ action = "switch_session", label = "Switch session" },
			{ action = "surface_diffs", label = "Inline or split diffs" },
			{ action = "pip", label = "Picture in picture" },
			{ action = "close_session", label = "Close session" },
		},
	},
}

tasks.GROUPS = {} :: { Group }

local places: { [string]: Place } = {}

for _, section in SECTIONS do
	table.insert(tasks.GROUPS, { id = section.id, name = section.name, column = section.column })
	for order, entry in section.entries do
		places[entry.action] = {
			group = section.id,
			label = entry.label,
			order = order,
			main = order <= section.main,
		}
	end
end

function tasks.family(action: string): string?
	return (string.match(action, "^(.-)[_:]%d$"))
end

function tasks.place(action: string): Place?
	return places[tasks.family(action) or action]
end

return tasks
