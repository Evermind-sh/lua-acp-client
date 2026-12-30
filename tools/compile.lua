-- Type-checks every Teal file under the given folders and writes the Lua beside them under dist/.
--
--   luajit tools/compile.lua [--check] <folder>...
--
-- packages/acp/src/acp/rpc.tl becomes dist/packages/acp/src/acp/rpc.lua. Run from the
-- repository root. Warnings count as errors. Files under a spec/ folder also see busted's globals. `--check` only
-- type-checks and writes nothing.
--
-- Modules resolve from types/ (global environments and declarations) and from each package's src/ folder, so
-- `require("acp.rpc")` finds packages/acp/src/acp/rpc.tl.
if jit then
	-- tl's own code makes LuaJIT record traces it throws away; type-checking is several times faster without the JIT
	jit.off()
end
package.path = "lua_modules/share/lua/5.1/?.lua;lua_modules/share/lua/5.1/?/init.lua;" .. package.path
local tl = require("tl")

local OUT = "dist/"

-- The one warning allowed: specs take luassert's richer `assert` with `local assert = require("luassert")`.
local function allowed(w, is_spec)
	return is_spec and w.tag == "redeclaration" and w.msg:find("'assert'", 1, true)
end

local function find(root)
	local out = {}
	local p = assert(io.popen(("find %q -name '*.tl' ! -name '*.d.tl' -type f | sort"):format(root)))
	for line in p:lines() do
		out[#out + 1] = line
	end
	p:close()
	return out
end

local made = {}

local function write(path, text)
	local dir = path:match("^(.*)/[^/]*$")
	if dir and not made[dir] then
		assert(os.execute(("mkdir -p %q"):format(dir)) == 0, "cannot create " .. dir)
		made[dir] = true
	end
	local f = assert(io.open(path, "wb"))
	f:write(text)
	f:close()
end

local function report(list, out)
	for _, e in ipairs(list) do
		out[#out + 1] = ("%s:%d:%d: %s"):format(e.filename, e.y or 0, e.x or 0, e.msg)
	end
end

local function new_env(predefined)
	return assert(tl.new_env({
		defaults = { gen_target = "5.1", gen_compat = "off" },
		predefined_modules = predefined,
	}))
end

local check_only = false
local roots = {}
for _, a in ipairs(arg) do
	if a == "--check" then
		check_only = true
	else
		roots[#roots + 1] = (a:gsub("/$", ""))
	end
end
assert(#roots > 0, "usage: luajit tools/compile.lua [--check] <folder>...")

local search = { "types/?.lua" }
local p = assert(io.popen("ls -d packages/*/src 2>/dev/null"))
for dir in p:lines() do
	search[#search + 1] = dir .. "/?.lua"
	search[#search + 1] = dir .. "/?/init.lua"
end
p:close()
tl.path = table.concat(search, ";")

-- One environment for sources and one for specs (with busted's globals), each checking a module once.
local envs = {}
local function env_for(is_spec)
	local key = is_spec and "spec" or "src"
	if not envs[key] then
		envs[key] = new_env(is_spec and { "busted" } or {})
	end
	return envs[key]
end

local failed = false
local count = 0
for _, root in ipairs(roots) do
	for _, file in ipairs(find(root)) do
		local is_spec = file:find("/spec/", 1, true) ~= nil
		local result, err = tl.check_file(file, env_for(is_spec))
		local errors = {}
		if not result then
			errors[1] = file .. ": " .. tostring(err)
		else
			report(result.syntax_errors or {}, errors)
			report(result.type_errors or {}, errors)
			local warnings = {}
			for _, w in ipairs(result.warnings or {}) do
				if w.filename == file and not allowed(w, is_spec) then
					warnings[#warnings + 1] = w
				end
			end
			report(warnings, errors)
		end
		if #errors > 0 then
			failed = true
			for _, line in ipairs(errors) do
				io.stderr:write(line, "\n")
			end
		elseif not check_only then
			local code, gen_err = tl.generate(result.ast, "5.1")
			if not code then
				failed = true
				io.stderr:write(file, ": ", tostring(gen_err), "\n")
			else
				write(OUT .. file:gsub("%.tl$", ".lua"), code)
			end
		end
		count = count + 1
	end
end
if failed then
	os.exit(1)
end
print(("%s %d Teal files"):format(check_only and "checked" or "compiled", count))
