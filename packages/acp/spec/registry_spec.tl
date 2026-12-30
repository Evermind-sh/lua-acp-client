local assert = require("luassert")
local ffi = require("ffi")
local acp = require("acp")
local json = require("acp.json")
local process = require("acp.process")
local registry = require("acp.registry")

local type Agent = registry.Agent
local type Distribution = registry.Distribution
local type Registry = registry.Registry

ffi.cdef("int setenv(const char *name, const char *value, int overwrite);")

local AGENT = "packages/acp/spec/fixtures/fake_agent.lua"
local LUA_PATH = "dist/packages/acp/src/?.lua;dist/packages/acp/src/?/init.lua;;"
-- What the installs run; each spec's PATH holds links to these and nothing else, so a missing tool can be faked.
local TOOLS = { "sh", "rm", "mkdir", "mv", "chmod", "curl", "tar", "gzip", "unzip", "zip" }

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

local function sha256(path: string): string
	return capture(("(sha256sum %q || shasum -a 256 %q) 2>/dev/null"):format(path, path)):match("^%x+")
end

-- A folder of links to `names` (and the host's sha256 tool unless `no_sha`), to use as PATH.
local function toolbox(names: {string}, no_sha?: boolean): string
	local dir = scratch()
	local all: {string} = {}
	for _, name in ipairs(names) do
		all[#all + 1] = name
	end
	if not no_sha then
		all[#all + 1] = "sha256sum"
		all[#all + 1] = "shasum"
	end
	for _, name in ipairs(all) do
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

-- An archive holding `files` (path -> text) made with `kind` ("tar.gz", "zip" or "raw"); returns its path.
local function archive(dir: string, kind: string, files: {string: string}): string
	local content = scratch()
	for path, text in pairs(files) do
		local folder = path:match("^(.*)/")
		if folder then
			sh(("mkdir -p %q"):format(content .. "/" .. folder))
		end
		write(content .. "/" .. path, text)
	end
	local out = dir .. "/agent." .. kind
	if kind == "tar.gz" then
		sh(("tar -czf %q -C %q ."):format(out, content))
	elseif kind == "zip" then
		sh(("cd %q && zip -qr %q ."):format(content, out))
	else
		local _, text = next(files)
		write(out, text)
	end
	return out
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
				preview = { version = "1.1.0-preview.1", distribution = { npx = { package = "a@1.1.0-preview.1" } } },
			})
			local behind = agent("b", npx, {
				preview = { version = "1.0.0-preview.3", distribution = { npx = { package = "b@1.0.0-preview.3" } } },
			})
			assert.are.equal("1.0.0", registry.channel(ahead))
			assert.are.equal("1.1.0-preview.1", registry.channel(ahead, true))
			assert.are.equal("1.0.0", registry.channel(behind, true))
			assert.are.equal("1.0.0", registry.channel(agent("c", npx), true))

			local bin = toolbox({})
			script(bin, "npx")
			with_path(bin, function()
				local reg = fake_registry({ ahead })
				local launch = assert(registry.resolve("a", { registry = reg, preview = true }))
				assert.are.same({ "npx", "-y", "a@1.1.0-preview.1" }, launch.command)
				assert.are.equal("1.1.0-preview.1", launch.version)
				launch = assert(registry.resolve("a", { registry = reg }))
				assert.are.same({ "npx", "-y", "a@1.0.0" }, launch.command)
			end)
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
		})
		local uvx_only = agent("uvx-agent", { uvx = { package = "uvx-agent==1.0.0", args = { "serve" } } })
		local both = agent("both", { npx = { package = "both@1.0.0" }, uvx = { package = "both==1.0.0" } })
		local reg = fake_registry({ both, npx_only, uvx_only })

		it("runs npm packages through npx and PyPI packages through uvx", function()
			local bin = toolbox({})
			script(bin, "npx")
			script(bin, "uvx")
			with_path(bin, function()
				local launch = assert(registry.resolve("npx-agent", { registry = reg }))
				assert.are.same({ "npx", "-y", "npx-agent@1.0.0", "--acp" }, launch.command)
				assert.are.same({ A = "1" }, launch.env)
				assert.are.equal("npx", launch.kind)
				assert.are.equal("npx-agent", launch.id)
				assert.are.equal("NPX-AGENT", launch.name)
				assert.are.equal("1.0.0", launch.version)
				launch = assert(registry.resolve("uvx-agent", { registry = reg }))
				assert.are.same({ "uvx", "uvx-agent==1.0.0", "serve" }, launch.command)
				launch = assert(registry.resolve("both", { registry = reg, kind = "uvx" }))
				assert.are.same({ "uvx", "both==1.0.0" }, launch.command)
			end)
		end)

		it("says what is missing when npx or uvx is", function()
			with_path(toolbox({}), function()
				local launch, err = registry.resolve("npx-agent", { registry = reg })
				assert.is_nil(launch)
				assert.are.equal("cannot start npx-agent (NPX-AGENT): npx not found: install Node.js", err)
				launch, err = registry.resolve("uvx-agent", { registry = reg })
				assert.are.equal(
					"cannot start uvx-agent (UVX-AGENT): uvx not found: install uv (https://docs.astral.sh/uv/)",
					err
				)
				launch, err = registry.resolve("both", { registry = reg, offline = true })
				assert.are.equal(
					"cannot start both (BOTH): npx downloads its package and downloads are off (offline); "
						.. "uvx downloads its package and downloads are off (offline)",
					err
				)
				launch, err = registry.resolve("npx-agent", { registry = reg, kind = "binary" })
				assert.are.equal("cannot start npx-agent (NPX-AGENT): it has no binary distribution", err)
			end)
		end)

		it("starts an installed program first, with the registry's arguments", function()
			local bin = toolbox({})
			script(bin, "npx")
			script(bin, "my-agent")
			registry.installed["npx-agent"] = "my-agent"
			registry.installed["both"] = "not-installed"
			with_path(bin, function()
				local launch = assert(registry.resolve("npx-agent", { registry = reg }))
				assert.are.same({ "my-agent", "--acp" }, launch.command)
				assert.are.same({ A = "1" }, launch.env)
				assert.are.equal("installed", launch.kind)
				assert.is_nil(launch.version)
				-- forced past it
				launch = assert(registry.resolve("npx-agent", { registry = reg, kind = "npx" }))
				assert.are.equal("npx", launch.kind)
				-- not installed: falls through to npx
				launch = assert(registry.resolve("both", { registry = reg }))
				assert.are.equal("npx", launch.kind)
				local _, err = registry.resolve("both", { registry = reg, kind = "installed" })
				assert.are.equal("cannot start both (BOTH): not-installed is not on PATH", err)
				_, err = registry.resolve("uvx-agent", { registry = reg, kind = "installed" })
				assert.are.equal("cannot start uvx-agent (UVX-AGENT): it has no installed distribution", err)
			end)
			with_path(toolbox({}), function()
				local _, err = registry.resolve("both", { registry = reg })
				assert.are.equal(
					"cannot start both (BOTH): not-installed is not on PATH; npx not found: install Node.js; "
						.. "uvx not found: install uv (https://docs.astral.sh/uv/); "
						.. "or install not-installed and put it on PATH",
					err
				)
			end)
			registry.installed["npx-agent"] = nil
			registry.installed["both"] = nil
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

			local agents = {
				["npx-agent"] = { command = "./node_modules/.bin/npx-agent --acp" },
				["command-code"] = { command = { "cmd", "acp" } },
			}
			launch = assert(registry.resolve("npx-agent", { registry = reg, agents = agents }))
			assert.are.same({ "./node_modules/.bin/npx-agent", "--acp" }, launch.command)
			assert.are.equal("npx-agent", launch.id)
			launch = assert(registry.resolve("command-code", { registry = reg, agents = agents }))
			assert.are.same({ "cmd", "acp" }, launch.command)
			assert.are.equal("command-code", launch.id)
		end)

		it("takes a custom agent with a registry-style distribution", function()
			local bin = toolbox({})
			script(bin, "npx")
			with_path(bin, function()
				local custom = { distribution = { npx = { package = "mine@2.0.0" } } }
				local launch = assert(registry.resolve("mine", { registry = reg, agents = { mine = custom } }))
				assert.are.same({ "npx", "-y", "mine@2.0.0" }, launch.command)
				assert.are.equal("mine", launch.id)
				assert.are.equal("0.0.0", launch.version)
				launch = assert(
					registry.resolve({ id = "x", name = "X", version = "3.0.0", distribution = custom.distribution })
				)
				assert.are.equal("3.0.0", launch.version)
				launch = assert(registry.resolve({ distribution = custom.distribution }))
				assert.are.equal("custom", launch.id)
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

	describe("binary downloads", function()
		local tools = toolbox(TOOLS)
		local served = scratch()
		local PROGRAM = "#!/bin/sh\necho agent \"$@\"\n"

		local function binary(id: string, target: {string: any}, platform?: string): Registry
			return fake_registry({ agent(id, { binary = { [platform or "test-os"] = target as registry.Target } }) })
		end

		it("downloads, checks, extracts and caches a .tar.gz", function()
			local path = archive(served, "tar.gz", { ["bin/agent"] = PROGRAM })
			local reg = binary("tgz", {
				archive = "file://" .. path,
				sha256 = sha256(path):upper(),
				cmd = "./bin/agent",
				args = { "acp" },
				env = { B = "2" },
			})
			local cache = scratch()
			with_path(tools, function()
				local launch = assert(
					registry.resolve("tgz", { registry = reg, platform = "test-os", cache_dir = cache })
				)
				assert.are.same({ cache .. "/agents/tgz/1.0.0/test-os/bin/agent", "acp" }, launch.command)
				assert.are.same({ B = "2" }, launch.env)
				assert.are.equal("binary", launch.kind)
				local ran = assert(process.run({ command = launch.command }))
				assert.are.equal("agent acp\n", ran.stdout)
			end)
			-- cached: no tools, no network needed
			os.remove(path)
			with_path(toolbox({}), function()
				local launch = assert(
					registry.resolve("tgz", { registry = reg, platform = "test-os", cache_dir = cache, offline = true })
				)
				assert.are.equal(cache .. "/agents/tgz/1.0.0/test-os/bin/agent", launch.command[1])
			end)
		end)

		it("extracts a .zip, and keeps a raw binary under its cmd", function()
			local zip = archive(served, "zip", { agent = PROGRAM })
			local raw = archive(served, "raw", { x = PROGRAM })
			local cache = scratch()
			with_path(tools, function()
				local launch = assert(registry.resolve("z", {
					registry = binary("z", { archive = "file://" .. zip, cmd = "agent" }),
					platform = "test-os",
					cache_dir = cache,
				}))
				assert.are.equal("agent\n", assert(process.run({ command = launch.command })).stdout)
				launch = assert(registry.resolve("r", {
					registry = binary("r", {
						archive = "file://" .. raw .. "?file=agent-linux",
						cmd = "./dist/agent",
					}),
					platform = "test-os",
					cache_dir = cache,
				}))
				assert.are.equal(cache .. "/agents/r/1.0.0/test-os/dist/agent", launch.command[1])
				assert.are.equal("agent\n", assert(process.run({ command = launch.command })).stdout)
			end)
		end)

		it("keeps a custom agent's id to one folder in the cache", function()
			local path = archive(served, "tar.gz", { agent = PROGRAM })
			local cache = scratch()
			local custom = {
				distribution = { binary = { ["test-os"] = { archive = "file://" .. path, cmd = "agent" } } },
			}
			with_path(tools, function()
				local launch = assert(registry.resolve("../../escape", {
					agents = { ["../../escape"] = custom },
					platform = "test-os",
					cache_dir = cache,
				}))
				assert.are.equal(cache .. "/agents/__.._escape/0.0.0/test-os/agent", launch.command[1])
			end)
		end)

		it("refuses a download whose SHA-256 doesn't match, and cleans up", function()
			local path = archive(served, "tar.gz", { agent = PROGRAM })
			local cache = scratch()
			local hash = sha256(path)
			with_path(tools, function()
				local launch, err = registry.resolve("bad", {
					registry = binary("bad", { archive = "file://" .. path, sha256 = ("0"):rep(64), cmd = "agent" }),
					platform = "test-os",
					cache_dir = cache,
				})
				assert.is_nil(launch)
				assert.truthy(
					err:find(
						"SHA-256 mismatch for file://" .. path .. ": expected " .. ("0"):rep(64) .. ", got " .. hash,
						1,
						true
					)
				)
			end)
			-- the partial download and extraction are gone
			assert.are.equal("", listing(cache .. "/agents/bad/1.0.0"))
		end)

		it("says what went wrong with a download", function()
			local path = archive(served, "tar.gz", { agent = PROGRAM })
			local hash = sha256(path)
			local cache = scratch()
			local function fails(target: {string: any}, options?: registry.ResolveOptions): string
				options = options or {}
				options.registry, options.platform, options.cache_dir = binary("f", target), "test-os", cache
				local launch, err = registry.resolve("f", options)
				assert.is_nil(launch)
				return err
			end
			with_path(tools, function()
				assert.truthy(
					fails({ archive = "file://" .. served .. "/missing.tar.gz", cmd = "agent" }):match(
						"curl failed: curl: %(%d+%)"
					)
				)
				assert.truthy(fails({ archive = "file://" .. path, cmd = "other" }):match("has no other$"))
				assert.truthy(
					fails({ archive = "file://" .. path, cmd = "../agent" }):match(
						'cmd "%.%./agent" leaves the archive'
					)
				)
				assert.truthy(fails({ archive = "file://" .. path, cmd = "/bin/sh" }):match("leaves the archive"))
				assert.truthy(fails({ archive = "file://" .. path, cmd = ".\\agent.exe" }):match("leaves the archive"))
				assert.truthy(
					fails({ archive = "https://example.com/agent.dmg", cmd = "agent" }):match(
						"installer archives are not supported: https://example%.com/agent%.dmg"
					)
				)
				assert.truthy(
					fails({ archive = "file://" .. path, cmd = "agent" }, { offline = true }):match(
						"its binary isn't downloaded and downloads are off %(offline%)"
					)
				)
				local reg = binary("f", { archive = "file://" .. path, cmd = "agent" }, "other-os")
				local _, err = registry.resolve("f", { registry = reg, platform = "test-os", cache_dir = cache })
				assert.are.equal("cannot start f (F): no binary for test-os", err)
			end)
			with_path(toolbox({ "rm", "mkdir", "mv", "chmod", "curl" }), function()
				assert.truthy(fails({ archive = "file://" .. path, cmd = "agent" }):match("tar not found: install it"))
			end)
			with_path(toolbox({ "rm", "mkdir", "mv", "chmod", "curl", "tar", "gzip" }, true), function()
				assert.truthy(
					fails({ archive = "file://" .. path, sha256 = hash, cmd = "agent" }):match(
						"sha256sum and shasum not found"
					)
				)
			end)
			-- a hashing tool that fails
			local broken = toolbox({ "rm", "mkdir", "mv", "chmod", "curl", "tar", "gzip" }, true)
			script(broken, "sha256sum", "echo broken >&2; exit 1")
			with_path(broken, function()
				assert.truthy(
					fails({ archive = "file://" .. path, sha256 = hash, cmd = "agent" }):match("cannot hash .*: broken")
				)
			end)
			-- shasum when there is no sha256sum (a fake one here, so both systems take this path)
			local only_shasum = toolbox({ "rm", "mkdir", "mv", "chmod", "curl", "tar", "gzip" }, true)
			local own = scratch()
			script(only_shasum, "shasum", ('[ "$1 $2" = "-a 256" ] && echo "%s  $3"'):format(hash))
			with_path(only_shasum, function()
				local launch = assert(registry.resolve("f", {
					registry = binary("f", { archive = "file://" .. path, sha256 = hash, cmd = "agent" }),
					platform = "test-os",
					cache_dir = own,
				}))
				assert.are.equal(own .. "/agents/f/1.0.0/test-os/agent", launch.command[1])
			end)
			-- a step that can't start at all
			local no_rm = toolbox({ "mkdir", "mv", "chmod", "curl", "tar", "gzip" })
			with_path(no_rm, function()
				assert.truthy(
					fails({ archive = "file://" .. path, cmd = "agent" }):match("cannot start rm: not found on PATH")
				)
			end)
		end)

		it("picks the musl build on musl, and has no binary when there is none", function()
			local glibc = archive(scratch(), "raw", { x = "#!/bin/sh\necho glibc\n" })
			local musl = archive(scratch(), "raw", { x = "#!/bin/sh\necho musl\n" })
			local reg = fake_registry({
				agent("m", {
					binary = {
						["linux-x86_64"] = { archive = "file://" .. glibc, cmd = "agent" },
						["linux-x86_64-musl"] = { archive = "file://" .. musl, cmd = "agent" },
					},
				}),
				agent("g", { binary = { ["linux-x86_64"] = { archive = "file://" .. glibc, cmd = "agent" } } }),
			})
			local cache = scratch()
			with_path(tools, function()
				local platform = registry.platform("Linux", "x64", true)
				local launch = assert(registry.resolve("m", { registry = reg, platform = platform, cache_dir = cache }))
				assert.are.equal("musl\n", assert(process.run({ command = launch.command })).stdout)
				launch = assert(registry.resolve("m", { registry = reg, platform = "linux-x86_64", cache_dir = cache }))
				assert.are.equal("glibc\n", assert(process.run({ command = launch.command })).stdout)
				local _, err = registry.resolve("g", { registry = reg, platform = platform, cache_dir = cache })
				assert.are.equal("cannot start g (G): no binary for linux-x86_64-musl", err)
			end)
		end)

		it("falls back from a missing binary to npx", function()
			local bin = toolbox({})
			script(bin, "npx")
			local reg = fake_registry({
				agent("fb", {
					binary = { ["other-os"] = { archive = "file:///nothing", cmd = "agent" } },
					npx = { package = "fb@1.0.0" },
				}),
			})
			with_path(bin, function()
				local launch = assert(registry.resolve("fb", { registry = reg, platform = "test-os" }))
				assert.are.same({ "npx", "-y", "fb@1.0.0" }, launch.command)
			end)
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
			assert.has_error(function()
				acp.spawn({})
			end, "acp.spawn needs a command or an agent")
			assert.are.equal(registry.resolve, acp.resolve)
		end)
	end)
end)
