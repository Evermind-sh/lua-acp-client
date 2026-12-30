-- A fake ACP agent for the specs and the smoke test: speaks newline-delimited JSON-RPC on stdin and stdout, and
-- does what each prompt's text tells it to (see `PROMPTS`). Flags change how it starts:
--
--   --auth           session/new fails with "authentication required"
--   --no-acp         no MCP over ACP (mcpCapabilities.acp is false)
--   --close          offers session/close
--   --version=<n>    answers initialize with protocol version <n>
--   --early          sends a message chunk right after session/new, outside any turn
--   --mcp-early      calls the first ACP MCP server (tools/list) before answering session/new
--
-- It needs acp.json on LUA_PATH.
local json = require("acp.json")

local flags = {}
for _, a in ipairs(arg) do
	local name, value = a:match("^%-%-([%w-]+)=?(.*)$")
	if name then
		flags[name] = value ~= "" and value or true
	end
end

local next_id = 1000
local inbox = {}
local acp_server

-- When a list, what `send` writes is kept there and written later in one go.
local held

local function send(message)
	message.jsonrpc = "2.0"
	if held then
		held[#held + 1] = json.encode(message) .. "\n"
		return
	end
	io.stdout:write(json.encode(message), "\n")
	io.stdout:flush()
end

local function read()
	if #inbox > 0 then
		return table.remove(inbox, 1)
	end
	local line = io.stdin:read("*l")
	if not line then
		os.exit(0)
	end
	return json.decode(line)
end

-- Reads until a message `match` takes, keeping the others for later.
local function wait_for(match)
	local kept = {}
	while true do
		local message
		if #inbox > 0 then
			message = table.remove(inbox, 1)
		else
			local line = io.stdin:read("*l")
			if not line then
				os.exit(0)
			end
			message = json.decode(line)
		end
		if match(message) then
			for i = #kept, 1, -1 do
				table.insert(inbox, 1, kept[i])
			end
			return message
		end
		kept[#kept + 1] = message
	end
end

local function request(method, params)
	next_id = next_id + 1
	local id = next_id
	send({ id = id, method = method, params = params })
	return wait_for(function(m)
		return m.id == id and m.method == nil
	end), id
end

local function update(session, body)
	send({ method = "session/update", params = { sessionId = session, update = body } })
end

local function say(session, text)
	update(session, { sessionUpdate = "agent_message_chunk", content = { type = "text", text = text } })
end

local function permission(session)
	return {
		sessionId = session,
		toolCall = { toolCallId = "t1", title = "Write a file", kind = "edit" },
		options = json.array({
			{ optionId = "yes", name = "Allow", kind = "allow_once" },
			{ optionId = "always", name = "Always allow", kind = "allow_always" },
			{ optionId = "no", name = "Reject", kind = "reject_once" },
		}),
	}
end

local function mcp(session, method, params)
	local response = request("mcp/message", {
		serverId = acp_server and acp_server.serverId or "missing",
		requestId = "r1",
		method = method,
		params = params,
		sessionId = session,
	})
	return json.encode(response.result or response.error)
end

local last_init

-- What each prompt does, by its first word. Each returns the stop reason, or nil when it answered itself.
local PROMPTS = {
	hello = function(session)
		say(session, "Hel")
		say(session, "lo")
		update(session, { sessionUpdate = "agent_thought_chunk", content = { type = "text", text = "hmm" } })
		update(session, { sessionUpdate = "tool_call", toolCallId = "t1", title = "Look", status = "pending" })
		update(session, { sessionUpdate = "plan", entries = json.array({}) })
		update(session, { sessionUpdate = "agent_message_chunk", content = { type = "image", data = "", mimeType = "x" } })
		return "end_turn"
	end,
	init = function(session)
		say(session, json.encode(last_init))
		return "end_turn"
	end,
	permission = function(session)
		local response = request("session/request_permission", permission(session))
		say(session, json.encode(response.result or response.error))
		return "end_turn"
	end,
	["bad-permission"] = function(session)
		local response = request("session/request_permission", { sessionId = session })
		say(session, json.encode(response.error))
		return "end_turn"
	end,
	["permission-then-cancel"] = function(session)
		next_id = next_id + 1
		local id = next_id
		send({ id = id, method = "session/request_permission", params = permission(session) })
		wait_for(function(m)
			return m.method == "session/cancel"
		end)
		local response = wait_for(function(m)
			return m.id == id and m.method == nil
		end)
		say(session, json.encode(response.result))
		return "cancelled"
	end,
	["agent-cancels-permission"] = function(session)
		next_id = next_id + 1
		local id = next_id
		send({ id = id, method = "session/request_permission", params = permission(session) })
		send({ method = "$/cancel_request", params = { requestId = id } })
		local response = wait_for(function(m)
			return m.id == id and m.method == nil
		end)
		say(session, json.encode(response.result or response.error))
		return "end_turn"
	end,
	mcp = function(session, words)
		local params = words[3] and json.decode(words[3]) or nil
		say(session, mcp(session, words[2], params))
		return "end_turn"
	end,
	["mcp-unknown"] = function(session)
		local response = request("mcp/message", { serverId = "nope", requestId = "r1", method = "tools/list" })
		say(session, json.encode(response.error))
		return "end_turn"
	end,
	["wait-cancel"] = function(session)
		say(session, "working")
		wait_for(function(m)
			return m.method == "session/cancel"
		end)
		return "cancelled"
	end,
	["wait-cancel-request"] = function(_, _, id)
		wait_for(function(m)
			return m.method == "$/cancel_request" and m.params.requestId == id
		end)
		send({ id = id, error = { code = -32800, message = "request cancelled" } })
	end,
	["unknown-method"] = function(session)
		local response = request("fs/read_text_file", { sessionId = session, path = "/etc/hosts" })
		say(session, json.encode(response.error))
		return "end_turn"
	end,
	garbage = function(session)
		io.stdout:write("this is not json\n\n   \n[1,2]\n42\n{\"jsonrpc\":\"2.0\"}\n")
		io.stdout:write('{"jsonrpc":"2.0","id":99999,"result":{}}\n')
		io.stdout:write('{"jsonrpc":"2.0","method":"session/update","params":{"update":{}}}\r\n')
		io.stdout:write('{"jsonrpc":"2.0","method":"x/custom","params":{"n":1}}\n')
		-- one message in two writes, with a pause between
		local line = json.encode({
			jsonrpc = "2.0",
			method = "session/update",
			params = { sessionId = session, update = { sessionUpdate = "agent_message_chunk", content = { type = "text", text = "split" } } },
		})
		io.stdout:write(line:sub(1, 20))
		io.stdout:flush()
		os.execute("sleep 0.05")
		io.stdout:write(line:sub(21), "\n")
		io.stdout:flush()
		return "end_turn"
	end,
	big = function(session, words)
		say(session, string.rep("b", tonumber(words[2])))
		return "end_turn"
	end,
	length = function(session, _, _, text)
		say(session, tostring(#text))
		return "end_turn"
	end,
	crash = function()
		io.stderr:write("boom\n")
		io.stderr:flush()
		os.exit(3)
	end,
	error = function(_, _, id)
		send({ id = id, error = { code = -32603, message = "it broke", data = { why = "test" } } })
	end,
	hang = function()
		wait_for(function()
			return false
		end)
	end,
}

local handlers = {
	initialize = function(params)
		last_init = params
		return {
			protocolVersion = tonumber(flags.version) or 1,
			agentCapabilities = {
				loadSession = false,
				mcpCapabilities = { http = false, sse = false, acp = not flags["no-acp"] },
				sessionCapabilities = flags.close and { close = json.object({}) } or json.object({}),
			},
			authMethods = flags.auth and json.array({ { id = "login", name = "Log in" } }) or json.array({}),
			agentInfo = { name = "fake-agent", version = "1.0.0" },
		}
	end,
	["session/new"] = function(params)
		if flags.auth then
			return nil, { code = -32000, message = "Authentication required" }
		end
		for _, server in ipairs(params.mcpServers) do
			if server.type == "acp" then
				acp_server = acp_server or server
			end
		end
		if flags["mcp-early"] then
			mcp(nil, "tools/list")
		end
		return {
			sessionId = "s1",
			configOptions = json.array({
				{ id = "model", name = "Model", type = "select", currentValue = "small", options = json.array({}) },
			}),
		}, flags.early and function()
			say("s1", "early text")
			update("s1", { sessionUpdate = "available_commands_update", availableCommands = json.array({}) })
		end
	end,
	["session/close"] = function()
		return json.object({})
	end,
	["session/set_config_option"] = function(params)
		return { configOptions = json.array({ { id = params.configId, currentValue = params.value, type = params.type } }) }
	end,
}

while true do
	local message = read()
	if message.method == "session/prompt" then
		local blocks = message.params.prompt
		local text = blocks[1] and blocks[1].text or ""
		local words = {}
		for word in text:gmatch("%S+") do
			words[#words + 1] = word
		end
		local run = PROMPTS[words[1]] or PROMPTS.hello
		local stop = run(message.params.sessionId, words, message.id, text)
		if stop then
			send({ id = message.id, result = { stopReason = stop } })
		end
	elseif message.method and message.id ~= nil then
		local handler = handlers[message.method]
		if handler then
			local result, err_or_after = handler(message.params)
			if result then
				-- the response and what follows it in one write, so the client reads them together
				held = {}
				send({ id = message.id, result = result })
				if type(err_or_after) == "function" then
					err_or_after()
				end
				io.stdout:write(table.concat(held))
				io.stdout:flush()
				held = nil
			else
				send({ id = message.id, error = err_or_after })
			end
		else
			send({ id = message.id, error = { code = -32601, message = "method not found: " .. message.method } })
		end
	end
end
