local assert = require("luassert")
local json = require("acp.json")

local function decode_error(text: string): string
	local ok, err = pcall(json.decode, text)
	assert.is_false(ok)
	return tostring(err)
end

local function encode_error(value: any): string
	local ok, err = pcall(json.encode, value)
	assert.is_false(ok)
	return tostring(err)
end

describe("json.decode", function()
	it("decodes objects, arrays and literals", function()
		assert.are.same(
			{ a = { 1, 2.5, -3e2 }, b = true, c = false, d = {}, e = {}, f = json.null },
			json.decode(' { "a" : [1, 2.5, -3e2], "b": true, "c": false, "d": {}, "e": [ ], "f": null } ')
		)
	end)

	it("keeps null apart from an absent key, and an empty array apart from an empty object", function()
		local value = json.decode('{"n": null, "a": [], "o": {}, "list": [1, null, 3]}') as {string: any}
		assert.are.equal(json.null, value.n)
		assert.is_nil(value.missing)
		assert.is_true(json.is_array(value.a))
		assert.is_false(json.is_array(value.o))
		assert.are.equal(3, #(value.list as {any}))
		assert.are.equal('{"a":[],"list":[1,null,3],"n":null,"o":{}}', json.encode(value))
		assert.are.equal("json.null", tostring(json.null))
	end)

	it("decodes escapes", function()
		assert.are.equal('q"b\\s/\b\f\n\r\t', json.decode('"q\\"b\\\\s\\/\\b\\f\\n\\r\\t"'))
	end)

	it("decodes \\u escapes of one to four UTF-8 bytes and surrogate pairs", function()
		assert.are.equal("A\xC3\xA9\xE2\x82\xAC\xF0\x9F\x98\x80", json.decode('"\\u0041\\u00e9\\u20AC\\ud83d\\ude00"'))
		-- a high surrogate with no low one after it keeps the next escape as its own character
		assert.are.equal("\xED\xA0\xBDA", json.decode('"\\ud83d\\u0041"'))
	end)

	it("reports where the text is malformed", function()
		assert.are.equal("json: unterminated string at byte 1", decode_error('"abc'))
		assert.are.equal("json: bad \\u escape at byte 2", decode_error('"\\u12"'))
		assert.are.equal("json: bad escape at byte 2", decode_error('"\\x"'))
		assert.are.equal("json: expected , or ] at byte 4", decode_error("[1 2]"))
		assert.are.equal("json: expected a key at byte 2", decode_error("{1:2}"))
		assert.are.equal("json: expected : at byte 6", decode_error('{"a" 2}'))
		assert.are.equal("json: expected , or } at byte 8", decode_error('{"a": 1]'))
		assert.are.equal("json: unexpected character at byte 1", decode_error("nope"))
		assert.are.equal("json: trailing data at byte 3", decode_error("1 2"))
		assert.are.equal("json: bad number at byte 2", decode_error("[1-2]"))
		assert.are.equal("json: bad number at byte 1", decode_error("1e"))
	end)

	it("decodes a long string quickly", function()
		local text = string.rep("x", 5 * 1024 * 1024)
		assert.are.equal(#text, #(json.decode('"' .. text .. '"') as string))
	end)
end)

describe("json.encode", function()
	it("writes a list as an array, and an empty one as [] only when it is marked", function()
		assert.are.equal("{}", json.encode({}))
		assert.are.equal("[]", json.encode(json.array({})))
		assert.are.equal("[1,2]", json.encode(json.array({ 1, 2 })))
		local a: {string} = json.array({})
		assert.are.equal(0, #a)
	end)

	it("writes a table marked as an object as one", function()
		assert.are.equal("{}", json.encode(json.object({})))
		assert.is_false(json.is_array(json.object({ "a" })))
		assert.is_false(json.is_array("text"))
	end)

	it("encodes objects with sorted keys, arrays, numbers, booleans and null", function()
		assert.are.equal(
			'{"a":[1,0.5,-2],"b":{"x":true,"y":false},"n":null,"z":"hi"}',
			json.encode({ z = "hi", b = { y = false, x = true }, a = { 1, 0.5, -2 }, n = json.null })
		)
	end)

	it("writes integers as digits and other numbers so they read back the same", function()
		assert.are.equal("9007199254740991", json.encode(2 ^ 53 - 1))
		assert.are.equal("0.1", json.encode(0.1))
		assert.are.equal(1 / 3, json.decode(json.encode(1 / 3)))
		assert.are.equal("1e+300", json.encode(1e300))
	end)

	it("escapes quotes, backslashes and control characters", function()
		assert.are.equal('"a\\"b\\\\c\\nd\\te\\u0001"', json.encode('a"b\\c\nd\te\1'))
		assert.are.equal('"a\\rb\\u001f"', json.encode("a\rb\31"))
	end)

	it("round-trips its own output", function()
		local value = { name = "a \"line\"", ids = { 3, 1, 4 }, nested = { ok = true } }
		assert.are.same(value, json.decode(json.encode(value)))
	end)

	it("refuses values JSON cannot hold", function()
		assert.matches("^json: cannot encode %-?nan$", encode_error(0 / 0))
		assert.are.equal("json: cannot encode inf", encode_error(math.huge))
		assert.are.equal("json: cannot encode a boolean key", encode_error({ [true] = 1 }))
		assert.are.equal("json: cannot encode a function", encode_error(print))
	end)
end)
