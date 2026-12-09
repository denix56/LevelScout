-- core/Planner.lua: plans one zone. Pure Lua: reads ns.Data, ns.Model, ns.Travel only.
--
-- A plan is an ordered list of stops: accept a quest (P), work at a camp (W), turn in (T).
-- Order rules: P before the quest's W stops, W before T, and a follow-up quest's P after its
-- prerequisite's T. Quests that share a camp share one W stop.
--
-- Method:
--   1. Collect the zone's quests this character can do now, plus follow-ups they unlock.
--   2. Add quests one at a time, always the one with the best XP per added second, each stop
--      at its cheapest place in the route.
--   3. Improve: move single stops to better places while the rules allow.
--   4. Search: take a few quests out and put them back in a better way, many times over,
--      keeping what makes the route worth more (see "Search" below).
--   5. Drop quests that pay far less per second than the route as a whole.
--   6. Solve short stretches of the route exactly (see "Exact windows" below).
--   7. Score: the best XP per hour reachable by following the route and leaving at the best
--      moment, counting the trip to the zone.

local _, ns = ...

local Planner = {}
ns.Planner = Planner

local Cost, Model, Geo, Learn = ns.Cost, ns.Model, ns.Geo, ns.Learn
local max, min, floor, huge = math.max, math.min, math.floor, math.huge
local insert, remove = table.insert, table.remove

Planner.MIN_HORIZON = 3600     -- seconds: a zone is judged on at least this much play (60 minutes),
                               -- so a one-off trip does not decide the ranking
Planner.TAIL_RATIO = 0.6       -- the route's end counts as a slow tail below this share of the peak rate
Planner.PRUNE_RATIO = 0.5      -- drop a quest paying less than this share of the route's rate
Planner.SWITCH_OVERHEAD = 120  -- seconds lost when changing zone (bags, orientation)
Planner.IMPROVE_PASSES = 3
Planner.SCORE_GIVE = 0.05      -- a shorter route may cost up to this share of the peak XP per hour
Planner.SEGMENT_MOVES = 3      -- longest run of consecutive stops moved together when improving
Planner.SAME_PLACE_YARDS = 40  -- stops this close are one place: accept everything there at once
Planner.CHAIN_ROUNDS = 4
Planner.ON_THE_WAY_YARDS = 80  -- a quest starting this close to a stop in another zone (in the same camp) is considered too
Planner.PREREQ_DEPTH = 8       -- how far back a dungeon quest's prerequisite chain is followed
Planner.LEVELS_AHEAD = 3        -- level-ups the route is followed through (kills pay less after each;
                                -- quests that need the next level can be planned after it)
Planner.SEARCH_ITERATIONS = 120 -- take-out-and-put-back rounds on a fresh plan (0 = none)
Planner.SEARCH_TEMPERATURE = 0.015 -- early rounds may make the route this much worse, to get out of a dead end
Planner.TAIL_WEIGHT = 0.15     -- the search values the whole route's rate this much next to the peak rate
Planner.REGRET_CAP = 600       -- seconds: the most one stop counts as losing when its best place is taken
Planner.OUTSIDERS = "once"     -- search rounds: quests already out are tried once per round (false = every pass)
Planner.EXACT_WINDOW = 8       -- stops in a row put in their best possible order at a time (0 = none)

---------------------------------------------------------------------------------------------
-- Route state
---------------------------------------------------------------------------------------------

local R = {}
R.__index = R

local function newRoute(ctx)
    local self = setmetatable({}, R)
    self.ctx = ctx
    self.travel = ctx.travel
    self.start = { kind = "S", loc = ctx.start, n = 0 }
    self.route = { self.start }
    self.pos = { [self.start] = 1 }
    self.taskNodes = {}   -- key -> W node in use
    self.nodeCache = {}   -- key -> W node ever made (reused across trials)
    self.memo = {}        -- travel seconds between nodes
    self.count = 0
    self.routed = {}      -- quest model -> true
    self.restedBonus = ctx.restedBonus or 0 -- bonus XP the rested pool still pays on kills
    self.level = ctx.level
    self.ups = ctx.levelUps or {}           -- route XP at which each next level is reached
    self.gated = false                      -- is any quest in play that needs a later level?
    -- What finished steps have taught about planned times (ns.Learn's step-time model): one
    -- factor for travel, one for accepting and turning in, one per kind of work (in `fix`).
    -- Every time the search looks at comes from tt, value, service or taskTotals, so the
    -- corrected times decide the order of stops and which quests are worth doing.
    self.travelFactor, self.talk = 1, 1
    local model = ctx.stepModel
    if type(model) == "table" and (tonumber(model.n) or 0) > 0 then
        self.travelFactor, self.talk = Learn.TravelFactor(model), Learn.TalkFactor(model)
        self.fix = { model = model, group = ctx.group or 1, level = ctx.level, memo = {} }
    end
    return self
end

function R:node(kind, loc, key)
    self.count = self.count + 1
    return { kind = kind, loc = loc, key = key, n = self.count }
end

function R:tt(a, b)
    local k = a.n * 4096 + b.n
    local v = self.memo[k]
    if v == nil then
        v = self.travel:Seconds(a.loc, b.loc) * self.travelFactor
        self.memo[k] = v
    end
    return v
end

function R:reindex(from)
    self.ver = (self.ver or 0) + 1 -- the route changed: cached level-ups are stale
    local route, pos = self.route, self.pos
    for i = from or 1, #route do pos[route[i]] = i end
end

local ACTION = { kill = "kill", item = "collect", object = "use", buy = "buy", event = "do", other = "do", reputation = "do",
    dungeon = "run" }

-- The learned correction for the work at a stop (ns.Learn's step-time model), remembered per
-- kind of stop: `fix` = { model, group, level, memo } from newRoute.
local ACTION_CODE = { kill = 1, collect = 2, use = 3 }
-- A stop shared by several quests is corrected as its most telling kind of work, whichever
-- quest was added to it first: killing, else collecting, else using.
local KIND_RANK = { kill = 3, item = 2, object = 1 }
local function leading(first, t)
    if not first or (KIND_RANK[t.kind] or 0) > (KIND_RANK[first.kind] or 0) then return t end
    return first
end
local function workFactor(fix, action, elite, mobLevel, lv, kills)
    local d = mobLevel and max(-4, min(4, floor(mobLevel - (lv or fix.level) + 0.5))) or 0
    local n = min(kills or 0, 4095)
    local key = ((n * 16 + d + 4) * 2 + (elite and 1 or 0)) * 4 + (ACTION_CODE[action] or 0)
    local f = fix.memo[key]
    if not f then
        f = Learn.WorkFactor(fix.model, { w = action, e = elite, g = fix.group, d = d, n = n })
        fix.memo[key] = f
    end
    return f
end

-- Work seconds and kill XP of a W node, for all quests sharing it. Kills of one mob count
-- for every quest at once, so a shared camp costs the largest requirement, not the sum.
-- With `lv`, as fought at that player level (the route may have levelled us up by then).
-- With `fix` (the route's, see workFactor), the seconds are corrected by what was learned.
-- The fourth result is the kind of work the stop counts as for that.
local function taskTotals(node, skip, lv, fix)
    local reqs = node.reqs
    local first, elite
    if node.mob then
        local kills, cycle, wait, xp = 0, 0, 0, 0
        for i = 1, #reqs do
            if reqs[i].quest ~= skip then
                local t = reqs[i].task
                local c, x = t.cycle, t.xpPerKill or 0
                if lv and t.lv and lv ~= t.lv then c, x = Model.KillAt(t, lv) end
                kills, cycle, wait, xp = max(kills, t.kills), max(cycle, c), max(wait, t.wait or 0), max(xp, x)
                first, elite = leading(first, t), elite or t.elite
            end
        end
        local seconds = kills * cycle + wait
        if fix and first then
            seconds = seconds * workFactor(fix, ACTION[first.kind], elite, first.mobLevel, lv, kills)
        end
        return seconds, kills * xp, kills, first and ACTION[first.kind]
    end
    local seconds = 0
    for i = 1, #reqs do
        if reqs[i].quest ~= skip then
            local t = reqs[i].task
            seconds = seconds + (t.seconds or 0)
            first, elite = leading(first, t), elite or t.elite
        end
    end
    if fix and first then seconds = seconds * workFactor(fix, ACTION[first.kind], elite, nil, lv, nil) end
    return seconds, 0, 0, first and ACTION[first.kind]
end
Planner.TaskTotals = taskTotals

-- Does this stop need a group (an elite target)?
local function needsGroup(node)
    if node.kind ~= "W" then return false end
    for i = 1, #node.reqs do
        if node.reqs[i].task.elite then return true end
    end
    return false
end

-- The level a stop needs, as level-ups from now (0 = none).
local function gateOf(node)
    if node.kind == "W" then
        local g = 0
        for i = 1, #node.reqs do
            local q = node.reqs[i].quest.gate
            if q and q > g then g = q end
        end
        return g
    end
    return node.quest and node.quest.gate or 0
end

-- Seconds at a stop and the XP it pays, `d` level-ups into the route.
function R:value(node, skip, d)
    local lv = d > 0 and (self.level + d) or nil
    if node.kind == "W" then return taskTotals(node, skip, lv, self.fix) end
    if node.kind == "T" then
        return Cost.INTERACT_SECONDS * self.talk, lv and Model.QuestXPAt(node.quest, lv) or (node.quest.xp or 0), 0
    end
    return Cost.INTERACT_SECONDS * self.talk, 0, 0
end

-- Level-ups reached after each stop: after[i] for route index i.
function R:profile()
    if self.profVer == self.ver and self.prof then return self.prof end
    local route, ups, after = self.route, self.ups, { 0 }
    local xp, d, nextUp, pool = 0, 0, self.ups[1], self.restedBonus
    for i = 2, #route do
        local node = route[i]
        local _, x = self:value(node, nil, d)
        if node.kind == "W" then
            local bonus = min(x, pool)
            pool, x = pool - bonus, x + bonus
        end
        xp = xp + x
        while nextUp and xp >= nextUp do d = d + 1; nextUp = ups[d + 1] end
        after[i] = d
    end
    self.prof, self.profVer = after, self.ver
    return after
end

-- The route index after which we are `gate` level-ups on (nil: the route never gets there).
function R:gateIndex(gate)
    local after = self:profile()
    for i = 1, #after do
        if after[i] >= gate then return i end
    end
    return nil
end

-- A quest that sits in the route before the level it needs, or nil.
function R:brokenGate()
    if not self.gated then return nil end
    local route, after = self.route, self:profile()
    for i = 2, #route do
        local node = route[i]
        if gateOf(node) > after[i - 1] then
            if node.kind ~= "W" then return node.quest end
            for _, req in ipairs(node.reqs) do
                if (req.quest.gate or 0) > after[i - 1] then return req.quest end
            end
        end
    end
    return nil
end

function R:service(node)
    if node.kind == "W" then return (taskTotals(node, nil, nil, self.fix)) end
    if node.kind == "S" then return 0 end
    return Cost.INTERACT_SECONDS * self.talk
end

-- Allowed insertion range for a node: it may go after route index lo..hi.
function R:bounds(node)
    local pos, lo, hi = self.pos, 1, #self.route
    local function after(n) local p = n and pos[n]; if p and p > lo then lo = p end end
    local function before(n) local p = n and pos[n]; if p and p - 1 < hi then hi = p - 1 end end
    if node.kind == "P" then
        local m = node.quest
        for _, d in ipairs(m.deps or {}) do after(d.T) end
        for _, w in ipairs(m.W or {}) do before(w) end
        before(m.T)
    elseif node.kind == "W" then
        for _, r in ipairs(node.reqs) do after(r.quest.P); before(r.quest.T) end
        -- The dungeon run comes after everything that leads up to it is turned in, so every
        -- dungeon quest can still be accepted before the one run.
        if node.dungeon then
            for m in pairs(self.routed) do
                if not m.dungeon then after(m.T) end
            end
        end
    else
        local m = node.quest
        if not m.dungeon then before(self.runNode) end
        after(m.P)
        for _, w in ipairs(m.W or {}) do after(w) end
        for _, d in ipairs(m.dependents or {}) do before(d.P) end
    end
    -- a quest that needs a later level: only after the route has got us there
    if self.gated then
        local g = gateOf(node)
        if g > 0 then
            local at = self:gateIndex(g)
            if not at then lo = hi + 1 elseif at > lo then lo = at end
        end
    end
    return lo, hi
end

-- Cheapest place for a node within lo..hi: returns index to insert after, added travel seconds.
function R:best(node, lo, hi)
    local route = self.route
    local bestP, bestD, second = nil, huge, huge
    for p = lo, hi do
        local a, b = route[p], route[p + 1]
        local d = self:tt(a, node)
        if b then d = d + self:tt(node, b) - self:tt(a, b) end
        if d < bestD then bestP, bestD, second = p, d, bestD elseif d < second then second = d end
    end
    -- regret: what this stop loses when its best place is gone (capped; a stop with one
    -- possible place loses the most)
    return bestP, bestD, min(second - bestD, Planner.REGRET_CAP)
end

function R:place(node, p)
    insert(self.route, p + 1, node)
    self:reindex(p + 1)
end

function R:unplace(node)
    local p = self.pos[node]
    remove(self.route, p)
    self.pos[node] = nil
    self:reindex(p)
end

-- Add a quest to the route. Returns added seconds and gained XP, or nil when the order rules
-- leave no place. `undo` (a list) receives what is needed to take the quest out again.
function R:add(m, private, undo)
    local added, gain, regret = 0, m.xp or 0, 0
    m.W = {}
    local joins = {}
    for _, task in ipairs(m.tasks) do
        local key = private and (task.key .. "#" .. m.id) or task.key
        local node = self.taskNodes[key]
        if node and self.pos[node] then joins[#joins + 1] = { node, task } else joins[#joins + 1] = { key, task } end
    end
    -- Stops are created once per quest and reused by every trial, so travel times between
    -- stops are computed once.
    if m.pickup then
        m.nodeP = m.nodeP or self:node("P", m.pickup)
        m.P = m.nodeP
        m.P.quest = m
        local lo, hi = self:bounds(m.P)
        for _, j in ipairs(joins) do
            if type(j[1]) == "table" and self.pos[j[1]] - 1 < hi then hi = self.pos[j[1]] - 1 end
        end
        if lo > hi then m.P = nil; return nil end
        local p, d, g = self:best(m.P, lo, hi)
        self:place(m.P, p)
        undo[#undo + 1] = { "node", m.P }
        added, regret = added + d + Cost.INTERACT_SECONDS * self.talk, regret + g
    end
    for _, j in ipairs(joins) do
        local task = j[2]
        local node = type(j[1]) == "table" and j[1] or self.taskNodes[j[1]]
        if node and self.pos[node] and m.gate then
            -- the camp is already in the route: too early for a quest that needs a later level?
            local at = self:gateIndex(m.gate)
            if not at or self.pos[node] <= at then return nil end
        end
        if node and self.pos[node] then
            local s0, x0 = taskTotals(node, nil, nil, self.fix)
            node.reqs[#node.reqs + 1] = { quest = m, task = task }
            self.ver = (self.ver or 0) + 1
            local s1, x1 = taskTotals(node, nil, nil, self.fix)
            added, gain = added + s1 - s0, gain + x1 - x0
            undo[#undo + 1] = { "req", node }
            -- a T of this quest must come after this node: checked when T is placed
        else
            node = self.nodeCache[j[1]] or self:node("W", task.loc, j[1])
            self.nodeCache[j[1]] = node
            node.mob = task.kills ~= nil
            node.reqs = { { quest = m, task = task } }
            self.taskNodes[j[1]] = node
            if task.kind == "dungeon" then node.dungeon, self.runNode = true, node end
            local lo, hi = self:bounds(node)
            if lo > hi then return nil end
            local p, d, g = self:best(node, lo, hi)
            self:place(node, p)
            undo[#undo + 1] = { "node", node, j[1] }
            local s, x = taskTotals(node, nil, nil, self.fix)
            added, gain, regret = added + d + s, gain + x, regret + g
        end
        m.W[#m.W + 1] = node
    end
    m.nodeT = m.nodeT or self:node("T", m.turnin)
    m.T = m.nodeT
    m.T.quest = m
    local lo, hi = self:bounds(m.T)
    if lo > hi then m.T = nil; return nil end
    local p, d, g = self:best(m.T, lo, hi)
    self:place(m.T, p)
    undo[#undo + 1] = { "node", m.T }
    return added + d + Cost.INTERACT_SECONDS * self.talk, gain, regret + g
end

function R:rollback(m, undo)
    for i = #undo, 1, -1 do
        local u = undo[i]
        if u[1] == "node" then
            if self.pos[u[2]] then self:unplace(u[2]) end
            if u[3] then self.taskNodes[u[3]] = nil end
        else
            local reqs = u[2].reqs
            for k = #reqs, 1, -1 do
                if reqs[k].quest == m then remove(reqs, k); self.ver = (self.ver or 0) + 1; break end
            end
        end
    end
    m.P, m.T, m.W = nil, nil, nil
end

-- Try a quest: shared camps first, private stops when sharing breaks the order rules.
function R:try(m, commit)
    for attempt = 1, m.dungeon and 1 or 2 do -- a dungeon is run once: its quests never get a stop of their own
        local undo = {}
        local added, gain, regret = self:add(m, attempt == 2, undo)
        if added then
            if commit then
                self.routed[m] = true
                for _, d in ipairs(m.deps or {}) do
                    d.dependents = d.dependents or {}
                    d.dependents[#d.dependents + 1] = m
                end
            else
                self:rollback(m, undo)
            end
            return added, gain, regret
        end
        self:rollback(m, undo)
    end
    return nil
end

function R:removeQuest(m)
    if m.P then self:unplace(m.P) end
    if m.T then self:unplace(m.T) end
    for _, w in ipairs(m.W or {}) do
        for k = #w.reqs, 1, -1 do
            if w.reqs[k].quest == m then remove(w.reqs, k); self.ver = (self.ver or 0) + 1 end
        end
        if #w.reqs == 0 and self.pos[w] then
            self:unplace(w)
            self.taskNodes[w.key] = nil
        end
    end
    m.P, m.T, m.W = nil, nil, nil
    self.routed[m] = nil
    for _, d in ipairs(m.deps or {}) do
        for k = #(d.dependents or {}), 1, -1 do
            if d.dependents[k] == m then remove(d.dependents, k) end
        end
    end
end

-- Seconds and XP of the whole route; with `skip`, as if that quest were not in it.
function R:totals(skip)
    local route, t, xp = self.route, 0, 0
    local prev, pool = route[1], self.restedBonus
    local ups, d, nextUp = self.ups, 0, self.ups[1]
    for i = 2, #route do
        local node = route[i]
        local gone = skip and (node.quest == skip
            or (node.kind == "W" and #node.reqs == 1 and node.reqs[1].quest == skip))
        if not gone then
            local s, x = self:value(node, skip, d)
            if node.kind == "W" then
                local bonus = min(x, pool) -- rested: kills pay double until the pool is used up
                pool, x = pool - bonus, x + bonus
            end
            t, xp = t + self:tt(prev, node) + s, xp + x
            while nextUp and xp >= nextUp do d = d + 1; nextUp = ups[d + 1] end
            prev = node
        end
    end
    return t, xp
end

-- Move stops to cheaper places, keeping the order rules: single stops, then runs of two and
-- three consecutive stops moved together (or-opt). Moving a run is what lets the route choose
-- between "turn in on the way past" and "do several quests, then turn them all in": a pair
-- like work-then-turn-in can only move as one.
--- With `guard` = { overhead, floor = lowest score allowed }, a move that shortens the route
--- but pushes what the route is worth per hour under the floor (XP paid out too much later)
--- is taken back, one move at a time.
function R:improve(passes, checkpoint, maxLen, guard)
    local route = self.route
    for _ = 1, passes do
        local improved = false
        for len = 1, maxLen or 1 do
            local i = 2
            while i + len - 1 <= #route do
                local first, last = route[i], route[i + len - 1]
                local a, b = route[i - 1], route[i + len]
                local saved = self:tt(a, first) + (b and (self:tt(last, b) - self:tt(a, b)) or 0)
                local seg = {}
                for k = 1, len do seg[k] = route[i + k - 1] end
                for k = len, 1, -1 do self:unplace(seg[k]) end
                -- where the whole run may go: every stop's own range must allow it
                local lo, hi = 1, #route
                for k = 1, len do
                    local l, h = self:bounds(seg[k])
                    if l > lo then lo = l end
                    if h < hi then hi = h end
                end
                local bestP, bestD = nil, huge
                for p = lo, hi do
                    local x, y = route[p], route[p + 1]
                    local d = self:tt(x, first)
                    if y then d = d + self:tt(last, y) - self:tt(x, y) end
                    if d < bestD then bestP, bestD = p, d end
                end
                local target = (bestP and bestP ~= i - 1 and bestD < saved - 1) and bestP or (i - 1)
                for k = 1, len do self:place(seg[k], target + k - 1) end
                if guard and target ~= i - 1 then
                    local worth = self:score(guard.overhead)
                    if worth < guard.floor then
                        for k = len, 1, -1 do self:unplace(seg[k]) end
                        target = i - 1
                        for k = 1, len do self:place(seg[k], target + k - 1) end
                    end
                end
                if target ~= i - 1 then improved = true else i = i + 1 end
                if checkpoint then checkpoint() end
            end
        end
        if not improved then break end
    end
end

-- What the route is worth: the best XP per second over a prefix, judged on at least
-- MIN_HORIZON (the same rule `describe` reports). Used to compare two orders of one route.
function R:score(overhead)
    local route, t, xp, best = self.route, overhead or 0, 0, 0
    local pool = self.restedBonus
    local ups, d, nextUp, gated = self.ups, 0, self.ups[1], self.gated
    for i = 2, #route do
        local node = route[i]
        -- a quest placed before the level it needs: this order is worth nothing
        if gated and gateOf(node) > d then return 0, t, xp end
        local s, gain = self:value(node, nil, d)
        if node.kind == "W" then
            local bonus = min(gain, pool)
            pool, gain = pool - bonus, gain + bonus
        end
        t = t + self:tt(route[i - 1], node) + s
        xp = xp + gain
        while nextUp and xp >= nextUp do d = d + 1; nextUp = ups[d + 1] end
        if gain > 0 then
            local rate = xp / max(t, Planner.MIN_HORIZON)
            if rate > best then best = rate end
        end
    end
    return best, t, xp
end

-- What the search maximises: mostly the peak rate. The rest of the route counts a little, so
-- the stretch after the best moment to leave is not left in a mess: all the route's XP, less
-- its time valued at the rate below which a quest is dropped anyway (PRUNE_RATIO of the peak).
-- So a quest worth keeping adds to it, and a shorter way through the same stops does too.
function R:worth(overhead)
    local best, t, xp = self:score(overhead)
    return best + Planner.TAIL_WEIGHT * (xp - Planner.PRUNE_RATIO * best * t) / Planner.MIN_HORIZON
end

-- The whole route as it stands, to come back to later.
function R:snapshot()
    local s = { route = {}, reqs = {}, quests = {} }
    for i, node in ipairs(self.route) do
        s.route[i] = node
        if node.kind == "W" then
            local copy = {}
            for k, req in ipairs(node.reqs) do copy[k] = req end
            s.reqs[node] = copy
        end
    end
    for m in pairs(self.routed) do
        local w = {}
        for k, node in ipairs(m.W or {}) do w[k] = node end
        s.quests[m] = { m.P, m.T, w }
    end
    return s
end

function R:restore(s, candidates)
    for node in pairs(self.pos) do self.pos[node] = nil end
    self.route, self.taskNodes = {}, {}
    for i, node in ipairs(s.route) do
        self.route[i] = node
        if node.kind == "W" then
            local copy = {}
            for k, req in ipairs(s.reqs[node]) do copy[k] = req end
            node.reqs = copy
            self.taskNodes[node.key] = node
        end
    end
    self:reindex(1)
    self.routed = {}
    for _, m in ipairs(candidates) do m.P, m.T, m.W, m.dependents = nil, nil, nil, nil end
    for _, m in ipairs(candidates) do
        local q = s.quests[m]
        if q then
            local w = {}
            for k, node in ipairs(q[3]) do w[k] = node end
            m.P, m.T, m.W = q[1], q[2], w
            self.routed[m] = true
            for _, d in ipairs(m.deps or {}) do
                d.dependents = d.dependents or {}
                d.dependents[#d.dependents + 1] = m
            end
        end
    end
end

-- Must stop a come before stop b?
local function mustPrecede(a, b)
    if a.kind == "P" then
        if b.kind == "T" then return b.quest == a.quest end
        if b.kind == "W" then
            for i = 1, #b.reqs do if b.reqs[i].quest == a.quest then return true end end
        end
    elseif a.kind == "W" then
        if b.kind == "T" then
            for i = 1, #a.reqs do if a.reqs[i].quest == b.quest then return true end end
        end
    elseif a.kind == "T" and b.kind == "P" then
        for _, d in ipairs(b.quest.deps or {}) do if d == a.quest then return true end end
    end
    return false
end

--- Does the route keep every order rule? (A safeguard, and for tests.)
function R:valid()
    local pos = self.pos
    for m in pairs(self.routed) do
        local p, t = m.P and pos[m.P] or 0, m.T and pos[m.T]
        if not t or (m.P and not pos[m.P]) or p > t then return false end
        for _, w in ipairs(m.W or {}) do
            local at = pos[w]
            if not at or at < p or at > t then return false end
        end
        for _, d in ipairs(m.deps or {}) do
            if self.routed[d] and m.P and pos[d.T] > p then return false end
        end
    end
    return true
end

---------------------------------------------------------------------------------------------
-- Exact windows
---------------------------------------------------------------------------------------------
-- A stretch of K stops in a row is small enough to find its best possible order: for every
-- set of stops already visited and every last stop, keep the quickest way to have done just
-- that (2^K x K states). Two orders come out of it: the quickest through the whole stretch,
-- and the one that reaches the best XP per hour soonest and then finishes as fast as it can.
-- Whichever makes the route worth most replaces the stretch. The window then slides on.

-- Quickest paths over the window's stops. `from` = { mask, last, seconds } starts midway.
-- Returns dist and parent, both indexed by mask * k + last (stops are 0..k-1).
local function windowPaths(k, cost, startCost, preds, from)
    local dist, parent, bit = {}, {}, {}
    for j = 0, k - 1 do bit[j] = 2 ^ j end
    local full = 2 ^ k - 1
    if from then
        dist[from[1] * k + from[2]] = from[3]
    else
        for j = 0, k - 1 do
            if #preds[j] == 0 then dist[bit[j] * k + j] = startCost[j] end
        end
    end
    local inMask = {}
    for mask = from and from[1] or 1, full do
        local rest = mask
        for j = k - 1, 0, -1 do
            if rest >= bit[j] then inMask[j] = true; rest = rest - bit[j] else inMask[j] = false end
        end
        local base = mask * k
        for last = 0, k - 1 do
            local d = inMask[last] and dist[base + last]
            if d then
                local row = cost[last]
                for nxt = 0, k - 1 do
                    if not inMask[nxt] then
                        local ok = true
                        local pr = preds[nxt]
                        for i = 1, #pr do if not inMask[pr[i]] then ok = false; break end end
                        if ok then
                            local idx = (mask + bit[nxt]) * k + nxt
                            local nd = d + row[nxt]
                            local old = dist[idx]
                            if not old or nd < old then dist[idx], parent[idx] = nd, last end
                        end
                    end
                end
            end
        end
    end
    return dist, parent, bit, full
end

-- The order that ends in state (mask, last), back to where the paths started.
local function windowOrder(k, parent, bit, mask, last, stopMask)
    local order = {}
    while mask ~= stopMask do
        insert(order, 1, last)
        local prev = parent[mask * k + last]
        mask = mask - bit[last]
        last = prev
        if last == nil then break end
    end
    return order
end

function R:exactWindows(size, overhead, checkpoint)
    local route = self.route
    local step = max(1, floor(size / 2))
    local i = 2
    while i + 2 <= #route do
        local k = min(size, #route - i + 1)
        local nodes = {}
        for j = 0, k - 1 do nodes[j] = route[i + j] end
        local before, after = route[i - 1], route[i + k]
        -- cost of going to a stop includes the work there; the last leg out is added at the end
        local cost, startCost, endCost, preds, gain = {}, {}, {}, {}, {}
        for a = 0, k - 1 do
            local service = self:service(nodes[a])
            startCost[a] = self:tt(before, nodes[a]) + service
            endCost[a] = after and self:tt(nodes[a], after) or 0
            cost[a], preds[a] = {}, {}
            local node = nodes[a]
            gain[a] = node.kind == "T" and (node.quest.xp or 0) or (node.kind == "W" and select(2, taskTotals(node)) or 0)
        end
        for a = 0, k - 1 do
            for b = 0, k - 1 do
                if a ~= b then
                    cost[a][b] = self:tt(nodes[a], nodes[b]) + self:service(nodes[b])
                    if mustPrecede(nodes[a], nodes[b]) then preds[b][#preds[b] + 1] = a end
                end
            end
        end
        local dist, parent, bit, full = windowPaths(k, cost, startCost, preds)
        if checkpoint then checkpoint() end
        local orders = {}
        -- 1. the quickest way through
        local bestLast, bestD = nil, huge
        for last = 0, k - 1 do
            local d = dist[full * k + last]
            if d and d + endCost[last] < bestD then bestLast, bestD = last, d + endCost[last] end
        end
        if bestLast then orders[#orders + 1] = windowOrder(k, parent, bit, full, bestLast, 0) end
        -- 2. the best rate soonest, then the quickest finish
        local t0, x0 = overhead or 0, 0
        do
            local pool = self.restedBonus
            for p = 2, i - 1 do
                local node = route[p]
                t0 = t0 + self:tt(route[p - 1], node) + self:service(node)
                if node.kind == "W" then
                    local _, x = taskTotals(node)
                    local bonus = min(x, pool)
                    pool, x0 = pool - bonus, x0 + x + bonus
                elseif node.kind == "T" then x0 = x0 + (node.quest.xp or 0) end
            end
        end
        local peakMask, peakLast, peakRate = nil, nil, 0
        local inMask = {}
        for mask = 1, full - 1 do
            local rest, xp = mask, x0
            for j = k - 1, 0, -1 do
                if rest >= bit[j] then inMask[j] = true; rest = rest - bit[j]; xp = xp + gain[j] else inMask[j] = false end
            end
            for last = 0, k - 1 do
                local d = inMask[last] and gain[last] > 0 and dist[mask * k + last]
                if d then
                    local rate = xp / max(t0 + d, Planner.MIN_HORIZON)
                    if rate > peakRate * (1 + 1e-9) then peakMask, peakLast, peakRate = mask, last, rate end
                end
            end
        end
        if peakMask then
            local head = windowOrder(k, parent, bit, peakMask, peakLast, 0)
            local dist2, parent2 = windowPaths(k, cost, startCost, preds, { peakMask, peakLast, dist[peakMask * k + peakLast] })
            local last2, d2 = nil, huge
            for last = 0, k - 1 do
                local d = dist2[full * k + last]
                if d and d + endCost[last] < d2 then last2, d2 = last, d + endCost[last] end
            end
            if last2 then
                local tail = windowOrder(k, parent2, bit, full, last2, peakMask)
                for _, j in ipairs(tail) do head[#head + 1] = j end
                if #head == k then orders[#orders + 1] = head end
            end
            if checkpoint then checkpoint() end
        end
        -- keep whichever order makes the route worth most (the present one unless clearly beaten)
        local bestWorth, bestOrder = self:worth(overhead) * (1 + 1e-6), nil
        for _, order in ipairs(orders) do
            if #order == k then
                for j = 0, k - 1 do route[i + j] = nodes[order[j + 1]] end
                self:reindex(i)
                local worth = self:valid() and self:worth(overhead) or -1
                if worth > bestWorth then bestWorth, bestOrder = worth, order end
            end
        end
        for j = 0, k - 1 do route[i + j] = nodes[bestOrder and bestOrder[j + 1] or j] end
        self:reindex(i)
        i = i + step
    end
end

-- Accept everything a place offers on the first visit. A quest's accept stop moves to the
-- earliest stop at (nearly) the same spot, as far forward as its prerequisites allow. The
-- route never gets longer by this: the new place is where we already stand, and the old stop
-- is simply passed by.
function R:batchPickups()
    local route = self.route
    local near = Planner.SAME_PLACE_YARDS
    for i = 2, #route do
        local node = route[i]
        if node.kind == "P" and not node.quest.gate then -- (a quest for a later level stays where its level is)
            local lo = 1
            for _, d in ipairs(node.quest.deps or {}) do
                local p = d.T and self.pos[d.T]
                if p and p > lo then lo = p end
            end
            for p = lo, i - 2 do
                local d = Geo.Dist(route[p].loc, node.loc)
                if d and d <= near then
                    -- go to the end of that visit, so stops at one NPC stay together
                    while p + 1 < i do
                        local dn = Geo.Dist(route[p + 1].loc, node.loc)
                        if dn and dn <= near then p = p + 1 else break end
                    end
                    if p < i - 1 then
                        self:unplace(node)
                        self:place(node, p)
                    end
                    break
                end
            end
        end
    end
end

---------------------------------------------------------------------------------------------
-- Collecting quests
---------------------------------------------------------------------------------------------

local function listEntry(m, reason)
    return { id = m.id, name = m.name, level = m.level, minLevel = m.minLevel, needLevel = m.needLevel,
        reason = reason or m.detail, loc = m.pickup, at = m.pickupName, xp = m.xp }
end

-- Models of every quest relevant to the zone, sorted into routable ones and the lists.
local function collect(zoneMap, ctx, lists)
    local Data = ns.Data
    local models, order, undecided, reds = {}, {}, {}, {}
    ctx.campKeys = {} -- camps (mob kinds, objects) the plan's quests use so far
    -- A quest that only needs a level the route will reach: it is built as it will be at that
    -- level and planned after the level-up (`gate` = level-ups from now).
    local function gatedModel(m)
        local ups = ctx.levelUps or {}
        if ctx.dungeon or not m.needLevel or #ups == 0 then return nil end
        local need = m.needLevel
        for _ = 1, 2 do
            local d = need - ctx.level
            if d < 1 or d > #ups then return nil end
            local g = Model.Build(m.id, setmetatable({ level = need }, { __index = ctx }))
            if not g then return nil end
            if g.status == "ok" then
                if g.pickup and g.pickup.map ~= zoneMap and g.pickup.map ~= ctx.startMap then return nil end
                g.gate, g.needLevel, g.deps = d, need, m.deps
                return g
            end
            if g.status ~= "later" or not g.needLevel or g.needLevel <= need then return nil end
            need = g.needLevel
        end
        return nil
    end
    local function later(m)
        local g = gatedModel(m)
        if not g then
            lists.later[#lists.later + 1] = listEntry(m)
            return
        end
        models[m.id] = g
        order[#order + 1] = g
        for _, t in ipairs(g.tasks) do
            if t.key then ctx.campKeys[t.key] = true end
        end
    end
    local function consider(id, m)
        if not m then return end
        models[id] = m
        local entry = ctx.log[id]
        -- A skipped quest stays out of the route, unless it got done anyway: then only the
        -- turn-in is left, and that is worth planning.
        if ctx.ignored and ctx.ignored[id] and not (entry and entry.isComplete and m.status == "ok") then
            lists.ignored[#lists.ignored + 1] = listEntry(m, "you skipped it")
        elseif m.status == "ok" then
            if m.pickup and not ctx.dungeon and m.pickup.map ~= zoneMap and m.pickup.map ~= ctx.startMap then
                lists.elsewhere[#lists.elsewhere + 1] = listEntry(m)
            else
                order[#order + 1] = m
                for _, t in ipairs(m.tasks) do
                    if t.key then ctx.campKeys[t.key] = true end -- later quests prefer these mobs
                end
            end
        elseif m.status == "later" and m.red and not m.blocked and #m.tasks > 0 then
            reds[#reds + 1] = m -- decided below, once we know where the plan goes
        elseif m.status == "later" then later(m)
        elseif m.status == "group" then lists.group[#lists.group + 1] = listEntry(m)
        elseif m.status == "unconfirmed" then lists.unconfirmed[#lists.unconfirmed + 1] = listEntry(m)
        elseif m.status == "unlocated" or m.status == "item" then lists.unlocated[#lists.unlocated + 1] = listEntry(m)
        end
    end
    -- What to look at: the zone's quests, or for a dungeon its own quests and everything that
    -- has to be done first to get them (their prerequisite chains, wherever those are).
    local entries = Data.QuestsInZone(zoneMap) or {}
    if ctx.dungeon then
        entries = {}
        local added = {}
        local function add(id, depth)
            if added[id] or depth > Planner.PREREQ_DEPTH then return end
            added[id] = true
            entries[#entries + 1] = { id = id }
            local q = Data.GetQuest(id)
            if not q or (ctx.avail.completed or {})[id] then return end
            for _, list in ipairs({ q.preAll, q.preAny }) do
                for _, pre in ipairs(list) do
                    if not (ctx.avail.completed or {})[pre] then add(pre, depth + 1) end
                end
            end
        end
        for _, id in ipairs(ctx.dungeon.quests) do add(id, 0) end
        table.sort(entries, function(a, b) return a.id < b.id end)
    end
    local seen = {}
    for _, e in ipairs(entries) do
        if ctx.checkpoint then ctx.checkpoint() end
        local id = e.id
        seen[id] = true
        if ctx.log[id] then
            consider(id, Model.Build(id, ctx))
        else
            local ok, reason = Data.IsAvailable(id, ctx.avail)
            if ok then
                consider(id, Model.Build(id, ctx))
            elseif reason and reason:find("^prerequisite") then
                undecided[#undecided + 1] = id
            end
        end
        if ctx.checkpoint then ctx.checkpoint() end
    end
    -- Quests in the log from elsewhere that are worked or turned in on this map. In an
    -- itinerary (ctx.carried: quests brought along from the zone before), a finished one is
    -- considered wherever its turn-in is: a city on the way is worth the stop, anything else
    -- is dropped by the usual value check.
    for id, entry in pairs(ctx.log) do
        if not seen[id] and not ctx.dungeon then
            local m = Model.Build(id, ctx)
            local here = m and m.turnin and m.turnin.map == zoneMap
            for _, t in ipairs(m and m.tasks or {}) do
                if t.loc and t.loc.map == zoneMap then here = true end
            end
            if not here and m and ctx.carried and ctx.carried[id] and entry.isComplete and m.turnin then here = true end
            if here then consider(id, m) end
        end
    end
    -- A red quest normally waits. But when everything it asks for is in a camp another quest
    -- takes us to anyway (the same mobs, or the same spot), it comes along: the mobs are being
    -- fought either way.
    do
        local keys, spots = {}, {}
        for _, m in ipairs(order) do
            for _, t in ipairs(m.tasks) do
                if t.key then keys[t.key] = true end
                if t.loc then spots[#spots + 1] = t.loc end
            end
        end
        for i, red in ipairs(reds) do
            -- build it again now that the plan's camps are known, so its drops are taken
            -- from the mobs we will be killing anyway
            local m = Model.Build(red.id, ctx) or red
            reds[i], models[m.id] = m, m
            local shared, total = 0, #m.tasks
            for _, t in ipairs(m.tasks) do
                local here = t.key and keys[t.key] or false
                if not here and t.loc then
                    for _, spot in ipairs(spots) do
                        local d = Geo.Dist(spot, t.loc)
                        if d and d <= Planner.ON_THE_WAY_YARDS then here = true; break end
                    end
                end
                if here then shared = shared + 1 end
            end
            -- at least half of what it asks for is in camps we visit anyway
            local along = m.red and not m.blocked and m.status == "later" and total > 0 and shared >= 1 and shared * 2 >= total
            if along then
                m.status, m.alongside = "ok", true
                order[#order + 1] = m
                for _, t in ipairs(m.tasks) do
                    if t.key then keys[t.key] = true end
                    if t.loc then spots[#spots + 1] = t.loc end
                end
            else
                later(m)
            end
        end
    end

    -- On the way: when the zone's quests send us into another zone, quests that start right
    -- where we will be standing there are worth a look too (a letter found in the camp we
    -- clear, a prisoner next to it). They are added as candidates; the usual value check
    -- decides whether they stay.
    if not ctx.dungeon then
        local stops, maps = {}, {}
        for _, m in ipairs(order) do
            for _, t in ipairs(m.tasks) do
                if t.loc and t.loc.map and t.loc.map ~= zoneMap then stops[#stops + 1] = t.loc; maps[t.loc.map] = true end
            end
        end
        for map in pairs(maps) do
            for _, e in ipairs(Data.QuestsInZone(map) or {}) do
                local id = e.id
                if e.giverInZone and not seen[id] and not models[id] and not ctx.log[id] and not (ctx.ignored and ctx.ignored[id]) then
                    seen[id] = true
                    if Data.IsAvailable(id, ctx.avail) then
                        local m = Model.Build(id, ctx)
                        local near = false
                        if m and m.status == "ok" and m.pickup then
                            for _, stop in ipairs(stops) do
                                local d = Geo.Dist(stop, m.pickup)
                                if d and d <= Planner.ON_THE_WAY_YARDS then near = true; break end
                            end
                        end
                        if near then
                            m.onTheWay = true
                            models[id] = m
                            order[#order + 1] = m
                        end
                    end
                end
                if ctx.checkpoint then ctx.checkpoint() end
            end
        end
    end

    -- Follow-ups: quests whose only obstacle is a prerequisite that is in the plan.
    local assumed = setmetatable({}, { __index = ctx.avail.completed or {} })
    local avail2 = {}
    for k, v in pairs(ctx.avail) do avail2[k] = v end
    avail2.completed = assumed
    for _ = 1, ctx.dungeon and Planner.PREREQ_DEPTH or Planner.CHAIN_ROUNDS do
        if #undecided == 0 then break end
        for _, m in ipairs(order) do assumed[m.id] = true end
        local still, progress = {}, false
        for _, id in ipairs(undecided) do
            if ctx.checkpoint then ctx.checkpoint() end
            if Data.IsAvailable(id, avail2) then
                local m = Model.Build(id, ctx)
                if m then
                    m.deps = {}
                    for _, list in ipairs({ m.quest.preAll, m.quest.preAny }) do
                        for _, pre in ipairs(list) do
                            local dep = models[pre]
                            if dep and dep.status == "ok" and not rawget(ctx.avail.completed or {}, pre) then
                                m.deps[#m.deps + 1] = dep
                            end
                        end
                    end
                    consider(id, m)
                    progress = true
                end
            else
                still[#still + 1] = id
            end
        end
        undecided = still
        if not progress then break end
    end
    ctx.campKeys = nil
    return order, models
end

---------------------------------------------------------------------------------------------
-- Planning
---------------------------------------------------------------------------------------------

local function ready(r, m)
    for _, d in ipairs(m.deps or {}) do
        if not r.routed[d] then return false end
    end
    return true
end

local function exclusiveWith(m, routedIds)
    for _, ex in ipairs(m.quest.exclusive) do
        if routedIds[ex] then return true end
    end
    return false
end


local function describe(r, plan)
    local route = r.route
    local steps, order = {}, {}
    local t, xp = plan.overhead, 0
    local pool = r.restedBonus
    local ups, d, nextUp = r.ups, 0, r.ups[1]
    for i = 2, #route do
        local node = route[i]
        local travel = r:tt(route[i - 1], node)
        local step = { loc = node.loc, travel = travel }
        local lv = d > 0 and (r.level + d) or nil
        if node.kind == "W" then
            local seconds, killXP, kills, workAs = taskTotals(node, nil, lv, r.fix)
            step.workAs = workAs -- the kind of work the step-time model takes it for (see ns.Tracker)
            local first = node.reqs[1].task
            local rested = min(killXP, pool)
            pool = pool - rested
            step.kind, step.action, step.seconds, step.xp = "work", ACTION[first.kind] or "do", seconds, killXP + rested
            step.restedXP = rested > 0 and rested or nil
            step.group = needsGroup(node) or nil
            step.target, step.from, step.kills = first.label, first.from, kills > 0 and kills or nil
            step.mobLevel = first.mobLevel    -- for the step log only
            step.quests, step.parts = {}, {}
            local listed = {}
            for _, req in ipairs(node.reqs) do
                if not listed[req.quest.id] then
                    listed[req.quest.id] = true
                    step.quests[#step.quests + 1] = { id = req.quest.id, name = req.quest.name, level = req.quest.level }
                end
                step.parts[#step.parts + 1] = { quest = req.quest.id, index = req.task.index, label = req.task.label,
                    need = req.task.need, have = req.task.have, total = req.task.total, action = ACTION[req.task.kind] or "do",
                    guessed = req.task.countGuessed, rate = req.task.rate }
            end
            order[#order + 1] = "W:" .. node.key
        else
            local m = node.quest
            step.kind = node.kind == "P" and "accept" or "turnin"
            step.action, step.seconds = step.kind, Cost.INTERACT_SECONDS * r.talk
            step.xp = node.kind == "T" and (lv and Model.QuestXPAt(m, lv) or (m.xp or 0)) or 0
            step.needLevel = m.gate and (r.level + m.gate) or nil
            step.target = node.kind == "P" and m.pickupName or m.turninName
            step.guessed = node.kind == "T" and m.turninGuessed or nil
            step.quests = { { id = m.id, name = m.name, level = m.level } }
            step.group = m.elite or nil
            step.xpSource, step.xpLow, step.xpHigh = m.xpSource, m.xpLow, m.xpHigh
            order[#order + 1] = (node.kind == "P" and "P:" or "T:") .. m.id
        end
        -- The times above are corrected by what finished steps have taught (see newRoute). The
        -- times as first planned stay on the step: the step-time model is fitted against those.
        if r.fix then
            local rawTravel = travel / r.travelFactor
            local rawSeconds = node.kind == "W" and (taskTotals(node, nil, lv)) or Cost.INTERACT_SECONDS
            if rawTravel + rawSeconds > 0 then
                step.rawTravel, step.rawSeconds = rawTravel, rawSeconds
                step.factor = (travel + step.seconds) / (rawTravel + rawSeconds)
            end
        end
        t, xp = t + travel + step.seconds, xp + step.xp
        step.t, step.cumXP = t, xp
        while nextUp and xp >= nextUp do d = d + 1; nextUp = ups[d + 1] end
        if d > 0 and (r.level + d) ~= (lv or r.level) then step.levelUp = r.level + d end -- this step levels us up
        steps[#steps + 1] = step
    end
    plan.steps, plan.order = steps, order
    plan.seconds, plan.xp = t, xp
    -- Best moment to leave: the prefix with the highest XP per second, judged on at least
    -- MIN_HORIZON of play (time left over in a short zone earns nothing).
    local horizon = min(Planner.MIN_HORIZON, max(t, 1))
    local peak, peakRate = #steps, 0
    for i, step in ipairs(steps) do
        if step.xp > 0 then
            local rate = step.cumXP / max(step.t, horizon)
            if rate > peakRate then peak, peakRate = i, rate end
        end
    end
    plan.peak = peak
    plan.rate = peakRate * 3600                                   -- XP per hour, leaving at the best moment
    plan.score = (#steps > 0) and steps[peak].cumXP / max(steps[peak].t, Planner.MIN_HORIZON) * 3600 or 0
    plan.fullRate = t > 0 and xp / t * 3600 or 0
    -- The slow tail: the last stretch of the route whose own rate is well under the peak.
    local tailStart, sufXP, sufT = #steps + 1, 0, 0
    for i = #steps, 2, -1 do
        sufXP, sufT = sufXP + steps[i].xp, sufT + steps[i].travel + steps[i].seconds
        if sufXP / max(sufT, 1) < peakRate * Planner.TAIL_RATIO then tailStart = i else break end
    end
    plan.tailStart = tailStart
    for i, step in ipairs(steps) do step.tail = i >= tailStart end
    return plan
end

--- Plan a zone.
--- ctx = { level, restedBonus, xpBonus, pace, stepModel (ns.Learn's step-time model; optional), start (location), startMap, travel (ns.Travel object),
---         log = { [questId] = entry }, logCount, capacity, avail (context for Data.IsAvailable),
---         ignored = { [questId] = true }, tagOf, checkpoint, near,
---         progress = optional function(stage, done, total): told "search" round of rounds and
---                    "order" (the tidy-up); it only listens }
--- opts = { seed = order of a previous plan (kept as is; new quests are added to it),
---          overhead = seconds before the first step (zone switch) }
--- Returns { zone, steps, order, rate, score, peak, seconds, xp, lists, quests }.
function Planner.Plan(zoneMap, ctx, opts)
    opts = opts or {}
    local checkpoint = ctx.checkpoint
    local lists = { elsewhere = {}, later = {}, group = {}, skipped = {}, unlocated = {}, ignored = {}, unconfirmed = {} }
    ctx.near = ctx.near or ctx.start
    local candidates, _ = collect(zoneMap, ctx, lists)
    -- Always in the same order: a table keyed by quest models is walked in memory order, which
    -- differs from one run to the next, and the first quest tried at a camp decides where
    -- that camp's stop is.
    table.sort(candidates, function(a, b) return a.id < b.id end)
    local r = newRoute(ctx)
    for _, m in ipairs(candidates) do
        if m.gate then r.gated = true end
    end
    local remaining, routedIds = {}, {}
    for _, m in ipairs(candidates) do remaining[m] = true end

    -- Debug view: with ctx.trace set to this zone, every round of the search is recorded as a
    -- frame (the route's stops as map points, what was taken out, what the route is worth).
    -- (A dungeon plan is not searched: its frames are the route as built and the final one.)
    local trace = (ctx.trace ~= nil and (ctx.trace == zoneMap or ctx.dungeon ~= nil) and not opts.seed) and {} or nil
    local function frame(kind, info)
        if not trace then return end
        local points, quests = {}, 0
        for i, node in ipairs(r.route) do
            local l = node.loc or {}
            points[i] = { l.map, l.mx, l.my, node.kind }
        end
        for _ in pairs(r.routed) do quests = quests + 1 end
        local f = info or {}
        f.kind, f.points, f.quests = kind, points, quests
        f.worth = r:worth(opts.overhead) * 3600
        f.score = r:score(opts.overhead) * 3600
        trace[#trace + 1] = f
    end

    local function commit(m)
        r:try(m, true)
        remaining[m] = nil
        routedIds[m.id] = true
    end

    -- Add what is left, one quest at a time: always the one with the best XP per added second.
    -- With `regretWeight`, a quest that would lose much by waiting (its good place may be
    -- taken) goes earlier. With `floorRatio`, quests paying less than that stay out. For a
    -- dungeon (`leadUp`), the quests leading up to it are placed first, then the dungeon's own
    -- quests around the one run.
    local function fill(regretWeight, floorRatio, leadUp, fresh)
        local parked, retried, scans = {}, false, 0
        while true do
            local best, bestKey
            scans = scans + 1
            for _, m in ipairs(candidates) do
                -- In a search round (`fresh` = the quests just taken out) a quest that was
                -- already out of the route is looked at once per round (OUTSIDERS = "once"),
                -- or never in the second pass ("noretry"): it rarely comes back, and
                -- retrying it on every pass was over half of the search's work.
                local outsider = fresh and not fresh[m]
                local skip = outsider and ((Planner.OUTSIDERS == "once" and scans > 1)
                    or (Planner.OUTSIDERS == "noretry" and retried))
                if not skip and remaining[m] and not parked[m] and not exclusiveWith(m, routedIds) and ready(r, m)
                    and not (leadUp and m.dungeon) then
                    local added, gain, regret = r:try(m, false)
                    if added then
                        local ratio = gain / max(added, 1)
                        -- (a quest already finished in the log always goes back in: only the
                        -- usual check at the end may drop its turn-in)
                        local entry = ctx.log[m.id]
                        if floorRatio and ratio < floorRatio and not (entry and entry.isComplete) then
                            parked[m] = true
                        else
                            local key = ratio
                            if regretWeight > 0 then key = ratio + regretWeight * (ratio - gain / max(added + regret, 1)) end
                            if not best or key > bestKey then best, bestKey = m, key end -- ties: the lower id
                        end
                    end
                end
                if checkpoint then checkpoint() end
            end
            if best then
                commit(best)
            elseif leadUp then
                leadUp = false
            elseif next(parked) and not retried then
                parked, retried = {}, true -- a quest too slow before may share a camp by now
            else
                break
            end
        end
    end

    -- Search (adaptive large-neighbourhood search). Each round takes a few quests out of the
    -- route and puts them back, or leaves them out when they no longer pay. A round is kept
    -- when the route is worth more; early on also when it is worth slightly less, so the
    -- search can leave a dead end (the allowance shrinks to nothing). Ways to choose what to
    -- take out, and how eagerly to put back quests with few good places, are picked by how
    -- well each has worked so far. Random numbers are seeded by the input: the same situation
    -- always gives the same plan.
    local function search(rounds)
        local seed = (zoneMap % 100000) * 7919 + (ctx.level or 1) * 104729 + #candidates * 31 + 1
        local function rand(n)
            seed = (seed * 16807) % 2147483647
            if n then return seed % n + 1 end
            return seed / 2147483647
        end
        local function pick(weights)
            local total = 0
            for i = 1, #weights do total = total + weights[i] end
            local x = rand() * total
            for i = 1, #weights do
                x = x - weights[i]
                if x <= 0 then return i end
            end
            return #weights
        end
        local removed, fresh
        local function takeOut(m)
            if not r.routed[m] then return end
            if trace then
                removed.names[#removed.names + 1] = m.name
                for _, l in ipairs({ m.pickup or false, m.turnin or false }) do
                    if l then removed.points[#removed.points + 1] = { l.map, l.mx, l.my } end
                end
                for _, w in ipairs(m.W or {}) do
                    if w.loc then removed.points[#removed.points + 1] = { w.loc.map, w.loc.mx, w.loc.my } end
                end
            end
            local after = {}
            for _, d in ipairs(m.dependents or {}) do after[#after + 1] = d end
            for _, d in ipairs(after) do takeOut(d) end -- follow-ups cannot stay without it
            r:removeQuest(m)
            fresh[m] = true
            remaining[m], routedIds[m.id] = true, nil
        end
        local function stopsOf(m)
            local nodes = {}
            if m.P then nodes[#nodes + 1] = m.P end
            for _, w in ipairs(m.W or {}) do nodes[#nodes + 1] = w end
            if m.T then nodes[#nodes + 1] = m.T end
            return nodes
        end
        local DESTROY = {
            function(list, k) -- any quests
                for _ = 1, k do takeOut(list[rand(#list)]) end
            end,
            function(list, k) -- quests close to each other: they compete for the same places
                local from = stopsOf(list[rand(#list)])
                local near = {}
                for _, m in ipairs(list) do
                    local d = huge
                    for _, a in ipairs(stopsOf(m)) do
                        for _, b in ipairs(from) do
                            local t = a == b and 0 or r:tt(a, b)
                            if t < d then d = t end
                        end
                    end
                    near[#near + 1] = { m, d }
                end
                table.sort(near, function(a, b) if a[2] ~= b[2] then return a[2] < b[2] end return a[1].id < b[1].id end)
                for i = 1, min(k, #near) do takeOut(near[i][1]) end
            end,
            function(list, k) -- the quests that pay least for their time
                local t0, x0 = r:totals()
                local poor = {}
                for _, m in ipairs(list) do
                    local t1, x1 = r:totals(m)
                    poor[#poor + 1] = { m, (x0 - x1) / max(t0 - t1, 1) }
                    if checkpoint then checkpoint() end
                end
                table.sort(poor, function(a, b) if a[2] ~= b[2] then return a[2] < b[2] end return a[1].id < b[1].id end)
                for _ = 1, k do
                    local i = floor(rand() ^ 3 * #poor) + 1 -- mostly from the poor end
                    takeOut(poor[i][1])
                end
            end,
            function(_, k) -- everything on one stretch of the route
                local route = r.route
                local first = 1 + rand(max(1, #route - 1))
                local hit = {}
                for p = first, min(#route, first + 2 * k - 1) do
                    local node = route[p]
                    if node.kind == "W" then
                        for _, req in ipairs(node.reqs) do hit[#hit + 1] = req.quest end
                    elseif node.quest then
                        hit[#hit + 1] = node.quest
                    end
                end
                for _, m in ipairs(hit) do takeOut(m) end
            end,
        }
        local DESTROY_NAME = { "any quests", "quests close together", "the lowest paying", "one stretch of the route" }
        local REGRET = { 0, 1, 2.5 }
        local dw, rw = { 1, 1, 1, 1 }, { 1, 1, 1 }
        local overhead = opts.overhead
        local cur, curWorth = r:snapshot(), r:worth(overhead)
        local best, bestWorth = cur, curWorth
        for round = 1, rounds do
            if ctx.progress then ctx.progress("search", round, rounds) end
            local list = {}
            for _, m in ipairs(candidates) do
                if r.routed[m] then list[#list + 1] = m end
            end
            if #list < 2 then break end
            local k = min(8, 1 + rand(max(2, floor(#list * 0.3))))
            local di, ri = pick(dw), pick(rw)
            -- what a quest must pay to go back in: the same share of the route's rate under
            -- which a quest is dropped anyway (the rate before anything was taken out)
            local t, x = r:totals()
            removed = { names = {}, points = {} }
            fresh = {}
            DESTROY[di](list, k)
            fill(REGRET[ri], Planner.PRUNE_RATIO * x / max(t, 1), nil, Planner.OUTSIDERS and fresh)
            local worth = r:worth(overhead)
            local reward = 0.05
            if trace then
                local kind = worth > bestWorth * (1 + 1e-9) and "best" or (worth > curWorth * (1 + 1e-9) and "better"
                    or (worth >= curWorth * (1 - Planner.SEARCH_TEMPERATURE * (1 - round / rounds)) and "kept" or "rejected"))
                frame(kind, { round = round, rounds = rounds, took = DESTROY_NAME[di], regret = REGRET[ri],
                    out = removed.points, names = removed.names, best = math.max(bestWorth, worth) * 3600 })
            end
            if worth > bestWorth * (1 + 1e-9) then
                cur, curWorth = r:snapshot(), worth
                best, bestWorth, reward = cur, worth, 3
            elseif worth > curWorth * (1 + 1e-9) then
                cur, curWorth, reward = r:snapshot(), worth, 1
            elseif worth >= curWorth * (1 - Planner.SEARCH_TEMPERATURE * (1 - round / rounds)) then
                cur, curWorth, reward = r:snapshot(), worth, 0.3
            else
                r:restore(cur, candidates)
                for _, m in ipairs(candidates) do
                    remaining[m] = not r.routed[m] or nil
                    routedIds[m.id] = r.routed[m] or nil
                end
            end
            dw[di], rw[ri] = 0.8 * dw[di] + 0.2 * reward, 0.8 * rw[ri] + 0.2 * reward
            if checkpoint then checkpoint() end
        end
        r:restore(best, candidates)
        for _, m in ipairs(candidates) do
            remaining[m] = not r.routed[m] or nil
            routedIds[m.id] = r.routed[m] or nil
        end
    end

    -- Keep a previous order: rebuild the route stop by stop from its keys, leaving out what
    -- is done or gone. Quests new since then are added by the greedy step below.
    if opts.seed then
        local byId = {}
        for _, m in ipairs(candidates) do byId[m.id] = m end
        local open = {} -- quests whose P is placed (or that need none) and whose T is not
        for _, m in ipairs(candidates) do
            if not m.pickup then m.W = {}; open[m] = true end
        end
        local function append(node)
            r.route[#r.route + 1] = node
            r.pos[node] = #r.route
            r.ver = (r.ver or 0) + 1
        end
        local function work(m, task, key)
            local node = r.taskNodes[key]
            if not node then
                node = r:node("W", task.loc, key)
                node.mob, node.reqs = task.kills ~= nil, {}
                r.taskNodes[key] = node
                append(node)
            end
            node.reqs[#node.reqs + 1] = { quest = m, task = task }
            r.ver = (r.ver or 0) + 1
            m.W[#m.W + 1] = node
            task.placed = true
        end
        for _, key in ipairs(opts.seed) do
            local kind, rest = key:match("^(%a):(.+)$")
            if kind == "P" then
                local m = byId[tonumber(rest)]
                if m and m.pickup and remaining[m] and not m.P and ready(r, m) then
                    m.P = r:node("P", m.pickup)
                    m.P.quest, m.W = m, {}
                    append(m.P)
                    open[m] = true
                end
            elseif kind == "W" then
                for _, m in ipairs(candidates) do
                    if open[m] then
                        for _, task in ipairs(m.tasks) do
                            if not task.placed and (task.key == rest or (task.key .. "#" .. m.id) == rest) then work(m, task, rest) end
                        end
                    end
                end
            elseif kind == "T" then
                local m = byId[tonumber(rest)]
                if m and open[m] then
                    for _, task in ipairs(m.tasks) do
                        if not task.placed then work(m, task, task.key .. "#" .. m.id) end
                    end
                    m.T = r:node("T", m.turnin)
                    m.T.quest = m
                    append(m.T)
                    open[m] = nil
                    r.routed[m], remaining[m], routedIds[m.id] = true, nil, true
                    for _, d in ipairs(m.deps or {}) do
                        d.dependents = d.dependents or {}
                        d.dependents[#d.dependents + 1] = m
                    end
                end
            end
        end
        -- A quest started in the old order but not finished there: take it out again and let
        -- the greedy step place it.
        for m in pairs(open) do
            if m.P or #(m.W or {}) > 0 then
                r:removeQuest(m)
                for _, task in ipairs(m.tasks) do task.placed = nil end
            else
                m.W = nil
            end
        end
    end

    fill(0, nil, ctx.dungeon ~= nil)
    local searched, unsearched = false, nil
    if not opts.seed then
        r:improve(Planner.IMPROVE_PASSES, checkpoint, 1)
        frame("start")
        -- A dungeon plan is one run with its lead-up: there is little to search.
        local rounds = ctx.searchRounds or Planner.SEARCH_ITERATIONS
        if rounds > 0 and not ctx.dungeon then
            unsearched = r:snapshot() -- the route as it would be without the search (see the end)
            search(rounds)
            searched = true
        end
    end

    -- Tidy the route as it stands and describe it as a plan: list what stayed out, drop slow
    -- quests, batch accepts, shorten, solve short stretches exactly. Works on its own copy of
    -- the lists, so it can be run on more than one route.
    local collected = lists
    local function finish(searched)
        local lists = {}
        for name, list in pairs(collected) do
            local copy = {}
            for i, e in ipairs(list) do copy[i] = e end
            lists[name] = copy
        end
        for _, m in ipairs(candidates) do
            if remaining[m] and not exclusiveWith(m, routedIds) then
                -- after a search, a quest that fits but stayed out is one that did not pay
                local added, gain
                if searched and ready(r, m) then added, gain = r:try(m, false) end
                if m.gate then
                    lists.later[#lists.later + 1] = listEntry(m) -- the route does not reach its level (or not in time)
                elseif added then
                    lists.skipped[#lists.skipped + 1] = listEntry(m,
                        string.format("slow: about %d XP per hour here", floor(gain / max(added, 1) * 3600)))
                else
                    lists.unlocated[#lists.unlocated + 1] = listEntry(m, "could not be placed in the route")
                end
            end
        end


        -- Drop quests that pay far less per second than the rest of the route does without them. A quest that others
        -- in the route depend on stays. Quests already in the log are dropped the same way: the
        -- plan simply does not spend time on them.
        local nRouted = 0
        for _ in pairs(r.routed) do nRouted = nRouted + 1 end
        while nRouted > 1 do
            local t0, x0 = r:totals()
            if t0 <= 0 then break end
            local worst, worstRatio
            for _, m in ipairs(candidates) do
                if r.routed[m] and #(m.dependents or {}) == 0 then
                    local t1, x1 = r:totals(m)
                    local ratio = (x0 - x1) / max(t0 - t1, 1)
                    local rest = x1 / max(t1, 1) -- what the route earns per second without this quest
                    if ratio < rest * Planner.PRUNE_RATIO and (not worst or ratio < worstRatio
                        or (ratio == worstRatio and m.id < worst.id)) then
                        worst, worstRatio = m, ratio
                    end
                end
                if checkpoint then checkpoint() end
            end
            if not worst then break end
            lists.skipped[#lists.skipped + 1] = listEntry(worst,
                string.format("slow: about %d XP per hour here", floor(worstRatio * 3600)))
            r:removeQuest(worst)
            nRouted = nRouted - 1
        end

        if not opts.seed then
            if ctx.progress then ctx.progress("order") end
            r:batchPickups()
            -- Shorter is not always better: batching turn-ins saves walking but pays out later.
            -- Try shorter orders (runs of stops moved together). A move is kept unless it costs
            -- more than a few percent of the peak XP per hour: doing the work at a camp while we
            -- are there beats coming back for it, even if a turn-in then pays out a little later.
            local before, order = r:score(opts.overhead), {}
            for i, node in ipairs(r.route) do order[i] = node end
            local floor_ = before * (1 - Planner.SCORE_GIVE)
            r:improve(Planner.IMPROVE_PASSES, checkpoint, Planner.SEGMENT_MOVES, { overhead = opts.overhead, floor = floor_ })
            if Planner.EXACT_WINDOW >= 3 and not ctx.dungeon then
                r:exactWindows(Planner.EXACT_WINDOW, opts.overhead, checkpoint)
            end
            r:batchPickups()
            if r:score(opts.overhead) < floor_ - 1e-9 then -- cannot happen move by move; kept as a safeguard
                for node in pairs(r.pos) do r.pos[node] = nil end
                r.route = order
                r:reindex(1)
            end
        end

        -- Dropping and moving stops can push a level-up back: a quest left before the level it
        -- needs comes out again (with what follows from it) and waits.
        while true do
            local m = r:brokenGate()
            if not m then break end
            local function out(q)
                local after = {}
                for _, d in ipairs(q.dependents or {}) do after[#after + 1] = d end
                for _, d in ipairs(after) do out(d) end
                if r.routed[q] then
                    r:removeQuest(q)
                    nRouted = nRouted - 1
                    lists.later[#lists.later + 1] = listEntry(q, q.gate and nil or "follows a quest that waits for a level")
                end
            end
            out(m)
        end

        local plan = { zone = zoneMap, lists = lists, overhead = opts.overhead or 0, quests = nRouted }
        describe(r, plan)
        frame("final", { unsearched = unsearched ~= nil and not searched or nil })
        -- Log space: quests held at once along the route.
        local held, peakHeld = ctx.logCount or 0, ctx.logCount or 0
        for _, step in ipairs(plan.steps) do
            if step.kind == "accept" then held = held + 1 elseif step.kind == "turnin" then held = held - 1 end
            if held > peakHeld then peakHeld = held end
        end
        plan.logFull = ctx.capacity and peakHeld > ctx.capacity or false
        for _, list in pairs(lists) do table.sort(list, function(a, b) return a.id < b.id end) end
        return plan
    end

    local plan = finish(searched)
    -- The search maximises the route's worth before the tidy-up, and the tidy-up can undo part
    -- of that. So the route as it was before the search is tidied the same way, and the plan
    -- that scores higher is the answer: a searched plan is never worse than a plain one.
    if unsearched then
        r:restore(unsearched, candidates)
        for _, m in ipairs(candidates) do
            remaining[m] = not r.routed[m] or nil
            routedIds[m.id] = r.routed[m] or nil
        end
        local plain = finish(false)
        if plain.score > plan.score then
            plan = plain
            if trace then remove(trace, #trace - 1) end -- the searched route's last frame goes
        elseif trace then
            trace[#trace] = nil
        end
    end
    plan.trace = trace
    return plan
end
