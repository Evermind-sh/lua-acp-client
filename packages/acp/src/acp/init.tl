-- lua-acp-client: an Agent Client Protocol client for LuaJIT. `require("acp")` gives every module; each can also be
-- required on its own (`acp.client`, `acp.rpc`, `acp.json`, `acp.process`, `acp.mcp`).
local client = require("acp.client")
local json = require("acp.json")
local mcp = require("acp.mcp")
local process = require("acp.process")
local rpc = require("acp.rpc")

local record acp
	client: client
	json: json
	mcp: mcp
	process: process
	rpc: rpc

	-- The rock's version; the release writes it.
	VERSION: string
	-- The marker a handler returns when it will answer later (`rpc.later`).
	later: rpc.Later
	-- Starts an agent and returns a client for it (`client.spawn`).
	spawn: function(options: client.ClientOptions): client.Client, string
end

acp.client = client
acp.json = json
acp.mcp = mcp
acp.process = process
acp.rpc = rpc
acp.VERSION = client.VERSION
acp.later = rpc.later
acp.spawn = client.spawn

return acp
