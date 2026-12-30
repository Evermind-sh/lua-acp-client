-- luassert, the assertion library busted bundles (https://lunarmodules.github.io/luassert/). Only the forms the specs
-- use; add more as they are needed.
local interface Compare
	equal: function(expected: any, actual: any, ...: any)
	same: function(expected: any, actual: any, ...: any)
	near: function(expected: number, actual: number, tolerance: number, ...: any)
	truthy: function(value: any, ...: any)
	falsy: function(value: any, ...: any)
end

local interface Is
	is_true: function(value: any, ...: any)
	is_false: function(value: any, ...: any)
	is_nil: function(value: any, ...: any)
	is_not_nil: function(value: any, ...: any)
	is_table: function(value: any, ...: any)
	is_number: function(value: any, ...: any)
	is_string: function(value: any, ...: any)
	is_function: function(value: any, ...: any)
end

local record Luassert
	is Compare, Is
	are: Compare
	are_not: Compare
	is_not: Compare
	has_error: function(fn: function, err?: any, ...: any)
	has_no_error: function(fn: function, ...: any)
	error_matches: function(fn: function, pattern: string, init?: integer, plain?: boolean, ...: any)
	matches: function(pattern: string, actual: string, ...: any)
	metamethod __call: function<T>(self: Luassert, value: T, ...: any): T
end

local assert: Luassert
return assert
