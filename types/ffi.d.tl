-- LuaJIT's FFI library (https://luajit.org/ext_ffi_api.html), only the parts acp.process uses. C functions and cdata
-- values are loosely typed: the module checks what they return.
local record CData
	metamethod __index: function(CData, any): any
	metamethod __newindex: function(CData, any, any)
	metamethod __add: function(CData, integer): CData
end

local record ffi
	type CData = CData

	os: string
	arch: string
	C: {string: function(...: any): any}
	cdef: function(declarations: string)
	new: function(ct: string, ...: any): CData
	cast: function(ct: string, value: any): CData
	string: function(ptr: any, len?: integer): string
	errno: function(value?: integer): integer
	abi: function(param: string): boolean
end

return ffi
