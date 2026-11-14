-- tests/test_search.lua: ns.Search (stub: filled in by its own work stream).
local H, M = ...
local test, ok = H.test, H.ok

H.suite("Search", function()
    test("the search module exists", function()
        M.install()
        local ns = { data = {} }
        H.loadAddon(H.runtimeFiles(), ns)
        ok(type(ns.Search) == "table")
    end)
end)
