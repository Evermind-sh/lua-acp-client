-- Packs the rock from the build: the source tarball the release puts on GitHub, and the rockspec that points at it.
--
--   luajit tools/pack.lua [<version>] [--url <tarball url>]
--
-- Writes dist/rock/lua-acp-client-<version>.tar.gz and dist/rock/lua-acp-client-<version>-1.rockspec. The version
-- defaults to packages/acp/package.json's, which Nx Release writes. The tarball holds compiled Lua (users need no Teal
-- compiler), each module's Teal source beside it (so a Teal project type-checks against the rock), the example,
-- README and LICENSE. The rockspec names the tarball's GitHub release URL and its MD5, so what luarocks.org serves is
-- exactly what the release tested; `--url` points it elsewhere (tools/smoke.sh uses a file:// URL).
local OWNER_REPO = "Evermind-sh/lua-acp-client"
local ROCK = "lua-acp-client"
local SRC = "packages/acp/src"
local BUILT = "dist/packages/acp/src"

local function sh(command)
	local ok = os.execute(command)
	assert(ok == true or ok == 0, "failed: " .. command)
end

local function capture(command)
	local p = assert(io.popen(command))
	local text = p:read("*a")
	p:close()
	return text
end

local function read(path)
	local f = assert(io.open(path, "rb"))
	local text = f:read("*a")
	f:close()
	return text
end

local function write(path, text)
	local f = assert(io.open(path, "wb"))
	f:write(text)
	f:close()
end

local version, url
local i = 1
while i <= #arg do
	if arg[i] == "--url" then
		url = assert(arg[i + 1], "--url needs a value")
		i = i + 1
	else
		version = arg[i]
	end
	i = i + 1
end
version = version or read("packages/acp/package.json"):match('"version"%s*:%s*"([^"]+)"')
assert(version and version:match("^%d+%.%d+%.%d+[%w%.%-]*$"), "not a version: " .. tostring(version))
-- LuaRocks versions are numbers and dots; a prerelease like 1.0.0-rc.1 becomes 1.0.0rc1
local rock_version = version:gsub("%-", ""):gsub("(%a+)%.(%d+)", "%1%2")
local name = ROCK .. "-" .. version
local out = "dist/rock"
local stage = out .. "/" .. name
sh(("rm -rf %q && mkdir -p %q/examples"):format(out, stage))

-- every compiled module, and the Teal source each came from
local modules, sources = {}, {}
for file in capture(("cd %q && find acp -name '*.lua' | sort"):format(BUILT)):gmatch("[^\n]+") do
	local module = file:gsub("%.lua$", ""):gsub("/init$", ""):gsub("/", ".")
	modules[#modules + 1] = { module = module, file = "lua/" .. file }
	local tl = file:gsub("%.lua$", ".tl")
	sh(("mkdir -p %q && cp %q %q && cp %q %q"):format(
		(stage .. "/lua/" .. file):match("^(.*)/"), BUILT .. "/" .. file, stage .. "/lua/" .. file,
		SRC .. "/" .. tl, stage .. "/lua/" .. tl))
	sources[#sources + 1] = { key = file:gsub("%.lua$", "_tl"):gsub("/", "."), file = "lua/" .. tl }
end
assert(#modules > 0, BUILT .. " has no modules: build first")

-- the version acp.VERSION reports
local client = stage .. "/lua/acp/client.lua"
local text, n = read(client):gsub('client%.VERSION = "scm"', ('client.VERSION = %q'):format(version))
assert(n == 1, "acp/client.lua no longer sets client.VERSION")
write(client, text)
sh(("cp examples/*.lua %q/examples/ && cp README.md LICENSE %q/"):format(stage, stage))

-- COPYFILE_DISABLE keeps macOS's tar from adding ._ files
local tarball = name .. ".tar.gz"
sh(("cd %q && COPYFILE_DISABLE=1 tar -czf %q %q"):format(out, tarball, name))
local md5 = capture(("(md5 -q %q || md5sum %q) 2>/dev/null"):format(out .. "/" .. tarball, out .. "/" .. tarball))
	:match("%x+")
assert(md5 and #md5 == 32, "cannot hash the tarball")

local lines = {}
local function add(line)
	lines[#lines + 1] = line
end
add('rockspec_format = "3.0"')
add(('package = "%s"'):format(ROCK))
add(('version = "%s-1"'):format(rock_version))
add("source = {")
add(('\turl = "%s",'):format(url or ("https://github.com/%s/releases/download/v%s/%s"):format(OWNER_REPO, version, tarball)))
add(('\tmd5 = "%s",'):format(md5))
add(('\tdir = "%s",'):format(name))
add("}")
add("description = {")
add('\tsummary = "An Agent Client Protocol (ACP) client for LuaJIT",')
add("\tdetailed = [[")
add("Starts a coding agent that speaks the Agent Client Protocol over stdio, sets up sessions, sends prompts and")
add("streams the replies, and answers the agent's permission requests and MCP-over-ACP tool calls from one event loop")
add("the host drives. Pure LuaJIT: child processes through the FFI, no C to compile, no dependencies.")
add("]],")
add(('\thomepage = "https://github.com/%s",'):format(OWNER_REPO))
add(('\tissues_url = "https://github.com/%s/issues",'):format(OWNER_REPO))
add('\tlicense = "MIT",')
add('\tlabels = { "acp", "agent", "ai", "json-rpc", "mcp", "luajit", "teal" },')
add("}")
add('dependencies = { "lua >= 5.1" }')
add("build = {")
add('\ttype = "builtin",')
add("\tmodules = {")
for _, m in ipairs(modules) do
	add(('\t\t["%s"] = "%s",'):format(m.module, m.file))
end
add("\t},")
add("\tinstall = {")
add("\t\t-- each module's Teal source beside its Lua, for Teal projects: the key's last part names no file, the")
add("\t\t-- source's own name is kept")
add("\t\tlua = {")
for _, s in ipairs(sources) do
	add(('\t\t\t["%s"] = "%s",'):format(s.key, s.file))
end
add("\t\t},")
add("\t},")
add('\tcopy_directories = { "examples" },')
add("}")
local rockspec = ("%s/%s-%s-1.rockspec"):format(out, ROCK, rock_version)
write(rockspec, table.concat(lines, "\n") .. "\n")
sh(("rm -rf %q"):format(stage))
print(rockspec)
print(out .. "/" .. tarball)
