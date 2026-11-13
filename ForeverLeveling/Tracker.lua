-- Tracker.lua: collects the samples ns.Learn learns from. It is told about two things by the
-- Engine (it listens to nothing itself and never touches the game API):
--
--   Tracker.OnLog   the quest log after a change. An objective whose count went up is a "tick".
--                   The time since that objective's previous tick, in the same area, is one pace
--                   sample: seconds per kill, per collected item or per object.
--   Tracker.OnKill  a mob died (PARTY_KILL). While an item is still wanted by a quest in the log,
--                   every kill of a mob that drops it is one try, and a tick of the item right
--                   after such a kill is one drop.
--
-- Only solo play is counted: in a group, kills are quicker and drops are shared out. Nothing is
-- learned for elites. If the client does not report kills (or hides which mob died), no drop
-- rates are learned and the database rates stay in use.

local _, ns = ...
local Data, Cost, Learn, Geo, Model = ns.Data, ns.Cost, ns.Learn, ns.Geo, ns.Model

local Tracker = {}
ns.Tracker = Tracker

Tracker.PROGRESS_GAP = 240  -- seconds: a longer wait between two ticks is not one stretch of work
Tracker.AREA_YARDS = 250    -- both ticks must be this close together
Tracker.KILL_WINDOW = 120   -- seconds: an item counts as dropped by a kill at most this long ago
Tracker.KEEP_KILLS = 20     -- recent kills remembered

local paceStore, dropStore
local seen = {}      -- ["questId:objective"] = { have, t = time of the last tick, loc = where }
local wantedBy = {}  -- [npcId] = { itemId, ... }: items of open objectives that this mob drops
local kills = {}     -- recent kills, oldest first: { npc = id or false (unknown mob), t = time }

--- Start collecting into the saved tables (pace: per character; drops: per account).
function Tracker.Start(pace, drops)
    paceStore, dropStore = pace, drops
    seen, wantedBy, kills = {}, {}, {}
end

local function sameStretch(prev, now, loc)
    if not prev.t or now - prev.t > Tracker.PROGRESS_GAP or now <= prev.t then return false end
    if prev.loc and loc then
        local d = Geo.Dist(prev.loc, loc)
        if not d or d > Tracker.AREA_YARDS then return false end
    end
    return true
end

-- One pace sample from an objective that took `seconds` per count.
local function paceSample(o, seconds, info)
    local base = Cost.Pace(Data.World(), info.level)
    if o.kind == "kill" then
        local npc = Data.GetNpc(o.ids[1] or 0)
        if not npc or Model.IsElite(npc) then return end
        -- "kill credit" from an NPC on our side is not a fight
        local own = info.faction == "Alliance" and "A" or (info.faction == "Horde" and "H" or nil)
        if own and npc.friendly:find(own, 1, true) then return end
        -- the typical time for a mob of this level, so that the sample compares like with like
        local level = Model.MobLevel(npc)
        local diff = level and math.floor(level - info.level + 0.5) or 0
        Learn.AddPace(paceStore, "c", seconds / Cost.KillSeconds(base.c, diff))
    elseif o.kind == "item" then
        Learn.AddPace(paceStore, "i", seconds / base.i)
    elseif o.kind == "object" then
        Learn.AddPace(paceStore, "o", seconds / base.o)
    end
end

-- The mob an item just dropped from: the latest kill of one of its sources. A kill of an
-- unknown mob in between hides the answer, so nothing is counted then.
local function dropSource(itemId, now)
    local item = Data.GetItem(itemId)
    if not item then return nil end
    for i = #kills, 1, -1 do
        local kill = kills[i]
        if now - kill.t > Tracker.KILL_WINDOW or not kill.npc then return nil end
        for _, d in ipairs(item.drops) do
            if d.id == kill.npc then return kill.npc end
        end
    end
end

--- The quest log changed. `log` is ns.Game.GetQuestLog();
--- info = { now, level, solo, faction, loc (ns.Geo location or nil) }.
function Tracker.OnLog(log, info)
    if not paceStore or not info or not info.now then return end
    local now = info.now
    local nextSeen, wanted, dropped = {}, {}, {}
    for _, entry in ipairs(log or {}) do
        local q = Data.GetQuest(entry.id)
        for i, live in ipairs(entry.objectives or {}) do
            local o = q and q.objectives[i]
            local have = live.have
            if o and type(have) == "number" then
                local key = entry.id .. ":" .. i
                local prev = seen[key]
                local rec = { have = have, t = prev and prev.t or nil, loc = prev and prev.loc or nil }
                if prev and have > prev.have then
                    if info.solo and info.level and sameStretch(prev, now, info.loc) then
                        paceSample(o, (now - prev.t) / (have - prev.have), info)
                    end
                    rec.t, rec.loc = now, info.loc
                    if o.kind == "item" and o.ids[1] then dropped[o.ids[1]] = true end
                elseif prev and have < prev.have then
                    rec.t = nil -- items were lost or handed in: not a stretch of work
                end
                nextSeen[key] = rec
                if o.kind == "item" and o.ids[1] and not live.finished then wanted[o.ids[1]] = true end
            end
        end
    end
    seen = nextSeen
    if info.solo then
        for itemId in pairs(dropped) do -- once per item, however many quests want it
            local npc = dropSource(itemId, now)
            if npc then Learn.AddDrops(dropStore, itemId, npc, 0, 1) end
        end
    end
    wantedBy = {}
    for itemId in pairs(wanted) do
        local item = Data.GetItem(itemId)
        for _, d in ipairs(item and item.drops or {}) do
            wantedBy[d.id] = wantedBy[d.id] or {}
            table.insert(wantedBy[d.id], itemId)
        end
    end
end

--- A mob died by our hand. `npcId` is nil when the client would not say which mob it was;
--- info = { now, solo }.
function Tracker.OnKill(npcId, info)
    if not dropStore or not info or not info.now then return end
    if not info.solo then
        kills = {} -- in a group the drops are shared out: nothing to learn from
        return
    end
    kills[#kills + 1] = { npc = npcId or false, t = info.now }
    if #kills > Tracker.KEEP_KILLS then table.remove(kills, 1) end
    for _, itemId in ipairs(npcId and wantedBy[npcId] or {}) do
        Learn.AddDrops(dropStore, itemId, npcId, 1, 0)
    end
end

--- Forget everything learned (this character's pace and the account's drop counts).
function Tracker.Reset()
    for k in pairs(paceStore or {}) do paceStore[k] = nil end
    for k in pairs(dropStore or {}) do dropStore[k] = nil end
    seen, kills = {}, {}
end

--- What has been learned, as lines of text for /fl learn.
function Tracker.Describe()
    local lines = {}
    local names = { c = "kill", i = "collected item", o = "object" }
    for _, key in ipairs({ "c", "i", "o" }) do
        local rec = paceStore and paceStore[key]
        if type(rec) == "table" and (rec.n or 0) > 0 then
            lines[#lines + 1] = string.format("time per %s: %.0f%% of players' typical (%d samples)", names[key],
                Learn.PaceFactor(paceStore, key) * 100, rec.n)
        else
            lines[#lines + 1] = string.format("time per %s: players' typical (no samples yet)", names[key])
        end
    end
    local drops = {}
    for key, rec in pairs(dropStore or {}) do
        local itemId, npcId = tostring(key):match("^(%d+):(%d+)$")
        itemId, npcId = tonumber(itemId), tonumber(npcId)
        if itemId and type(rec) == "table" and (tonumber(rec.k) or 0) > 0 then
            local item, npc = Data.GetItem(itemId), Data.GetNpc(npcId)
            local prior = Data.GetDropRate(itemId, npcId)
            local rate = Learn.DropRate(prior, dropStore, itemId, npcId)
            drops[#drops + 1] = string.format("%s from %s: %d in %d kills; database %s, planned with %s",
                item and item.name or ("item " .. itemId), npc and npc.name or ("npc " .. npcId), rec.d or 0, rec.k,
                prior and string.format("%.0f%%", prior * 100) or "unknown",
                rate and string.format("%.0f%%", rate * 100) or "players' typical time")
        end
    end
    table.sort(drops)
    if #drops == 0 then lines[#lines + 1] = "drop rates: no kills counted yet" end
    for _, line in ipairs(drops) do lines[#lines + 1] = line end
    return lines
end
