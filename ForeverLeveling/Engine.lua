-- Engine.lua: keeps the plan current. Reads the character's state through ns.Game, runs the
-- planner as a background job, and publishes one `view` table that the UI and the waypoint
-- follow. Nothing here blocks a frame: planning yields every few milliseconds.

local _, ns = ...
local Data, Game, Async, Zones, Geo, Guide, Tracker = ns.Data, ns.Game, ns.Async, ns.Zones, ns.Geo, ns.Guide, ns.Tracker

local Engine = {}
ns.Engine = Engine

Engine.DEBOUNCE = 0.5        -- seconds: events arrive in bursts
Engine.MIN_GAP = 2           -- seconds between plans: a kill quest updates the log on every kill
Engine.RERANK_EVERY = 45     -- seconds between background re-rankings of the other zones

--- What the UI shows. status: "starting" | "planning" | "ready" | "paused" | "error".
Engine.view = { status = "starting", message = "Loading", ranked = {}, moveOn = { suggest = false } }

local listeners = {}
local db, chardb
local completed            -- { [questId] = true }, kept between plans
local pending, pendingFull -- a replan is scheduled; it must re-rank all zones
local lastRank, lastRun = -1e9, -1e9
local lastSignature
local started = false
local publish                    -- defined below; used by the buff reminders
local xpBonus, xpBuffs = 0, {}   -- last XP buffs read out of combat
local plannedRested = 0          -- rested pool the shown plan was made with

Engine.REMIND_SLEEPING_BAG = 600 -- seconds before the sleeping-bag buff ends
Engine.REMIND_OTHER = 180        -- seconds before any other XP buff (food) ends
local reminded = {}              -- [spellId] = the expiry time we already reminded for

--- Remind before an XP buff runs out: once per buff, in chat, on screen and in the window.
--- Works from the last buffs read, so it also fires in combat. Returns the reminders shown.
function Engine.CheckBuffs()
    local now, shown, note = Game.Now(), {}, nil
    for _, b in ipairs(xpBuffs) do
        if b.expires and not (chardb and chardb.mutedBuffs[b.spellId]) then
            local left = b.expires - now
            local lead = b.spellId == Game.SLEEPING_BAG_BUFF and Engine.REMIND_SLEEPING_BAG or Engine.REMIND_OTHER
            if left > 0 and left <= lead then
                local text = string.format("%s (+%d%% XP) ends in %s. Renew it to keep the bonus.", b.name,
                    b.bonus * 100 + 0.5, ns.Format.Duration(left))
                note = note or text
                if reminded[b.spellId] ~= b.expires then
                    reminded[b.spellId] = b.expires
                    ns.Print(text)
                    Game.Notice(text)
                    shown[#shown + 1] = text
                end
            end
        end
    end
    if note ~= Engine.view.buffNote then
        Engine.view.buffNote = note
        if #shown == 0 then publish() end
    end
    if #shown > 0 then publish() end
    return shown
end

--- The XP bonus from buffs, refreshed when the client lets us read buffs (not in combat).
function Engine.XPBonus()
    local total, list = Game.GetXPBuffs()
    if not total then return xpBonus end
    local had = {}
    for _, b in ipairs(xpBuffs) do had[b.spellId] = b end
    xpBonus, xpBuffs = total, list
    if chardb then
        -- Remember every XP buff this character has had, so its absence can be pointed out.
        local now = {}
        for _, b in ipairs(list) do
            now[b.spellId] = true
            chardb.seenBuffs[b.spellId] = { name = b.name, bonus = b.bonus }
        end
        local missing = {}
        for id, b in pairs(chardb.seenBuffs) do
            if not now[id] and not chardb.mutedBuffs[id] then
                missing[#missing + 1] = { spellId = id, name = b.name, bonus = b.bonus }
                if had[id] then -- it was on a moment ago: say so once
                    local text = string.format("%s has ended (+%d%% XP lost).", b.name, b.bonus * 100 + 0.5)
                    ns.Print(text)
                    Game.Notice(text)
                end
            end
        end
        table.sort(missing, function(a, b) return a.bonus > b.bonus end)
        Engine.view.missingBuffs = missing
    end
    return xpBonus
end

--- The XP buffs this character has had, for the options menu:
--- { {spellId, name, bonus, remind = bool}, ... } sorted by name.
function Engine.BuffReminders()
    local out = {}
    for id, b in pairs(chardb and chardb.seenBuffs or {}) do
        out[#out + 1] = { spellId = id, name = b.name, bonus = b.bonus, remind = not chardb.mutedBuffs[id] }
    end
    table.sort(out, function(a, b) return a.name < b.name end)
    return out
end

--- Turn the reminders for one XP buff on or off: before it ends, when it ends, while it is missing.
--- The buff still counts in the plan either way.
function Engine.SetBuffReminder(spellId, on)
    if not chardb then return end
    chardb.mutedBuffs[spellId] = (not on) and true or nil
    Engine.XPBonus()      -- rebuild the missing list
    Engine.CheckBuffs()   -- and the expiry note
    publish()
end

function Engine.OnChange(fn) listeners[#listeners + 1] = fn end

publish = function()
    local view = Engine.view
    local step = view.plan and view.plan.steps[1] or nil
    if view.status == "ready" or view.status == "planning" then
        Guide.Show(step, step and ns.StepTitle and ns.StepTitle(step) or nil)
    else
        Guide.Show(nil)
    end
    for _, fn in ipairs(listeners) do
        local ok, err = pcall(fn, view)
        if not ok then ns.Print("|cffff5555UI error: %s|r", tostring(err)) end
    end
end

local function setStatus(status, message)
    Engine.view.status, Engine.view.message = status, message
end

-- The quest log reduced to what changes a plan: ids, progress, completion.
local function signature(log)
    local parts = {}
    for _, q in ipairs(log) do
        local o = {}
        for _, ob in ipairs(q.objectives) do o[#o + 1] = tostring(ob.have) .. "/" .. tostring(ob.need) .. (ob.finished and "!" or "") end
        parts[#parts + 1] = q.id .. (q.isComplete and "C" or "") .. ":" .. table.concat(o, ",")
    end
    table.sort(parts)
    return table.concat(parts, ";")
end

local function gather()
    local player = Game.GetPlayer()
    local pctx = Game.GetPlayerContext()
    if not player.level then return nil, "Waiting for character data" end
    local map, x, y = Game.GetPosition(Geo.HasMap)
    if not map then return nil, Game.InInstance() and "Paused inside an instance" or "Position unknown here" end
    local log = Game.GetQuestLog()
    local inLog = {}
    for _, q in ipairs(log) do inLog[q.id] = true end
    return {
        level = player.level, restedPool = player.rested or 0, xpBonus = Engine.XPBonus(),
        xp = player.xp, xpMax = player.xpMax, maxLevel = player.maxLevel,
        faction = pctx.faction, class = pctx.class, raceId = pctx.raceId,
        map = map, x = x, y = y, log = log, completed = completed,
        capacity = Game.GetQuestLogCapacity(),
        groupSize = Game.GetGroupSize(),
        routeElite = chardb.routeElite ~= false,
        partyOn = function(id) return Game.PartyOnQuest(id) end,
        knownNodes = chardb.knownNodes, ignored = chardb.ignored,
        pace = chardb.pace, drops = db.drops, stepModel = chardb.stepModel, -- learned from play (ns.Learn, ns.Tracker)
        -- The game's own tag, but only for quests in the log: their data is loaded already.
        tagOf = function(id)
            if inLog[id] then
                local tag, known = Game.GetQuestTag(id)
                if known then return tag end
            end
        end,
    }
end

local function run()
    pending = false
    local full = pendingFull
    pendingFull = false
    if not Data.usable then
        setStatus("error", Data.status.message or "ForeverLeveling's data is not usable")
        return publish()
    end
    if not Data.IsIndexBuilt() then
        pendingFull = true
        return -- the index job replans when it finishes
    end
    local state, why = gather()
    if not state then
        setStatus("paused", why)
        return publish()
    end
    lastSignature = signature(state.log)
    lastRun = Game.Now()
    local view = Engine.view
    local now = Game.Now()
    if now - lastRank > Engine.RERANK_EVERY or #view.ranked == 0 then full = true end
    if view.status ~= "ready" then setStatus("planning", "Planning") end
    view.busy = true
    publish()

    Async.Run("plan", function(checkpoint)
        state.checkpoint = checkpoint
        local ctx = Zones.Context(state)
        local ranked = view.ranked
        if full then ranked = Zones.Rank(ctx, chardb.zone) end
        -- Which zone is shown: the chosen one while it has steps, else where we stand, else the best.
        local function planOf(map)
            for _, z in ipairs(ranked) do if z.map == map then return z.plan end end
        end
        local zone = chardb.zone
        if zone and full then
            local p = planOf(zone)
            if not p or #p.steps == 0 then zone = nil end
        end
        if not zone then
            local here = planOf(state.map)
            zone = (here and #here.steps > 0) and state.map or (ranked[1] and ranked[1].map) or state.map
        end
        local fresh = (full and planOf(zone)) or Zones.PlanZone(zone, ctx)
        local plan = fresh
        local shown = view.plan
        if shown and shown.zone == zone and #shown.steps > 0 then
            local kept = Zones.PlanZone(zone, ctx, shown.order)
            if not Zones.PreferFresh(kept, fresh) then plan = kept end
        end
        -- The next hours across zones: worked out with the ranking, kept in between.
        local itinerary = view.itinerary
        if full then
            itinerary = Zones.Itinerary(state, ctx, ranked, { shown = zone, plan = plan, was = view.itinerary })
            for _, seg in ipairs(itinerary and itinerary.segments or {}) do
                seg.name = seg.name or Game.MapName(seg.map) or ("Map " .. tostring(seg.map))
            end
        end
        -- Debug view: plan the shown zone once more from scratch, recording the search.
        local trace
        if Engine.trace then
            ctx.trace = zone
            local traced = Zones.PlanZone(zone, ctx)
            ctx.trace = nil
            if traced.trace then trace = { zone = zone, frames = traced.trace } end
        end
        return { ranked = ranked, plan = plan, zone = zone, state = state, full = full, trace = trace, itinerary = itinerary }
    end, function(ok, result)
        view.busy = false
        if not ok then
            setStatus("error", "Planning failed: " .. tostring(result))
            return publish()
        end
        if result.full then lastRank = Game.Now() end
        chardb.zone = result.zone
        view.ranked, view.plan, view.zone = result.ranked, result.plan, result.zone
        view.trace = Engine.trace and result.trace or nil
        view.itinerary = result.itinerary
        view.zoneName = Zones.Name(result.zone) or Game.MapName(result.zone) or ("Map " .. tostring(result.zone))
        view.level, view.here = result.state.level, result.state.map
        view.logCount, view.capacity = #result.state.log, result.state.capacity
        view.groupSize = result.state.groupSize
        view.xpBonus, view.xpBuffs, view.restedPool = result.state.xpBonus, xpBuffs, result.state.restedPool
        plannedRested = result.state.restedPool
        view.moveOn = Zones.MoveOn(result.plan, result.ranked, view.moveOn)
        if view.moveOn.map then
            view.moveOn.name = Zones.Name(view.moveOn.map) or Game.MapName(view.moveOn.map) or ("Map " .. view.moveOn.map)
        end
        view.updated = Game.Now()
        -- the step log: how long the step that was first really took (see ns.Tracker)
        Tracker.OnPlan(result.plan, { now = view.updated, level = result.state.level, group = result.state.groupSize,
            log = result.state.log, completed = completed })
        view.flightsKnown = next(chardb.knownNodes) ~= nil
        setStatus("ready", nil)
        publish()
        if pending then return end
        if pendingFull then Engine.Replan(true) end
    end)
end

--- Ask for a new plan. `full` also re-ranks the other zones. Bursts of calls run once.
function Engine.Replan(full)
    if not started then return end
    if full then pendingFull = true end
    if pending then return end
    pending = true
    local wait = math.max(Engine.DEBOUNCE, lastRun + Engine.MIN_GAP - Game.Now())
    Game.After(wait, function()
        if Async.IsRunning("plan") then
            pending = false
            Game.After(Engine.DEBOUNCE, function() Engine.Replan() end)
            return
        end
        run()
    end)
end

--- Show a zone (nil: let ForeverLeveling choose).
function Engine.SetZone(map)
    chardb.zone = map
    Engine.view.plan = nil
    Engine.Replan(true)
end

--- Leave a quest out of all plans, or bring it back.
function Engine.Ignore(questId, ignore)
    chardb.ignored[questId] = ignore and true or nil
    Engine.Replan(true)
end

--- Route elite (group) quests, or only list them.
function Engine.SetRouteElite(on)
    chardb.routeElite = on and true or false
    Engine.Replan(true)
end

--- Debug view: record the search of the shown zone on every full re-plan (this session only).
function Engine.SetTrace(on)
    Engine.trace = on and true or nil
    if on then Engine.Replan(true) else Engine.view.trace = nil end
end

function Engine.RoutesElite() return chardb == nil or chardb.routeElite ~= false end

function Engine.IsIgnored(questId) return chardb and chardb.ignored[questId] == true end

local handlers = {}
function handlers.QUEST_ACCEPTED() Engine.Replan() end
function handlers.QUEST_REMOVED() Engine.Replan() end
function handlers.QUEST_TURNED_IN(questId)
    if type(questId) == "number" and completed then completed[questId] = true end
    if type(questId) == "number" and chardb then chardb.ignored[questId] = nil end -- done: no longer "skipped"
    Engine.Replan()
end
-- What the tracker needs to know about the moment a sample is taken.
local function trackInfo(withPlace)
    local info = { now = Game.Now(), solo = Game.GetGroupSize() == 1 }
    if withPlace then
        info.level, info.faction = Game.GetPlayer().level, Game.GetPlayerContext().faction
        local map, x, y = Game.GetPosition(Geo.HasMap)
        if map then info.loc = Geo.Loc(map, x * 100, y * 100) end
    end
    return info
end
function handlers.QUEST_LOG_UPDATE()
    local log = Game.GetQuestLog()
    Tracker.OnLog(log, trackInfo(true)) -- it compares with the log it saw last
    -- Fires for many reasons; replan only when progress really changed.
    if signature(log) ~= lastSignature then Engine.Replan() end
end
-- A kill by us or our party: one try at every quest item that mob drops (learned solo only).
function handlers.PARTY_KILL(_, targetGUID)
    Tracker.OnKill(Game.NpcFromGUID(targetGUID), trackInfo())
end
function handlers.PLAYER_LEVEL_UP() Engine.Replan(true) end
-- A buff came or went: re-plan if the XP bonus changed (sleeping bag, food).
local function buffsChanged()
    local before = xpBonus
    if math.abs(Engine.XPBonus() - before) > 0.001 then Engine.Replan(true) end
end
function handlers.UNIT_AURA(unit) if unit == "player" then buffsChanged() end end
function handlers.PLAYER_REGEN_ENABLED() buffsChanged() end -- out of combat: buffs are readable again
-- Rested XP: kills drain it a little each time, which the plan already expects. Re-plan when it
-- changes by a lot at once: resting in a tavern, or the pool running dry.
function handlers.UPDATE_EXHAUSTION()
    local now = Game.GetPlayer().rested or 0
    local change = math.abs(now - plannedRested)
    if (now == 0) ~= (plannedRested == 0) or change > 0.1 * (Game.GetPlayer().xpMax or math.huge) then
        plannedRested = now
        Engine.Replan(true)
    end
end
function handlers.PLAYER_UPDATE_RESTING() handlers.UPDATE_EXHAUSTION() end
-- A party member accepted, finished or dropped a quest: drops may now be split differently.
function handlers.UNIT_QUEST_LOG_CHANGED(unit)
    if unit ~= "player" then Engine.Replan() end
end
-- Joining or leaving a group changes the XP from kills (it is shared), so every zone is
-- planned again. The roster event also fires for other changes; only the size matters.
function handlers.GROUP_ROSTER_UPDATE()
    if Game.GetGroupSize() ~= (Engine.view.groupSize or 1) then Engine.Replan(true) end
end
function handlers.ZONE_CHANGED_NEW_AREA() Engine.Replan(true) end
function handlers.PLAYER_ENTERING_WORLD()
    completed = Game.GetCompletedQuests()
    Engine.Replan(true)
end
function handlers.TAXIMAP_OPENED()
    local nodes = Game.GetTaxiNodes()
    if not nodes then return end
    local changed = false
    for id in pairs(nodes) do
        if not chardb.knownNodes[id] then chardb.knownNodes[id], changed = true, true end
    end
    Engine.view.flightNote = nil
    if changed then Engine.Replan(true) end
end

-- The flight node of our side closest to the player: id, name, yards.
local function nearestFlightNode()
    local map, x, y = Game.GetPosition(Geo.HasMap)
    local travel = (Data.World() or {}).travel
    if not map or not travel then return nil end
    local here = Geo.Loc(map, x * 100, y * 100)
    local side = Game.GetPlayerContext().faction == "Alliance" and "a" or "h"
    local best, bestName, bestDist
    for id, n in pairs(travel.nodes or {}) do
        if n[7] == "n" or n[7] == side then
            local d = Geo.Dist(here, Geo.WorldLoc(n[1], n[2], n[3]))
            if d and (not bestDist or d < bestDist) then best, bestName, bestDist = id, n[9], d end
        end
    end
    return best, bestName, bestDist
end

Engine.FLIGHT_NODE_RANGE = 150 -- yards: "at the flight master" when a new path is discovered

-- "New flight path discovered": the game does not say which one, but we are standing at it.
-- The nearest flight point is recorded at once; if none is close, the window asks for the
-- flight map to be opened (that always gives the full list).
function handlers.UI_INFO_MESSAGE(_, message)
    local text = rawget(_G, "ERR_NEWTAXIPATH")
    if type(text) ~= "string" or message ~= text then return end
    local id, name, dist = nearestFlightNode()
    if id and dist <= Engine.FLIGHT_NODE_RANGE then
        if not chardb.knownNodes[id] then
            chardb.knownNodes[id] = true
            ns.Print("Learned flight point: %s", tostring(name))
            Engine.Replan(true)
        end
    else
        Engine.view.flightNote = "New flight point found. Open the flight map once so ForeverLeveling can use it."
        ns.Print(Engine.view.flightNote)
        publish()
    end
end

--- Called once at login, after ns.Data.Init.
function Engine.Start()
    if started then return end
    started = true
    -- The addon used to be called ZoneRouter. If its saved settings were carried over (the old
    -- SavedVariables file copied to the new name), adopt them once.
    if type(ForeverLevelingDB) ~= "table" and type(rawget(_G, "ZoneRouterDB")) == "table" then ForeverLevelingDB = ZoneRouterDB end
    if type(ForeverLevelingCharDB) ~= "table" and type(rawget(_G, "ZoneRouterCharDB")) == "table" then ForeverLevelingCharDB = ZoneRouterCharDB end
    ForeverLevelingDB = type(ForeverLevelingDB) == "table" and ForeverLevelingDB or {}
    ForeverLevelingCharDB = type(ForeverLevelingCharDB) == "table" and ForeverLevelingCharDB or {}
    db, chardb = ForeverLevelingDB, ForeverLevelingCharDB
    chardb.ignored = type(chardb.ignored) == "table" and chardb.ignored or {}
    chardb.knownNodes = type(chardb.knownNodes) == "table" and chardb.knownNodes or {}
    chardb.seenBuffs = type(chardb.seenBuffs) == "table" and chardb.seenBuffs or {}
    chardb.mutedBuffs = type(chardb.mutedBuffs) == "table" and chardb.mutedBuffs or {}
    chardb.pace = type(chardb.pace) == "table" and chardb.pace or {}  -- this character's pace
    db.drops = type(db.drops) == "table" and db.drops or {}           -- drop counts: the same for every character
    chardb.steps = type(chardb.steps) == "table" and chardb.steps or {} -- planned against real time per step
    chardb.stepModel = type(chardb.stepModel) == "table" and chardb.stepModel or {} -- fitted on the step log
    Tracker.Start(chardb.pace, db.drops, chardb.steps, chardb.stepModel)
    Engine.db, Engine.chardb = db, chardb
    completed = Game.GetCompletedQuests()
    if not Data.usable then
        setStatus("error", Data.status.message or "ForeverLeveling's data is not usable")
        return publish()
    end
    Geo.Init(Data.World())
    local names = {}
    for name in pairs(handlers) do names[#names + 1] = name end
    local listener = Game.Listen(names, function(event, ...) handlers[event](...) end)
    -- buff timers are looked at every few seconds
    local since = 0
    listener:SetScript("OnUpdate", function(_, elapsed)
        since = since + (elapsed or 0)
        if since >= 5 then
            since = 0
            Engine.CheckBuffs()
        end
    end)
    setStatus("planning", "Reading quest data")
    publish()
    Async.Run("index", function(checkpoint) return Data.BuildIndex(checkpoint) end, function(ok, err)
        if not ok then
            setStatus("error", "Could not index the quest data: " .. tostring(err))
            return publish()
        end
        Engine.Replan(true)
    end)
end
