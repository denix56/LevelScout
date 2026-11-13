-- tests/test_import.lua: pure helpers of the data import and the sandbox it runs sources in.
local H, M = ...
local test, eq, ok, near, contains = H.test, H.eq, H.ok, H.near, H.contains

local dir = H.root .. "/tools/import"
local Merge = assert(loadfile(dir .. "/merge.lua"))(dir)
local Sandbox = assert(loadfile(dir .. "/sandbox.lua"))(dir)
local Client = assert(loadfile(dir .. "/client.lua"))(dir)

H.suite("Import helpers", function()
    test("map spots round-trip and match ForeverDB's packing", function()
        eq({ Merge.DecodeSpot(Merge.Spot(1429, 49.3, 36.7)) }, { 1429, 49.3, 36.7 })
        eq(Merge.Spot(1429, 49.3, 36.7), "nn3053", "ForeverDB's token for Kobold Vermin")
        eq({ Merge.DecodeSpot(Merge.Spot(2991, 100, 0)) }, { 2991, 99.9, 0 }, "x=100 clamps, never spills into the map")
    end)

    test("band works above 32 bits", function()
        eq(Merge.band(4294967373, 1), 1)
        eq(Merge.band(4294967373, 2 ^ 32), 2 ^ 32)
        eq(Merge.band(8589934770, 2 ^ 32), 0)
    end)

    test("classic objective strings (CMaNGOS via ForeverDB)", function()
        eq(Merge.ParseClassicObjectives("c6:10"), { { k = "c", id = 6, count = 10, credit = {} } })
        eq(Merge.ParseClassicObjectives("c504:15;c95:15;i782:8"), {
            { k = "c", id = 504, count = 15, credit = {} },
            { k = "c", id = 95, count = 15, credit = {} },
            { k = "i", id = 782, count = 8, credit = {} } })
        eq(Merge.ParseClassicObjectives("c123:5:44,55;a178"), {
            { k = "c", id = 123, count = 5, credit = { 44, 55 } },
            { k = "e", id = 178, credit = {}, area = 178 } })
        eq(Merge.ParseClassicObjectives(""), {})
    end)

    test("captured objective strings (ForeverDB players)", function()
        eq(Merge.ParseCapturedObjectives("c:8,i:5,o:3"), { { k = "c", count = 8 }, { k = "i", count = 5 }, { k = "o", count = 3 } })
        eq(Merge.ParseCapturedObjectives(""), {})
    end)

    test("Base64 and CBOR decoding", function()
        eq(Client.DecodeBase64("S29ib2xk"), "Kobold")
        -- {1: "Kobold", "p": 5} as CBOR: a2 01 66 4b6f626f6c64 61 70 05
        local cbor = string.char(0xa2, 0x01, 0x66) .. "Kobold" .. string.char(0x61, 0x70, 0x05)
        eq(Client.DeserializeCBOR(cbor), { [1] = "Kobold", p = 5 })
        -- [1.5 (double), -3, null, true]
        local arr = string.char(0x84, 0xfb, 0x3f, 0xf8, 0, 0, 0, 0, 0, 0, 0x22, 0xf6, 0xf5)
        local t = Client.DeserializeCBOR(arr)
        eq({ t[1], t[2], t[3], t[4] }, { 1.5, -3, nil, true })
    end)

    test("Wowhead requirement lines fill only the counts that are still unknown", function()
        local names = { c = { [6] = "Kobold Vermin", [80] = "Kobold Laborer" }, i = { [750] = "Tough Wolf Meat" }, o = {} }
        local function nameOf(kind, id) return names[kind][id] end
        local objs = {
            { k = "c", ids = { 6 }, count = 10, src = "C" }, -- already known: untouched
            { k = "i", ids = { 750 } },
            { k = "c", ids = { 80 } },
        }
        local reqs = { { name = "Kobold Vermin", count = 99 }, { name = "kobold  laborer", count = 12 },
            { name = "Tough Wolf Meat", count = 8 } }
        eq(Merge.MatchWowheadCounts(objs, reqs, nameOf), 2)
        eq({ objs[1].count, objs[1].src }, { 10, "C" })
        eq({ objs[2].count, objs[2].src }, { 8, "W" })
        eq({ objs[3].count, objs[3].src }, { 12, "W" }, "names match ignoring case and spacing")
    end)

    test("Wowhead: one unnamed objective pairs with the one requirement left; more stay unknown", function()
        local function nameOf() return nil end
        local one = { { k = "c", ids = { 1 } } }
        eq(Merge.MatchWowheadCounts(one, { { name = "Creatures slain", count = 15 } }, nameOf), 1)
        eq({ one[1].count, one[1].src }, { 15, "W" })
        local two = { { k = "c", ids = { 1 } }, { k = "c", ids = { 2 } } }
        eq(Merge.MatchWowheadCounts(two, { { name = "A", count = 3 }, { name = "B", count = 4 } }, nameOf), 0)
        eq(two[1].count, nil, "ambiguous: not guessed")
        local event = { { k = "e", ids = {}, count = 1, src = "Q" }, { k = "r", ids = { 529 } } }
        eq(Merge.MatchWowheadCounts(event, { { name = "X", count = 5 } }, nameOf), 0, "only kill/object/item counts")
    end)

    test("Wowhead requirement file: tab-separated, in order; a missing file is a clear error", function()
        local path = os.tmpname()
        local f = assert(io.open(path, "wb"))
        f:write("7\t10\tKobold Vermin\n33\t8\tTough Wolf Meat\n33\t1\tName with: odd | chars\nnot a line\n")
        f:close()
        local t, n = Merge.ReadWowheadCounts(path)
        os.remove(path)
        eq(n, 2)
        eq(t[7], { { name = "Kobold Vermin", count = 10 } })
        eq(t[33][2], { name = "Name with: odd | chars", count = 1 })
        local okRead, err = pcall(Merge.ReadWowheadCounts, path .. ".missing")
        ok(not okRead and tostring(err):find("wowhead_tooltips.py", 1, true), "error names the scraper")
    end)

    test("XP estimates: median and quartiles by level and kind, borrowing from nearby levels", function()
        local function q(level, xp, flags, objectives)
            local f = {}
            for i = 1, 30 do f[i] = "" end
            f[2], f[3], f[10], f[11], f[15] = level, 1, flags or "", xp or "", objectives or ""
            return table.concat(f, "|")
        end
        local quests = {}
        for i, xp in ipairs({ 100, 200, 300, 400, 500, 600, 700 }) do quests[i] = q(10, xp, "", "c6:10:C") end
        quests[20] = q(10, "", "", "c6:10:C")           -- unknown XP: not a sample
        for i, xp in ipairs({ 50, 60, 70 }) do quests[30 + i] = q(10, xp) end        -- talk-to, level 10
        for i, xp in ipairs({ 80, 90 }) do quests[40 + i] = q(12, xp) end            -- talk-to, level 12
        quests[50] = q(20, 5000, "d", "c639:1:C")
        local e = Merge.XpEstimates(quests)
        eq(e.o[10], { 400, 300, 600 })
        eq(e.o[11], { 400, 300, 600 }, "level 11 borrows level 10")
        eq(e.o[16], nil, "nothing within 5 levels")
        eq(e.t[10], { 70, 60, 80 }, "3 samples are too few; widened to level 12")
        eq(e.d[20], nil, "one dungeon sample is not enough")
        eq(Merge.XpKind("dn", "c1:1:C"), "d")
        eq(Merge.XpKind("", ""), "t")
        eq(Merge.XpLevel(0, 7), 7)
        eq(Merge.XpLevel(63, 60), 60)
    end)

    test("the sandbox has no io, os or module loading", function()
        local env = Sandbox.NewEnv()
        for _, name in ipairs({ "io", "os", "require", "dofile", "loadfile", "package", "debug" }) do
            eq(env[name], nil, name)
        end
        local chunk = env.loadstring("return io")
        eq(chunk(), nil, "loadstring runs inside the sandbox")
        local okSet = pcall(env.setfenv, 1, {})
        ok(not okSet, "setfenv on stack levels is refused")
    end)

    test("TOC parsing: file list and metadata", function()
        local path = H.root .. "/ForeverLeveling/ForeverLeveling.toc"
        local files = Sandbox.TocFiles(path)
        eq(files[1], "Init.lua")
        ok(#files > 5)
        eq(Sandbox.TocMetadata(path).Interface, "16001")
    end)
end)
