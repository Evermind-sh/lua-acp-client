-- Fails unless the unit specs cover every executable line of a package's Teal sources.
--
--   luajit tools/coverage.lua <package folder>        (after tools/test.sh <package folder> --coverage)
--
-- Checks every compiled module under dist/<package>/src/, including modules no spec loads. tl keeps line numbers, so
-- a missed line is reported against its .tl source. A file the unit specs can't reach would be listed with the reason
-- in <package>/coverage.lua (there is none today, and adding one needs a good reason):
--
--   return { exclude = { ["src/acp/example.tl"] = "why no spec can run it, and what covers it instead" } }
package.path = "lua_modules/share/lua/5.1/?.lua;lua_modules/share/lua/5.1/?/init.lua;" .. package.path
package.cpath = "lua_modules/lib/lua/5.1/?.so;" .. package.cpath

local root = assert(arg[1], "usage: luajit tools/coverage.lua <package folder>"):gsub("/$", "")
local prefix = "dist/" .. root .. "/src/"
local dir = "dist/coverage/" .. root

local function escape(s)
	return (s:gsub("[%^%$%(%)%%%.%[%]%*%+%-%?]", "%%%0"))
end

local excluded = {}
local listed = io.open(root .. "/coverage.lua")
if listed then
	listed:close()
	for path, reason in pairs(assert(loadfile(root .. "/coverage.lua"))().exclude or {}) do
		assert(type(reason) == "string" and reason ~= "", root .. "/coverage.lua: " .. path .. " needs a reason")
		local f = io.open(root .. "/" .. path)
		assert(f, root .. "/coverage.lua: " .. path .. " does not exist")
		f:close()
		excluded["dist/" .. root .. "/" .. path:gsub("%.tl$", ".lua")] = true
	end
end

local reporter = require("luacov.reporter")
local Check = setmetatable({}, reporter.ReporterBase)
Check.__index = Check
local missed, files, total_hit, total_miss = {}, {}, 0, 0

function Check:on_file_error(filename, kind, message)
	error(("%s: %s error: %s"):format(filename, kind, message))
end

function Check:on_mis_line(filename, lineno)
	missed[filename] = missed[filename] or {}
	table.insert(missed[filename], lineno)
end

function Check:on_end_file(filename, hits, miss)
	files[#files + 1] = { name = filename, hits = hits, miss = miss }
	total_hit, total_miss = total_hit + hits, total_miss + miss
end

local conf = require("luacov.runner").load_config({
	statsfile = dir .. "/luacov.stats.out",
	reportfile = dir .. "/luacov.report.out",
	include = { "^" .. escape(prefix) },
	includeuntestedfiles = { prefix },
})
local check = assert(Check:new(conf))
local kept = {}
for _, f in ipairs(check:files()) do
	if not excluded[f] then
		kept[#kept + 1] = f
	end
end
check._files = kept
check:run()

local function source(filename)
	return root .. "/" .. filename:sub(#("dist/" .. root .. "/") + 1):gsub("%.lua$", ".tl")
end

local bad = 0
for _, f in ipairs(files) do
	if f.miss > 0 then
		bad = bad + 1
		io.stderr:write(("%s: %d of %d lines missed: %s\n"):format(
			source(f.name), f.miss, f.hits + f.miss, table.concat(missed[f.name], ", ")))
	end
end
local total = total_hit + total_miss
print(("%s: %.2f%% line coverage (%d of %d lines, %d files)"):format(
	root, total == 0 and 100 or total_hit / total * 100, total_hit, total, #files))
if bad > 0 then
	io.stderr:write(("%d of %d files are under 100%% coverage\n"):format(bad, #files))
	os.exit(1)
end
