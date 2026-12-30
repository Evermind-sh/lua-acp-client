-- A small MCP server that offers tools from a table: enough to give an agent tools through `acp.client`'s MCP over
-- ACP (`ClientOptions.mcp`), or over stdio. It answers MCP 2026-07-28's `server/discover` and stateless requests,
-- and the older `initialize` handshake (2025-06-18 and 2025-11-25), `ping`, `tools/list` and `tools/call`.
local client = require("acp.client")
local json = require("acp.json")
local rpc = require("acp.rpc")

local type Error = rpc.Error
local type McpContext = client.McpContext

-- The MCP versions it speaks, newest first. The first legacy one is what `initialize` answers when a client asks for
-- a version it doesn't know.
local VERSIONS = { "2026-07-28", "2025-11-25", "2025-06-18" }
local LEGACY: {string: boolean} = { ["2025-11-25"] = true, ["2025-06-18"] = true }

-- One tool.
local record Tool
	-- The tool's name, unique in its server.
	name: string
	title: string
	description: string
	-- The JSON Schema of its arguments. Absent: an object with no properties.
	input_schema: {string: any}
	output_schema: {string: any}
	-- MCP's hints: readOnlyHint, destructiveHint, idempotentHint, openWorldHint.
	annotations: {string: any}
	-- Runs the tool. Returns text, an MCP CallToolResult table ({ content = {...}, structuredContent = ... }), or
	-- `acp.later` to answer later with `context:respond(...)` (MCP over ACP only). An error it raises becomes a result
	-- with isError, so the model sees what went wrong.
	handler: function(arguments: {string: any}, context: McpContext): any
end

-- How to make a server.
local record ServerOptions
	name: string
	version: string
	-- Text the server gives the agent about how to use it.
	instructions: string
	tools: {Tool}
end

-- Something a line can be read from and written to: `io.stdin` and `io.stdout` are.
local interface Input
	read: function(self, format: string): string
end

local interface Output
	write: function(self, text: string): Output
	flush: function(self)
end

local record Server is client.McpServerObject
	name: string
	version: string
	instructions: string
	tools: {Tool}
	by_name: {string: Tool}

	handle: function(self, method: string, params: any, context?: McpContext): any, Error
	serve: function(self, input?: Input, output?: Output)
end

local record mcp
	type Input = Input
	type Output = Output
	type Server = Server
	type ServerOptions = ServerOptions
	type Tool = Tool

	VERSIONS: {string}
end

mcp.VERSIONS = VERSIONS

local server_mt: metatable<Server> = { __index = Server }

-- A server offering `options.tools`.
function mcp.server(options: ServerOptions): Server
	assert(options and options.name, "mcp.server needs a name")
	local by_name: {string: Tool} = {}
	for _, tool in ipairs(options.tools or {}) do
		assert(tool.name and tool.handler, "each tool needs a name and a handler")
		assert(not by_name[tool.name], "two tools are named " .. tool.name)
		by_name[tool.name] = tool
	end
	return setmetatable({
		name = options.name,
		version = options.version or "0.0.0",
		instructions = options.instructions,
		tools = options.tools or {},
		by_name = by_name,
	} as Server, server_mt)
end

local function describe(tool: Tool): {string: any}
	return {
		name = tool.name,
		title = tool.title,
		description = tool.description,
		inputSchema = tool.input_schema or { type = "object", properties = json.object({}) },
		outputSchema = tool.output_schema,
		annotations = tool.annotations,
	}
end

-- A tool's return value as a CallToolResult.
local function to_result(value: any): {string: any}
	if value is string then
		value = { content = json.array({ { type = "text", text = value } as {string: any} }) }
	elseif value == nil then
		value = { content = json.array({}) }
	end
	local result = value as {string: any}
	result.resultType = result.resultType or "complete"
	return result
end

local function call_tool(self: Server, params: any, context: McpContext): any, Error
	local fields: {string: any} = params is {string: any} and params or {}
	local tool = self.by_name[fields.name as string]
	if not tool then
		return nil, { code = rpc.INVALID_PARAMS, message = "Unknown tool: " .. tostring(fields.name) }
	end
	local arguments = fields.arguments
	if not arguments is {string: any} then
		arguments = {}
	end
	local ok, value = pcall(tool.handler, arguments as {string: any}, context)
	if not ok then
		return to_result({
			content = json.array({ { type = "text", text = tostring(value) } as {string: any} }),
			isError = true,
		})
	elseif value == rpc.later then
		return rpc.later
	end
	return to_result(value)
end

-- Answers one MCP request: returns its result, nil and an error ({ code, message }), or `acp.later` when a tool will
-- answer later. Notifications get nil and no error. `context` is passed on to the tool's handler.
function Server:handle(method: string, params: any, context?: McpContext): any, Error
	local info = { name = self.name, version = self.version }
	if method == "server/discover" then
		return {
			resultType = "complete",
			supportedVersions = json.array(VERSIONS),
			capabilities = { tools = json.object({}) },
			instructions = self.instructions,
			ttlMs = 0,
			cacheScope = "private",
			_meta = { ["io.modelcontextprotocol/serverInfo"] = info },
		}
	elseif method == "initialize" then
		local asked = params is {string: any} and params.protocolVersion
		return {
			protocolVersion = LEGACY[asked as string] and asked or VERSIONS[2],
			capabilities = { tools = json.object({}) },
			serverInfo = info,
			instructions = self.instructions,
		}
	elseif method == "ping" then
		return json.object({})
	elseif method == "tools/list" then
		local tools: {{string: any}} = json.array({})
		for _, tool in ipairs(self.tools) do
			tools[#tools + 1] = describe(tool)
		end
		return { resultType = "complete", tools = tools, ttlMs = 0, cacheScope = "private" }
	elseif method == "tools/call" then
		return call_tool(self, params, context)
	elseif method:match("^notifications/") then
		return nil
	end
	return nil, { code = rpc.METHOD_NOT_FOUND, message = "method not found: " .. method }
end

-- Serves MCP's stdio transport until `input` ends: one JSON-RPC message per line in, one per line out. Defaults to
-- `io.stdin` and `io.stdout`. Tools can't answer later here.
function Server:serve(input?: Input, output?: Output)
	input = input or io.stdin as Input
	output = output or io.stdout as Output
	local connection = rpc.new({
		send = function(text: string)
			output:write(text)
			output:flush()
		end,
	})
	local methods = { "server/discover", "initialize", "ping", "tools/list", "tools/call" }
	for _, method in ipairs(methods) do
		connection:on_request(method, function(params: any): any, Error
			local result, err = self:handle(method, params)
			if result == rpc.later then
				return nil, { code = rpc.INTERNAL_ERROR, message = "a tool answered later, which stdio can't" }
			end
			return result, err
		end)
	end
	while true do
		local line = input:read("*l")
		if not line then
			return
		end
		connection:feed(line .. "\n")
	end
end

return mcp
