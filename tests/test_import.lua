-- tests/test_import.lua: the ForeverDB-only data import (tools/import/layer.lua), the record
-- helpers it shares with the runtime merge (LevelScout/adapters/Merge.lua), and the sandbox the
-- tools run third-party addon files in.
local H, M = ...
local test, eq, ok, near, contains = H.test, H.eq, H.ok, H.near, H.contains

local dir = H.root .. "/tools/import"
local Merge = assert(loadfile(H.root .. "/LevelScout/adapters/Merge.lua"))("LevelScout", {})
local Layer = assert(loadfile(dir .. "/layer.lua"))(dir)
local Sandbox = assert(loadfile(dir .. "/sandbox.lua"))(dir)
local Client = assert(loadfile(dir .. "/client.lua"))(dir)
local RoadsImport = assert(loadfile(dir .. "/roads.lua"))(dir)
local RoadsCore = assert(loadfile(H.root .. "/LevelScout/core/Roads.lua"))("LevelScout", {})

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

    test("the layer is ForeverDB only: what the merge reads, trimmed, and the world tables", function()
        local F = {
            qcQuests = { [7] = "Kobold Camp Cleanup|2|1|a|0|0||||n197|n197|c6:10||", [9] = "Gone|5|1||0|0||||||||" },
            qfQuests = { [90001] = "Riverglades Survey|24|20|Survey.|n300001|n300001|17|1|||" },
            qcNpc = { [6] = "Kobold Vermin|nn3053" }, qcObj = {}, qcItem = {}, qcGone = { [9] = true }, qcExcl = {},
            qfPoi = {}, qfSeen = {}, qfNpcSpots = {}, qfNpcNames = {}, qfItems = {}, qfArea = {}, qobj = {},
            qxp = { q = { [7] = 170 }, curve = { 100 }, dmul = 2 }, qdrop = {}, pace = { [0] = { c = 30 } },
            npcLv = {}, travelData = { nodes = {} }, zoneData = { [1429] = "0|a" },
            qgQuests = { [7] = "1|||||||||||||||3" },
            qcByMap = { [1429] = "7" }, qfByMap = { [2501] = "90001 7" },
            npcs = { [197] = { "Marshal McBride", "", 1429, 48.9, 41.6 }, [198] = { "Nowhere", "", 0, 0, 0 } },
            dungeons = {
                [36] = { kind = "dungeon", size = 5, n = "The Deadmines", lv = "17:26:10", ent = "nhbx7k", boss = "1:a|2:b", q = "166 185" },
                [409] = { kind = "raid", size = 40, n = "Molten Core", lv = "60:60:0", ent = "x" },
                [37] = { kind = "dungeon", size = 5, n = "No door", lv = "20:30:15", ent = "" },
            },
            routeMaps = { [1429] = { c = 0, t = 0, l = 0, h = 1, w = 1 } }, routeLinks = {},
        }
        local model, report = Layer.Build(F)
        local fdb = model.fdb
        eq(fdb.qcQuests[9], nil, "a quest players were never offered keeps only its id in qcGone")
        ok(fdb.qcQuests[7] and fdb.qcGone[9])
        eq(fdb.questXP[7], 170)
        eq(fdb.groupSize, { [7] = 3 }, "group size: field 16 of the quest guide")
        eq(fdb.startMap[7], 1429, "classic map first")
        eq(fdb.startMap[90001], 2501)
        eq(fdb.npcSpot, { [197] = Merge.Spot(1429, 48.9, 41.6) }, "an NPC's own spot, only on a real map")
        eq(fdb.dungeons, { [36] = { n = "The Deadmines", lo = 17, hi = 26, min = 10, ent = "nhbx7k", bosses = 2, q = "166 185" } },
            "5-player dungeons with an entrance")
        eq(model.world.xpCurve, { 100 })
        eq(model.world.xpDungeonMultiplier, 2)
        eq(model.world.enum, nil, "QuestieDB's enums come from QuestieDB at runtime")
        eq(model.world.dungeons, nil, "dungeon quests are matched at runtime")
        eq(report.counts["classic quests never offered in Forever"], 1)
        local okBuild, err = pcall(Layer.Build, { qcQuests = {} })
        ok(not okBuild and tostring(err):find("ForeverDB: table ns.qfQuests is missing", 1, true), tostring(err))
    end)

    test("the import reads no QuestieDB", function()
        for _, file in ipairs({ "import.lua", "layer.lua", "writer.lua", "roads.lua" }) do
            local f = assert(io.open(dir .. "/" .. file, "rb"))
            local src = f:read("*a")
            f:close()
            ok(not src:find("questiedb.lua", 1, true) and not src:find("LibQuestieDB", 1, true), file)
        end
    end)

    -- ForeverDB's routeData[c] as the sandbox would hand it over: nodes X3 Y3 zone1 flags1, edges i3 j3 flags1 danger2.
    local function foreverRoute(nodes, edges)
        local n, e = {}, {}
        for i, node in ipairs(nodes) do
            n[i] = RoadsImport.Enc((node[1] + 32768) * 2, 3) .. RoadsImport.Enc((node[2] + 32768) * 2, 3) .. "0" .. RoadsImport.Enc(node[3] or 0, 1)
        end
        for i, edge in ipairs(edges) do
            e[i] = RoadsImport.Enc(edge[1] - 1, 3) .. RoadsImport.Enc(edge[2] - 1, 3) .. RoadsImport.Enc(edge[3], 1) .. RoadsImport.Enc(edge[4] or 0, 2)
        end
        return { v = 1, build = "1.60.1.70000", built = "2026-01-01", nodes = table.concat(n), edges = table.concat(e) }
    end
    -- x, y in yards and the flags of node i of a decoded graph
    local function nodeAt(G, i)
        local q = G.node[i]
        local f = q % 64
        q = (q - f) / 64
        local y2 = q % 131072
        return (q - y2) / 131072 / 2 - 32768, y2 / 2 - 32768, f
    end

    test("the walk graph: one-way edges, danger, lone nodes and small parts are left out; nodes come in cell order", function()
        local saved = RoadsImport.MIN_PART
        RoadsImport.MIN_PART = 3
        -- a chain of five (the first three in the second 256-yard column), a node only a one-way edge reaches,
        -- and a pair of two: too small a part
        local d = foreverRoute({ { 500, 0 }, { 400, 0, 1 }, { 300, 0, 4 }, { 200, 0 }, { 100, 0 }, { 0, 300 }, { 2000, 2000 }, { 2100, 2000 } },
            { { 1, 2, 4, 10 }, { 2, 3, 5, 3 }, { 3, 4, 4 }, { 4, 5, 4, 77 }, { 5, 6, 2 + 4 }, { 7, 8, 4 }, { 2, 1, 8 }, { 3, 3, 4 } })
        local records, counts = RoadsImport.Build({ [0] = d })
        RoadsImport.MIN_PART = saved
        local rec = records[0]
        eq({ counts["walk graph nodes (continent 0)"], counts["walk graph edges (continent 0)"],
            counts["walk graph one-way edges left out (continent 0)"] }, { 5, 4, 1 })
        eq({ rec.v, rec.c, rec.cell, #rec.nodes, #rec.edges }, { 1, 0, 256, 5 * 7, 4 * 7 })
        eq(rec.src, "1.60.1.70000 2026-01-01")
        eq(rec.factors, "1.5|1.5|1")
        local G = RoadsCore.Decode(rec, {})
        eq(G.n, 5)
        local xs = {}
        for i = 1, 5 do xs[i] = nodeAt(G, i) end
        eq(xs, { 200, 100, 500, 400, 300 }, "the first column's nodes first, each in the order they had")
        -- the flags survive: water, entrance, and every node in the one part
        local _, _, wet = nodeAt(G, 4)
        local _, _, door = nodeAt(G, 5)
        eq({ wet % 2, math.floor(door / 2) % 2, math.floor(wet / 4), math.floor(door / 4) }, { 1, 1, 0, 0 })
        -- positions come back within half a yard, whatever the half-yard rounding of the input
        for i, x in ipairs({ 200, 100, 500, 400, 300 }) do near(xs[i], x, 0.5) end
        -- the cells say where each node is
        eq({ G.cols, G.rows, G.x0, G.y0 }, { 2, 1, 0, 0 })
        for k = 1, G.cols * G.rows do
            local col, row = math.floor((k - 1) / G.rows), (k - 1) % G.rows
            for i = G.cellStart[k], G.cellStart[k + 1] - 1 do
                local x, y = nodeAt(G, i)
                eq({ math.floor((x - G.x0) / 256), math.floor((y - G.y0) / 256) }, { col, row }, "node " .. i .. " is in cell " .. k)
            end
        end
        eq(G.cellStart[G.cols * G.rows + 1], 6, "one past the last node ends the last cell")
    end)

    test("the walk graph: a portal is on a road when its square has one, and the overlay is symmetric", function()
        -- A (150, 150) is nearest the square's centre but has no road edge; B (300, 300) is on a road to C
        local nodes = { { x = 150, y = 150 }, { x = 300, y = 300 }, { x = 500, y = 300 }, { x = 800, y = 300 }, { x = 800, y = 600 } }
        local edges = { { 1, 2, 0 }, { 2, 3, 4 }, { 3, 4, 4 }, { 4, 5, 1 } }
        local rec, got = RoadsImport.Encode(0, nodes, edges)
        local G = RoadsCore.Decode(rec, {})
        local at = {}
        for p = 1, #rec.portals / 3 do
            local a, b, c = rec.portals:byte(p * 3 - 2, p * 3)
            local A = "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz-_"
            local function v(ch) return A:find(string.char(ch), 1, true) - 1 end
            local x, y = nodeAt(G, (v(a) * 64 + v(b)) * 64 + v(c) + 1)
            at[#at + 1] = x .. "," .. y
        end
        ok(table.concat(at, " "):find("300,300", 1, true), "the road node is the portal of the first square: " .. table.concat(at, " "))
        ok(not table.concat(at, " "):find("150,150", 1, true), "not the node nearer the centre")
        eq(got.portals, #at)
        -- the overlay as the addon reads it: every arc in both directions with one weight
        local R = RoadsCore.Graph(rec, nil)
        ok(R and R.np == got.portals and got.arcs > 0)
        for p = 1, R.np do
            for t = R.oOff[p], R.oOff[p + 1] - 1 do
                local q = R.oAdj[t] % 4096
                local w = (R.oAdj[t] - q) / 4096
                local found = false
                for u = R.oOff[q], R.oOff[q + 1] - 1 do
                    if R.oAdj[u] == p + w * 4096 then found = true end
                end
                ok(found, "arc " .. p .. " -> " .. q .. " has its way back")
            end
        end
    end)

    test("the walk graph: a format that changed fails loudly", function()
        for _, bad in ipairs({ { v = 2, nodes = "", edges = "" }, { v = 1, nodes = "abc", edges = "" }, { v = 1, nodes = "", edges = "abcd" },
            { v = 1, nodes = {}, edges = {} } }) do
            local okBuild, err = pcall(RoadsImport.Build, { [0] = bad })
            ok(not okBuild and tostring(err):find("routeData[0] has an unknown format", 1, true), tostring(err))
        end
        local okBuild, err = pcall(RoadsImport.Build, {})
        ok(not okBuild and tostring(err):find("ns.routeData is missing", 1, true), tostring(err))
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
        local path = H.root .. "/LevelScout/LevelScout.toc"
        local files = Sandbox.TocFiles(path)
        eq(files[1], "Init.lua")
        ok(#files > 5)
        eq(Sandbox.TocMetadata(path).Interface, "16001")
    end)
end)
