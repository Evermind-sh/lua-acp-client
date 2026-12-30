local assert = require("luassert")
local acp = require("acp")
local json = require("acp.json")
local mcp = require("acp.mcp")

local type McpContext = acp.client.McpContext

local function calculator(): mcp.Server
	return mcp.server({
		name = "calc",
		version = "1.2.3",
		instructions = "Use add to add.",
		tools = {
			{
				name = "add",
				title = "Add",
				description = "Adds x and y",
				input_schema = {
					type = "object",
					properties = { x = { type = "number" }, y = { type = "number" } },
					required = { "x", "y" },
				},
				annotations = { readOnlyHint = true },
				handler = function(arguments: {string: any}): any
					return tostring((arguments.x as number) + (arguments.y as number))
				end,
			},
			{
				name = "table",
				handler = function(): any
					return { content = json.array({}), structuredContent = { ok = true } }
				end,
			},
			{
				name = "silent",
				handler = function(): any
					return nil
				end,
			},
			{
				name = "broken",
				handler = function(): any
					error("no luck", 0)
				end,
			},
			{
				name = "slow",
				handler = function(): any
					return acp.later
				end,
			},
		},
	})
end

-- Lines in, lines out: what `serve` reads and writes.
local record Pipe is mcp.Input, mcp.Output
	lines: {string}
	out: {string}
	flushed: integer
	read: function(self, format: string): string
	write: function(self, text: string): mcp.Output
	flush: function(self)
end

local function pipe(lines: {string}): Pipe
	local p: Pipe = { lines = lines, out = {}, flushed = 0 }
	p.read = function(self: Pipe): string
		return table.remove(self.lines, 1)
	end
	p.write = function(self: Pipe, text: string): mcp.Output
		self.out[#self.out + 1] = text
		return self
	end
	p.flush = function(self: Pipe)
		self.flushed = self.flushed + 1
	end
	return p
end

describe("mcp", function()
	it("answers server/discover with its versions, capabilities and identity", function()
		local result = calculator():handle("server/discover", { _meta = {} }) as {string: any}
		assert.are.equal(
			'{"_meta":{"io.modelcontextprotocol/serverInfo":{"name":"calc","version":"1.2.3"}},"cacheScope":"private",'
				.. '"capabilities":{"tools":{}},"instructions":"Use add to add.","resultType":"complete",'
				.. '"supportedVersions":["2026-07-28","2025-11-25","2025-06-18"],"ttlMs":0}',
			json.encode(result)
		)
	end)

	it("answers the older initialize with the version asked for, or its newest older one", function()
		local server = calculator()
		local old = server:handle("initialize", { protocolVersion = "2025-06-18" }) as {string: any}
		assert.are.equal("2025-06-18", old.protocolVersion)
		assert.are.same({ name = "calc", version = "1.2.3" }, old.serverInfo)
		local unknown = server:handle("initialize", { protocolVersion = "1999-01-01" }) as {string: any}
		assert.are.equal("2025-11-25", unknown.protocolVersion)
		assert.are.equal("2025-11-25", (server:handle("initialize", nil) as {string: any}).protocolVersion)
		assert.are.equal("{}", json.encode((server:handle("ping", nil))))
		assert.is_nil(server:handle("notifications/initialized", nil))
	end)

	it("lists its tools", function()
		local result = calculator():handle("tools/list", {}) as {string: any}
		local tools = result.tools as {{string: any}}
		assert.are.equal(5, #tools)
		assert.are.same({
			name = "add",
			title = "Add",
			description = "Adds x and y",
			inputSchema = {
				type = "object",
				properties = { x = { type = "number" }, y = { type = "number" } },
				required = { "x", "y" },
			},
			annotations = { readOnlyHint = true },
		}, tools[1])
		assert.are.equal('{"properties":{},"type":"object"}', json.encode(tools[2].inputSchema))
		assert.are.equal("complete", result.resultType)
	end)

	it("calls a tool and wraps what it returns as a CallToolResult", function()
		local server = calculator()
		assert.are.equal(
			'{"content":[{"text":"5","type":"text"}],"resultType":"complete"}',
			json.encode((server:handle("tools/call", { name = "add", arguments = { x = 2, y = 3 } })))
		)
		assert.are.equal(
			'{"content":[],"resultType":"complete","structuredContent":{"ok":true}}',
			json.encode((server:handle("tools/call", { name = "table" })))
		)
		assert.are.equal(
			'{"content":[],"resultType":"complete"}',
			json.encode((server:handle("tools/call", { name = "silent", arguments = "junk" })))
		)
		assert.are.equal(
			'{"content":[{"text":"no luck","type":"text"}],"isError":true,"resultType":"complete"}',
			json.encode((server:handle("tools/call", { name = "broken" })))
		)
		assert.are.equal(acp.later, server:handle("tools/call", { name = "slow" }, {} as McpContext))
	end)

	it("refuses an unknown tool and an unknown method", function()
		local server = calculator()
		local result, err = server:handle("tools/call", { name = "nope" })
		assert.is_nil(result)
		assert.are.same({ code = -32602, message = "Unknown tool: nope" }, err)
		local _, call_err = server:handle("tools/call", "junk")
		assert.are.equal("Unknown tool: nil", call_err.message)
		local _, method_err = server:handle("resources/list", {})
		assert.are.same({ code = -32601, message = "method not found: resources/list" }, method_err)
	end)

	it("refuses a server without a name, a tool without a handler and two tools of one name", function()
		assert.has_error(function()
			mcp.server({} as mcp.ServerOptions)
		end, "mcp.server needs a name")
		assert.has_error(function()
			mcp.server({ name = "x", tools = { { name = "t" } as mcp.Tool } })
		end, "each tool needs a name and a handler")
		local function noop(): any
			return nil
		end
		assert.has_error(function()
			mcp.server({ name = "x", tools = { { name = "t", handler = noop }, { name = "t", handler = noop } } })
		end, "two tools are named t")
		local bare = mcp.server({ name = "bare" })
		assert.are.equal(
			"0.0.0",
			((bare:handle("initialize", {}) as {string: any}).serverInfo as {string: any}).version
		)
		assert.are.equal(0, #((bare:handle("tools/list", {}) as {string: any}).tools as {any}))
	end)

	it("serves stdio: one message per line each way", function()
		local p = pipe({
			'{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18"}}',
			'{"jsonrpc":"2.0","method":"notifications/initialized"}',
			'{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"add","arguments":{"x":1,"y":1}}}',
			'{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"slow"}}',
			'{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"nope"}}',
			'{"jsonrpc":"2.0","id":5,"method":"resources/list"}',
		})
		calculator():serve(p, p)
		local answers: {{string: any}} = {}
		for _, line in ipairs(p.out) do
			answers[#answers + 1] = json.decode(line) as {string: any}
		end
		assert.are.equal(5, #answers)
		assert.are.equal(5, p.flushed)
		assert.are.equal("2025-06-18", (answers[1].result as {string: any}).protocolVersion)
		assert.are.equal(
			'{"content":[{"text":"2","type":"text"}],"resultType":"complete"}',
			json.encode(answers[2].result)
		)
		assert.are.same({ code = -32603, message = "a tool answered later, which stdio can't" }, answers[3].error)
		assert.are.same({ code = -32602, message = "Unknown tool: nope" }, answers[4].error)
		assert.are.equal(-32601, (answers[5].error as {string: any}).code)
	end)

	it("serves a real stdio client through a child process", function()
		local p = assert(acp.process.spawn({
			command = { "luajit", "-e", [[
				local mcp = require("acp.mcp")
				mcp.server({ name = "echo", tools = { { name = "echo", handler = function(a) return a.text end } } }):serve()
			]] },
			env = { LUA_PATH = "dist/packages/acp/src/?.lua;dist/packages/acp/src/?/init.lua;;" },
		}))
		p:write('{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"echo","arguments":{"text":"hi"}}}\n')
		p:close_stdin()
		local out = ""
		while not p.stdout_closed do
			local got = p:poll(1000)
			out = out .. (got and got.stdout or "")
		end
		assert.are.equal(
			'{"id":1,"jsonrpc":"2.0","result":{"content":[{"text":"hi","type":"text"}],"resultType":"complete"}}\n',
			out
		)
		p:stop()
	end)
end)
