local assert = require("luassert")
local json = require("acp.json")
local rpc = require("acp.rpc")

local type Connection = rpc.Connection
local type Error = rpc.Error
local type Incoming = rpc.Incoming

-- A connection whose sent messages and reported errors are kept.
local function connect(): Connection, {{string: any}}, {string}
	local sent: {{string: any}} = {}
	local errors: {string} = {}
	local connection = rpc.new({
		send = function(text: string)
			assert.are.equal("\n", text:sub(-1))
			sent[#sent + 1] = json.decode(text) as {string: any}
		end,
		on_error = function(message: string)
			errors[#errors + 1] = message
		end,
	})
	return connection, sent, errors
end

describe("rpc", function()
	it("numbers requests and gives each callback its own answer", function()
		local connection, sent = connect()
		local answers: {string: any} = {}
		local first = connection:request("a", { x = 1 }, function(result: any)
			answers.a = result
		end)
		local second = connection:request("b", nil, function(result: any, err: Error)
			answers.b = err
			assert.is_nil(result)
		end)
		assert.are.equal(1, first)
		assert.are.equal(2, second)
		assert.are.same({ jsonrpc = "2.0", id = 1, method = "a", params = { x = 1 } }, sent[1])
		assert.are.same({ jsonrpc = "2.0", id = 2, method = "b" }, sent[2])
		connection:feed('{"jsonrpc":"2.0","id":2,"error":{"code":-32602,"message":"bad","data":[1]}}\n')
		connection:feed('{"jsonrpc":"2.0","id":1,"result":{"ok":true}}\n')
		assert.are.same({ ok = true }, answers.a)
		assert.are.same({ code = -32602, message = "bad", data = { 1 } }, answers.b)
	end)

	it("reads an error object that isn't one as an internal error", function()
		local connection = connect()
		local got: Error
		connection:request("a", nil, function(_: any, err: Error)
			got = err
		end)
		connection:feed('{"jsonrpc":"2.0","id":1,"error":"broken"}\n')
		assert.are.same({ code = rpc.INTERNAL_ERROR, message = "error" }, got)
	end)

	it("passes a null result on as json.null", function()
		local connection = connect()
		local got: any
		connection:request("a", nil, function(result: any)
			got = result
		end)
		connection:feed('{"jsonrpc":"2.0","id":1,"result":null}\n')
		assert.are.equal(json.null, got)
	end)

	it("sends notifications", function()
		local connection, sent = connect()
		connection:notify("n", { a = 1 })
		connection:notify("m")
		assert.are.same(
			{ { jsonrpc = "2.0", method = "n", params = { a = 1 } }, { jsonrpc = "2.0", method = "m" } },
			sent
		)
	end)

	it("answers requests with what their handler returns", function()
		local connection, sent, errors = connect()
		connection:on_request("ok", function(params: any): any, Error
			return { echo = params }
		end)
		connection:on_request("nothing", function(): any, Error
			return nil
		end)
		connection:on_request("fails", function(): any, Error
			return nil, { code = 7, message = "no", data = "why" }
		end)
		connection:on_request("bare", function(): any, Error
			return nil, {} as Error
		end)
		connection:on_request("raises", function(): any, Error
			error("kaboom", 0)
		end)
		connection:feed('{"jsonrpc":"2.0","id":1,"method":"ok","params":[1]}\n')
		connection:feed('{"jsonrpc":"2.0","id":"two","method":"nothing"}\n')
		connection:feed('{"jsonrpc":"2.0","id":3,"method":"fails"}\n')
		connection:feed('{"jsonrpc":"2.0","id":4,"method":"bare"}\n')
		connection:feed('{"jsonrpc":"2.0","id":5,"method":"raises"}\n')
		connection:feed('{"jsonrpc":"2.0","id":6,"method":"unknown"}\n')
		assert.are.same({ jsonrpc = "2.0", id = 1, result = { echo = { 1 } } }, sent[1])
		assert.are.same({ jsonrpc = "2.0", id = "two", result = json.null }, sent[2])
		assert.are.same({ jsonrpc = "2.0", id = 3, error = { code = 7, message = "no", data = "why" } }, sent[3])
		assert.are.same({ jsonrpc = "2.0", id = 4, error = { code = rpc.INTERNAL_ERROR, message = "error" } }, sent[4])
		assert.are.same({ jsonrpc = "2.0", id = 5, error = { code = rpc.INTERNAL_ERROR, message = "kaboom" } }, sent[5])
		assert.are.same(
			{ jsonrpc = "2.0", id = 6, error = { code = rpc.METHOD_NOT_FOUND, message = "method not found: unknown" } },
			sent[6]
		)
		assert.are.same({ "the handler for raises raised: kaboom" }, errors)
	end)

	it("lets a handler answer later, once", function()
		local connection, sent = connect()
		local held: {Incoming} = {}
		connection:on_request("slow", function(_: any, request: Incoming): any, Error
			held[#held + 1] = request
			return rpc.later
		end)
		connection:feed('{"jsonrpc":"2.0","id":1,"method":"slow"}\n{"jsonrpc":"2.0","id":2,"method":"slow"}\n')
		assert.are.equal(0, #sent)
		held[1]:respond({ done = true })
		held[1]:respond({ done = false })
		held[2]:fail(9, "late")
		held[2]:fail(10, "later")
		assert.are.same({
			{ jsonrpc = "2.0", id = 1, result = { done = true } },
			{ jsonrpc = "2.0", id = 2, error = { code = 9, message = "late" } },
		}, sent)
	end)

	it("cancels a request the peer cancels: by its on_cancel, or with error -32800", function()
		local connection, sent = connect()
		local held: {Incoming} = {}
		connection:on_request("slow", function(_: any, request: Incoming): any, Error
			held[#held + 1] = request
			if #held == 2 then
				request.on_cancel = function(r: Incoming)
					r:respond({ outcome = "cancelled" })
				end
			end
			return rpc.later
		end)
		connection:feed('{"jsonrpc":"2.0","id":1,"method":"slow"}\n{"jsonrpc":"2.0","id":2,"method":"slow"}\n')
		connection:feed('{"jsonrpc":"2.0","method":"$/cancel_request","params":{"requestId":1}}\n')
		connection:feed('{"jsonrpc":"2.0","method":"$/cancel_request","params":{"requestId":2}}\n')
		-- unknown, answered or malformed: nothing happens
		connection:feed('{"jsonrpc":"2.0","method":"$/cancel_request","params":{"requestId":1}}\n')
		connection:feed('{"jsonrpc":"2.0","method":"$/cancel_request"}\n')
		assert.is_true(held[1].cancelled)
		assert.are.same({
			{ jsonrpc = "2.0", id = 1, error = { code = rpc.REQUEST_CANCELLED, message = "request cancelled" } },
			{ jsonrpc = "2.0", id = 2, result = { outcome = "cancelled" } },
		}, sent)
	end)

	it("asks the peer to cancel a pending request, and forgets ones given up on", function()
		local connection, sent, errors = connect()
		local id = connection:request("slow", nil, function()
			error("never called")
		end)
		connection:cancel(id)
		connection:cancel(99)
		assert.are.same({ jsonrpc = "2.0", method = "$/cancel_request", params = { requestId = 1 } }, sent[2])
		assert.are.equal(2, #sent)
		connection:forget(id)
		connection:forget(id)
		connection:feed('{"jsonrpc":"2.0","id":1,"result":{}}\n')
		assert.are.same({}, errors)
	end)

	it("calls notification handlers, and the catch-all for the rest", function()
		local connection, _, errors = connect()
		local got: {any} = {}
		connection:on_notification("n", function(params: any)
			got[#got + 1] = params
		end)
		connection:on_notification("bad", function()
			error("oops", 0)
		end)
		connection:feed('{"jsonrpc":"2.0","method":"n","params":{"a":1}}\n')
		connection:feed('{"jsonrpc":"2.0","method":"other"}\n')
		connection.unhandled = function(method: string, params: any)
			got[#got + 1] = { method, params }
		end
		connection:feed('{"jsonrpc":"2.0","method":"other","params":[2]}\n')
		connection:feed('{"jsonrpc":"2.0","method":"bad"}\n')
		assert.are.same({ { a = 1 }, { "other", { 2 } } }, got)
		assert.are.same({ "the handler for bad raised: oops" }, errors)
	end)

	it("joins lines split across reads, skips blank ones and takes CRLF", function()
		local connection = connect()
		local got: {any} = {}
		connection:on_notification("n", function(params: any)
			got[#got + 1] = params
		end)
		local line = '{"jsonrpc":"2.0","method":"n","params":"' .. string.rep("z", 100000) .. '"}\r\n'
		for i = 1, #line, 4096 do
			connection:feed(line:sub(i, i + 4095))
		end
		connection:feed("\n  \n\t\n")
		connection:feed('{"jsonrpc":"2.0","method":"n","params":1}\n{"jsonrpc":"2.0",')
		connection:feed('"method":"n","params":2}\n')
		assert.are.equal(3, #got)
		assert.are.equal(100000, #(got[1] as string))
		assert.are.same({ 1, 2 }, { got[2], got[3] })
	end)

	it("reports lines that aren't JSON-RPC and answers to no request, and carries on", function()
		local connection, sent, errors = connect()
		connection:feed("hello there\n[1]\n7\n{}\n")
		connection:feed('{"jsonrpc":"2.0","id":5,"result":1}\n')
		connection:feed('{"jsonrpc":"2.0","id":5}\n')
		connection:feed(string.rep("x", 300) .. "\n")
		assert.are.equal(0, #sent)
		assert.are.same({
			"not JSON (json: unexpected character at byte 1): hello there",
			"not a JSON-RPC message: [1]",
			"not a JSON-RPC message: 7",
			"not a JSON-RPC message: {}",
			'a response to no request: {"jsonrpc":"2.0","id":5,"result":1}',
			'not a JSON-RPC message: {"jsonrpc":"2.0","id":5}',
			"not JSON (json: unexpected character at byte 1): " .. string.rep("x", 200) .. "...",
		}, errors)
	end)

	it("works without an on_error", function()
		local connection = rpc.new({ send = function() end })
		connection:feed("junk\n")
		assert.has_error(function()
			rpc.new({} as rpc.ConnectionOptions)
		end, "rpc.new needs a send function")
	end)

	it("fails every pending request when it closes, and sends nothing after", function()
		local connection, sent = connect()
		local got: {string} = {}
		for _, method in ipairs({ "a", "b" }) do
			connection:request(method, nil, function(_: any, err: Error)
				got[#got + 1] = method .. ": " .. err.message
			end)
		end
		connection:close("gone")
		connection:close("again")
		assert.are.same({ "a: gone", "b: gone" }, got)
		connection:request("c", nil, function(_: any, err: Error)
			got[#got + 1] = "c: " .. err.message
		end)
		connection:notify("n")
		assert.are.equal("c: gone", got[3])
		assert.are.equal(2, #sent)
	end)
end)
