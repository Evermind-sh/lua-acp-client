-- The shapes of the ACP registry's entries (https://github.com/agentclientprotocol/registry, FORMAT.md and
-- agent.schema.json), shared by `acp.registry` and the snapshot in `acp.registry_data`.

-- An npm (`npx`) or PyPI (`uvx`) package the agent is published as. `acp.registry` never runs it: it names it in its
-- install hints, and its arguments are the installed program's.
local record Package
	-- The package, usually with its version: "@agentclientprotocol/codex-acp@2.18.0", "fast-agent-acp==0.10.66".
	package: string
	-- Arguments after the package.
	args: {string}
	-- Variables to set for the agent.
	env: {string: string}
end

-- A download for one platform.
local record Target
	-- The archive's URL: .zip, .tar.gz, .tgz, .tar.bz2, .tbz2, or the program itself.
	archive: string
	-- The archive's SHA-256, in hex (either case), when given.
	sha256: string
	-- The program, relative to the extracted archive's root: "./goose".
	cmd: string
	-- Arguments for the program.
	args: {string}
	-- Variables to set for the agent.
	env: {string: string}
end

-- The ways an agent is published. At least one is set.
local record Distribution
	-- Downloads, by platform: "darwin-aarch64", "linux-x86_64", "linux-x86_64-musl"...
	binary: {string: Target}
	npx: Package
	uvx: Package
end

-- An agent's optional unstable channel: only its version and distribution differ from the stable entry.
local record Preview
	version: string
	distribution: Distribution
end

-- One agent in the registry.
local record Agent
	-- The agent's id: "claude-acp", "gemini". Lowercase letters, digits and hyphens.
	id: string
	name: string
	-- The stable channel's version, X.Y.Z.
	version: string
	description: string
	repository: string
	website: string
	authors: {string}
	-- An SPDX identifier, or "proprietary".
	license: string
	license_url: string
	-- The agent's icon (an SVG URL).
	icon: string
	distribution: Distribution
	preview: Preview
end

-- A registry: the published registry.json's shape.
local record Registry
	-- The registry format's version.
	version: string
	agents: {Agent}
end

local record registry_types
	type Agent = Agent
	type Distribution = Distribution
	type Package = Package
	type Preview = Preview
	type Registry = Registry
	type Target = Target
end

return registry_types
