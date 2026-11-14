-- tests/test_game.lua: game API wrapper, coroutine runner, slash commands (smoke).
local H, M = ...
local test, eq, ok, contains, near = H.test, H.eq, H.ok, H.contains, H.near

local requested
local SECRET = setmetatable({}, { __tostring = function() return "<secret>" end })

local function installGame(over)
    over = over or {}
    M.install()
    M.set("issecretvalue", function(v) return v == SECRET end)
    M.set("IsInInstance", function() return over.inInstance or false end)
    M.set("InCombatLockdown", function() return false end)
    M.set("UnitLevel", function() return 12 end)
    M.set("UnitXP", function() return 3000 end)
    M.set("UnitXPMax", function() return 7400 end)
    M.set("GetXPExhaustion", function() return over.rested end)
    M.set("GetMaxPlayerLevel", function() return 60 end)
    M.set("UnitFactionGroup", function() return "Alliance" end)
    M.set("UnitRace", function() return "Human", "Human", 1 end)
    M.set("UnitClass", function() return "Warrior", "WARRIOR", 1 end)
    M.set("GetBuildInfo", function() return "1.60.1", "70888", "Nov 1 2026", 16001 end)
    M.set("HaveQuestData", function(id) return id ~= 424242 end)
    M.set("C_Map", {
        GetBestMapForUnit = function() return over.mapId == nil and 1429 or over.mapId end,
        GetPlayerMapPosition = function()
            if over.positionError then error("no position") end
            return { x = over.x or 0.42, y = 0.65 }
        end,
    })
    local log = {
        { title = "Elwynn Forest", isHeader = true },
        { title = "Kobold Camp Cleanup", questID = 7, level = 2 },
        { title = "Hidden", questID = 999, isHidden = true },
        { title = "Wolves Across the Border", questID = 33, level = 4 },
    }
    M.set("C_QuestLog", {
        GetNumQuestLogEntries = function() return #log, 2 end,
        GetInfo = function(i) return log[i] end,
        IsComplete = function(id) return id == 33 end,
        IsFailed = function() return false end,
        GetQuestObjectives = function(id)
            if id == 7 then
                return { { text = "Kobold Vermin slain: 3/10", type = "monster", finished = false,
                    numFulfilled = 3, numRequired = 10 } }
            end
            return { { text = "Tough Wolf Meat: 8/8", type = "item", finished = true, numFulfilled = 8, numRequired = 8 } }
        end,
        GetAllCompletedQuestIDs = function() return { 783, 5261 } end,
        GetMaxNumQuestsCanAccept = function() return 40 end,
        GetQuestTagInfo = function(id) if id == 166 then return { tagID = 81, tagName = "Dungeon" } end end,
        RequestLoadQuestByID = function(id) requested = id end,
    })
    if over.rewardXP then
        M.set("GetQuestLogRewardXP", function(id) return id == 7 and 170 or 340 end)
    end
    return H.loadAddon()
end

H.suite("Game", function()
    test("player state", function()
        local ns = installGame()
        local p = ns.Game.GetPlayer()
        eq({ p.level, p.xp, p.xpMax, p.rested, p.maxLevel, p.race, p.class },
            { 12, 3000, 7400, 0, 60, 1, 1 })
    end)

    test("position outside instances; nil inside, on error or when secret", function()
        local ns = installGame()
        eq({ ns.Game.GetPosition() }, { 1429, 0.42, 0.65 })
        ns = installGame({ inInstance = true })
        eq(ns.Game.GetPosition(), nil)
        ns = installGame({ positionError = true })
        eq(ns.Game.GetPosition(), nil)
        ns = installGame({ x = SECRET })
        eq(ns.Game.GetPosition(), nil)
        ns = installGame({ mapId = false })
        eq(ns.Game.GetPosition(), nil)
    end)

    test("quest log skips headers and hidden entries, maps objectives", function()
        local ns = installGame()
        local log = ns.Game.GetQuestLog()
        eq(#log, 2)
        eq(log[1].id, 7)
        eq(log[1].objectives, { { text = "Kobold Vermin slain: 3/10", type = "monster", finished = false,
            have = 3, need = 10 } })
        eq(log[1].rewardXP, nil, "GetQuestLogRewardXP absent")
        ok(log[2].isComplete)
        eq(log[2].logIndex, 4)
    end)

    test("quest log reward XP when the client provides it", function()
        local ns = installGame({ rewardXP = true })
        local log = ns.Game.GetQuestLog()
        eq({ log[1].rewardXP, log[2].rewardXP }, { 170, 340 })
    end)

    test("completed quests and log capacity", function()
        local ns = installGame()
        eq(ns.Game.GetCompletedQuests(), { [783] = true, [5261] = true })
        eq(ns.Game.GetQuestLogCapacity(), 40)
    end)

    test("player context for data variants", function()
        local ns = installGame()
        eq(ns.Game.GetPlayerContext(), { faction = "Alliance", class = "WARRIOR", raceId = 1, clientBuild = "1.60.1.70888" })
    end)

    test("game quest tags; unloaded quests are requested", function()
        local ns = installGame()
        eq({ ns.Game.GetQuestTag(166) }, { "dungeon", true })
        eq({ ns.Game.GetQuestTag(7) }, { nil, true })
        requested = nil
        eq({ ns.Game.GetQuestTag(424242) }, { nil, false })
        eq(requested, 424242)
    end)

    test("missing namespaces degrade to empty results", function()
        local ns = installGame()
        M.set("C_QuestLog", nil)
        M.set("C_Map", nil)
        eq(ns.Game.GetQuestLog(), {})
        eq(ns.Game.GetCompletedQuests(), {})
        eq(ns.Game.GetQuestLogCapacity(), nil)
        eq(ns.Game.GetPosition(), nil)
    end)
end)

H.suite("Async", function()
    test("job runs across frames within the budget and reports its result", function()
        M.install()
        local ns = H.loadAddon()
        local frames = 0
        local result
        ns.Async.Run("job", function(checkpoint)
            local sum = 0
            for i = 1, 10 do
                M.clock = M.clock + 1 -- each unit of work costs 1 ms
                sum = sum + i
                checkpoint()
            end
            return sum
        end, function(okRun, value) result = { okRun, value } end)
        local frame = M.frames[#M.frames]
        while frame.scripts.OnUpdate do
            frames = frames + 1
            frame.scripts.OnUpdate()
            ok(frames < 50, "runaway")
        end
        eq(result, { true, 55 })
        ok(frames >= 2, "work was split over frames (" .. frames .. ")")
    end)

    test("a job error is delivered, not raised", function()
        M.install()
        local ns = H.loadAddon()
        local result
        ns.Async.Run("bad", function() error("kaput") end, function(okRun, err) result = { okRun, err } end)
        M.frames[#M.frames].scripts.OnUpdate()
        eq(result[1], false)
        contains(result[2], "kaput")
    end)

    test("same name replaces the running job", function()
        M.install()
        local ns = H.loadAddon()
        local done = {}
        ns.Async.Run("x", function(cp) M.clock = M.clock + 10; cp(); return 1 end, function(_, v) done[#done + 1] = v end)
        ns.Async.Run("x", function() return 2 end, function(_, v) done[#done + 1] = v end)
        M.frames[#M.frames].scripts.OnUpdate()
        eq(done, { 2 })
        ok(not ns.Async.IsRunning("x"))
    end)
end)

H.suite("Commands", function()
    local function slash(msg) SlashCmdList.FOREVERLEVELING(msg) end
    local function output() return table.concat(M.printed, "\n") end

    test("login, /zr status, /zr quest, /zr about, /zr log, /zr pos (real data)", function()
        installGame()
        M.login()
        ok(ForeverLeveling.Data.usable, "data usable")
        slash("status")
        contains(output(), "data: client build " .. ForeverLeveling.data.meta.build)
        contains(output(), "TomTom: ok")
        slash("quest 7")
        contains(output(), "Kobold Camp Cleanup")
        contains(output(), "obj 1 kill x10 (CMaNGOS)")
        contains(output(), "available false - in quest log")
        slash("quest 1")
        contains(output(), "quest 1: not in ForeverLeveling's data")
        slash("about")
        contains(output(), "Data from ForeverDB.net (https://foreverdb.net)")
        slash("log")
        contains(output(), "quest log: 2 / 40")
        slash("pos")
        contains(output(), "uiMapID 1429")
    end)

    test("/fl zone builds the index asynchronously, then reports", function()
        installGame()
        M.login()
        ok(not ForeverLeveling.Data.IsIndexBuilt(), "login does not block on the index")
        ok(M.settle(), "background work finishes")
        ok(ForeverLeveling.Data.IsIndexBuilt())
        slash("zone")
        contains(output(), "map 1429: ")
    end)

    test("missing data: login prints a clear message, commands refuse", function()
        M.install()
        H.loadAddon(H.runtimeFiles())
        M.login()
        contains(output(), "ForeverLeveling's data files are missing")
        slash("quest 7")
        contains(output(), "data not usable")
        slash("about")
        contains(output(), "Data from ForeverDB.net")
    end)
end)

H.suite("Engine and window (real data)", function()
    local function slash(msg) SlashCmdList.FOREVERLEVELING(msg) end
    local function output() return table.concat(M.printed, "\n") end
    local function start(over, opts)
        local ns = installGame(over)
        if opts and opts.noTomTom then M.set("TomTom", nil) end
        M.set("ForeverLevelingDB", nil)
        M.set("ForeverLevelingCharDB", nil)
        -- These tests are about the engine and the window, not about how good the route is.
        -- Nine tenths of their time was the route search (every zone, several times a test), so
        -- it is off here unless a test asks for it (opts.search). The search has its own tests
        -- ("Planner search") and tests/bench.lua.
        if not (opts and opts.search) then ns.Planner.SEARCH_ITERATIONS = 0 end
        if opts and opts.goal then ns.Planner.GOAL = opts.goal end
        M.login()
        ok(M.settle(), "planning finishes")
        return ns
    end
    local function rowTexts(ns)
        local out = {}
        for _, r in ipairs(ns.UI.rows) do
            if r:IsShown() and r.model then out[#out + 1] = r.model.title or r.model.section end
        end
        return out
    end

    test("login plans in the background and shows the route with a waypoint", function()
        local ns = start(nil, { search = true }) -- the whole thing once, as in the game
        local view = ns.Engine.view
        eq(view.status, "ready")
        eq(view.zone, 1429, "the zone we stand in")
        ok(#view.plan.steps > 5, "a real route")
        ok(#view.ranked >= 2, "other zones ranked")
        eq(ns.Guide.mode, "tomtom")
        local step = view.plan.steps[1]
        ok(step.loc and step.loc.map == 1429)
        -- the window
        ok(ForeverLevelingFrame:IsShown())
        eq(ForeverLevelingFrame.title.text, "Map 1429", "no map names in the test client")
        contains(ForeverLevelingFrame.summaryText.text, "steps")
        ok(tonumber((ForeverLevelingFrame.rate.text:gsub("k", ""))), "XP per hour is shown")
        eq(ForeverLevelingFrame.rate.text, ns.Format.Number(view.plan.score),
            "the header shows the rate judged on at least an hour, not a short route's pace")
        local texts = rowTexts(ns)
        ok(#texts >= 5, "rows are drawn")
        ok(ns.UI.rows[1].model.current, "the first row is the current step")
        eq(ForeverLevelingFrame.logText.text, "Log 2/40")
        eq(ForeverLevelingFrame.status.text, "TomTom arrow")
    end)

    test("the surplus goal: the first ranking works R out, the next one starts from the last ranking's best score", function()
        local ns = start(nil, { goal = "surplus" })
        local view = ns.Engine.view
        eq(view.status, "ready")
        local first = view.ranked[1].plan
        ok(first.R and first.R > 0, "plans carry R")
        local best = 0
        for _, z in ipairs(view.ranked) do best = math.max(best, ns.Zones.AltScore(z.plan)) end
        ns.Engine.Replan(true)
        ok(M.settle(), "planning finishes")
        for _, z in ipairs(view.ranked) do
            near(z.plan.R, best / 3600, 1e-9, "the next ranking is planned against the last one's best score")
        end
        eq(view.ranked[1].plan.value >= view.ranked[#view.ranked].plan.value, true, "ranked by value")
    end)

    test("quests accepted in a row at one NPC are a single row", function()
        local ns = start()
        local steps = ns.Engine.view.plan.steps
        -- consecutive accepts (or turn-ins) at the same NPC and spot
        local merged = 0
        for i = 2, #steps do
            local a, b = steps[i - 1], steps[i]
            if a.kind ~= "work" and a.kind == b.kind and a.target == b.target and a.loc.map == b.loc.map
                and math.abs(a.loc.mx - b.loc.mx) < 0.6 and math.abs(a.loc.my - b.loc.my) < 0.6 then merged = merged + 1 end
        end
        ns.UI.state.tab, ns.UI.state.scroll = "route", 0
        ns.UI.Refresh()
        local stepRows, grouped = 0, 0
        for _, m in ipairs(ns.UI.state.models) do
            if m.step then
                stepRows = stepRows + 1
                if #m.step.quests > 1 and m.step.kind ~= "work" then grouped = grouped + 1 end
            end
        end
        eq(stepRows, #steps - merged, "each such run is one row")
        ok(merged == 0 or grouped > 0, "a grouped row carries several quests")
        eq(ns.Format.StepTitle({ kind = "accept", quests = { { name = "A" }, { name = "B" }, { name = "C" } } }), "Accept: A +2 more")
        -- the grouping itself, on a made-up plan
        local loc = { map = 1429, mx = 40, my = 60 }
        local function step(kind, name, target) return { kind = kind, action = kind, target = target, loc = loc, travel = 0, seconds = 8, xp = 10, quests = { { id = 1, name = name } } } end
        ns.Engine.view.plan.steps = { step("accept", "A", "Bob"), step("accept", "B", "Bob"), step("accept", "C", "Ann"), step("turnin", "A", "Bob") }
        ns.UI.Refresh()
        local titles = {}
        for _, m in ipairs(ns.UI.state.models) do if m.step then titles[#titles + 1] = m.title .. "|" .. tostring(m.right) end end
        eq(titles, { "A, B|+20", "C|+10", "A|+10" })
    end)

    test("quests that start in another zone are named in the route: on top before going, below once there", function()
        local ns = start()
        local view = ns.Engine.view
        local function pickupAt()
            ns.UI.state.tab, ns.UI.state.scroll = "route", 0
            ns.UI.Refresh()
            for i, m in ipairs(ns.UI.state.models) do
                if m.pill == "PICK UP" then return i, m end
            end
        end
        ok(#view.plan.lists.elsewhere > 0, "Elwynn has a quest whose giver is elsewhere")
        local i, m = pickupAt()
        ok(i and i > 2, "we are in the zone: the reminder is below the route")
        contains(m.title, "1 quest")
        contains(m.detail, view.plan.lists.elsewhere[1].name)
        m.tip()
        -- a zone we are not in yet: the reminder comes first
        local other
        for _, z in ipairs(view.ranked) do
            if z.map ~= view.here and #z.plan.lists.elsewhere > 0 and #z.plan.steps > 0 then other = z.map; break end
        end
        ok(other, "another ranked zone has pickups elsewhere")
        ns.Engine.SetZone(other)
        ok(M.settle())
        local j = pickupAt()
        eq(j, 2, "right under the 'Get before you go' heading at the top")
        eq(ns.UI.state.models[1].section, "Get before you go")
        -- the last of them ends in the light line, then the route under a heading of its own
        local models, last = ns.UI.state.models, nil
        for i, m in ipairs(models) do if m.pill == "PICK UP" then last = i end end
        ok(models[last].edge, "the last pick-up row's bottom line is the light one")
        eq(models[last + 1].section, "Route")
        ok(models[last + 1].h > models[1].h, "a little space before the Route heading")
        ok(models[last + 2].step, "then the route itself")
        for i = 1, last - 1 do ok(not models[i].edge, "only the last pick-up row") end
        -- a zone with nothing to get elsewhere: no heading, no line, no Route heading
        local plain
        for _, z in ipairs(view.ranked) do
            if z.map ~= view.here and #z.plan.lists.elsewhere == 0 and #z.plan.steps > 0 then plain = z.map; break end
        end
        ok(plain, "a ranked zone with nothing to get elsewhere")
        if plain then
            ns.Engine.SetZone(plain)
            ok(M.settle())
            for _, m in ipairs(ns.UI.state.models) do
                ok(m.section ~= "Get before you go" and m.section ~= "Route" and not m.edge, tostring(m.section))
            end
        end
        ns.Engine.SetZone(other)
        ok(M.settle())
        ForeverLevelingDB.window.collapsed = true
        ns.UI.Refresh()
        ok(ns.UI.state.models[1].current, "collapsed still shows the current step")
    end)

    test("quests in the log are planned from their live progress", function()
        local ns = start()
        local order = table.concat(ns.Engine.view.plan.order, " ")
        ok(not order:find("P:7 ", 1, true) and not order:find("P:33 ", 1, true), "no accept step for quests in the log")
        local left = false
        for _, e in ipairs(ns.Engine.view.plan.lists.skipped) do if e.id == 33 then left = true end end
        ok(order:find("T:33", 1, true) or left, "Wolves Across the Border is complete: turn it in (or leave it out as slow)")
        ok(not order:find("W:[^ ]*#33", 1) , "and nothing is left to do for it")
        local kobolds
        for _, s in ipairs(ns.Engine.view.plan.steps) do
            for _, p in ipairs(s.parts or {}) do if p.quest == 7 then kobolds = p end end
        end
        local skipped = false
        for _, e in ipairs(ns.Engine.view.plan.lists.skipped) do if e.id == 7 then skipped = true end end
        ok(skipped or (kobolds and kobolds.need == 7 and kobolds.have == 3), "7 of 10 kobolds left (or the quest is left out as slow)")
    end)

    test("tabs, tooltips, clicking a zone, skipping and restoring a quest", function()
        local ns = start()
        local UI, view = ns.UI, ns.Engine.view
        -- tooltip of the current step
        local row = UI.rows[1]
        row.scripts.OnEnter(row)
        ok(#M.tooltip.lines >= 3, "step tooltip")
        row.scripts.OnLeave(row)
        -- skip the current step's quest
        local id, name = row.model.step.quests[1].id, row.model.step.quests[1].name
        row.scripts.OnClick(row, "RightButton")
        contains(output(), "Skipped " .. name)
        ok(M.settle())
        ok(ns.Engine.IsIgnored(id))
        for _, s in ipairs(ns.Engine.view.plan.steps) do
            for _, q in ipairs(s.quests) do ok(q.id ~= id, "the skipped quest is out of the route") end
        end
        -- Quests tab lists it; clicking brings it back
        ForeverLevelingFrame.tabButtons[3].scripts.OnClick(ForeverLevelingFrame.tabButtons[3], "LeftButton")
        eq(UI.state.tab, "quests")
        local found
        for i = 1, 40 do
            for _, r in ipairs(UI.rows) do
                if r:IsShown() and r.model and r.model.title == name then found = r end
            end
            if found then break end
            ForeverLevelingFrame.list.scripts.OnMouseWheel(ForeverLevelingFrame.list, -1)
        end
        ok(found, "the skipped quest is listed under Quests")
        found.scripts.OnClick(found, "LeftButton")
        ok(M.settle())
        ok(not ns.Engine.IsIgnored(id))
        -- Zones tab: click another zone
        ForeverLevelingFrame.tabButtons[2].scripts.OnClick(ForeverLevelingFrame.tabButtons[2], "LeftButton")
        local other
        for _, r in ipairs(UI.rows) do
            if r:IsShown() and r.model and r.model.rightSub and not r.model.current and not r.model.itinerary then other = other or r end
        end
        eq(UI.rows[1].model.title, "Flight paths unknown", "a tip until a flight map has been seen")
        local firstZone
        for _, m in ipairs(UI.state.models) do
            if m.rightSub and not m.itinerary then firstZone = m; break end
        end
        ok(firstZone and firstZone.current, "the zone in hand is always the first zone listed")
        for _, m in ipairs(UI.state.models) do
            if m.rightSub and not m.itinerary then
                eq(m.title:find("|TInterface\\Minimap\\Dungeon", 1, true) ~= nil, m.dungeon == true, "a dungeon, and only a dungeon, carries the dungeon icon")
            end
        end
        -- the next hours across zones, when that is more than staying here
        local it = ns.Engine.view.itinerary
        ok(it and #it.segments >= 1 and it.xp > 0 and it.horizon == ns.Zones.HORIZON, "an itinerary is worked out with the ranking")
        for _, m in ipairs(UI.state.models) do
            if m.itinerary then
                ok(#it.segments > 1 or it.segments[1].map ~= ns.Engine.view.zone, "shown only when it says more than 'stay'")
                contains(m.title, it.segments[1].name)
                ok(#m.tip() >= 3, "itinerary tooltip")
            end
        end
        other.model.tip()
        ok(other, "another zone is listed")
        other.scripts.OnEnter(other)
        ok(#M.tooltip.lines >= 3, "zone tooltip")
        other.scripts.OnClick(other, "LeftButton")
        ok(M.settle())
        ok(ns.Engine.view.zone ~= 1429, "the clicked zone is shown")
        eq(UI.state.tab, "route")
        eq(ForeverLevelingCharDB.zone, ns.Engine.view.zone, "the choice is saved")
    end)

    test("a level-up plans everything again, at the new level", function()
        local ns = start()
        eq(ns.Engine.view.level, 12)
        local ranked = ns.Engine.view.ranked
        -- The game still reports the old level when the event arrives: the event's level counts.
        M.fire("PLAYER_LEVEL_UP", 13)
        ok(M.settle())
        eq(ns.Engine.view.level, 13)
        ok(ns.Engine.view.ranked ~= ranked, "the zones are ranked again, not only the shown one")
        M.set("UnitLevel", function() return 13 end)
        M.clock = M.clock + 5000
        ns.Engine.Replan(true)
        ok(M.settle())
        eq(ns.Engine.view.level, 13)
    end)

    test("joining or leaving a group re-plans with shared kill XP", function()
        local ns = start()
        local function killXP()
            local xp = 0
            for _, s in ipairs(ns.Engine.view.plan.steps) do if s.kind == "work" then xp = xp + s.xp end end
            return xp
        end
        eq(ns.Engine.view.groupSize, 1)
        local solo = killXP()
        ok(solo > 0)
        local size = 3
        M.set("GetNumGroupMembers", function() return size end)
        M.clock = M.clock + 5000
        M.fire("GROUP_ROSTER_UPDATE")
        ok(M.settle())
        eq(ns.Engine.view.groupSize, 3)
        contains(ForeverLevelingFrame.logText.text, "Group of 3")
        M.fire("GROUP_ROSTER_UPDATE")
        eq(#M.timers, 0, "same size: nothing to re-plan")
        size = 0
        M.clock = M.clock + 5000
        M.fire("GROUP_ROSTER_UPDATE")
        ok(M.settle())
        eq(ns.Engine.view.groupSize, 1)
        -- (a re-plan need not be the first plan step for step, so the totals are close, not equal;
        -- shared between three they would be well under half)
        H.near(killXP(), solo, solo * 0.10, "back to solo numbers")
        ok(not ForeverLevelingFrame.logText.text:find("Group", 1, true))
    end)

    test("party members' quests are read from the game; the options toggle group quests", function()
        local ns = start()
        eq(ns.Game.PartyOnQuest(7), nil, "no party")
        M.set("UnitExists", function(unit) return unit == "party1" or unit == "party2" end)
        C_QuestLog.IsUnitOnQuest = function(unit, id) return unit == "party1" and id == 7 end
        eq(ns.Game.PartyOnQuest(7), 1)
        eq(ns.Game.PartyOnQuest(33), 0)
        C_QuestLog.IsUnitOnQuest = nil
        M.set("IsUnitOnQuestByQuestID", function(id, unit) return unit == "party2" and id == 33 end)
        eq(ns.Game.PartyOnQuest(33), 1, "the older call takes the quest first")
        M.set("IsUnitOnQuestByQuestID", nil)
        eq(ns.Game.PartyOnQuest(33), nil, "the client cannot say")
        M.fire("UNIT_QUEST_LOG_CHANGED", "player")
        eq(#M.timers, 0)
        M.clock = M.clock + 5000
        M.fire("UNIT_QUEST_LOG_CHANGED", "party1")
        eq(#M.timers, 1, "a member's log changed: re-plan")
        ok(M.settle())
        ok(ns.Engine.RoutesElite(), "group quests are routed by default")
        M.clock = M.clock + 5000
        ns.Engine.SetRouteElite(false)
        ok(M.settle())
        eq(ForeverLevelingCharDB.routeElite, false)
        for _, s in ipairs(ns.Engine.view.plan.steps) do ok(not s.group, "no group steps when listed only") end
    end)

    test("skipping by accident: an Undo row on top puts the quests back", function()
        local ns = start()
        local row = ns.UI.rows[1]
        local quests = row.model.step.quests
        row.scripts.OnClick(row, "RightButton")
        ok(ns.Engine.IsIgnored(quests[1].id))
        ok(M.settle())
        ns.UI.Refresh()
        local undo = ns.UI.rows[1]
        eq(undo.model.pill, "UNDO")
        contains(undo.model.title, quests[1].name)
        ok(ns.UI.rows[2].model.current or ns.UI.rows[3].model.current, "the route follows below it")
        M.clock = M.clock + 5000
        undo.scripts.OnClick(undo, "LeftButton")
        ok(not ns.Engine.IsIgnored(quests[1].id), "back in the plan")
        ok(M.settle())
        ok(ns.UI.rows[1].model.pill ~= "UNDO", "the Undo row is gone")
        -- left alone, the row goes away after two minutes; the quest stays under Quests
        ns.UI.rows[1].scripts.OnClick(ns.UI.rows[1], "RightButton")
        ok(M.settle())
        M.clock = M.clock + 121000
        ns.UI.Refresh()
        ok(ns.UI.rows[1].model.pill ~= "UNDO")
    end)

    test("an item in the bags that starts a quest: said once, then planned with a Start step", function()
        local bag = {}
        local ns = start()
        M.set("C_Container", {
            GetContainerNumSlots = function(b) return b == 0 and 16 or 0 end,
            GetContainerItemID = function(b, slot) return b == 0 and bag[slot] or nil end,
            GetContainerItemQuestInfo = function(b, slot)
                if b == 0 and bag[slot] == 1307 then return { isQuestItem = true, questID = 123, isActive = false } end
                return { isQuestItem = false }
            end,
        })
        local function listed(id)
            for name, list in pairs(ns.Engine.view.plan.lists) do
                for _, e in ipairs(list) do if e.id == id then return name, e.reason end end
            end
        end
        local function inRoute(id)
            for i, key in ipairs(ns.Engine.view.plan.order) do if key == "P:" .. id then return i end end
        end
        ok(not inRoute(123), "without the item: The Collector is not planned")
        -- the item drops
        bag[3] = 1307
        M.fire("BAG_UPDATE_DELAYED")
        ok(M.settle())
        contains(table.concat(M.printed, "\n"), "Gold Pickup Schedule in your bags starts a quest: |cffffd100The Collector|r")
        local at = inRoute(123)
        ok(at or listed(123) == "skipped", "planned, or left out by the usual value check: " .. tostring((listed(123))))
        if at then
            local step = ns.Engine.view.plan.steps[at]
            eq(step.fromBag, 1307)
            eq(ns.Format.StepTitle(step), "Start: The Collector")
            contains(ns.Format.StepDetail(step), "Gold Pickup Schedule in your bags")
            if at == 1 then
                local followed = ns.Engine.view.plan.steps[2]
                ok(ns.UI.rows[2].model.guided and not ns.UI.rows[1].model.guided, "the next step carries the way and the distance")
                ok(followed and not followed.fromBag)
            end
        end
        -- said once: more bag changes do not repeat it
        local n = #M.printed
        M.fire("BAG_UPDATE_DELAYED")
        bag[4] = 2589
        M.fire("BAG_UPDATE_DELAYED")
        ok(M.settle())
        local again = 0
        for i = n + 1, #M.printed do if M.printed[i]:find("Gold Pickup Schedule", 1, true) then again = again + 1 end end
        eq(again, 0, "not said twice")
        -- the quest data names the quest when the game does not
        eq(ns.Data.QuestsStartedByItem(1307), { 123 })
    end)

    test("the Skip button on the current step; a turned-in quest is no longer 'skipped'", function()
        local ns = start()
        local row = ns.UI.rows[1]
        ok(row.model.current and row.skip:IsShown(), "the current step has a Skip button")
        ok(not ns.UI.rows[2].skip:IsShown(), "other rows do not")
        local id = row.model.step.quests[1].id
        row.skip.scripts.OnClick(row.skip, "LeftButton")
        ok(ns.Engine.IsIgnored(id))
        ok(M.settle())
        M.clock = M.clock + 5000
        M.fire("QUEST_TURNED_IN", id, 100, 0)
        ok(not ns.Engine.IsIgnored(id), "done: taken off the skipped list")
        ok(M.settle())
        -- every drawn row has an icon or a rank, never a text label
        for _, r in ipairs(ns.UI.rows) do
            if r:IsShown() and r.model and not r.model.section then ok(r.model.icon or r.model.rank, "row has an icon") end
        end
    end)

    test("XP buffs are read from the game, applied to the plan, and announced before they end", function()
        local output = function() return table.concat(M.printed, "\n") end
        local ns = start()
        eq(ns.Engine.view.xpBonus, 0)
        local questXP
        for _, s in ipairs(ns.Engine.view.plan.steps) do
            if s.kind == "turnin" and s.xpSource ~= "game" and s.xp > 0 then questXP = questXP or { s.quests[1].id, s.xp } end
        end
        local auras = {
            { name = "Mana Regen", spellId = 1, applications = 0, expirationTime = 0 },
            { name = "Well-Rested", spellId = 429959, applications = 5, expirationTime = M.clock / 1000 + 3600 },
            { name = "Hearty Stew", spellId = 777001, applications = 0, expirationTime = M.clock / 1000 + 1800 },
        }
        M.set("C_UnitAuras", { GetAuraDataByIndex = function(_, i) return auras[i] end })
        M.set("C_Spell", { GetSpellDescription = function(id)
            return id == 777001 and "Well fed. Experience gained is increased by 3%." or "Restores mana."
        end })
        local messages = {}
        M.set("UIErrorsFrame", { AddMessage = function(_, text) messages[#messages + 1] = text end })
        local total, list = ns.Game.GetXPBuffs()
        near(total, 0.08, 1e-9, "5 stacks of the sleeping bag, 3% from food")
        eq(#list, 2)
        eq(ns.Game.XPBonusFromText("Increases experience gained by 10% for 1 hour."), 0.10)
        eq(ns.Game.XPBonusFromText("Grants 15% bonus experience from kills."), 0.15)
        eq(ns.Game.XPBonusFromText("Increases Stamina by 10."), nil)
        M.clock = M.clock + 5000
        M.fire("UNIT_AURA", "player")
        ok(M.settle())
        near(ns.Engine.view.xpBonus, 0.08, 1e-9)
        for _, s in ipairs(ns.Engine.view.plan.steps) do
            if s.kind == "turnin" and s.quests[1].id == questXP[1] then eq(s.xp, math.floor(questXP[2] * 1.08 + 1e-6), "quest XP carries the bonus") end
        end
        contains(ForeverLevelingFrame.logText.text, "+8% XP")
        -- in combat the buffs cannot be read: the last answer is kept
        M.set("InCombatLockdown", function() return true end)
        eq(ns.Game.GetXPBuffs(), nil)
        near(ns.Engine.XPBonus(), 0.08, 1e-9)
        -- reminders: nothing early; food at 3 minutes, the sleeping bag at 10; once each
        eq(#ns.Engine.CheckBuffs(), 0)
        M.clock = M.clock + (1800 - 170) * 1000
        local shown = ns.Engine.CheckBuffs()
        eq(#shown, 1)
        contains(shown[1], "Hearty Stew (+3% XP) ends in 3 min")
        contains(output(), "Hearty Stew (+3% XP) ends in")
        eq(#messages, 1, "also shown on screen")
        contains(ForeverLevelingFrame.status.text, "Hearty Stew")
        eq(#ns.Engine.CheckBuffs(), 0, "not repeated")
        M.clock = M.clock + (1800 - 420) * 1000
        local bag = ns.Engine.CheckBuffs()
        eq(#bag, 1)
        contains(bag[1], "Well-Rested (+5% XP) ends in 10 min")
        M.set("InCombatLockdown", function() return false end)
    end)

    test("an XP buff that was used before and is now missing is pointed out", function()
        local output = function() return table.concat(M.printed, "\n") end
        local ns = start()
        local auras = { { name = "Hearty Stew", spellId = 777001, applications = 0, expirationTime = M.clock / 1000 + 600 } }
        M.set("C_UnitAuras", { GetAuraDataByIndex = function(_, i) return auras[i] end })
        M.set("C_Spell", { GetSpellDescription = function() return "Experience gained is increased by 3%." end })
        local messages = {}
        M.set("UIErrorsFrame", { AddMessage = function(_, text) messages[#messages + 1] = text end })
        M.clock = M.clock + 5000
        M.fire("UNIT_AURA", "player")
        ok(M.settle())
        eq(ns.Engine.view.missingBuffs, {})
        eq(ForeverLevelingCharDB.seenBuffs[777001].name, "Hearty Stew")
        SlashCmdList.FOREVERLEVELING("buffs")
        contains(output(), "[777001] Hearty Stew")
        contains(output(), "+3% XP")
        -- the buff runs out
        auras = {}
        M.clock = M.clock + 5000
        M.fire("UNIT_AURA", "player")
        ok(M.settle())
        contains(output(), "Hearty Stew has ended (+3% XP lost).")
        eq(#messages, 1)
        eq(ns.Engine.view.xpBonus, 0)
        contains(ForeverLevelingFrame.status.text, "No Hearty Stew (+3% XP)")
        M.fire("UNIT_AURA", "player")
        eq(#messages, 1, "said once")
        -- eaten again: the note goes
        auras = { { name = "Hearty Stew", spellId = 777001, applications = 0, expirationTime = M.clock / 1000 + 1800 } }
        M.clock = M.clock + 5000
        M.fire("UNIT_AURA", "player")
        ok(M.settle())
        ok(not ForeverLevelingFrame.status.text:find("No Hearty", 1, true))
        -- reminders can be switched off for one buff: nothing before it ends, when it ends, or while it is missing
        eq(ns.Engine.BuffReminders(), { { spellId = 777001, name = "Hearty Stew", bonus = 0.03, remind = true } })
        ns.Engine.SetBuffReminder(777001, false)
        eq(ForeverLevelingCharDB.mutedBuffs, { [777001] = true })
        M.clock = M.clock + (1800 - 100) * 1000
        eq(#ns.Engine.CheckBuffs(), 0, "no warning before it ends")
        local before = #messages
        auras = {}
        M.clock = M.clock + 5000
        M.fire("UNIT_AURA", "player")
        ok(M.settle())
        eq(#messages, before, "no 'has ended' message")
        ok(not ForeverLevelingFrame.status.text:find("Hearty", 1, true), "no missing note")
        eq(ns.Engine.view.xpBonus, 0, "the plan still follows the buff")
        -- and back on
        ns.Engine.SetBuffReminder(777001, true)
        contains(ForeverLevelingFrame.status.text, "No Hearty Stew (+3% XP)")
        eq(ns.Engine.BuffReminders()[1].remind, true)
    end)

    test("resting in a tavern re-plans; ordinary drain from kills does not", function()
        local ns = start()
        local rested = 0
        M.set("GetXPExhaustion", function() return rested end)
        M.clock = M.clock + 5000
        M.fire("UPDATE_EXHAUSTION")
        eq(#M.timers, 0, "no change")
        rested = 3000
        M.fire("UPDATE_EXHAUSTION")
        eq(#M.timers, 1, "the pool appeared")
        ok(M.settle())
        eq(ns.Engine.view.restedPool, 3000)
        contains(ForeverLevelingFrame.logText.text, "Rested")
        rested = 2900
        M.clock = M.clock + 5000
        M.fire("UPDATE_EXHAUSTION")
        eq(#M.timers, 0, "a kill's worth of drain is already in the plan")
        rested = 0
        M.fire("UPDATE_EXHAUSTION")
        eq(#M.timers, 1, "ran dry")
        ok(M.settle())
    end)

    test("settings saved under the addon's old name are adopted; /fl and /zr both work", function()
        local ns = installGame()
        M.set("ForeverLevelingDB", nil)
        M.set("ForeverLevelingCharDB", nil)
        M.set("ZoneRouterDB", { window = { size = 3 } })
        M.set("ZoneRouterCharDB", { ignored = { [7] = true }, knownNodes = { [2] = true } })
        M.login()
        ok(M.settle())
        eq(ForeverLevelingDB.window.size, 3)
        ok(ns.Engine.IsIgnored(7))
        eq(ForeverLevelingCharDB.knownNodes, { [2] = true })
        eq({ SLASH_FOREVERLEVELING1, SLASH_FOREVERLEVELING3 }, { "/fl", "/zr" })
    end)

    test("the minimap button shows and hides the window, can be dragged and switched off", function()
        local ns = installGame()
        M.set("ForeverLevelingDB", nil)
        M.set("ForeverLevelingCharDB", nil)
        local minimap = M.widget("Frame")
        function minimap:GetWidth() return 140 end
        function minimap:GetCenter() return 500, 400 end
        function minimap:GetEffectiveScale() return 1 end
        M.set("Minimap", minimap)
        M.login()
        ok(M.settle())
        local b = ForeverLevelingMinimapButton
        ok(b and b:IsShown(), "the button is there")
        local _, anchor, _, x, y = b:GetPoint(1)
        eq(anchor, minimap)
        near(math.sqrt(x * x + y * y), 75, 0.01, "on the minimap's edge")
        ok(ForeverLevelingFrame:IsShown())
        b.scripts.OnClick(b, "LeftButton")
        ok(not ForeverLevelingFrame:IsShown(), "click hides the window")
        b.scripts.OnClick(b, "LeftButton")
        ok(ForeverLevelingFrame:IsShown(), "and shows it again")
        b.scripts.OnEnter(b)
        ok(#M.tooltip.lines >= 3)
        -- drag to straight right of the minimap
        M.set("GetCursorPosition", function() return 700, 400 end)
        b.scripts.OnDragStart(b)
        b.scripts.OnUpdate(b)
        b.scripts.OnDragStop(b)
        eq(b.scripts.OnUpdate, nil)
        near(ForeverLevelingDB.window.minimapAngle, 0, 0.01)
        local _, _, _, x2, y2 = b:GetPoint(1)
        near(x2, 75, 0.01); near(y2, 0, 0.01)
        ns.MinimapButton.SetShown(false)
        ok(not b:IsShown())
        eq(ForeverLevelingDB.window.minimapHidden, true)
    end)

    test("a stop shared by two quests' items names the mob and lists every item on its own line", function()
        local ns = start()
        local F = ns.Format
        local shared = { kind = "work", action = "collect", target = "Dirty Knucklebones", from = "Crushridge Ogre", kills = 41,
            travel = 60, seconds = 2040, xp = 6300, loc = { map = 1429, mx = 40, my = 60 },
            quests = { { id = 500, name = "Crushridge Bounty" }, { id = 540, name = "Preserving Knowledge" } },
            parts = { { quest = 500, label = "Dirty Knucklebones", have = 2, total = 9, need = 7 },
                { quest = 540, label = "Recovered Tome", have = 0, total = 5, need = 5 } } }
        eq(F.StepTitle(shared), "Kill Crushridge Ogre")
        local detail, lines = F.StepDetail(shared)
        eq(lines, 3)
        local l1, l2, l3 = detail:match("^(.-)\n(.-)\n(.-)$")
        eq({ l1, l2 }, { "Dirty Knucklebones 2/9", "Recovered Tome 0/5" })
        contains(l3, "about 41 kills")
        contains(l3, "35 min")
        -- one item only: as before, one line
        local single = { kind = "work", action = "collect", target = "Recovered Tome", from = "Crushridge Ogre", kills = 41,
            travel = 0, seconds = 600, quests = { { id = 540, name = "Preserving Knowledge" } },
            parts = { { quest = 540, label = "Recovered Tome", have = 0, total = 5, need = 5 } } }
        eq(F.StepTitle(single), "Collect Recovered Tome x5")
        eq(select(2, F.StepDetail(single)), 1)
        -- in the window the shared row is taller, and nothing else moves
        shared.loc = ns.Geo.Loc(1429, 40, 60) -- a real place, so the row can show how far it is
        ns.Engine.view.plan.steps = { shared, single }
        ns.UI.state.tab, ns.UI.state.scroll = "route", 0
        ns.UI.Refresh()
        local models = {}
        for _, m in ipairs(ns.UI.state.models) do if m.step then models[#models + 1] = m end end
        eq(models[1].title, "Kill Crushridge Ogre")
        eq(models[1].lines, 3)
        eq(models[1].h - models[2].h, 10 + 2 * 13, "current-row height plus two extra lines")
        contains(ns.UI.rows[1].detail.text, "Recovered Tome 0/5")
        -- the live distance sits on the last line, so the item lines stay aligned
        local first, second, third = ns.UI.rows[1].detail.text:match("^(.-)\n(.-)\n(.-)$")
        eq({ first, second }, { "Dirty Knucklebones 2/9", "Recovered Tome 0/5" })
        ok(third:find(" yd", 1, true) or third:find("here", 1, true), "distance on the last line: " .. third)
        contains(third, "about 41 kills")
        -- a one-line row keeps the distance in front
        ok(not ns.UI.rows[2].detail.text:find("\n", 1, true))
    end)

    test("turning a quest in re-plans; bursts of events plan once", function()
        local ns = start()
        local before = ns.Engine.view.updated
        M.clock = M.clock + 5000
        for _ = 1, 5 do M.fire("QUEST_TURNED_IN", 33, 100, 0) end
        eq(#M.timers, 1, "one replan scheduled for the burst")
        ok(M.settle())
        ok(ns.Engine.view.updated > before)
        eq(ns.Engine.view.status, "ready")
    end)

    test("resizing: the corner grip changes width and list height, and both are saved", function()
        local ns = start()
        local function shown()
            local n = 0
            for _, r in ipairs(ns.UI.rows) do if r:IsShown() then n = n + 1 end end
            return n
        end
        local before = shown()
        ns.UI.Resize(420, 600)
        eq(ForeverLevelingDB.window.width, 420)
        eq(ForeverLevelingDB.window.listH, 600)
        ok(shown() >= before, "a taller list shows at least as many rows")
        eq(ns.UI.rows[1].width, 420, "rows follow the width")
        ns.UI.Resize(10, 10)
        ok(ForeverLevelingDB.window.width >= 260 and ForeverLevelingDB.window.listH >= 80, "clamped to a usable minimum")
        ok(shown() >= 1 and shown() <= before)
        ns.UI.Resize(5000, 5000)
        ok(ForeverLevelingDB.window.width <= 640 and ForeverLevelingDB.window.listH <= 900, "and to a maximum")
        -- dragging the grip: 50 right and 40 down from where the button went down
        local grip = ForeverLevelingFrame.grip
        ns.UI.Resize(330, 300)
        local cx, cy = 500, 500
        GetCursorPosition = function() return cx, cy end
        ForeverLevelingFrame.GetEffectiveScale = function() return 1 end
        grip.scripts.OnMouseDown(grip)
        cx, cy = 550, 460
        grip.scripts.OnUpdate(grip, 0.02)
        eq(ForeverLevelingDB.window.width, 380)
        eq(ForeverLevelingDB.window.listH, 340)
        grip.scripts.OnMouseUp(grip)
        cx, cy = 900, 100
        grip.scripts.OnUpdate(grip, 0.02)
        eq(ForeverLevelingDB.window.width, 380, "nothing moves after the button is released")
        ForeverLevelingDB.window.collapsed = true
        ns.UI.Refresh()
        ok(not grip:IsShown(), "no grip on the collapsed window")
    end)

    test("search view: the search is recorded while it is open, and the slider steps through it", function()
        local ns = start(nil, { search = true })
        ok(not ns.Engine.view.trace, "nothing is recorded while the view is closed")
        -- the button in the window's header opens and closes it, like /fl debug
        local button = ForeverLevelingFrame.searchButton
        ok(button, "a search-view button in the header")
        button.scripts.OnClick(button, "LeftButton")
        ok(ns.Debug.IsShown())
        button.scripts.OnClick(button, "LeftButton")
        ok(not ns.Debug.IsShown())
        slash("debug")
        ok(ns.Debug.IsShown())
        ok(M.settle(), "re-planned with the search recorded")
        local trace = ns.Engine.view.trace
        ok(trace and #trace.frames > 10, "one frame per round, plus the first and the final route")
        eq(trace.zone, ns.Engine.view.zone)
        eq(trace.frames[1].kind, "start")
        eq(trace.frames[#trace.frames].kind, "final")
        local kinds = {}
        for _, f in ipairs(trace.frames) do
            kinds[f.kind] = true
            ok(#f.points >= 1 and f.points[1][4] == "S", "every frame starts where we stand")
            ok(f.worth and f.score)
            if f.round then ok(f.took and f.names and f.out, "a round says what it took out") end
        end
        ok(kinds.best or kinds.better, "some round improved the route")
        local st = ns.Debug.state
        eq(st.index, #trace.frames, "opens on the final route")
        contains(ForeverLevelingDebugFrame.top.text, "Final route")
        contains(ForeverLevelingDebugFrame.bottom.text, "XP/h")
        ok(st.drawn.dots > 3, "stops are drawn")
        -- the slider
        local slider = ForeverLevelingDebugFrame.slider
        slider.scripts.OnValueChanged(slider, 2)
        eq(st.index, 2)
        contains(ForeverLevelingDebugFrame.top.text, "Round 1 of")
        contains(ForeverLevelingDebugFrame.count.text, "2 / " .. #trace.frames)
        -- the wheel steps, and stops at the ends
        ForeverLevelingDebugFrame.scripts.OnMouseWheel(ForeverLevelingDebugFrame, 1)
        ForeverLevelingDebugFrame.scripts.OnMouseWheel(ForeverLevelingDebugFrame, 1)
        eq(st.index, 1)
        contains(ForeverLevelingDebugFrame.top.text, "first built")
        -- play runs to the end and stops
        ForeverLevelingDebugFrame.play.scripts.OnClick(ForeverLevelingDebugFrame.play)
        ok(st.playing)
        for _ = 1, #trace.frames + 5 do ForeverLevelingDebugFrame.scripts.OnUpdate(ForeverLevelingDebugFrame, 0.2) end
        eq(st.index, #trace.frames)
        ok(not st.playing)
        -- the shown route is the same as without recording: re-plan from the same shown plan
        -- once with the recording on and once with it off
        local view = ns.Engine.view
        local shown, itinerary = view.plan, view.itinerary
        -- Each re-plan also feeds the plan memory and the step log, so each one starts from the
        -- same shown plan, an empty memory and no step log.
        local onPlan = ns.Tracker.OnPlan
        ns.Tracker.OnPlan = function() end
        local function again()
            view.plan, view.itinerary = shown, itinerary
            ns.Engine.ResetMemory()
            ns.Engine.Replan(true)
            ok(M.settle())
            return table.concat(view.plan.order, " ")
        end
        local with = again()
        ok(view.trace, "recorded")
        slash("debug")
        ok(not ns.Debug.IsShown())
        ok(not view.trace, "closing stops the recording")
        eq(again(), with, "recording does not change the plan")
        ns.Tracker.OnPlan = onPlan
    end)

    test("plan memory: forgotten on /fl learn reset and on entering the world; the search view writes none", function()
        local ns = start()
        local resets, remembered = 0, 0
        local reset, remember = ns.Memory.Reset, ns.Memory.Remember
        ns.Memory.Reset = function(...) resets = resets + 1; return reset(...) end
        ns.Memory.Remember = function(...) remembered = remembered + 1; return remember(...) end
        slash("learn reset")
        eq(resets, 1, "/fl learn reset")
        ok(M.settle())
        M.fire("PLAYER_ENTERING_WORLD")
        eq(resets, 2, "entering the world")
        ok(M.settle())
        ns.Engine.ResetMemory()
        eq(resets, 3)
        -- a full re-plan writes what it planned; the recorded plan of the search view adds nothing
        ns.Engine.ResetMemory(); ok(M.settle())
        remembered = 0
        ns.Engine.Replan(true)
        ok(M.settle())
        local without = remembered
        ok(without >= 1, "plans are remembered")
        slash("debug")
        ok(M.settle(), "re-planned with the search recorded")
        remembered = 0
        ns.Engine.ResetMemory()
        ns.Engine.Replan(true)
        ok(M.settle())
        ok(ns.Engine.view.trace, "recorded")
        eq(remembered, without, "the recorded plan is not written to the memory")
        slash("debug")
    end)

    test("the route shows where the itinerary moves on to the next zone", function()
        local ns = start()
        local view = ns.Engine.view
        local k = math.min(4, #view.plan.order - 2)
        view.itinerary = { horizon = 7200, xp = 1000, rate = 500, stay = 900, segments = {
            { map = view.zone, name = "Here", travel = 0, seconds = 1800, xp = 400, leave = k, leaveKey = view.plan.order[k] },
            { map = -1, name = "Elsewhere", travel = 300, seconds = 2400, xp = 600 } } }
        ns.UI.Refresh()
        local at
        for i, m in ipairs(ns.UI.state.models) do
            if m.section and m.section:find("Then: Elsewhere", 1, true) then at = i end
        end
        ok(at, "a heading names the next zone")
        contains(ns.UI.state.models[at].section, "40 min")
        local before, after = 0, 0
        for i, m in ipairs(ns.UI.state.models) do
            if m.step then
                if i < at then before = before + 1; ok(not m.dim or m.step.tail, "steps before it are not dimmed") end
                if i > at then after = after + 1; ok(m.dim, "what follows here is dimmed") end
            end
            ok(not (i > at and m.section == "Low value from here"), "no second heading after it")
        end
        ok(before >= 1 and after >= 1)
        eq(ns.UI.state.models[at + 1].section, "Left for later here")
        -- a leave step that is gone from the route: the next zone follows the route's end
        view.itinerary.segments[1].leaveKey = "T:0"
        ns.UI.Refresh()
        local models = ns.UI.state.models
        local headings, lastStep = {}, 0
        for i, m in ipairs(models) do
            if m.section and m.section:find("^Then: Elsewhere") then headings[#headings + 1] = i end
            if m.step then lastStep = i end
        end
        eq(headings, { lastStep + 1 }, "one heading, after the last step")
        -- an itinerary that starts elsewhere shows no heading
        view.itinerary.segments[1].map = -2
        ns.UI.Refresh()
        for _, m in ipairs(ns.UI.state.models) do ok(not (m.section and m.section:find("^Then:"))) end
    end)

    test("the route goes on with the next zone's first steps, where the itinerary leaves or at its end", function()
        local ns = start()
        local view = ns.Engine.view
        local other
        for _, z in ipairs(view.ranked) do if z.map ~= view.zone and #z.plan.steps > ns.UI.AHEAD_STEPS + 2 then other = z end end
        ok(other, "another zone with a route")
        local function show(k, leave)
            view.itinerary = { horizon = 7200, xp = 1000, rate = 500, stay = 900, shown = view.zone, segments = {
                { map = view.zone, name = "Here", travel = 0, seconds = 1800, xp = 400, leave = k, leaveKey = view.plan.order[k] },
                { map = other.map, name = "Elsewhere", travel = 300, seconds = 2400, xp = 600, plan = other.plan, leave = leave } } }
            ns.UI.state.tab, ns.UI.state.scroll = "route", 0
            ns.UI.Refresh()
            local at, ahead, steps, later = nil, {}, 0, nil
            for i, m in ipairs(ns.UI.state.models) do
                if m.section and m.section:find("Then: Elsewhere", 1, true) then at = i end
                if m.section == "Left for later here" then later = i end
                if m.ahead then ahead[#ahead + 1] = i; ok(m.dim and not m.current and not m.step and not m.guided, "a dimmed row of its own kind") end
                if m.step then steps = steps + 1 end
            end
            return at, ahead, steps, later, ns.UI.state.models
        end
        -- the zone is followed to its end: the heading and the next zone's steps close the list
        local at, ahead, steps, later, models = show(#view.plan.order)
        ok(at and not later, "a heading after the last step")
        eq(#ahead, ns.UI.AHEAD_STEPS, "its first steps")
        eq(ahead[1], at + 1); eq(ahead[#ahead], at + #ahead, "in a row")
        for i = at, #models do ok(not models[i].step, "no step of the shown zone after them") end
        ok(models[at - 1].step and not models[at - 1].dim or at - 1 == 1 or models[at - 1].step.tail, "the route above is as it was")
        local first = other.plan.steps[1]
        eq(models[at + 1].ahead.loc, first.loc, "starting with its first stop")
        contains(models[at + 1].detail, "In Map " .. first.loc.map, "the first of them names its zone")
        ok(#models[at + 1].tip() >= 2, "with a tooltip")
        local shownSteps = steps
        -- left in the middle: heading, the next zone's steps, then what is left for later here
        local k = math.min(4, #view.plan.order - 2)
        at, ahead, steps, later, models = show(k, 2)
        ok(at and later and later > at, "what is left here comes after the next zone")
        ok(#ahead >= 1 and #ahead <= 2, "only up to where the next zone is left: " .. #ahead)
        eq(ahead[1], at + 1); eq(later, ahead[#ahead] + 1)
        eq(steps, shownSteps, "the shown zone's own rows are all still there")
        for i = later + 1, #models do ok(not models[i].step or models[i].dim, "dimmed") end
        -- the waypoint still follows the shown zone's first step
        ok(models[1].current or models[2].current)
    end)

    test("a zone that runs out hands over at once to the next zone of its itinerary", function()
        local ns = start()
        local view = ns.Engine.view
        local first = view.zone
        local ranks = 0
        local realRank, realPlan = ns.Zones.Rank, ns.Zones.PlanZone
        ns.Zones.Rank = function(...) ranks = ranks + 1; return realRank(...) end
        ns.Engine.Replan()
        ok(M.settle())
        eq(ranks, 0, "a quick re-plan does not rank the zones")
        eq(view.zone, first)
        -- a zone that is neither the best nor where we stand, named next by the itinerary
        local target
        for i, z in ipairs(view.ranked) do
            if i > 1 and z.map ~= first and z.map ~= view.here and #z.plan.steps > 0 then target = z.map end
        end
        ok(target, "a third zone to go to")
        view.itinerary = { horizon = 7200, xp = 1000, rate = 500, stay = 900, shown = first, segments = {
            { map = first, name = "Here", travel = 0, seconds = 300, xp = 400, leave = 1, leaveKey = view.plan.order[1] },
            { map = target, name = "Next", travel = 300, seconds = 2400, xp = 600 } } }
        -- the shown zone has nothing left
        local function spent(map, ...)
            local p = realPlan(map, ...)
            if map == first then p.steps, p.order, p.score, p.xp, p.seconds = {}, {}, 0, 0, 0 end
            return p
        end
        ns.Zones.PlanZone = spent
        ns.Engine.Replan()
        ok(M.settle())
        eq(ranks, 1, "the zones are ranked in the same job")
        eq(view.zone, target, "the itinerary's next zone is shown")
        eq(ns.Engine.chardb.zone, target, "and stays the shown zone")
        ok(#view.plan.steps > 0 and view.plan.zone == target, "with its route")
        ok(view.itinerary and view.itinerary.shown == target, "and an itinerary of its own")
        eq(view.status, "ready")
        -- without an itinerary for the finished zone: where we stand, else the best, as before
        ns.Zones.PlanZone = realPlan
        ns.Engine.SetZone(first)
        ok(M.settle())
        eq(view.zone, first)
        view.itinerary = nil
        ns.Zones.PlanZone = spent
        ns.Engine.Replan()
        ok(M.settle())
        local best
        for _, z in ipairs(view.ranked) do if #z.plan.steps > 0 then best = best or z.map end end
        eq(view.zone, best, "the best zone with something to do")
        ok(view.zone ~= first)
        -- nothing anywhere: no loop of rankings, the empty route stays
        ns.Zones.PlanZone = function(map, ...)
            local p = realPlan(map, ...)
            p.steps, p.order, p.score, p.xp, p.seconds = {}, {}, 0, 0, 0
            return p
        end
        ranks = 0
        ns.Engine.Replan()
        ok(M.settle())
        local after = ranks
        ok(after <= 1, "ranked once when the route ran out")
        ns.Engine.Replan()
        ok(M.settle())
        eq(ranks, after, "an empty route does not rank the zones on every re-plan")
        ns.Zones.Rank, ns.Zones.PlanZone = realRank, realPlan
    end)

    test("the move-on banner follows the itinerary and says over which time", function()
        local ns = start()
        local view = ns.Engine.view
        -- the engine hands the itinerary to the move-on rule: they never name different zones
        local it = view.itinerary
        ok(it and it.shown == view.zone, "the itinerary is made for the shown zone")
        if it.segments[1].map == view.zone then
            eq(view.moveOn.suggest, false, "the itinerary starts here: no banner")
        else
            eq(view.moveOn.map, it.segments[1].map)
        end
        local banner = ForeverLevelingFrame.banner
        view.moveOn = { suggest = true, map = -1, name = "Elsewhere", gain = 0.25, horizon = 7200 }
        ns.UI.Refresh()
        ok(banner:IsShown())
        eq(banner.label.text, "Elsewhere: 25% more XP over the next 2 hours")
        view.moveOn = { suggest = true, map = -1, name = "Elsewhere", gain = 0.25 }
        ns.UI.Refresh()
        eq(banner.label.text, "Elsewhere: 25% more XP over the next hour", "without an itinerary: the one-hour rule")
        view.moveOn = { suggest = true, map = -1, name = "Elsewhere", horizon = 7200 }
        ns.UI.Refresh()
        eq(banner.label.text, "Done here. Next: Elsewhere")
        view.moveOn = { suggest = false }
        ns.UI.Refresh()
        ok(not banner:IsShown())
    end)

    test("the zones and the route are shown before the next two hours are worked out", function()
        local ns = start()
        local view = ns.Engine.view
        local before = view.ranked
        local realClock = debugprofilestop
        M.set("debugprofilestop", function() M.clock = M.clock + 1; return M.clock end)
        ns.Engine.Replan(true)
        local early
        for _ = 1, 200000 do
            if #M.timers > 0 then
                local fns = M.timers
                M.timers = {}
                for _, fn in ipairs(fns) do fn() end
            end
            local f = M.asyncFrame()
            if not f and #M.timers == 0 then break end
            if f then f.scripts.OnUpdate(f, 0.02) end
            if not early and view.ranked ~= before and ns.Async.IsRunning("itinerary") then
                early = { busy = view.busy, status = view.status, fraction = view.progress and view.progress.fraction,
                    text = view.progress and view.progress.text }
            end
        end
        ok(early, "a new ranking was shown while the itinerary was still being worked out")
        eq(early.status, "ready")
        ok(early.busy, "still busy: the bar stays")
        ok(early.fraction and early.fraction >= ns.Engine.SHARE_RANK, "the bar is past the ranking")
        ok(not view.busy and view.itinerary, "then the itinerary arrives and planning ends")
        -- a new plan job stops the itinerary, which is worked out again after it from the new result
        ns.Engine.Replan(true)
        for _ = 1, 200000 do
            if #M.timers > 0 then
                local fns = M.timers
                M.timers = {}
                for _, fn in ipairs(fns) do fn() end
            end
            local f = M.asyncFrame()
            if f then f.scripts.OnUpdate(f, 0.02) end
            if ns.Async.IsRunning("itinerary") then break end
        end
        ok(ns.Async.IsRunning("itinerary"), "the itinerary job runs")
        -- the rest at the usual speed: the slow clock above makes the jobs take very many frames
        M.set("debugprofilestop", realClock)
        ns.Engine.Replan()
        ok(M.settle(), "planning settles")
        ok(not ns.Async.IsRunning("itinerary") and not view.busy and view.itinerary, "worked out again, for the newest plan: running "
            .. tostring(ns.Async.IsRunning("itinerary")) .. " busy " .. tostring(view.busy) .. " itinerary " .. tostring(view.itinerary)
            .. " printed " .. tostring(M.printed[#M.printed]))
    end)

    test("planning shows its progress: a bar and what the planner is doing", function()
        local ns = start()
        local view, frame = ns.Engine.view, ForeverLevelingFrame
        ok(not view.progress and not frame.progress:IsShown(), "nothing while idle")
        local function result()
            local parts = { table.concat(view.plan.order, " ") }
            for _, z in ipairs(view.ranked) do parts[#parts + 1] = z.map .. "=" .. z.plan.score .. ":" .. table.concat(z.plan.order, " ") end
            local it = view.itinerary
            parts[#parts + 1] = it and (it.xp .. "/" .. #it.segments .. "/" .. tostring(it.here)) or "no itinerary"
            return table.concat(parts, "\n")
        end
        -- time passes while the planner works, so the job spreads over many frames
        M.set("debugprofilestop", function() M.clock = M.clock + 1; return M.clock end)
        local notices = {}
        ns.Engine.OnProgress(function(v)
            notices[#notices + 1] = { at = GetTime(), fraction = v.progress.fraction }
            eq(frame.status.text, v.progress.text .. "...", "the footer says what the planner is doing")
            eq(frame.progress.fraction, v.progress.fraction, "the bar follows")
        end)
        local function replan(watch)
            ns.Engine.Replan(true)
            local frames, last, texts = 0, 0, {}
            for _ = 1, 200000 do
                if #M.timers > 0 then
                    local fns = M.timers
                    M.timers = {}
                    for _, fn in ipairs(fns) do fn() end
                end
                local f = M.asyncFrame()
                if not f and #M.timers == 0 then break end
                if f then
                    f.scripts.OnUpdate(f, 0.02)
                    if view.busy then frames = frames + 1; watch(view.progress, last, texts) end
                    last = view.progress and view.progress.fraction or last
                end
            end
            return frames, last, texts
        end
        local bad
        local frames, last, texts = replan(function(p, before, seen)
            if not (p and p.fraction >= before and p.fraction >= 0 and p.fraction <= 1 and type(p.text) == "string" and p.text ~= "") then
                bad = bad or ("progress " .. tostring(p and p.fraction) .. " after " .. before)
            end
            if p then seen[p.text] = true end
            if not frame.progress:IsShown() then bad = bad or "the bar is hidden while planning" end
        end)
        ok(not bad, tostring(bad))
        ok(frames > 20, "the job ran over many frames: " .. frames)
        ok(last > 0.7, "the bar got most of the way: " .. last)
        local phases = 0
        for text in pairs(texts) do
            if text:find("^Ranking zones: Map %-?%d+ %(%d+ of %d+%)$") or text:find("^Searching for a better route: round %d+ of %d+$")
                or text == "Putting stops in their best order" or text == "Checking the shown route" or text == "Planning the next two hours" then
                phases = phases + 1
            else
                ok(text == "Planning" or text == "Ranking zones", "an unexpected text: " .. text)
            end
        end
        ok(phases >= 3, "several phases are named: " .. phases)
        -- the window is told a few times per second at most, not on every step
        ok(#notices >= 2 and #notices < frames, #notices .. " notices in " .. frames .. " frames")
        for i = 2, #notices do
            ok(notices[i].at - notices[i - 1].at >= ns.Engine.PROGRESS_EVERY - 1e-9, "notices are spaced out")
            ok(notices[i].fraction >= notices[i - 1].fraction, "never backwards")
        end
        -- settled: cleared and hidden
        ok(not view.busy and view.progress == nil, "cleared when planning has settled")
        ok(not frame.progress:IsShown(), "the bar is hidden")
        ok(not frame.status.text:find("...", 1, true), "the footer is back to normal: " .. frame.status.text)
        -- the callback only listens: the same plans without it
        local with = result()
        ns.Engine.PROGRESS = false
        local count = #notices
        replan(function(p) if p then bad = "progress although switched off" end end)
        ok(not bad, tostring(bad))
        eq(#notices, count, "no notices")
        eq(result(), with, "the same ranking, route and itinerary")
        ns.Engine.PROGRESS = true
        -- collapsed: the bar sits at the window's bottom edge, without text
        view.busy, view.progress = true, { fraction = 0.5, text = "Ranking zones" }
        ns.UI.Refresh()
        local _, _, open = frame.progress:GetPoint(1)
        ForeverLevelingDB.window.collapsed = true
        ns.UI.Refresh()
        local _, _, shut = frame.progress:GetPoint(1)
        ok(frame.progress:IsShown() and shut < open, "collapsed: at the bottom edge")
        eq(frame.progress.fraction, 0.5)
        view.busy, view.progress = false, nil
        ns.UI.Refresh()
        ok(not frame.progress:IsShown())
        -- a failed job clears it too
        ForeverLevelingDB.window.collapsed = false
        local rank = ns.Zones.Rank
        ns.Zones.Rank = function() error("boom") end
        ns.Engine.Replan(true)
        ok(M.settle())
        ns.Zones.Rank = rank
        eq(view.status, "error")
        ok(view.progress == nil and not frame.progress:IsShown(), "cleared after an error")
    end)

    test("collapse, hide and /zr, options menu", function()
        local ns = start()
        ForeverLevelingDB.window.collapsed = true
        ns.UI.Refresh()
        local shown = 0
        for _, r in ipairs(ns.UI.rows) do if r:IsShown() then shown = shown + 1 end end
        eq(shown, 1, "collapsed: only the current step")
        ok(not ForeverLevelingFrame.tabs:IsShown())
        slash("")
        ok(not ForeverLevelingFrame:IsShown())
        eq(ForeverLevelingDB.window.hidden, true)
        slash("")
        ok(ForeverLevelingFrame:IsShown())
        slash("plan")
        contains(output(), "XP/h")
        slash("status")
        contains(output(), "planner: ready")
    end)

    test("inside an instance the planner pauses and the waypoint is removed", function()
        local ns = start({ inInstance = true })
        eq(ns.Engine.view.status, "paused")
        contains(ns.Engine.view.message, "instance")
        eq(ns.Guide.mode, "none")
        contains(ForeverLevelingFrame.empty.text, "instance", "no route planned yet: nothing but the message")
    end)

    test("entering an instance keeps the route on screen, with the quest log's progress", function()
        local over = {}
        local ns = start(over)
        local view = ns.Engine.view
        local plan = view.plan
        ok(plan and #plan.steps > 0)
        -- a step working the kobolds (quest 7, 3/10 in the log)
        local part
        for _, s in ipairs(plan.steps) do
            for _, p in ipairs(s.parts or {}) do if p.quest == 7 then part = p end end
        end
        -- in we go
        over.inInstance = true
        M.set("IsInInstance", function() return true end)
        ns.Engine.Replan()
        ok(M.settle())
        eq(view.status, "paused")
        ok(view.plan == plan, "the route is kept")
        eq(ns.Guide.mode, "none", "no waypoint inside")
        ok(ns.UI.state.models[1] and (ns.UI.state.models[1].step or ns.UI.state.models[1].section), "the rows are drawn")
        contains(ForeverLevelingFrame.summaryText.text, "the route goes on outside")
        ok(not ForeverLevelingFrame.empty:IsShown(), "not the empty message")
        if part then eq({ part.have, part.total }, { 3, 10 }, "progress from the log") end
        -- the dungeon step lists its quests' progress, a line each
        local Format = ns.Format
        local run = { kind = "work", action = "run", target = "Gnomeregan", quests = { { id = 7, name = "Kobold Camp Cleanup" }, { id = 33, name = "Wolves Across the Border" }, { id = 5, name = "Elsewhere" } },
            parts = {}, travel = 0, seconds = 1800 }
        plan.steps[#plan.steps + 1] = run
        ns.Engine.Replan()
        ok(M.settle())
        local detail, lines = Format.StepDetail(run)
        eq(lines, 4)
        contains(detail, "Kobold Camp Cleanup: 3/10")
        contains(detail, "Wolves Across the Border: |cff59ff59done|r")
        contains(detail, "Elsewhere: not in the log")
        -- out again: planned as usual
        M.set("IsInInstance", function() return false end)
        over.inInstance = false
        ns.Engine.Replan(true)
        ok(M.settle())
        eq(view.status, "ready")
        ok(view.plan ~= plan, "a new plan outside")
    end)

    test("without TomTom the game's map pin is used, and only our pin is cleared", function()
        local pin, cleared
        local function withMapPin()
            C_Map.CanSetUserWaypointOnMap = function() return true end
            C_Map.SetUserWaypoint = function(p) pin = p end
            C_Map.GetUserWaypoint = function() return pin end
            C_Map.ClearUserWaypoint = function() cleared = true; pin = nil end
            M.set("UiMapPoint", { CreateFromCoordinates = function(map, x, y) return { uiMapID = map, position = { x = x, y = y } } end })
        end
        local ns = installGame()
        M.set("TomTom", nil)
        M.set("ForeverLevelingDB", nil)
        M.set("ForeverLevelingCharDB", nil)
        withMapPin()
        M.login()
        ok(M.settle())
        eq(ns.Guide.mode, "map")
        ok(pin and pin.uiMapID == 1429)
        pin = { uiMapID = 1429, position = { x = 0.99, y = 0.99 } } -- the player moved the pin
        ns.Guide.Clear()
        ok(not cleared, "a pin the player placed is left alone")
    end)

    test("discovering a flight point records the one we stand at; elsewhere the window asks for the flight map", function()
        local output = function() return table.concat(M.printed, "\n") end
        -- Goldshire has no flight master: nothing is close, so a reminder is shown
        local ns = start()
        M.set("ERR_NEWTAXIPATH", "New flight path discovered!")
        ok(not ns.Engine.view.flightsKnown)
        M.fire("UI_INFO_MESSAGE", 1, "New flight path discovered!")
        eq(ForeverLevelingCharDB.knownNodes, {})
        contains(ns.Engine.view.flightNote, "Open the flight map")
        ForeverLevelingFrame.tabButtons[2].scripts.OnClick(ForeverLevelingFrame.tabButtons[2], "LeftButton")
        eq(ns.UI.rows[1].model.title, "New flight point")
        M.fire("UI_INFO_MESSAGE", 1, "Some other message")
        -- standing at the Sentinel Hill flight master (Westfall 56.6, 52.7): recorded at once
        local ns2 = start({ mapId = 1436, x = 0.566 })
        M.set("ERR_NEWTAXIPATH", "New flight path discovered!")
        C_Map.GetPlayerMapPosition = function() return { x = 0.566, y = 0.527 } end
        M.fire("UI_INFO_MESSAGE", 1, "New flight path discovered!")
        eq(ForeverLevelingCharDB.knownNodes, { [4] = true })
        contains(output(), "Learned flight point: Sentinel Hill")
        ok(M.settle())
        ok(ns2.Engine.view.flightsKnown)
        eq(ns2.Engine.view.flightNote, nil)
    end)

    test("the flight map teaches known flight paths", function()
        local ns = start()
        C_TaxiMap = { GetAllTaxiNodes = function() return { { nodeID = 2, state = 0 }, { nodeID = 4, state = 1 }, { nodeID = 5, state = 2 } } end }
        M.fire("TAXIMAP_OPENED")
        eq(ForeverLevelingCharDB.knownNodes, { [2] = true, [4] = true })
        ok(M.settle())
        C_TaxiMap = nil
        eq(ns.Engine.view.status, "ready")
    end)

    test("learning: kill events and quest progress are recorded, saved and shown by /fl learn", function()
        local ns = start()
        eq(ns.Game.NpcFromGUID("Creature-0-4444-0-12-6-0000ABCDEF"), 6)
        eq({ ns.Game.NpcFromGUID("Player-4444-00ABCDEF"), ns.Game.NpcFromGUID(SECRET), ns.Game.NpcFromGUID(nil) }, {})
        eq(ForeverLevelingCharDB.pace, {})
        eq(ForeverLevelingDB.drops, {})
        local done = 3
        C_QuestLog.GetQuestObjectives = function(id)
            if id == 7 then
                return { { text = "Kobold Vermin slain", type = "monster", finished = false, numFulfilled = done, numRequired = 10 } }
            end
            return { { text = "Tough Wolf Meat: 8/8", type = "item", finished = true, numFulfilled = 8, numRequired = 8 } }
        end
        M.fire("QUEST_LOG_UPDATE")
        for _ = 1, 3 do
            M.clock = M.clock + 12000
            M.fire("PARTY_KILL", SECRET, "Creature-0-4444-0-12-6-0000ABCDEF")
            M.fire("PARTY_KILL", SECRET, SECRET)
            done = done + 1
            M.fire("QUEST_LOG_UPDATE")
        end
        eq(ForeverLevelingCharDB.pace.c.n, 2, "three kills: two times between them")
        ok(M.settle())
        eq(ns.Engine.view.status, "ready", "the plan is made with the learned pace")
        M.printed = {}
        SlashCmdList.FOREVERLEVELING("learn")
        contains(output(), "time per kill:")
        contains(output(), "(2 samples)")
        contains(output(), "plan accuracy: no finished steps timed yet")
        -- the step log: accepting the quest of the first step writes a line
        eq(ForeverLevelingCharDB.steps, {})
        local id = tonumber(ns.Engine.view.plan.order[1]:match("^P:(%d+)$"))
        ok(id, "the route starts by accepting a quest")
        local count, info = C_QuestLog.GetNumQuestLogEntries, C_QuestLog.GetInfo
        C_QuestLog.GetNumQuestLogEntries = function() return count() + 1 end
        C_QuestLog.GetInfo = function(i) return info(i) or { title = "Accepted", questID = id, level = 5 } end
        M.clock = M.clock + 30000
        M.fire("QUEST_ACCEPTED", id)
        ok(M.settle())
        eq(#ForeverLevelingCharDB.steps, 1)
        local line = ForeverLevelingCharDB.steps[1]
        eq({ line.k, line.lv, line.g }, { "accept", 12, 1 })
        ok(line.a >= 66 and line.a < 70 and line.p > 0, "66 seconds since it became the first step (36 of kobolds, 30 more), next to the planned time")
        M.printed = {}
        SlashCmdList.FOREVERLEVELING("learn")
        contains(output(), "plan accuracy: 1 steps took")
        SlashCmdList.FOREVERLEVELING("learn reset")
        eq(ForeverLevelingCharDB.pace, {})
        eq(ForeverLevelingCharDB.steps, {})
    end)

    test("learning: the travel speed is measured from the player's position, on the ground and out of combat only", function()
        local ns = start()
        local x = 0.42
        C_Map.GetPlayerMapPosition = function() return { x = x, y = 0.65 } end
        local here = ns.Geo.Loc(1429, 42, 65)
        local step = 9 / ns.Geo.Dist(here, ns.Geo.Loc(1429, 43, 65)) / 100 -- 9 yards, in map units
        local function travel(seconds)
            local got
            for _ = 1, seconds do
                M.clock = M.clock + 1000
                x = x + step
                got = ns.Engine.TrackMove() or got
            end
            return got
        end
        eq(ns.Game.GetMovement(), { blocked = false }, "a client without these checks: nothing blocks, mounted unknown")
        near(travel(11), 9, 0.01, "eleven positions a second apart, 9 yards each")
        eq(ForeverLevelingCharDB.pace.r.n, 1)
        -- on a flight path, in combat, dead, swimming: nothing is learned
        for _, name in ipairs({ "UnitOnTaxi", "UnitAffectingCombat", "UnitIsDeadOrGhost", "IsSwimming", "IsFlying", "IsFalling", "UnitInVehicle" }) do
            M.set(name, function() return true end)
            eq(ns.Game.GetMovement().blocked, true, name)
            eq(travel(25), nil, name)
            M.set(name, function() return false end)
        end
        M.set("InCombatLockdown", function() return true end)
        eq(travel(25), nil, "in combat")
        M.set("InCombatLockdown", function() return false end)
        eq(ForeverLevelingCharDB.pace.r.n, 1)
        -- mounting up starts a new stretch
        M.set("IsMounted", function() return false end)
        travel(6)
        M.set("IsMounted", function() return true end)
        eq(ns.Game.GetMovement().mounted, true)
        eq(travel(10), nil)
        near(travel(1), 9, 0.01)
        -- the frame's timer asks once a second
        local frame
        for _, f in ipairs(M.frames) do
            if f.events and f.events.QUEST_LOG_UPDATE and f.scripts.OnUpdate then frame = f end
        end
        ok(frame, "the engine's listener")
        local calls, track = 0, ns.Engine.TrackMove
        ns.Engine.TrackMove = function() calls = calls + 1 end
        for _ = 1, 25 do frame.scripts.OnUpdate(frame, 0.1) end
        eq(calls, 2)
        ns.Engine.TrackMove = track
        M.printed = {}
        SlashCmdList.FOREVERLEVELING("learn")
        contains(output(), "travel speed: 10")
        contains(output(), "yards per second (2 samples)")
        SlashCmdList.FOREVERLEVELING("learn reset")
        eq(ForeverLevelingCharDB.pace, {})
        contains(output(), "forgot the learned pace, travel speed, drop rates, step log and step-time model")
    end)

    -- The way to the current step: a step in Westfall, the player in Goldshire, flight points
    -- known in Stormwind (2) and at Sentinel Hill (4).
    local function wayfinding()
        local ns = start()
        local names = { [1429] = "Elwynn Forest", [1436] = "Westfall", [1453] = "Stormwind City" }
        C_Map.GetMapInfo = function(id) return { name = names[id], parentMapID = 0 } end
        local map, x, y = 1429, 0.42, 0.65
        C_Map.GetBestMapForUnit = function() return map end
        C_Map.GetPlayerMapPosition = function() return { x = x, y = y } end
        local shown = {}
        TomTom.AddWaypoint = function(_, m, wx, wy, opts)
            shown[#shown + 1] = { map = m, x = wx, y = wy, title = opts.title }
            return {}
        end
        local travel = ns.Travel.New(ns.Data.World(), { speed = 7, side = "a", knownNodes = { [2] = true, [4] = true } })
        local function current()
            for _, r in ipairs(ns.UI.rows) do
                if r:IsShown() and r.model and r.model.current and r.model.step then return r end
            end
        end
        local function stand(m, px, py) map, x, y = m, px, py end
        return ns, travel, shown, current, stand
    end

    test("a current step that needs a flight: the waypoint goes to the flight master, the row and the tooltip say where to fly", function()
        local ns, travel, shown, current, stand = wayfinding()
        local step = { kind = "turnin", action = "turnin", loc = ns.Geo.Loc(1436, 56, 52), quests = { { id = 1, name = "Test" } }, travel = 0, seconds = 8 }
        ns.Guide.Follow(step, "Turn in: Test", travel)
        local trip = ns.Guide.Trip()
        eq(trip.zone, "Westfall")
        eq({ trip.first.kind, trip.first.from.name, trip.first.to.name, trip.first.from.zone }, { "fly", "Stormwind", "Sentinel Hill", "Stormwind City" })
        near(trip.seconds, (travel:Seconds(ns.Geo.Loc(1429, 42, 65), step.loc)), 1e-6, "the same time the planner counts")
        -- the waypoint: the flight master in Stormwind, with both ends in its title
        local node = ns.Data.World().travel.nodes[2]
        local at = shown[#shown]
        eq({ at.map, at.title }, { node[4], "Flight master: Stormwind, fly to Sentinel Hill" })
        near(at.x, node[5] / 100, 1e-9)
        near(at.y, node[6] / 100, 1e-9)
        -- the window: a line of its own on the current row
        ns.UI.Refresh()
        local row = current()
        local line = row.model.detail:match("^[^\n]*")
        contains(line, "In Westfall")
        contains(line, "fly Stormwind to Sentinel Hill")
        contains(line, ns.Format.Duration(trip.seconds))
        eq(row.model.trip, ns.Format.TripText(trip))
        contains(row.detail.text, "fly Stormwind to Sentinel Hill")
        local base = select(2, ns.Format.StepDetail(row.model.step))
        ok(row.model.lines > base, "the row is taller by the line")
        local tip = {}
        for _, l in ipairs(row.model.tip()) do tip[#tip + 1] = l[1] .. (l.right and (" = " .. l.right) or "") end
        tip = table.concat(tip, "\n")
        contains(tip, "From where you are = " .. ns.Format.Duration(trip.seconds))
        contains(tip, "Walk to the flight master in Stormwind (Stormwind City) = ")
        contains(tip, "Fly Stormwind to Sentinel Hill = ")
        contains(tip, "Walk to the step = ")
        -- walking towards the flight master changes the time, not the waypoint
        local n = #shown
        stand(1429, 0.38, 0.56)
        ns.Guide.Tick(); ns.Guide.Tick(); ns.Guide.Tick()
        eq(#shown, n, "the same target: the waypoint is not set again")
        ok(ns.Guide.Trip().seconds < trip.seconds)
        -- the flight begins: the flight master is behind us, the waypoint goes to the step itself
        M.set("UnitOnTaxi", function() return true end)
        ns.Guide.Tick()
        eq(#shown, n + 1, "moved as soon as we are in the air")
        at = shown[#shown]
        eq({ at.map, at.title }, { 1436, "Turn in: Test" })
        near(at.x, 0.56, 1e-9)
        -- in the air nothing is worked out, and the waypoint stays on the step
        stand(1436, 0.50, 0.40)
        for _ = 1, 5 do ns.Guide.Tick() end
        eq(#shown, n + 1)
        eq(ns.Guide.Trip().first.kind, "fly")
        -- a new plan for the same step, published in mid-air, does not send us back to a flight master
        ns.Guide.Follow(step, "Turn in: Test", travel)
        eq(shown[#shown].title, "Turn in: Test")
        M.set("UnitOnTaxi", function() return false end)
        -- landed at Sentinel Hill: the way from here is taken at once, and it is a walk
        stand(1436, 0.566, 0.527)
        ns.Guide.Tick()
        eq(shown[#shown].title, "Turn in: Test")
        eq(ns.Guide.Trip().first, nil, "no flight left")
        n = #shown - 1
        eq(ns.Format.TripText(ns.Guide.Trip()), nil, "in the step's zone, on foot: nothing to say")
        ns.UI.Tick()
        row = current()
        eq(row.model.trip, nil)
        eq(row.model.lines, base, "the line is gone and the row is its usual height")
        ok(not row.model.detail:find("In Westfall", 1, true))
        ns.Guide.Tick(); ns.Guide.Tick()
        eq(#shown, n + 1)
        -- a click in the window points the arrow by hand: it stays on that step until the next
        -- plan, and the way to it is worked out too. From Sentinel Hill a giver in Elwynn is a
        -- flight away: the waypoint goes to the flight master first
        ns.Guide.Show({ loc = ns.Geo.Loc(1429, 30, 30) }, "Accept: Elsewhere")
        at = shown[#shown]
        local hill = ns.Data.World().travel.nodes[4]
        eq({ at.map, at.title }, { hill[4], "Flight master: Sentinel Hill, fly to Stormwind" })
        near(at.x, hill[5] / 100, 1e-9)
        -- in the air it is the step itself, and it stays so after landing in Stormwind
        M.set("UnitOnTaxi", function() return true end)
        ns.Guide.Tick()
        eq(shown[#shown].title, "Accept: Elsewhere")
        M.set("UnitOnTaxi", function() return false end)
        stand(1453, 0.716, 0.723)
        ns.Guide.Tick()
        eq(shown[#shown].title, "Accept: Elsewhere")
        -- walking on in Elwynn: still the step, and the plan's own step is not pointed at
        stand(1429, 0.42, 0.65)
        ns.Guide.Tick(); ns.Guide.Tick(); ns.Guide.Tick()
        eq(shown[#shown].title, "Accept: Elsewhere")
        eq(ns.Guide.Trip().first.kind, "fly", "the way to the plan's step is still followed for the window")
        -- a step close by, pointed at by hand: no flight, the step at once
        ns.Guide.Show({ loc = ns.Geo.Loc(1429, 45, 65) }, "Accept: Next Door")
        eq(shown[#shown].title, "Accept: Next Door")
        -- a new plan while it is still there (the Engine says so): the arrow stays on it
        ns.Guide.Follow(step, "Turn in: Test", travel, true)
        eq(shown[#shown].title, "Accept: Next Door")
        eq(ns.Guide.Pointed().title, "Accept: Next Door")
        -- a new plan without it: back to the route
        ns.Guide.Follow(step, "Turn in: Test", travel)
        eq(ns.Guide.Pointed(), nil)
        eq(shown[#shown].title, "Flight master: Stormwind, fly to Sentinel Hill")
        -- flight points the character does not know are not suggested
        ns.Guide.Follow(step, "Turn in: Test", ns.Travel.New(ns.Data.World(), { speed = 7, side = "a", knownNodes = { [2] = true } }))
        ns.Guide.Tick(); ns.Guide.Tick()
        eq(shown[#shown].title, "Turn in: Test")
        eq(ns.Format.TripText(ns.Guide.Trip()), "In Westfall")
        ns.Guide.Follow(nil)
        eq({ ns.Guide.Trip(), ns.Guide.mode }, { nil, "none" })
    end)

    test("a current step in the zone we are in, on foot: no extra text; later steps name their zone where it changes", function()
        local ns, travel, shown, current = wayfinding()
        local view = ns.Engine.view
        local step = view.plan.steps[1]
        eq(step.loc.map, 1429)
        ns.Guide.Follow(step, ns.Format.StepTitle(step), travel)
        local trip = ns.Guide.Trip()
        eq({ trip.zone, #trip.rides, trip.target }, { nil, 0 })
        eq(ns.Format.TripText(trip), nil)
        eq(#shown, 0, "the waypoint was on the step already and is not set again")
        ns.UI.Refresh()
        local row = current()
        local detail, lines = ns.Format.StepDetail(row.model.step)
        eq({ row.model.detail, row.model.lines, row.model.trip }, { detail, lines })
        ok(not row.detail.text:find("In ", 1, true))
        for _, l in ipairs(row.model.tip()) do ok(l[1] ~= "From where you are") end
        -- the engine's own plan follows the same rule (its travel object knows no flight points here)
        ns.Engine.Replan(true)
        ok(M.settle())
        eq(ns.Format.TripText(ns.Guide.Trip()), nil)
        eq(current().model.trip, nil)
        -- later steps: a zone is named on the first step in it, and again on the way back
        local plan = view.plan
        ok(#plan.steps >= 4)
        local away
        for i = 2, #plan.steps - 1 do
            local a, b = plan.steps[i].loc, plan.steps[i + 1].loc
            if a.map == 1429 and b.map == 1429 and (math.abs(a.mx - b.mx) > 1 or math.abs(a.my - b.my) > 1) and not away then away = i end
        end
        ok(away, "a step with another stop after it")
        plan.steps[away].loc = ns.Geo.Loc(1436, 50, 50)
        ns.UI.Refresh()
        local hints = 0
        for _, r in ipairs(ns.UI.rows) do
            local m = r:IsShown() and r.model
            if m and m.step and not m.current then
                local there = m.detail:find("In Westfall", 1, true)
                local back = m.detail:find("In Elwynn Forest", 1, true)
                if m.step.first == away then ok(there, "the step in Westfall says so") else ok(not there) end
                if there or back then hints = hints + 1 end
            end
        end
        eq(hints, 2, "into Westfall and back: the steps in between say nothing")
    end)
end)
