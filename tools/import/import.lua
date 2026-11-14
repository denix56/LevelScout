-- tools/import/import.lua
--
-- Builds ForeverLeveling/data/*.lua from two required sources:
--   QuestieDB  (GPL-3.0)  quests, NPC/object spawns, drop sources and rates, prerequisites, XP,
--                         with QuestieDB's own faction/class corrections applied by its own code
--   ForeverDB  (GPL-3.0 + attribution, includes CMaNGOS classic-db GPL-3.0)
--                         objective counts, Forever-observed quest/objective locations, measured
--                         drop rates and XP, pace (seconds per kill/item/object), travel, zones
--
-- Usage (from the repo root):
--   .tools/bin/lua5.1 tools/import/import.lua --questiedb <dir> --foreverdb <dir> [--out ForeverLeveling/data]
--
-- Optional, for personal local builds only:
--   --wowhead local/wowhead   fill objective counts that neither source has from the Wowhead
--                             tooltip scrape (tools/scrape/). The output is then marked
--                             localOnly and must not be distributed.
--
-- Every value records its source where it matters (count source, XP source, rate source).
-- The run fails loudly when either source does not have the shape this script expects.

local here = (arg and arg[0] or ""):match("^(.*)/[^/]+$") or "."
local function module(name) return assert(loadfile(here .. "/" .. name .. ".lua"))(here) end
local QuestieDBLoader = module("questiedb")
local ForeverDBLoader = module("foreverdb")
local Writer = module("writer")
local Merge = module("merge")

local args = { out = "ForeverLeveling/data",
    questiedb = "/Applications/World of Warcraft/_forever_/Interface/AddOns/QuestieDB",
    foreverdb = "/Applications/World of Warcraft/_forever_/Interface/AddOns/ForeverDB" }
do
    local i = 1
    while arg[i] do
        local key = arg[i]:match("^%-%-(.+)$")
        if not key or not arg[i + 1] then error("usage: import.lua --questiedb DIR --foreverdb DIR [--out DIR] [--wowhead DIR]", 0) end
        args[key] = arg[i + 1]
        i = i + 2
    end
end

local t0 = os.clock()
local function log(fmt, ...) io.stderr:write(string.format("[%5.1fs] " .. fmt .. "\n", os.clock() - t0, ...)) end

log("loading QuestieDB from %s", args.questiedb)
local L, _, state = QuestieDBLoader.Load(args.questiedb, "Alliance", "WARRIOR")
local ok, msg = L.RequireContract(4)
if not ok then error("QuestieDB: " .. tostring(msg), 0) end

log("loading ForeverDB from %s", args.foreverdb)
local F, finfo = ForeverDBLoader.Load(args.foreverdb)
if #finfo.failed > 0 then error("ForeverDB data files failed to load:\n  " .. table.concat(finfo.failed, "\n  "), 0) end

local qdbVersion = state.metadata.QuestieDB.Version
-- The client build ForeverDB's data was made for (first line of every ForeverDB data file).
local build
do
    local f = assert(io.open(args.foreverdb .. "/Data/QuestXP.lua", "rb"))
    build = (f:read("*l") or ""):match("build (%d+%.%d+%.%d+%.%d+)")
    f:close()
    if not build then error("ForeverDB: cannot read the client build from Data/QuestXP.lua", 0) end
end

local wowheadCounts, wowheadInfo
if args.wowhead then
    local path = args.wowhead .. "/quest_counts.tsv"
    log("loading Wowhead counts from %s (local build; do not distribute the output)", path)
    local n
    wowheadCounts, n = Merge.ReadWowheadCounts(path)
    local f = io.open(args.wowhead .. "/scraped.txt", "rb")
    wowheadInfo = string.format("tooltips %s, %d quests", f and (f:read("*l") or "?") or "?", n)
    if f then f:close() end
end

local model, report = Merge.Build(L, state, F, { log = log, wowheadCounts = wowheadCounts })
model.meta = {
    build = build,
    generated = os.date("!%Y-%m-%d"),
    -- ForeverDBData is ForeverDB's daily data version (Data/Meta.lua), which changes more often than
    -- the addon version; tools/update.sh compares it with the site's manifest.
    sources = { QuestieDB = qdbVersion, QuestieDBContract = L.contractVersion, ForeverDB = finfo.version,
        ForeverDBData = type(F.meta) == "table" and F.meta.version or nil },
    counts = report.counts,
}
if wowheadCounts then
    model.meta.sources.Wowhead = wowheadInfo
    model.meta.localOnly = true -- contains Wowhead data: personal use only, never distribute
end

log("writing %s", args.out)
local files = Writer.Write(args.out, model)
for _, f in ipairs(files) do log("  %s  %d KB", f.name, math.floor(f.bytes / 1024 + 0.5)) end

local reportPath = here .. "/last_report.txt"
local rf = assert(io.open(reportPath, "w"))
rf:write(Merge.FormatReport(report, model.meta))
rf:close()
io.stdout:write(Merge.FormatReport(report, model.meta))
log("done; report in %s", reportPath)
