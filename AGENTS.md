# lua-acp-client

<!-- evermind-home:start -->

## Evermind home repo

This repo is public. If you work on Evermind and can open its private home repo
(`~/WebstormProjects/evermind-home`), read that repo's `AGENTS.md` before starting. If you can't, skip
this section: everything needed to work here is in this file and `CONTRIBUTING.md`.

_Generated from Evermind's home repo; edits to this block are overwritten._

<!-- evermind-home:end -->

## This repo

lua-acp-client, an Agent Client Protocol (ACP) client for LuaJIT, published to luarocks.org as the `lua-acp-client`
rock, an open source package.

Don't commit time-tracking or session records here.

- Nx + pnpm workspace. The code is Teal (`.tl`) compiled to Lua 5.1 for LuaJIT; Node is only for the tools (Nx,
  Prettier). `packages/acp` is the rock (Nx project `lua-acp-client`): `build`, `lint`, `test` (busted, 100% line
  coverage gate), `pack` and `smoke` are in its `project.json`. `pnpm check` runs what CI runs.
- `tools/setup.sh` installs the pinned Lua tools into `lua_modules/`; it needs LuaJIT and LuaRocks 3.12 or later.
- The rock has no dependencies and is generic: it knows nothing about any one agent or host. Keep it that way.
- `acp.process` talks to the OS through LuaJIT's FFI. Constants and struct sizes differ between macOS and Linux: keep
  both in `PLATFORMS`, and test on both (Docker runs the Linux specs: see CONTRIBUTING.md).
- Specs run real child processes: `packages/acp/spec/fixtures/fake_agent.lua` is a fake ACP agent driven by each
  prompt's text. Add to it rather than mocking the client. Never wire a real agent (one that costs money or needs a
  sign-in) into the specs or CI.
- Keep the supply-chain settings in `pnpm-workspace.yaml` (`minimumReleaseAge`, `trustPolicy`, `blockExoticSubdeps`,
  `strictDepBuilds`). If an install trips one, ask before adding an exception.
- CI is Nx Cloud CI (`.nx/pipelines/ci.yaml`). `.github/workflows/release.yml` is the only GitHub Actions workflow,
  and it only releases. Don't add checks or other workflows to it.
- Pin every GitHub Action to a full commit SHA with its version in a comment.
- **Never upload to luarocks.org, keep a LuaRocks API key, or run `nx release` locally.** Releases go only through
  `.github/workflows/release.yml` (docs/RELEASING.md), and a maintainer approves each upload. Don't rename the
  workflow's `luarocks` environment.
- Markdown files are named in SCREAMING_SNAKE_CASE (`RELEASING.md`, `CODE_OF_CONDUCT.md`), wherever they live.
- Pull request titles are Conventional Commits; they become the changelog. Don't edit `CHANGELOG.md` or the version
  by hand.
