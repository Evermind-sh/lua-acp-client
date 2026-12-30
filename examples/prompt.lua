-- Starts an ACP agent, gives it one tool over MCP over ACP (when the agent supports that), sends one prompt and
-- prints the reply as it streams. Permission requests are printed and rejected.
--
--   luajit examples/prompt.lua "<prompt>" <agent command...>
--   luajit examples/prompt.lua "What is 2 + 3? Use the add tool." npx @agentclientprotocol/claude-agent-acp
local acp = require("acp")

local text = assert(arg[1], 'usage: luajit examples/prompt.lua "<prompt>" <agent command...>')
local command = {}
for i = 2, #arg do
	command[#command + 1] = arg[i]
end
assert(#command > 0, "no agent command")

local calculator = acp.mcp.server({
	name = "calculator",
	version = "1.0.0",
	tools = {
		{
			name = "add",
			description = "Adds two numbers",
			input_schema = {
				type = "object",
				properties = { x = { type = "number" }, y = { type = "number" } },
				required = { "x", "y" },
			},
			handler = function(arguments)
				return tostring(arguments.x + arguments.y)
			end,
		},
	},
})

local agent = assert(acp.spawn({
	command = command,
	mcp = { calculator = calculator },
	on_update = function(update)
		if update.sessionUpdate == "agent_message_chunk" and update.content.type == "text" then
			io.write(update.content.text)
			io.flush()
		elseif update.sessionUpdate == "tool_call" then
			print(("\n[tool] %s"):format(update.title))
		end
	end,
	on_permission = function(request)
		print(("\n[permission] %s: rejected"):format(request.tool_call.title or "?"))
		return nil
	end,
	on_error = function(message)
		io.stderr:write("[acp] ", message, "\n")
	end,
}))

local info = assert(agent:initialize())
print(("agent: %s %s"):format(info.agentInfo and info.agentInfo.name or "?", info.agentInfo and info.agentInfo.version or ""))
-- offer the calculator only to an agent that can call it
local servers
if not agent:supports("mcpCapabilities.acp") then
	servers = {}
end
local session = assert(agent:new_session({ cwd = os.getenv("PWD") or "/", acp_servers = servers }))
local turn = assert(agent:prompt(session.id, text))
print(("\nstop reason: %s"):format(turn.stop_reason))
agent:close()
