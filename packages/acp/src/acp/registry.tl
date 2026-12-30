-- Works out how to start an agent: by its id in the ACP registry (https://github.com/agentclientprotocol/registry),
-- by a custom entry a host or its config file gives, or from a plain command. The rock ships a snapshot of the
-- registry (`acp.registry_data`); `registry.refresh` loads the latest one.
--
-- A registry agent starts from the first of these that works:
--
--   1. a custom entry for its id (`agents`, or the config file), which replaces it;
--   2. its program, when installed on PATH (`acp.registry_installed`), with the registry's arguments.
--
-- Otherwise `resolve` fails with a message saying how to install the agent (`registry.install_hints`). It never
-- downloads or installs an agent itself, not even through npx or uvx: what runs on the user's machine is theirs to
-- choose. Only the registry's own metadata is downloaded, by `registry.load` and `registry.refresh`.
local ffi = require("ffi")
local json = require("acp.json")
local process = require("acp.process")
local snapshot = require("acp.registry_data")
local installed = require("acp.registry_installed")
local types = require("acp.registry_types")

local type Agent = types.Agent
local type Distribution = types.Distribution
local type Registry = types.Registry
local type Target = types.Target

-- An agent the host describes itself, like an editor's custom agent setting. Either a command (a list, or a string
-- split on spaces, quotes grouping words) or a registry-style `distribution`; a list of words is a command too.
local record Custom is {string}
	-- Its id, for messages and `Launch.id`.
	id: string
	name: string
	-- The program and its arguments: { "cmd", "acp" } or "cmd acp".
	command: string | {string}
	-- More arguments, after the command's (the shape editors such as Zed use: `command` names the program).
	args: {string}
	-- Variables to set for the agent.
	env: {string: string}
	-- The directory to start it in.
	cwd: string
	-- Instead of a command: a registry entry's version and distribution, resolved as a registry agent is.
	version: string
	distribution: Distribution
	preview: types.Preview
end

-- How `resolve` works.
local record ResolveOptions
	-- The registry to look ids up in. Default: the snapshot the rock ships (`registry.snapshot`).
	registry: Registry
	-- Custom agents by id. One with a registry id replaces that agent; any other adds one.
	agents: {string: Custom}
	-- A JSON config file of custom agents (`registry.load_config`); `agents` wins over it.
	config: string
	-- Use an agent's preview channel when it is newer than the stable one: its arguments, and the version the install
	-- hints name.
	preview: boolean
	-- The platform's registry name, for the arguments and the binary the install hints name. Default: this machine's
	-- (`registry.platform()`).
	platform: string
	-- Where `registry.load` keeps downloaded registries. Default: $XDG_CACHE_HOME/lua-acp-client, else
	-- ~/.cache/lua-acp-client.
	cache_dir: string
end

-- How to start an agent: what `resolve` returns, and what `acp.spawn` runs.
local record Launch
	-- The registry or custom id; nil for a plain command.
	id: string
	name: string
	-- "installed" for a registry agent's installed program; "custom" for a custom command; "command" for a plain one.
	kind: string
	-- The program and its arguments.
	command: {string}
	-- Variables to set for the agent.
	env: {string: string}
	-- The directory to start it in, when the entry names one.
	cwd: string
end

-- One way to install an agent, from its registry entry: what `registry.install_hints` returns.
local record InstallHint
	-- "npm" (its npm package), "uv" (its PyPI package) or "binary" (its download for the platform).
	kind: string
	-- For npm and uv, the command that installs it: "npm install -g <package>", "uv tool install <package>".
	command: string
	-- For a binary, the archive's URL, its SHA-256 when the registry gives one, and the program inside it ("./goose").
	url: string
	sha256: string
	cmd: string
	-- What installing it needs: "Node.js" for npm, "uv" for uv; nil for a binary.
	needs: string
	-- The program `resolve` looks for on PATH once it is installed (`registry.installed`), or nil when unknown.
	program: string
end

local record registry
	type Agent = Agent
	type Custom = Custom
	type Distribution = Distribution
	type InstallHint = InstallHint
	type Launch = Launch
	type Registry = Registry
	type ResolveOptions = ResolveOptions
	type Target = Target

	-- The published registry's URL.
	URL: string
	-- The registry as of the rock's release.
	snapshot: Registry
	-- Each agent's installed program, by id (`acp.registry_installed`). A host may add to it.
	installed: {string: string}
end

registry.URL = "https://cdn.agentclientprotocol.com/registry/v1/latest/registry.json"
registry.snapshot = snapshot
registry.installed = installed

local SYSTEMS: {string: string} = { OSX = "darwin", Linux = "linux", Windows = "windows" }
local ARCHES: {string: string} = { arm64 = "aarch64", x64 = "x86_64" }

-- glibc has this and musl doesn't: how `is_musl` tells them apart without running anything.
ffi.cdef("const char *gnu_get_libc_version(void);")

local function trim(text: string): string
	return (text:gsub("^%s+", ""):gsub("%s+$", ""))
end

local function append(list: {string}, more: {string}): {string}
	for _, word in ipairs(more or {}) do
		list[#list + 1] = word
	end
	return list
end

local function copy_env(env: {string: string}): {string: string}
	local out: {string: string} = {}
	for name, value in pairs(env or {}) do
		out[name] = value
	end
	return out
end

-- Every agent in `reg` (default: the snapshot), in id order.
function registry.list(reg?: Registry): {Agent}
	return (reg or snapshot).agents
end

-- The agent with id `id` in `reg` (default: the snapshot), or nil.
function registry.get(id: string, reg?: Registry): Agent
	for _, agent in ipairs((reg or snapshot).agents) do
		if agent.id == id then
			return agent
		end
	end
	return nil
end

-- Whether this Linux uses musl libc (Alpine) rather than glibc.
function registry.is_musl(): boolean
	return not pcall(function(): any
		return ffi.C.gnu_get_libc_version
	end)
end

-- This machine's platform as the registry names it: "darwin-aarch64", "linux-x86_64", "linux-x86_64-musl"... The
-- arguments are `ffi.os`, `ffi.arch` and whether libc is musl, for asking about another machine.
function registry.platform(system?: string, arch?: string, musl?: boolean): string
	system = system or ffi.os
	arch = arch or ffi.arch
	local name = (SYSTEMS[system] or system:lower()) .. "-" .. (ARCHES[arch] or arch)
	if system == "Linux" then
		if musl == nil then
			musl = registry.is_musl()
		end
		if musl then
			name = name .. "-musl"
		end
	end
	return name
end

local function version_parts(version: string): {integer}, {string}
	local major, minor, patch, rest = version:match("^(%d+)%.(%d+)%.(%d+)(.*)$")
	local pre: {string} = {}
	for part in (rest or ""):gsub("^%-", ""):gmatch("[^%.]+") do
		pre[#pre + 1] = part
	end
	return { math.floor(tonumber(major) or 0), math.floor(tonumber(minor) or 0), math.floor(tonumber(patch) or 0) }, pre
end

-- -1, 0 or 1 as semantic version `a` is lower than, equal to or higher than `b`: "1.9.0-preview.2" < "1.9.0".
function registry.compare_versions(a: string, b: string): integer
	local a_core, a_pre = version_parts(a)
	local b_core, b_pre = version_parts(b)
	for i = 1, 3 do
		if a_core[i] ~= b_core[i] then
			return a_core[i] < b_core[i] and -1 or 1
		end
	end
	-- a release ranks above its prereleases
	if #a_pre == 0 or #b_pre == 0 then
		return #a_pre == #b_pre and 0 or (#a_pre == 0 and 1 or -1)
	end
	for i = 1, math.max(#a_pre, #b_pre) do
		local x, y = a_pre[i], b_pre[i]
		if x == nil or y == nil then
			return x == nil and -1 or 1
		end
		local nx, ny = tonumber(x), tonumber(y)
		if x ~= y then
			if nx and ny then
				return nx < ny and -1 or 1
			end
			-- numeric identifiers rank below alphanumeric ones
			if nx or ny then
				return nx and -1 or 1
			end
			return x < y and -1 or 1
		end
	end
	return 0
end

-- The version and distribution to start: the stable channel's, or with `preview` the higher of the two channels
-- (FORMAT.md: "highest of both channels wins").
function registry.channel(agent: Agent, preview?: boolean): string, Distribution
	local p = agent.preview
	if preview and p and registry.compare_versions(p.version, agent.version) > 0 then
		return p.version, p.distribution
	end
	return agent.version, agent.distribution
end

-- `text` split into words on spaces; single or double quotes group words ("sh -c 'exec my-agent'"). No escapes and
-- no expansion: nothing goes through a shell.
function registry.split(text: string): {string}
	local words: {string} = {}
	local word, quote: string, string = nil, nil
	for c in text:gmatch(".") do
		if quote then
			if c == quote then
				quote = nil
			else
				word = word .. c
			end
		elseif c == '"' or c == "'" then
			quote = c
			word = word or ""
		elseif c:match("%s") then
			words[#words + 1] = word
			word = nil
		else
			word = (word or "") .. c
		end
	end
	words[#words + 1] = word
	return words
end

local function cache_dir(options: ResolveOptions): string
	if options.cache_dir then
		return options.cache_dir
	end
	local xdg = os.getenv("XDG_CACHE_HOME")
	if xdg and xdg ~= "" then
		return xdg .. "/lua-acp-client"
	end
	return (os.getenv("HOME") or "/tmp") .. "/.cache/lua-acp-client"
end

-- Where a downloaded registry from `url` is kept.
local function cached_registry(url: string, options: ResolveOptions): string
	return ("%s/registry/%s"):format(cache_dir(options), (url:gsub("^%a[%w+.-]*://", ""):gsub("[^%w%.%-]", "_")))
end

-- Runs each command in turn, stopping at the first that fails: true, or false and why.
local function run_steps(steps: {{string}}): boolean, string
	for _, step in ipairs(steps) do
		local ran, start_err = process.run({ command = step })
		if not ran or ran.code ~= 0 then
			return false, start_err or ("%s failed: %s"):format(step[1], trim(ran.stderr))
		end
	end
	return true
end

local function read_file(path: string): string, string
	local f, err = io.open(path, "rb")
	if not f then
		return nil, err
	end
	local text = f:read("*a")
	f:close()
	return text
end

-- The arguments and environment the registry gives a distribution's program: the binary's for this platform, else
-- npx's, else uvx's.
local function registry_args(dist: Distribution, platform: string): {string}, {string: string}
	local launch = (dist.binary and dist.binary[platform]) as types.Package or dist.npx or dist.uvx
	return launch and launch.args or {}, launch and launch.env or {}
end

-- The ways to install `agent` that its registry entry offers on `options.platform`.
local function hints_for(agent: Agent, options: ResolveOptions): {InstallHint}
	local _, dist = registry.channel(agent, options.preview)
	local platform = options.platform or registry.platform()
	local program = registry.installed[agent.id]
	local hints: {InstallHint} = {}
	if dist.npx then
		hints[#hints + 1] = {
			kind = "npm",
			command = "npm install -g " .. dist.npx.package,
			needs = "Node.js",
			program = program,
		}
	end
	if dist.uvx then
		hints[#hints + 1] = {
			kind = "uv",
			command = "uv tool install " .. dist.uvx.package,
			needs = "uv",
			program = program,
		}
	end
	-- the platform name says musl or not, so a glibc build is never offered on musl
	local target = dist.binary and dist.binary[platform]
	if target then
		hints[#hints + 1] = {
			kind = "binary",
			url = target.archive,
			sha256 = target.sha256,
			cmd = target.cmd,
			program = program,
		}
	end
	return hints
end

-- Why `agent` can't start and how to install it, built from `hints_for`.
local function install_message(agent: Agent, options: ResolveOptions): string
	local program = registry.installed[agent.id]
	local lines: {string} = {}
	if program then
		lines[1] = ("cannot start %s (%s): %s; lua-acp-client never installs agents; install it yourself:"):format(
			agent.name or agent.id,
			agent.id,
			program .. " is not on PATH"
		)
	else
		lines[1] = ("cannot start %s (%s): lua-acp-client doesn't know which program it installs, so it can't find it on "
			.. "PATH, and it never installs agents. Install it yourself:"):format(agent.name or agent.id, agent.id)
	end
	local hints = hints_for(agent, options)
	for _, hint in ipairs(hints) do
		if hint.kind == "npm" then
			lines[#lines + 1] = ("  - %s (needs Node.js)"):format(hint.command)
		elseif hint.kind == "uv" then
			lines[#lines + 1] = ("  - %s (needs uv: https://docs.astral.sh/uv/)"):format(hint.command)
		else
			lines[#lines + 1] = ("  - download %s%s and put its %s on PATH%s"):format(
				hint.url,
				hint.sha256 and (" (sha256 %s)"):format(hint.sha256:lower()) or "",
				hint.cmd,
				program and (" as " .. program) or ""
			)
		end
	end
	if #hints == 0 then
		lines[#lines + 1] = ("  - the registry offers no way to install it on %s"):format(
			options.platform or registry.platform()
		)
	end
	local link = agent.repository or agent.website
	if link then
		lines[#lines + 1] = "  See " .. link .. "."
	end
	lines[#lines
		+ 1] = ("%s give a custom agent with a command that starts it: agents = { [%q] = { command = \"...\" } } "
		.. "or the same entry in a config file."):format(program and "Or" or "Then", agent.id)
	return table.concat(lines, "\n")
end

local function resolve_agent(agent: Agent, options: ResolveOptions): Launch, string
	local program = registry.installed[agent.id]
	if program and process.which(program) then
		local _, dist = registry.channel(agent, options.preview)
		local args, env = registry_args(dist, options.platform or registry.platform())
		return {
			id = agent.id,
			name = agent.name,
			kind = "installed",
			command = append({ program }, args),
			env = copy_env(env),
		}
	end
	return nil, install_message(agent, options)
end

-- A custom entry's launch.
local function resolve_custom(id: string, custom: Custom, options: ResolveOptions): Launch, string
	if custom.distribution then
		local agent: Agent = {
			id = custom.id or id or "custom",
			name = custom.name or custom.id or id or "custom",
			version = custom.version or "0.0.0",
			distribution = custom.distribution,
			preview = custom.preview,
		}
		return resolve_agent(agent, options)
	end
	local given = custom.command
	local command: {string}
	if given is string then
		command = registry.split(given)
	elseif given then
		command = append({}, given)
	else
		command = append({}, custom as {string})
	end
	append(command, custom.args)
	if #command == 0 then
		return nil, ("the custom agent %s has no command"):format(custom.id or id or "?")
	end
	return {
		id = custom.id or id,
		name = custom.name or custom.id or id,
		kind = "custom",
		command = command,
		env = copy_env(custom.env),
		cwd = custom.cwd,
	}
end

local function decode_file(path: string): any, string
	local text, err = read_file(path)
	if not text then
		return nil, ("cannot read %s"):format(err)
	end
	local ok, value = pcall(json.decode, text)
	if not ok then
		return nil, ("%s: %s"):format(path, tostring(value))
	end
	return value
end

local function is_strings(value: any): boolean
	if not value is table then
		return false
	end
	for k, v in pairs(value as {any: any}) do
		if not k is number or not v is string then
			return false
		end
	end
	return true
end

-- Custom agents from a JSON file, by id: `{ "agents": { "<id>": { "command": ..., "args": [...], "env": {...} } } }`.
-- `command` is a string (split on spaces) or a list; `name` and `cwd` are optional; an entry may give a registry-style
-- `version` and `distribution` instead of a command. Returns nil and a message when the file can't be read or isn't
-- that shape.
function registry.load_config(path: string): {string: Custom}, string
	local config, err = decode_file(path)
	if not config then
		return nil, err
	end
	local agents = config is table and (config as {string: any}).agents or nil
	if not agents is table or json.is_array(agents) then
		return nil, path .. ': expected { "agents": { "<id>": { "command": ... } } }'
	end
	local out: {string: Custom} = {}
	for id, entry in pairs(agents as {string: any}) do
		local custom = entry as Custom
		local command = entry is table and custom.command or nil
		local distribution = entry is table and (entry as {string: any}).distribution or nil
		local valid = entry is table
			and (command is string or is_strings(command) or (command == nil and distribution is table))
			and (custom.args == nil or is_strings(custom.args))
		if not valid then
			return nil, ("%s: agents.%s needs a command (a string or a list of strings)"):format(path, id)
		end
		custom.id = custom.id or id
		out[id] = custom
	end
	return out
end

-- Checks that `reg` looks like a registry, so a bad file fails here and not halfway through `resolve`.
local function check_registry(reg: any, where: string): Registry, string
	local agents = reg is table and (reg as {string: any}).agents or nil
	if not agents is table then
		return nil, where .. ": not an ACP registry (no agents)"
	end
	for i, entry in ipairs(agents as {any}) do
		local id = entry is table and (entry as {string: any}).id or nil
		local distribution = entry is table and (entry as {string: any}).distribution or nil
		if not id is string or not distribution is table then
			return nil, ("%s: agent %d has no id or distribution"):format(where, i)
		end
	end
	return reg as Registry
end

-- A registry from a registry.json file or URL (default: `registry.URL`). A URL is downloaded with curl into
-- `options.cache_dir` first. Returns nil and a message when it can't be had or isn't a registry.
function registry.load(source?: string, options?: ResolveOptions): Registry, string
	source = source or registry.URL
	options = options or {}
	local path = source
	if source:match("^%a[%w+.-]*://") then
		path = cached_registry(source, options)
		local ok, err = run_steps({
			{ "mkdir", "-p", (path:match("^(.*)/")) },
			{ "curl", "-fsSL", "--proto-redir", "=https", "-o", path .. ".download", source },
			{ "mv", path .. ".download", path },
		})
		if not ok then
			return nil, ("cannot download %s: %s"):format(source, err)
		end
	end
	local value, err = decode_file(path)
	if not value then
		return nil, err
	end
	return check_registry(value, path)
end

-- The latest registry: downloaded from `source` (default `registry.URL`), else the copy the last download left in
-- the cache, else the snapshot. Always returns a registry, and also why it isn't the latest when it isn't.
function registry.refresh(source?: string, options?: ResolveOptions): Registry, string
	source = source or registry.URL
	options = options or {}
	local reg, err = registry.load(source, options)
	if reg then
		return reg
	end
	reg = registry.load(cached_registry(source, options), options)
	if reg then
		return reg, err .. "; using the copy downloaded before"
	end
	return snapshot, err .. "; using the snapshot the rock ships"
end

-- The ways to install `agent` (a registry id, or an agent entry) that the registry offers on `options.platform`
-- (default: this machine's; on musl only `-musl` builds): a list of `InstallHint`s, empty when it offers none. Nil
-- and a message when `agent` is no registry id. A host can print these; `resolve`'s error is made from them.
function registry.install_hints(agent: string | Agent, options?: ResolveOptions): {InstallHint}, string
	options = options or {}
	local entry: Agent
	if agent is string then
		entry = registry.get(agent, options.registry)
		if not entry then
			return nil, ("%s is not an ACP registry id"):format(agent)
		end
	else
		entry = agent
	end
	return hints_for(entry, options)
end

-- How to start `agent`: a registry id, the id of a custom agent (`options.agents` or `options.config`), a custom
-- entry, a list of words, or a command line ("pnpm exec claude-agent-acp", "./bin/my-agent"). A string that is no
-- id is a command. Returns the launch, or nil and a message; for a registry agent that isn't installed, the message
-- says how to install it.
function registry.resolve(agent: string | Custom, options?: ResolveOptions): Launch, string
	options = options or {}
	local agents: {string: Custom} = {}
	if options.config then
		local config, err = registry.load_config(options.config)
		if not config then
			return nil, err
		end
		agents = config
	end
	for id, custom in pairs(options.agents or {}) do
		agents[id] = custom
	end
	if not agent is string then
		return resolve_custom(nil, agent, options)
	end
	local id = agent as string
	if agents[id] then
		return resolve_custom(id, agents[id], options)
	end
	local entry = registry.get(id, options.registry)
	if entry then
		return resolve_agent(entry, options)
	end
	local command = registry.split(id)
	if #command == 0 then
		return nil, "no agent given"
	end
	local _, missing = process.which(command[1])
	if missing and #command == 1 and not id:find("/", 1, true) then
		return nil, ("unknown agent %s: not an ACP registry id, not a custom agent, and %s"):format(
			id,
			(missing:gsub("^cannot start %S+: ", ""))
		)
	end
	return { kind = "command", command = command, env = {} }
end

return registry
