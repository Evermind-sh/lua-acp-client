local assert = require("luassert")
local ffi = require("ffi")
local acp = require("acp")
local json = require("acp.json")
local registry = require("acp.registry")

local type Agent = registry.Agent
local type Distribution = registry.Distribution
local type Registry = registry.Registry

ffi.cdef("int setenv(const char *name, const char *value, int overwrite);")

local AGENT = "packages/acp/spec/fixtures/fake_agent.lua"
local LUA_PATH = "dist/packages/acp/src/?.lua;dist/packages/acp/src/?/init.lua;;"
-- What loading a registry from a URL runs; each spec's PATH holds links to these and nothing else, so a program that
-- isn't installed can be faked.
local TOOLS = { "sh", "rm", "mkdir", "mv", "curl" }

local function sh(command: string)
	local ok = os.execute(command) as any
	assert(ok == true or ok == 0, "failed: " .. command)
end

local function scratch(): string
	local dir = os.tmpname()
	os.remove(dir)
	sh(("mkdir -p %q"):format(dir))
	return dir
end

local function write(path: string, text: string)
	local f = assert(io.open(path, "wb"))
	f:write(text)
	f:close()
end

local function read(path: string): string
	local f = assert(io.open(path, "rb"))
	local text = f:read("*a")
	f:close()
	return text
end

local function capture(command: string): string
	local p = assert(io.popen(command))
	local text = p:read("*a")
	p:close()
	return (text:gsub("%s+$", ""))
end

-- What folder `dir` holds, or "missing" when there is no such folder.
local function listing(dir: string): string
	return capture(("test -d %q && /bin/ls -A %q || echo missing"):format(dir, dir))
end

-- A folder of links to `names`, to use as PATH.
local function toolbox(names: {string}): string
	local dir = scratch()
	for _, name in ipairs(names) do
		local path = capture("command -v " .. name .. " || true")
		if path ~= "" then
			sh(("ln -s %q %q"):format(path, dir .. "/" .. name))
		end
	end
	return dir
end

-- Adds an executable script `name` to `dir`.
local function script(dir: string, name: string, body?: string)
	write(dir .. "/" .. name, "#!/bin/sh\n" .. (body or "exit 0") .. "\n")
	sh(("chmod +x %q"):format(dir .. "/" .. name))
end

-- Runs `body` with PATH set to `path`.
local function with_path(path: string, body: function())
	local original = os.getenv("PATH")
	ffi.C.setenv("PATH", path, 1)
	local ok, err = pcall(body as function(): any)
	ffi.C.setenv("PATH", original, 1)
	assert(ok, tostring(err))
end

-- Runs `body` with `registry.installed[id]` set to `program`, then puts it back.
local function with_installed(id: string, program: string, body: function())
	local original = registry.installed[id]
	registry.installed[id] = program
	local ok, err = pcall(body as function(): any)
	registry.installed[id] = original
	assert(ok, tostring(err))
end

local function agent(id: string, distribution: Distribution, extra?: {string: any}): Agent
	local a: Agent = { id = id, name = id:upper(), version = "1.0.0", distribution = distribution }
	for k, v in pairs(extra or {}) do
		(a as {string: any})[k] = v
	end
	return a
end

local function fake_registry(agents: {Agent}): Registry
	return { version = "1.0.0", agents = agents }
end

describe("registry", function()
	describe("the snapshot", function()
		it("lists the published registry's agents in id order", function()
			local agents = registry.list()
			assert.is_true(#agents >= 40)
			for i = 2, #agents do
				assert.is_true(agents[i - 1].id < agents[i].id)
			end
			local claude = assert(registry.get("claude-acp"))
			assert.are.equal("Claude Agent", claude.name)
			assert.truthy(claude.distribution.npx.package:match("^@agentclientprotocol/claude%-agent%-acp@"))
			assert.is_nil(registry.get("no-such-agent"))
			assert.are.equal(registry.snapshot, acp.registry.snapshot)
		end)

		it("knows the installed program only of agents it has", function()
			for id in pairs(registry.installed) do
				assert.truthy(registry.get(id), id .. " is not in the snapshot")
			end
		end)

		it("has every agent the README's table names", function()
			local readme = read("README.md")
			local table_text = assert(readme:match("## Agents\n(.-)\n## "), "README has no Agents section")
			local count = 0
			for id in table_text:gmatch("\n| [^|]+ | `([%w%-]+)` +|") do
				assert.truthy(registry.get(id), "README names " .. id .. ", which is not in the snapshot")
				count = count + 1
			end
			assert.is_true(count >= 15)
		end)
	end)

	describe("platform", function()
		it("names platforms as the registry does", function()
			assert.are.equal("darwin-aarch64", registry.platform("OSX", "arm64"))
			assert.are.equal("darwin-x86_64", registry.platform("OSX", "x64"))
			assert.are.equal("linux-x86_64", registry.platform("Linux", "x64", false))
			assert.are.equal("linux-aarch64-musl", registry.platform("Linux", "arm64", true))
			assert.are.equal("windows-x86_64", registry.platform("Windows", "x64"))
			assert.are.equal("bsd-mips", registry.platform("BSD", "mips"))
		end)

		it("works out this machine's, telling musl from glibc on Linux", function()
			assert.are.equal("boolean", type(registry.is_musl()))
			assert.truthy(registry.platform():match("^%a+%-[%w_]+"))
			assert.truthy(registry.platform("Linux", "x64"):match("^linux%-x86_64"))
			if ffi.os == "Linux" then
				assert.is_false(registry.is_musl())
			end
		end)
	end)

	describe("versions", function()
		it("compares semantic versions with prereleases", function()
			local c = registry.compare_versions
			assert.are.equal(0, c("1.2.3", "1.2.3"))
			assert.are.equal(-1, c("1.2.3", "1.10.0"))
			assert.are.equal(1, c("2.0.0", "1.99.99"))
			assert.are.equal(-1, c("1.9.0-preview.2", "1.9.0"))
			assert.are.equal(1, c("1.9.0", "1.9.0-preview.2"))
			assert.are.equal(1, c("1.9.0-preview.10", "1.9.0-preview.2"))
			assert.are.equal(-1, c("1.0.0-alpha", "1.0.0-alpha.1"))
			assert.are.equal(1, c("1.0.0-alpha.1", "1.0.0-alpha"))
			assert.are.equal(-1, c("1.0.0-1", "1.0.0-alpha"))
			assert.are.equal(1, c("1.0.0-beta", "1.0.0-1"))
			assert.are.equal(-1, c("1.0.0-alpha", "1.0.0-beta"))
			assert.are.equal(0, c("1.0.0-rc.1", "1.0.0-rc.1"))
			assert.are.equal(0, c("junk", "0.0.0"))
		end)

		it("uses the preview channel only when asked and only when it is newer", function()
			local npx = { npx = { package = "a@1.0.0" } }
			local ahead = agent("a", npx, {
				preview = {
					version = "1.1.0-preview.1",
					distribution = { npx = { package = "a@1.1.0-preview.1", args = { "--preview" } } },
				},
			})
			local behind = agent("b", npx, {
				preview = { version = "1.0.0-preview.3", distribution = { npx = { package = "b@1.0.0-preview.3" } } },
			})
			assert.are.equal("1.0.0", registry.channel(ahead))
			assert.are.equal("1.1.0-preview.1", registry.channel(ahead, true))
			assert.are.equal("1.0.0", registry.channel(behind, true))
			assert.are.equal("1.0.0", registry.channel(agent("c", npx), true))

			local reg = fake_registry({ ahead })
			local bin = toolbox({})
			script(bin, "a-agent")
			with_installed("a", "a-agent", function()
				with_path(bin, function()
					local launch = assert(registry.resolve("a", { registry = reg, preview = true }))
					assert.are.same({ "a-agent", "--preview" }, launch.command)
					launch = assert(registry.resolve("a", { registry = reg }))
					assert.are.same({ "a-agent" }, launch.command)
				end)
			end)
			local hints = assert(registry.install_hints("a", { registry = reg, preview = true }))
			assert.are.equal("npm install -g a@1.1.0-preview.1", hints[1].command)
			hints = assert(registry.install_hints("a", { registry = reg }))
			assert.are.equal("npm install -g a@1.0.0", hints[1].command)
		end)
	end)

	describe("split", function()
		it("splits a command line into words, quotes grouping", function()
			assert.are.same({ "cmd", "acp" }, registry.split("  cmd   acp "))
			assert.are.same({ "sh", "-c", "exec my-agent --acp" }, registry.split([[sh -c 'exec my-agent --acp']]))
			assert.are.same({ "a", "", "b c" }, registry.split([[a "" "b c"]]))
			assert.are.same({}, registry.split(""))
		end)
	end)

	describe("resolve", function()
		local npx_only = agent("npx-agent", {
			npx = { package = "npx-agent@1.0.0", args = { "--acp" }, env = { A = "1" } },
		}, { repository = "https://example.com/npx-agent" })
		local uvx_only = agent("uvx-agent", { uvx = { package = "uvx-agent==1.0.0", args = { "serve" } } }, {
			website = "https://example.com/uvx",
		})
		local both = agent("both", { npx = { package = "both@1.0.0" }, uvx = { package = "both==1.0.0" } })
		local binaries = agent("bin-agent", {
			binary = {
				["linux-x86_64"] = {
					archive = "https://example.com/glibc.tar.gz",
					cmd = "./bin-agent",
					args = { "acp" },
				},
				["linux-x86_64-musl"] = {
					archive = "https://example.com/musl.tar.gz",
					sha256 = "ABCDEF",
					cmd = "./bin-agent",
					args = { "acp" },
					env = { B = "2" },
				},
			},
			npx = { package = "bin-agent@1.0.0", args = { "--npx" } },
		})
		local glibc_only = agent("glibc-agent", {
			binary = { ["linux-x86_64"] = { archive = "https://example.com/glibc.zip", cmd = "glibc-agent" } },
		})
		local reg = fake_registry({ binaries, both, glibc_only, npx_only, uvx_only })

		it("starts an installed program on PATH, with the registry's arguments", function()
			local bin = toolbox({})
			script(bin, "my-agent")
			with_installed("npx-agent", "my-agent", function()
				with_path(bin, function()
					local launch = assert(registry.resolve("npx-agent", { registry = reg }))
					assert.are.same({ "my-agent", "--acp" }, launch.command)
					assert.are.same({ A = "1" }, launch.env)
					assert.are.equal("installed", launch.kind)
					assert.are.equal("npx-agent", launch.id)
					assert.are.equal("NPX-AGENT", launch.name)
				end)
			end)
			-- the platform's binary gives the arguments when there is one, else the npm package
			with_installed("bin-agent", "my-agent", function()
				with_path(bin, function()
					local launch = assert(
						registry.resolve("bin-agent", { registry = reg, platform = "linux-x86_64-musl" })
					)
					assert.are.same({ "my-agent", "acp" }, launch.command)
					assert.are.same({ B = "2" }, launch.env)
					launch = assert(registry.resolve("bin-agent", { registry = reg, platform = "darwin-aarch64" }))
					assert.are.same({ "my-agent", "--npx" }, launch.command)
				end)
			end)
			-- an agent with none of these gets no arguments
			local bare = fake_registry({ agent("bare", { binary = {} }) })
			with_installed("bare", "my-agent", function()
				with_path(bin, function()
					local launch = assert(registry.resolve("bare", { registry = bare, platform = "test-os" }))
					assert.are.same({ "my-agent" }, launch.command)
				end)
			end)
		end)

		it("never runs npx or uvx, and says how to install an npm agent", function()
			local bin = toolbox({})
			script(bin, "npx")
			script(bin, "uvx")
			with_installed("npx-agent", "npx-agent-acp", function()
				with_path(bin, function()
					local launch, err = registry.resolve("npx-agent", { registry = reg })
					assert.is_nil(launch)
					assert.are.equal(table.concat({
						"cannot start NPX-AGENT (npx-agent): npx-agent-acp is not on PATH; lua-acp-client never "
							.. "installs agents; install it yourself:",
						"  - npm install -g npx-agent@1.0.0 (needs Node.js)",
						"  See https://example.com/npx-agent.",
						'Or give a custom agent with a command that starts it: agents = { ["npx-agent"] = '
							.. '{ command = "..." } } or the same entry in a config file.',
					}, "\n"), err)
				end)
			end)
			assert.are.same({
				{ kind = "npm", command = "npm install -g npx-agent@1.0.0", needs = "Node.js" },
			}, registry.install_hints("npx-agent", { registry = reg }))
		end)

		it("says how to install a uv agent, and both ways when there are two", function()
			with_installed("uvx-agent", "uvx-agent", function()
				local hints = assert(registry.install_hints("uvx-agent", { registry = reg }))
				assert.are.same({
					{ kind = "uv", command = "uv tool install uvx-agent==1.0.0", needs = "uv", program = "uvx-agent" },
				}, hints)
				with_path(toolbox({}), function()
					local _, err = registry.resolve("uvx-agent", { registry = reg })
					assert.truthy(
						err:find(
							"\n  - uv tool install uvx-agent==1.0.0 (needs uv: https://docs.astral.sh/uv/)\n",
							1,
							true
						)
					)
					assert.truthy(err:find("\n  See https://example.com/uvx.\n", 1, true))
				end)
			end)
			local hints = assert(registry.install_hints("both", { registry = reg }))
			assert.are.equal("npm", hints[1].kind)
			assert.are.equal("uv", hints[2].kind)
		end)

		it("names the binary for this platform: only a musl build on musl, none when there is none", function()
			local musl = registry.platform("Linux", "x64", true)
			with_installed("bin-agent", "bin-agent", function()
				local hints = assert(registry.install_hints("bin-agent", { registry = reg, platform = musl }))
				assert.are.same({
					kind = "binary",
					url = "https://example.com/musl.tar.gz",
					sha256 = "ABCDEF",
					cmd = "./bin-agent",
					program = "bin-agent",
				}, hints[2])
				hints = assert(registry.install_hints("bin-agent", { registry = reg, platform = "linux-x86_64" }))
				assert.are.equal("https://example.com/glibc.tar.gz", hints[2].url)
				assert.is_nil(hints[2].sha256)
				with_path(toolbox({}), function()
					local _, err = registry.resolve("bin-agent", { registry = reg, platform = musl })
					assert.truthy(
						err:find(
							"\n  - download https://example.com/musl.tar.gz (sha256 abcdef) and put its ./bin-agent on "
								.. "PATH as bin-agent\n",
							1,
							true
						)
					)
					assert.is_nil(err:find("glibc", 1, true))
				end)
			end)
			assert.are.same({}, registry.install_hints("glibc-agent", { registry = reg, platform = musl }))
			with_installed("glibc-agent", "glibc-agent", function()
				with_path(toolbox({}), function()
					local _, err = registry.resolve("glibc-agent", { registry = reg, platform = musl })
					assert.truthy(
						err:find("\n  - the registry offers no way to install it on linux-x86_64-musl\n", 1, true)
					)
				end)
			end)
		end)

		it("says when it doesn't know which program an agent installs", function()
			with_path(toolbox({}), function()
				local _, err = registry.resolve("glibc-agent", { registry = reg, platform = "linux-x86_64" })
				assert.are.equal(table.concat({
					"cannot start GLIBC-AGENT (glibc-agent): lua-acp-client doesn't know which program it installs, "
						.. "so it can't find it on PATH, and it never installs agents. Install it yourself:",
					"  - download https://example.com/glibc.zip and put its glibc-agent on PATH",
					'Then give a custom agent with a command that starts it: agents = { ["glibc-agent"] = '
						.. '{ command = "..." } } or the same entry in a config file.',
				}, "\n"), err)
			end)
		end)

		it("lists install hints only for registry ids", function()
			local hints, err = registry.install_hints("no-such-agent", { registry = reg })
			assert.is_nil(hints)
			assert.are.equal("no-such-agent is not an ACP registry id", err)
			hints = assert(registry.install_hints(npx_only))
			assert.are.equal("npm install -g npx-agent@1.0.0", hints[1].command)
			hints = assert(registry.install_hints("claude-acp"))
			assert.truthy(#hints >= 1)
			assert.are.equal("claude-agent-acp", hints[1].program)
		end)

		it("treats anything that is not an id as a command", function()
			with_path(toolbox({ "luajit" }), function()
				local launch = assert(registry.resolve("pnpm exec claude-agent-acp", { registry = reg }))
				assert.are.same({ "pnpm", "exec", "claude-agent-acp" }, launch.command)
				assert.are.equal("command", launch.kind)
				assert.is_nil(launch.id)
				launch = assert(registry.resolve("./bin/my-agent", { registry = reg }))
				assert.are.same({ "./bin/my-agent" }, launch.command)
				launch = assert(registry.resolve("luajit", { registry = reg }))
				assert.are.same({ "luajit" }, launch.command)
				local _, err = registry.resolve("no-such-agent", { registry = reg })
				assert.are.equal(
					"unknown agent no-such-agent: not an ACP registry id, not a custom agent, and not found on PATH",
					err
				)
				_, err = registry.resolve("   ", { registry = reg })
				assert.are.equal("no agent given", err)
			end)
		end)

		it("takes custom agents: entries, lists, and ids that replace or add to the registry", function()
			local launch = assert(
				registry.resolve({ id = "command-code", command = "cmd acp", env = { X = "1" }, cwd = "/tmp" })
			)
			assert.are.same({ "cmd", "acp" }, launch.command)
			assert.are.same({ X = "1" }, launch.env)
			assert.are.equal("custom", launch.kind)
			assert.are.equal("command-code", launch.id)
			assert.are.equal("command-code", launch.name)
			assert.are.equal("/tmp", launch.cwd)
			launch = assert(registry.resolve({ command = { "cmd" }, args = { "acp" }, name = "Command Code" }))
			assert.are.same({ "cmd", "acp" }, launch.command)
			assert.are.equal("Command Code", launch.name)
			launch = assert(registry.resolve({ "my-agent", "--acp" }))
			assert.are.same({ "my-agent", "--acp" }, launch.command)
			local _, err = registry.resolve({ name = "nothing" })
			assert.are.equal("the custom agent ? has no command", err)

			-- a custom entry replaces a registry agent that isn't installed, npx included when the user asks for it
			local agents = {
				["npx-agent"] = { command = "npx -y npx-agent@1.0.0 --acp" },
				["command-code"] = { command = { "cmd", "acp" } },
			}
			with_path(toolbox({}), function()
				launch = assert(registry.resolve("npx-agent", { registry = reg, agents = agents }))
				assert.are.same({ "npx", "-y", "npx-agent@1.0.0", "--acp" }, launch.command)
				assert.are.equal("npx-agent", launch.id)
				assert.are.equal("custom", launch.kind)
			end)
			launch = assert(registry.resolve("command-code", { registry = reg, agents = agents }))
			assert.are.same({ "cmd", "acp" }, launch.command)
			assert.are.equal("command-code", launch.id)
		end)

		it("takes a custom agent with a registry-style distribution, and never installs it", function()
			local custom = { distribution = { npx = { package = "mine@2.0.0", args = { "--acp" } } } }
			with_path(toolbox({}), function()
				local launch, err = registry.resolve("mine", { registry = reg, agents = { mine = custom } })
				assert.is_nil(launch)
				assert.truthy(err:match("^cannot start mine %(mine%): lua%-acp%-client doesn't know"))
				assert.truthy(err:find("\n  - npm install -g mine@2.0.0 (needs Node.js)\n", 1, true))
				launch, err = registry.resolve({
					id = "x",
					name = "X",
					version = "3.0.0",
					distribution = custom.distribution,
				})
				assert.truthy(err:match("^cannot start X %(x%)"))
				launch, err = registry.resolve({ distribution = custom.distribution })
				assert.truthy(err:match("^cannot start custom %(custom%)"))
			end)
			local bin = toolbox({})
			script(bin, "mine-acp")
			with_installed("mine", "mine-acp", function()
				with_path(bin, function()
					local launch = assert(registry.resolve("mine", { registry = reg, agents = { mine = custom } }))
					assert.are.same({ "mine-acp", "--acp" }, launch.command)
					assert.are.equal("mine", launch.id)
				end)
			end)
		end)
	end)

	describe("config files", function()
		it("loads custom agents from JSON, Zed-style", function()
			local dir = scratch()
			local path = dir .. "/acp-agents.json"
			write(path, json.encode({
				agents = {
					["command-code"] = { command = "cmd", args = { "acp" }, env = { CMD_ACP = "1" } },
					local_agent = { command = { "./bin/agent", "--stdio" }, name = "Mine" },
					remote = { version = "1.0.0", distribution = { npx = { package = "remote@1.0.0" } } },
				},
			}))
			local agents = assert(registry.load_config(path))
			assert.are.equal("command-code", agents["command-code"].id)
			assert.are.equal("Mine", agents.local_agent.name)
			local launch = assert(registry.resolve("command-code", { config = path }))
			assert.are.same({ "cmd", "acp" }, launch.command)
			assert.are.same({ CMD_ACP = "1" }, launch.env)
			-- `agents` wins over the file
			launch = assert(registry.resolve("command-code", {
				config = path,
				agents = { ["command-code"] = { command = "other" } },
			}))
			assert.are.same({ "other" }, launch.command)
		end)

		it("says what is wrong with a config file", function()
			local dir = scratch()
			local function try(text: string): string
				write(dir .. "/c.json", text)
				local agents, err = registry.load_config(dir .. "/c.json")
				assert.is_nil(agents)
				return err
			end
			local _, err = registry.load_config(dir .. "/missing.json")
			assert.truthy(err:match("^cannot read .*missing%.json"))
			local _, resolve_err = registry.resolve("x", { config = dir .. "/missing.json" })
			err = resolve_err
			assert.truthy(err:match("^cannot read"))
			assert.truthy(try("{"):match("c%.json: json:"))
			assert.truthy(try("[]"):match('expected { "agents"'))
			assert.truthy(try('{"agents": []}'):match('expected { "agents"'))
			assert.truthy(try('{"agents": {"a": 1}}'):match("agents%.a needs a command"))
			assert.truthy(try('{"agents": {"a": {"command": [1]}}}'):match("agents%.a needs a command"))
			assert.truthy(try('{"agents": {"a": {}}}'):match("agents%.a needs a command"))
			assert.truthy(try('{"agents": {"a": {"command": "x", "args": "y"}}}'):match("agents%.a needs a command"))
		end)
	end)

	describe("loading a registry", function()
		local tools = toolbox(TOOLS)

		it("loads a registry.json from a file or a URL", function()
			local dir = scratch()
			local path = dir .. "/registry.json"
			write(path, json.encode({
				version = "1.0.0",
				agents = {
					{ id = "x", name = "X", version = "1.0.0", distribution = { npx = { package = "x" } } },
				},
			}))
			local reg = assert(registry.load(path))
			assert.are.equal("x", registry.get("x", reg).id)
			local cache = scratch()
			with_path(tools, function()
				reg = assert(registry.load("file://" .. path, { cache_dir = cache }))
				assert.are.equal("x", registry.list(reg)[1].id)
			end)
		end)

		it("says what is wrong with a registry", function()
			local dir = scratch()
			local function try(text: string): string
				write(dir .. "/r.json", text)
				local reg, err = registry.load(dir .. "/r.json")
				assert.is_nil(reg)
				return err
			end
			assert.truthy(try("[]"):match("not an ACP registry"))
			assert.truthy(try('{"agents": [{"id": "x"}]}'):match("agent 1 has no id or distribution"))
			assert.truthy(try('{"agents": [3]}'):match("agent 1 has no id or distribution"))
			local _, err = registry.load(dir .. "/missing.json")
			assert.truthy(err:match("^cannot read"))
		end)

		it("refreshes from the URL, else the last download, else the snapshot", function()
			local dir = scratch()
			local path = dir .. "/registry.json"
			write(path, json.encode({
				version = "1.0.0",
				agents = { { id = "x", distribution = { npx = { package = "x" } } } },
			}))
			local cache = scratch()
			with_path(tools, function()
				local reg, warning = registry.refresh("file://" .. path, { cache_dir = cache })
				assert.are.equal("x", reg.agents[1].id)
				assert.is_nil(warning)
				os.remove(path)
				reg, warning = registry.refresh("file://" .. path, { cache_dir = cache })
				assert.are.equal("x", reg.agents[1].id)
				assert.truthy(warning:match("^cannot download file://.*; using the copy downloaded before$"))
				reg, warning = registry.refresh("file://" .. path, { cache_dir = scratch() })
				assert.are.equal(registry.snapshot, reg)
				assert.truthy(warning:match("; using the snapshot the rock ships$"))
			end)
		end)

		it("says why a download failed", function()
			-- a step that can't start at all
			local cache = scratch()
			with_path(toolbox({ "curl", "mv" }), function()
				local reg, err = registry.load("file:///no/such/registry.json", { cache_dir = cache })
				assert.is_nil(reg)
				assert.truthy(err:match("cannot start mkdir: not found on PATH"))
			end)
		end)

		it("keeps downloads under XDG_CACHE_HOME, else ~/.cache", function()
			local cache = scratch()
			local original = os.getenv("XDG_CACHE_HOME")
			ffi.C.setenv("XDG_CACHE_HOME", cache, 1)
			with_path(tools, function()
				local reg, warning = registry.refresh("file:///no/such/registry.json")
				assert.are.equal(registry.snapshot, reg)
				assert.truthy(warning)
			end)
			assert.are.equal("", listing(cache .. "/lua-acp-client/registry"))
			ffi.C.setenv("XDG_CACHE_HOME", "", 1)
			local home = os.getenv("HOME")
			ffi.C.setenv("HOME", cache, 1)
			with_path(tools, function()
				registry.refresh("file:///no/such/registry.json")
			end)
			ffi.C.setenv("HOME", home, 1)
			ffi.C.setenv("XDG_CACHE_HOME", original or "", 1)
			assert.are.equal("", listing(cache .. "/.cache/lua-acp-client/registry"))
		end)
	end)

	describe("acp.spawn", function()
		it("starts an agent resolved from a custom entry or id", function()
			local c = assert(acp.spawn({ agent = { command = { "luajit", AGENT } }, env = { LUA_PATH = LUA_PATH } }))
			assert(c:initialize())
			assert.are.equal("custom", c.launch.kind)
			c:close()

			c = assert(acp.spawn({
				agent = "fake",
				registry = {
					agents = { fake = { command = "luajit " .. AGENT, env = { LUA_PATH = "wrong", OTHER = "1" } } },
				},
				env = { LUA_PATH = LUA_PATH },
			}))
			assert(c:initialize())
			assert.are.same({ "luajit", AGENT }, c.launch.command)
			c:close()
		end)

		it("fails like a missing command when the agent can't be resolved", function()
			local c, err = acp.spawn({ agent = "no-such-agent-anywhere" })
			assert.is_nil(c)
			assert.truthy(err:match("^unknown agent no%-such%-agent%-anywhere"))
			-- a registry agent that isn't installed: the message says how to install it
			with_path(toolbox({}), function()
				c, err = acp.spawn({ agent = "claude-acp" })
				assert.is_nil(c)
				assert.truthy(
					err:match("^cannot start Claude Agent %(claude%-acp%): claude%-agent%-acp is not on PATH")
				)
				assert.truthy(err:find("\n  - npm install -g @agentclientprotocol/claude-agent-acp@", 1, true))
			end)
			assert.has_error(function()
				acp.spawn({})
			end, "acp.spawn needs a command or an agent")
			assert.are.equal(registry.resolve, acp.resolve)
		end)
	end)
end)
