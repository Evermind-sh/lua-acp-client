-- Starts an ACP agent, gives it one tool over MCP over ACP (when the agent supports that), sends one prompt and
-- prints the reply as it streams. Permission requests are printed and rejected.
--
--   luajit examples/prompt.lua "<prompt>" <ACP registry id, or agent command...>
--   luajit examples/prompt.lua "What is 2 + 3? Use the add tool." claude-acp
--   luajit examples/prompt.lua "What is 2 + 3? Use the add tool." npx -y @agentclientprotocol/claude-agent-acp
--
-- A registry id needs the agent installed (the error says how); a command such as the npx one above is yours to run.
local acp = require("acp")

local text = assert(arg[1], 'usage: luajit examples/prompt.lua "<prompt>" <agent id or command...>')
local command = {}
for i = 2, #arg do
	command[#command + 1] = arg[i]
end
assert(#command > 0, "no agent")

-- one word is a registry id (or a program); more are a command
local agent = #command == 1 and command[1] or command
local launch = assert(acp.resolve(agent))
print(("starting %s: %s"):format(launch.id or "agent", table.concat(launch.command, " ")))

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

local client = assert(acp.spawn({
	command = launch.command,
	env = launch.env,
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

local info = assert(client:initialize())
print(("agent: %s %s"):format(info.agentInfo and info.agentInfo.name or "?", info.agentInfo and info.agentInfo.version or ""))
-- offer the calculator only to an agent that can call it
local servers
if not client:supports("mcpCapabilities.acp") then
	servers = {}
end
local session = assert(client:new_session({ cwd = os.getenv("PWD") or "/", acp_servers = servers }))
local turn = assert(client:prompt(session.id, text))
print(("\nstop reason: %s"):format(turn.stop_reason))
client:close()
