-- tests/bench.lua: how good are the planner's routes, and what do they cost to compute?
-- Plans a fixed set of imagined characters on the real data with several planner settings.
-- THE MEASURE: XP actually earned over the next two hours (Zones.Itinerary: Zones.HORIZON = 2 hours
-- across up to 3 zones), judged PAIRED against base: for every (character, salt) pair the % difference
-- to base on the same character and salt. Printed per config: the total XP (sum over characters, mean
-- over salts), % vs base, the mean of the paired differences, its standard error (sd / sqrt(n), n =
-- characters x salts), the worst character (mean over salts of its % difference), how many characters
-- are worse than -0.5%, work and CPU. A second line gives the same for the best-ranked zone's route
-- in its first 120 minutes. The zone-score columns (mean / worst / top zone % vs the unsearched plan)
-- are secondary and come after.
-- VERDICT per config versus base (on the itinerary line; with ITIN=0 on the 120-minute line):
--   "better"              the paired mean is above 2 SE and no character is below -1%
--   "worse"               the paired mean is below -2 SE, or a character is below -2%
--   "no clear difference" otherwise
-- (docs/planner.md, "How a change is judged": a change is kept on a "better" with SALTS="0 1 2 3 4".)
-- Usage (from the repo root):
--   .tools/bin/lua5.1 tests/bench.lua            compare the settings below
--   REF=4000 .tools/bin/lua5.1 tests/bench.lua   also run a long search as the reference
--   VERBOSE=1 ...                                one line per zone
--   ROUNDS="40 250" ...                          more configs: searches of that many rounds
--   ONLY=3 ...                                   one character only (its number in the list)
-- More options:
--   SET="name:Module.KEY=value,Module.KEY=value;name2:..."   add configs; Module is Planner,
--        Search, Objective or Zones; a value is a number, true, false, nil or a string.
--        Example: SET="dink:Objective.MODE=dinkelbach;rrt:Search.ACCEPT=rrt,Search.RRT_MARGIN=0.01"
--   ONLYSET=1     skip the built-in configs except "old" and "search+exact" (shown as "base")
--   BUDGET="0.25 0.5 1 2"   per config, one run per multiple of the search work "base" spent on
--        each zone (a zone's plan.search.work), rounds capped at 100000; adds a curve table
--   SALTS="0 1 2 3 4"       run every config once per Search.SEED_SALT; shows the mean over salts
--        and the standard error of the mean-zone figure
--   REPEAT=3      CPU ms = the minimum over repeats (scores are deterministic, time is noisy)
--   CHARS=2       the held-out second set of eight characters
--   ITIN=0        skip the itinerary (on by default; the headline then uses the 120-minute XP)
-- Columns: "work k" = thousand work units (plan.work, summed over zones, deterministic);
-- "ms/kwork" = CPU ms per thousand work units, starred when it differs from base by over 20%.
local root = (arg and arg[0] and arg[0]:match("^(.*)/tests/[^/]+$")) or "."
package.path = root .. "/tests/?.lua;" .. package.path
local print = function(...) io.write(table.concat({ ... }, " "), "\n") end
local H = require("harness")
local M = require("mocks")
M.install()

-- level, side, class, race, map, x, y
local CHARACTERS = {
    { 7, "Alliance", "WARRIOR", 1, 1429, 43.8, 65.9, "Elwynn, Goldshire" },
    { 15, "Alliance", "MAGE", 1, 1436, 56.3, 47.5, "Westfall, Sentinel Hill" },
    { 22, "Alliance", "PALADIN", 1, 1433, 30.0, 44.0, "Redridge, Lakeshire" },
    { 31, "Alliance", "ROGUE", 1, 1431, 75.0, 45.0, "Duskwood, Darkshire" },
    { 35, "Alliance", "HUNTER", 3, 1424, 50.0, 58.0, "Hillsbrad, Southshore" },
    { 42, "Alliance", "WARRIOR", 1, 1446, 51.0, 28.0, "Tanaris, Gadgetzan" },
    { 12, "Horde", "SHAMAN", 2, 1413, 52.0, 30.0, "Barrens, Crossroads" },
    { 25, "Horde", "WARLOCK", 5, 1424, 62.0, 20.0, "Hillsbrad, Tarren Mill" },
}

-- CHARS=2: a second, held-out set of characters (to check that a change found on the first set carries over)
if os.getenv("CHARS") == "2" then
    CHARACTERS = {
        { 10, "Alliance", "HUNTER", 3, 1426, 46.8, 52.4, "Dun Morogh, Kharanos" },
        { 18, "Alliance", "DRUID", 4, 1439, 37.0, 44.0, "Darkshore, Auberdine" },
        { 26, "Alliance", "PRIEST", 1, 1437, 10.0, 59.0, "Wetlands, Menethil" },
        { 38, "Alliance", "MAGE", 7, 1434, 27.0, 77.0, "Stranglethorn, Booty Bay" },
        { 9, "Horde", "WARRIOR", 6, 1412, 48.0, 59.0, "Mulgore, Bloodhoof" },
        { 17, "Horde", "ROGUE", 5, 1421, 45.0, 41.0, "Silverpine, Sepulcher" },
        { 29, "Horde", "HUNTER", 8, 1440, 73.0, 61.0, "Ashenvale, Splintertree" },
        { 40, "Horde", "SHAMAN", 2, 1434, 27.0, 77.0, "Stranglethorn, Booty Bay" },
    }
end

-- A config is { name, overrides } with overrides = list of { Module, KEY, value } applied to the
-- freshly loaded addon: { "Planner", "EXACT_WINDOW", 0 } sets ns.Planner.EXACT_WINDOW = 0.
local function planner(t)
    local list = {}
    for k, v in pairs(t) do list[#list + 1] = { "Planner", k, v } end
    table.sort(list, function(a, b) return a[2] < b[2] end)
    return list
end

local ONLYSET = os.getenv("ONLYSET") and os.getenv("ONLYSET") ~= "" and os.getenv("ONLYSET") ~= "0"
local CONFIGS = {
    { "old", planner({ SEARCH_ITERATIONS = 0, EXACT_WINDOW = 0 }) },
}
local BASE -- index of the config the budgets and the cost calibration refer to
if ONLYSET then
    CONFIGS[2] = { "base", {} }
    BASE = 2
else
    CONFIGS[2] = { "search", planner({ EXACT_WINDOW = 0 }) }
    CONFIGS[3] = { "search+exact", {} }
    CONFIGS[4] = { "today's level", planner({ LEVELS_AHEAD = 0 }) } -- as above, but valued without level-ups (scores are not comparable: see CPU)
    BASE = 3
    if os.getenv("ROUNDS") then -- compare search lengths: ROUNDS="40 250"
        for n in os.getenv("ROUNDS"):gmatch("%d+") do
            CONFIGS[#CONFIGS + 1] = { "search " .. n, planner({ SEARCH_ITERATIONS = tonumber(n) }) }
        end
    end
    if os.getenv("REF") then
        CONFIGS[#CONFIGS + 1] = { "reference", planner({ SEARCH_ITERATIONS = tonumber(os.getenv("REF")) }) }
    end
end
local REFERENCE
for ci, c in ipairs(CONFIGS) do if c[1] == "reference" then REFERENCE = ci end end

local function parseValue(v)
    if v == "true" then return true elseif v == "false" then return false elseif v == "nil" then return nil end
    return tonumber(v) or v
end
local MODULES = { Planner = true, Search = true, Objective = true, Zones = true }
if os.getenv("SET") then
    for spec in os.getenv("SET"):gmatch("[^;]+") do
        local name, rest = spec:match("^%s*([^:]+):(.*)$")
        assert(name, "SET: expected name:Module.KEY=value in '" .. spec .. "'")
        local list = {}
        for item in rest:gmatch("[^,]+") do
            local mod, key, value = item:match("^%s*(%a+)%.([%w_]+)=(.*)$")
            assert(mod and MODULES[mod], "SET: unknown module in '" .. item .. "'")
            list[#list + 1] = { mod, key, parseValue(value) }
        end
        CONFIGS[#CONFIGS + 1] = { name, list }
    end
end

local function numbers(name, default)
    local out = {}
    for n in (os.getenv(name) or default):gmatch("%-?[%d%.]+") do out[#out + 1] = tonumber(n) end
    return out
end
local only = os.getenv("ONLY") and tonumber(os.getenv("ONLY"))
local SALTS = numbers("SALTS", "0")
local BUDGETS = os.getenv("BUDGET") and numbers("BUDGET", "") or {}
local REPEAT = math.max(1, tonumber(os.getenv("REPEAT")) or 1)
local ns_H = 7200 -- Zones.HORIZON of this branch
local ITIN = os.getenv("ITIN") ~= "0" and os.getenv("ITIN") ~= ""

-- XP earned in the first `limit` seconds of a plan: its steps in order (the zone switch included in
-- their times), the step under way when time runs out counting its share; nothing after the route's end.
local function xpWithin(plan, limit)
    if not plan then return 0 end
    local prevT, prevXP = 0, 0
    for _, step in ipairs(plan.steps) do
        if step.t >= limit then
            local span = step.t - prevT
            return prevXP + (span > 0 and (limit - prevT) / span or 0) * (step.cumXP - prevXP)
        end
        prevT, prevXP = step.t, step.cumXP
    end
    return prevXP
end

-- salt: Search.SEED_SALT; budget: { [map] = work units } for one search per zone (rounds uncapped)
local function run(char, overrides, salt, budget)
    M.reset(); M.install()
    local ns = H.loadAddon()
    local level, faction, class, race, map, x, y = unpack(char)
    ns.Data.Init({ faction = faction, class = class, clientBuild = ns.data.meta.build }, M.questieDB(faction, class))
    ns.Data.BuildIndex()
    for _, o in ipairs(overrides) do ns[o[1]][o[2]] = o[3] end
    ns.Search.SEED_SALT = salt or 0
    local completed = {}
    for _, id in ipairs(ns.Data.QuestIds()) do
        local q = ns.Data.GetQuest(id)
        if q and q.level > 0 and q.level <= level - 4 then completed[id] = true end
    end
    local state = { level = level, faction = faction, class = class, raceId = race, map = map, x = x / 100, y = y / 100,
        log = {}, completed = completed, capacity = 40, knownNodes = {} }
    for id, n in pairs(ns.data.world.travel.nodes) do
        if n[7] == "n" or n[7] == (faction == "Alliance" and "a" or "h") then state.knownNodes[id] = true end
    end
    local last, longest = os.clock(), 0
    state.checkpoint = function()
        local now = os.clock()
        if now - last > longest then longest = now - last end
        last = now
    end
    local origPlan
    if budget then -- Rank plans every zone through ns.Zones.PlanZone: hand each its own search budget
        origPlan = ns.Zones.PlanZone
        local plan = origPlan
        ns.Zones.PlanZone = function(zone, ctx, ...)
            local was, wasWork = ctx.searchRounds, ctx.searchWork
            if budget[zone] then ctx.searchRounds, ctx.searchWork = 100000, budget[zone] end
            local result = plan(zone, ctx, ...)
            ctx.searchRounds, ctx.searchWork = was, wasWork
            return result
        end
    end
    local t0 = os.clock()
    last = t0
    local ctx = ns.Zones.Context(state)
    local bootMs, bootstrap = 0, ns.Zones.Bootstrap
    ns.Zones.Bootstrap = function(...) -- (the surplus goal's first pass: timed apart)
        local b0 = os.clock()
        local a, b = bootstrap(...)
        bootMs = bootMs + (os.clock() - b0) * 1000
        return a, b
    end
    local ranked = ns.Zones.Rank(ctx)
    ns.Zones.Bootstrap = bootstrap
    local out = { ms = (os.clock() - t0) * 1000, longest = longest * 1000, zones = {}, order = {}, work = 0, searchWork = {},
        bootWork = ctx.bootstrapWork or 0, bootMs = bootMs }
    out.work = out.bootWork
    if budget then ns.Zones.PlanZone = origPlan end -- (the itinerary below plans with its own settings)
    for _, z in ipairs(ranked) do
        out.zones[z.map] = { score = z.plan.score, full = z.plan.fullRate, quests = z.plan.quests, steps = #z.plan.steps }
        out.order[#out.order + 1] = z.map
        out.work = out.work + (z.plan.work or 0)
        if z.plan.search then out.searchWork[z.map] = z.plan.search.work end
    end
    -- the neutral measure: XP earned following the best-ranked zone's route (stopping mid-step pro rata)
    local top = ranked[1] and ranked[1].plan
    out.top = ranked[1] and ranked[1].map
    out.xp60, out.xp120 = xpWithin(top, 3600), xpWithin(top, 7200)
    if ITIN then
        local t1 = os.clock()
        local it = ns.Zones.Itinerary(state, ctx, ranked)
        out.itinMs = (os.clock() - t1) * 1000
        out.itinXP = it and it.xp or 0
        out.itinXP0 = out.itinXP
        -- Zones.JOINT: also plan pairs of zones as ONE route (Zones.PlanJoint, judged over 7200 s) and take
        -- the better of the itinerary and the best joint plan within 7200 s. true = the itinerary's own first
        -- two zones; "all" = also pairs among the top 3 ranked non-dungeon zones. All their work is counted.
        if ns.Zones.JOINT then
            local pairsList, seenPair = {}, {}
            local function addPair(a, b)
                if not a or not b or a == b or ns.Zones.Dungeon(a) or ns.Zones.Dungeon(b) then return end
                local key = math.min(a, b) .. ":" .. math.max(a, b)
                if seenPair[key] then return end
                seenPair[key] = true
                if b == state.map and a ~= state.map then a, b = b, a end -- (the zone we stand in goes first)
                pairsList[#pairsList + 1] = { a, b }
            end
            if it and it.segments[2] then addPair(it.segments[1].map, it.segments[2].map) end
            if ns.Zones.JOINT == "all" then
                local top = {}
                for _, z in ipairs(ranked) do
                    if not ns.Zones.Dungeon(z.map) and #top < 3 then top[#top + 1] = z.map end
                end
                for i = 1, #top do for j = i + 1, #top do addPair(top[i], top[j]) end end
            end
            local bestJ, jw = 0, 0
            local H = ns.Zones.HORIZON
            -- how a joint plan splits between its two maps inside H, and how it crosses
            local function split(jp, A, B)
                local sp = { xpA = 0, xpB = 0, tA = 0, tB = 0, cross = 0, held = 0, lastA = 0, lastAxp = 0 }
                local prevT, prevXP, cur, acc = 0, 0, nil, {}
                for _, st in ipairs(jp.steps) do
                    if st.t > H then break end
                    local m = st.loc and st.loc.map
                    local dt, dx = st.t - prevT, st.cumXP - prevXP
                    if m == A then sp.xpA, sp.tA, sp.lastA = sp.xpA + dx, sp.tA + dt, st.t
                    elseif m == B then sp.xpB, sp.tB = sp.xpB + dx, sp.tB + dt end
                    if (m == A or m == B) then
                        if cur and m ~= cur then sp.cross = sp.cross + 1 end
                        cur = m
                    end
                    local q = st.quests and st.quests[1] and st.quests[1].id
                    if st.kind == "accept" and q then acc[q] = m end
                    if st.kind == "turnin" and q and acc[q] and m and acc[q] ~= m and (m == A or m == B) then sp.held = sp.held + 1 end
                    prevT, prevXP = st.t, st.cumXP
                end
                sp.shareB = (sp.xpA + sp.xpB) > 0 and sp.xpB / (sp.xpA + sp.xpB) or 0
                sp.shareMin = math.min(sp.shareB, 1 - sp.shareB)
                return sp
            end
            local bestPlan
            for _, pr in ipairs(pairsList) do
                local jp = ns.Zones.PlanJoint(pr, ctx)
                jw = jw + (jp.work or 0)
                local xj = xpWithin(jp, H)
                if xj > bestJ then bestJ, bestPlan = xj, { jp = jp, pr = pr } end
                -- pace at the best leave point: max over paying steps of cumXP / max(t, H) (the plan's own score, per hour)
                local paceJ = jp.score / 3600
                if not out.jointPace or paceJ > out.jointPace then out.jointPace = paceJ end
                local sp = split(jp, pr[1], pr[2])
                if not out.jointSplit or xj >= (out.jointSplit.xp or 0) then sp.xp = xj; out.jointSplit = sp end
                if os.getenv("JDEBUG") then
                    local function zx(m) for _, z in ipairs(ranked) do if z.map == m then return xpWithin(z.plan, 7200), z.plan.score end end return 0, 0 end
                    local x1, s1 = zx(pr[1]); local x2, s2 = zx(pr[2])
                    print(string.format("   joint %d+%d: xp7200 %.0f (steps %d, end t %.0f, quests %d, work %.0fk, peak step %d) | zone alone %.0f / %.0f | itin %.0f",
                        pr[1], pr[2], xpWithin(jp, 7200), #jp.steps, jp.seconds, jp.quests, jp.work / 1000, jp.peak, x1, x2, out.itinXP0))
                end
            end
            -- the best TWO-ZONE itinerary (no single-zone fallback): XP inside H, and pace xp / H
            ns.Zones.FORCE_TWO = true
            local it2 = ns.Zones.Itinerary(state, ctx, ranked)
            ns.Zones.FORCE_TWO = false
            out.it2XP = it2 and #it2.segments >= 2 and it2.xp or nil
            out.it2Segs = it2 and #it2.segments or 0
            if it2 and it2.segments[1] then
                out.it2Leave = it2.segments[1].seconds
                -- the joint plan's time at which it last works in the itinerary's first zone (if same maps)
                if bestPlan and bestPlan.pr[1] == it2.segments[1].map then out.jointLastA = out.jointSplit.lastA end
            end
            out.work = out.work + jw
            out.jointWork, out.jointXP, out.jointN = jw, bestJ, #pairsList
            out.itinXP = math.max(out.itinXP, math.floor(bestJ))
        end
    end
    return out
end

-- The minimum CPU time over REPEAT identical runs (scores and work are deterministic).
local function measured(char, overrides, salt, budget)
    local out = run(char, overrides, salt, budget)
    for _ = 2, REPEAT do
        local again = run(char, overrides, salt, budget)
        out.ms, out.longest = math.min(out.ms, again.ms), math.min(out.longest, again.longest)
        if out.itinMs then out.itinMs = math.min(out.itinMs, again.itinMs) end
    end
    return out
end

-- results[ci][i][si] = the plain run of config ci, character i, salt SALTS[si]
local results = {}
for ci, config in ipairs(CONFIGS) do
    results[ci] = {}
    for i, char in ipairs(CHARACTERS) do
        if not only or only == i then
            results[ci][i] = {}
            for si, salt in ipairs(SALTS) do
                -- without a search (the first config) the salt changes nothing: run it once
                results[ci][i][si] = (ci == 1 and si > 1) and results[ci][i][1] or measured(char, config[2], salt)
            end
        end
    end
end

-- budgeted[ci][bi][i][si]: every config but "old", with a search budget of BUDGETS[bi] x what base spent
local budgeted = {}
if #BUDGETS > 0 then
    for ci = 2, #CONFIGS do
        budgeted[ci] = {}
        for bi, mult in ipairs(BUDGETS) do
            budgeted[ci][bi] = {}
            for i, char in ipairs(CHARACTERS) do
                if not only or only == i then
                    budgeted[ci][bi][i] = {}
                    local baseRun = results[BASE][i][1]
                    local budget = {}
                    for map, w in pairs(baseRun.searchWork) do budget[map] = math.max(1, mult * w) end
                    for si, salt in ipairs(SALTS) do
                        budgeted[ci][bi][i][si] = measured(char, CONFIGS[ci][2], salt, budget)
                    end
                end
            end
        end
    end
end

local function pct(a, b) return b > 0 and (a / b - 1) * 100 or 0 end
local function sortedMaps(zones)
    local maps = {}
    for map in pairs(zones) do maps[#maps + 1] = map end
    table.sort(maps)
    return maps
end

-- One run against the "old" run of the same character: sum, count, best, worst, top-zone gain.
local function compare(base, res, verbose, name)
    local sum, n, best, worst = 0, 0, -1e9, 1e9
    for _, map in ipairs(sortedMaps(base.zones)) do
        local z, mine = base.zones[map], res.zones[map]
        if mine and z.score > 0 then
            local d = pct(mine.score, z.score)
            sum, n, best, worst = sum + d, n + 1, math.max(best, d), math.min(worst, d)
            if verbose then
                print(string.format("    map %5d  %-13s %7.0f XP/h (%+5.1f%%)  whole route %7.0f XP/h  %2d quests %3d steps",
                    map, name, mine.score, d, mine.full, mine.quests, mine.steps))
            end
        end
    end
    local top = pct(res.zones[res.order[1]] and res.zones[res.order[1]].score or 0, base.zones[base.order[1]] and base.zones[base.order[1]].score or 0)
    return sum, n, best, worst, top
end

local function mean(list)
    local s = 0
    for _, v in ipairs(list) do s = s + v end
    return #list > 0 and s / #list or 0
end
local function sem(list)
    if #list < 2 then return nil end
    local m, ss = mean(list), 0
    for _, v in ipairs(list) do ss = ss + (v - m) ^ 2 end
    return math.sqrt(ss / (#list - 1)) / math.sqrt(#list)
end

-- Per config: aggregates over characters (and per salt, for the standard error).
local totals = {}
local header = string.format("%-28s %-13s %8s %8s %8s %9s %9s %8s %8s %9s", "character", "settings", "best", "mean", "worst", "top zone", "CPU ms", "stall ms", "work k", "ms/kwork")
if ITIN then header = header .. string.format(" %9s %8s", "itin XP", "itin ms") end
print(header)
-- ratio of CPU ms to work for base, per character: the calibration other configs are held to
local calibration = {}
for i in ipairs(CHARACTERS) do
    local b = results[BASE][i]
    if b and b[1].work > 0 then calibration[i] = b[1].ms / (b[1].work / 1000) end
end
for i, char in ipairs(CHARACTERS) do
    for ci, config in ipairs(CONFIGS) do
        local runs = results[ci][i]
        if runs then
            local bests, means, worsts, tops, mss, longs, works, itinXP, itinMs = {}, {}, {}, {}, {}, {}, {}, {}, {}
            for si = 1, #SALTS do
                local res = runs[si]
                local sum, n, best, worst, top = compare(results[1][i][1], res, os.getenv("VERBOSE") and si == 1, config[1])
                bests[si], means[si], worsts[si], tops[si] = best, n > 0 and sum / n or 0, worst, top
                mss[si], longs[si], works[si] = res.ms, res.longest, res.work
                itinXP[si], itinMs[si] = res.itinXP or 0, res.itinMs or 0
                local t = totals[ci] or { sum = {}, n = {}, top = {}, chars = 0, ms = 0, longest = 0, worst = 1e9, work = 0, itinXP = 0, itinMs = 0 }
                totals[ci] = t
                t.sum[si], t.n[si], t.top[si] = (t.sum[si] or 0) + sum, (t.n[si] or 0) + n, (t.top[si] or 0) + top
                t.worst = math.min(t.worst, worst)
            end
            local t = totals[ci]
            t.chars, t.ms, t.longest = t.chars + 1, t.ms + mean(mss), math.max(t.longest, mean(longs))
            t.work, t.itinXP, t.itinMs = t.work + mean(works), t.itinXP + mean(itinXP), t.itinMs + mean(itinMs)
            local work = mean(works)
            local ratio = work > 0 and mean(mss) / (work / 1000) or 0
            local flag = (calibration[i] and ratio > 0 and math.abs(ratio / calibration[i] - 1) > 0.2) and "*" or " "
            local line = string.format("%-28s %-13s %+7.1f%% %+7.1f%% %+7.1f%% %+8.1f%% %9.0f %8.1f %8.0f %8.2f%s",
                ci == 1 and (char[1] .. " " .. char[8]) or "", config[1], mean(bests), mean(means), mean(worsts), mean(tops),
                mean(mss), mean(longs), work / 1000, ratio, flag)
            if ITIN then line = line .. string.format(" %9.0f %8.0f", mean(itinXP), mean(itinMs)) end
            print(line)
        end
    end
end

-- The headline: XP earned over the next two hours, judged PAIRED against base. For every
-- (character, salt) pair the % difference to base on the same character and salt; their mean, its
-- standard error (sd / sqrt(n)), the worst character (mean over salts of its % difference) and how
-- many characters are worse than -0.5%. Measure: the itinerary's 2-hour XP (ITIN=0: the top zone's
-- 120-minute XP instead); second line: the top zone's route in its first 120 minutes.
local function paired(ci, field)
    local all, perCharMean, worseThanHalf = {}, {}, 0
    local sumMine, sumBase = 0, 0
    for i in ipairs(CHARACTERS) do
        local runs = results[ci][i]
        if runs then
            local ds, mine, base = {}, {}, {}
            for si = 1, #SALTS do
                local a, b = runs[si][field] or 0, results[BASE][i][si][field] or 0
                mine[si], base[si] = a, b
                if b > 0 then ds[#ds + 1] = pct(a, b); all[#all + 1] = ds[#ds] end
            end
            sumMine, sumBase = sumMine + mean(mine), sumBase + mean(base)
            if #ds > 0 then
                perCharMean[#perCharMean + 1] = mean(ds)
                if mean(ds) < -0.5 then worseThanHalf = worseThanHalf + 1 end
            end
        end
    end
    local worst = 1e9
    for _, v in ipairs(perCharMean) do worst = math.min(worst, v) end
    return { xp = sumMine, vs = pct(sumMine, sumBase), mean = mean(all), se = sem(all) or 0, worst = worst < 1e9 and worst or 0,
        worse = worseThanHalf, n = #all }
end
local function verdict(p)
    if p.mean < -2 * p.se or p.worst < -2 then return "worse" end
    if p.mean > 2 * p.se and p.worst >= -1 then return "better" end
    return "no clear difference"
end
local MEASURE = ITIN and "itinerary" or "top zone 120 min"
print("")
print("HEADLINE: XP earned over the next 2 hours, paired against base (same character and salt); sum over characters, mean over salts")
print(string.format("%-13s %-17s %9s %8s %8s %7s %7s %6s  %8s %8s  %s", "settings", "measure", "XP", "vs base", "paired", "+-SE", "worst", "n<-.5", "work k", "CPU ms", "verdict"))
local seen = {}
for ci, config in ipairs(CONFIGS) do
    if totals[ci] then
        local t = totals[ci]
        local p1, p2 = paired(ci, "itinXP"), paired(ci, "xp120")
        local judged = ITIN and p1 or p2
        local cost = string.format("%8.0f %8.0f", t.work / t.chars / 1000, t.ms / t.chars)
        local v = ci == BASE and "(base)" or verdict(judged)
        if ITIN then
            print(string.format("%-13s %-17s %9.0f %+7.1f%% %+7.2f%% %7.2f %+6.1f%% %3d/%-2d %s  %s", config[1], "itinerary 2 h", p1.xp, p1.vs, p1.mean, p1.se, p1.worst, p1.worse, t.chars, cost, v))
            print(string.format("%-13s %-17s %9.0f %+7.1f%% %+7.2f%% %7.2f %+6.1f%% %3d/%-2d", "", "top zone 120 min", p2.xp, p2.vs, p2.mean, p2.se, p2.worst, p2.worse, t.chars))
        else
            print(string.format("%-13s %-17s %9.0f %+7.1f%% %+7.2f%% %7.2f %+6.1f%% %3d/%-2d %s  %s", config[1], "top zone 120 min", p2.xp, p2.vs, p2.mean, p2.se, p2.worst, p2.worse, t.chars, cost, v))
        end
    end
end
for ci, config in ipairs(CONFIGS) do -- joint plans: how often they beat the itinerary, and by how much
    local n, wins, gain, jw, sumJ, sumI = 0, 0, 0, 0, 0, 0
    for i in ipairs(CHARACTERS) do
        for si = 1, #SALTS do
            local r = results[ci][i] and results[ci][i][si]
            if r and r.jointXP and r.itinXP0 and r.itinXP0 > 0 then
                n, jw = n + 1, jw + r.jointWork
                sumJ, sumI = sumJ + r.jointXP, sumI + r.itinXP0
                if r.jointXP > r.itinXP0 then wins, gain = wins + 1, gain + pct(r.jointXP, r.itinXP0) end
            end
        end
    end
    if n > 0 then
        print(string.format("JOINT %-13s best joint plan beats the itinerary in %d of %d runs, by %+.1f%% on average when it does; all runs: joint %+.1f%% vs itinerary alone; joint work %.0fk per run",
            config[1], wins, n, wins > 0 and gain / wins or 0, pct(sumJ, sumI), jw / n / 1000))
    end
end
for ci, config in ipairs(CONFIGS) do -- two-zone comparison and the joint route's shape
    local n, two, cross, held, shareSum, n2, jx, ix, jpace, ipace, wins2, lastA, itLeave, nl = 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0
    for i in ipairs(CHARACTERS) do
        for si = 1, #SALTS do
            local r = results[ci][i] and results[ci][i][si]
            if r and r.jointSplit then
                n = n + 1
                local sp = r.jointSplit
                if sp.shareMin >= 0.10 and sp.cross >= 1 then two = two + 1 end
                cross, held, shareSum = cross + sp.cross, held + sp.held, shareSum + sp.shareMin
                if r.it2XP then
                    n2 = n2 + 1
                    jx, ix = jx + r.jointXP, ix + r.it2XP
                    jpace, ipace = jpace + r.jointPace, ipace + r.it2XP / ns_H
                    if r.jointXP > r.it2XP then wins2 = wins2 + 1 end
                    if r.jointLastA and r.it2Leave then lastA, itLeave, nl = lastA + r.jointLastA, itLeave + r.it2Leave, nl + 1 end
                end
            end
        end
    end
    if n > 0 then
        print(string.format("TWOZONE %-13s joint plans really two-zone (each map >=10%% of XP, >=1 crossing): %d of %d; mean crossings %.1f, mean minor-zone XP share %.0f%%, turn-ins held across the border %.1f per plan",
            config[1], two, n, cross / n, shareSum / n * 100, held / n))
        if n2 > 0 then
            print(string.format("TWOZONE %-13s vs forced two-zone itinerary (%d runs): XP in H joint %.0f vs itinerary %.0f (%+.1f%%), joint better in %d; pace per hour joint %.0f (best leave point, may run to 1.1 H) vs itinerary XP/H %.0f (%+.1f%%)",
                config[1], n2, jx / n2, ix / n2, pct(jx, ix), wins2, jpace / n2 * 3600, ipace / n2 * 3600, pct(jpace, ipace)))
        end
        if nl > 0 then
            print(string.format("TWOZONE %-13s where the joint route leaves the itinerary's first zone: last step there at %.0f s on average vs the itinerary's leave at %.0f s (%d runs with the same first zone)",
                config[1], lastA / nl, itLeave / nl, nl))
        end
    end
end
local nChars = totals[BASE] and totals[BASE].chars or #CHARACTERS
print(string.format("(%d characters x %d salts = %d pairs per config; CPU is the minimum over REPEAT=%d runs on a possibly shared machine: indicative only; measure for the verdict: %s)",
    nChars, #SALTS, nChars * #SALTS, REPEAT, MEASURE))
print("")
print("SECONDARY: zone scores (best XP/h over at least an hour, per zone, against the unsearched plan)")
print("")
print(string.format("%-13s %12s %12s %12s %12s %10s %9s %9s%s", "settings", "mean zone", "worst zone", "top zone", "CPU ms/char", "stall ms", "work k/ch", "ms/kwork",
    (#SALTS > 1 and "   (mean zone: standard error)" or "") .. (REFERENCE and "   gap closed" or "")))
local function meanZone(t, si) return t.n[si] > 0 and t.sum[si] / t.n[si] or 0 end
local function overall(t)
    local per = {}
    for si = 1, #SALTS do per[si] = meanZone(t, si) end
    return mean(per), sem(per)
end
for ci, config in ipairs(CONFIGS) do
    local t = totals[ci]
    if t then
        local mz, se = overall(t)
        local tops = {}
        for si = 1, #SALTS do tops[si] = t.top[si] / t.chars end
        local ratio = t.work > 0 and t.ms / (t.work / 1000) or 0
        local line = string.format("%-13s %+11.1f%% %+11.1f%% %+11.1f%% %12.0f %10.1f %9.0f %9.2f", config[1], mz, t.worst, mean(tops),
            t.ms / t.chars, t.longest, t.work / t.chars / 1000, ratio)
        if se then line = line .. string.format("   +-%.2f", se) end
        if REFERENCE and totals[BASE] then
            local b, r = overall(totals[BASE]), overall(totals[REFERENCE])
            if ci ~= 1 and r ~= b then line = line .. string.format("   %+.0f%%", (mz - b) / (r - b) * 100) end
        end
        print(line)
    end
end

if #BUDGETS > 0 then
    print("")
    print("Per-zone search budget as a multiple of base's search work: mean zone % vs old (worst zone % in parentheses)")
    local line = string.format("%-13s", "settings")
    for _, mult in ipairs(BUDGETS) do line = line .. string.format(" %17s", "x" .. mult) end
    print(line)
    for ci = 2, #CONFIGS do
        line = string.format("%-13s", CONFIGS[ci][1])
        for bi in ipairs(BUDGETS) do
            local perSalt, worst = {}, 1e9
            for si = 1, #SALTS do
                local sum, n = 0, 0
                for i in ipairs(CHARACTERS) do
                    local res = budgeted[ci][bi][i] and budgeted[ci][bi][i][si]
                    if res then
                        local s, k, _, w = compare(results[1][i][1], res)
                        sum, n, worst = sum + s, n + k, math.min(worst, w)
                    end
                end
                perSalt[si] = n > 0 and sum / n or 0
            end
            line = line .. string.format(" %+8.1f%% (%+5.1f%%)", mean(perSalt), worst)
        end
        print(line)
    end
end

if os.getenv("VERBOSE") then
    print("per character, XP 60 / 120 / itinerary (mean over salts)")
    for i, char in ipairs(CHARACTERS) do
        for ci, config in ipairs(CONFIGS) do
            if results[ci][i] then
                print(string.format("  %-22s %-13s %8.0f %8.0f %8.0f", char[1] .. " " .. char[8]:sub(1, 16), config[1],
                    perChar(ci, "xp60")[i], perChar(ci, "xp120")[i], perChar(ci, "itinXP")[i]))
            end
        end
    end
end
