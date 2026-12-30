<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="brand/logo-dark.svg">
    <img alt="lua-acp-client" src="brand/logo-light.svg" width="336">
  </picture>
</p>

# lua-acp-client

An [Agent Client Protocol](https://agentclientprotocol.com) (ACP) client for [LuaJIT](https://luajit.org). ACP has
two sides: the **agent** is the coding assistant that does the work, and the **client** is the program that starts it
and talks to it, as an editor does. This library is the client side, so your Lua program can drive **any coding agent
that speaks ACP**: Claude Code, Codex, Gemini CLI, Cursor, OpenCode, Pi and [many more](#agents). It starts
the agent over stdio, sets up sessions, sends prompts and streams the replies. It answers the agent's permission requests
and calls to MCP servers your program provides, and all of it runs on one event loop your program drives, so a game,
an editor or a test runner keeps doing its own work while the agent thinks.

It is pure LuaJIT: child processes go through the FFI, so there is no C to compile, and the rock has no
dependencies. The agent is a separate program you install yourself; some agents need Node.js (see [Agents](#agents)). It is written in [Teal](https://teal-language.org) and installed as plain Lua.

```lua
local acp = require("acp")

local agent = assert(acp.spawn({
	-- the agent to start: Claude Code here, or any other agent's command from the Agents section
	command = { "npx", "@agentclientprotocol/claude-agent-acp" },
	on_update = function(update)
		if update.sessionUpdate == "agent_message_chunk" and update.content.type == "text" then
			io.write(update.content.text)
		end
	end,
}))
assert(agent:initialize())
local session = assert(agent:new_session({ cwd = "/path/to/project" }))
local turn = assert(agent:prompt(session.id, "What does this project do?"))
print("\n" .. turn.stop_reason)
agent:close()
```

- [Why](#why)
- [Agents](#agents)
- [Requirements](#requirements)
- [Install](#install)
- [Quick start](#quick-start)
  - [Run the example](#run-the-example)
  - [Keep your own loop running](#keep-your-own-loop-running)
  - [Give the agent tools](#give-the-agent-tools)
  - [Permission requests](#permission-requests)
- [API](#api)
  - [`acp`](#acp)
  - [`acp.client`](#acpclient): [options](#client-options), [methods](#client-methods),
    [permission requests](#permissionrequest), [MCP contexts](#mcpcontext)
  - [`acp.mcp`](#acpmcp)
  - [`acp.rpc`](#acprpc)
  - [`acp.process`](#acpprocess)
  - [`acp.json`](#acpjson)
- [What it leaves out](#what-it-leaves-out)
- [Limits](#limits)
- [License](#license)

## Why

Every Lua ACP client so far lives inside an editor and uses its event loop. This one stands alone: anything running
on LuaJIT (a plain script, a [LÖVE](https://love2d.org) game, a test runner) can start an agent, prompt it and offer
it tools of its own.

## Agents

Pass the agent's command as `command`; nothing else in your program changes from one agent to another. Most agents
speak ACP themselves. Claude Code, Codex and Pi don't: each has an adapter (for Claude Code and Codex, published by the
ACP project) that speaks ACP on one side and the agent's own protocol on the other. The adapters are npm packages,
and the agent itself must be installed too.

| Agent               | `command` once installed                               | Without installing it                                         | Node.js                                                                 |
| ------------------- | ------------------------------------------------------ | ------------------------------------------------------------- | ----------------------------------------------------------------------- |
| Claude Code         | `{ "claude-agent-acp" }`                               | `{ "npx", "@agentclientprotocol/claude-agent-acp" }`          | Yes (adapter)                                                           |
| Codex               | `{ "codex-acp" }`                                      | `{ "npx", "@agentclientprotocol/codex-acp" }`                 | Yes (adapter)                                                           |
| Gemini CLI          | `{ "gemini", "--acp" }`                                | `{ "npx", "@google/gemini-cli", "--acp" }`                    | Yes                                                                     |
| GitHub Copilot CLI  | `{ "copilot", "--acp" }`                               | `{ "npx", "@github/copilot", "--acp" }`                       | Yes                                                                     |
| Cursor              | `{ "cursor-agent", "acp" }`                            | —                                                             | No                                                                      |
| OpenCode            | `{ "opencode", "acp" }`                                | `{ "npx", "opencode-ai", "acp" }`                             | Only for npx                                                            |
| Command Code        | `{ "cmd", "acp" }`                                     | `{ "npx", "command-code", "acp" }`                            | Yes                                                                     |
| Pi (through pi-acp) | `{ "pi-acp" }`                                         | `{ "npx", "pi-acp" }`                                         | Yes (adapter)                                                           |
| Kilo                | `{ "kilo", "acp" }`                                    | `{ "npx", "@kilocode/cli", "acp" }`                           | Only for npx                                                            |
| Amp                 | `{ "amp-acp" }`                                        | —                                                             | No                                                                      |
| Cline               | `{ "cline", "--acp" }`                                 | `{ "npx", "cline", "--acp" }`                                 | Only for npx                                                            |
| Goose               | `{ "goose", "acp" }`                                   | —                                                             | No                                                                      |
| Factory Droid       | `{ "droid", "exec", "--output-format", "acp-daemon" }` | `{ "npx", "droid", "exec", "--output-format", "acp-daemon" }` | Only for npx                                                            |
| Qwen Code           | `{ "qwen", "--acp" }`                                  | `{ "npx", "@qwen-code/qwen-code", "--acp" }`                  | Yes                                                                     |
| Kimi Code           | `{ "kimi", "acp" }`                                    | `{ "npx", "@moonshot-ai/kimi-code", "acp" }`                  | Yes                                                                     |
| Kiro CLI            | `{ "kiro-cli", "acp" }`                                | —                                                             | No                                                                      |
| Mistral Vibe        | `{ "vibe-acp" }`                                       | —                                                             | No                                                                      |
| Augment (Auggie)    | `{ "auggie", "--acp" }`                                | `{ "npx", "@augmentcode/auggie", "--acp" }`                   | Yes                                                                     |
| Junie               | `{ "junie", "--acp=true" }`                            | —                                                             | No                                                                      |
| Grok Build          | `{ "grok", "agent", "stdio" }`                         | `{ "npx", "@xai-official/grok", "agent", "stdio" }`           | Only for npx                                                            |
| Devin               | `{ "devin", "acp" }`                                   | —                                                             | No                                                                      |
| Any other           | its ACP command                                        |                                                               | see the [ACP registry](https://github.com/agentclientprotocol/registry) |

`command` is any program and its arguments, so **anything that starts the agent works**: a name on `PATH`, a full path,
a package manager's runner, a wrapper script. This library never runs `npx` or installs anything itself. The `npx`
forms above fetch the agent on first use; to pin a version or run without network access, install it yourself, any of
these ways:

```sh
npm install --global @agentclientprotocol/claude-agent-acp      # on PATH for every project
npm install --save-dev @agentclientprotocol/claude-agent-acp    # a dependency of your repo, version in its lockfile
```

```lua
acp.spawn({ command = { "claude-agent-acp" } }) -- installed globally, on PATH
acp.spawn({ command = { "/opt/agents/bin/claude-agent-acp" } }) -- a full path
acp.spawn({ command = { "./node_modules/.bin/claude-agent-acp" } }) -- your repo's own dependency
acp.spawn({ command = { "pnpm", "exec", "claude-agent-acp" } }) -- or through your package manager
acp.spawn({ command = { "sh", "-c", "exec my-agent-wrapper --acp" } }) -- or any script that ends up running it
```

A relative path is resolved from the process's current directory, or from `cwd` when you pass one to `acp.spawn`.

**Node.js is not needed by this library.** It is needed by the agents marked **Yes**, which are Node programs
(Claude Code, Codex and Pi among them, because their ACP adapters are), and by any agent
you start through `npx`. Agents marked **Only for npx** ship a native program through npm: npm needs Node to install them,
but once installed they run without it. Agents marked **No** don't use npm at all. Each agent signs in with its own tools (for
example `claude` or `codex login`) before you start it; this client doesn't handle authentication. Agents differ in
what they offer: check `initialize`'s `agentCapabilities` (for example `mcpCapabilities.acp`, below) rather than
assuming.

The Claude Code and Codex adapters were run against this library. The other commands come from the
[ACP registry](https://github.com/agentclientprotocol/registry) and each agent's own docs, and haven't been run with it.
Commands and package names change between agent releases; check the agent's own docs if one fails to start.

## Requirements

- **LuaJIT 2.1.** Plain Lua 5.1 to 5.4 can't load it: `require("acp")` fails with a message saying so. LÖVE's LuaJIT
  works too, inside a game.
- **macOS or Linux.** Windows is not supported.
- **An agent** to talk to: any that speaks ACP ([Agents](#agents)). Claude Code and Codex go through adapters that
  need **Node.js**; agents with ACP built in don't. Each agent signs in with its own tools; this client doesn't do
  authentication.

## Install

```sh
luarocks --lua-version 5.1 install lua-acp-client
```

`--lua-version 5.1` installs it for LuaJIT if your LuaRocks defaults to another Lua. Each module's Teal source is
installed beside its Lua, so a Teal project type-checks against it with no extra declarations.

## Quick start

### Run the example

The rock installs [`examples/prompt.lua`](examples/prompt.lua) in the `examples` folder under `luarocks show --rock-dir lua-acp-client`. It gives
the agent an `add` tool, sends one prompt and prints the reply as it streams:

```sh
luajit examples/prompt.lua "What is 2 + 3? Use the add tool." npx @agentclientprotocol/claude-agent-acp
```

### Keep your own loop running

`prompt` waits for the turn to end, running the event loop as it waits. A program with its own loop sends the prompt
with `send_prompt` and calls `poll` once a frame instead:

```lua
local turn
agent:send_prompt(session.id, "Write a haiku about frames.", function(t, err)
	turn = t or error(err)
end)

-- in love.update, or your own loop:
agent:poll(0) -- handles whatever the agent sent, without waiting
if turn then
	print(turn.text)
end
```

`run_until(done, timeout_ms)` runs the loop until `done()` returns true, the agent exits or the time runs out.

### Give the agent tools

Agents that support MCP over ACP (`mcpCapabilities.acp`) can call MCP servers your program provides, through the ACP
connection itself: no extra process or port. `acp.mcp` makes a server from a table of tools:

```lua
local tools = acp.mcp.server({
	name = "game",
	version = "1.0.0",
	tools = {
		{
			name = "score",
			description = "The player's current score",
			handler = function()
				return tostring(game.score)
			end,
		},
	},
})

local agent = assert(acp.spawn({ command = { "codex-acp" }, mcp = { game = tools } }))
assert(agent:initialize())
local session = assert(agent:new_session({ cwd = "/tmp" })) -- offers `game` to the agent
```

`new_session` fails with a clear message when the agent doesn't support MCP over ACP; pass `acp_servers = {}` to
start the session without your servers, or check `agent:supports("mcpCapabilities.acp")` first. A tool that needs
time (say, to step the game a few frames) returns `acp.later` and answers through its context later:

```lua
handler = function(arguments, context)
	game.after_frames(arguments.frames, function()
		context:respond({ content = { { type = "text", text = "done" } } })
	end)
	return acp.later
end
```

Your program can still give the agent ordinary MCP servers (stdio or HTTP) with `mcp_servers`, and `acp.mcp` serves
stdio too (`server:serve()`), so the same tool table can run as its own process.

### Permission requests

Before running a tool, an agent may ask permission. By default every request is rejected. `on_permission` decides
instead: return an `optionId` to choose it, nil to reject, or `acp.later` to answer later.

```lua
on_permission = function(request)
	if request.tool_call.kind == "read" then
		return request:option("allow_once")
	end
	return nil -- reject
end
```

## API

### `acp`

`require("acp")` returns every module, plus:

| Field                  | What it is                                                                     |
| ---------------------- | ------------------------------------------------------------------------------ |
| `acp.spawn(options)`   | `acp.client.spawn`: starts an agent and returns a client, or nil and a message |
| `acp.later`            | What a handler returns when it will answer later                               |
| `acp.VERSION`          | The rock's version                                                             |
| `acp.client` and so on | The modules below                                                              |

Errors follow one rule. Calls that can fail for reasons outside your program (the agent refused, exited or timed out)
return nil (or false) and a message, and for an error from the agent also the JSON-RPC error object
(`{ code, message, data }`). Misuse, such as a missing `cwd`, raises.

### `acp.client`

#### Client options

`acp.spawn(options)` (or `acp.client.spawn`) takes:

| Option            | What it does                                                                                                |
| ----------------- | ----------------------------------------------------------------------------------------------------------- |
| `command`         | The agent's command and arguments: `{ "npx", "@agentclientprotocol/claude-agent-acp" }`. Looked up on PATH  |
| `cwd`, `env`      | The agent process's working directory, and variables to set (a string) or remove (`false`)                  |
| `stderr`          | `"inherit"` (default), `"pipe"` (to `on_stderr`, and its end is quoted when the agent exits) or `"null"`    |
| `client_info`     | `{ name, version }` sent in `initialize`. Default: `lua-acp-client` and its version                         |
| `on_update`       | `function(update, session_id)`, for every `session/update`: message chunks, tool calls, plans...            |
| `on_permission`   | `function(request)`: see [`PermissionRequest`](#permissionrequest). Absent: every request is rejected       |
| `mcp`             | MCP servers your program provides over ACP, by name: `acp.mcp` servers or functions (below)                 |
| `on_stderr`       | `function(text)`, with `stderr = "pipe"`                                                                    |
| `on_error`        | `function(message)`, for protocol problems: lines that aren't JSON-RPC, handlers that raised, failed writes |
| `on_notification` | `function(method, params)`, for notifications the client doesn't handle                                     |

A function in `mcp` is called as `handler(method, params, context)` and returns the MCP result, nil and an error
(`{ code, message }`), or `acp.later`.

Message chunks the agent sends outside a prompt's turn (some agents send text before the first prompt) are dropped;
other updates always reach `on_update`.

`acp.client.new(transport, options)` makes a client over something that is already running the agent: any object
with `write`, `poll`, `status`, `stop` and `stdout_closed` like an [`acp.process`](#acpprocess) process.

#### Client methods

| Method                                                                      | What it does                                                                                                                                                                                              |
| --------------------------------------------------------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `client:initialize([{ timeout_ms }])`                                       | Sends `initialize` (protocol version 1, no file system or terminal) and returns the agent's response; also kept as `client.agent`. Fails if the agent speaks another protocol version                     |
| `client:supports(path)`                                                     | Whether `agentCapabilities.<path>` is set: `"mcpCapabilities.acp"`, `"sessionCapabilities.close"`, `"loadSession"`...                                                                                     |
| `client:new_session({ cwd, mcp_servers, acp_servers })`                     | Sends `session/new` and returns `{ id, modes, config_options, result }`. Offers the `mcp` servers named in `acp_servers` (default: all). If the agent wants a sign-in, the message lists its auth methods |
| `client:prompt(session_id, prompt, [options])`                              | Sends `session/prompt` and runs the loop until the turn ends. `prompt` is text or a list of ACP content blocks. Returns the [turn](#turns). `options`: `timeout_ms` (default: none), `on_update`          |
| `client:send_prompt(session_id, prompt, callback, [on_update])`             | Sends the prompt and returns its request id at once; `callback(turn)` or `callback(nil, message, err)` when it ends                                                                                       |
| `client:cancel(session_id)`                                                 | Sends `session/cancel` and answers that session's pending permission requests with "cancelled". The agent ends the turn with stop reason `cancelled`                                                      |
| `client:cancel_request(id)`                                                 | Sends `$/cancel_request` for one of your requests                                                                                                                                                         |
| `client:close_session(session_id, [{ timeout_ms }])`                        | Sends `session/close`, when the agent offers it. Returns true, or false and a message                                                                                                                     |
| `client:set_config_option(session_id, id, value)`                           | Sends `session/set_config_option` (a value id, or a boolean) and returns the session's config options                                                                                                     |
| `client:poll([timeout_ms])`                                                 | Handles what the agent sent, waiting up to `timeout_ms` (default 0; negative: no limit). Returns true while the agent runs, false and why once it has exited                                              |
| `client:run_until(done, [timeout_ms])`                                      | Runs the loop until `done()` is true (true), the agent exits (false, why) or the time runs out (false, `"timeout"`)                                                                                       |
| `client:call(method, params, [{ timeout_ms }])`                             | Any other request, waiting for the answer: `session/set_mode`, `authenticate`...                                                                                                                          |
| `client:request(method, params, callback)`, `client:notify(method, params)` | The same without waiting, and notifications                                                                                                                                                               |
| `client:close([grace_ms])`                                                  | Stops the agent and everything it started, fails requests still waiting and returns how it ended                                                                                                          |

The blocking calls wait 60 seconds by default (`npx` may download the agent first), except `prompt`, which waits as
long as the turn takes. When a prompt times out, the client cancels the turn.

<a id="turns"></a>A turn has `stop_reason` (`end_turn`, `max_tokens`, `max_turn_requests`, `refusal` or `cancelled`),
`text` (the agent's text chunks during the turn, joined), `session_id` and `result` (the raw response).

#### `PermissionRequest`

What `on_permission` gets for a `session/request_permission`:

| Field or method        | What it is                                                                                            |
| ---------------------- | ----------------------------------------------------------------------------------------------------- |
| `session_id`           | The session                                                                                           |
| `tool_call`            | The tool call the agent wants to make: `toolCallId`, `title`, `kind`, `rawInput`...                   |
| `options`              | Each with `optionId`, `name` and `kind`: `allow_once`, `allow_always`, `reject_once`, `reject_always` |
| `request:option(kind)` | The `optionId` of the option of that kind, or nil                                                     |
| `request:select(id)`   | Chooses an option (for an answer given later)                                                         |
| `request:reject()`     | Chooses `reject_once`, else `reject_always`, else cancels                                             |
| `request:cancel()`     | Answers "cancelled"                                                                                   |

A request answered later is also answered "cancelled" when you cancel its turn or the agent withdraws it.

#### `McpContext`

What an MCP handler gets as `context`: `server` (its name), `session_id`, `tool_call_id`, `params` (the raw
`mcp/message` params), and `context:respond(result)` and `context:fail(code, message)` for answers given later.

### `acp.mcp`

`acp.mcp.server({ name, version, instructions, tools })` makes a server. Each tool has `name`, `description`,
`input_schema` (a JSON Schema; default: an object with no properties) and `handler(arguments, context)`, and may
have `title`, `output_schema` and `annotations`. A handler returns text, a `CallToolResult` table
(`{ content = {...}, structuredContent = ... }`) or `acp.later`; an error it raises becomes a result with
`isError = true`, so the model sees what went wrong.

The server answers MCP 2026-07-28's `server/discover`, `tools/list` and `tools/call`, and the older `initialize`
(2025-06-18 and 2025-11-25) and `ping`.

| Method                                   | What it does                                                                         |
| ---------------------------------------- | ------------------------------------------------------------------------------------ |
| `server:handle(method, params, context)` | Answers one request: the result, nil and an error, or `acp.later`                    |
| `server:serve([input], [output])`        | Serves MCP's stdio transport until `input` ends (default `io.stdin` and `io.stdout`) |

### `acp.rpc`

JSON-RPC 2.0 over newline-delimited JSON, with no I/O of its own. `acp.rpc.new({ send, on_error })` makes a
connection that sends lines with `send(text)`; give it what arrives with `connection:feed(text)`, in any pieces.

| Method                                           | What it does                                                                                                                                    |
| ------------------------------------------------ | ----------------------------------------------------------------------------------------------------------------------------------------------- |
| `connection:request(method, params, callback)`   | Sends a request and returns its id; `callback(result)` or `callback(nil, err)`                                                                  |
| `connection:notify(method, params)`              | Sends a notification                                                                                                                            |
| `connection:on_request(method, handler)`         | `handler(params, request)` returns a result, nil and an error, or `acp.later` (then `request:respond(result)` or `request:fail(code, message)`) |
| `connection:on_notification(method, handler)`    | `handler(params)`                                                                                                                               |
| `connection:cancel(id)`, `connection:forget(id)` | Sends `$/cancel_request` for a request; drops its callback                                                                                      |
| `connection:close(message)`                      | Fails every waiting request with `message`                                                                                                      |

Requests for methods with no handler get "method not found". Lines that aren't JSON-RPC, blank lines and answers to no
request never raise: they are reported to `on_error` (blank lines are skipped). When the peer sends
`$/cancel_request` for a request answered later, its `request.on_cancel` is called, or it is answered with error
-32800. Error codes are in `acp.rpc` (`METHOD_NOT_FOUND`, `REQUEST_CANCELLED`, `AUTH_REQUIRED`...).

### `acp.process`

Child processes with non-blocking pipes, through the FFI. `acp.process.spawn({ command, cwd, env, stderr })` starts
one and returns it, or nil and a message (for example `cannot start foo: not found on PATH`).

| Method                     | What it does                                                                                            |
| -------------------------- | ------------------------------------------------------------------------------------------------------- |
| `p:write(data)`            | Queues data for stdin and writes what the pipe takes now. False and a message once the child can't read |
| `p:poll(timeout_ms)`       | Waits for output (or room in stdin), writes queued input and returns `{ stdout, stderr }`, or nil       |
| `p:pending()`              | Bytes queued for stdin                                                                                  |
| `p:close_stdin()`          | Closes stdin, telling the child to finish                                                               |
| `p:status()`, `p:wait(ms)` | How it ended (`{ code }` or `{ signal }`), or nil while it runs                                         |
| `p:stop([grace_ms])`       | SIGTERM to its process group, then SIGKILL after `grace_ms` (default 2000); closes the pipes            |

`p.pid`, `p.stdout_closed` and `p.exit` are fields. `acp.process.now()` is a monotonic clock in milliseconds and
`acp.process.sleep(ms)` waits.

### `acp.json`

| Function                          | What it does                                                                                                      |
| --------------------------------- | ----------------------------------------------------------------------------------------------------------------- |
| `json.decode(text)`               | Decodes one value; raises `json: <what> at byte <n>` on bad text. `null` is `json.null`; an empty array is marked |
| `json.encode(value)`              | One line, object keys sorted. A table with a `[1]` or an array mark is an array; any other is an object           |
| `json.array(t)`, `json.object(t)` | Marks `t` so an empty one encodes as `[]` (or `{}`)                                                               |
| `json.is_array(t)`, `json.null`   | Whether `t` encodes as an array; the null value                                                                   |

## What it leaves out

It offers the agent no file system (`fs/*`) and no terminal (`terminal/*`), and doesn't load, list or resume sessions
or authenticate: an agent that needs a sign-in says so in `new_session`'s error, with its auth methods, and is signed
in with its own tools. `call` and `request` reach any method it doesn't wrap. MCP over ACP is still a draft in the
protocol and may change.

## Limits

- **LuaJIT on macOS or Linux only.** It is tested on macOS (arm64) and Linux (x86_64 and arm64).
- **One process per agent, over stdio.** Other transports can use `acp.client.new` with an object of their own.
- **SIGPIPE.** The first `spawn` sets SIGPIPE to ignored if it was at its default, so a write to an agent that has
  exited fails instead of killing your program. A handler your program set is left alone.
- **Process groups.** Each agent runs in a process group of its own, and `close` signals the whole group, so what the
  agent started (`npx` starts node, which starts the agent) stops with it. A program the agent moves into another
  group or session is not stopped.
- **The loop is yours.** Nothing happens between calls: call `poll` (or a blocking call) often, or the agent's output
  waits in the pipe.

## License

[MIT](LICENSE)
