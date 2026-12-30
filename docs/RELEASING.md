# Releasing

Releases are cut by the **Release** workflow (`.github/workflows/release.yml`) and nowhere else. No one publishes from
a laptop, and no LuaRocks API key is kept anywhere but the `luarocks` GitHub environment.

This is the repo's only GitHub Actions workflow. Checks run on Nx Cloud CI (`.nx/pipelines/ci.yaml`). Releases need a
manual trigger, a GitHub environment with a required reviewer and artifact attestations, which Nx Cloud CI does not
have.

## How a release works

1. A maintainer runs **Release** from the Actions tab on `main`.
2. The `release` job installs LuaJIT and a pinned LuaRocks, then runs the type checks and the unit specs with their
   coverage gate. [Nx Release](https://nx.dev/docs/guides/nx-release) then picks
   the version from the Conventional Commits since the last tag (`feat` is a minor bump, `fix` a patch, `!` or
   `BREAKING CHANGE` a major one) unless one is given, writes it into `packages/acp/package.json` (which exists
   only to hold the version), writes `CHANGELOG.md`, commits `chore(release): <version>`, tags `v<version>`, pushes
   both and creates the GitHub release with the changelog entry.
3. The same job packs the rock once (`tools/pack.lua`): `lua-acp-client-<version>.tar.gz` holds the compiled Lua,
   each module's Teal source, the example, README and LICENSE, and `lua-acp-client-<version>-1.rockspec` points at
   that tarball on the GitHub release with its MD5. `tools/smoke.sh` installs that exact tarball into a scratch tree
   and runs the example against the specs' fake agent with the installed modules only. Both files go on the GitHub
   release; `luarocks pack` then downloads the tarball back from it to make `lua-acp-client-<version>-1.src.rock`.
   All three get a
   [build provenance attestation](https://docs.github.com/actions/security-for-github-actions/using-artifact-attestations).
   This job has no LuaRocks credentials.
4. The `publish` job runs in the `luarocks` environment and waits for a maintainer to approve it. It checks the key and
   that the version is not on luarocks.org yet, then uploads that exact rockspec and source rock with
   `luarocks upload`. It checks out and runs no project code.

luarocks.org has no trusted publishing (OIDC), no staged releases and no provenance of its own, so the API key in the
`luarocks` environment is the one secret, and the environment's required review is the approval step. A prerelease
version such as `1.0.0-rc.1` is tagged `v1.0.0-rc.1` and becomes rock version `1.0.0rc1-1`, since rock versions are
numbers and dots.

## Cutting a release

1. Check that `main` is green and that the merged pull request titles say what changed; they become the changelog.
2. Actions → **Release** → **Run workflow** on `main`, with **Dry run** ticked (the default). Give an exact version
   for the dry run to pack the rock that would ship. Read the log: the version Nx picked, the changelog entry and the
   rockspec. Approve the `publish` job: in a dry run it only checks the key, the rockspec and the version.
3. Run it again with **Dry run** cleared. Leave **version** as `auto`, or give `patch`, `minor`, `major`, a prerelease
   kind or an exact version. Tick **First release** only for the first one.
4. Approve the `publish` job. Then check `luarocks install lua-acp-client <version>` in a clean tree, and the attestation:
   `gh attestation verify lua-acp-client-<version>-1.src.rock --repo Evermind-sh/lua-acp-client`.

If `publish` fails after `release` succeeded, the tag and GitHub release already exist. Fix the cause and rerun only
the failed job (**Re-run failed jobs**): it uploads the same files.

## Setup the release depends on

`tools/setup-release.sh github` shows the GitHub side (`--apply` makes it) and prints the steps done by hand;
`tools/setup-release.sh check` reports what is in place.

- **`luarocks` environment** on GitHub: deployment branches limited to `main`, a maintainer as required reviewer, and
  the `LUAROCKS_API_KEY` secret.
- **Private vulnerability reporting**, which SECURITY.md points reporters to.
- **A tag ruleset, "release tags"**, so only repository admins can move or delete a `v*` tag. It restricts `update`
  and `deletion` only: the release job creates tags with the Actions token, and GitHub does not let the Actions app
  bypass a ruleset.
- **`main` free of rules that block direct pushes** (a ruleset or branch protection that requires pull requests or
  status checks). The `release` job pushes the release commit with the Actions token, so such a rule makes it fail.
  If `main` needs one, change the job to push with a GitHub App token first.
- **The luarocks.org account** that owns the rock, with 2FA on for sign-in. luarocks.org has no organizations, and the
  account that uploads a name first owns it, so there is no placeholder step. Leave "require 2FA for uploads" off: the
  publish job cannot supply a code. Accounts from before luarocks.org's September 2026 incident need a new password,
  2FA secret and API key.
- **One API key**, made for this repo and stored only as the environment secret
  (`gh secret set LUAROCKS_API_KEY --env luarocks`). Rotate it if anyone ever sees it.
- **LuaRocks 3.12 or later** wherever a rock is installed or packed: older versions load downloaded rockspecs as Lua
  bytecode on Lua 5.1 and LuaJIT. The workflow builds 3.13.0 from a tarball pinned by SHA-256
  (`tools/install-luarocks.sh`, and the same pin in the publish job); update both together.
