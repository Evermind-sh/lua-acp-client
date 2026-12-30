#!/usr/bin/env bash
# The one-time setup the Release workflow depends on (docs/RELEASING.md). Shows what it would do unless --apply.
#
#   tools/setup-release.sh github [--apply]   the luarocks environment, private vulnerability reporting, the tag ruleset
#   tools/setup-release.sh check              whether the environment has its key and the rock's name is still free
#
# The luarocks.org account, its 2FA and the API key are made by hand: `github` prints those steps.
set -euo pipefail
export GH_PAGER=cat PAGER=cat
repo="${ACP_REPO:-Evermind-sh/lua-acp-client}"
step="${1:-}"
apply=false
[ "${2:-}" = --apply ] && apply=true

run() {
  if $apply; then
    echo "+ $*"
    "$@"
  else
    echo "would run: $*"
  fi
}

case "$step" in
  github)
    reviewer="$(gh api user --jq .id)"
    # the environment the publish job runs in: main only, and a maintainer approves each run
    run gh api --silent -X PUT "repos/$repo/environments/luarocks" --input - <<< "{
      \"reviewers\": [{ \"type\": \"User\", \"id\": $reviewer }],
      \"prevent_self_review\": false,
      \"deployment_branch_policy\": { \"protected_branches\": false, \"custom_branch_policies\": true }
    }"
    run gh api --silent -X POST "repos/$repo/environments/luarocks/deployment-branch-policies" -f name=main -f type=branch
    # SECURITY.md sends reporters here
    run gh api --silent -X PUT "repos/$repo/private-vulnerability-reporting"
    # only admins may move or delete a v* tag; creating one stays open, because the release job tags with the Actions
    # token and GitHub does not let the Actions app bypass a ruleset
    run gh api --silent -X POST "repos/$repo/rulesets" --input - <<< '{
      "name": "release tags",
      "target": "tag",
      "enforcement": "active",
      "conditions": { "ref_name": { "include": ["refs/tags/v*"], "exclude": [] } },
      "rules": [{ "type": "update" }, { "type": "deletion" }],
      "bypass_actors": [{ "actor_id": 5, "actor_type": "RepositoryRole", "bypass_mode": "always" }]
    }'
    cat << EOF

By hand, on luarocks.org (it has no organizations; the account that uploads first owns the name):
  1. Sign in as the maintainer who will own the rock. Since the September 2026 incident every old password, API key
     and 2FA secret is void: set a new password and enable 2FA (Settings).
  2. Leave "require 2FA for uploads" off: the publish job could not supply a code. The luarocks environment's review
     is the approval step instead.
  3. Settings -> API keys -> make one named "github $repo".
  4. gh secret set LUAROCKS_API_KEY --env luarocks --repo $repo   (paste the key at the prompt, never on the command line)
  5. Delete the key from wherever it was shown; nothing else keeps a copy.
EOF
    ;;
  check)
    gh api "repos/$repo/environments/luarocks/secrets" --jq '.secrets[].name' | grep -qx LUAROCKS_API_KEY \
      && echo "luarocks environment: LUAROCKS_API_KEY is set" \
      || echo "luarocks environment: no LUAROCKS_API_KEY secret"
    gh api "repos/$repo/environments/luarocks" --jq '"luarocks environment: \(.protection_rules | map(.type) | join(", "))"'
    if curl -fsS "https://luarocks.org/manifest" | grep -q '^   \["lua-acp-client"\] = {'; then
      echo "luarocks.org: lua-acp-client exists"
    else
      echo "luarocks.org: the name lua-acp-client is free"
    fi
    ;;
  *)
    sed -n '2,8p' "$0" | sed 's/^# \{0,1\}//'
    exit 1
    ;;
esac
