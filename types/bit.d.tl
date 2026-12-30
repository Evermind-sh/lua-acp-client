-- LuaJIT's bit library (https://bitop.luajit.org/api.html), only the functions acp uses.
local record bit
	bor: function(...: integer): integer
	band: function(...: integer): integer
end

return bit
