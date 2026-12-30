local assert = require("luassert")
local acp = require("acp")
local json = require("acp.json")
local process = require("acp.process")

local type Client = acp.client.Client
local type ClientOptions = acp.client.ClientOptions
local type McpContext = acp.client.McpContext
local type PermissionRequest = acp.client.PermissionRequest
local type Turn = acp.client.Turn
local type Error = acp.rpc.Error

local AGENT = "packages/acp/spec/fixtures/fake_agent.lua"
local LUA_PATH = "dist/packages/acp/src/?.lua;dist/packages/acp/src/?/init.lua;;"

-- A client of the fake agent, started with `flags`; `options` add to the client's options.
local function start(flags?: {string}, options?: ClientOptions): Client, {string}
	options = options or {}
	local command = { "luajit", AGENT }
	for _, flag in ipairs(flags or {}) do
		command[#command + 1] = flag
	end
	local errors: {string} = {}
	options.command = command
	options.env = { LUA_PATH = LUA_PATH }
	options.on_error = options.on_error or function(message: string)
		errors[#errors + 1] = message
	end
	return assert(acp.spawn(options)), errors
end

-- A client of the fake agent with a session, and the session's id.
local function session(flags?: {string}, options?: ClientOptions): Client, string, {string}
	local c, errors = start(flags, options)
	assert(c:initialize())
	local s = assert(c:new_session({ cwd = "/tmp" }))
	return c, s.id, errors
end

local function prompt(c: Client, session_id: string, text: string): Turn
	local turn, err = c:prompt(session_id, text, { timeout_ms = 10000 })
	assert.is_nil(err)
	return turn
end

-- A transport that answers each request with what `answer` returns (a list of lines), for what the fake agent
-- can't do.
local record Fake is acp.client.Transport
	stdout_closed: boolean
	lines: {string}
	broken: boolean
	ends: boolean
	written: {{string: any}}
	answer: function(message: {string: any}): {string}
	write: function(self, data: string): boolean, string
	poll: function(self, timeout_ms: number): process.Output
	status: function(self): process.Exit
	stop: function(self, grace_ms?: number): process.Exit
end

local function fake(answer: function(message: {string: any}): {string}): Fake
	local transport: Fake = { stdout_closed = false, lines = {}, written = {}, answer = answer }
	transport.write = function(self: Fake, data: string): boolean, string
		if self.broken then
			return false, "broken pipe"
		end
		local message = json.decode(data) as {string: any}
		self.written[#self.written + 1] = message
		for _, line in ipairs(self.answer(message) or {}) do
			self.lines[#self.lines + 1] = line
		end
		return true
	end
	transport.poll = function(self: Fake): process.Output
		if #self.lines > 0 then
			local text = table.concat(self.lines, "\n") .. "\n"
			self.lines = {}
			return { stdout = text }
		end
		self.stdout_closed = self.ends
		return nil
	end
	transport.status = function(): process.Exit
		return nil
	end
	transport.stop = function(): process.Exit
		return { code = 0 }
	end
	return transport
end

local function reply(message: {string: any}, result: any): {string}
	return { json.encode({ jsonrpc = "2.0", id = message.id, result = result }) }
end

local INIT = { protocolVersion = 1, agentCapabilities = { mcpCapabilities = { acp = true } } }

describe("client", function()
	describe("initialize", function()
		it("offers no file system or terminal, names the client and returns the agent's capabilities", function()
			local c, id = session()
			assert.are.equal("fake-agent", (c.agent.agentInfo as {string: any}).name)
			local turn = prompt(c, id, "init")
			assert.are.same({
				protocolVersion = 1,
				clientCapabilities = { fs = { readTextFile = false, writeTextFile = false }, terminal = false },
				clientInfo = { name = "lua-acp-client", version = acp.VERSION },
			}, json.decode(turn.text))
			c:close()
		end)

		it("sends the client info it is given", function()
			local c, id = session(nil, { client_info = { name = "host", version = "2.0" } })
			local sent = json.decode(prompt(c, id, "init").text) as {string: any}
			assert.are.same({ name = "host", version = "2.0" }, sent.clientInfo)
			c:close()
		end)

		it("fails when the agent speaks another protocol version", function()
			local c = start({ "--version=2" })
			local result, err = c:initialize()
			assert.is_nil(result)
			assert.are.equal("initialize: the agent speaks ACP version 2; this client speaks 1", err)
			c:close()
		end)

		it("gives up when the agent doesn't answer in time", function()
			local c = acp.client.new(fake(function(): {string}
				return {}
			end))
			assert.is_false(c:supports("loadSession"))
			local result, err = c:initialize({ timeout_ms = 30 })
			assert.is_nil(result)
			assert.are.equal("initialize: timeout", err)
		end)

		it("fails when the response is not an object", function()
			local c = acp.client.new(fake(function(message: {string: any}): {string}
				return reply(message, "yes")
			end))
			local result, err = c:initialize()
			assert.is_nil(result)
			assert.are.equal("initialize: the agent's response is not an object", err)
		end)
	end)

	describe("sessions", function()
		it("offers the client's MCP servers over ACP, after the servers it is given", function()
			local seen: {string: any} = {}
			local c = start({ "--mcp-early" }, {
				mcp = {
					tools = function(method: string, _: any, context: McpContext): any, Error
						seen.method, seen.server, seen.session = method, context.server, context.session_id
						return { tools = json.array({}) }
					end,
				},
			})
			assert(c:initialize())
			local s = assert(c:new_session({
				cwd = "/tmp",
				mcp_servers = {
					{ name = "files", command = "files-mcp", args = json.array({}), env = json.array({}) },
				},
			}))
			assert.are.equal("s1", s.id)
			assert.are.equal("model", s.config_options[1].id)
			assert.is_nil(s.modes)
			assert.are.same({ method = "tools/list", server = "tools" }, seen)
			c:close()
		end)

		it("fails to offer MCP servers to an agent without MCP over ACP, unless none are asked for", function()
			local options: ClientOptions = {
				mcp = {
					a = function(): any, Error
						return {}
					end,
				},
			}
			local c = start({ "--no-acp" }, options)
			assert(c:initialize())
			assert.is_false(c:supports("mcpCapabilities.acp"))
			local s, err = c:new_session({ cwd = "/tmp" })
			assert.is_nil(s)
			assert.are.equal(
				"session/new: the agent does not support MCP over ACP (mcpCapabilities.acp), so it cannot use a",
				err
			)
			assert(c:new_session({ cwd = "/tmp", acp_servers = {} }))
			c:close()
		end)

		it("fails on an MCP server name it doesn't have", function()
			local c = start()
			assert(c:initialize())
			local s, err = c:new_session({ cwd = "/tmp", acp_servers = { "nope" } })
			assert.is_nil(s)
			assert.are.equal("session/new: no MCP server named nope", err)
			assert.has_error(function()
				c:new_session({} as acp.client.SessionOptions)
			end, "new_session needs a cwd")
			c:close()
		end)

		it("says which auth methods the agent has when it wants a sign-in", function()
			local c = start({ "--auth" })
			assert(c:initialize())
			local s, err, rpc_err = c:new_session({ cwd = "/tmp" })
			assert.is_nil(s)
			assert.are.equal(
				"session/new: the agent needs you to sign in first (auth methods: login (Log in)); sign in with the "
					.. "agent's own tools, then try again",
				err
			)
			assert.are.equal(-32000, rpc_err.code)
			c:close()
		end)

		it("says so when the agent lists no auth methods, or answers without a session id", function()
			local c = acp.client.new(fake(function(message: {string: any}): {string}
				if message.method == "initialize" then
					return reply(message, INIT)
				end
				if message.params and (message.params as {string: any}).cwd == "/auth" then
					return {
						json.encode({ jsonrpc = "2.0", id = message.id, error = { code = -32000, message = "auth" } }),
					}
				end
				return reply(message, {})
			end))
			assert(c:initialize())
			local _, auth_err = c:new_session({ cwd = "/auth" })
			assert.matches("auth methods: none listed", auth_err)
			local s, err = c:new_session({ cwd = "/tmp" })
			assert.is_nil(s)
			assert.are.equal("session/new: the agent's response has no sessionId", err)
		end)

		it("closes a session when the agent offers that", function()
			local c, id = session({ "--close" })
			assert.is_true(c:supports("sessionCapabilities.close"))
			assert.is_true(c:close_session(id))
			c:close()
			local d, other = session()
			local ok, err = d:close_session(other)
			assert.is_false(ok)
			assert.are.equal("session/close: the agent does not offer it", err)
			d:close()
		end)

		it("fails a close the agent refuses", function()
			local c = acp.client.new(fake(function(message: {string: any}): {string}
				if message.method == "initialize" then
					return reply(message, {
						protocolVersion = 1,
						agentCapabilities = { sessionCapabilities = { close = {} } },
					})
				end
				return { json.encode({ jsonrpc = "2.0", id = message.id, error = { code = 1, message = "no" } }) }
			end))
			assert(c:initialize())
			local ok, err, rpc_err = c:close_session("s1")
			assert.is_false(ok)
			assert.are.equal("session/close failed: no (1)", err)
			assert.are.equal(1, rpc_err.code)
		end)

		it("sets config options, with type boolean for a boolean", function()
			local c, id = session()
			assert.are.same({ { id = "model", currentValue = "big" } }, c:set_config_option(id, "model", "big"))
			assert.are.same(
				{ { id = "fast", currentValue = true, type = "boolean" } },
				c:set_config_option(id, "fast", true)
			)
			c:close()
		end)

		it("passes on an error from setting a config option", function()
			local c = acp.client.new(fake(function(message: {string: any}): {string}
				return { json.encode({ jsonrpc = "2.0", id = message.id, error = { code = -32602, message = "bad" } }) }
			end))
			local options, err = c:set_config_option("s1", "model", "x")
			assert.is_nil(options)
			assert.are.equal("session/set_config_option failed: bad (-32602)", err)
		end)
	end)

	describe("prompts", function()
		it("returns the turn's text and stop reason, and passes every update on", function()
			local global: {string} = {}
			local c, id = session({ "--early" }, {
				on_update = function(update: {string: any}, session_id: string)
					assert.are.equal("s1", session_id)
					global[#global + 1] = update.sessionUpdate as string
				end,
			})
			local mine: {string} = {}
			local turn = assert(c:prompt(id, "hello", {
				on_update = function(update: {string: any})
					mine[#mine + 1] = update.sessionUpdate as string
				end,
			}))
			assert.are.equal("end_turn", turn.stop_reason)
			assert.are.equal("Hello", turn.text)
			assert.are.same({ stopReason = "end_turn" }, turn.result)
			local kinds = {
				"agent_message_chunk",
				"agent_message_chunk",
				"agent_thought_chunk",
				"tool_call",
				"plan",
				"agent_message_chunk",
			}
			assert.are.same(kinds, mine)
			-- the early chunk is dropped, the commands update that came with it is not
			table.insert(kinds, 1, "available_commands_update")
			assert.are.same(kinds, global)
			c:close()
		end)

		it("sends a long prompt and takes a long chunk intact", function()
			local c, id = session()
			local text = "length " .. string.rep("p", 5 * 1024 * 1024)
			assert.are.equal(tostring(#text), prompt(c, id, text).text)
			assert.are.equal(5 * 1024 * 1024, #prompt(c, id, "big " .. 5 * 1024 * 1024).text)
			c:close()
		end)

		it("takes content blocks as the prompt", function()
			local c, id = session()
			local turn = assert(c:prompt(id, { { type = "text", text = "hello" } }))
			assert.are.equal("Hello", turn.text)
			c:close()
		end)

		it("refuses a second prompt in a session with one running", function()
			local c, id = session()
			c:send_prompt(id, "hang", function() end)
			assert.has_error(function()
				c:send_prompt(id, "hello", function() end)
			end, "a prompt is already running in session s1")
			c:close()
		end)

		it("returns the agent's error", function()
			local c, id = session()
			local turn, err, rpc_err = c:prompt(id, "error")
			assert.is_nil(turn)
			assert.are.equal("session/prompt failed: it broke (-32603)", err)
			assert.are.same({ why = "test" }, rpc_err.data)
			c:close()
		end)

		it("cancels a turn", function()
			local c, id = session()
			local turn: Turn
			c:send_prompt(id, "wait-cancel", function(t: Turn)
				turn = t
			end)
			local started = false
			c.options.on_update = function()
				started = true
			end
			assert(c:run_until(function(): boolean
				return started
			end, 5000))
			c:cancel(id)
			assert(c:run_until(function(): boolean
				return turn ~= nil
			end, 5000))
			assert.are.equal("cancelled", turn.stop_reason)
			assert.are.equal("working", turn.text)
			c:close()
		end)

		it("cancels a prompt request with $/cancel_request", function()
			local c, id = session()
			local message: string
			local request = c:send_prompt(id, "wait-cancel-request", function(_: Turn, m: string)
				message = m
			end)
			c:cancel_request(request)
			assert(c:run_until(function(): boolean
				return message ~= nil
			end, 5000))
			assert.are.equal("session/prompt failed: request cancelled (-32800)", message)
			c:close()
		end)

		it("gives up on a turn that takes too long, and cancels it", function()
			local c, id = session()
			local turn, err = c:prompt(id, "hang", { timeout_ms = 100 })
			assert.is_nil(turn)
			assert.are.equal("session/prompt: timeout", err)
			assert.is_nil(c.turns[id])
			c:close()
		end)

		it("says how the agent ended when it dies mid-turn, with the end of its stderr", function()
			local stderr: {string} = {}
			local c, id = session(nil, {
				stderr = "pipe",
				on_stderr = function(text: string)
					stderr[#stderr + 1] = text
				end,
			})
			local turn, err = c:prompt(id, "crash")
			assert.is_nil(turn)
			assert.are.equal("session/prompt: the agent exited with code 3: boom", err)
			assert.are.equal("boom\n", table.concat(stderr))
			local running, reason = c:poll()
			assert.is_false(running)
			assert.are.equal("the agent exited with code 3: boom", reason)
			c:close()
		end)

		it("says when the agent was killed", function()
			local c, id = session(nil, { stderr = "null" })
			c:send_prompt(id, "hang", function() end)
			process.sys.kill((c.transport as process.Process).pid, 9)
			local ok, reason = c:run_until(function(): boolean
				return false
			end, 5000)
			assert.is_false(ok)
			assert.are.equal("the agent was killed by signal 9", reason)
			c:close()
		end)

		it("says when the agent closed its output but is still running", function()
			local transport = fake(function(): {string}
				return {}
			end)
			transport.ends = true
			local c = acp.client.new(transport)
			local result, err = c:call("anything", nil, { timeout_ms = 1000 })
			assert.is_nil(result)
			assert.are.equal("anything: the agent closed its output", err)
		end)
	end)

	describe("permission requests", function()
		it("rejects them by default", function()
			local c, id = session()
			assert.are.equal('{"outcome":{"optionId":"no","outcome":"selected"}}', prompt(c, id, "permission").text)
			c:close()
		end)

		it("chooses what the host decides, and rejects when it returns nil", function()
			local asked: PermissionRequest
			local choice: string
			local c, id = session(nil, {
				on_permission = function(request: PermissionRequest): any
					asked = request
					return choice
				end,
			})
			choice = "yes"
			assert.are.equal('{"outcome":{"optionId":"yes","outcome":"selected"}}', prompt(c, id, "permission").text)
			assert.are.equal("s1", asked.session_id)
			assert.are.equal("t1", asked.tool_call.toolCallId)
			assert.are.equal("always", asked:option("allow_always"))
			assert.is_nil(asked:option("nothing"))
			choice = nil
			assert.are.equal('{"outcome":{"optionId":"no","outcome":"selected"}}', prompt(c, id, "permission").text)
			c:close()
		end)

		it("lets the host answer later while the loop runs", function()
			local held: PermissionRequest
			local c, id = session(nil, {
				on_permission = function(request: PermissionRequest): any
					held = request
					return acp.later
				end,
			})
			local turn: Turn
			c:send_prompt(id, "permission", function(t: Turn)
				turn = t
			end)
			assert(c:run_until(function(): boolean
				return held ~= nil
			end, 5000))
			assert.are.equal(1, #c.permissions)
			held:select("always")
			assert.are.equal(0, #c.permissions)
			assert(c:run_until(function(): boolean
				return turn ~= nil
			end, 5000))
			assert.are.equal('{"outcome":{"optionId":"always","outcome":"selected"}}', turn.text)
			c:close()
		end)

		it("answers pending ones with cancelled when the host cancels the turn", function()
			local c, id = session(nil, {
				on_permission = function(): any
					return acp.later
				end,
			})
			local turn: Turn
			c:send_prompt(id, "permission-then-cancel", function(t: Turn)
				turn = t
			end)
			assert(c:run_until(function(): boolean
				return #c.permissions > 0
			end, 5000))
			c:cancel(id)
			assert(c:run_until(function(): boolean
				return turn ~= nil
			end, 5000))
			assert.are.equal("cancelled", turn.stop_reason)
			assert.are.equal('{"outcome":{"outcome":"cancelled"}}', turn.text)
			c:close()
		end)

		it("answers cancelled when the agent cancels one", function()
			local c, id = session(nil, {
				on_permission = function(): any
					return acp.later
				end,
			})
			assert.are.equal('{"outcome":{"outcome":"cancelled"}}', prompt(c, id, "agent-cancels-permission").text)
			assert.are.equal(0, #c.permissions)
			c:close()
		end)

		it("cancels when there is no reject option, and refuses a request without options", function()
			local c = acp.client.new(fake(function(): {string}
				return {}
			end))
			local transport = c.transport as Fake
			transport.lines = {
				json.encode({
					jsonrpc = "2.0",
					id = 1,
					method = "session/request_permission",
					params = { sessionId = "s1", options = { { optionId = "ok", kind = "allow_once" } } },
				}),
				json.encode({ jsonrpc = "2.0", id = 2, method = "session/request_permission", params = {} }),
			}
			c:poll()
			assert.are.same({ outcome = { outcome = "cancelled" } }, transport.written[1].result)
			assert.are.equal(-32602, (transport.written[2].error as {string: any}).code)
		end)
	end)

	describe("MCP over ACP", function()
		local server = acp.mcp.server({
			name = "calc",
			tools = {
				{
					name = "add",
					description = "Adds x and y",
					handler = function(arguments: {string: any}): any
						return tostring((arguments.x as number) + (arguments.y as number))
					end,
				},
			},
		})

		it("routes mcp/message to an acp.mcp server", function()
			local c, id = session(nil, { mcp = { calc = server } })
			local listed = json.decode(prompt(c, id, "mcp tools/list").text) as {string: any}
			assert.are.equal("add", ((listed.result as {string: any}).tools as {{string: any}})[1].name)
			local called = prompt(c, id, 'mcp tools/call {"name":"add","arguments":{"x":2,"y":3}}').text
			assert.are.equal('{"result":{"content":[{"text":"5","type":"text"}],"resultType":"complete"}}', called)
			local unknown = prompt(c, id, 'mcp tools/call {"name":"nope"}').text
			assert.are.equal('{"error":{"code":-32602,"message":"Unknown tool: nope"}}', unknown)
			c:close()
		end)

		it("routes mcp/message to a function, which may answer later or with nothing", function()
			local held: McpContext
			local c, id = session(nil, {
				mcp = {
					f = function(method: string, params: any, context: McpContext): any, Error
						if method == "later" then
							held = context
							return acp.later
						elseif method == "nothing" then
							return nil
						elseif method == "fail" then
							return nil, { code = 5, message = "no" } as Error
						elseif method == "bare" then
							return nil, {} as Error
						end
						return { method = method, params = params, tool_call = context.tool_call_id }
					end,
				},
			})
			assert.are.equal('{"result":{"method":"x","params":[1]}}', prompt(c, id, "mcp x [1]").text)
			assert.are.equal('{"result":null}', prompt(c, id, "mcp nothing").text)
			assert.are.equal('{"error":{"code":5,"message":"no"}}', prompt(c, id, "mcp fail").text)
			assert.are.equal('{"error":{"code":-32603,"message":"error"}}', prompt(c, id, "mcp bare").text)
			local turn: Turn
			c:send_prompt(id, "mcp later", function(t: Turn)
				turn = t
			end)
			assert(c:run_until(function(): boolean
				return held ~= nil
			end, 5000))
			held:respond({ late = true })
			assert(c:run_until(function(): boolean
				return turn ~= nil
			end, 5000))
			assert.are.equal('{"result":{"late":true}}', turn.text)
			c:close()
		end)

		it("lets a context fail later", function()
			local c, id = session(nil, {
				mcp = {
					f = function(_: string, _: any, context: McpContext): any, Error
						context:fail(7, "later failure")
						return acp.later
					end,
				},
			})
			assert.are.equal('{"error":{"code":7,"message":"later failure"}}', prompt(c, id, "mcp x").text)
			c:close()
		end)

		it("refuses an unknown server", function()
			local c, id = session()
			assert.are.equal('{"code":-32602,"message":"unknown MCP server nope"}', prompt(c, id, "mcp-unknown").text)
			c:close()
		end)
	end)

	describe("the event loop", function()
		it("answers requests it doesn't handle with method not found", function()
			local c, id = session()
			assert.are.equal(
				'{"code":-32601,"message":"method not found: fs/read_text_file"}',
				prompt(c, id, "unknown-method").text
			)
			c:close()
		end)

		it("reports lines that aren't JSON-RPC, passes on unknown notifications and joins split lines", function()
			local notes: {any} = {}
			local c, id, errors = session(nil, {
				on_notification = function(method: string, params: any)
					notes[#notes + 1] = { method, params }
				end,
			})
			assert.are.equal("split", prompt(c, id, "garbage").text)
			assert.are.same({
				"not JSON (json: unexpected character at byte 1): this is not json",
				"not a JSON-RPC message: [1,2]",
				"not a JSON-RPC message: 42",
				'not a JSON-RPC message: {"jsonrpc":"2.0"}',
				'a response to no request: {"jsonrpc":"2.0","id":99999,"result":{}}',
				"session/update without a sessionId and an update",
			}, errors)
			assert.are.same({ { "x/custom", { n = 1 } } }, notes)
			c:close()
		end)

		it("works without an on_error", function()
			local c = acp.client.new(fake(function(): {string}
				return { "junk" }
			end))
			c:notify("x", {})
			c:poll()
		end)

		it("reports a write that fails", function()
			local errors: {string} = {}
			local transport = fake(function(): {string}
				return {}
			end)
			transport.broken = true
			local c = acp.client.new(transport, {
				on_error = function(message: string)
					errors[#errors + 1] = message
				end,
			})
			c:notify("x")
			assert.are.same({ "cannot write to the agent: broken pipe" }, errors)
		end)

		it("runs until the predicate holds or the time is up", function()
			local c = start()
			assert.is_true(c:run_until(function(): boolean
				return true
			end))
			local ok, reason = c:run_until(function(): boolean
				return false
			end, 50)
			assert.is_false(ok)
			assert.are.equal("timeout", reason)
			c:close()
		end)

		it("reaches methods it doesn't wrap", function()
			local c, id = session()
			local result, err, rpc_err = c:call("session/set_mode", { sessionId = id, modeId = "x" })
			assert.is_nil(result)
			assert.are.equal("session/set_mode failed: method not found: session/set_mode (-32601)", err)
			assert.are.equal(-32601, rpc_err.code)
			local answer: any
			c:request("session/close", { sessionId = id }, function(r: any)
				answer = r
			end)
			assert(c:run_until(function(): boolean
				return answer ~= nil
			end, 5000))
			assert.are.same({}, answer)
			c:close()
		end)

		it("fails waiting requests when it closes, and stops polling", function()
			local c, id = session()
			local message: string
			c:send_prompt(id, "hang", function(_: Turn, m: string)
				message = m
			end)
			assert.is_not_nil(c:close(500))
			assert.are.equal("session/prompt: the client was closed", message)
			local running, reason = c:poll()
			assert.is_false(running)
			assert.are.equal("the client was closed", reason)
			local _, err = c:call("session/new", { cwd = "/" })
			assert.are.equal("session/new: the client was closed", err)
		end)

		it("says why an agent can't start", function()
			local c, err = acp.spawn({ command = { "acp-no-such-agent" } })
			assert.is_nil(c)
			assert.are.equal("cannot start acp-no-such-agent: not found on PATH", err)
		end)
	end)
end)
