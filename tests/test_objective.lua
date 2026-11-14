-- tests/test_objective.lua: ns.Objective (stub: filled in by its own work stream).
local H, M = ...
local test, ok = H.test, H.ok

H.suite("Objective", function()
    test("the objective module exists", function()
        M.install()
        local ns = { data = {} }
        H.loadAddon(H.runtimeFiles(), ns)
        ok(type(ns.Objective) == "table")
    end)
end)
