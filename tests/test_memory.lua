-- tests/test_memory.lua: ns.Memory (stub: filled in by its own work stream).
local H, M = ...
local test, ok = H.test, H.ok

H.suite("Memory", function()
    test("the memory module exists", function()
        M.install()
        local ns = { data = {} }
        H.loadAddon(H.runtimeFiles(), ns)
        ok(type(ns.Memory) == "table")
    end)
end)
