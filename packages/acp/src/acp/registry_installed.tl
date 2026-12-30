-- The program each registry agent installs, by registry id, kept by hand next to the generated snapshot
-- (`acp.registry_data`): the registry says how to install an agent, not what it is called once installed. When the
-- program is on PATH, `acp.registry.resolve` starts it with the arguments and environment the registry gives; otherwise
-- it fails with a message saying how to install it, and an agent missing here can only be started as a custom one.
--
-- Add an agent when its installed program takes the same arguments as its registry entry. The specs check that every
-- id here is in the snapshot.
local installed: {string: string} = {
	["amp-acp"] = "amp-acp",
	auggie = "auggie",
	["claude-acp"] = "claude-agent-acp",
	cline = "cline",
	["codex-acp"] = "codex-acp",
	cursor = "cursor-agent",
	devin = "devin",
	["factory-droid"] = "droid",
	gemini = "gemini",
	["github-copilot-cli"] = "copilot",
	goose = "goose",
	["grok-build"] = "grok",
	junie = "junie",
	kilo = "kilo",
	["kimi-code"] = "kimi",
	kiro = "kiro-cli",
	["mistral-vibe"] = "vibe-acp",
	opencode = "opencode",
	["opencode-v2"] = "opencode",
	["pi-acp"] = "pi-acp",
	["qwen-code"] = "qwen",
}

return installed
