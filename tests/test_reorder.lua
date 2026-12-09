-- tests/test_reorder.lua: the whole-route reorder (Planner.REORDER_K, Search.REORDER_BEST; R:reorder and
-- R:reorderOrders). Made-up routes (where a brute force over every order can be had) and the real data.
local H, M = ...
local test, eq, ok, near = H.test, H.eq, H.ok, H.near

local O_ = require("objective_env")(H, M)
local data, state, with, captured, order = O_.data, O_.state, O_.with, O_.captured, O_.order
local randomMove, wellFormed = O_.randomMove, O_.wellFormed

-- A draw from 1 .. n, the same every run.
local function lcg(seed)
    local s = seed
    return function(n)
        s = (s * 16807) % 2147483647
        return s % n + 1
    end
end

-- Travel is the distance, a third longer going left (so the way round matters), and a second more.
local function travelSeconds(a, b)
    local dx, dy = a.x - b.x, a.y - b.y
    return math.sqrt(dx * dx + dy * dy) * (a.x < b.x and 1 or 1.3) + 1
end

-- A route of made-up quests in a random order that keeps the rules. spec.quests = how many (each has a turn-in,
-- maybe an accept, maybe work at a camp), spec.maxStops = no more stops than that, spec.share = three camps
-- shared by all the quests, spec.pool = the rested pool (kills then pay XP; else the work only takes time).
-- Some quests follow another (then they have an accept). Quests and camps may make an order with no way
-- through (a camp shared with a follow-up's earlier quest): then the quests are drawn again.
local function made(draw, spec)
    local P = data().Planner
    for _ = 1, 500 do
        local r = P.NewRoute({ travel = { Seconds = function(_, a, b) return travelSeconds(a, b) end },
            start = { x = 50, y = 50 }, level = 10, levelUps = {}, restedBonus = spec.pool or 0 })
        local quests, stops, camps = {}, {}, {}
        for q = 1, spec.quests do
            local m = { id = q, name = "q" .. q, xp = 100 + draw(300), deps = {}, dependents = {} }
            local dep = q > 1 and draw(3) == 1 and quests[draw(q - 1)] or nil
            local hasP, hasW = dep ~= nil or draw(2) == 1, draw(3) <= 2
            local camp = hasW and (spec.share and draw(3) or ("own" .. q)) or nil
            local need = 1 + (hasP and 1 or 0) + ((camp and not camps[camp]) and 1 or 0)
            if spec.maxStops and #stops + need > spec.maxStops then break end
            quests[#quests + 1] = m
            if dep then
                m.deps[1] = dep
                dep.dependents[#dep.dependents + 1] = m
            end
            if hasP then
                m.P = r:node("P", { x = draw(100), y = draw(100) }, "P" .. q)
                m.P.quest = m
                stops[#stops + 1] = m.P
            end
            if camp then
                local node = camps[camp]
                if not node then
                    node = r:node("W", { x = draw(100), y = draw(100) }, "W" .. camp)
                    node.reqs, node.mob = {}, spec.pool and true or nil
                    camps[camp] = node
                    stops[#stops + 1] = node
                end
                local task
                if spec.pool then
                    task = { kind = "kill", kills = 2 + draw(4), cycle = 5 + draw(20), xpPerKill = 10 + draw(30), wait = 0 }
                else
                    task = { kind = "object", seconds = 20 + draw(100) }
                end
                node.reqs[#node.reqs + 1] = { quest = m, task = task }
                m.W = { node }
            end
            m.T = r:node("T", { x = draw(100), y = draw(100) }, "T" .. q)
            m.T.quest = m
            stops[#stops + 1] = m.T
        end
        -- a random order that keeps the rules: of the stops with everything before them placed, any
        local before = {}
        for _, s in ipairs(stops) do
            before[s] = {}
            for _, u in ipairs(stops) do
                if u ~= s and P.MustPrecede(u, s) then before[s][#before[s] + 1] = u end
            end
        end
        local placed, sequence, stuck = {}, {}, false
        for _ = 1, #stops do
            local ready = {}
            for _, s in ipairs(stops) do
                if not placed[s] then
                    local free = true
                    for _, u in ipairs(before[s]) do
                        if not placed[u] then free = false; break end
                    end
                    if free then ready[#ready + 1] = s end
                end
            end
            if #ready == 0 then stuck = true; break end
            local pick = ready[draw(#ready)]
            placed[pick] = true
            sequence[#sequence + 1] = pick
        end
        if not stuck and #sequence >= 4 then
            for _, s in ipairs(sequence) do r.route[#r.route + 1] = s end
            for _, m in ipairs(quests) do r.routed[m] = true end
            r:reindex(1)
            ok(r:valid(), "the made-up route keeps the rules")
            return r
        end
    end
    error("no made-up route in 500 tries")
end

local function original(r)
    local t = {}
    for i, node in ipairs(r.route) do t[i] = node end
    return t
end

-- Put the stops in `order` (order[L] = the index in `orig` of the stop for route index L + 1).
local function write(r, orig, ord)
    for L = 1, #ord do r.route[L + 1] = orig[ord[L]] end
    r:reindex(2)
end

local function identity(n)
    local t = {}
    for L = 1, n - 1 do t[L] = L + 1 end
    return t
end

-- The shortest time and the best score over every order that keeps the rules and, with k, in which a stop
-- at least k places before another stays before it. Leaves the route as it was.
local function brute(r, orig, k)
    local P = data().Planner
    local n = #orig
    local preds = {}
    for v = 2, n do
        preds[v] = {}
        for u = 2, n do
            if u ~= v and P.MustPrecede(orig[u], orig[v]) then preds[v][#preds[v] + 1] = u end
        end
    end
    local used, bestT, bestS = {}, math.huge, 0
    local function dfs(depth)
        if depth == n - 1 then
            local s, t = r:score(0)
            if t < bestT then bestT = t end
            if s > bestS then bestS = s end
            return
        end
        for v = 2, n do
            if not used[v] then
                local fine = true
                for _, u in ipairs(preds[v]) do
                    if not used[u] then fine = false; break end
                end
                if fine and k then
                    for u = 2, v - k do
                        if not used[u] then fine = false; break end
                    end
                end
                if fine then
                    used[v] = true
                    r.route[depth + 2] = orig[v]
                    dfs(depth + 1)
                    used[v] = nil
                end
            end
        end
    end
    dfs(0)
    for i = 1, n do r.route[i] = orig[i] end
    r:reindex(1)
    return bestT, bestS
end

-- Is `ord` every index 2 .. n once, with every pair at least k apart (by the present indices) in its order?
local function keepsFar(ord, k, n)
    local rank, count = {}, 0
    for L = 1, #ord do
        local v = ord[L]
        if v < 2 or v > n or rank[v] then return false, "not a permutation at " .. L end
        rank[v] = L
        count = count + 1
    end
    if count ~= n - 1 then return false, "stops missing" end
    for u = 2, n do
        for v = u + k, n do
            if rank[u] > rank[v] then return false, "stop " .. u .. " after stop " .. v end
        end
    end
    return true
end

-- k covering the route (or k at least 2 and the brute force limited the same way): the quickest order and
-- the best score are what the brute force finds.
local function againstBrute(seed, spec, k)
    local r = made(lcg(seed), spec)
    local orig = original(r)
    local n = #orig
    local kk = k and math.min(k, n - 1) or nil
    local minT, maxS = brute(r, orig, kk)
    local quick, peak, M_ = r:reorderOrders(k or 99, 0)
    ok(quick, "an order, seed " .. seed)
    eq(M_, n - 1)
    write(r, orig, quick)
    ok(r:valid(), "quick keeps the rules, seed " .. seed)
    local _, t = r:score(0)
    near(t, minT, 1e-6, "the quickest time, seed " .. seed)
    write(r, orig, peak or quick)
    ok(r:valid(), "peak keeps the rules, seed " .. seed)
    local s = r:score(0)
    near(s, maxS, 1e-7 * maxS + 1e-12, "the best score, seed " .. seed)
end

H.suite("Whole-route reorder", function()
    test("off by default", function()
        local ns = data()
        eq(ns.Planner.REORDER_K, nil)
        eq(ns.Search.REORDER_BEST, false)
        eq(ns.Search.REORDER_BEST_K, 4)
    end)

    test("a k that covers the route finds what a brute force over every order finds", function()
        with({ { "Planner", "MIN_HORIZON", 60 } }, function()
            for seed = 1, 6 do
                againstBrute(seed, { quests = 4, maxStops = 7 })
                againstBrute(100 + seed, { quests = 4, maxStops = 7, pool = 150 })
                againstBrute(200 + seed, { quests = 5, maxStops = 7, share = true, pool = 150 })
            end
        end)
    end)

    test("a smaller k finds what a brute force over the orders it covers finds", function()
        with({ { "Planner", "MIN_HORIZON", 60 } }, function()
            for _, k in ipairs({ 2, 3, 4 }) do
                for seed = 1, 4 do
                    againstBrute(300 + seed, { quests = 4, maxStops = 7 }, k)
                    againstBrute(400 + seed, { quests = 5, maxStops = 7, share = true, pool = 150 }, k)
                end
            end
        end)
    end)

    test("every order it gives keeps the rules and every far pair in its order; reorder keeps the route valid", function()
        for trial = 1, 6 do
            local draw = lcg(500 + trial)
            local r = made(draw, { quests = 7 + draw(8), share = trial % 2 == 0, pool = trial % 3 == 0 and 200 or nil })
            local orig = original(r)
            local n = #orig
            for _, k in ipairs({ 2, 3, 4, 6, 8 }) do
                local quick, peak = r:reorderOrders(k, 0)
                ok(quick, "an order at k = " .. k)
                for which, ord in pairs({ quick = quick, peak = peak or false }) do
                    if ord then
                        local fine, why = keepsFar(ord, math.min(k, n - 1, 10), n)
                        ok(fine, which .. " at k = " .. k .. ", trial " .. trial .. ": " .. tostring(why))
                        write(r, orig, ord)
                        ok(r:valid(), which .. " keeps the rules at k = " .. k .. ", trial " .. trial)
                        write(r, orig, identity(n))
                    end
                end
                local before = r:goalWorth(0)
                r:reorder(k, 0)
                ok(r:valid(), "reorder keeps the rules at k = " .. k)
                eq(#r.route, n)
                local seen = {}
                for i = 1, n do seen[r.route[i]] = true end
                for i = 1, n do ok(seen[orig[i]], "the same stops") end
                ok(r:goalWorth(0) >= before - 1e-12, "never worth less at k = " .. k)
                for i = 1, n do
                    eq(r.pos[r.route[i]], i, "pos")
                end
                for i = 1, n do r.route[i] = orig[i] end
                r:reindex(1)
            end
        end
    end)

    -- A route as the planner left it, moved about a little: reorder never makes it worth less, keeps the
    -- rules, creates no stop before its level, and does the same thing from the same route.
    local function onRealRoute(kind, map, extra)
        local sc = captured(state(kind, extra), map)
        local r = sc.r
        local snap0 = r:snapshot()
        local changed = 0
        for trial = 1, 30 do
            sc.restore(snap0)
            local i, len, p = randomMove(r)
            if i then
                r:shift(i, len, p)
                local before, brokenBefore = r:goalWorth(sc.overhead), r:brokenGate()
                local snap = r:snapshot()
                local did = r:reorder(6, sc.overhead)
                ok(r:valid(), kind .. " " .. trial .. ": the rules")
                ok(r:goalWorth(sc.overhead) >= before - 1e-12, kind .. " " .. trial .. ": never worth less")
                if not brokenBefore then ok(not r:brokenGate(), kind .. " " .. trial .. ": no quest before its level") end
                if did then changed = changed + 1 end
                -- the same route again: the same order, and the same work
                local nodes1 = original(r)
                sc.restore(snap)
                local w0 = r.work
                r:reorder(6, sc.overhead)
                local work1 = r.work - w0
                local nodes2 = original(r)
                for k = 1, #nodes1 do ok(nodes1[k] == nodes2[k], kind .. " " .. trial .. ": the same order at " .. k) end
                sc.restore(snap)
                local w1 = r.work
                r:reorder(6, sc.overhead)
                eq(r.work - w1, work1, kind .. " " .. trial .. ": the same work")
            end
        end
        ok(changed > 0, kind .. ": some moved route was put right (" .. changed .. ")")
    end

    test("on the Redridge route moved about: never worse, rules kept, the same every time", function()
        onRealRoute("redridge", 1433)
    end)

    test("on the Goldshire route (quests for later levels) moved about: never worse, no stop before its level", function()
        onRealRoute("goldshire", 1429)
    end)

    test("a stop across the edge of the exact windows: k = 6 finds it, k = 5 and the windows do not", function()
        local ns = data()
        -- Stops 2 .. 14 stand at 10 (i - 1) along a line and each pays 100 XP; stop 5 stands at 95 instead of 40,
        -- and is 100 seconds from everything, except 5 from stop 10 to it and 5 from it to stop 11. So the way
        -- it is, 4 -> 5 -> 6 costs 200 for the 20 of 4 -> 6; between 10 and 11 it costs nothing. Stop 10 is the
        -- accept of the quest stop 11 turns in, so the two stay in order. Stop 5 passes 5 stops to get there:
        -- one more than k = 5 allows, and further than the exact windows of 8 reach (they are at 2 .. 9,
        -- 6 .. 13 and 10 .. 14).
        local r = ns.Planner.NewRoute({ start = { x = 0, tag = 1 }, level = 10, levelUps = {}, restedBonus = 0,
            travel = { Seconds = function(_, a, b)
                if b.tag == 5 then return a.tag == 10 and 5 or 100 end
                if a.tag == 5 then return b.tag == 11 and 5 or 100 end
                return math.abs(a.x - b.x)
            end } })
        local pair = { id = 10, name = "q10", xp = 100, deps = {}, dependents = {} }
        for i = 2, 14 do
            local node = r:node(i == 10 and "P" or "T", { x = i == 5 and 95 or 10 * (i - 1), tag = i }, "S" .. i)
            node.tag = i
            local m = (i == 10 or i == 11) and pair or { id = i, name = "q" .. i, xp = 100, deps = {}, dependents = {} }
            node.quest = m
            if i == 10 then m.P = node else m.T = node end
            r.routed[m] = true
            r.route[#r.route + 1] = node
        end
        r:reindex(1)
        ok(r:valid(), "the made-up route keeps the rules")
        local function tagsOf()
            local t = {}
            for i = 2, #r.route do t[#t + 1] = r.route[i].tag end
            return table.concat(t, " ")
        end
        local start = "2 3 4 5 6 7 8 9 10 11 12 13 14"
        eq(tagsOf(), start)
        local _, t0 = r:score(0)
        r:exactWindows(8, 0)
        eq(tagsOf(), start, "the exact windows leave it")
        eq(r:reorder(5, 0), false)
        eq(tagsOf(), start, "k = 5: stop 5 may not pass stop 10")
        eq(r:reorder(6, 0), true)
        eq(tagsOf(), "2 3 4 6 7 8 9 10 5 11 12 13 14", "k = 6: stop 5 goes between 10 and 11")
        local _, t1 = r:score(0)
        near(t0 - t1, 180, 1e-6)
        ok(r:valid())
    end)

    test("a route with a stop that may not move is left alone", function()
        for _, field in ipairs({ "cross", "endNode", "runNode", "borderFill" }) do
            local draw = lcg(700)
            local r = made(draw, { quests = 6 })
            local orig = original(r)
            r[field] = field == "cross" and 3 or true
            eq(r:reorder(6, 0), false, field)
            for i = 1, #orig do ok(r.route[i] == orig[i], field .. " left the order at " .. i) end
        end
    end)

    test("with both settings off the plan is the same as with them at their defaults", function()
        local ns = data()
        local a = ns.Zones.PlanZone(1433, ns.Zones.Context(state("redridge")))
        local b
        with({ { "Planner", "REORDER_K", 0 }, { "Search", "REORDER_BEST", false } }, function()
            b = ns.Zones.PlanZone(1433, ns.Zones.Context(state("redridge")))
        end)
        eq(order(a), order(b))
        eq(a.score, b.score)
        eq(a.work, b.work)
    end)

    test("with both settings on a plan is the same every time, well formed, and not below the plain route", function()
        local ns = data()
        with({ { "Planner", "REORDER_K", 6 }, { "Search", "REORDER_BEST", true } }, function()
            local a = ns.Zones.PlanZone(1433, ns.Zones.Context(state("redridge")))
            local b = ns.Zones.PlanZone(1433, ns.Zones.Context(state("redridge")))
            eq(order(a), order(b))
            eq(a.work, b.work)
            local fine, why = wellFormed(a)
            ok(fine, why)
            ok(a.plainScore == nil or a.score >= a.plainScore - 1e-9, "not below the plain route")
        end)
    end)

    test("with both settings on and the surplus goal a plan is the same every time and well formed", function()
        local ns = data()
        with({ { "Planner", "REORDER_K", 6 }, { "Search", "REORDER_BEST", true }, { "Planner", "GOAL", "surplus" } }, function()
            local a = ns.Zones.PlanZone(1433, ns.Zones.Context(state("redridge")))
            local b = ns.Zones.PlanZone(1433, ns.Zones.Context(state("redridge")))
            eq(order(a), order(b))
            eq(a.work, b.work)
            local fine, why = wellFormed(a)
            ok(fine, why)
        end)
    end)

    test("the search reorders once for every new best route, and the tidy-up does not with REORDER_K off", function()
        local ns = data()
        local R = ns.Planner.Route
        local reorder, calls = R.reorder, 0
        R.reorder = function(self, ...)
            calls = calls + 1
            return reorder(self, ...)
        end
        local okay, plan = pcall(function()
            local result
            with({ { "Search", "REORDER_BEST", true } }, function()
                result = ns.Zones.PlanZone(1433, ns.Zones.Context(state("redridge", { trace = 1433 })))
            end)
            return result
        end)
        R.reorder = reorder
        ok(okay, tostring(plan))
        local bests = 0
        for _, f in ipairs(plan.trace) do
            if f.kind == "best" then bests = bests + 1 end
        end
        ok(bests > 0, "the search found a new best route")
        eq(calls, bests)
    end)
end)
