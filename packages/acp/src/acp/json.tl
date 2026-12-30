-- JSON for the wire: a reader and writer that keep the distinctions a Lua table loses. `null` decodes to `json.null`
-- (so a null is not an absent key), an empty array decodes to a table `json.array` marked (so it encodes back as
-- `[]`), and an empty object to a plain table (which encodes as `{}`).
local record Null
	metamethod __tostring: function(Null): string
end

local record json
	type Null = Null

	-- The value JSON's `null` decodes to and `json.encode` writes as `null`. Compare with `==`.
	null: Null
end

local null_mt: metatable<Null> = {
	__tostring = function(): string
		return "json.null"
	end,
}
json.null = setmetatable({} as Null, null_mt)

local ESCAPES: {string: string} = {
	['"'] = '"',
	["\\"] = "\\",
	["/"] = "/",
	b = "\b",
	f = "\f",
	n = "\n",
	r = "\r",
	t = "\t",
}

-- Tables marked as arrays or objects. Weak keys, so a mark never keeps a table alive.
local ARRAYS = setmetatable({}, { __mode = "k" }) as {any: boolean}
local OBJECTS = setmetatable({}, { __mode = "k" }) as {any: boolean}

-- `value`, which `json.encode` writes as an array (an empty one as `[]`). Generic, so it keeps its element type.
function json.array<T>(value: {T}): {T}
	ARRAYS[value as any] = true
	return value
end

-- `value`, which `json.encode` writes as an object (an empty one as `{}`, the default for an empty table anyway).
function json.object<K, V>(value: {K: V}): {K: V}
	OBJECTS[value as any] = true
	return value
end

-- Whether `value` is a table `json.encode` writes as an array: it was marked, or it has a [1] and no object mark.
function json.is_array(value: any): boolean
	if not value is table then
		return false
	end
	return ARRAYS[value] or ((value as {any})[1] ~= nil and not OBJECTS[value])
end

-- The UTF-8 bytes of a code point.
local function utf8_char(code: integer): string
	if code < 0x80 then
		return string.char(code)
	elseif code < 0x800 then
		return string.char(0xC0 + math.floor(code / 0x40), 0x80 + code % 0x40)
	elseif code < 0x10000 then
		return string.char(0xE0 + math.floor(code / 0x1000), 0x80 + math.floor(code / 0x40) % 0x40, 0x80 + code % 0x40)
	end
	return string.char(
		0xF0 + math.floor(code / 0x40000),
		0x80 + math.floor(code / 0x1000) % 0x40,
		0x80 + math.floor(code / 0x40) % 0x40,
		0x80 + code % 0x40
	)
end

-- Decodes one JSON value. Raises `json: <what> at byte <n>` on malformed text; use `pcall` for text you don't trust.
function json.decode(text: string): any
	local pos = 1

	local function fail(what: string)
		error(("json: %s at byte %d"):format(what, pos), 0)
	end

	local function skip()
		pos = text:find("[^ \t\r\n]", pos) or #text + 1
	end

	local function hex4(at: integer): integer
		local digits = text:match("^%x%x%x%x", at)
		if not digits then
			pos = at - 2
			fail("bad \\u escape")
		end
		return math.floor(tonumber(digits, 16))
	end

	local function read_string(): string
		local parts: {string} = {}
		local start = pos
		pos = pos + 1
		while true do
			local stop = text:find('["\\]', pos)
			if not stop then
				pos = start
				fail("unterminated string")
			end
			parts[#parts + 1] = text:sub(pos, stop - 1)
			if text:sub(stop, stop) == '"' then
				pos = stop + 1
				return table.concat(parts)
			end
			local escape = text:sub(stop + 1, stop + 1)
			if escape == "u" then
				local code = hex4(stop + 2)
				pos = stop + 6
				-- a pair only with a low surrogate after it; any other escape is read on its own
				if code >= 0xD800 and code < 0xDC00 and text:sub(pos, pos + 1) == "\\u" then
					local low = hex4(pos + 2)
					if low >= 0xDC00 and low < 0xE000 then
						code = 0x10000 + (code - 0xD800) * 0x400 + (low - 0xDC00)
						pos = pos + 6
					end
				end
				parts[#parts + 1] = utf8_char(code)
			else
				local char = ESCAPES[escape]
				if not char then
					pos = stop
					fail("bad escape")
				end
				parts[#parts + 1] = char
				pos = stop + 2
			end
		end
	end

	local read_value: function(): any

	local function read_array(): {any}
		local list: {any} = json.array({})
		pos = pos + 1
		skip()
		if text:sub(pos, pos) == "]" then
			pos = pos + 1
			return list
		end
		while true do
			list[#list + 1] = read_value()
			skip()
			local char = text:sub(pos, pos)
			if char ~= "]" and char ~= "," then
				fail("expected , or ]")
			end
			pos = pos + 1
			if char == "]" then
				return list
			end
		end
	end

	local function read_object(): {string: any}
		local object: {string: any} = {}
		pos = pos + 1
		skip()
		if text:sub(pos, pos) == "}" then
			pos = pos + 1
			return object
		end
		while true do
			skip()
			if text:sub(pos, pos) ~= '"' then
				fail("expected a key")
			end
			local key = read_string()
			skip()
			if text:sub(pos, pos) ~= ":" then
				fail("expected :")
			end
			pos = pos + 1
			object[key] = read_value()
			skip()
			local char = text:sub(pos, pos)
			if char ~= "}" and char ~= "," then
				fail("expected , or }")
			end
			pos = pos + 1
			if char == "}" then
				return object
			end
		end
	end

	local LITERALS: {string: any} = { ["true"] = true, ["false"] = false, ["null"] = json.null }

	read_value = function(): any
		skip()
		local char = text:sub(pos, pos)
		if char == "{" then
			return read_object()
		elseif char == "[" then
			return read_array()
		elseif char == '"' then
			return read_string()
		end
		local number = text:match("^-?%d+%.?%d*[eE]?[-+]?%d*", pos)
		if number then
			-- the pattern also takes "1-2", "1e" or "1.", which are no number: fail rather than read nil
			local n = tonumber(number)
			if not n then
				fail("bad number")
			end
			pos = pos + #number
			return n
		end
		for word, literal in pairs(LITERALS) do
			if text:sub(pos, pos + #word - 1) == word then
				pos = pos + #word
				return literal
			end
		end
		fail("unexpected character")
	end

	local value = read_value()
	skip()
	if pos <= #text then
		fail("trailing data")
	end
	return value
end

local NAMED: {string: string} = { ['"'] = '\\"', ["\\"] = "\\\\", ["\n"] = "\\n", ["\r"] = "\\r", ["\t"] = "\\t" }

local function escape(char: string): string
	return NAMED[char] or ("\\u%04x"):format(char:byte())
end

local function encode_string(s: string): string
	return '"' .. s:gsub('[%c"\\]', escape) .. '"'
end

-- An integer within a double's exact range as digits; any other number with the fewest digits that read back the same.
local function encode_number(n: number): string
	if n ~= n or n == math.huge or n == -math.huge then
		error("json: cannot encode " .. tostring(n), 0)
	end
	if n == math.floor(n) and math.abs(n) < 2 ^ 53 then
		return ("%d"):format(n)
	end
	local short = ("%.14g"):format(n)
	if tonumber(short) == n then
		return short
	end
	return ("%.17g"):format(n)
end

local encode_value: function(value: any, out: {string})

encode_value = function(value: any, out: {string})
	if value is string then
		out[#out + 1] = encode_string(value)
	elseif value is number then
		out[#out + 1] = encode_number(value)
	elseif value is boolean then
		out[#out + 1] = tostring(value)
	elseif value == json.null then
		out[#out + 1] = "null"
	elseif value is {any: any} then
		if json.is_array(value) then
			out[#out + 1] = "["
			for i, item in ipairs(value as {any}) do
				if i > 1 then
					out[#out + 1] = ","
				end
				encode_value(item, out)
			end
			out[#out + 1] = "]"
			return
		end
		local keys: {string} = {}
		for key in pairs(value) do
			-- an object's keys are strings: another key would be looked up as its string and encode null
			if not key is string then
				error("json: cannot encode a " .. type(key) .. " key", 0)
			end
			keys[#keys + 1] = key as string
		end
		table.sort(keys)
		out[#out + 1] = "{"
		for i, key in ipairs(keys) do
			if i > 1 then
				out[#out + 1] = ","
			end
			out[#out + 1] = encode_string(key)
			out[#out + 1] = ":"
			encode_value(value[key], out)
		end
		out[#out + 1] = "}"
	else
		error("json: cannot encode a " .. type(value), 0)
	end
end

-- Encodes strings, finite numbers, booleans, `json.null` and tables on one line: a table with a [1] or an array mark is
-- an array, any other an object with its keys sorted, so the same value always gives the same text. A nil inside an
-- array ends it; write `json.null` for a null element. Raises on a value JSON cannot hold.
function json.encode(value: any): string
	local out: {string} = {}
	encode_value(value, out)
	return table.concat(out)
end

return json
