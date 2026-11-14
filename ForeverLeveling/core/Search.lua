-- core/Search.lua: the search over a zone's route (adaptive large-neighbourhood search). Pure Lua.
-- Each round takes a few quests out of the route and puts them back, or leaves them out when they
-- no longer pay. A round is kept when the route is worth more; early on also when it is worth
-- slightly less, so the search can leave a dead end (the allowance shrinks to nothing). Ways to
-- choose what to take out, and how eagerly to put back quests with few good places, are picked by
-- how well each has worked so far. Random numbers are seeded by the input: the same situation
-- always gives the same plan.
local _, ns = ...
local Search = {}
ns.Search = Search

local max, min, floor, huge = math.max, math.min, math.floor, math.huge

Search.SEED_SALT = 0       -- bench only: a different random sequence (0 = as before)
Search.REGRET = { 0, 1, 2.5 }

local function stopsOf(m)
    local nodes = {}
    if m.P then nodes[#nodes + 1] = m.P end
    for _, w in ipairs(m.W or {}) do nodes[#nodes + 1] = w end
    if m.T then nodes[#nodes + 1] = m.T end
    return nodes
end

-- S = the running search: S.r, S.sc, S:rand(n), S:takeOut(m)
Search.DESTROY = {
    { name = "any quests", fn = function(S, list, k)
        for _ = 1, k do S:takeOut(list[S:rand(#list)]) end
    end },
    { name = "quests close together", fn = function(S, list, k) -- they compete for the same places
        local r = S.r
        local from = stopsOf(list[S:rand(#list)])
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
        for i = 1, min(k, #near) do S:takeOut(near[i][1]) end
    end },
    { name = "the lowest paying", fn = function(S, list, k) -- the quests that pay least for their time
        local r = S.r
        local t0, x0 = r:totals()
        local poor = {}
        for _, m in ipairs(list) do
            local t1, x1 = r:totals(m)
            poor[#poor + 1] = { m, (x0 - x1) / max(t0 - t1, 1) }
            if S.sc.checkpoint then S.sc.checkpoint() end
        end
        table.sort(poor, function(a, b) if a[2] ~= b[2] then return a[2] < b[2] end return a[1].id < b[1].id end)
        for _ = 1, k do
            local i = floor(S:rand() ^ 3 * #poor) + 1 -- mostly from the poor end
            S:takeOut(poor[i][1])
        end
    end },
    { name = "one stretch of the route", fn = function(S, _, k) -- everything on one stretch of the route
        local route = S.r.route
        local first = 1 + S:rand(max(1, #route - 1))
        local hit = {}
        for p = first, min(#route, first + 2 * k - 1) do
            local node = route[p]
            if node.kind == "W" then
                for _, req in ipairs(node.reqs) do hit[#hit + 1] = req.quest end
            elseif node.quest then
                hit[#hit + 1] = node.quest
            end
        end
        for _, m in ipairs(hit) do S:takeOut(m) end
    end },
}

-- Weights in and out are keyed by name, so operators can be added without breaking saved ones.
-- saved = { destroy = { [name] = w }, regret = { [i] = w } } or nil.
-- Returns dw (array in DESTROY order) and rw (array in REGRET order).
function Search.InitWeights(saved)
    local dw, rw = {}, {}
    for i, op in ipairs(Search.DESTROY) do
        dw[i] = saved and saved.destroy and saved.destroy[op.name] or 1
    end
    for i = 1, #Search.REGRET do
        rw[i] = saved and saved.regret and saved.regret[i] or 1
    end
    return dw, rw
end

function Search.ExportWeights(dw, rw)
    local out = { destroy = {}, regret = {} }
    for i, op in ipairs(Search.DESTROY) do out.destroy[op.name] = dw[i] end
    for i = 1, #Search.REGRET do out.regret[i] = rw[i] end
    return out
end

local function pick(S, weights)
    local total = 0
    for i = 1, #weights do total = total + weights[i] end
    local x = S:rand() * total
    for i = 1, #weights do
        x = x - weights[i]
        if x <= 0 then return i end
    end
    return #weights
end

--- Run the search on sc.r (already filled): sc = { r, candidates, overhead, rounds, work, seed,
--- weights, warm, checkpoint, progress, fill, takeOut, restore, frame } (see Planner.Plan).
--- Leaves the route at the best one found. Returns { rounds, work, worth, weights }.
function Search.Run(sc)
    local r = sc.r
    local S = { r = r, sc = sc, seed = sc.seed + 7 * Search.SEED_SALT }
    function S:rand(n)
        self.seed = (self.seed * 16807) % 2147483647
        if n then return self.seed % n + 1 end
        return self.seed / 2147483647
    end
    local removed
    local function record(q) -- debug trace: names and map points of what goes out
        removed.names[#removed.names + 1] = q.name
        for _, l in ipairs({ q.pickup or false, q.turnin or false }) do
            if l then removed.points[#removed.points + 1] = { l.map, l.mx, l.my } end
        end
        for _, w in ipairs(q.W or {}) do
            if w.loc then removed.points[#removed.points + 1] = { w.loc.map, w.loc.mx, w.loc.my } end
        end
    end
    function S:takeOut(m)
        sc.takeOut(m, sc.frame and record or nil)
    end

    local dw, rw = Search.InitWeights(sc.weights)
    local ev = ns.Objective.New(r, sc.overhead)
    local obj, worth, memo = ev:eval()
    local cur = { snap = r:snapshot(), obj = obj, memo = memo }
    local best = { snap = cur.snap, obj = obj, worth = worth, memo = memo }
    local w0, done = r.work, 0
    for round = 1, sc.rounds do
        if sc.work and r.work - w0 >= sc.work then break end
        if sc.progress then sc.progress("search", round, sc.rounds) end
        local list = {}
        for _, m in ipairs(sc.candidates) do
            if r.routed[m] then list[#list + 1] = m end
        end
        if #list < 2 then break end
        done = round
        local k = min(8, 1 + S:rand(max(2, floor(#list * 0.3))))
        local di, ri = pick(S, dw), pick(S, rw)
        -- what a quest must pay to go back in: the same share of the route's rate under
        -- which a quest is dropped anyway (the rate before anything was taken out)
        local t, x = r:totals()
        removed = { names = {}, points = {} }
        r.touched = {}
        Search.DESTROY[di].fn(S, list, k)
        sc.fill(Search.REGRET[ri], ns.Planner.PRUNE_RATIO * x / max(t, 1))
        local touched = r.touched
        r.touched = nil
        ns.Objective.Polish(r, ev, touched, S)
        obj, worth, memo = ev:eval()
        -- judge (the margins are written out as today's worth rules: obj == worth here)
        local T = ns.Planner.SEARCH_TEMPERATURE * (1 - round / sc.rounds)
        local kind
        if worth > best.worth * (1 + 1e-9) then kind = "best"
        elseif obj > cur.obj * (1 + 1e-9) then kind = "better"
        elseif obj >= cur.obj * (1 - T) then kind = "kept"
        else kind = "rejected" end
        if sc.frame then
            sc.frame(kind, { round = round, rounds = sc.rounds, took = Search.DESTROY[di].name,
                regret = Search.REGRET[ri], out = removed.points, names = removed.names,
                best = max(best.worth, worth) * 3600 })
        end
        local reward = 0.05
        if kind == "rejected" then
            sc.restore(cur.snap)
        else
            cur = { snap = r:snapshot(), obj = obj, memo = memo }
            if kind == "best" then
                best = { snap = cur.snap, obj = obj, worth = worth, memo = memo }
                reward = 3
            elseif kind == "better" then reward = 1
            else reward = 0.3 end
        end
        if ev:newEpoch(round, best.memo) then
            cur.obj, best.obj = ev:objOf(cur.memo), ev:objOf(best.memo)
        end
        dw[di], rw[ri] = 0.8 * dw[di] + 0.2 * reward, 0.8 * rw[ri] + 0.2 * reward
        if sc.checkpoint then sc.checkpoint() end
    end
    sc.restore(best.snap)
    return { rounds = done, work = r.work - w0, worth = best.worth, weights = Search.ExportWeights(dw, rw) }
end

return Search
