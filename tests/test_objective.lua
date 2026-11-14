-- tests/test_objective.lua: ns.Objective (the objective, delta evaluation, polish) and the route caches
-- (ns.Planner.VALUE_CACHE) behind it, on the real data.
local H, M = ...
local test, eq, ok = H.test, H.eq, H.ok

local loaded
local function data()
    if not loaded then
        M.install()
        local ns = {}
        local files = {}
        for _, f in ipairs(H.tocFiles()) do if f:match("^data/") then files[#files + 1] = f end end
        H.loadAddon(files, ns)
        H.loadAddon(H.runtimeFiles(), ns)
        loaded = ns
    end
    return loaded
end

-- A state: level 22 paladin in Redridge ("redridge"), or a level 7 warrior in Goldshire, where
-- quests need the next levels, with a rested pool or XP just short of a level on request.
local function state(kind, extra)
    local ns = data()
    local faction, class = "Alliance", kind == "redridge" and "PALADIN" or "WARRIOR"
    ns.Data.Init({ faction = faction, class = class, clientBuild = ns.data.meta.build })
    ns.Data.BuildIndex()
    local upTo = kind == "redridge" and 18 or 3
    local completed = {}
    for id in pairs(ns.data.quests) do
        local q = ns.Data.GetQuest(id)
        if q and q.level > 0 and q.level <= upTo then completed[id] = true end
    end
    local s
    if kind == "redridge" then
        s = { level = 22, faction = faction, class = class, raceId = 1, map = 1433, x = 0.30, y = 0.44, log = {},
            completed = completed, capacity = 40 }
    else
        s = { level = 7, faction = faction, class = class, raceId = 1, map = 1429, x = 0.438, y = 0.659, log = {},
            completed = completed, capacity = 40 }
    end
    for k, v in pairs(extra or {}) do s[k] = v end
    return s
end

local MAPS = { redridge = { 1433, 1431, 1437 }, goldshire = { 1429 } }

-- Settings for the length of a block, put back after.
local function with(settings, fn)
    local ns = data()
    local saved = {}
    for _, s in ipairs(settings) do
        saved[#saved + 1] = { s[1], s[2], ns[s[1]][s[2]] }
        ns[s[1]][s[2]] = s[3]
    end
    local okay, err = pcall(fn)
    for i = #saved, 1, -1 do ns[saved[i][1]][saved[i][2]] = saved[i][3] end
    if not okay then error(err, 0) end
end

-- Plan a zone and keep the search's route (left at the best one found) and its settings.
local function captured(st, map)
    local ns = data()
    local got
    local run = ns.Search.Run
    ns.Search.Run = function(sc) local res = run(sc); got = sc; return res end
    local okay, plan = pcall(ns.Zones.PlanZone, map, ns.Zones.Context(st))
    ns.Search.Run = run
    if not okay then error(plan, 0) end
    return got, plan
end

local function order(plan) return table.concat(plan.order, " ") end

local seed = 20240607
local function rnd(n) seed = (seed * 16807) % 2147483647; return seed % n + 1 end

-- A random move of a run inside the route (order rules kept); returns i, len, p or nil.
local function randomMove(r)
    for _ = 1, 20 do
        local len = rnd(2)
        local i = 1 + rnd(#r.route - 1)
        if i >= 2 and i + len - 1 <= #r.route then
            local lo, hi = r:runBounds(i, len)
            if lo <= hi then
                local p = lo - 1 + rnd(hi - lo + 1)
                if p ~= i - 1 then return i, len, p end
            end
        end
    end
end

H.suite("Objective", function()
    test("the objective module exists", function()
        local ns = data()
        ok(type(ns.Objective) == "table")
        eq(ns.Objective.MODE, "worth")
        eq(ns.Objective.POLISH, false)
    end)

    test("with the caches on or off the plans are the same", function()
        local ns = data()
        for kind, maps in pairs(MAPS) do
            local st = state(kind)
            for _, map in ipairs(maps) do
                local on, off
                with({ { "Planner", "VALUE_CACHE", true } }, function() on = ns.Zones.PlanZone(map, ns.Zones.Context(st)) end)
                with({ { "Planner", "VALUE_CACHE", false } }, function() off = ns.Zones.PlanZone(map, ns.Zones.Context(st)) end)
                eq(order(on), order(off), kind .. " " .. map)
                eq(on.score, off.score, kind .. " " .. map .. " score")
            end
        end
    end)

    test("profile, gateIndex, score, worth read the same with the cache as computed from scratch", function()
        local ns = data()
        local P = ns.Planner
        for _, kind in ipairs({ "redridge", "goldshire" }) do
            local sc = captured(state(kind, kind == "goldshire" and { restedPool = 1500 } or nil), MAPS[kind][1])
            local r = sc.r
            for n = 1, 200 do
                local i, len, p = randomMove(r)
                if i then r:shift(i, len, p) end
                P.VALUE_CACHE = true
                local cp, cs, cw = r:profile(), r:score(sc.overhead), r:worth(sc.overhead)
                local cg = {}
                for g = 0, 3 do cg[g] = r:gateIndex(g) end
                -- a stop's remembered value must be what a fresh calculation gives, also for `skip`
                local node = r.route[1 + rnd(#r.route - 1)]
                local d = rnd(3) - 1
                local v1 = { r:value(node, nil, d) }
                local skip = node.kind == "W" and node.reqs[1].quest or nil
                local v1s = { r:value(node, skip, d) }
                P.VALUE_CACHE = false
                local fp, fs, fw = r:profile(), r:score(sc.overhead), r:worth(sc.overhead)
                eq(cp, fp, "profile " .. kind)
                eq(cs, fs, "score")
                eq(cw, fw, "worth")
                for g = 0, 3 do eq(cg[g], r:gateIndex(g), "gateIndex " .. g) end
                eq(v1, { r:value(node, nil, d) }, "value")
                eq(v1s, { r:value(node, skip, d) }, "value without a quest")
                P.VALUE_CACHE = true
            end
        end
    end)

    test("shift then unshift puts the route, pos and version back", function()
        local sc = captured(state("redridge"), 1433)
        local r = sc.r
        for _ = 1, 100 do
            local i, len, p = randomMove(r)
            if i then
                local before = {}
                for k, node in ipairs(r.route) do before[k] = node end
                local v = r:shift(i, len, p)
                for k, node in ipairs(r.route) do eq(r.pos[node], k, "pos after shift") end
                ok(r.version ~= v)
                r:unshift(i, len, p, v)
                eq(r.version, v)
                for k, node in ipairs(before) do ok(r.route[k] == node and r.pos[node] == k, "restored at " .. k) end
                ok(r:valid())
            end
        end
    end)

    test("runBounds is what improve works out with the run taken out", function()
        local sc = captured(state("redridge"), 1433)
        local r = sc.r
        for _ = 1, 60 do
            local len = rnd(3)
            local i = 1 + rnd(#r.route - len)
            if i >= 2 then
                local lo, hi = r:runBounds(i, len)
                local seg = {}
                for k = 1, len do seg[k] = r.route[i + k - 1] end
                for k = len, 1, -1 do r:unplace(seg[k]) end
                local l2, h2 = 1, #r.route
                for k = 1, len do
                    local l, h = r:bounds(seg[k], true)
                    if l > l2 then l2 = l end
                    if h < h2 then h2 = h end
                end
                eq({ lo, hi }, { l2, h2 }, "run at " .. i .. " of " .. len)
                for k = 1, len do r:place(seg[k], i - 1 + k - 1) end
            end
        end
    end)

    -- evalFrom after a move equals a fresh evaluation, in both modes, shortcut on and off.
    local function deltaChecks(kind, extra, mode)
        local ns = data()
        local O = ns.Objective
        local saved = { O.MODE, O.CHECK, O.SHORTCUT }
        O.MODE, O.CHECK = mode, true
        local okay, err = pcall(function()
            local sc = captured(state(kind, extra), MAPS[kind][1])
            local r = sc.r
            local ev = O.New(r, sc.overhead)
            if mode == "dinkelbach" then ev.R = ev.R * 0.9 end
            ev:commit()
            local moves, broken = 0, 0
            for _ = 1, 200 do
                local i, len, p = randomMove(r)
                if i then
                    local v = r:shift(i, len, p)
                    local fresh = ev:eval()
                    local from, same = math.min(i, p + 1), math.max(i + len, p + len + 1)
                    O.SHORTCUT = true
                    local a = ev:evalFrom(from, same)
                    O.SHORTCUT = false
                    local b = ev:evalFrom(from, same)
                    local c = ev:evalFrom(2)
                    for _, got in ipairs({ a, b, c }) do
                        ok(math.abs(got - fresh) <= 1e-9 * math.max(math.abs(fresh), 1e-9),
                            string.format("%s %s: %.12g against %.12g", kind, mode, got, fresh))
                    end
                    if mode == "dinkelbach" and fresh < 0 then
                        broken = broken + 1
                        eq(a, fresh, "a move that breaks a gate")
                    end
                    moves = moves + 1
                    r:unshift(i, len, p, v)
                end
            end
            ok(moves > 100, "moves tried: " .. moves)
        end)
        O.MODE, O.CHECK, O.SHORTCUT = saved[1], saved[2], saved[3]
        if not okay then error(err, 0) end
    end

    for _, mode in ipairs({ "worth", "dinkelbach" }) do
        test("evalFrom equals a full evaluation: Redridge, " .. mode, function() deltaChecks("redridge", nil, mode) end)
        test("evalFrom equals a full evaluation: Goldshire (level-ups, gated quests), " .. mode, function()
            deltaChecks("goldshire", nil, mode)
        end)
        test("evalFrom equals a full evaluation: Goldshire with rested XP, " .. mode, function()
            deltaChecks("goldshire", { restedPool = 2000 }, mode)
        end)
        test("evalFrom equals a full evaluation: Goldshire 10 XP short of a level, " .. mode, function()
            deltaChecks("goldshire", { xp = 1490, xpMax = 1500, restedPool = 800 }, mode)
        end)
    end

    test("worth mode gives today's worth; a broken gate gives today's worth too", function()
        local ns = data()
        local sc = captured(state("goldshire"), 1429)
        local r = sc.r
        local ev = ns.Objective.New(r, sc.overhead)
        local obj, worth = ev:eval()
        eq(obj, r:worth(sc.overhead))
        eq(worth, obj)
        local broke = 0
        for _ = 1, 200 do
            local i, len, p = randomMove(r)
            if i then
                local v = r:shift(i, len, p)
                if r:brokenGate() then
                    broke = broke + 1
                    eq((ev:eval()), r:worth(sc.overhead))
                end
                r:unshift(i, len, p, v)
            end
        end
        ok(broke > 0, "some moves broke a gate")
    end)

    test("dinkelbach: the true worth from the prefix pass is today's worth, to the last digit", function()
        local ns = data()
        local O = ns.Objective
        for _, kind in ipairs({ "redridge", "goldshire" }) do
            local sc = captured(state(kind), MAPS[kind][1])
            local r = sc.r
            with({ { "Objective", "MODE", "dinkelbach" } }, function()
                local ev = O.New(r, sc.overhead)
                for _ = 1, 100 do
                    local i, len, p = randomMove(r)
                    if i then r:shift(i, len, p) end
                    local _, worth, memo = ev:eval()
                    eq(worth, r:worth(sc.overhead), kind .. " worth")
                    eq(memo.score ~= nil and memo.score or 0, (r:score(sc.overhead)), kind .. " score")
                end
            end)
        end
    end)

    test("dinkelbach with no tail: the objective is above R exactly when the score is", function()
        local ns = data()
        local O = ns.Objective
        for _, kind in ipairs({ "redridge", "goldshire" }) do
            local sc = captured(state(kind), MAPS[kind][1])
            local r = sc.r
            with({ { "Objective", "MODE", "dinkelbach" }, { "Planner", "TAIL_WEIGHT", 0 } }, function()
                local ev = O.New(r, sc.overhead)
                local score = r:score(sc.overhead)
                for _, f in ipairs({ 0.5, 0.9, 0.99, 1.01, 1.1, 2 }) do
                    ev.R = score * f
                    local obj = ev:eval()
                    ok((obj > ev.R) == (score > ev.R), kind .. " factor " .. f)
                end
            end)
        end
    end)

    test("dinkelbach: objOf(memo) equals eval() once R has moved; R only goes up", function()
        local ns = data()
        local O = ns.Objective
        local sc = captured(state("redridge"), 1433)
        local r = sc.r
        with({ { "Objective", "MODE", "dinkelbach" } }, function()
            local ev = O.New(r, sc.overhead)
            local obj0, worth, memo = ev:eval()
            eq(ev:objOf(memo), obj0)
            local R0 = ev.R
            ev.R = R0 * 0.5
            ok(not ev:newEpoch(O.EPOCH - 1, { score = R0 * 3 }), "only at the end of an epoch")
            ok(ev:newEpoch(O.EPOCH, { score = R0 * 3 }), "R is raised")
            eq(ev.R, R0 * 3)
            local obj1, _, memo1 = ev:eval()
            eq(ev:objOf(memo1), obj1)
            eq(ev:objOf(memo), (function() local o = ev:eval(); return o end)())
            ok(not ev:newEpoch(2 * O.EPOCH, { score = R0 }), "R never goes down")
            eq(ev.R, R0 * 3)
        end)
    end)

    -- plans with polish and dinkelbach on
    local function wellFormed(plan)
        local at, count = {}, {}
        for i, key in ipairs(plan.order) do
            count[key] = (count[key] or 0) + 1
            at[key] = i
        end
        for key, n in pairs(count) do
            if n > 1 then return false, key .. " twice" end
            local id = key:match("^T:(%d+)$")
            if id and at["P:" .. id] and at["P:" .. id] > at[key] then return false, "turned in before accepted: " .. id end
        end
        return true
    end

    test("polish never lowers the objective; the route stays valid and no gate is broken by it, every round", function()
        local ns = data()
        local O = ns.Objective
        for _, mode in ipairs({ "worth", "dinkelbach" }) do
            for _, kind in ipairs({ "redridge", "goldshire" }) do
                local polished, lowered, rounds, bad = 0, 0, 0, nil
                local polish = O.Polish
                local settings = { { "Objective", "MODE", mode }, { "Objective", "POLISH", true }, { "Objective", "CHECK", true } }
                with(settings, function()
                    O.Polish = function(r, ev, touched, S)
                        local before = ev:eval()
                        -- (a repair can leave a stop before its level: the round is then judged
                        -- and thrown out; polish leaves such a route alone)
                        local brokenBefore = r:brokenGate() ~= nil
                        polish(r, ev, touched, S)
                        local after = ev:eval()
                        rounds = rounds + 1
                        if after > before then polished = polished + 1 end
                        if after < before - 1e-9 * math.max(math.abs(before), 1e-9) then lowered = lowered + 1 end
                        if not r:valid() or (not brokenBefore and r:brokenGate()) then bad = bad or ("round " .. rounds) end
                        if brokenBefore and after ~= before then bad = bad or ("moved a broken route, round " .. rounds) end
                        for k, node in ipairs(r.route) do
                            if r.pos[node] ~= k then bad = bad or ("pos at round " .. rounds) end
                        end
                    end
                    local okay, err = pcall(captured, state(kind), MAPS[kind][1])
                    O.Polish = polish
                    if not okay then error(err, 0) end
                end)
                eq(bad, nil, mode .. " " .. kind)
                eq(lowered, 0, mode .. " " .. kind .. ": polish lowered the objective")
                ok(rounds >= 20, "rounds polished: " .. rounds)
            end
        end
    end)

    test("the search on real data with dinkelbach and polish: same plan twice, rules kept, never worse than unsearched", function()
        local ns = data()
        for _, kind in ipairs({ "redridge", "goldshire" }) do
            local st = state(kind)
            for _, map in ipairs(MAPS[kind]) do
                local a, b, plain
                with({ { "Objective", "MODE", "dinkelbach" }, { "Objective", "POLISH", true } }, function()
                    a = ns.Zones.PlanZone(map, ns.Zones.Context(st))
                    b = ns.Zones.PlanZone(map, ns.Zones.Context(st))
                end)
                with({ { "Planner", "SEARCH_ITERATIONS", 0 }, { "Planner", "EXACT_WINDOW", 0 } }, function()
                    plain = ns.Zones.PlanZone(map, ns.Zones.Context(st))
                end)
                eq(order(a), order(b), kind .. " " .. map .. " is deterministic")
                local fine, why = wellFormed(a)
                ok(fine, kind .. " " .. map .. ": " .. tostring(why))
                ok(a.score >= plain.score, string.format("%s %d: %.0f against %.0f unsearched", kind, map, a.score, plain.score))
            end
        end
    end)

    -- Nearby insertion places (Planner.NEAR_K)
    test("NEAR_K off or huge: the plans are the same as with every place tried", function()
        local ns = data()
        for kind, maps in pairs(MAPS) do
            local st = state(kind)
            for _, map in ipairs(maps) do
                local off, nilK, huge
                with({ { "Planner", "NEAR_K", nil } }, function() off = ns.Zones.PlanZone(map, ns.Zones.Context(st)) end)
                with({ { "Planner", "NEAR_K", 0 } }, function() nilK = ns.Zones.PlanZone(map, ns.Zones.Context(st)) end)
                with({ { "Planner", "NEAR_K", 1000 } }, function() huge = ns.Zones.PlanZone(map, ns.Zones.Context(st)) end)
                eq(order(nilK), order(off), kind .. " " .. map .. " K=0")
                eq(order(huge), order(off), kind .. " " .. map .. " K=1000")
                eq(huge.score, off.score, kind .. " " .. map .. " score")
            end
        end
    end)

    test("NEAR_K = 10: rules kept, same plan twice, never worse than unsearched", function()
        local ns = data()
        for _, kind in ipairs({ "redridge", "goldshire" }) do
            local st = state(kind)
            for _, map in ipairs(MAPS[kind]) do
                local a, b, plain
                with({ { "Planner", "NEAR_K", 10 } }, function()
                    a = ns.Zones.PlanZone(map, ns.Zones.Context(st))
                    b = ns.Zones.PlanZone(map, ns.Zones.Context(st))
                end)
                with({ { "Planner", "NEAR_K", 10 }, { "Planner", "SEARCH_ITERATIONS", 0 }, { "Planner", "EXACT_WINDOW", 0 } }, function()
                    plain = ns.Zones.PlanZone(map, ns.Zones.Context(st))
                end)
                eq(order(a), order(b), kind .. " " .. map .. " is deterministic")
                local fine, why = wellFormed(a)
                ok(fine, kind .. " " .. map .. ": " .. tostring(why))
                ok(a.score >= plain.score, string.format("%s %d: %.0f against %.0f unsearched", kind, map, a.score, plain.score))
            end
        end
    end)

    test("NEAR_SCOPE search: the unsearched route is built with every place; nearK only inside rounds", function()
        local ns = data()
        for _, kind in ipairs({ "redridge", "goldshire" }) do
            local st = state(kind)
            for _, map in ipairs(MAPS[kind]) do
                local off, plain, searched
                local noSearch = { { "Planner", "SEARCH_ITERATIONS", 0 }, { "Planner", "EXACT_WINDOW", 0 } }
                with({ { "Planner", "NEAR_K", nil }, noSearch[1], noSearch[2] }, function()
                    off = ns.Zones.PlanZone(map, ns.Zones.Context(st))
                end)
                with({ { "Planner", "NEAR_K", 6 }, { "Planner", "NEAR_SCOPE", "search" }, noSearch[1], noSearch[2] }, function()
                    plain = ns.Zones.PlanZone(map, ns.Zones.Context(st))
                end)
                eq(order(plain), order(off), kind .. " " .. map .. " unsearched = K off")
                eq(plain.score, off.score, kind .. " " .. map .. " unsearched score")
                local inside, outside, fills = {}, nil, 0
                local run, sc0 = ns.Search.Run, nil
                ns.Search.Run = function(sc)
                    local f = sc.fill
                    sc.fill = function(...) fills = fills + 1; f(...); end
                    local inner = sc.takeOut
                    sc0 = sc
                    local orig = sc.r.nearCandidates
                    sc.r.nearCandidates = function(self, ...)
                        inside[#inside + 1] = self.nearK or false
                        return orig(self, ...)
                    end
                    local res = run(sc)
                    sc.r.nearCandidates = nil
                    outside = sc.r.nearK
                    return res
                end
                local okay, err = pcall(function()
                    with({ { "Planner", "NEAR_K", 6 }, { "Planner", "NEAR_SCOPE", "search" } }, function()
                        searched = ns.Zones.PlanZone(map, ns.Zones.Context(st))
                    end)
                end)
                ns.Search.Run = run
                if not okay then error(err, 0) end
                ok(searched.score >= plain.score, string.format("%s %d: %.0f against %.0f", kind, map, searched.score, plain.score))
                eq(outside, nil, kind .. " " .. map .. " r.nearK cleared after the search")
                if fills > 0 then
                    local any = false
                    for _, v in ipairs(inside) do if v == 6 then any = true end end
                    ok(any, "nearby places used inside a round")
                end
            end
        end
    end)

    test("best with NEAR_K: a place from the candidate set, never cheaper than the exact best", function()
        local ns = data()
        local P = ns.Planner
        local sc = captured(state("redridge"), 1433)
        local r = sc.r
        local old, oldScope = P.NEAR_K, P.NEAR_SCOPE
        P.NEAR_SCOPE = "all"
        local same, checked = 0, 0
        for _ = 1, 200 do
            local i = 2 + rnd(#r.route - 1) - 1
            local node = r.route[i]
            if node and i >= 2 then
                r:unplace(node)
                local lo, hi = r:bounds(node, true)
                if lo <= hi then
                    P.NEAR_K = nil
                    local xp, xd = r:best(node, lo, hi)
                    P.NEAR_K = 3
                    local cands = r:nearCandidates(node, nil, lo, hi)
                    local kp, kd = r:best(node, lo, hi)
                    P.NEAR_K = old
                    if cands then
                        local inSet = false
                        for _, c in ipairs(cands) do
                            if c == kp then inSet = true end
                            ok(c >= lo and c <= hi, "candidate in range")
                        end
                        ok(inSet, "the chosen place is a candidate")
                        ok(kd >= xd - 1e-9, "never cheaper than the exact best")
                        local exactIn = false
                        for _, c in ipairs(cands) do if c == xp then exactIn = true end end
                        if exactIn then eq(kd, xd, "exact best in the set") ; same = same + 1 end
                        checked = checked + 1
                    end
                end
                r:place(node, i - 1)
            end
        end
        P.NEAR_K, P.NEAR_SCOPE = old, oldScope
        ok(checked > 100, "checked " .. checked)
        ok(same > 0)
    end)
end)
