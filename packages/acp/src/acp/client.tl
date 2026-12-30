-- An Agent Client Protocol client: starts an agent, sets up sessions, sends prompts and answers what the agent asks
-- of the client (permission to run a tool, calls to MCP servers the client provides). Everything runs on one event
-- loop the host drives with `poll` or `run_until`, so while a prompt is pending the host still answers the agent and
-- does its own work. The blocking calls (`initialize`, `new_session`, `prompt`) run that same loop while they wait.
--
-- It offers the agent no file system and no terminal, and leaves out loading, listing and resuming sessions and
-- authentication; `call` and `request` reach any method the agent has that this module doesn't wrap.
local json = require("acp.json")
local process = require("acp.process")
local registry = require("acp.registry")
local rpc = require("acp.rpc")

local type Error = rpc.Error
local type Incoming = rpc.Incoming

-- The ACP version this client speaks.
local PROTOCOL_VERSION = 1

-- How long `initialize` and the session calls wait by default, in milliseconds. A slow agent may take a while to start.
local DEFAULT_TIMEOUT = 60000

-- How much of the agent's stderr is kept for the message when it exits.
local STDERR_TAIL = 2000

-- The longest one `run_until` wait, so a predicate that watches the host's own state is checked often enough.
local MAX_WAIT = 100

local CHUNKS: {string: boolean} = {
	agent_message_chunk = true,
	agent_thought_chunk = true,
	user_message_chunk = true,
}

-- A process-like object the client talks through: `acp.process` processes are one. Anything with the same methods
-- works (a socket, a pair of pipes from elsewhere).
local interface Transport
	stdout_closed: boolean
	write: function(self, data: string): boolean, string
	poll: function(self, timeout_ms: number): process.Output
	status: function(self): process.Exit
	stop: function(self, grace_ms?: number): process.Exit
end

-- A permission request from the agent (`session/request_permission`).
local record PermissionRequest
	session_id: string
	-- The tool call the agent wants to make: toolCallId, title, kind, rawInput...
	tool_call: {string: any}
	-- What the user may choose: each has optionId, name and kind (allow_once, allow_always, reject_once,
	-- reject_always).
	options: {{string: any}}
	-- The raw params.
	params: {string: any}
	request: Incoming

	option: function(self, kind: string): string
	select: function(self, option_id: string)
	reject: function(self)
	cancel: function(self)
end

-- Where an MCP call over ACP came from, and how to answer it later.
local record McpContext
	-- The server's name, as the host registered it.
	server: string
	session_id: string
	tool_call_id: string
	-- The raw `mcp/message` params.
	params: {string: any}
	request: Incoming

	respond: function(self, result: any)
	fail: function(self, code: integer, message: string, data?: any)
end

-- An MCP server the client provides over ACP: a function, or an object with a `handle` method (an `acp.mcp` server
-- is one). It is given the MCP method, its params and where the call came from, and returns the MCP result, nil and
-- an error ({ code, message }), or `acp.later` to answer later with `context:respond(result)`.
local type McpFunction = function(method: string, params: any, context: McpContext): any, Error

local interface McpServerObject
	handle: function(self, method: string, params: any, context?: McpContext): any, Error
end

local type McpHandler = McpFunction | McpServerObject

-- A session the agent made.
local record Session
	id: string
	-- The session's modes and config options as the agent sent them, if any.
	modes: {string: any}
	config_options: {{string: any}}
	-- The raw response.
	result: {string: any}
end

-- One prompt's turn, once the agent has answered it.
local record Turn
	session_id: string
	-- end_turn, max_tokens, max_turn_requests, refusal or cancelled.
	stop_reason: string
	-- The text of the agent's message chunks during the turn, joined.
	text: string
	-- The raw response.
	result: {string: any}

	parts: {string}
	on_update: function(update: {string: any}, session_id: string)
end

-- Something a host may give with each blocking call.
local record CallOptions
	-- How long to wait, in milliseconds. Absent: 60 seconds, except for `prompt`, which waits as long as the turn
	-- takes.
	timeout_ms: number
end

local record SessionOptions
	-- The session's working directory: an absolute path.
	cwd: string
	-- MCP servers to give the agent, as ACP describes them ({ name, command, args, env } for stdio, { type = "http",
	-- name, url, headers }...).
	mcp_servers: {{string: any}}
	-- Names of the client's own MCP servers (`ClientOptions.mcp`) to offer over ACP. Absent: all of them.
	acp_servers: {string}
	timeout_ms: number
end

local record PromptOptions
	timeout_ms: number
	-- Hears this turn's updates (as well as `ClientOptions.on_update`).
	on_update: function(update: {string: any}, session_id: string)
end

-- How to start a client.
local record ClientOptions
	-- The agent's command and arguments, for `client.spawn`.
	command: {string}
	-- Instead of `command`: the agent by ACP registry id ("claude-acp"), custom agent id, custom entry or command line,
	-- which `acp.registry.resolve` turns into a command.
	agent: string | registry.Custom
	-- How `agent` is resolved: custom agents, a config file, the registry, the preview channel, the platform.
	registry: registry.ResolveOptions
	-- The agent process's working directory and environment (see `acp.process`).
	cwd: string
	env: {string: string | boolean}
	-- What to do with the agent's stderr: "inherit" (the default), "pipe" (to `on_stderr`) or "null".
	stderr: process.StderrMode
	-- Sent in `initialize`. Default: { name = "lua-acp-client", version = <the rock's> }.
	client_info: {string: any}
	-- Hears every session/update: message chunks, tool calls, plans... Message chunks that come outside a prompt's
	-- turn are dropped (some agents send text before the first prompt).
	on_update: function(update: {string: any}, session_id: string)
	-- Decides a permission request. Returns an optionId to choose, nil to reject, or `acp.later` to answer later with
	-- `request:select(id)`, `request:reject()` or `request:cancel()`. Absent: every request is rejected.
	on_permission: function(request: PermissionRequest): any
	-- MCP servers the client provides over ACP, by name, offered when the agent supports MCP over ACP.
	mcp: {string: McpHandler}
	-- Hears the agent's stderr, when `stderr` is "pipe".
	on_stderr: function(text: string)
	-- Hears protocol problems: lines that aren't JSON-RPC, handlers that raised, writes that failed.
	on_error: function(message: string)
	-- Hears notifications the client doesn't handle.
	on_notification: function(method: string, params: any)
end

-- A connection to one agent.
local record Client
	transport: Transport
	connection: rpc.Connection
	options: ClientOptions
	-- The agent's `initialize` response, once `initialize` has succeeded.
	agent: {string: any}
	-- Turns in progress, by session id.
	turns: {string: Turn}
	-- Permission requests not answered yet.
	permissions: {PermissionRequest}
	-- The client's MCP servers: name -> server id, and server id -> name.
	server_ids: {string: string}
	server_names: {string: string}
	-- How the agent was started, when `client.spawn` resolved an `agent`.
	launch: registry.Launch
	-- Why the agent is gone, once it is.
	ended: string
	stderr_tail: string

	initialize: function(self, options?: CallOptions): {string: any}, string, Error
	new_session: function(self, options: SessionOptions): Session, string, Error
	prompt: function(
		self,
		session_id: string,
		prompt: string | {{string: any}},
		options?: PromptOptions
	): Turn, string, Error
	send_prompt: function(
		self,
		session_id: string,
		prompt: string | {{string: any}},
		callback: function(Turn, string, Error),
		on_update?: function({string: any}, string)
	): integer
	cancel: function(self, session_id: string)
	cancel_request: function(self, id: integer)
	close_session: function(self, session_id: string, options?: CallOptions): boolean, string, Error
	set_config_option: function(
		self,
		session_id: string,
		config_id: string,
		value: string | boolean,
		options?: CallOptions
	): {{string: any}}, string, Error
	supports: function(self, path: string): boolean
	request: function(self, method: string, params: any, callback: rpc.ResponseCallback): integer
	notify: function(self, method: string, params?: any)
	call: function(self, method: string, params: any, options?: CallOptions): any, string, Error
	poll: function(self, timeout_ms?: number): boolean, string
	run_until: function(self, done: function(): (boolean), timeout_ms?: number): boolean, string
	close: function(self, grace_ms?: number): process.Exit
	report: function(self, message: string)
	finish: function(self, reason: string)
end

local record client
	type CallOptions = CallOptions
	type Client = Client
	type ClientOptions = ClientOptions
	type McpContext = McpContext
	type McpHandler = McpHandler
	type McpServerObject = McpServerObject
	type PermissionRequest = PermissionRequest
	type PromptOptions = PromptOptions
	type Session = Session
	type SessionOptions = SessionOptions
	type Transport = Transport
	type Turn = Turn

	PROTOCOL_VERSION: integer
	-- The version `client_info` reports; the release writes it.
	VERSION: string
end

client.PROTOCOL_VERSION = PROTOCOL_VERSION
client.VERSION = "scm"

local client_mt: metatable<Client> = { __index = Client }
local permission_mt: metatable<PermissionRequest> = { __index = PermissionRequest }
local mcp_context_mt: metatable<McpContext> = { __index = McpContext }

-- `t[a][b]...` for a dotted path, or nil when a step is missing.
local function dig(t: any, path: string): any
	for key in path:gmatch("[^.]+") do
		if not t is table then
			return nil
		end
		t = (t as {string: any})[key]
	end
	return t
end

-- The message for a request that failed: the agent's error with its code, or why the agent is gone.
local function failure(self: Client, method: string, err: Error): string
	if self.ended and err.message == self.ended then
		return ("%s: %s"):format(method, err.message)
	end
	return ("%s failed: %s (%d)"):format(method, err.message, err.code)
end

-- The id of the option of `kind`, or nil.
function PermissionRequest:option(kind: string): string
	for _, option in ipairs(self.options) do
		if option.kind == kind then
			return option.optionId as string
		end
	end
	return nil
end

local function forget_permission(self: PermissionRequest, permissions: {PermissionRequest})
	for i, pending in ipairs(permissions) do
		if pending == self then
			table.remove(permissions, i)
			return
		end
	end
end

-- Chooses `option_id`.
function PermissionRequest:select(option_id: string)
	self.request:respond({ outcome = { outcome = "selected", optionId = option_id } })
end

-- Rejects: chooses the reject_once option, else reject_always, else cancels.
function PermissionRequest:reject()
	local option = self:option("reject_once") or self:option("reject_always")
	if option then
		self:select(option)
	else
		self:cancel()
	end
end

-- Answers that the prompt was cancelled.
function PermissionRequest:cancel()
	self.request:respond({ outcome = { outcome = "cancelled" } })
end

-- Answers an MCP call later with its MCP result.
function McpContext:respond(result: any)
	self.request:respond({ result = result })
end

-- Answers an MCP call later with an MCP error.
function McpContext:fail(code: integer, message: string, data?: any)
	self.request:respond({ error = { code = code, message = message, data = data } })
end

local function to_blocks(prompt: string | {{string: any}}): {{string: any}}
	if prompt is string then
		return json.array({ { type = "text", text = prompt } as {string: any} })
	end
	return prompt
end

local function on_update(self: Client, params: any)
	local session_id = dig(params, "sessionId") as string
	local update = dig(params, "update")
	if not session_id is string or not update is {string: any} then
		self:report("session/update without a sessionId and an update")
		return
	end
	local turn = self.turns[session_id]
	local kind = update.sessionUpdate as string
	if CHUNKS[kind] and not turn then
		return
	end
	if turn and kind == "agent_message_chunk" and dig(update, "content.type") == "text" then
		turn.parts[#turn.parts + 1] = tostring(dig(update, "content.text"))
	end
	if turn and turn.on_update then
		turn.on_update(update, session_id)
	end
	if self.options.on_update then
		self.options.on_update(update, session_id)
	end
end

local function on_permission(self: Client, params: any, request: Incoming): any, Error
	local options = dig(params, "options")
	if not options is {any} then
		return nil, { code = rpc.INVALID_PARAMS, message = "session/request_permission needs options" }
	end
	local fields = params as {string: any}
	local permission = setmetatable({
		session_id = fields.sessionId as string,
		tool_call = fields.toolCall as {string: any},
		options = options as {{string: any}},
		params = fields,
		request = request,
	} as PermissionRequest, permission_mt)
	local decide = self.options.on_permission
	local choice = decide and decide(permission)
	if choice == rpc.later then
		local permissions = self.permissions
		permissions[#permissions + 1] = permission
		local respond = request.respond
		-- answered later (or cancelled): stop tracking it
		request.respond = function(incoming: Incoming, result: any)
			forget_permission(permission, permissions)
			respond(incoming, result)
		end
		request.on_cancel = function()
			permission:cancel()
		end
		return rpc.later
	elseif choice is string then
		permission:select(choice)
	else
		permission:reject()
	end
	return rpc.later
end

local function on_mcp_message(self: Client, params: any, request: Incoming): any, Error
	local server_id = dig(params, "serverId") as string
	local method = dig(params, "method") as string
	local name = self.server_names[server_id]
	if not name or not method is string then
		return nil, { code = rpc.INVALID_PARAMS, message = "unknown MCP server " .. tostring(server_id) }
	end
	local fields = params as {string: any}
	local context = setmetatable({
		server = name,
		session_id = fields.sessionId as string,
		tool_call_id = fields.toolCallId as string,
		params = fields,
		request = request,
	} as McpContext, mcp_context_mt)
	local handler = self.options.mcp[name]
	local result, err: any, Error
	if handler is McpServerObject then
		result, err = handler:handle(method, fields.params, context)
	else
		result, err = (handler as McpFunction)(method, fields.params, context)
	end
	if result == rpc.later then
		return rpc.later
	elseif err then
		context:fail(err.code or rpc.INTERNAL_ERROR, err.message or "error", err.data)
	else
		context:respond(result == nil and json.null or result)
	end
	return rpc.later
end

-- A client over `transport`, which is already running the agent. `client.spawn` starts the agent and makes one.
function client.new(transport: Transport, options?: ClientOptions): Client
	options = options or {}
	local self = setmetatable({
		transport = transport,
		options = options,
		turns = {},
		permissions = {},
		server_ids = {},
		server_names = {},
		stderr_tail = "",
	} as Client, client_mt)
	self.connection = rpc.new({
		send = function(text: string)
			local ok, err = self.transport:write(text)
			if not ok then
				self:report("cannot write to the agent: " .. err)
			end
		end,
		on_error = function(message: string)
			self:report(message)
		end,
	})
	local names: {string} = {}
	for name in pairs(options.mcp or {}) do
		names[#names + 1] = name
	end
	table.sort(names)
	for i, name in ipairs(names) do
		local id = ("%d-%s"):format(i, name)
		self.server_ids[name] = id
		self.server_names[id] = name
	end
	local connection = self.connection
	connection:on_notification("session/update", function(params: any)
		on_update(self, params)
	end)
	connection:on_request("session/request_permission", function(params: any, request: Incoming): any, Error
		return on_permission(self, params, request)
	end)
	connection:on_request("mcp/message", function(params: any, request: Incoming): any, Error
		return on_mcp_message(self, params, request)
	end)
	connection.unhandled = options.on_notification
	return self
end

-- Starts the agent (`options.command`, or `options.agent` resolved through `acp.registry`) and returns a client for
-- it, or nil and a message when it can't start.
function client.spawn(options: ClientOptions): Client, string
	assert(options.command or options.agent, "acp.spawn needs a command or an agent")
	local command, cwd, env = options.command, options.cwd, options.env
	local launch: registry.Launch
	if not command then
		local err: string
		launch, err = registry.resolve(options.agent, options.registry)
		if not launch then
			return nil, err
		end
		-- the host's variables win over the agent entry's
		local merged: {string: string | boolean} = {}
		for name, value in pairs(launch.env) do
			merged[name] = value
		end
		for name, value in pairs(env or {}) do
			merged[name] = value
		end
		command, cwd, env = launch.command, cwd or launch.cwd, merged
	end
	local agent, err = process.spawn({ command = command, cwd = cwd, env = env, stderr = options.stderr })
	if not agent then
		return nil, err
	end
	local c = client.new(agent as Transport, options)
	c.launch = launch
	return c
end

function Client:report(message: string)
	if self.options.on_error then
		self.options.on_error(message)
	end
end

-- Whether the agent's `initialize` response has a truthy value at `path` under agentCapabilities: "loadSession",
-- "mcpCapabilities.acp", "sessionCapabilities.close"...
function Client:supports(path: string): boolean
	local value = dig(self.agent, "agentCapabilities." .. path)
	return value ~= nil and value ~= false and value ~= json.null
end

-- Sends a request; `callback` gets the result, or nil and the error. Returns the request's id.
function Client:request(method: string, params: any, callback: rpc.ResponseCallback): integer
	return self.connection:request(method, params, callback)
end

-- Sends a notification.
function Client:notify(method: string, params?: any)
	self.connection:notify(method, params)
end

-- The agent is gone: say why to every request still waiting.
function Client:finish(reason: string)
	if self.ended then
		return
	end
	self.ended = reason
	self.connection:close(reason)
end

local function exit_reason(self: Client): string
	local exit = self.transport:status()
	local how = "the agent closed its output"
	if exit and exit.signal then
		how = ("the agent was killed by signal %d"):format(exit.signal)
	elseif exit then
		how = ("the agent exited with code %d"):format(exit.code)
	end
	local tail = self.stderr_tail:match("^%s*(.-)%s*$")
	if tail ~= "" then
		how = how .. ": " .. tail
	end
	return how
end

-- Reads and handles what the agent sent, waiting up to `timeout_ms` (default 0: only look; negative: no limit) for
-- something to come. Returns true while the agent runs, and false and the reason once it has gone.
function Client:poll(timeout_ms?: number): boolean, string
	if self.ended then
		return false, self.ended
	end
	local out = self.transport:poll(timeout_ms or 0)
	if out and out.stderr then
		self.stderr_tail = (self.stderr_tail .. out.stderr):sub(-STDERR_TAIL)
		if self.options.on_stderr then
			self.options.on_stderr(out.stderr)
		end
	end
	if out and out.stdout then
		self.connection:feed(out.stdout)
	end
	if self.transport.stdout_closed then
		-- give a dying agent a moment to be reaped, so the reason can say how it ended
		local tries = 0
		while not self.transport:status() and tries < 10 do
			process.sleep(5)
			tries = tries + 1
		end
		self:finish(exit_reason(self))
		return false, self.ended
	end
	return true
end

-- Runs the event loop until `done()` returns true (true), the agent goes (false and the reason) or `timeout_ms`
-- passes (false and "timeout"). No timeout when it is absent.
function Client:run_until(done: function(): (boolean), timeout_ms?: number): boolean, string
	local deadline = timeout_ms and process.now() + timeout_ms
	while not done() do
		local wait: number = MAX_WAIT
		if deadline then
			local left = deadline - process.now()
			if left <= 0 then
				return false, "timeout"
			end
			wait = math.min(wait, left)
		end
		local running, reason = self:poll(wait)
		if not running and not done() then
			return false, reason
		end
	end
	return true
end

-- Sends a request and runs the loop until it is answered. Returns the result, or nil, a message and the error
-- (nil when it timed out or the agent went).
function Client:call(method: string, params: any, options?: CallOptions): any, string, Error
	local done, result, err = false, nil as any, nil as Error
	local id = self.connection:request(method, params, function(r: any, e: Error)
		done, result, err = true, r, e
	end)
	local timeout = options and options.timeout_ms or DEFAULT_TIMEOUT
	local ok, reason = self:run_until(function(): boolean
		return done
	end, timeout)
	if not ok then
		self.connection:forget(id)
		return nil, ("%s: %s"):format(method, reason)
	end
	if err then
		return nil, failure(self, method, err), err
	end
	return result
end

-- Sends `initialize` and returns the agent's response (its capabilities, auth methods and info), or nil and a
-- message. Fails when the agent speaks another protocol version.
function Client:initialize(options?: CallOptions): {string: any}, string, Error
	local result, err, rpc_err = self:call("initialize", {
		protocolVersion = PROTOCOL_VERSION,
		clientCapabilities = {
			fs = { readTextFile = false, writeTextFile = false },
			terminal = false,
		},
		clientInfo = self.options.client_info or { name = "lua-acp-client", version = client.VERSION },
	}, options)
	if not result is {string: any} then
		return nil, err or "initialize: the agent's response is not an object", rpc_err
	end
	if result.protocolVersion ~= PROTOCOL_VERSION then
		return nil, ("initialize: the agent speaks ACP version %s; this client speaks %d"):format(
			tostring(result.protocolVersion),
			PROTOCOL_VERSION
		)
	end
	self.agent = result
	return result
end

-- The agent's auth methods, for the message when it wants authentication.
local function auth_methods(self: Client): string
	local names: {string} = {}
	local methods = dig(self.agent, "authMethods")
	for _, method in ipairs(methods is {any} and methods as {{string: any}} or {}) do
		names[#names + 1] = ("%s (%s)"):format(tostring(method.id), tostring(method.name))
	end
	return #names > 0 and table.concat(names, ", ") or "none listed"
end

-- Sends `session/new` and returns the session, or nil and a message. Offers the client's MCP servers over ACP when
-- the agent supports it, and fails when it doesn't and some were asked for.
function Client:new_session(options: SessionOptions): Session, string, Error
	assert(options and options.cwd, "new_session needs a cwd")
	local servers: {{string: any}} = json.array({})
	for _, server in ipairs(options.mcp_servers or {}) do
		servers[#servers + 1] = server
	end
	local offered = options.acp_servers
	if not offered then
		offered = {}
		for name in pairs(self.server_ids) do
			offered[#offered + 1] = name
		end
		table.sort(offered)
	end
	if #offered > 0 and not self:supports("mcpCapabilities.acp") then
		return nil, "session/new: the agent does not support MCP over ACP (mcpCapabilities.acp), so it cannot use "
			.. table.concat(offered, ", ")
	end
	for _, name in ipairs(offered) do
		local id = self.server_ids[name]
		if not id then
			return nil, "session/new: no MCP server named " .. name
		end
		servers[#servers + 1] = { type = "acp", name = name, serverId = id }
	end
	local result, err, rpc_err = self:call("session/new", { cwd = options.cwd, mcpServers = servers }, {
		timeout_ms = options.timeout_ms,
	})
	if rpc_err and rpc_err.code == rpc.AUTH_REQUIRED then
		return nil, ("session/new: the agent needs you to sign in first (auth methods: %s); sign in with the agent's own "
			.. "tools, then try again"):format(auth_methods(self)), rpc_err
	end
	local session_id = dig(result, "sessionId")
	if not session_id is string then
		return nil, err or "session/new: the agent's response has no sessionId", rpc_err
	end
	local fields = result as {string: any}
	return {
		id = session_id,
		modes = fields.modes as {string: any},
		config_options = fields.configOptions as {{string: any}},
		result = fields,
	}
end

-- Sends `session/prompt` and returns the request's id at once. `callback` gets the turn when the agent answers, or
-- nil, a message and the error. `prompt` is text or a list of ACP content blocks.
function Client:send_prompt(
	session_id: string,
	prompt: string | {{string: any}},
	callback: function(Turn, string, Error),
	updates?: function({string: any}, string)
): integer
	assert(not self.turns[session_id], "a prompt is already running in session " .. session_id)
	-- handle what already came first, so text the agent sent before the prompt stays outside the turn
	self:poll(0)
	local turn: Turn = { session_id = session_id, parts = {}, on_update = updates }
	self.turns[session_id] = turn
	return self.connection:request(
		"session/prompt",
		{ sessionId = session_id, prompt = to_blocks(prompt) },
		function(result: any, err: Error)
			self.turns[session_id] = nil
			if err then
				callback(nil, failure(self, "session/prompt", err), err)
				return
			end
			turn.result = result as {string: any}
			turn.stop_reason = dig(result, "stopReason") as string
			turn.text = table.concat(turn.parts)
			callback(turn, nil, nil)
		end
	)
end

-- Sends a prompt and runs the loop until the turn ends. Returns the turn, or nil and a message (and the error).
-- On a timeout the turn is cancelled (`cancel`) and its answer ignored.
function Client:prompt(
	session_id: string,
	prompt: string | {{string: any}},
	options?: PromptOptions
): Turn, string, Error
	options = options or {}
	local done, turn, message, err = false, nil as Turn, nil as string, nil as Error
	local id = self:send_prompt(session_id, prompt, function(t: Turn, m: string, e: Error)
		done, turn, message, err = true, t, m, e
	end, options.on_update)
	local ok, reason = self:run_until(function(): boolean
		return done
	end, options.timeout_ms)
	if not ok then
		self.connection:forget(id)
		self.turns[session_id] = nil
		if reason == "timeout" then
			self:cancel(session_id)
		end
		return nil, "session/prompt: " .. reason
	end
	return turn, message, err
end

-- Cancels the prompt running in `session_id` (`session/cancel`), and answers its pending permission requests with
-- "cancelled", as the protocol asks. The agent then ends the turn with stop reason "cancelled".
function Client:cancel(session_id: string)
	self.connection:notify("session/cancel", { sessionId = session_id })
	for i = #self.permissions, 1, -1 do
		local permission = self.permissions[i]
		if permission.session_id == session_id then
			permission:cancel()
		end
	end
end

-- Asks the agent to cancel request `id` (`$/cancel_request`), such as a prompt from `send_prompt`. Its callback still
-- gets the agent's answer: a normal result, or error -32800 (request cancelled).
function Client:cancel_request(id: integer)
	self.connection:cancel(id)
end

-- Closes a session (`session/close`) when the agent offers it. Returns true, or false and a message.
function Client:close_session(session_id: string, options?: CallOptions): boolean, string, Error
	if not self:supports("sessionCapabilities.close") then
		return false, "session/close: the agent does not offer it"
	end
	local result, err, rpc_err = self:call("session/close", { sessionId = session_id }, options)
	if result == nil then
		return false, err, rpc_err
	end
	return true
end

-- Sets a session config option (`session/set_config_option`): a select option's value id, or a boolean. Returns the
-- session's config options as the agent sends them back, or nil and a message.
function Client:set_config_option(
	session_id: string,
	config_id: string,
	value: string | boolean,
	options?: CallOptions
): {{string: any}}, string, Error
	local params: {string: any} = { sessionId = session_id, configId = config_id, value = value }
	if value is boolean then
		params.type = "boolean"
	end
	local result, err, rpc_err = self:call("session/set_config_option", params, options)
	if result == nil then
		return nil, err, rpc_err
	end
	return dig(result, "configOptions") as {{string: any}}
end

-- Stops the agent and its process group (see `acp.process`'s `stop`), fails every request still waiting and
-- returns how the agent ended.
function Client:close(grace_ms?: number): process.Exit
	local exit = self.transport:stop(grace_ms)
	self:finish("the client was closed")
	return exit
end

return client
