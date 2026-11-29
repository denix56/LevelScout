-- tools/import/roads.lua: the walk graph. Turns ForeverDB's routeData (Data/Routes_<continent>.lua:
-- the Forever client's terrain as nodes and edges) into the records LevelScout/data/Roads_<c>.lua
-- hold, which core/Roads.lua reads. Layout: docs/data-format.md ("Walk graph").
--
--   M.Build(routeData, opts) -> { [continent] = record }, counts
--   M.Encode(c, nodes, edges, opts) -> record        (also what the tests build their graphs with)
--
-- What is kept of ForeverDB's graph: no one-way edges (so a walk costs the same both ways), no
-- danger, no node without an edge, no part (connected piece) of fewer than MIN_PART nodes.
-- The portals and the overlay are worked out by core/Roads.lua, the same code the addon runs.

local here = ...
local Roads = assert(loadfile(here .. "/../../LevelScout/core/Roads.lua"))("LevelScout", {})
local travelNs = { Geo = {} }
assert(loadfile(here .. "/../../LevelScout/core/Travel.lua"))("LevelScout", travelNs)
local Travel = travelNs.Travel

local M = {}

M.MIN_PART = 50     -- nodes: a smaller piece of the graph is dropped (a pond, a fenced-in spot)
M.MAX_PARTS = 16    -- the part number takes 4 bits of a node's flag character
M.CELL = 256        -- yards: the grid nodes are sorted into
M.PORTAL_CELL = 400 -- yards: one portal per square
M.RADIUS = nil      -- the overlay's reach: Travel.ROADS_RADIUS
M.NEAREST = 4       -- portals an arc search takes however far they are
M.SPANNER = 1.01    -- an overlay arc is dropped when the others join its ends within this factor

local A64 = "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz-_"
local D = {}
for i = 1, 64 do D[A64:byte(i)] = i - 1 end
local floor = math.floor

local function n1(s, p) return D[s:byte(p)] end
local function n3(s, p) local a, b, c = s:byte(p, p + 2); return (D[a] * 64 + D[b]) * 64 + D[c] end

--- `v` as `len` characters of the alphabet, most significant first (zero-based, no sign).
function M.Enc(v, len)
    if v ~= floor(v) or v < 0 or v >= 64 ^ len then error("roads: " .. tostring(v) .. " does not fit " .. len .. " characters", 0) end
    local out = {}
    for i = len, 1, -1 do
        local d = v % 64
        out[i] = A64:sub(d + 1, d + 1)
        v = (v - d) / 64
    end
    return table.concat(out)
end
local enc = M.Enc

-- ForeverDB's flags (the contract in its Routes.lua).
local N_WATER, N_ENTRANCE = 1, 4
local E_ONEWAY = 2
local function hasBit(v, b) return floor(v / b) % 2 == 1 end

---------------------------------------------------------------------------------------------
-- ForeverDB's routeData[c] -> nodes and edges (one-based, as read)
---------------------------------------------------------------------------------------------

local function formatError(c)
    error("ForeverDB: routeData[" .. tostring(c) .. "] has an unknown format (changed?)", 0)
end

--- nodes = { { x, y, water, entrance }, ... }, edges = { { i, j, flags, oneway }, ... } (i, j: node numbers).
function M.Decode(c, d)
    if type(d) ~= "table" or d.v ~= 1 or type(d.nodes) ~= "string" or type(d.edges) ~= "string"
        or #d.nodes % 8 ~= 0 or #d.edges % 9 ~= 0 then
        formatError(c)
    end
    local nodes, edges = {}, {}
    for i = 1, #d.nodes / 8 do
        local p = (i - 1) * 8 + 1
        local flags = n1(d.nodes, p + 7)
        nodes[i] = { x = n3(d.nodes, p) / 2 - 32768, y = n3(d.nodes, p + 3) / 2 - 32768,
            water = hasBit(flags, N_WATER), entrance = hasBit(flags, N_ENTRANCE) }
    end
    for k = 1, #d.edges / 9 do
        local p = (k - 1) * 9 + 1
        local flags = n1(d.edges, p + 6)
        edges[k] = { n3(d.edges, p) + 1, n3(d.edges, p + 3) + 1, flags, hasBit(flags, E_ONEWAY) }
    end
    return nodes, edges
end

---------------------------------------------------------------------------------------------
-- Filtering, parts
---------------------------------------------------------------------------------------------

--- Part number of every node (0: the largest part, then by size, ties by the lowest node), and the
--- size of each part. Nodes without an edge are parts of one.
function M.Parts(n, edges)
    local parent = {}
    for i = 1, n do parent[i] = i end
    local function find(i)
        while parent[i] ~= i do
            parent[i] = parent[parent[i]]
            i = parent[i]
        end
        return i
    end
    for _, e in ipairs(edges) do
        local a, b = find(e[1]), find(e[2])
        if a ~= b then
            if a < b then parent[b] = a else parent[a] = b end
        end
    end
    local size, roots = {}, {}
    for i = 1, n do
        local r = find(i)
        if not size[r] then size[r] = 0; roots[#roots + 1] = r end
        size[r] = size[r] + 1
    end
    table.sort(roots, function(a, b)
        if size[a] ~= size[b] then return size[a] > size[b] end
        return a < b
    end)
    local rank, sizes = {}, {}
    for k, r in ipairs(roots) do rank[r] = k - 1; sizes[k - 1] = size[r] end
    local part = {}
    for i = 1, n do part[i] = rank[find(i)] end
    return part, sizes
end

--- ForeverDB's graph down to what LevelScout keeps. Returns nodes (with .part), edges ({ i, j, flags }
--- with i < j, no duplicates) and { oneway = one-way edges left out }.
function M.Filter(c, nodes, edges)
    local kept, seen, dropped = {}, {}, 0
    for _, e in ipairs(edges) do
        local a, b = e[1], e[2]
        if not (nodes[a] and nodes[b]) then formatError(c) end
        if e[4] then
            dropped = dropped + 1
        elseif a ~= b then
            if a > b then a, b = b, a end
            local key = a * 1048576 + b
            if not seen[key] then
                seen[key] = true
                kept[#kept + 1] = { a, b, e[3] }
            end
        end
    end
    local part, sizes = M.Parts(#nodes, kept)
    local map, outNodes, outEdges, nparts, big = {}, {}, {}, 0, {}
    for p = 0, #sizes do
        if sizes[p] and sizes[p] >= M.MIN_PART then big[p] = nparts; nparts = nparts + 1 end
    end
    if nparts > M.MAX_PARTS then
        error("ForeverDB: routeData[" .. c .. "] has " .. nparts .. " parts of " .. M.MIN_PART .. " nodes or more (at most "
            .. M.MAX_PARTS .. " fit)", 0)
    end
    for i, node in ipairs(nodes) do
        local p = big[part[i]]
        if p then
            outNodes[#outNodes + 1] = { x = node.x, y = node.y, water = node.water, entrance = node.entrance, part = p }
            map[i] = #outNodes
        end
    end
    for _, e in ipairs(kept) do
        if map[e[1]] then outEdges[#outEdges + 1] = { map[e[1]], map[e[2]], e[3] } end
    end
    return outNodes, outEdges, { oneway = dropped }
end

---------------------------------------------------------------------------------------------
-- Encoding
---------------------------------------------------------------------------------------------

--- The record for core/Roads.lua. nodes = { { x, y, water, entrance, part }, ... } (part: 0..15, 0 when
--- missing), edges = { { i, j, flags }, ... } (node numbers, one-based, i ~= j, no pair twice;
--- flags: 1 water, 4 road, 8 steep, 32 deep). Nodes are put in the order of a 256-yard grid, so
--- the nodes near a place are a few runs of numbers. opts = { src (where the graph is from),
--- swim, deep, offroad (the weights the overlay is built for: Travel's), radius }.
function M.Encode(c, nodes, edges, opts)
    opts = opts or {}
    local o = { swim = opts.swim or Travel.SWIM, deep = opts.deep or Travel.ROADS_DEEP,
        offroad = opts.offroad or Travel.OFFROAD, radius = opts.radius or M.RADIUS or Travel.ROADS_RADIUS }
    local n = #nodes
    if n == 0 or n >= 32768 then error("roads: " .. n .. " nodes (1 to 32767 fit)", 0) end
    -- half-yards, as stored
    local X2, Y2, minX, minY, maxX, maxY = {}, {}, math.huge, math.huge, -math.huge, -math.huge
    for i, node in ipairs(nodes) do
        local x2, y2 = floor((node.x + 32768) * 2 + 0.5), floor((node.y + 32768) * 2 + 0.5)
        if x2 < 0 or y2 < 0 or x2 >= 131072 or y2 >= 131072 then error("roads: node " .. i .. " is outside +-32768 yards", 0) end
        X2[i], Y2[i] = x2, y2
        minX, maxX, minY, maxY = math.min(minX, x2 / 2 - 32768), math.max(maxX, x2 / 2 - 32768), math.min(minY, y2 / 2 - 32768), math.max(maxY, y2 / 2 - 32768)
    end
    local cell = M.CELL
    local x0, y0 = floor(minX / cell) * cell, floor(minY / cell) * cell
    local cols, rows = floor((maxX - x0) / cell) + 1, floor((maxY - y0) / cell) + 1
    local parts = M.Parts(n, edges)
    -- sort by (cell, number)
    local order, cellOf = {}, {}
    for i = 1, n do
        local col, row = floor((X2[i] / 2 - 32768 - x0) / cell), floor((Y2[i] / 2 - 32768 - y0) / cell)
        cellOf[i] = col * rows + row
        order[i] = cellOf[i] * 1048576 + i
    end
    table.sort(order)
    local newOf, nodeChars, cellCount = {}, {}, {}
    for rank = 1, n do
        local i = order[rank] % 1048576
        newOf[i] = rank
        cellCount[cellOf[i]] = (cellCount[cellOf[i]] or 0) + 1
        local part = nodes[i].part or parts[i] or 0
        if part < 0 or part > 15 then error("roads: part " .. part .. " does not fit", 0) end
        nodeChars[rank] = enc(X2[i], 3) .. enc(Y2[i], 3) .. enc((nodes[i].water and 1 or 0) + (nodes[i].entrance and 2 or 0) + 4 * part, 1)
    end
    -- where each cell's nodes start (zero-based), and one more entry for the end
    local cellChars, at = {}, 0
    for k = 1, cols * rows + 1 do
        cellChars[k] = enc(at, 3)
        at = at + (cellCount[k - 1] or 0)
    end
    -- edges: i < j, sorted
    local list, flagOf = {}, {}
    for _, e in ipairs(edges) do
        local a, b = newOf[e[1]], newOf[e[2]]
        if a == b then error("roads: an edge from a node to itself", 0) end
        if a > b then a, b = b, a end
        local key = a * 32768 + b
        if flagOf[key] then error("roads: an edge twice", 0) end
        flagOf[key] = e[3] or 0
        list[#list + 1] = key
    end
    table.sort(list)
    local edgeChars = {}
    for k, key in ipairs(list) do
        local b = key % 32768
        edgeChars[k] = enc((key - b) / 32768 - 1, 3) .. enc(b - 1, 3) .. enc(flagOf[key], 1)
    end
    local record = {
        v = 1, c = c, src = opts.src or "", cell = cell, x0 = x0, y0 = y0, cols = cols, rows = rows,
        factors = tostring(o.swim) .. "|" .. tostring(o.deep) .. "|" .. tostring(o.offroad),
        portalCell = M.PORTAL_CELL, overlayRadius = o.radius, nearest = M.NEAREST, spanner = M.SPANNER,
        nodes = table.concat(nodeChars), edges = table.concat(edgeChars), cells = table.concat(cellChars),
    }
    -- the overlay, by the addon's own code
    local G = Roads.Decode(record, o)
    if not G then error("roads: the record for continent " .. tostring(c) .. " does not decode", 0) end
    local portals, arcs = Roads.BuildOverlay(G, record)
    local pc, ac = {}, {}
    for p, node in ipairs(portals) do pc[p] = enc(node - 1, 3) end
    for k, arc in ipairs(arcs) do ac[k] = enc(arc[1] - 1, 2) .. enc(arc[2] - 1, 2) .. enc(arc[3], 3) end
    record.portals, record.overlay = table.concat(pc), table.concat(ac)
    return record, { nodes = n, edges = #list, portals = #portals, arcs = #arcs }
end

---------------------------------------------------------------------------------------------
-- All continents
---------------------------------------------------------------------------------------------

--- routeData = ForeverDB's ns.routeData ({ [continent] = record }). Returns the records and the
--- counts for the report: { ["walk graph nodes (continent 0)"] = 30249, ... }.
function M.Build(routeData, opts)
    if type(routeData) ~= "table" or not next(routeData) then
        error("ForeverDB: ns.routeData is missing (format changed?)", 0)
    end
    local ids = {}
    for c in pairs(routeData) do ids[#ids + 1] = c end
    table.sort(ids)
    local records, counts = {}, {}
    for _, c in ipairs(ids) do
        local d = routeData[c]
        local nodes, edges = M.Decode(c, d)
        local keptNodes, keptEdges, info = M.Filter(c, nodes, edges)
        local src = tostring(d.build or "?") .. " " .. tostring(d.built or "?")
        local record, got = M.Encode(c, keptNodes, keptEdges, { src = src, swim = opts and opts.swim, deep = opts and opts.deep,
            offroad = opts and opts.offroad, radius = opts and opts.radius })
        records[c] = record
        local suffix = " (continent " .. c .. ")"
        counts["walk graph nodes" .. suffix] = got.nodes
        counts["walk graph edges" .. suffix] = got.edges
        counts["walk graph one-way edges left out" .. suffix] = info.oneway
        counts["walk graph portals" .. suffix] = got.portals
        counts["walk graph overlay arcs" .. suffix] = got.arcs
    end
    return records, counts
end

return M
