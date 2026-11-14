-- tools/import/merge.lua
--
-- Merges QuestieDB (through its own LibQuestieDB API, corrections applied) and ForeverDB's data
-- tables into ForeverLeveling's compact model. Field priorities are documented in docs/data-format.md.

local M = {}

local floor, concat, insert, sort = math.floor, table.concat, table.insert, table.sort

---------------------------------------------------------------------------------------------
-- Small helpers
---------------------------------------------------------------------------------------------

local function list(t) return type(t) == "table" and t or {} end

local function split(s, sep)
    local out, start = {}, 1
    if s == nil then return out end
    while true do
        local a = s:find(sep, start, true)
        if not a then out[#out + 1] = s:sub(start); return out end
        out[#out + 1] = s:sub(start, a - 1)
        start = a + #sep
    end
end

local function numbers(s)
    local out = {}
    for n in tostring(s or ""):gmatch("%d+") do out[#out + 1] = tonumber(n) end
    return out
end

local function words(s)
    local out = {}
    for w in tostring(s or ""):gmatch("%S+") do out[#out + 1] = w end
    return out
end

local function nz(v) if v == nil or v == 0 or v == "" then return nil end return v end

--- a & b for non-negative integers up to 2^53 (race masks use bits above 32).
local function band(a, b)
    local result, bit = 0, 1
    a, b = a or 0, b or 0
    while a > 0 and b > 0 do
        if a % 2 == 1 and b % 2 == 1 then result = result + bit end
        a, b, bit = floor(a / 2), floor(b / 2), bit * 2
    end
    return result
end
M.band = band

local function hasFlag(v, flag) return v ~= nil and v % (2 * flag) >= flag end

local function joinIds(ids)
    local out = {}
    for _, id in ipairs(ids or {}) do out[#out + 1] = tostring(id) end
    return concat(out, ",")
end

local function uniqueSorted(ids)
    local seen, out = {}, {}
    for _, id in ipairs(ids) do
        if id and not seen[id] then seen[id] = true; out[#out + 1] = id end
    end
    sort(out)
    return out
end

local function clean(s)
    if s == nil then return "" end
    return (tostring(s):gsub("|", "/"):gsub("[\r\n]+", " "))
end

---------------------------------------------------------------------------------------------
-- Map spots: base-36 of uiMap * 1e6 + x10 * 1e3 + y10 (the same packing ForeverDB uses)
---------------------------------------------------------------------------------------------

local DIGITS = "0123456789abcdefghijklmnopqrstuvwxyz"

local function base36(n)
    if n == 0 then return "0" end
    local out = {}
    while n > 0 do
        local d = n % 36
        insert(out, 1, DIGITS:sub(d + 1, d + 1))
        n = floor(n / 36)
    end
    return concat(out)
end

function M.Spot(map, x, y)
    local xi = math.min(999, math.max(0, floor(x * 10 + 0.5)))
    local yi = math.min(999, math.max(0, floor(y * 10 + 0.5)))
    return base36(map * 1e6 + xi * 1e3 + yi)
end

function M.DecodeSpot(token)
    local n = tonumber(token, 36)
    if not n then return nil end
    local map = floor(n / 1e6)
    local r = n % 1e6
    return map, floor(r / 1e3) / 10, (r % 1e3) / 10
end

local function addSpots(set, order, tokens)
    for _, t in ipairs(tokens) do
        if not set[t] then set[t] = true; order[#order + 1] = t end
    end
end

---------------------------------------------------------------------------------------------
-- Source parsing
---------------------------------------------------------------------------------------------

local function loadDataString(s)
    if type(s) ~= "string" then return {} end
    local chunk = assert(loadstring(s))
    setfenv(chunk, {})
    return chunk() or {}
end

-- ForeverDB records (field lists in each file's legend).
local QC = { title = 1, level = 2, min = 3, side = 4, classes = 5, races = 6, needsAll = 7, needsOne = 8,
    excl = 9, starts = 10, ends = 11, objectives = 12, skill = 13, flags = 14 }
local QF = { title = 1, level = 2, min = 3, text = 4, starts = 5, ends = 6, seen = 7, new = 8, prev = 9,
    lowest = 10, side = 11 }
local QG = { zone = 1, text = 2, objectives = 3, groupSize = 16 }

local function record(s) return s and split(s, "|") or nil end

-- "c6:10;i782:8;o176245:1;a178;c123:5:44,55" -> { {k, id, count, credit = {...}}, ... }
function M.ParseClassicObjectives(s)
    local out = {}
    for part in tostring(s or ""):gmatch("[^;]+") do
        local k, id, rest = part:match("^([cioa])(%d+):?(.*)$")
        if k then
            local count, credit = rest:match("^(%d*):?(.*)$")
            out[#out + 1] = { k = (k == "a") and "e" or k, id = tonumber(id), count = tonumber(count),
                credit = numbers(credit), area = (k == "a") and tonumber(id) or nil }
        end
    end
    return out
end

-- "c:8,i:5,o:3" -> { {k = "c", count = 8}, ... }; "" -> {}
function M.ParseCapturedObjectives(s)
    local out = {}
    for k, n in tostring(s or ""):gmatch("(%a):(%d+)") do out[#out + 1] = { k = k, count = tonumber(n) } end
    return out
end

local CAPTURE_KIND = { c = "c", i = "i", o = "o", e = "e", s = "x", r = "x", x = "x" }

--- Reads the Wowhead requirement export (tools/scrape/wowhead_tooltips.py):
--- one line per requirement, "questId<TAB>count<TAB>name", in the quest's own order.
--- Returns { [questId] = { {name, count}, ... } } and the number of quests.
function M.ReadWowheadCounts(path)
    local f, err = io.open(path, "rb")
    if not f then error("Wowhead: cannot open " .. path .. " (" .. tostring(err) .. "); run tools/scrape/wowhead_tooltips.py", 0) end
    local out, n = {}, 0
    for line in f:lines() do
        local id, count, name = line:match("^(%d+)\t(%d+)\t(.+)$")
        if id then
            id = tonumber(id)
            if not out[id] then out[id] = {}; n = n + 1 end
            out[id][#out[id] + 1] = { name = name, count = tonumber(count) }
        end
    end
    f:close()
    if n == 0 then error("Wowhead: no requirement lines in " .. path .. " (format changed?)", 0) end
    return out, n
end

local function nameKey(s) return (tostring(s or ""):lower():gsub("[^%w]+", "")) end

--- Fills objectives that still have no count from Wowhead's requirement list.
--- A requirement is matched to an objective by name (the name of any NPC, object or item the
--- objective lists). When exactly one objective and one requirement are left over, they are paired.
--- `nameOf(kind, id)` returns the entity's name. Returns the number of counts filled.
function M.MatchWowheadCounts(objs, reqs, nameOf)
    local used, filled = {}, 0
    local open = {}
    for _, ob in ipairs(objs) do
        if not ob.count and (ob.k == "c" or ob.k == "o" or ob.k == "i") then
            local hit
            for ri, r in ipairs(reqs) do
                if not used[ri] then
                    local want = nameKey(r.name)
                    for _, id in ipairs(ob.ids) do
                        if want ~= "" and nameKey(nameOf(ob.k, id)) == want then hit = ri; break end
                    end
                    if hit then break end
                end
            end
            if hit then
                used[hit] = true
                ob.count, ob.src = reqs[hit].count, "W"
                filled = filled + 1
            else
                open[#open + 1] = ob
            end
        end
    end
    local left = {}
    for ri in ipairs(reqs) do if not used[ri] then left[#left + 1] = ri end end
    if #open == 1 and #left == 1 then
        open[1].count, open[1].src = reqs[left[1]].count, "W"
        filled = filled + 1
    end
    return filled
end

--- Typical XP of quests like this one, for quests whose XP no source has recorded.
--- Groups the quests with known XP by level and kind and takes the median and quartiles:
---   d = dungeon or raid quest, o = has objectives, t = no objectives (talk-to, delivery)
--- A level with fewer than MIN_SAMPLES quests borrows from neighbouring levels (up to 5 away).
--- Returns { [kind] = { [level] = { median, lowerQuartile, upperQuartile } } }.
local XP_MIN_SAMPLES, XP_WINDOWS = 5, { 0, 1, 2, 3, 5 }
function M.XpKind(flags, objectives)
    if flags:find("d", 1, true) or flags:find("r", 1, true) then return "d" end
    return objectives ~= "" and "o" or "t"
end
function M.XpLevel(level, minLevel)
    local l = (level and level > 0) and level or (minLevel or 0)
    return math.max(1, math.min(60, l))
end
function M.XpEstimates(quests)
    local byKind = { d = {}, o = {}, t = {} }
    for _, rec in pairs(quests) do
        local f = split(rec, "|")
        local xp = tonumber(f[11])
        if xp and xp > 0 then
            local level = M.XpLevel(tonumber(f[2]), tonumber(f[3]))
            local t = byKind[M.XpKind(f[10], f[15])]
            t[level] = t[level] or {}
            t[level][#t[level] + 1] = xp
        end
    end
    local out = {}
    for kind, byLevel in pairs(byKind) do
        out[kind] = {}
        for level = 1, 60 do
            for _, w in ipairs(XP_WINDOWS) do
                local v = {}
                for l = level - w, level + w do
                    for _, xp in ipairs(byLevel[l] or {}) do v[#v + 1] = xp end
                end
                if #v >= XP_MIN_SAMPLES then
                    sort(v)
                    local function q(p) return v[math.max(1, math.min(#v, floor(p * (#v - 1) + 1.5)))] end
                    out[kind][level] = { q(0.5), q(0.25), q(0.75) }
                    break
                end
            end
        end
    end
    return out
end

---------------------------------------------------------------------------------------------
-- Build
---------------------------------------------------------------------------------------------

function M.Build(L, state, F, opts)
    local log = opts.log or function() end
    local report = { excluded = {}, counts = {}, notes = {} }
    local function count(key, n) report.counts[key] = (report.counts[key] or 0) + (n or 1) end
    local wowheadCounts = opts.wowheadCounts -- optional, local builds only (see docs/data-format.md)
    local wowheadFilled = {}                 -- [questId] = counts filled (base pass)

    -- Required ForeverDB tables: fail loudly if the format changed.
    for _, name in ipairs({ "qcQuests", "qfQuests", "qcNpc", "qcObj", "qcItem", "qcGone", "qcExcl", "qfPoi",
        "qfSeen", "qfNpcSpots", "qfNpcNames", "qfItems", "qfArea", "qobj", "qxp", "qdrop", "pace", "npcLv",
        "travelData", "zoneData", "qgQuests", "qgS" }) do
        if type(F[name]) ~= "table" then error("ForeverDB: table ns." .. name .. " is missing (format changed?)", 0) end
    end
    if type(F.qxp.q) ~= "table" or type(F.qxp.curve) ~= "table" then error("ForeverDB: ns.qxp.q/curve missing", 0) end

    local E = L.Enum
    local Z = L.Support.Get("ZoneDB").private
    local a2u = loadDataString(Z.areaIdToUiMapId)
    for k, v in pairs(loadDataString(Z.areaIdToUiMapIdOverride)) do a2u[k] = v end
    local parent = loadDataString(Z.subZoneToParentZone)
    for k, v in pairs(loadDataString(Z.subZoneToParentZoneOverride)) do parent[k] = v end
    local dungeons = {}
    for areaId, entry in pairs(Z.dungeons) do
        dungeons[areaId] = true
        for _, alt in ipairs(list(entry[2])) do dungeons[alt] = true end
    end
    local xpdb = L.Support.Get("QuestXP").db
    local dropSupport = L.Support.Get("QuestieClassicItemDrops")
    local wowhead = loadDataString(dropSupport.wowheadData)
    local cmangos = loadDataString(dropSupport.cmangosData)
    local dropCorr = L.Support.Get("QuestieItemDropCorrections").Era or {}
    local DK = E.dropCorrectionKeys or {}
    local raceA, raceH = E.factionRaceMasks.Alliance, E.factionRaceMasks.Horde
    local NF = E.npcFlags
    local SERVICE = { NF.INNKEEPER, NF.FLIGHT_MASTER, NF.REPAIR, NF.TRAINER, NF.VENDOR }
    local eventSorts = {}
    for name, v in pairs(E.sortKeys) do
        if name:match("FESTIV") or name:match("SEASONAL") or name:match("DARKMOON") or name:match("HALLOW")
            or name:match("LUNAR") or name:match("MIDSUMMER") or name:match("WINTER_VEIL") or name:match("CHILDREN")
            or name:match("LOVE_IS") or name:match("NOBLEGARDEN") or name:match("BREWFEST") or name:match("HARVEST")
            or name:match("PILGRIM") or name:match("INVASION") or name:match("AHN_QIRAJ_WAR") then
            eventSorts[v] = true
        end
    end

    local function uiMapOf(areaId)
        if not areaId or areaId <= 0 then return nil end
        return a2u[areaId] or (parent[areaId] and a2u[parent[areaId]]) or nil
    end

    local function spawnsToTokens(spawns)
        local out = {}
        for areaId, points in pairs(list(spawns)) do
            local map = uiMapOf(areaId)
            if map then
                for _, p in ipairs(list(points)) do
                    if type(p[1]) == "number" and type(p[2]) == "number" and p[1] >= 0 then
                        out[#out + 1] = M.Spot(map, p[1], p[2])
                    end
                end
            else
                count("spawn zones without a map")
            end
        end
        return out
    end

    local QK = { "name", "startedBy", "finishedBy", "requiredLevel", "questLevel", "requiredRaces",
        "requiredClasses", "objectivesText", "triggerEnd", "objectives", "sourceItemId", "preQuestGroup",
        "preQuestSingle", "exclusiveTo", "zoneOrSort", "requiredSkill", "requiredMinRep", "requiredMaxRep",
        "nextQuestInChain", "questFlags", "specialFlags", "parentQuest", "breadcrumbForQuestId", "requiredMaxLevel" }
    local function qdbQuest(id)
        local packed = L.Quest.GetAll(id, QK)
        if not packed then return nil end
        local r = {}
        for i, k in ipairs(QK) do r[k] = packed[i] end
        return r
    end

    -- Referenced entities (filled while quests are built).
    local refNpc, refObj, refItem = {}, {}, {}

    -------------------------------------------------------------------------------- quests
    local qdbIds = L.Quest.GetAllIds()
    local universe = {}
    for _, id in ipairs(qdbIds) do universe[id] = "q" end
    for id in pairs(F.qcQuests) do universe[id] = universe[id] or "f" end
    for id in pairs(F.qfQuests) do universe[id] = universe[id] or "f" end

    local function exclusionReason(id)
        if F.qcGone[id] then return "ForeverDB: classic quest players have never been offered in Forever" end
        if id < 10000 and universe[id] == "q" and not F.qcQuests[id] and not F.qfQuests[id] then
            return "not in the Forever client (absent from ForeverDB's client-filtered classic table)"
        end
    end

    local function giversString(qdbGivers, fdbSpec)
        local parts = {}
        local g = list(qdbGivers)
        for _, n in ipairs(list(g[1])) do parts[#parts + 1] = "n" .. n; refNpc[n] = true end
        for _, o in ipairs(list(g[2])) do parts[#parts + 1] = "o" .. o; refObj[o] = true end
        for _, i in ipairs(list(g[3])) do parts[#parts + 1] = "i" .. i; refItem[i] = true end
        if #parts == 0 and fdbSpec then
            for _, w in ipairs(words(fdbSpec)) do
                local k, id = w:match("^([noi])(%d+)$")
                if k then
                    parts[#parts + 1] = w
                    id = tonumber(id)
                    if k == "n" then refNpc[id] = true elseif k == "o" then refObj[id] = true else refItem[id] = true end
                end
            end
        end
        return concat(parts, " ")
    end

    local function qdbObjectives(id, o, trigger)
        local out = {}
        local first = L.ObjectiveFirst or {}
        local function add(e, set)
            if type(set) == "table" and set[id] then insert(out, 1, e) else out[#out + 1] = e end
        end
        o = list(o)
        for _, e in ipairs(list(o[1])) do add({ k = "c", ids = { e[1] } }) end
        for _, e in ipairs(list(o[2])) do add({ k = "o", ids = { e[1] } }, first.objectObjectiveFirst) end
        for _, e in ipairs(list(o[3])) do add({ k = "i", ids = { e[1] } }, first.itemObjectiveFirst) end
        if type(o[4]) == "table" then add({ k = "r", ids = { o[4][1] }, count = o[4][2], src = "Q" }) end
        for _, e in ipairs(list(o[5])) do
            local ids = {}
            for _, n in ipairs(list(e[1])) do ids[#ids + 1] = n end
            if #ids == 0 and e[2] then ids[1] = e[2] end
            add({ k = "c", ids = ids, root = e[2] }, first.killCreditObjectiveFirst)
        end
        for _, e in ipairs(list(o[6])) do add({ k = "x", ids = { e[1] }, item = e[3] }, first.spellObjectiveFirst) end
        if type(trigger) == "table" then
            add({ k = "e", ids = {}, count = 1, src = "Q", spawns = trigger[2] }, first.eventObjectiveFirst)
        end
        return out
    end

    local function matchClassicCounts(objs, classic)
        local used = {}
        for _, ob in ipairs(objs) do
            if not ob.count then
                for ci, c in ipairs(classic) do
                    if not used[ci] and c.k == ob.k then
                        local hit = false
                        if ob.k == "e" then hit = true
                        else
                            for _, id in ipairs(ob.ids) do
                                if id == c.id then hit = true end
                                for _, cr in ipairs(c.credit) do if cr == id then hit = true end end
                            end
                            if ob.root and ob.root == c.id then hit = true end
                        end
                        if hit then
                            used[ci] = true
                            ob.count, ob.src = c.count or 1, "C"
                            if c.area then ob.area = c.area end
                            break
                        end
                    end
                end
            end
        end
    end

    local function matchCapturedCounts(objs, captured)
        local used = {}
        for _, ob in ipairs(objs) do
            if not ob.count then
                local want = CAPTURE_KIND[ob.k] or ob.k
                for ci, c in ipairs(captured) do
                    if not used[ci] and (CAPTURE_KIND[c.k] or c.k) == want then
                        used[ci] = true
                        ob.count, ob.src = c.count, "F"
                        break
                    end
                end
            end
        end
    end

    local function objectivesString(objs)
        local parts = {}
        for _, ob in ipairs(objs) do
            parts[#parts + 1] = ob.k .. joinIds(ob.ids) .. ":" .. (ob.count and tostring(ob.count) or "")
                .. ":" .. (ob.src or "")
        end
        return concat(parts, ";")
    end

    local function sideOf(races, fallback)
        if races and races > 0 then
            local a, h = band(races, raceA) > 0, band(races, raceH) > 0
            if a and not h then return "a" end
            if h and not a then return "h" end
            return ""
        end
        if fallback == "a" or fallback == "h" then return fallback end
        return ""
    end

    local function mergeTokenField(...)
        local set, order = {}, {}
        for i = 1, select("#", ...) do
            local s = select(i, ...)
            if type(s) == "string" then addSpots(set, order, words(s)) end
        end
        return order
    end

    local questText, questSpots = {}, {}

    -- Where ForeverDB saw a quest start: fallback zone for quests QuestieDB has no zone for.
    local startMap = {}
    for _, byMap in ipairs({ F.qcByMap, F.qfByMap }) do
        for map, ids in pairs(byMap or {}) do
            for _, qid in ipairs(numbers(ids)) do startMap[qid] = startMap[qid] or map end
        end
    end

    -- Names for matching Wowhead requirement lines to objectives.
    local function entityName(kind, id)
        if kind == "c" then
            return F.qfNpcNames[id] or (L.Npc.Exists(id) and L.Npc.Get(id, "name"))
                or (F.qcNpc[id] and split(F.qcNpc[id], "|")[1]) or nil
        elseif kind == "o" then
            return (L.Object.Exists(id) and L.Object.Get(id, "name")) or (F.qcObj[id] and split(F.qcObj[id], "|")[1]) or nil
        elseif kind == "i" then
            return (type(F.qfItems[id]) == "string" and F.qfItems[id]) or (L.Item.Exists(id) and L.Item.Get(id, "name")) or nil
        end
    end

    local function buildQuest(id)
        local q = universe[id] == "q" and qdbQuest(id) or nil
        local qc, qf = record(F.qcQuests[id]), record(F.qfQuests[id])
        local qg = record(F.qgQuests[id])
        local r = {}
        r.name = clean((qf and nz(qf[QF.title])) or (q and q.name) or (qc and qc[QC.title]) or ("Quest " .. id))
        r.level = tonumber(qf and nz(qf[QF.level])) or (q and nz(q.questLevel)) or tonumber(qc and qc[QC.level]) or 0
        r.min = tonumber(qf and nz(qf[QF.min])) or (q and nz(q.requiredLevel)) or tonumber(qc and qc[QC.min]) or 0
        r.max = q and q.requiredMaxLevel or 0
        r.races = (q and q.requiredRaces) or tonumber(qc and qc[QC.races]) or 0
        r.classes = (q and q.requiredClasses) or tonumber(qc and qc[QC.classes]) or 0
        r.side = sideOf(r.races, (qf and qf[QF.side] ~= "" and qf[QF.side]) or (qc and qc[QC.side]))
        local zos = q and q.zoneOrSort or 0
        r.zone = (zos > 0 and uiMapOf(zos)) or (zos == 0 and startMap[id]) or 0
        r.sort = zos < 0 and zos or 0
        r.area = zos > 0 and zos or 0
        -- flags
        local f = {}
        local cflags = qc and qc[QC.flags] or ""
        if (zos > 0 and dungeons[zos]) or cflags:find("d", 1, true) then f[#f + 1] = "d" end
        if cflags:find("r", 1, true) then f[#f + 1] = "r" end
        if cflags:find("g", 1, true) then f[#f + 1] = "g" end
        if (q and hasFlag(q.specialFlags, 1)) or cflags:find("p", 1, true) then f[#f + 1] = "p" end
        if q and hasFlag(q.questFlags, 4096) then f[#f + 1] = "y" end
        if q and hasFlag(q.questFlags, 32768) then f[#f + 1] = "w" end
        if qf and qf[QF.new] == "1" then f[#f + 1] = "n" end
        if not qc and not qf then f[#f + 1] = "u" end
        if eventSorts[zos] then f[#f + 1] = "v" end
        r.flags = concat(f)
        -- XP: ForeverDB's player captures first, then QuestieDB's trace table.
        local fx = F.qxp.q[id]
        local qx = xpdb[id]
        if type(fx) == "number" and fx > 0 then r.xp, r.xpSrc = fx, "f"
        elseif type(qx) == "table" and (qx[1] or 0) > 0 and (qx[2] or 0) > 0 then r.xp, r.xpSrc = qx[2], "q"
        else r.xp, r.xpSrc = "", "" end
        -- givers
        r.starts = giversString(q and q.startedBy, (qc and nz(qc[QC.starts])) or (qf and qf[QF.starts]))
        r.ends = giversString(q and q.finishedBy, (qc and nz(qc[QC.ends])) or (qf and qf[QF.ends]))
        -- objectives: QuestieDB structure and order, counts from CMaNGOS (via ForeverDB) or captures
        local objs = q and qdbObjectives(id, q.objectives, q.triggerEnd) or {}
        local classic = M.ParseClassicObjectives(qc and qc[QC.objectives])
        if #objs == 0 and #classic > 0 then
            for _, c in ipairs(classic) do
                local ids = { c.id }
                for _, cr in ipairs(c.credit) do ids[#ids + 1] = cr end
                objs[#objs + 1] = { k = c.k, ids = c.k == "e" and {} or ids, count = c.count or 1, src = "C", area = c.area }
            end
        else
            matchClassicCounts(objs, classic)
        end
        local captured = M.ParseCapturedObjectives(F.qobj[id])
        if #objs == 0 and #captured > 0 then
            for _, c in ipairs(captured) do objs[#objs + 1] = { k = c.k, ids = {}, count = c.count, src = "F" } end
        else
            matchCapturedCounts(objs, captured)
        end
        if wowheadCounts and wowheadCounts[id] then
            local n = M.MatchWowheadCounts(objs, wowheadCounts[id], entityName)
            if n > 0 then wowheadFilled[id] = n end
        end
        for _, ob in ipairs(objs) do
            if ob.k == "c" then for _, n in ipairs(ob.ids) do refNpc[n] = true end
            elseif ob.k == "o" then for _, o in ipairs(ob.ids) do refObj[o] = true end
            elseif ob.k == "i" then for _, i in ipairs(ob.ids) do refItem[i] = true end end
            if ob.item then refItem[ob.item] = true end
        end
        r.objectives = objectivesString(objs)
        -- chains and requirements
        -- QuestieDB's prerequisites when it knows the quest (it splits CMaNGOS' fields into
        -- all-of/one-of itself); CMaNGOS' fields only for quests QuestieDB lacks.
        if q then
            r.preAll = joinIds(uniqueSorted(list(q.preQuestGroup)))
            r.preAny = joinIds(uniqueSorted(list(q.preQuestSingle)))
        else
            r.preAll = joinIds(uniqueSorted(numbers(qc and qc[QC.needsAll])))
            r.preAny = joinIds(uniqueSorted(numbers(qc and qc[QC.needsOne])))
        end
        local excl = {}
        for _, e in ipairs(list(q and q.exclusiveTo)) do excl[#excl + 1] = e end
        local group = tonumber(qc and qc[QC.excl])
        if group and group ~= 0 and F.qcExcl[group] then
            for _, e in ipairs(numbers(F.qcExcl[group])) do if e ~= id then excl[#excl + 1] = e end end
        end
        r.exclusive = joinIds(uniqueSorted(excl))
        r.breadcrumbFor = q and q.breadcrumbForQuestId or ""
        r.nextInChain = q and q.nextQuestInChain or ""
        r.parent = q and q.parentQuest or ""
        local function pair(p) return type(p) == "table" and p[1] and (p[1] .. ":" .. tostring(p[2] or "")) or "" end
        r.repMin, r.repMax = pair(q and q.requiredMinRep), pair(q and q.requiredMaxRep)
        r.skill = (q and pair(q.requiredSkill) ~= "" and pair(q.requiredSkill)) or (qc and qc[QC.skill] or "")
        r.sourceItem = q and q.sourceItemId or ""
        if nz(r.sourceItem) then refItem[r.sourceItem] = true end
        r.groupSize = qg and tonumber(qg[QG.groupSize]) or ""
        r.seen = qf and tonumber(qf[QF.seen]) or ""
        r.prevSeen = qf and tonumber(qf[QF.prev]) or ""
        r.lowest = qf and tonumber(qf[QF.lowest]) or ""
        -- free text kept out of the record
        local text = q and list(q.objectivesText)[1] or (qf and nz(qf[QF.text])) or nil
        if text then questText[id] = clean(text) end
        -- Forever-observed locations: client POI points and players' observations
        local P, S = F.qfPoi[id] or {}, F.qfSeen[id] or {}
        local spots = {}
        local s = mergeTokenField(P.s, S.s)
        local e = mergeTokenField(P.e, S.e)
        if #s > 0 then spots.s = concat(s, " ") end
        if #e > 0 then spots.e = concat(e, " ") end
        for i, ob in ipairs(objs) do
            local t = mergeTokenField(P.o and P.o[i], S.o and S.o[i])
            if #t == 0 and ob.spawns then t = spawnsToTokens(ob.spawns) end
            if #t == 0 and ob.area and F.qfArea[ob.area] then t = words(F.qfArea[ob.area]) end
            if #t > 0 then spots[i] = concat(uniqueSorted(t), " ") end
        end
        if next(spots) then questSpots[id] = spots else questSpots[id] = nil end
        return concat({ r.name, r.level, r.min, r.max, r.side, string.format("%.0f", r.races), r.classes, r.zone,
            r.sort, r.flags, r.xp, r.xpSrc, r.starts, r.ends, r.objectives, r.preAll, r.preAny, r.exclusive,
            r.breadcrumbFor, r.nextInChain, r.parent, r.repMin, r.repMax, r.skill, r.sourceItem, r.groupSize,
            r.seen, r.prevSeen, r.lowest, r.area }, "|")
    end

    -------------------------------------------------------------------------------- entities
    local NK = { "name", "minLevel", "maxLevel", "rank", "spawns", "zoneID", "friendlyToFaction", "npcFlags" }
    local function buildNpc(id)
        local p = L.Npc.Exists(id) and L.Npc.GetAll(id, NK) or nil
        local qc = F.qcNpc[id] and split(F.qcNpc[id], "|") or nil
        local name = F.qfNpcNames[id] or (p and p[1]) or (qc and qc[1])
        if not name then return nil end
        local minL, maxL = p and p[2] or 0, p and p[3] or 0
        local lv = F.npcLv[id]
        if type(lv) == "number" and lv > 0 then minL, maxL = floor(lv / 100), lv % 100 end
        local set, order = {}, {}
        addSpots(set, order, spawnsToTokens(p and p[5]))
        addSpots(set, order, words(F.qfNpcSpots[id]))
        if #order == 0 and qc then addSpots(set, order, words(qc[2])) end
        local v = F.npcs and F.npcs[id]
        if #order == 0 and type(v) == "table" and type(v[3]) == "number" and v[3] > 0 then
            addSpots(set, order, { M.Spot(v[3], v[4], v[5]) })
        end
        return concat({ clean(name), minL or 0, maxL or 0, p and p[4] or 0, p and p[8] or 0, p and p[7] or "",
            concat(order, " ") }, "|")
    end

    local function buildObject(id)
        local name = L.Object.Exists(id) and L.Object.Get(id, "name") or nil
        local qc = F.qcObj[id] and split(F.qcObj[id], "|") or nil
        name = name or (qc and qc[1])
        if not name then return nil end
        local set, order = {}, {}
        addSpots(set, order, spawnsToTokens(L.Object.Exists(id) and L.Object.Get(id, "spawns")))
        if qc then addSpots(set, order, words(qc[2])) end
        return clean(name) .. "|" .. concat(order, " ")
    end

    local function dropRate(itemId, npcId)
        local fd = F.qdrop[itemId]
        if fd and type(fd[npcId]) == "number" then return fd[npcId], "f" end
        local c = dropCorr[itemId] and dropCorr[itemId][npcId]
        if type(c) == "number" then
            if c >= 0 then return c, "c" end
            if c == DK.WOWHEAD and wowhead[itemId] and wowhead[itemId][npcId] then return wowhead[itemId][npcId], "w" end
            if c == DK.PSERVER and cmangos[itemId] and cmangos[itemId][npcId] then return cmangos[itemId][npcId], "m" end
        end
        if cmangos[itemId] and cmangos[itemId][npcId] then return math.abs(cmangos[itemId][npcId]), "m" end
        if wowhead[itemId] and wowhead[itemId][npcId] then return wowhead[itemId][npcId], "w" end
        return nil
    end

    -- Rates are drop chances in percent. Wowhead reports items per kill, which can exceed 100.
    local function fmtRate(v)
        v = math.max(0, math.min(100, v))
        return (string.format("%.2f", v):gsub("%.?0+$", ""))
    end

    local function buildItem(id)
        local p = L.Item.Exists(id) and L.Item.GetAll(id, { "name", "npcDrops", "objectDrops", "vendors" }) or nil
        local name = F.qfItems[id] or (p and p[1])
        if not name then return nil end
        local npcSet, npcs = {}, {}
        local function addNpc(n) if n and not npcSet[n] then npcSet[n] = true; npcs[#npcs + 1] = n end end
        for _, n in ipairs(list(p and p[2])) do addNpc(n) end
        for n in pairs(F.qdrop[id] or {}) do addNpc(n) end
        local qcRates = {}
        for _, w in ipairs(words(F.qcItem[id])) do
            local k, sid, pct = w:match("^([no])(%d+):([%d%.]+)$")
            if k then qcRates[k .. sid] = tonumber(pct); if k == "n" then addNpc(tonumber(sid)) end end
        end
        sort(npcs)
        local drops = {}
        for _, n in ipairs(npcs) do
            refNpc[n] = true
            local rate, src = dropRate(id, n)
            if not rate and qcRates["n" .. n] then rate, src = qcRates["n" .. n], "k" end
            drops[#drops + 1] = n .. ":" .. (rate and fmtRate(rate) or "") .. ":" .. (src or "")
        end
        local objSet, objs = {}, {}
        for _, o in ipairs(list(p and p[3])) do if not objSet[o] then objSet[o] = true; objs[#objs + 1] = o end end
        for key in pairs(qcRates) do
            local o = key:match("^o(%d+)$")
            if o and not objSet[tonumber(o)] then objSet[tonumber(o)] = true; objs[#objs + 1] = tonumber(o) end
        end
        sort(objs)
        local objParts = {}
        for _, o in ipairs(objs) do
            refObj[o] = true
            local rate = qcRates["o" .. o]
            objParts[#objParts + 1] = o .. ":" .. (rate and fmtRate(rate) or "") .. ":" .. (rate and "k" or "")
        end
        local vendors = list(p and p[4])
        for _, n in ipairs(vendors) do refNpc[n] = true end
        return concat({ clean(name), concat(drops, " "), concat(objParts, " "), joinIds(uniqueSorted(vendors)) }, "|")
    end

    -------------------------------------------------------------------------------- base pass
    log("building quests (Alliance/WARRIOR base pass)")
    local quests, excluded = {}, {}
    for id in pairs(universe) do
        local reason = exclusionReason(id)
        if reason then
            excluded[id] = reason
            report.excluded[reason] = (report.excluded[reason] or 0) + 1
        else
            quests[id] = buildQuest(id)
        end
    end

    -- Service NPCs for town trips (innkeepers, flight masters, repair, trainers, vendors).
    for _, id in ipairs(L.Npc.GetAllIds()) do
        local flags = L.Npc.Get(id, "npcFlags") or 0
        for _, f in ipairs(SERVICE) do
            if f and hasFlag(flags, f) then refNpc[id] = true; break end
        end
    end

    log("building items, NPCs, objects")
    local items, npcs, objects = {}, {}, {}
    for id in pairs(refItem) do items[id] = buildItem(id) end -- adds drop NPCs/objects to refNpc/refObj
    for id in pairs(refNpc) do npcs[id] = buildNpc(id) end
    for id in pairs(refObj) do objects[id] = buildObject(id) end

    -------------------------------------------------------------------------------- variants
    -- QuestieDB's dynamic corrections depend on faction and class. Re-apply them for every
    -- combination and keep the records that differ from the base pass.
    local C = L.Corrections
    local entries = C.Select({ owner = C.OWNER, dynamic = true })
    local touched = { Quest = {}, Npc = {}, Object = {}, Item = {} }
    local CLASSES = { "WARRIOR", "PALADIN", "HUNTER", "ROGUE", "PRIEST", "SHAMAN", "MAGE", "WARLOCK", "DRUID" }
    local FACTIONS = { "Alliance", "Horde" }
    local results = {} -- [datatype][id][faction][class] = record
    local builders = { Quest = buildQuest, Npc = buildNpc, Object = buildObject, Item = buildItem }
    log("re-applying faction/class corrections (%d combinations)", #CLASSES * #FACTIONS)
    for pass = 1, 2 do -- pass 1 collects touched IDs, pass 2 builds their records
        for _, faction in ipairs(FACTIONS) do
            for _, class in ipairs(CLASSES) do
                state.faction, state.class = faction, class
                C.ApplyRegisteredCorrections(C.OWNER)
                for _, entry in ipairs(entries) do
                    for id in pairs(entry.materialized or {}) do
                        if touched[entry.datatype] then touched[entry.datatype][id] = true end
                    end
                end
                if pass == 2 then
                    for dt, ids in pairs(touched) do
                        for id in pairs(ids) do
                            if not excluded[id] or dt ~= "Quest" then
                                local rec = builders[dt](id)
                                results[dt] = results[dt] or {}
                                results[dt][id] = results[dt][id] or {}
                                results[dt][id][faction] = results[dt][id][faction] or {}
                                results[dt][id][faction][class] = rec or false
                            end
                        end
                    end
                end
            end
        end
    end
    state.faction, state.class = "Alliance", "WARRIOR"
    C.ApplyRegisteredCorrections(C.OWNER)
    local base = { Quest = quests, Npc = npcs, Object = objects, Item = items }
    local variants = { Quest = {}, Npc = {}, Object = {}, Item = {} }
    for dt, byId in pairs(results) do
        for id, byFaction in pairs(byId) do
            for faction, byClass in pairs(byFaction) do
                local firstRec, allSame = byClass[CLASSES[1]], true
                for _, class in ipairs(CLASSES) do
                    if byClass[class] ~= firstRec then allSame = false end
                end
                local function put(key, rec)
                    if rec ~= (base[dt][id] or false) then
                        variants[dt][id] = variants[dt][id] or {}
                        variants[dt][id][key] = rec or ""
                    end
                end
                if allSame then put(faction, firstRec)
                else for _, class in ipairs(CLASSES) do put(faction .. ":" .. class, byClass[class]) end end
            end
        end
    end
    -- New references made by variant records.
    for id in pairs(refNpc) do if npcs[id] == nil then npcs[id] = buildNpc(id) end end
    for id in pairs(refObj) do if objects[id] == nil then objects[id] = buildObject(id) end end
    for id in pairs(refItem) do if items[id] == nil then items[id] = buildItem(id) end end

    -------------------------------------------------------------------------------- report
    local nq = 0
    for _ in pairs(quests) do nq = nq + 1 end
    count("quests", nq)
    for _, t in ipairs({ { "npcs", npcs }, { "objects", objects }, { "items", items } }) do
        local n = 0
        for _ in pairs(t[2]) do n = n + 1 end
        count(t[1], n)
    end
    for dt, v in pairs(variants) do
        local n = 0
        for _ in pairs(v) do n = n + 1 end
        if n > 0 then count("variant " .. dt, n) end
    end
    M.Coverage(report, quests, questSpots, npcs, objects, items)
    if wowheadCounts then
        local nq2, nc = 0, 0
        for id, n in pairs(wowheadFilled) do if quests[id] then nq2, nc = nq2 + 1, nc + n end end
        count("wowhead: quests with a count filled", nq2)
        count("wowhead: objective counts filled", nc)
    end

    if type(F.routeMaps) ~= "table" or not next(F.routeMaps) then error("ForeverDB: ns.routeMaps is missing (format changed?)", 0) end
    local links = {}
    for _, l in ipairs(list(F.routeLinks)) do
        if type(l.a) == "table" and type(l.b) == "table" and l.a.c and l.b.c then
            links[#links + 1] = { name = l.name, side = l.side or "", both = l.both and true or false,
                a = { l.a.c, l.a.x, l.a.y }, b = { l.b.c, l.b.x, l.b.y }, wait = l.wait or 120, ride = l.ride or 90 }
        end
    end
    -- Dungeons (5-player, with a known entrance) and their quests: the quests ForeverDB players
    -- confirmed in Forever, plus the quests QuestieDB files under the dungeon's area. The two
    -- sources name dungeons differently, so they are matched by where the entrance is.
    local dungeonsOut = {}
    local function norm(n) return (tostring(n):lower():gsub("^the ", ""):gsub("[^%a]", "")) end
    for id, d in pairs(type(F.dungeons) == "table" and F.dungeons or {}) do
        if d.kind == "dungeon" and d.size == 5 and type(d.ent) == "string" and d.ent ~= "" then
            local map, ex, ey = M.DecodeSpot(words(d.ent)[1])
            local matches = {}
            for areaId, entry in pairs(Z.dungeons) do
                for _, at in ipairs(list(entry[4])) do
                    if uiMapOf(at[1]) == map and math.abs(at[2] - ex) < 4 and math.abs(at[3] - ey) < 4 then
                        matches[#matches + 1] = { areaId, entry }
                        break
                    end
                end
            end
            if #matches > 1 then -- several dungeons behind one door: the name decides
                local byName = {}
                for _, mt in ipairs(matches) do
                    local a, b = norm(mt[2][1]), norm(d.n)
                    if a == b or a:find(b, 1, true) or b:find(a, 1, true) then byName[#byName + 1] = mt end
                end
                matches = byName
            end
            local areas = {}
            if #matches == 1 then
                areas[matches[1][1]] = true
                for _, alt in ipairs(list(matches[1][2][2])) do areas[alt] = true end
            end
            local set, ids = {}, {}
            local confirmed = numbers(d.q)
            for _, qid in ipairs(confirmed) do
                if quests[qid] and not set[qid] then set[qid] = true; ids[#ids + 1] = qid end
            end
            for qid, rec in pairs(quests) do
                local f = split(rec, "|")
                if not set[qid] and areas[tonumber(f[30]) or 0] and (f[10]:find("d", 1, true)) then
                    set[qid] = true
                    ids[#ids + 1] = qid
                end
            end
            sort(ids)
            local lo, hi, min = tostring(d.lv or ""):match("^(%d+):(%d+):(%d+)$")
            local bosses = 0
            for _ in tostring(d.boss or ""):gmatch("[^|]+") do bosses = bosses + 1 end
            if #ids > 0 and tonumber(lo) and tonumber(lo) > 0 then
                dungeonsOut[id] = { name = d.n, lo = tonumber(lo), hi = tonumber(hi), min = tonumber(min), ent = d.ent,
                    bosses = bosses, quests = joinIds(ids), confirmed = joinIds(confirmed) }
                count("dungeons", 1)
                count("dungeon quests", #ids)
            end
        end
    end

    local world = {
        pace = F.pace,
        dungeons = dungeonsOut,
        xpCurve = F.qxp.curve,
        xpEstimate = M.XpEstimates(quests),
        xpDungeonMultiplier = F.qxp.dmul,
        zones = F.zoneData,
        travel = F.travelData,
        -- Map geometry ([uiMap] = { c = continent, t, l = world X/Y of the top-left corner, h, w = yards })
        -- and boats/zeppelins/trams between distant points, for distances and travel times.
        maps = F.routeMaps,
        links = links,
        -- QuestieDB's masks, so the addon can check race/class eligibility without Questie.
        enum = {
            raceMaskById = E.raceMaskById,
            classKeys = E.classKeys,
            factionRaceMasks = E.factionRaceMasks,
            npcFlags = E.npcFlags,
        },
    }
    return {
        quests = quests, questText = questText, questSpots = questSpots,
        npcs = npcs, objects = objects, items = items,
        variants = variants, world = world,
    }, report
end

--- Coverage numbers for the import report.
function M.Coverage(report, quests, questSpots, npcs, objects, items)
    local c = report.counts
    local function hasSpots(rec, idx)
        if not rec then return false end
        local f = split(rec, "|")
        return f[idx] ~= nil and f[idx] ~= ""
    end
    for id, rec in pairs(quests) do
        local f = split(rec, "|")
        local band_ = (id >= 10000) and "forever-range" or "classic-range"
        c[band_ .. " quests"] = (c[band_ .. " quests"] or 0) + 1
        if f[11] ~= "" then c[band_ .. " with XP"] = (c[band_ .. " with XP"] or 0) + 1 end
        local objs = split(f[15], ";")
        if f[15] ~= "" then
            c[band_ .. " with objectives"] = (c[band_ .. " with objectives"] or 0) + 1
            local allCounts, allLocated = true, true
            for i, o in ipairs(objs) do
                local k, ids, n = o:match("^(%a)([%d,]*):(%d*):")
                if not n or n == "" then allCounts = false end
                local located = questSpots[id] and questSpots[id][i] ~= nil
                if not located and k then
                    for _, sid in ipairs(numbers(ids)) do
                        if k == "c" and hasSpots(npcs[sid], 7) then located = true end
                        if k == "o" and hasSpots(objects[sid], 2) then located = true end
                        if k == "i" and items[sid] then
                            local it = split(items[sid], "|")
                            for _, d in ipairs(words(it[2])) do
                                if hasSpots(npcs[tonumber(d:match("^(%d+)"))], 7) then located = true end
                            end
                            for _, d in ipairs(words(it[3])) do
                                if hasSpots(objects[tonumber(d:match("^(%d+)"))], 2) then located = true end
                            end
                        end
                    end
                end
                if not located then allLocated = false end
            end
            if allCounts then c[band_ .. " all counts known"] = (c[band_ .. " all counts known"] or 0) + 1 end
            if allLocated then c[band_ .. " all objectives located"] = (c[band_ .. " all objectives located"] or 0) + 1 end
        end
        local starts = words(f[13])
        local located = questSpots[id] and questSpots[id].s ~= nil
        for _, g in ipairs(starts) do
            local k, gid = g:match("^(%a)(%d+)$")
            gid = tonumber(gid)
            if (k == "n" and hasSpots(npcs[gid], 7)) or (k == "o" and hasSpots(objects[gid], 2)) or k == "i" then located = true end
        end
        if located then c[band_ .. " giver located"] = (c[band_ .. " giver located"] or 0) + 1 end
    end
end

function M.FormatReport(report, meta)
    local lines = { "ForeverLeveling data import report", "",
        string.format("client build %s, generated %s", meta.build, meta.generated),
        string.format("sources: QuestieDB %s (contract %s), ForeverDB %s (data %s)", tostring(meta.sources.QuestieDB),
            tostring(meta.sources.QuestieDBContract), tostring(meta.sources.ForeverDB),
            tostring(meta.sources.ForeverDBData)), "", "counts:" }
    local keys = {}
    for k in pairs(report.counts) do keys[#keys + 1] = k end
    sort(keys)
    for _, k in ipairs(keys) do lines[#lines + 1] = string.format("  %-45s %d", k, report.counts[k]) end
    if meta.localOnly then
        lines[#lines + 1] = ""
        lines[#lines + 1] = "LOCAL BUILD: contains Wowhead data (" .. tostring(meta.sources.Wowhead) .. "). Do not distribute."
    end
    lines[#lines + 1] = ""
    lines[#lines + 1] = "excluded quests:"
    for reason, n in pairs(report.excluded) do lines[#lines + 1] = string.format("  %5d  %s", n, reason) end
    return concat(lines, "\n") .. "\n"
end

return M
