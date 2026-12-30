# Contributing

Thanks for helping. This guide covers setting up the repo, making a change and getting it released.

## Before you start

- For a bug, [open an issue](https://github.com/Evermind-sh/lua-acp-client/issues/new/choose) with the agent you
  used, the smallest script that shows the problem, what it printed and what you expected.
- For a new feature or a change to the API, open an issue first so the approach can be agreed on before you write code.
- Small fixes (typos, a missing test case) can go straight to a pull request.

## Set up

You need:

- macOS or Linux.
- [LuaJIT](https://luajit.org) as `luajit` and [LuaRocks](https://luarocks.org) 3.12 or later as `luarocks`, both on
  your `PATH`.
- Node.js 24 (`.node-version` names it) and pnpm, for the build tools only. `corepack enable` installs the pnpm version
  `package.json` names.

```sh
git clone https://github.com/Evermind-sh/lua-acp-client.git
cd lua-acp-client
pnpm install
tools/setup.sh
```

`tools/setup.sh` installs the pinned Lua tools (tl, busted and luacov) into `lua_modules/`. Running it again skips what
is already there.

`pnpm install` will not install a version published less than a day ago or one published with weaker trust than earlier
versions, and no dependency may run install scripts (`pnpm-workspace.yaml`). If an install fails on one of those checks,
say so in your pull request rather than turning the check off.

## Layout

```
packages/acp/
  src/acp/              the rock's modules, in Teal
    init.tl               require("acp"): every module
    client.tl             the ACP client: sessions, prompts, permission requests, MCP over ACP
    rpc.tl                JSON-RPC 2.0 over newline-delimited JSON
    process.tl            child processes with non-blocking pipes, through the FFI
    registry.tl           resolving agents: ACP registry ids, custom agents, config files, binary downloads
    registry_data.tl      the ACP registry snapshot (generated: tools/update-registry.lua)
    registry_installed.tl each registry agent's installed program, kept by hand
    registry_types.tl     the registry's entry shapes
    json.tl               JSON that keeps null and empty arrays
    mcp.tl                a small MCP server for tools
  spec/                 unit specs (busted)
    fixtures/             a fake ACP agent and small child processes the specs run
examples/prompt.lua     the example the rock installs and the smoke test runs
types/                  Teal declarations for LuaJIT's ffi and bit, busted and luassert (types/README.md)
tools/                  the build, test, pack and setup scripts
brand/                  the logo and colours
```

## Commands

| Command                                  | What it does                                                                |
| ---------------------------------------- | --------------------------------------------------------------------------- |
| `pnpm nx build lua-acp-client`           | Compiles the Teal into `dist/`                                              |
| `pnpm nx lint lua-acp-client`            | Type-checks without writing anything; warnings are errors                   |
| `pnpm nx test lua-acp-client`            | Runs the unit specs; fails below 100% line coverage                         |
| `pnpm nx smoke lua-acp-client`           | Packs the rock, installs it in a scratch tree and runs the example with it  |
| `pnpm nx update-registry lua-acp-client` | Regenerates the ACP registry snapshot from the published registry (network) |
| `pnpm format`                            | Formats the repo with Prettier, `.tl` files included                        |
| `pnpm format:check`                      | Checks the formatting without changing anything                             |
| `pnpm check`                             | All of the above checks, as CI runs them                                    |

To run the specs on Linux from a Mac, use Docker: install `luajit libluajit-5.1-dev build-essential unzip zip curl` in an
`ubuntu:24.04` container, then run `tools/install-luarocks.sh`, `tools/setup.sh`, `luajit tools/compile.lua
packages/acp` and `tools/test.sh packages/acp --coverage` in a copy of the checkout.

## House rules

- **Teal style:** tabs, at most 120 columns. Let `pnpm format` do the layout.
- **Comments say why.** Explain the reason, the constraint or the surprise, not what the next line does. Every public
  function and record field has a comment.
- **Real processes in specs.** Test the client against `spec/fixtures/fake_agent.lua`, which does what each prompt's
  text says. Add a prompt to it for a new case.
- **100% line coverage.** Every module is covered by the unit specs. A system call that is hard to make fail can be
  patched through `acp.process.sys` in a spec.
- **The registry snapshot is generated.** Don't edit `registry_data.tl`; run `update-registry` and commit the result
  (with a `feat:` or `fix:` title when agents change). When an agent's installed program is known, add it to
  `registry_installed.tl`, and to the README's agent table if it is a well-known one: a spec checks both against the
  snapshot.
- **The README is part of the change.** Update it when an option, a method or a limit changes.

## Pull requests

- Keep each pull request to one change, with tests.
- Before pushing, run `pnpm check`. Run the Linux specs too when you change `acp.process`.
- Title the pull request and write commit messages as [Conventional Commits](https://www.conventionalcommits.org):
  `fix: ...`, `feat: ...`, `docs: ...`, `chore: ...`, with a `!` after the type (`feat!: ...`) for a breaking change.
  Nx Release works out the next version and writes the changelog from them.
- Don't edit `CHANGELOG.md` or the version by hand; a release writes both.

## Releasing

Releases run only through the Release workflow; see [docs/RELEASING.md](docs/RELEASING.md).

## Code of conduct

Everyone taking part follows the [code of conduct](CODE_OF_CONDUCT.md).
