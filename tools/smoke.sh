#!/usr/bin/env bash
# Installs the packed rock (tools/pack.lua) into a scratch LuaRocks tree the way a user would, then runs the example
# against the fake agent from the specs with the installed modules only: proves the rock is complete.
#
#   tools/smoke.sh [<rockspec>]     default: the one in dist/rock (the `pack` target's)
#
# The rockspec's URL is pointed at the tarball beside it (same MD5), so this installs exactly what a release uploads,
# before the GitHub release that will serve it exists.
set -euo pipefail
cd "$(dirname "$0")/.."
scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT
rockspec="${1:-$(ls dist/rock/*.rockspec)}"
dir="$(cd "$(dirname "$rockspec")" && pwd)"
tarball="$(sed -n 's|.*url = ".*/\([^/"]*\.tar\.gz\)".*|\1|p' "$rockspec")"
test -f "$dir/$tarball" || {
  echo "smoke: no $tarball beside $rockspec" >&2
  exit 1
}
sed "s|url = \".*\"|url = \"file://$dir/$tarball\"|" "$rockspec" > "$scratch/$(basename "$rockspec")"
rockspec="$scratch/$(basename "$rockspec")"
luajit_dir="$(dirname "$(dirname "$(command -v luajit)")")"
luarocks --tree "$scratch/tree" --lua-version 5.1 --lua-dir "$luajit_dir" install "$rockspec" > "$scratch/install.log" 2>&1 || {
  cat "$scratch/install.log" >&2
  exit 1
}
share="$scratch/tree/share/lua/5.1"
test -f "$share/acp/client.tl" || {
  echo "smoke: the rock installed no Teal sources" >&2
  exit 1
}
example="$(find "$scratch/tree/lib/luarocks" -path '*/examples/prompt.lua')"
test -n "$example" || {
  echo "smoke: the rock installed no example" >&2
  exit 1
}
# the fake agent and the example run from the scratch folder, so nothing in this checkout can stand in for the rock
cp packages/acp/spec/fixtures/fake_agent.lua "$scratch/"
cd "$scratch"
export LUA_PATH="$share/?.lua;$share/?/init.lua"
luajit -e 'print("smoke: acp " .. require("acp").VERSION)'
out="$(luajit "$example" 'mcp tools/call {"name":"add","arguments":{"x":2,"y":3}}' luajit fake_agent.lua)"
echo "$out"
grep -q '"text":"5"' <<< "$out"
grep -q 'stop reason: end_turn' <<< "$out"
echo "smoke: the installed rock ran the example against the fake agent"
