-- tools/import/import.lua
--
-- Builds LevelScout/data/*.lua, the baked ForeverDB layer, from one source:
--   ForeverDB  (GPL-3.0 + attribution, includes CMaNGOS classic-db GPL-3.0)
--              Forever quest titles and levels, CMaNGOS objective counts and prerequisites,
--              Forever-observed quest/objective locations, measured drop rates and XP, NPC
--              levels, pace (seconds per kill/item/object), travel, zones, dungeons
--
-- QuestieDB is not read here. The addon requires the QuestieDB addon and reads quests, NPCs,
-- objects, items and its support tables from it at runtime (LevelScout/adapters/Merge.lua),
-- with QuestieDB's corrections for the logged-in character.
--
-- Usage (from the repo root):
--   .tools/bin/lua5.1 tools/import/import.lua --foreverdb <dir> [--out LevelScout/data]
--   .tools/bin/lua5.1 tools/import/import.lua --only roads --foreverdb <dir> [--out LevelScout/data]
-- The second makes only the walk graph (Roads_<continent>.lua) from the Data/Routes_*.lua files of
-- the folder, which needs nothing else of ForeverDB: not its TOC, not its quest data. The build in
-- the files' credit line is then the one the Routes files say they are for.
--
-- The run fails loudly when ForeverDB does not have the shape this script expects.

local here = (arg and arg[0] or ""):match("^(.*)/[^/]+$") or "."
local function module(name) return assert(loadfile(here .. "/" .. name .. ".lua"))(here) end
local ForeverDBLoader = module("foreverdb")
local Writer = module("writer")
local Layer = module("layer")
local RoadsBuild = module("roads")

local args = { out = "LevelScout/data", foreverdb = "local/sources/ForeverDB" }
do
    local i = 1
    while arg[i] do
        local key = arg[i]:match("^%-%-(.+)$")
        if not key or not arg[i + 1] or (key ~= "foreverdb" and key ~= "out" and key ~= "only") or (key == "only" and arg[i + 1] ~= "roads") then
            error("usage: import.lua [--only roads] --foreverdb DIR [--out DIR]", 0)
        end
        args[key] = arg[i + 1]
        i = i + 2
    end
end

local t0 = os.clock()
local function log(fmt, ...) io.stderr:write(string.format("[%5.1fs] " .. fmt .. "\n", os.clock() - t0, ...)) end

if args.only == "roads" then
    log("loading the walk graphs from %s", args.foreverdb)
    local F, finfo = ForeverDBLoader.Load(args.foreverdb, nil, "^Data/Routes_")
    if #finfo.failed > 0 then error("ForeverDB data files failed to load:\n  " .. table.concat(finfo.failed, "\n  "), 0) end
    if #finfo.loaded == 0 then error("no Data/Routes_*.lua in " .. args.foreverdb, 0) end
    -- the client build the routes are for: the first line of a Routes file (ForeverDB's data files all carry it)
    local f = assert(io.open(args.foreverdb .. "/" .. finfo.loaded[1], "rb"))
    local build = (f:read("*l") or ""):match("build (%d+%.%d+%.%d+%.%d+)")
    f:close()
    if not build then error("ForeverDB: cannot read the client build from " .. finfo.loaded[1], 0) end
    log("building the walk graphs (build %s)", build)
    local records, counts = RoadsBuild.Build(F.routeData)
    local names = {}
    for name in pairs(counts) do names[#names + 1] = name end
    table.sort(names)
    for _, name in ipairs(names) do log("  %s: %d", name, counts[name]) end
    local files = Writer.WriteRoads(args.out, { build = build, generated = os.date("!%Y-%m-%d") }, records)
    for _, file in ipairs(files) do log("  %s  %d KB", file.name, math.floor(file.bytes / 1024 + 0.5)) end
    log("done")
    return
end

log("loading ForeverDB from %s", args.foreverdb)
local F, finfo = ForeverDBLoader.Load(args.foreverdb)
if #finfo.failed > 0 then error("ForeverDB data files failed to load:\n  " .. table.concat(finfo.failed, "\n  "), 0) end

-- The client build ForeverDB's data was made for (first line of every ForeverDB data file).
local build
do
    local f = assert(io.open(args.foreverdb .. "/Data/QuestXP.lua", "rb"))
    build = (f:read("*l") or ""):match("build (%d+%.%d+%.%d+%.%d+)")
    f:close()
    if not build then error("ForeverDB: cannot read the client build from Data/QuestXP.lua", 0) end
end

log("building the ForeverDB layer")
local model, report = Layer.Build(F)
-- the walk graphs (ForeverDB's routes, the terrain as a graph): data/Roads_<continent>.lua
log("building the walk graphs")
local roadRecords, roadCounts = RoadsBuild.Build(F.routeData)
model.roads = roadRecords
for name, count in pairs(roadCounts) do report.counts[name] = count end
model.meta = {
    build = build,
    generated = os.date("!%Y-%m-%d"),
    -- ForeverDBData is ForeverDB's daily data version (Data/Meta.lua), which changes more often than
    -- the addon version; tools/update.sh compares it with the site's manifest.
    sources = { ForeverDB = finfo.version, ForeverDBData = type(F.meta) == "table" and F.meta.version or nil },
    -- The QuestieDB contract the runtime merge is written against (adapters/Merge.lua).
    requires = { QuestieDBContract = 4 },
    counts = report.counts,
}

log("writing %s", args.out)
local files = Writer.Write(args.out, model)
for _, f in ipairs(files) do log("  %s  %d KB", f.name, math.floor(f.bytes / 1024 + 0.5)) end

local reportPath = here .. "/last_report.txt"
local rf = assert(io.open(reportPath, "w"))
rf:write(Layer.FormatReport(report, model.meta))
rf:close()
io.stdout:write(Layer.FormatReport(report, model.meta))
log("done; report in %s", reportPath)
