#!/bin/sh
# Runs the test suite under standalone Lua 5.1 (built into .tools/bin; override with LUA=...).
cd "$(dirname "$0")" || exit 1
LUA="${LUA:-./.tools/bin/lua5.1}"
exec "$LUA" tests/run.lua "$@"
