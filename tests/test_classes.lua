-- tests/test_classes.lua: class quest chains. The core (core/Classes.lua and the planner's chain
-- mode) on a small made-up world; the engine and the window on the real data (an Alliance
-- warrior at level 12 in Elwynn Forest, as in test_game.lua).
local H, M = ...
local test, eq, ok, contains = H.test, H.eq, H.ok, H.contains

---------------------------------------------------------------------------------------------
-- A made-up world: two zones side by side (1000 x 1000 yards each: 1 map unit = 10 yards)
---------------------------------------------------------------------------------------------

local function S(map, x, y)
    local n = map * 1e6 + math.floor(x * 10 + 0.5) * 1e3 + math.floor(y * 10 + 0.5)
    local digits, out = "0123456789abcdefghijklmnopqrstuvwxyz", ""
    repeat local d = n % 36; out = digits:sub(d + 1, d + 1) .. out; n = (n - d) / 36 until n == 0
    return out
end

local WARRIOR, MAGE = 1, 128
local EVERY_CLASS = 1 + 2 + 4 + 8 + 16 + 64 + 128 + 256 + 1024

-- The packed quest record (see adapters/Data.lua buildQuest): field 7 is the classes mask.
local function quest(t)
    return table.concat({ t.name or "Q", t.level or 10, t.min or 10, 0, "", 0, t.classes or 0, t.zone or 1, 0, t.flags or "",
        t.xp or "", t.xp and "f" or "", t.starts or "", t.ends or "", t.objectives or "", t.preAll or "", t.preAny or "",
        t.exclusive or "", "", "", "", "", "", "", "", "", "", "", "", 0 }, "|")
end

local function camp(map, x, y, n)
    local out = {}
    for i = 0, (n or 6) - 1 do out[#out + 1] = S(map, x + (i % 3) * 0.5, y + math.floor(i / 3) * 0.5) end
    return table.concat(out, " ")
end

-- The warrior chain: Call to Arms (or its either-or sibling Other Path, far away) > Steel
-- Trial (slow: six boars for little XP) > Proof of Steel, and Grand Trial at level 14.
-- Errand starts and ends where the chain goes and costs two talks; Long Hunt starts there too.
-- Far Away is in the other zone. None of them belongs in the chain's plan.
local function fixture(more)
    local curve = {}
    for i = 1, 60 do curve[i] = i * 100 end
    local quests = {
        [30] = quest({ name = "Call to Arms", classes = WARRIOR, xp = 300, starts = "n100", ends = "n101", exclusive = "42" }),
        [31] = quest({ name = "Steel Trial", classes = WARRIOR, xp = 40, starts = "n101", ends = "n101", preAll = "30",
            objectives = "c200:6:C" }),
        [32] = quest({ name = "Proof of Steel", classes = WARRIOR, xp = 400, starts = "n101", ends = "n100", preAll = "31" }),
        [33] = quest({ name = "Grand Trial", classes = WARRIOR, min = 14, level = 14, xp = 900, starts = "n100", ends = "n100",
            preAll = "32" }),
        [42] = quest({ name = "Other Path", classes = WARRIOR, xp = 100, zone = 2, starts = "n110", ends = "n110", exclusive = "30" }),
        [40] = quest({ name = "Arcane Lesson", classes = MAGE, xp = 300, starts = "n100", ends = "n100" }),
        [41] = quest({ name = "For Everyone", classes = EVERY_CLASS, xp = 100, starts = "n100", ends = "n100" }),
        [60] = quest({ name = "Errand", xp = 200, starts = "n100", ends = "n101" }),
        [50] = quest({ name = "Long Hunt", xp = 900, starts = "n100", ends = "n100", objectives = "c200:20:C" }),
        [20] = quest({ name = "Far Away", zone = 2, xp = 700, starts = "n111", ends = "n111" }),
    }
    for id, rec in pairs(more or {}) do quests[id] = rec end
    return {
        meta = { build = "1.60.1.70888", generated = "2026-11-15", sources = { QuestieDB = "x", ForeverDB = "y" } },
        quests = quests,
        questText = {}, questSpots = {},
        npcs = {
            [100] = "Marshal|10|10|0|2|A|" .. S(1, 50, 50),
            [101] = "Tanner|10|10|0|2|A|" .. S(1, 52, 50),
            [110] = "Captain|10|10|0|2|A|" .. S(2, 20, 50),
            [111] = "Hermit|10|10|0|2|A|" .. S(2, 80, 80),
            [112] = "Scout|10|10|0|2|A|" .. S(2, 22, 50),
            [200] = "Boar|9|10|0|0||" .. camp(1, 60, 50),
        },
        objects = {}, items = {},
        variants = { Quest = {}, Npc = {}, Object = {}, Item = {} },
        world = {
            pace = { [1] = { c = 30, i = 20, o = 15, r = 7 } },
            xpCurve = curve,
            maps = { [1] = { c = 0, t = 0, l = 0, h = 1000, w = 1000 }, [2] = { c = 0, t = 0, l = -1000, h = 1000, w = 1000 } },
            links = {},
            zones = { [1] = "0|A|s|5-14||0|5,0|||Hub~a~50~50~10~5~10|", [2] = "0|C|s|6-14||0|5,5|||Fort~b~20~50~10~6~12|" },
            travel = { speeds = { fly = 30 }, nodes = {}, flights = "", measured = "" },
            enum = { classKeys = { WARRIOR = 1, PALADIN = 2, HUNTER = 4, ROGUE = 8, PRIEST = 16, SHAMAN = 64, MAGE = 128,
                WARLOCK = 256, DRUID = 1024 } },
            dungeons = {},
        },
    }
end

local function load(more, edit)
    M.install()
    local ns = { data = fixture(more) }
    if edit then edit(ns.data) end
    H.loadAddon(H.runtimeFiles(), ns)
    ns.Data.Init({ faction = "Alliance", class = "WARRIOR", clientBuild = "1.60.1.70888" })
    ns.Data.BuildIndex()
    ns.Zones.Reset()
    return ns
end

local function context(ns, extra)
    local s = { level = 10, faction = "Alliance", class = "WARRIOR", map = 1, x = 0.5, y = 0.5, log = {}, completed = {}, capacity = 20 }
    for k, v in pairs(extra or {}) do s[k] = v end
    return ns.Zones.Context(s)
end

local function indexOf(plan, key)
    for i, k in ipairs(plan.order) do if k == key then return i end end
end

local function listedAnywhere(plan, id)
    for _, list in pairs(plan.lists) do
        for _, e in ipairs(list) do if e.id == id then return true end end
    end
    return false
end

H.suite("Class quests (core)", function()
    test("the index lists the class's own quests, not another class's or every class's", function()
        local ns = load()
        eq(ns.Data.ClassQuests("WARRIOR"), { 30, 31, 32, 33, 42 })
        eq(ns.Data.ClassQuests("MAGE"), { 40 })
        eq(ns.Data.ClassQuests("DRUID"), {})
    end)

    test("a chain is its quests linked by what leads to what; open, sig and the next level", function()
        local ns = load()
        local chains = ns.Classes.Chains(context(ns))
        eq(#chains, 1, "one warrior chain (the mage quest is not ours)")
        local c = chains[1]
        eq(c.id, 30, "under its lowest quest id")
        eq(c.quests, { 30, 31, 32, 33, 42 }, "either-or siblings belong to the chain")
        eq(c.open, { 30, 42 })
        eq(c.sig, "30,42")
        eq({ c.level, c.nextLevel, c.inLog }, { 10, 14, false })
    end)

    test("the chain moves on: a sibling taken is never open again, the next quest opens", function()
        local ns = load()
        local c = ns.Classes.Chains(context(ns, { completed = { [30] = true } }))[1]
        eq(c.quests, { 31, 32, 33 }, "Other Path is out: Call to Arms was taken")
        eq(c.sig, "31")
        local log = { { id = 31, title = "Steel Trial", level = 10, isComplete = false, objectives = {} } }
        c = ns.Classes.Chains(context(ns, { completed = { [30] = true }, log = log }))[1]
        eq({ c.sig, c.inLog }, { "31", true }, "a quest in the log is open")
    end)

    test("below the chain's level nothing is open, and it says when it opens", function()
        local ns = load()
        local c = ns.Classes.Chains(context(ns, { level = 9 }))[1]
        eq(#c.open, 0)
        eq(c.nextLevel, 10)
        eq(#ns.Classes.Chains(context(ns, { completed = { [30] = true, [31] = true, [32] = true, [33] = true } })), 0,
            "all done: no chain")
    end)

    test("a chain's plan does every quest of it in order, a slow one too, and is named after its last", function()
        local ns = load()
        local ctx = context(ns)
        local chain = ns.Classes.Chains(ctx)[1]
        local plan = ns.Classes.Plan(chain, ctx)
        local t30, t31, t32 = indexOf(plan, "T:30"), indexOf(plan, "T:31"), indexOf(plan, "T:32")
        ok(t30 and t31 and t32, "the three quests are turned in: " .. table.concat(plan.order, " "))
        ok(t30 < indexOf(plan, "P:31") and t31 < indexOf(plan, "P:32"), "each after the one before")
        eq(indexOf(plan, "P:42"), nil, "one of the either-or siblings only: the near one")
        ok(not listedAnywhere(plan, 31), "the slow quest is never left out as slow")
        eq({ plan.chain, plan.chainQuests, plan.chainName }, { 30, 3, "Proof of Steel" })
        eq(ns.Classes.Facts(chain, plan).laterLevel, 14, "Grand Trial waits for level 14")
    end)

    test("a chain's plan takes the chain only: not a quest at one of its stops, not one in the log", function()
        local ns = load({ [90] = quest({ name = "Courier", xp = 600, starts = "n100", ends = "n101" }) })
        local log = { { id = 90, title = "Courier", level = 10, isComplete = true, objectives = {} } }
        local ctx = context(ns, { log = log })
        local plan = ns.Classes.Plan(ns.Classes.Chains(ctx)[1], ctx)
        local chain = { [30] = true, [31] = true, [32] = true }
        for _, key in ipairs(plan.order) do
            local id = tonumber(key:match("^[PT]:(%d+)$"))
            ok(not id or chain[id], "only the chain's quests: " .. table.concat(plan.order, " "))
        end
        for _, id in ipairs({ 60, 41, 50, 90 }) do
            ok(not listedAnywhere(plan, id), "the others are not listed either")
        end
    end)

    test("a zone's route that does a quest of the chain already does the chain", function()
        local ns = load()
        local chain = ns.Classes.Chains(context(ns))[1]
        ok(ns.Classes.InPlan(chain, { steps = { { quests = { { id = 31 } } } } }))
        ok(not ns.Classes.InPlan(chain, { steps = { { quests = { { id = 60 } } } } }))
        ok(not ns.Classes.InPlan(chain, nil))
    end)

    test("a quest no Forever player has seen is confirmed by a follow-up that needs it", function()
        -- (flags "u": no ForeverDB player has seen it; no XP: no reward in Questie's traces)
        local ns = load({
            [80] = quest({ name = "Hidden Step", flags = "u", starts = "n100", ends = "n100" }),
            [81] = quest({ name = "Seen After", xp = 300, starts = "n100", ends = "n100", preAll = "80" }),
            [82] = quest({ name = "Lone Unseen", flags = "u", starts = "n100", ends = "n100" }),
            [83] = quest({ name = "Also Unseen", flags = "u", starts = "n100", ends = "n100", preAll = "82" }),
            [84] = quest({ name = "Maybe", flags = "u", starts = "n100", ends = "n100" }),
            [85] = quest({ name = "Either", xp = 300, starts = "n100", ends = "n100", preAny = "84,60" }),
            [86] = quest({ name = "Far Back", flags = "u", starts = "n100", ends = "n100" }),
            [87] = quest({ name = "Middle", flags = "u", starts = "n100", ends = "n100", preAny = "86" }),
            [88] = quest({ name = "Seen At Last", xp = 300, starts = "n100", ends = "n100", preAll = "87" }),
        })
        local function unconfirmed(id) return ns.Model.Unconfirmed(ns.Data.GetQuest(id)) end
        eq(unconfirmed(80), false, "Seen After cannot be had without it")
        eq({ unconfirmed(82), unconfirmed(83) }, { true, true }, "nothing after them is seen")
        eq(unconfirmed(84), true, "Either needs only one of Maybe and Errand")
        eq({ unconfirmed(86), unconfirmed(87) }, { false, false }, "through a follow-up confirmed in turn")
    end)

    test("class quests done inside a dungeon: taken in before the run; one done only partly there is kept", function()
        -- Test Keep (dungeon 900): its own quest Keep Business. Keep Oath (warrior) is done
        -- wholly inside, Steel Relic (warrior) partly: a shard from the Keep Guards inside, and
        -- boars outside. Relic Rumor leads to it: a talk filed as a dungeon quest.
        local ns = load({
            [97] = quest({ name = "Keep Business", xp = 500, starts = "n100", ends = "n100", objectives = "c206:1:C" }),
            [94] = quest({ name = "Relic Rumor", classes = WARRIOR, flags = "d", xp = 100, starts = "n100", ends = "n101" }),
            [95] = quest({ name = "Steel Relic", classes = WARRIOR, xp = 800, starts = "n101", ends = "n100", preAny = "94",
                objectives = "i301:1:C;c200:2:C" }),
            [96] = quest({ name = "Keep Oath", classes = WARRIOR, xp = 700, starts = "n100", ends = "n100", objectives = "c205:3:C" }),
        }, function(data)
            data.npcs[205] = "Keep Guard|12|12|1|0||"
            data.npcs[206] = "Keep Boss|13|13|1|0||"
            data.items[301] = "Relic Shard|205:50:f||"
            data.world.dungeons[900] = { name = "Test Keep", lo = 8, hi = 14, min = 6, ent = S(1, 80, 20), bosses = 3,
                quests = "97", confirmed = "97" }
            data.world.inside = { npc = { [205] = 900, [206] = 900 } }
        end)
        local inside = ns.Zones.ClassInside("WARRIOR")[-900]
        eq(inside[95], { full = false, objectives = { 1 } })
        eq(inside[96], { full = true, objectives = { 1 } })
        local ctx = context(ns)
        local plan = ns.Zones.PlanOne(-900, ctx)
        local run = indexOf(plan, "W:D900")
        ok(run, "the run: " .. table.concat(plan.order, " "))
        ok(indexOf(plan, "T:94") and indexOf(plan, "T:94") < indexOf(plan, "P:95"), "the talk before it is planned, then the quest")
        ok(indexOf(plan, "P:95") < run, "Steel Relic is taken in")
        eq(indexOf(plan, "T:95"), nil, "and kept: its boars are elsewhere")
        local step = plan.steps[indexOf(plan, "P:95")]
        eq(step.keep, true)
        contains(ns.Format.StepDetail(step), "the rest is done elsewhere")
        ok(indexOf(plan, "P:96") < run and indexOf(plan, "T:96") > run, "Keep Oath: done inside, turned in after")
        ok(indexOf(plan, "T:97") > run)
        -- its shard found already: nothing left of it in the dungeon
        local log = { { id = 95, title = "Steel Relic", level = 10, isComplete = false,
            objectives = { { finished = true, have = 1, need = 1 }, { finished = false, have = 0, need = 2 } } } }
        plan = ns.Zones.PlanOne(-900, context(ns, { log = log, completed = { [94] = true } }))
        eq(indexOf(plan, "W:D900") ~= nil, true)
        eq(indexOf(plan, "P:95"), nil)
        for _, s in ipairs(plan.steps) do
            for _, q in ipairs(s.quests) do ok(q.id ~= 95, "Steel Relic is not in the dungeon's plan") end
        end
    end)

    test("one of several prerequisites: the follow-up follows whichever of them is planned", function()
        -- Path A and Path B are either-or; Reunion needs one of them (before, it waited for both)
        local ns = load({
            [70] = quest({ name = "Path A", zone = 2, xp = 300, starts = "n110", ends = "n110", exclusive = "71" }),
            [71] = quest({ name = "Path B", zone = 2, xp = 200, starts = "n112", ends = "n112", exclusive = "70" }),
            [72] = quest({ name = "Reunion", zone = 2, xp = 500, starts = "n110", ends = "n112", preAny = "70,71" }),
        })
        local ctx = context(ns, { map = 2, x = 0.21, y = 0.5 })
        local plan = ns.Zones.PlanOne(2, ctx)
        local a, b = indexOf(plan, "T:70"), indexOf(plan, "T:71")
        ok((a ~= nil) ~= (b ~= nil), "one path: " .. table.concat(plan.order, " "))
        local p72 = indexOf(plan, "P:72")
        ok(p72 and p72 > (a or b), "Reunion is planned after the path taken")
        ok(not listedAnywhere(plan, 72), "and not listed as impossible")
    end)
end)

H.suite("Quest search (core)", function()
    test("names match whatever the case, punctuation, spaces, a few typos or a word typed in part", function()
        local ns = load()
        local F = ns.Find
        local function score(q, name) return F.Score(F.Query(q), name) end
        eq(score("kobold camp cleanup", "Kobold Camp Cleanup"), 1000)
        ok(score("KOBOLD CAMP", "Kobold Camp Cleanup") > 800, "case, and the start of the name")
        ok(score("camp clean", "Kobold Camp Cleanup") > 800, "inside the name")
        ok(score("kobld camp", "Kobold Camp Cleanup") > 0, "a letter left out")
        ok(score("warior traning", "A Warrior's Training") > 0, "a typo in each word")
        ok(score("warriors", "A Warrior's Training") > 0, "an apostrophe")
        ok(score("wolvs acros the bordr", "Wolves Across the Border") > 0)
        ok(score("princessmustdie", "Princess Must Die!") > 0, "words run together")
        eq(score("kobold farm", "Kobold Camp Cleanup"), 0, "every word must be found")
        eq(score("xyzzy", "Kobold Camp Cleanup"), 0)
        eq(F.Query("a"), nil, "too short to look for")
        ok(score("kobold camp", "Kobold Camp Cleanup") > score("kobld camp", "Kobold Camp Cleanup"), "an exact word scores higher")
        eq(F.Distance("warrior", "warior", 2), 1)
        eq(F.Distance("tarining", "training", 2), 1, "two letters swapped")
        eq(F.Distance("abcdef", "uvwxyz", 2), 3, "past the limit: limit + 1")
    end)

    test("only quests this character can accept now are found", function()
        local ns = load()
        local function find(text, extra)
            local c = { level = 10, faction = "Alliance", class = "WARRIOR", completed = {}, inLog = {} }
            for k, v in pairs(extra or {}) do c[k] = v end
            return ns.Data.FindQuests(text, c, 10)
        end
        eq(find("call to arms"), { 30 })
        eq(find("cal arms"), { 30 }, "with a typo")
        eq(find("errnd"), { 60 })
        eq(find("arcane lesson"), {}, "a mage's quest")
        eq(find("grand trial"), {}, "for level 14, and its earlier quest is not done")
        eq(find("steel trial"), {}, "its earlier quest is not done")
        eq(find("steel trial", { completed = { [30] = true } }), { 31 })
        eq(find("errand", { completed = { [60] = true } }), {}, "done")
        eq(find("errand", { inLog = { [60] = true } }), {}, "in the log")
    end)

    test("a quest's chain: what it leads to and what leads to it, either-or siblings too", function()
        local ns = load()
        local ctx = context(ns)
        local chain = ns.Classes.ChainOf(31, ctx)
        eq(chain.quests, { 30, 31, 32, 33, 42 })
        eq(chain.id, 31, "under the quest picked")
        eq(ns.Classes.ChainOf(60, ctx).quests, { 60 }, "a quest on its own")
        local plan = ns.Classes.Plan(ns.Classes.ChainOf(30, ctx), ctx)
        ok(indexOf(plan, "T:30") and indexOf(plan, "T:32"), "the chain is planned: " .. table.concat(plan.order, " "))
        eq(ns.Classes.ChainOf(30, context(ns, { completed = { [30] = true, [31] = true, [32] = true, [33] = true } })), nil,
            "all done: nothing")
    end)
end)

---------------------------------------------------------------------------------------------
-- The engine and the window on the real data
---------------------------------------------------------------------------------------------

local E = require("game_env")(H, M)

-- Log in as in E.start, with these quests done as well. With A Warrior's Training (1638) done,
-- the level 10 warrior chain is not in Elwynn's route any more: it is offered.
local function startWith(done)
    local ns = E.installGame()
    local ids = { 783, 5261 }
    for _, id in ipairs(done or {}) do ids[#ids + 1] = id end
    C_QuestLog.GetAllCompletedQuestIDs = function() return ids end
    M.set("LevelScoutDB", nil)
    M.set("LevelScoutCharDB", nil)
    E.noSearch(ns)
    M.login()
    ok(M.settle(), "planning finishes")
    return ns
end

local function said(pattern)
    local n = 0
    for _, line in ipairs(M.printed) do if line:find(pattern, 1, true) then n = n + 1 end end
    return n
end

local function click(widget, mouse) widget.scripts.OnClick(widget, mouse or "LeftButton") end

local function rowWith(ns, text)
    for _, r in ipairs(ns.UI.rows) do
        local m = r:IsShown() and r.model
        if m and ((m.title and m.title:find(text, 1, true)) or (m.section and m.section:find(text, 1, true))) then return r end
    end
end

local function offered(ns, id)
    for _, o in ipairs(ns.Engine.view.chains) do if o.id == id then return o end end
end

local CLASS_TAB = 4

H.suite("Class quests (real data)", function()
    test("accept and turn-in titles carry the quest's level, as the quest log shows it", function()
        local ns = E.start()
        local F = ns.Format
        eq(F.QuestName("Wolves", 4), "[4] Wolves")
        eq(F.QuestName("Wolves", 0), "Wolves", "no level known")
        eq(F.StepTitle({ kind = "accept", quests = { { name = "A", level = 5 }, { name = "B", level = 6 } } }), "Accept: [5] A, [6] B")
        eq(F.StepTitle({ kind = "turnin", quests = { { name = "A", level = 5 } } }), "Turn in: [5] A")
        local seen = false
        for i, step in ipairs(ns.Engine.view.plan.steps) do
            local q = step.quests[1]
            if (step.kind == "accept" or step.kind == "turnin") and q and (q.level or 0) > 0 then
                contains(F.StepTitle(step), "[" .. q.level .. "] " .. q.name)
                seen = true
            end
        end
        ok(seen, "the route has quests with a level")
        local row = ns.UI.rows[1].model
        if row.step and (row.step.kind == "accept" or row.step.kind == "turnin") and (row.step.quests[1].level or 0) > 0 then
            contains(row.title, "[" .. row.step.quests[1].level .. "]", "on the route's rows too")
        end
    end)

    test("a chain the leveling route already does is not offered", function()
        local ns = E.start()
        local view = ns.Engine.view
        local inRoute = false
        for _, step in ipairs(view.plan.steps) do
            for _, q in ipairs(step.quests or {}) do if q.id == 1638 then inRoute = true end end
        end
        ok(inRoute, "A Warrior's Training is in Elwynn's route")
        eq(offered(ns, 1638), nil)
        eq(#view.chains, 0)
        local tab = LevelScoutFrame.tabButtons[CLASS_TAB]
        ok(not tab:IsShown(), "nothing on the Class tab: no Class tab")
        ok(LevelScoutFrame.tabButtons[3]:IsShown())
        eq(LevelScoutFrame.tabButtons[1].width, LevelScoutFrame.tabButtons[3].width)
        local three = LevelScoutFrame.tabButtons[1].width
        -- a chain on offer: the tab is there, the others narrower; gone again when there is none
        view.chains = { { id = 1, name = "Test", sig = "1", count = 1, seconds = 60, xp = 100, zones = {}, facts = {}, new = true } }
        ns.UI.Refresh()
        ok(tab:IsShown())
        ok(LevelScoutFrame.tabButtons[1].width < three)
        click(tab)
        eq(ns.UI.state.tab, "class")
        view.chains = {}
        ns.UI.Refresh()
        ok(not tab:IsShown())
        eq(ns.UI.state.tab, "route", "its tab gone, the window is back on the route")
    end)

    test("an available chain: one line in chat, the Class tab glows until it is opened", function()
        local ns = startWith({ 1638 })
        local o = offered(ns, 1638)
        ok(o and o.new, "the warrior chain is on offer, and news")
        ok(o.count > 0 and o.seconds > 0 and o.xp > 0 and #o.zones > 0)
        local tab = LevelScoutFrame.tabButtons[CLASS_TAB]
        eq(tab.name, "Class")
        ok(tab.glowing and tab.glow:IsShown(), "the tab glows")
        contains(tab.label.text, "New")
        local banner = LevelScoutFrame.banner
        ok(not (banner:IsShown() and (banner.label.text or ""):find("lass quest")), "no banner for it (a move-on one may be up)")
        eq(said("is now available"), 1)
        contains(table.concat(M.printed, "\n"), "Class tab")
        ns.Engine.Replan(true)
        ok(M.settle())
        eq(said("is now available"), 1, "said once, not on every plan")
        ok(tab.glowing, "still glowing: the tab was not opened")
        click(tab)
        eq(ns.UI.state.tab, "class")
        ok(not tab.glowing and not tab.glow:IsShown(), "opened: the glow is gone")
        eq(ns.Engine.chardb.classChains[1638].seen, o.sig)
        local row = rowWith(ns, ns.Format.QuestName(o.name, o.level))
        ok(row, "the chain is listed, with its level")
        contains(row.model.detail, "New", "marked new while the tab stays open")
        row.scripts.OnEnter(row)
        local tip = table.concat(M.tooltip.lines, "\n")
        contains(tip, "Starts at")
        contains(tip, "Click: plan it")
        click(LevelScoutFrame.tabButtons[1])
        ok(not tab.glowing, "seen: it does not glow again")
        click(tab)
        ok(not rowWith(ns, o.name).model.detail:find("New", 1, true), "and is not new any more")
    end)

    test("right-click turns a chain off; listed apart, a click brings it back", function()
        local ns = startWith({ 1638 })
        local o = offered(ns, 1638)
        click(LevelScoutFrame.tabButtons[CLASS_TAB])
        click(rowWith(ns, o.name), "RightButton")
        ok(offered(ns, 1638).never, "not suggested")
        ok(rowWith(ns, "Not suggested"), "a section of its own")
        local row = rowWith(ns, o.name)
        ok(row and row.model.dim)
        click(row)
        ok(not offered(ns, 1638).never, "suggested again")
        ok(rowWith(ns, "Available"))
        ok(not LevelScoutFrame.tabButtons[CLASS_TAB].glowing, "not as news")
    end)

    test("picked, the chain is the plan until it is done; then leveling goes on", function()
        local ns = startWith({ 1638 })
        local view = ns.Engine.view
        local name = offered(ns, 1638).name
        click(LevelScoutFrame.tabButtons[CLASS_TAB])
        click(rowWith(ns, name))
        ok(M.settle())
        eq(ns.UI.state.tab, "route", "picking one shows its route")
        eq(view.plan.chain, 1638, "the chain's plan is shown")
        eq(view.chain.id, 1638)
        eq(LevelScoutFrame.title.text, "Class quest: " .. ns.Format.QuestName(view.chain.name, view.chain.level))
        contains(LevelScoutFrame.summaryText.text, "left")
        eq(view.moveOn.suggest, false, "no move-on banner")
        eq(view.itinerary, nil, "no itinerary")
        eq(offered(ns, 1638), nil, "not offered while followed")
        local last = ns.UI.state.models[#ns.UI.state.models]
        contains(last.section or "", "Then: back to leveling", "the route ends with where leveling goes on")
        click(LevelScoutFrame.tabButtons[CLASS_TAB])
        ok(rowWith(ns, "Following"), "the Class tab shows the chain followed")
        ns.Engine.Replan(true)
        ok(M.settle())
        eq(view.plan.chain, 1638, "a full re-plan keeps the chain")
        -- every quest of the chain turned in
        for _, id in ipairs(view.chain.quests) do M.fire("QUEST_TURNED_IN", id) end
        ok(M.settle())
        eq(view.chain, nil)
        eq(view.plan.chain, nil, "a zone's route again")
        ok(view.zone ~= nil)
        eq(said("Class quest done: |cffffd100" .. name), 1, "chat says the chain is done")
        eq(LevelScoutFrame.title.text, view.zoneName)
    end)

    test("after a /reload the chain is on screen at once, in its saved order, before the zones are ranked", function()
        local ns = startWith({ 1638 })
        ns.Engine.SetChain(1638)
        ok(M.settle())
        local saved = LevelScoutCharDB
        eq(saved.chainRoute.chain, 1638)
        eq(saved.chainRoute.order, ns.Engine.view.plan.order, "the order is saved with the character")
        -- /reload: the addon starts again with the same saved variables
        local db = LevelScoutDB
        ns = E.installGame()
        C_QuestLog.GetAllCompletedQuestIDs = function() return { 783, 5261, 1638 } end
        M.set("LevelScoutDB", db)
        M.set("LevelScoutCharDB", saved)
        E.noSearch(ns)
        local seen
        local rank = ns.Zones.Rank
        ns.Zones.Rank = function(...)
            local plan = ns.Engine.view.plan
            if seen == nil then seen = plan and { chain = plan.chain, order = plan.order, title = LevelScoutFrame.title.text } or false end
            return rank(...)
        end
        M.login()
        ok(M.settle())
        ok(seen, "a route was on screen when the zones were ranked")
        eq(seen.chain, 1638, "the chain's")
        eq(seen.order, saved.chainRoute.order, "in the order it had")
        contains(seen.title, "Class quest: ")
        eq(ns.Engine.view.plan.chain, 1638)
    end)

    test("Back to the leveling plan, or a zone picked, leaves the chain", function()
        local ns = startWith({ 1638 })
        local view = ns.Engine.view
        ns.Engine.SetChain(1638)
        ok(M.settle())
        eq(view.plan.chain, 1638)
        ns.Engine.EndChain()
        ok(M.settle())
        eq(view.chain, nil)
        eq(view.plan.chain, nil)
        local o = offered(ns, 1638)
        ok(o and not o.new, "on offer again, not as news")
        ns.Engine.SetChain(1638)
        ok(M.settle())
        local map = view.ranked[1].map
        ns.Engine.SetZone(map)
        ok(M.settle())
        eq(view.chain, nil, "picking a zone leaves the chain")
        eq(view.zone, map)
    end)

    test("a paladin chain through a quest no Forever player has seen is planned to its end", function()
        -- A Strange Artifact (78088) > ... > A Second Opinion (78090, not seen in Forever) >
        -- Earning Your Salt (78091, seen) > It Must Be Destroyed (78092); quests of level 30,
        -- offered from level 26 (they are red before). Planned at 30: below it the last quest waits
        -- for red mobs (a level 34 mob stands by the Motes of Mannoroth in Ashenvale, Cost.RED_MOB)
        local ns = E.installGame({ questiedb = M.questieDB("Alliance", "PALADIN") })
        M.set("UnitClass", function() return "Paladin", "PALADIN", 2 end)
        M.set("UnitLevel", function() return 30 end)
        M.set("UnitXP", function() return 0 end)
        M.set("UnitXPMax", function() return 20000 end)
        M.set("LevelScoutDB", nil)
        M.set("LevelScoutCharDB", nil)
        E.noSearch(ns)
        M.login()
        ok(M.settle())
        eq(ns.Model.Unconfirmed(ns.Data.GetQuest(78090)), false, "shown to exist by Earning Your Salt")
        local o = offered(ns, 78088)
        ok(o, "the chain is on offer")
        eq(o.count, 5, "all five quests")
        eq(o.name, "It Must Be Destroyed")
        M.questieDB("Alliance", "WARRIOR") -- (the other tests play a warrior)
    end)

    test("the Quests tab finds a quest by name; picked, it is the plan with its chain", function()
        local ns = E.start()
        local view = ns.Engine.view
        local found = ns.Engine.FindQuests("princes must die")
        ok(found[1], "found despite the typo")
        eq(found[1].name, "Princess Must Die!")
        click(LevelScoutFrame.tabButtons[3])
        local box = LevelScoutFrame.search.box
        ok(LevelScoutFrame.search:IsShown(), "the search box is on the Quests tab")
        box:SetText("PRINCES must die")
        box.scripts.OnTextChanged(box)
        ok(M.settle())
        ok(rowWith(ns, "Quests you can accept"), "the results")
        local row = rowWith(ns, "Princess Must Die!")
        ok(row, "the quest is listed")
        contains(row.model.title, "[" .. found[1].level .. "]")
        click(row)
        ok(M.settle())
        eq(ns.UI.state.tab, "route", "picked: its route is shown")
        eq(box:GetText(), "", "the box is cleared")
        eq(view.chain.kind, "quest")
        eq(view.plan.chain, found[1].id)
        contains(LevelScoutFrame.title.text, "Quest: ")
        for _, step in ipairs(view.plan.steps) do
            for _, q in ipairs(step.quests) do ok(view.chain.set[q.id], "only the quest's chain is planned") end
        end
        click(LevelScoutFrame.tabButtons[3])
        ok(rowWith(ns, "Princess Must Die!") and ns.UI.rows[1].model.current, "the Quests tab shows what is followed")
        eq(offered(ns, found[1].id), nil, "not a class chain")
        ns.Engine.EndChain()
        ok(M.settle())
        eq(view.chain, nil, "back to leveling")
        -- Enter takes the best match
        box:SetText("fargodeep mine")
        box.scripts.OnTextChanged(box)
        ok(M.settle())
        box.scripts.OnEnterPressed(box)
        ok(M.settle())
        eq(view.chain and view.chain.kind, "quest")
        eq(ns.Data.GetQuest(view.plan.chain).name, "The Fargodeep Mine")
    end)

    test("a quest of the chain dropped ends the chain; one turned in does not", function()
        local ns = startWith({ 1638 })
        local view = ns.Engine.view
        ns.Engine.SetChain(1638)
        ok(M.settle())
        local id = view.chain.quests[1]
        M.fire("QUEST_REMOVED", id)
        ok(M.settle())
        eq(view.chain and view.chain.id, 1638, "the client cannot tell: kept")
        C_QuestLog.IsQuestFlaggedCompleted = function() return true end
        M.fire("QUEST_REMOVED", id)
        ok(M.settle())
        eq(view.chain and view.chain.id, 1638, "turned in: kept")
        C_QuestLog.IsQuestFlaggedCompleted = function() return false end
        M.fire("QUEST_REMOVED", id)
        ok(M.settle())
        eq(view.chain, nil, "dropped: back to leveling")
        eq(said("You dropped"), 1)
    end)
end)
