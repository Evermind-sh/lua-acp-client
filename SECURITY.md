# Security policy

## Supported versions

Only the latest release receives fixes.

## Reporting a vulnerability

Report it privately through
[GitHub's private vulnerability reporting](https://github.com/Evermind-sh/lua-acp-client/security/advisories/new).
Don't open a public issue. Include the version, how to reproduce it and what it lets an attacker do. You will get a
reply within a week, and a fix or a plan once the report is confirmed.

## What to know when using it

- The agent you start runs with your user's permissions, and so does everything it starts. This client offers it no
  file system or terminal of its own, but most agents read files and run commands by themselves. Start only agents you
  trust, in a working directory you are happy for them to change.
- Permission requests are rejected unless your `on_permission` says otherwise. Allowing them is allowing the agent to
  run that tool.
- MCP tools your program offers run inside your program with the arguments the agent chooses. Check those arguments
  as you would any untrusted input.
- The agent inherits your program's environment unless you change it with `env`, including any secrets in it.

## How releases are protected

Releases run only through the repo's Release workflow, never from a laptop. See [docs/RELEASING.md](docs/RELEASING.md).
