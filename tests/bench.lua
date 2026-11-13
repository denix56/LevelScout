-- tests/bench.lua: how good are the planner's routes, and what do they cost to compute?
-- Plans a fixed set of imagined characters on the real data with several planner settings and
-- compares what each route is worth (XP per hour, leaving at the best moment).
-- Usage (from the repo root):
--   .tools/bin/lua5.1 tests/bench.lua            compare the settings below
--   REF=4000 .tools/bin/lua5.1 tests/bench.lua   also run a long search as the reference
--   VERBOSE=1 ...                                one line per zone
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

-- name, settings on ns.Planner
local CONFIGS = {
    { "old", { SEARCH_ITERATIONS = 0, EXACT_WINDOW = 0 } },
    { "search", { EXACT_WINDOW = 0 } },
    { "search+exact", {} },
    { "today's level", { LEVELS_AHEAD = 0 } }, -- as above, but valued without level-ups (scores are not comparable: see CPU)
}
if os.getenv("ROUNDS") then -- compare search lengths: ROUNDS="40 250"
    for n in os.getenv("ROUNDS"):gmatch("%d+") do
        CONFIGS[#CONFIGS + 1] = { "search " .. n, { SEARCH_ITERATIONS = tonumber(n) } }
    end
end
if os.getenv("REF") then
    CONFIGS[#CONFIGS + 1] = { "reference", { SEARCH_ITERATIONS = tonumber(os.getenv("REF")) } }
end
local only = os.getenv("ONLY") and tonumber(os.getenv("ONLY"))

local function run(char, settings)
    M.reset(); M.install()
    local ns = H.loadAddon()
    local level, faction, class, race, map, x, y = unpack(char)
    ns.Data.Init({ faction = faction, class = class, clientBuild = ns.data.meta.build })
    ns.Data.BuildIndex()
    for k, v in pairs(settings) do ns.Planner[k] = v end
    local completed = {}
    for id in pairs(ns.data.quests) do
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
    local t0 = os.clock()
    last = t0
    local ranked = ns.Zones.Rank(ns.Zones.Context(state))
    local out = { ms = (os.clock() - t0) * 1000, longest = longest * 1000, zones = {}, order = {} }
    for _, z in ipairs(ranked) do
        out.zones[z.map] = { score = z.plan.score, full = z.plan.fullRate, quests = z.plan.quests, steps = #z.plan.steps }
        out.order[#out.order + 1] = z.map
    end
    return out
end

local results = {}
for ci, config in ipairs(CONFIGS) do
    results[ci] = {}
    for i, char in ipairs(CHARACTERS) do
        if not only or only == i then results[ci][i] = run(char, config[2]) end
    end
end

local function pct(a, b) return b > 0 and (a / b - 1) * 100 or 0 end
print(string.format("%-28s %-13s %8s %8s %8s %9s %9s %8s", "character", "settings", "best", "mean", "worst", "top zone", "CPU ms", "stall ms"))
local totals = {}
for i, char in ipairs(CHARACTERS) do
    local base = results[1][i]
    for ci, config in ipairs(CONFIGS) do
        local res = base and results[ci][i]
        if res then
            -- per zone: this setting's score against the first setting's
            local sum, n, best, worst = 0, 0, -1e9, 1e9
            for map, z in pairs(base.zones) do
                local mine = res.zones[map]
                if mine and z.score > 0 then
                    local d = pct(mine.score, z.score)
                    sum, n, best, worst = sum + d, n + 1, math.max(best, d), math.min(worst, d)
                    if os.getenv("VERBOSE") then
                        print(string.format("    map %5d  %-13s %7.0f XP/h (%+5.1f%%)  whole route %7.0f XP/h  %2d quests %3d steps",
                            map, config[1], mine.score, d, mine.full, mine.quests, mine.steps))
                    end
                end
            end
            local top = pct(res.zones[res.order[1]] and res.zones[res.order[1]].score or 0, base.zones[base.order[1]] and base.zones[base.order[1]].score or 0)
            print(string.format("%-28s %-13s %+7.1f%% %+7.1f%% %+7.1f%% %+8.1f%% %9.0f %8.1f",
                ci == 1 and (char[1] .. " " .. char[8]) or "", config[1], best, n > 0 and sum / n or 0, worst, top, res.ms, res.longest))
            local t = totals[ci] or { sum = 0, n = 0, top = 0, chars = 0, ms = 0, longest = 0, worst = 1e9 }
            totals[ci] = t
            t.sum, t.n, t.top, t.chars, t.ms = t.sum + sum, t.n + n, t.top + top, t.chars + 1, t.ms + res.ms
            t.longest, t.worst = math.max(t.longest, res.longest), math.min(t.worst, worst)
        end
    end
end
print("")
print(string.format("%-13s %12s %12s %12s %12s %10s", "settings", "mean zone", "worst zone", "top zone", "CPU ms/char", "stall ms"))
for ci, config in ipairs(CONFIGS) do
    local t = totals[ci]
    if t then
        print(string.format("%-13s %+11.1f%% %+11.1f%% %+11.1f%% %12.0f %10.1f", config[1], t.n > 0 and t.sum / t.n or 0, t.worst,
            t.top / t.chars, t.ms / t.chars, t.longest))
    end
end
