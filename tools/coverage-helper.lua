-- busted helper that starts LuaCov for tools/test.sh --coverage: -Xhelper <stats file>,<include pattern>.
local stats, include = arg[1], arg[2]
assert(stats and include, "usage: --helper=tools/coverage-helper.lua -Xhelper <stats file>,<include pattern>")
require("luacov.runner").init({ statsfile = stats, include = { include } })
