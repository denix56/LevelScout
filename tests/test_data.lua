-- tests/test_data.lua: the runtime data reader (adapters/Data.lua) on hand-made fixtures.
local H, M = ...
local test, eq, ok, near, contains = H.test, H.eq, H.ok, H.near, H.contains

local Merge = assert(loadfile(H.root .. "/tools/import/merge.lua"))(H.root .. "/tools/import")
local S = Merge.Spot

-- Quest record builder: same field order as tools/import/merge.lua (docs/data-format.md).
local QFIELDS = { "name", "level", "min", "max", "side", "races", "classes", "zone", "sort", "flags", "xp",
    "xpSrc", "starts", "ends", "objectives", "preAll", "preAny", "exclusive", "breadcrumbFor", "nextInChain",
    "parent", "repMin", "repMax", "skill", "sourceItem", "groupSize", "seen", "prevSeen", "lowest", "area" }
local function quest(t)
    local out = {}
    for i, k in ipairs(QFIELDS) do
        local v = t[k]
        if v == nil then v = (k == "level" or k == "min" or k == "max" or k == "races" or k == "classes"
            or k == "zone" or k == "sort" or k == "area") and 0 or "" end
        out[i] = tostring(v)
    end
    return table.concat(out, "|")
end

local ALLIANCE_CLASSIC = 1 + 4 + 8 + 64 -- Human, Dwarf, Night Elf, Gnome
local HORDE_CLASSIC = 2 + 16 + 32 + 128

local function fixture()
    local curve = {}
    for i = 1, 60 do curve[i] = i * 100 end
    return {
        meta = { build = "1.60.1.70888", generated = "2026-11-12", sources = { QuestieDB = "1.0.15", ForeverDB = "0.58.2" } },
        quests = {
            [7] = quest({ name = "Kobold Camp Cleanup", level = 2, min = 1, side = "a", races = ALLIANCE_CLASSIC,
                zone = 1429, xp = 170, xpSrc = "f", starts = "n197", ends = "n197", objectives = "c6:10:C",
                seen = 16, area = 9 }),
            [15] = quest({ name = "Investigate Echo Ridge", level = 3, min = 1, zone = 1429, starts = "n197",
                ends = "n197", objectives = "c257:10:C", preAny = "7", xp = 250, xpSrc = "q" }),
            [33] = quest({ name = "Wolves Across the Border", level = 4, min = 2, zone = 1429, starts = "n196",
                ends = "n196", objectives = "i750:8:C" }),
            [166] = quest({ name = "The Defias Brotherhood", level = 22, min = 14, flags = "d", zone = 1436,
                starts = "n234", ends = "n234", objectives = "c639:1:C", preAny = "155" }),
            [176] = quest({ name = "Wanted: Hogger", level = 11, min = 6, zone = 1429, starts = "o68", ends = "n240",
                objectives = "c448:1:C" }),
            [177] = quest({ name = "Elite Hides", level = 12, min = 8, zone = 1429, starts = "n197", ends = "n197",
                objectives = "i751:5:C" }),
            [184] = quest({ name = "Furlbrow's Deed", level = 13, min = 9, zone = 1436, starts = "i1972", ends = "n237" }),
            [185] = quest({ name = "Deadmines Errand", level = 20, min = 15, flags = "d", zone = 1436, starts = "n234" }),
            [500] = quest({ name = "Mage Only", level = 10, min = 10, side = "h", races = HORDE_CLASSIC, classes = 128 }),
            [600] = quest({ name = "Skill", skill = "171:50" }),
            [601] = quest({ name = "Rep cap", repMax = "529:3000" }),
            [602] = quest({ name = "Parent", parent = 7 }),
            [603] = quest({ name = "Exclusive", exclusive = "15" }),
            [604] = quest({ name = "Chain", nextInChain = 15 }),
            [605] = quest({ name = "Breadcrumb", breadcrumbFor = 15 }),
            [606] = quest({ name = "Skyborne only", races = 2 ^ 32 }),
            [607] = quest({ name = "Repeatable", flags = "p" }),
            [608] = quest({ name = "Needs both", preAll = "7,15" }),
            [687] = quest({ name = "Theldurin the Lost", starts = "n2786" }),
            [700] = quest({ name = "Alliance edition" }),
            [8315] = quest({ name = "The Calling", nextInChain = 8316 }),
            [90001] = quest({ name = "Riverglades Survey", level = 24, min = 20, zone = 2501, flags = "pyn",
                xp = 2100, xpSrc = "f", starts = "n300001", ends = "n300001",
                objectives = "c300011,300012:5:F;c300010:3:C;i900001:4:F;e:1:Q;r529:3000:Q", repMin = "529:-42000" }),
        },
        questText = { [7] = "Kill 10 Kobold Vermin, then return to Marshal McBride." },
        questSpots = { [90001] = { s = S(2501, 30, 30), e = S(2501, 30.5, 30), [4] = S(2501, 40, 50) .. " " .. S(2501, 41, 51) } },
        npcs = {
            [6] = "Kobold Vermin|1|2|0|0||" .. S(1429, 49.3, 36.7) .. " " .. S(1429, 51.4, 37.1),
            [197] = "Marshal McBride|10|10|0|2|A|" .. S(1429, 48.9, 41.6),
            [196] = "Eagan Peltskinner|5|5|0|0|A|" .. S(1429, 48, 40),
            [234] = "Gryan Stoutmantle|30|30|0|0|A|" .. S(1436, 56, 47),
            [448] = "Hogger|11|11|1|0||" .. S(1429, 26, 92),
            [452] = "Riverpaw Bandit|12|12|1|0||" .. S(1429, 25, 90),
            [453] = "Riverpaw Mystic|12|12|1|0||",
            [299] = "Young Wolf|1|1|0|0|AH|" .. S(1429, 45, 50),
            [69] = "Timber Wolf|2|2|0|0|AH|" .. S(1429, 44, 52),
            [2786] = "Gerrig Bonegrip|40|40|0|0|A|",
            [2787] = "Zaruk|40|40|0|0|H|",
            [300001] = "Surveyor Lin|25|25|0|4|AH|" .. S(2501, 30, 30),
            [300010] = "Marsh Lurker|22|23|0|0||" .. S(2501, 35, 40),
        },
        objects = { [68] = "Wanted Poster|" .. S(1429, 42, 65) },
        items = {
            [750] = "Tough Wolf Meat|69:70:f 299::||",
            [751] = "Elite Hide|452:30:w 453:25:m||",
            [900001] = "Lurker Scale|300010:55:w|501:20:k|300001",
            [1972] = "Westfall Deed|||",
        },
        variants = {
            Quest = {
                [687] = { Horde = quest({ name = "Theldurin the Lost", starts = "n2787" }) },
                [700] = { Horde = "" },
                [8315] = { ["Alliance:MAGE"] = quest({ name = "The Calling", nextInChain = 8381 }),
                    ["Alliance:DRUID"] = quest({ name = "The Calling", nextInChain = 8382 }) },
            },
            Npc = { [6] = { Horde = "Kobold Vermin|1|2|0|0||" .. S(1429, 10, 10) } },
            Object = {}, Item = {},
        },
        world = {
            xpCurve = curve, xpDungeonMultiplier = 2,
            pace = { [2] = { c = 32.5, i = 12.1, o = 24.8, r = 7 } },
            enum = {
                raceMaskById = { [1] = 1, [2] = 2, [3] = 4, [4] = 8, [5] = 16, [6] = 32, [7] = 64, [8] = 128,
                    [95] = 2 ^ 32, [96] = 2 ^ 33 },
                classKeys = { WARRIOR = 1, PALADIN = 2, HUNTER = 4, ROGUE = 8, PRIEST = 16, SHAMAN = 64, MAGE = 128,
                    WARLOCK = 256, DRUID = 1024 },
            },
        },
    }
end

local function load(player, data)
    M.install()
    local ns = { data = data == nil and fixture() or data or nil }
    H.loadAddon(H.runtimeFiles(), ns)
    ns.Data.Init(player or { faction = "Alliance", class = "WARRIOR", clientBuild = "1.60.1.70888" })
    return ns.Data, ns
end

H.suite("Data init", function()
    test("valid data is usable with no notes", function()
        local Data = load()
        ok(Data.usable)
        eq(Data.status.state, "ok")
        eq(Data.status.build, "1.60.1.70888")
        eq(Data.status.notes, {})
    end)

    test("missing data: clear message, getters return nil", function()
        local Data = load(nil, false)
        ok(not Data.usable)
        eq(Data.status.state, "missing")
        contains(Data.status.message, "reinstall")
        eq(Data.GetQuest(7), nil)
        eq(Data.GetNpc(6), nil)
        eq(Data.BuildIndex(), nil)
        eq(Data.QuestsInZone(1429), nil)
    end)

    test("a missing data table is reported as broken", function()
        local data = fixture()
        data.items = nil
        local Data = load(nil, data)
        ok(not Data.usable)
        eq(Data.status.state, "broken")
        contains(Data.status.message, "'items'")
    end)

    test("newer client build gives a note but stays usable", function()
        local Data = load({ faction = "Alliance", class = "WARRIOR", clientBuild = "1.60.2.71000" })
        ok(Data.usable)
        contains(Data.status.notes[1], "1.60.2.71000")
    end)
end)

H.suite("Data records", function()
    test("quest fields, objectives with count sources, givers, spots", function()
        local Data = load()
        local q = Data.GetQuest(90001)
        eq({ q.name, q.level, q.minLevel, q.zone, q.xp, q.xpSource }, { "Riverglades Survey", 24, 20, 2501, 2100, "ForeverDB" })
        eq(q.flags, { repeatable = true, daily = true, new = true })
        eq(q.starters, { { kind = "npc", id = 300001 } })
        eq(#q.objectives, 5)
        eq(q.objectives[1], { index = 1, kind = "kill", ids = { 300011, 300012 }, count = 5, countSource = "ForeverDB" })
        eq(q.objectives[2], { index = 2, kind = "kill", ids = { 300010 }, count = 3, countSource = "CMaNGOS" })
        eq(q.objectives[3].kind, "item")
        eq(q.objectives[4], { index = 4, kind = "event", ids = {}, count = 1, countSource = "QuestieDB" })
        eq(q.objectives[5], { index = 5, kind = "reputation", ids = { 529 }, count = 3000, countSource = "QuestieDB" })
        eq(q.repMin, { id = 529, value = -42000 })
        eq(q.spots.start, { { map = 2501, x = 30, y = 30 } })
        eq(q.spots[4], { { map = 2501, x = 40, y = 50 }, { map = 2501, x = 41, y = 51 } })
        eq(q.spots[1], nil)
    end)

    test("quest text, unknown count, item starter, empty objectives", function()
        local Data = load()
        eq(Data.GetQuest(7).text, "Kill 10 Kobold Vermin, then return to Marshal McBride.")
        eq(Data.GetQuest(184).starters, { { kind = "item", id = 1972 } })
        eq(Data.GetQuest(184).objectives, {})
        eq(Data.GetQuest(424242), nil)
    end)

    test("NPC, object and item records", function()
        local Data = load()
        local hogger = Data.GetNpc(448)
        eq({ hogger.name, hogger.rank, hogger.minLevel }, { "Hogger", 1, 11 })
        eq(hogger.spots, { { map = 1429, x = 26, y = 92 } })
        eq(Data.GetNpc(197).friendly, "A")
        eq(Data.GetNpc(2786).spots, {})
        eq(Data.GetObject(68).spots, { { map = 1429, x = 42, y = 65 } })
        local scale = Data.GetItem(900001)
        eq(scale.drops, { { id = 300010, rate = 0.55, source = "Wowhead" } })
        eq(scale.objects, { { id = 501, rate = 0.2, source = "CMaNGOS" } })
        eq(scale.vendors, { 300001 })
    end)

    test("drop rates carry their source; unknown rates are nil", function()
        local Data = load()
        local rate, source = Data.GetDropRate(750, 69)
        near(rate, 0.70)
        eq(source, "ForeverDB")
        eq({ Data.GetDropRate(750, 299) }, {})
        eq({ Data.GetDropRate(750, 6) }, {})
    end)

    test("objective sources: kills, drops with rates, objects, vendors", function()
        local Data = load()
        local q = Data.GetQuest(90001)
        eq(Data.ObjectiveSources(q.objectives[1]), { { kind = "npc", id = 300011 }, { kind = "npc", id = 300012 } })
        eq(Data.ObjectiveSources(q.objectives[3]), {
            { kind = "npc", id = 300010, rate = 0.55, source = "Wowhead" },
            { kind = "object", id = 501, rate = 0.2, source = "CMaNGOS" },
            { kind = "vendor", id = 300001 },
        })
        eq(Data.ObjectiveSources(q.objectives[4]), {})
    end)

    test("records are parsed once and cached", function()
        local Data = load()
        ok(Data.GetQuest(7) == Data.GetQuest(7))
        ok(Data.GetNpc(6) == Data.GetNpc(6))
    end)
end)

H.suite("Data variants", function()
    test("faction variant replaces the base record", function()
        local Data = load({ faction = "Horde", class = "WARRIOR" })
        eq(Data.GetQuest(687).starters, { { kind = "npc", id = 2787 } })
        eq(Data.GetNpc(6).spots, { { map = 1429, x = 10, y = 10 } })
        Data = load({ faction = "Alliance", class = "WARRIOR" })
        eq(Data.GetQuest(687).starters, { { kind = "npc", id = 2786 } })
    end)

    test("class variant wins over faction and base", function()
        eq(load({ faction = "Alliance", class = "MAGE" }).GetQuest(8315).nextInChain, 8381)
        eq(load({ faction = "Alliance", class = "DRUID" }).GetQuest(8315).nextInChain, 8382)
        eq(load({ faction = "Alliance", class = "WARRIOR" }).GetQuest(8315).nextInChain, 8316)
    end)

    test("an empty variant removes the record for that faction", function()
        eq(load({ faction = "Horde", class = "WARRIOR" }).GetQuest(700), nil)
        eq(load({ faction = "Alliance", class = "WARRIOR" }).GetQuest(700).name, "Alliance edition")
    end)
end)

H.suite("Data XP and tags", function()
    test("recorded XP, curve estimate, dungeon multiplier", function()
        local Data = load()
        eq({ Data.GetQuestXP(7) }, { 170, "ForeverDB" })
        eq({ Data.GetQuestXP(15) }, { 250, "QuestieDB" })
        eq({ Data.GetQuestXP(184) }, { 1300, "estimate" })
        eq({ Data.GetQuestXP(185) }, { 4000, "estimate" })
    end)

    test("XP estimate: level-and-kind median with its usual range, before the curve", function()
        local Data, ns = load()
        ns.data.world.xpEstimate = { t = { [13] = { 450, 300, 700 } }, o = { [4] = { 360, 250, 420 } }, d = {} }
        eq({ Data.GetQuestXP(184) }, { 450, "estimate", 300, 700 }, "no objectives: talk-to kind")
        eq({ Data.GetQuestXP(33) }, { 360, "estimate", 250, 420 }, "with objectives")
        eq({ Data.GetQuestXP(185) }, { 4000, "estimate" }, "no dungeon estimate: falls back to the curve")
        eq({ Data.GetQuestXP(7) }, { 170, "ForeverDB" }, "recorded XP always wins")
        ns.data.world.xpEstimate = nil
    end)

    test("a Wowhead count names its source, and a local build says so in the status", function()
        local Data, ns = load()
        ns.data.quests[33] = ns.data.quests[33]:gsub("i750:8:C", "i750:8:W")
        ns.data.meta.localOnly = true
        Data.Init({ faction = "Alliance", class = "WARRIOR" })
        eq(Data.GetQuest(33).objectives[1].countSource, "Wowhead")
        ok(Data.status.localOnly)
        contains(table.concat(Data.status.notes, " "), "do not distribute")
    end)

    test("tags: data flags first, then elite mobs, else none", function()
        local Data = load()
        eq({ Data.GetQuestTag(166) }, { "dungeon", "data" })
        eq({ Data.GetQuestTag(176) }, { "elite", "heuristic" })
        eq({ Data.GetQuestTag(177) }, { "elite", "heuristic" }, "item dropped only by elites")
        eq({ Data.GetQuestTag(33) }, { nil, "none" }, "wolves are not elite")
        eq({ Data.GetQuestTag(7) }, { nil, "none" })
    end)
end)

H.suite("Data availability", function()
    local human = { faction = "Alliance", raceId = 1, class = "WARRIOR" }
    local function ctx(extra)
        local c = { faction = human.faction, raceId = human.raceId, class = human.class, completed = {}, inLog = {} }
        for k, v in pairs(extra or {}) do c[k] = v end
        return c
    end

    test("race mask, faction side, class mask", function()
        local Data = load()
        eq({ Data.IsAvailable(7, ctx()) }, { true, nil })
        eq({ Data.IsAvailable(7, ctx({ raceId = 2, faction = "Horde" })) }, { false, "race" })
        eq({ Data.IsAvailable(500, ctx({ raceId = 2, faction = "Horde" })) }, { false, "class" })
        eq({ Data.IsAvailable(500, ctx({ raceId = 2, faction = "Horde", class = "MAGE" })) }, { true, nil })
        eq({ Data.IsAvailable(606, ctx()) }, { false, "race" })
        eq({ Data.IsAvailable(606, ctx({ raceId = 95 })) }, { true, nil }, "Skyborne bit above 32")
    end)

    test("completed, in log, repeatable", function()
        local Data = load()
        eq({ Data.IsAvailable(7, ctx({ completed = { [7] = true } })) }, { false, "completed" })
        eq({ Data.IsAvailable(7, ctx({ inLog = { [7] = true } })) }, { false, "in quest log" })
        eq({ Data.IsAvailable(607, ctx({ completed = { [607] = true } })) }, { true, nil })
    end)

    test("prerequisites: one-of and all-of", function()
        local Data = load()
        eq(Data.IsAvailable(15, ctx()), false)
        eq({ Data.IsAvailable(15, ctx({ completed = { [7] = true } })) }, { true, nil })
        eq(Data.IsAvailable(608, ctx({ completed = { [7] = true } })), false)
        eq(Data.IsAvailable(608, ctx({ completed = { [7] = true, [15] = true } })), true)
    end)

    test("exclusive, later chain step, breadcrumb, parent", function()
        local Data = load()
        local done15 = ctx({ completed = { [15] = true } })
        eq({ Data.IsAvailable(603, done15) }, { false, "exclusive with 15" })
        eq({ Data.IsAvailable(604, done15) }, { false, "later quest done" })
        eq({ Data.IsAvailable(605, ctx({ inLog = { [15] = true } })) }, { false, "breadcrumb target already taken" })
        eq(Data.IsAvailable(602, ctx()), false)
        eq(Data.IsAvailable(602, ctx({ inLog = { [7] = true } })), true)
    end)

    test("skills and reputation: unknown does not block, known does", function()
        local Data = load()
        eq({ Data.IsAvailable(600, ctx()) }, { true, "skill unknown" })
        eq({ Data.IsAvailable(600, ctx({ skills = { [171] = 10 } })) }, { false, "skill" })
        eq({ Data.IsAvailable(600, ctx({ skills = { [171] = 75 } })) }, { true, nil })
        eq({ Data.IsAvailable(601, ctx({ reputations = { [529] = 3000 } })) }, { false, "reputation too high" })
        eq({ Data.IsAvailable(424242, ctx()) }, { false, "unknown quest" })
    end)
end)

H.suite("Data index", function()
    test("quests by map: quest zone and where the starter stands", function()
        local Data = load()
        eq(Data.QuestsInZone(1429), nil, "nil before BuildIndex")
        local checkpoints = 0
        local index = Data.BuildIndex(function() checkpoints = checkpoints + 1 end)
        ok(index.questCount >= 20)
        local list = Data.QuestsInZone(1429)
        local byId = {}
        for _, e in ipairs(list) do byId[e.id] = e end
        eq(byId[7], { id = 7, inZone = true, giverInZone = true })
        eq(byId[176], { id = 176, inZone = true, giverInZone = true }, "object starter located")
        eq(Data.QuestsInZone(2501), { { id = 90001, inZone = true, giverInZone = true } })
        eq(Data.QuestsInZone(1436)[1].id, 166)
        eq(Data.QuestsInZone(9999), {})
    end)

    test("follow-ups from the reverse prerequisite index", function()
        local Data = load()
        Data.BuildIndex()
        eq(Data.GetFollowUps(7), { 15, 608 })
        eq(Data.GetFollowUps(155), { 166 })
        eq(Data.GetFollowUps(1), {})
    end)
end)
