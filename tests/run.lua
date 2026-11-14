-- tests/run.lua: entry point. Run from the repo root:  ./run_tests.sh
assert(_VERSION == "Lua 5.1", "tests must run under Lua 5.1 (WoW's Lua), got " .. tostring(_VERSION))

local root = (arg and arg[0] and arg[0]:match("^(.*)/tests/[^/]+$")) or "."
package.path = root .. "/tests/?.lua;" .. package.path

local H = require("harness")
local M = require("mocks")

for _, file in ipairs({ "test_import", "test_data", "test_core", "test_game", "test_realdata", "test_objective", "test_search", "test_surplus", "test_memory" }) do
    local chunk = assert(loadfile(root .. "/tests/" .. file .. ".lua"))
    chunk(H, M)
end

local passed = H.run(arg and arg[1])
M.reset()
os.exit(passed and 0 or 1)
