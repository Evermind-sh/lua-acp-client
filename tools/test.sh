#!/usr/bin/env bash
# A package's unit specs, run on its compiled Lua (build first: luajit tools/compile.lua <package folder>).
#
#   tools/test.sh <package folder>               plain busted
#   tools/test.sh <package folder> --coverage    under LuaCov, then fails below 100% line coverage (tools/coverage.lua)
set -euo pipefail
root="${1%/}"
mode="${2:-}"
out="dist/$root"
lpath="$out/src/?.lua;$out/src/?/init.lua"
if [ "$mode" = "--coverage" ]; then
  dir="dist/coverage/$root"
  rm -rf "$dir"
  mkdir -p "$dir"
  lua_modules/bin/busted --lpath="$lpath" \
    --helper=tools/coverage-helper.lua -Xhelper "$dir/luacov.stats.out,^${out//./%.}/src/" "$out/spec"
  exec luajit tools/coverage.lua "$root"
fi
exec lua_modules/bin/busted --lpath="$lpath" "$out/spec"
