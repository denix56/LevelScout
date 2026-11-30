-- core/Roads.lua: yards on foot along ForeverDB's walk graph. Pure Lua: no game API.
-- The graph (data/Roads_<continent>.lua, written by tools/import/roads.lua) is the Forever
-- client's terrain as nodes and edges: no way into a mountain, round deep water. A walk costs
-- its real length along it; water counts more (swimming is slower), see Roads.Weight.
--   Roads.Graph(d, opts, checkpoint)  the decoded graph of one continent's record, or nil
--   Roads.Snap(G, loc)                the node nearest a place, and how far it is
--   Roads.Between(G, u, v, checkpoint) the yards along the graph between two nodes
--   Roads.Path(G, u, v, maxExpand)    the way itself between two nodes, node by node (for the waypoint)
--   Roads.Exit(G, u, v)               where the planner's way from u leaves u's ball, for a way longer than one
--   Roads.NodeXY(G, i)                where a node is, in world yards
-- The planner asks for thousands of pairs, so a plain search per pair is too slow (about 35 ms
-- each on Kalimdor). Instead every place gets one bounded search (a "ball", 2,000 yards of walk
-- around it) that gives its distance to every other place inside it and the portals inside it;
-- a pair further apart goes by way of the overlay: a small graph of portals (one per 400-yard
-- square, chosen on roads) joined by arcs that hold the real walk between them. See
-- docs/planner.md ("How long a walk is") for the figures.

local _, ns = ...

local Roads = {}
ns.Roads = Roads

local floor, ceil, sqrt, min, max = math.floor, math.ceil, math.sqrt, math.min, math.max
local byte = string.byte

Roads.CACHE = 60000      -- pairs remembered per continent; then the caches start afresh
Roads.TREES = 32         -- places whose overlay search is kept (per continent)
Roads.DECODE_STEP = 2048 -- records decoded between two checkpoints
Roads.EXIT_SLACK = 0.01  -- Roads.Exit: a way out of a ball this much longer than the least still counts (the
                         -- overlay's own slack, M.SPANNER); the furthest such exit is taken

-- What a record's overlay was built for, and the knobs of Travel (Travel.New passes its own).
Roads.DEFAULTS = { swim = 1.5, deep = 1.5, offroad = 1, radius = 2000, snap = 150, indoor = 40, entrance = 200 }

local A64 = "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz-_"
local D = {}
for i = 1, 64 do D[A64:byte(i)] = i - 1 end

local ARC = 67108864 -- 2^26: two arcs share a number (arc = node + half-yards * 32768 < 2^26)
local INF = 1073741824

---------------------------------------------------------------------------------------------
-- Shared working space. A search never yields half way, so every graph can use the same heap
-- and the same per-node scratch. scratch[v] = generation * 262144 + half-yards: an entry of an
-- older generation is a node not seen yet, so nothing is cleared between searches.
---------------------------------------------------------------------------------------------

local heap, hn = {}, 0
local scratch, scratchN, gen = {}, 0, 0
local parent = {} -- Roads.Path: the node each node was reached from (read only along the way it found)

-- The heap holds numbers: half-yards * 32768 + node, so the same distance is taken lowest
-- node first and the order of settling does not depend on how the arcs were met. Roads.Path's
-- key is (f * 262144 + 262143 - g) * 32768 + node (f, g in half-yards; f < 2^19, so the key
-- < 2^52, exact in a double): the same f is taken furthest along first, and a stale entry is one
-- whose g is not scratch's. It uses `parent` too, which no other search touches.
local function push(key)
    local i = hn + 1
    hn = i
    while i > 1 do
        local p = floor(i / 2)
        local pk = heap[p]
        if pk <= key then break end
        heap[i] = pk
        i = p
    end
    heap[i] = key
end

local function pop()
    local top, last = heap[1], heap[hn]
    hn = hn - 1
    if hn > 0 then
        local i = 1
        while true do
            local c = i * 2
            if c > hn then break end
            local ck = heap[c]
            if c < hn then
                local rk = heap[c + 1]
                if rk < ck then c, ck = c + 1, rk end
            end
            if ck >= last then break end
            heap[i] = ck
            i = c
        end
        heap[i] = last
    end
    return top
end

local function reserve(n)
    while scratchN < n do
        scratchN = scratchN + 1
        scratch[scratchN] = 0
        parent[scratchN] = 0
    end
end

---------------------------------------------------------------------------------------------
-- Weights
---------------------------------------------------------------------------------------------

--- Half-yards an edge of `len` yards costs. Swimming (water edge) counts opts.swim times, deep
--- water a further opts.deep times, an edge that is not a road opts.offroad times. Rounded up,
--- at least 1 and at most 2047 (the longest edge is 314 yards; it is the packing, not a cap that
--- is ever met). Rounding up keeps every walk at least as long as the straight line.
--- eflags: 1 water, 4 road, 8 steep (no cost), 32 deep.
function Roads.Weight(len, eflags, opts)
    local f = 1
    if eflags % 2 == 1 then
        f = opts.swim
        if floor(eflags / 32) % 2 == 1 then f = f * opts.deep end
    end
    if floor(eflags / 4) % 2 == 0 then f = f * opts.offroad end
    local w = ceil(len * f * 2)
    if w < 1 then return 1 end
    if w > 2047 then return 2047 end
    return w
end

local function complete(opts)
    local out = {}
    for k, v in pairs(Roads.DEFAULTS) do out[k] = tonumber(opts and opts[k]) or v end
    return out
end

local function factorsOf(o)
    return tostring(o.swim) .. "|" .. tostring(o.deep) .. "|" .. tostring(o.offroad)
end

local function keyOf(o)
    return table.concat({ o.swim, o.deep, o.offroad, o.radius, o.snap, o.indoor, o.entrance }, "|")
end

---------------------------------------------------------------------------------------------
-- Decoding. nodes: 7 characters each (x, y in half-yards + 65536, 3 each; flags 1: water 1,
-- entrance 2, 4 x the part). edges: 7 each (node, node, flags). Layout of the result:
--   node[i]  = (x2 * 131072 + y2) * 64 + flags       off[i], adj: CSR, two arcs to a number
--   cellStart[col * rows + row + 1]  the first node of a 256-yard cell (nodes are in cell order)
---------------------------------------------------------------------------------------------

local function newGraph(d, o, n, node, off, adj, cellStart)
    return {
        n = n, node = node, off = off, adj = adj, cellStart = cellStart,
        cols = d.cols, rows = d.rows, x0 = d.x0, y0 = d.y0, cell = d.cell, opts = o, radius2 = o.radius * 2,
        np = 0, portalNode = {}, portalOf = {}, oOff = { 1 }, oAdj = {},
        reg = {}, regN = 0,             -- places: reg[node] = the number it got when it was first met
        done = {}, front = {}, pairs = {}, pairsN = 0, lc = {},
        trees = {}, treeOf = {}, clock = 0,
        snapNode = setmetatable({}, { __mode = "k" }), snapDist = setmetatable({}, { __mode = "k" }),
    }
end

--- The graph of a record without its overlay (not remembered). For the import and tests;
--- Roads.Graph is what the addon uses. nil when the record is not a record of this format.
function Roads.Decode(d, opts, checkpoint)
    if type(d) ~= "table" or d.v ~= 1 then return nil end
    local nodes, edges, cells = d.nodes, d.edges, d.cells
    if type(nodes) ~= "string" or type(edges) ~= "string" or type(cells) ~= "string" then return nil end
    if #nodes % 7 ~= 0 or #edges % 7 ~= 0 or #cells % 3 ~= 0 then return nil end
    local o = complete(opts)
    local n, m = #nodes / 7, #edges / 7
    if n < 1 or n > 32767 then return nil end
    if not (d.cols and d.rows and d.x0 and d.y0 and d.cell) or #cells / 3 ~= d.cols * d.rows + 1 then return nil end
    local step = Roads.DECODE_STEP
    local node, X2, Y2 = {}, {}, {}
    for i = 1, n do
        local p = i * 7 - 6
        local a, b, c, e, f, g, h = byte(nodes, p, p + 6)
        local x2, y2 = (D[a] * 64 + D[b]) * 64 + D[c], (D[e] * 64 + D[f]) * 64 + D[g]
        if x2 >= 131072 or y2 >= 131072 then return nil end
        X2[i], Y2[i] = x2, y2
        node[i] = (x2 * 131072 + y2) * 64 + D[h]
        if checkpoint and i % step == 0 then checkpoint() end
    end
    -- weights, and how many arcs each node has
    local W, count = {}, {}
    for i = 1, n do count[i] = 0 end
    for k = 1, m do
        local p = k * 7 - 6
        local a, b, c, e, f, g, h = byte(edges, p, p + 6)
        local i, j = (D[a] * 64 + D[b]) * 64 + D[c] + 1, (D[e] * 64 + D[f]) * 64 + D[g] + 1
        if i > n or j > n then return nil end
        local dx, dy = X2[i] - X2[j], Y2[i] - Y2[j]
        W[k] = Roads.Weight(sqrt(dx * dx + dy * dy) / 2, D[h], o)
        count[i], count[j] = count[i] + 1, count[j] + 1
        if checkpoint and k % step == 0 then checkpoint() end
    end
    -- CSR: a node's arcs take ceil(count / 2) numbers. Filled in order first, so the slots live
    -- in the array part of the table (filled out of order they would go to the hash part).
    local off = { 1 }
    for i = 1, n do off[i + 1] = off[i] + floor((count[i] + 1) / 2) end
    local adj = {}
    for k = 1, off[n + 1] - 1 do adj[k] = 0 end
    for i = 1, n do count[i] = 0 end
    for k = 1, m do
        local p = k * 7 - 6
        local a, b, c, e, f, g = byte(edges, p, p + 5)
        local i, j = (D[a] * 64 + D[b]) * 64 + D[c] + 1, (D[e] * 64 + D[f]) * 64 + D[g] + 1
        local w = W[k] * 32768
        for side = 1, 2 do
            local u, v = i, j
            if side == 2 then u, v = j, i end
            local c0 = count[u]
            local at = off[u] + floor(c0 / 2)
            if c0 % 2 == 0 then adj[at] = v + w else adj[at] = adj[at] + (v + w) * ARC end
            count[u] = c0 + 1
        end
        if checkpoint and k % step == 0 then checkpoint() end
    end
    local cellStart = {}
    for k = 1, #cells / 3 do
        local p = k * 3 - 2
        local a, b, c = byte(cells, p, p + 2)
        cellStart[k] = (D[a] * 64 + D[b]) * 64 + D[c] + 1
    end
    reserve(n)
    return newGraph(d, o, n, node, off, adj, cellStart)
end

-- The overlay as CSR: portals[p] = node, arcs = { { a, b, half-yards }, ... } with a < b.
local function installOverlay(G, portals, arcs)
    local np = #portals
    local portalNode, portalOf, count = {}, {}, {}
    for p = 1, np do
        portalNode[p] = portals[p]
        portalOf[portals[p]] = p
        count[p] = 0
    end
    for _, arc in ipairs(arcs) do
        count[arc[1]], count[arc[2]] = count[arc[1]] + 1, count[arc[2]] + 1
    end
    local oOff = { 1 }
    for p = 1, np do oOff[p + 1] = oOff[p] + count[p] end
    local oAdj = {}
    for k = 1, oOff[np + 1] - 1 do oAdj[k] = 0 end
    for p = 1, np do count[p] = 0 end
    for _, arc in ipairs(arcs) do
        local a, b, w = arc[1], arc[2], arc[3] * 4096
        oAdj[oOff[a] + count[a]] = b + w
        oAdj[oOff[b] + count[b]] = a + w
        count[a], count[b] = count[a] + 1, count[b] + 1
    end
    G.np, G.portalNode, G.portalOf, G.oOff, G.oAdj = np, portalNode, portalOf, oOff, oAdj
end

local function readOverlay(d)
    local ps, os = d.portals, d.overlay
    if type(ps) ~= "string" or type(os) ~= "string" or #ps % 3 ~= 0 or #os % 7 ~= 0 then return nil end
    local portals, arcs = {}, {}
    for p = 1, #ps / 3 do
        local a, b, c = byte(ps, p * 3 - 2, p * 3)
        portals[p] = (D[a] * 64 + D[b]) * 64 + D[c] + 1
    end
    local np = #portals
    if np >= 4096 then return nil end
    for k = 1, #os / 7 do
        local a, b, c, e, f, g, h = byte(os, k * 7 - 6, k * 7)
        local pa, pb = D[a] * 64 + D[b] + 1, D[c] * 64 + D[e] + 1
        if pa > np or pb > np then return nil end
        arcs[k] = { pa, pb, (D[f] * 64 + D[g]) * 64 + D[h] }
    end
    return portals, arcs
end

---------------------------------------------------------------------------------------------
-- The overlay. Built at the import, and here at run time only when a record was made for other
-- swim / deep / off-road factors than the ones asked for (tests and benches that change one).
---------------------------------------------------------------------------------------------

local function sortArcs(list) -- by (weight, a, b)
    table.sort(list, function(x, y)
        if x[3] ~= y[3] then return x[3] < y[3] end
        if x[1] ~= y[1] then return x[1] < y[1] end
        return x[2] < y[2]
    end)
end

--- Portals and overlay arcs for a decoded graph G of record d (d.portalCell, d.overlayRadius,
--- d.nearest and d.spanner say how). Returns portals (node numbers, ascending) and arcs
--- ({ a, b, half-yards }, a < b, sorted by (a, b); a, b numbers of portals).
--- Portals: one per square of portalCell yards and part of the graph, the node that is dry first,
--- on a road second, nearest the square's centre third (then the lower number), so that the
--- overlay runs along roads. Arcs: from each portal a search of up to 4 x overlayRadius yards takes
--- every portal within overlayRadius and at least the first `nearest` portals however far. Then a
--- greedy spanner: an arc is left out when the arcs kept already join its two ends within
--- 1 + (spanner - 1) of its weight, which keeps the overlay small and its walks nearly exact.
function Roads.BuildOverlay(G, d, checkpoint)
    local n, node, off, adj = G.n, G.node, G.off, G.adj
    local size = d.portalCell or 400
    local radius2 = (d.overlayRadius or Roads.DEFAULTS.radius) * 2
    local nearest = d.nearest or 4
    local spanner = d.spanner or 1.01
    -- nodes with a road edge
    local road, edges = {}, d.edges
    for k = 1, #edges / 7 do
        local p = k * 7 - 6
        local a, b, c, e, f, g, h = byte(edges, p, p + 6)
        if floor(D[h] / 4) % 2 == 1 then
            road[(D[a] * 64 + D[b]) * 64 + D[c] + 1] = true
            road[(D[e] * 64 + D[f]) * 64 + D[g] + 1] = true
        end
    end
    -- one portal per (part, square)
    local best = {}
    for i = 1, n do
        local q = node[i]
        local fl = q % 64
        q = (q - fl) / 64
        local y2 = q % 131072
        local x2 = (q - y2) / 131072
        local x, y = x2 / 2 - 32768, y2 / 2 - 32768
        local sx, sy = floor((x - G.x0) / size), floor((y - G.y0) / size)
        local key = (floor(fl / 4) * 4096 + sx) * 4096 + sy
        local dx, dy = x - (G.x0 + (sx + 0.5) * size), y - (G.y0 + (sy + 0.5) * size)
        local wet, off_, dist = fl % 2, road[i] and 0 or 1, dx * dx + dy * dy
        local b = best[key]
        if not b or wet < b[2] or (wet == b[2] and (off_ < b[3] or (off_ == b[3] and dist < b[4]))) then
            best[key] = { i, wet, off_, dist }
        end
    end
    local portals, portalOf = {}, {}
    for _, b in pairs(best) do portals[#portals + 1] = b[1] end
    table.sort(portals)
    local np = #portals
    if np >= 4096 then error("Roads: " .. np .. " portals (at most 4095 fit the overlay)", 0) end
    for p = 1, np do portalOf[portals[p]] = p end
    -- candidate arcs
    local cand, weight = {}, {}
    local limit = radius2 * 4
    for p = 1, np do
        local s = portals[p]
        gen = gen + 1
        local base = gen * 262144
        hn = 0
        scratch[s] = base
        push(s)
        local found = 0
        while hn > 0 do
            local key = pop()
            local dd = floor(key / 32768)
            local u = key - dd * 32768
            if scratch[u] == base + dd then
                if dd > limit or (dd > radius2 and found >= nearest) then break end
                local q = portalOf[u]
                if q and q ~= p then
                    found = found + 1
                    local lo, hi = min(p, q), max(p, q)
                    local k = lo * 4096 + hi
                    if not weight[k] then
                        weight[k] = dd
                        cand[#cand + 1] = { lo, hi, dd }
                    elseif dd < weight[k] then
                        weight[k] = dd
                    end
                end
                for t = off[u], off[u + 1] - 1 do
                    local a = adj[t]
                    local arc = a % ARC
                    for pass = 1, 2 do
                        if pass == 2 then
                            arc = (a - arc) / ARC
                            if arc == 0 then break end
                        end
                        local v = arc % 32768
                        local nd = dd + (arc - v) / 32768
                        if nd <= limit then
                            local sv = scratch[v]
                            if sv < base or base + nd < sv then
                                scratch[v] = base + nd
                                push(nd * 32768 + v)
                            end
                        end
                    end
                end
            end
        end
        if checkpoint and p % 8 == 0 then checkpoint() end
    end
    for _, arc in ipairs(cand) do arc[3] = weight[arc[1] * 4096 + arc[2]] end
    sortArcs(cand)
    -- greedy spanner over the kept arcs
    local kept, nbr = {}, {}
    for p = 1, np do nbr[p] = {} end
    local seen, stamp = {}, 0
    for p = 1, np do seen[p] = 0 end
    local dist = {}
    local function joined(a, b, within)
        stamp = stamp + 1
        hn = 0
        dist[a], seen[a] = 0, stamp
        push(a)
        while hn > 0 do
            local key = pop()
            local dd = floor(key / 32768)
            local u = key - dd * 32768
            if u == b then return true end
            if dist[u] == dd then
                local list = nbr[u]
                for t = 1, #list, 2 do
                    local v, nd = list[t], dd + list[t + 1]
                    if nd <= within and (seen[v] ~= stamp or nd < dist[v]) then
                        dist[v], seen[v] = nd, stamp
                        push(nd * 32768 + v)
                    end
                end
            end
        end
        return false
    end
    for i, arc in ipairs(cand) do
        local a, b, w = arc[1], arc[2], arc[3]
        if not joined(a, b, floor(spanner * w)) then
            kept[#kept + 1] = arc
            local la, lb = nbr[a], nbr[b]
            la[#la + 1], la[#la + 2] = b, w
            lb[#lb + 1], lb[#lb + 2] = a, w
        end
        if checkpoint and i % 256 == 0 then checkpoint() end
    end
    table.sort(kept, function(x, y)
        if x[1] ~= y[1] then return x[1] < y[1] end
        return x[2] < y[2]
    end)
    return portals, kept
end

---------------------------------------------------------------------------------------------
-- The graph the addon uses: decoded on first use, remembered per record while the knobs stay.
---------------------------------------------------------------------------------------------

local graphs = setmetatable({}, { __mode = "k" }) -- record -> { key, G | false }
local keys = setmetatable({}, { __mode = "k" })   -- opts table -> its key and its filled copy

--- The graph of record `d` (ns.data.roads[continent]) for the settings in `opts` (swim, deep,
--- offroad: the weights; radius: the ball; snap, indoor, entrance: Roads.Snap), or nil when the
--- record is not usable. It is decoded on the first call and again only when a setting changes;
--- `checkpoint` (optional) is called every Roads.DECODE_STEP records, so a decode can be spread
--- over frames. The result is installed only when complete: a decode that was interrupted and
--- overtaken by another one adopts the other's.
function Roads.Graph(d, opts, checkpoint)
    if type(d) ~= "table" then return nil end
    local k = keys[opts]
    if not k then
        local o = complete(opts)
        k = { key = keyOf(o), opts = o }
        if opts then keys[opts] = k end
    end
    local hit = graphs[d]
    if hit and hit.key == k.key then return hit.G or nil end
    local G = Roads.Decode(d, k.opts, checkpoint)
    if G then
        local portals, arcs
        if d.factors == factorsOf(k.opts) then portals, arcs = readOverlay(d) end
        if not portals then portals, arcs = Roads.BuildOverlay(G, d, checkpoint) end
        installOverlay(G, portals, arcs)
    end
    hit = graphs[d]
    if hit and hit.key == k.key then return hit.G or nil end
    graphs[d] = { key = k.key, G = G or false }
    return G
end

--- Forget every decoded graph and what was worked out on it.
function Roads.Reset()
    graphs = setmetatable({}, { __mode = "k" })
    keys = setmetatable({}, { __mode = "k" })
end

---------------------------------------------------------------------------------------------
-- Snap
---------------------------------------------------------------------------------------------

local function register(G, u)
    if not G.reg[u] then
        G.regN = G.regN + 1
        G.reg[u] = G.regN
    end
end

--- The node a place is reached from, and the yards from the place to it: the nearest node within
--- opts.snap, a dry one when two are within a yard of each other (as ForeverDB picks its ends);
--- but a place that has no node within opts.indoor yards (in a cave or a building) takes the
--- nearest cave or building entrance within opts.entrance instead, when there is one. nil: no
--- node near. Remembered per location table.
function Roads.Snap(G, loc)
    local hit = G.snapNode[loc]
    if hit ~= nil then
        if hit then return hit, G.snapDist[loc] end
        return nil
    end
    local x, y = loc.x, loc.y
    if not (x and y) then return nil end
    local o = G.opts
    local node, cellStart, rows, cols, cell = G.node, G.cellStart, G.rows, G.cols, G.cell
    local reach = max(o.snap, o.entrance)
    local c0, c1 = max(0, floor((x - reach - G.x0) / cell)), min(cols - 1, floor((x + reach - G.x0) / cell))
    local r0, r1 = max(0, floor((y - reach - G.y0) / cell)), min(rows - 1, floor((y + reach - G.y0) / cell))
    local best, bestD, bestWet, door, doorD
    for c = c0, c1 do
        for r = r0, r1 do
            local k = c * rows + r + 1
            for i = cellStart[k], cellStart[k + 1] - 1 do
                local q = node[i]
                local fl = q % 64
                q = (q - fl) / 64
                local y2 = q % 131072
                local dx, dy = (q - y2) / 131072 / 2 - 32768 - x, y2 / 2 - 32768 - y
                local d = sqrt(dx * dx + dy * dy)
                if d <= o.snap then
                    local wet = fl % 2 == 1
                    if not best or d < bestD - 1 then
                        best, bestD, bestWet = i, d, wet
                    elseif d <= bestD + 1 then
                        if (bestWet and not wet) or (wet == bestWet and d < bestD) then best, bestD, bestWet = i, d, wet end
                    end
                end
                if d <= o.entrance and floor(fl / 2) % 2 == 1 and (not door or d < doorD) then door, doorD = i, d end
            end
        end
    end
    local u, yards
    if best and bestD <= o.indoor then u, yards = best, bestD
    elseif door then u, yards = door, doorD
    elseif best then u, yards = best, bestD end
    if u then
        register(G, u)
        G.snapNode[loc], G.snapDist[loc] = u, yards
        return u, yards
    end
    G.snapNode[loc] = false
    return nil
end

---------------------------------------------------------------------------------------------
-- Between
---------------------------------------------------------------------------------------------

-- A search from node s of up to radius yards. Records the half-yards to every place it settles
-- (pairs), and which portals lie inside it (front: portal + half-yards * 4096).
local function ball(G, s)
    local reg, pairs_, portalOf, off, adj = G.reg, G.pairs, G.portalOf, G.off, G.adj
    local limit = G.radius2
    gen = gen + 1
    local base = gen * 262144
    hn = 0
    scratch[s] = base
    push(s)
    local front, nf, added = {}, 0, 0
    while hn > 0 do
        local key = pop()
        local dd = floor(key / 32768)
        local u = key - dd * 32768
        if scratch[u] == base + dd then
            if u ~= s and reg[u] then
                local k = u < s and u * 32768 + s or s * 32768 + u
                if pairs_[k] == nil then pairs_[k] = dd; added = added + 1 end
            end
            local p = portalOf[u]
            if p then nf = nf + 1; front[nf] = p + dd * 4096 end
            for t = off[u], off[u + 1] - 1 do
                local a = adj[t]
                local arc = a % ARC
                for pass = 1, 2 do
                    if pass == 2 then
                        arc = (a - arc) / ARC
                        if arc == 0 then break end
                    end
                    local v = arc % 32768
                    local nd = dd + (arc - v) / 32768
                    if nd <= limit then
                        local sv = scratch[v]
                        if sv < base or base + nd < sv then
                            scratch[v] = base + nd
                            push(nd * 32768 + v)
                        end
                    end
                end
            end
        end
    end
    G.pairsN = G.pairsN + added
    G.done[s] = G.regN
    G.front[s] = front
end

-- The overlay's distances from place a: T[portal] = half-yards (INF: none), the least over the
-- portals in a's ball of the way to it inside the ball plus the way along the overlay. Kept for
-- the Roads.TREES most recently used places.
local function tree(G, a)
    G.clock = G.clock + 1
    local e = G.treeOf[a]
    if e then
        e.use = G.clock
        return e.T
    end
    local trees = G.trees
    if #trees < Roads.TREES then
        e = { T = {} }
        trees[#trees + 1] = e
    else
        e = trees[1]
        for i = 2, #trees do
            if trees[i].use < e.use then e = trees[i] end
        end
        G.treeOf[e.node] = nil
    end
    e.node, e.use = a, G.clock
    G.treeOf[a] = e
    local T, np, oOff, oAdj = e.T, G.np, G.oOff, G.oAdj
    for p = 1, np do T[p] = INF end
    hn = 0
    local front = G.front[a]
    for i = 1, #front do
        local f = front[i]
        local p = f % 4096
        local c = (f - p) / 4096
        if c < T[p] then
            T[p] = c
            push(c * 32768 + p)
        end
    end
    while hn > 0 do
        local key = pop()
        local dd = floor(key / 32768)
        local u = key - dd * 32768
        if T[u] == dd then
            for t = oOff[u], oOff[u + 1] - 1 do
                local x = oAdj[t]
                local q = x % 4096
                local nd = dd + (x - q) / 4096
                if nd < T[q] and nd < 262144 then
                    T[q] = nd
                    push(nd * 32768 + q)
                end
            end
        end
    end
    return T
end

local function resetCaches(G)
    G.done, G.front, G.pairs, G.pairsN, G.lc = {}, {}, {}, 0, {}
    G.trees, G.treeOf = {}, {}
end

local function part(G, u)
    return floor(G.node[u] % 64 / 4)
end

-- Half-yards between u and v as yards, false (no way), or nil: a cache was cleared by another
-- call while this one gave way at a checkpoint (the caller starts again).
local function between(G, u, v, cp)
    register(G, u)
    register(G, v)
    if G.pairsN >= Roads.CACHE then resetCaches(G) end
    local key = u < v and u * 32768 + v or v * 32768 + u
    local hit = G.pairs[key]
    if hit ~= nil then return hit and hit / 2 end
    if part(G, u) ~= part(G, v) then
        G.pairs[key] = false
        G.pairsN = G.pairsN + 1
        return false
    end
    local reg, done = G.reg, G.done
    local du, dv = done[u], done[v]
    -- one ball may be enough: one that was made after the other end was met holds the answer
    -- when the two are within its radius
    if not ((du and du >= reg[v]) or (dv and dv >= reg[u])) then
        if not du then ball(G, u) else ball(G, v) end
        if cp then cp() end
        hit = G.pairs[key]
        if hit ~= nil then return hit and hit / 2 end
    end
    if not G.done[u] then
        ball(G, u)
        if cp then cp() end
    end
    if not G.done[v] then
        ball(G, v)
        if cp then cp() end
    end
    hit = G.pairs[key]
    if hit ~= nil then return hit and hit / 2 end
    local fu, fv = G.front[u], G.front[v]
    if not (fu and fv) then return nil end
    -- further apart than a ball: by way of the overlay, read from the end that has a search kept
    -- or is asked about more (it is asked about again), against the other end's portals. The two
    -- ways round give the same number: it is the least over both ends' portals either way.
    local lc = G.lc
    lc[u], lc[v] = (lc[u] or 0) + 1, (lc[v] or 0) + 1
    local a, fb
    if G.treeOf[u] then a, fb = u, fv
    elseif G.treeOf[v] then a, fb = v, fu
    elseif lc[u] > lc[v] then a, fb = u, fv
    else a, fb = v, fu end
    local T = tree(G, a)
    local best
    for i = 1, #fb do
        local f = fb[i]
        local q = f % 4096
        local t = T[q] + (f - q) / 4096
        if t < INF and (not best or t < best) then best = t end
    end
    G.pairs[key] = best or false
    G.pairsN = G.pairsN + 1
    if cp then cp() end
    return best and best / 2
end

--- Yards along the graph from node u to node v, or nil when no way is known: the two are in
--- different parts of the graph, or the overlay does not join them. At most Roads.CACHE pairs are
--- remembered. `checkpoint` (optional) is called between searches, never inside one. The yards
--- are the same whichever order the pairs are asked in and whichever end is asked from.
function Roads.Between(G, u, v, checkpoint)
    if u == v then return 0 end
    for attempt = 1, 3 do
        local r = between(G, u, v, attempt < 3 and checkpoint or nil)
        if r ~= nil then return r or nil end
    end
end

--- The shortest way from u to v by a search with no radius (about 35 ms on Kalimdor): the
--- value Roads.Between approximates. For tests and measuring only.
function Roads.Exact(G, u, v)
    if u == v then return 0 end
    local off, adj = G.off, G.adj
    gen = gen + 1
    local base = gen * 262144
    hn = 0
    scratch[u] = base
    push(u)
    while hn > 0 do
        local key = pop()
        local dd = floor(key / 32768)
        local x = key - dd * 32768
        if scratch[x] == base + dd then
            if x == v then return dd / 2 end
            for t = off[x], off[x + 1] - 1 do
                local a = adj[t]
                local arc = a % ARC
                for pass = 1, 2 do
                    if pass == 2 then
                        arc = (a - arc) / ARC
                        if arc == 0 then break end
                    end
                    local w = arc % 32768
                    local nd = dd + (arc - w) / 32768
                    if nd < 262144 then
                        local sv = scratch[w]
                        if sv < base or base + nd < sv then
                            scratch[w] = base + nd
                            push(nd * 32768 + w)
                        end
                    end
                end
            end
        end
    end
    return nil
end

---------------------------------------------------------------------------------------------
-- The way itself, for the waypoint (Guide.lua). These run on the main thread while a plan's
-- coroutine may be suspended at a checkpoint. No search yields half way, so the shared heap,
-- scratch and parent are free between them; the planner's between() already copes with caches
-- cleared or trees evicted by another call while it gave way (it returns nil and starts
-- again), which is what the guide's Between and Exit can do.
---------------------------------------------------------------------------------------------

--- Where node i is: x, y in world yards.
function Roads.NodeXY(G, i)
    local q = G.node[i]
    q = (q - q % 64) / 64
    local y2 = q % 131072
    return (q - y2) / 131072 / 2 - 32768, y2 / 2 - 32768
end

--- The shortest way from node u to node v: its nodes from u to v, its yards (as Roads.Exact counts them) and the
--- nodes the search took; nil when there is none (two parts of the graph) or it took more than maxExpand nodes
--- (nil: no limit). A*: the straight line is a lower bound of every walk (scaled by the least a yard can cost, 1
--- with Travel's knobs, and rounded down as the weights are rounded up), so the way found is the shortest; a way
--- inside one ball takes no more nodes than the ball (Guide.lua asks for no other).
function Roads.Path(G, u, v, maxExpand)
    if u == v then return { u }, 0, 0 end
    if part(G, u) ~= part(G, v) then return nil end
    local node, off, adj, o = G.node, G.off, G.adj, G.opts
    local hf = min(1, o.swim, o.swim * o.deep) * min(1, o.offroad)
    local q = node[v]
    q = (q - q % 64) / 64
    local gy = q % 131072
    local gx = (q - gy) / 131072
    gen = gen + 1
    local base = gen * 262144
    hn = 0
    scratch[u] = base
    parent[u] = 0
    q = node[u]; q = (q - q % 64) / 64
    local y2 = q % 131072
    local dx, dy = (q - y2) / 131072 - gx, y2 - gy
    push((floor(hf * sqrt(dx * dx + dy * dy)) * 262144 + 262143) * 32768 + u)
    local taken = 0
    while hn > 0 do
        local key = pop()
        local x = key % 32768
        local r = (key - x) / 32768
        local g = 262143 - r % 262144
        if scratch[x] == base + g then
            if x == v then
                local list, k, y = {}, 0, v
                while y ~= 0 do k = k + 1; list[k] = y; y = parent[y] end
                for i = 1, floor(k / 2) do list[i], list[k + 1 - i] = list[k + 1 - i], list[i] end
                return list, g / 2, taken
            end
            taken = taken + 1
            if maxExpand and taken > maxExpand then return nil end
            for t = off[x], off[x + 1] - 1 do
                local a = adj[t]
                local arc = a % ARC
                for pass = 1, 2 do
                    if pass == 2 then
                        arc = (a - arc) / ARC
                        if arc == 0 then break end
                    end
                    local w = arc % 32768
                    local nd = g + (arc - w) / 32768
                    if nd < 262144 then
                        local sv = scratch[w]
                        if sv < base or base + nd < sv then
                            scratch[w] = base + nd
                            parent[w] = x
                            local p = node[w]; p = (p - p % 64) / 64
                            local py = p % 131072
                            local ex, ey = (p - py) / 131072 - gx, py - gy
                            push(((nd + floor(hf * sqrt(ex * ex + ey * ey))) * 262144 + 262143 - nd) * 32768 + w)
                        end
                    end
                end
            end
        end
    end
    return nil
end

--- For a way longer than a ball (Roads.Between more than opts.radius): the node by which the way from u to v leaves
--- u's ball, a portal: of those whose yards (inside the ball, then along the overlay to v) are at most EXIT_SLACK more
--- than the least, the one furthest from u (the least alone can be u itself, or one just behind). Returns it, the
--- yards from it to v as Roads.Between counts them, and the yards from u to it; nil: no way known. The way from u to
--- it is inside the ball (Roads.Path). The ball must be several portal squares wide (2,000 yards against 400 in the
--- data: there is always a portal ahead inside it); one under about two squares can hold no portal ahead and the exit
--- is then the portal behind.
function Roads.Exit(G, u, v)
    if part(G, u) ~= part(G, v) then return nil end
    register(G, u)
    register(G, v)
    if G.pairsN >= Roads.CACHE then resetCaches(G) end
    if not G.done[u] then ball(G, u) end
    if not G.done[v] then ball(G, v) end
    local fu, T = G.front[u], tree(G, v)
    local best
    for i = 1, #fu do
        local f = fu[i]
        local p = f % 4096
        local t = T[p] + (f - p) / 4096
        if t < INF and (not best or t < best) then best = t end
    end
    if not best then return nil end
    local within = best * (1 + Roads.EXIT_SLACK) + 4 -- (+ 2 yards: rounding)
    local bestP, bestD
    for i = 1, #fu do
        local f = fu[i]
        local p = f % 4096
        local d = (f - p) / 4096
        if T[p] + d <= within and (not bestD or d > bestD) then bestP, bestD = p, d end
    end
    return G.portalNode[bestP], T[bestP] / 2, bestD / 2
end

return Roads
