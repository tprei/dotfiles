--!strict

export type Provider = { name: string, icon: string? }

local providers: { [string]: Provider } = {
	["anthropic"] = { name = "Claude", icon = "provider-anthropic" },
	["openai-codex"] = { name = "Codex", icon = "provider-openai" },
	["openai"] = { name = "OpenAI", icon = "provider-openai" },
	["zai"] = { name = "Z.ai", icon = "provider-zai" },
	["google-antigravity"] = { name = "Antigravity", icon = "provider-google-antigravity" },
	["github-copilot"] = { name = "Copilot", icon = "provider-github-copilot" },
	["cursor"] = { name = "Cursor", icon = "provider-cursor" },
	["opencode-go"] = { name = "OpenCode" },
}

return providers
