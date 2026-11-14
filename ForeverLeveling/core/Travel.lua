-- core/Travel.lua: seconds to get from one location to another. Pure Lua: no game API.
-- Walking is straight-line distance times a detour factor. Known flight paths and
-- boats/zeppelins are used when they are faster.
--   travel:Seconds(a, b)  the time and the mode; called very often by the planner.
--   travel:Route(a, b)    the same choice with its legs (walk, fly, boat), for telling the
--                         player where to go; called for the current step only.

local _, ns = ...

local Travel = {}
ns.Travel = Travel

local Geo = ns.Geo
local huge = math.huge

Travel.DETOUR = 1.25          -- real paths are longer than straight lines
Travel.FLIGHT_OVERHEAD = 20   -- talking to the flight master, take-off and landing
Travel.MIN_WALK_FOR_FLIGHT = 240
Travel.NO_ROUTE = 1800        -- no known way between the points: a long, fixed cost

local T = {}
T.__index = T

--- world = ns.data.world; opts = { speed = yards per second, side = "a"|"h",
--- knownNodes = { [flightNodeId] = true } or nil (nil: no flight paths known) }.
function Travel.New(world, opts)
    opts = opts or {}
    local self = setmetatable({}, T)
    self.speed = opts.speed or 7
    self.side = opts.side
    self.links = {}
    for _, l in ipairs((world and world.links) or {}) do
        local s = (l.side or ""):lower()
        if s == "" or not self.side or s == self.side then
            -- "Boat between Menethil Harbor and Theramore Isle": the kind and the two ends, a first
            local kind, aName, bName = (l.name or ""):match("^(%S+) between (.+) and (.+)$")
            self.links[#self.links + 1] = { a = Geo.WorldLoc(l.a[1], l.a[2], l.a[3]),
                b = Geo.WorldLoc(l.b[1], l.b[2], l.b[3]), secs = (l.wait or 120) + (l.ride or 90), name = l.name,
                kind = kind, aName = aName, bName = bName }
        end
    end
    self.nodes, self.edges, self.fromCache = {}, {}, {}
    self.nearCache = setmetatable({}, { __mode = "k" }) -- location -> its two nearest flight nodes
    self.nodeNames, self.nodePoints = {}, {} -- for Route: the flight master's name and map point
    local travel = world and world.travel
    if travel and opts.knownNodes and next(opts.knownNodes) then
        local flySpeed = (travel.speeds and travel.speeds.fly) or 32
        for id, n in pairs(travel.nodes or {}) do
            if opts.knownNodes[id] then
                self.nodes[id] = Geo.WorldLoc(n[1], n[2], n[3])
                self.nodeNames[id] = n[9]
                if n[4] and n[5] and n[6] then self.nodePoints[id] = { map = n[4], mx = n[5], my = n[6] } end
            end
        end
        for from, to, yards in (travel.flights or ""):gmatch("(%d+)>(%d+)>(%d+)>%d+") do
            from, to = tonumber(from), tonumber(to)
            if self.nodes[from] and self.nodes[to] then
                self.edges[from] = self.edges[from] or {}
                self.edges[from][to] = tonumber(yards) / flySpeed
            end
        end
        for from, to, secs in (travel.measured or ""):gmatch("(%d+)>(%d+)>(%d+)>%d+") do
            from, to = tonumber(from), tonumber(to)
            if self.edges[from] and self.edges[from][to] then self.edges[from][to] = tonumber(secs) end
        end
    end
    self.hasFlights = next(self.edges) ~= nil
    return self
end

function T:Walk(a, b)
    local d = Geo.Dist(a, b)
    return d and d * Travel.DETOUR / self.speed or nil
end

-- Shortest flight times from one node to every known node (few dozen nodes: plain Dijkstra).
function T:FlightsFrom(from)
    local hit = self.fromCache[from]
    if hit then return hit end
    local dist, done = { [from] = 0 }, {}
    while true do
        local cur, best = nil, huge
        for id, d in pairs(dist) do
            if not done[id] and d < best then cur, best = id, d end
        end
        if not cur then break end
        done[cur] = true
        for to, secs in pairs(self.edges[cur] or {}) do
            local nd = best + secs
            if not dist[to] or nd < dist[to] then dist[to] = nd end
        end
    end
    self.fromCache[from] = dist
    return dist
end

-- The two known flight nodes closest to a location: { {id, walkSeconds}, ... }.
function T:NearestNodes(loc)
    -- (remembered per location table; the planner's VALUE_CACHE switch covers it, for the bench)
    local cache = self.nearCache
    if ns.Planner and ns.Planner.VALUE_CACHE == false then cache = nil end
    local hit = cache and cache[loc]
    if hit then return hit[1], hit[2] end
    local a, b
    for id, nloc in pairs(self.nodes) do
        local w = self:Walk(loc, nloc)
        if w then
            if not a or w < a[2] then a, b = { id, w }, a
            elseif not b or w < b[2] then b = { id, w } end
        end
    end
    if cache then cache[loc] = { a, b } end
    return a, b
end

-- Same continent: walk, or walk-fly-walk when flight paths make it faster.
-- Returns the seconds and the mode; for a flight also the two nodes as { id, walkSeconds }
-- (where to take off, where to land) and the seconds in the air.
function T:Land(a, b)
    local walk = self:Walk(a, b)
    if not walk then return nil end
    if not self.hasFlights or walk < Travel.MIN_WALK_FOR_FLIGHT then return walk, "walk" end
    local best, mode, from, to, air = walk, "walk", nil, nil, nil
    local a1, a2 = self:NearestNodes(a)
    local b1, b2 = self:NearestNodes(b)
    for _, na in ipairs({ a1, a2 }) do
        local flights = self:FlightsFrom(na[1])
        for _, nb in ipairs({ b1, b2 }) do
            local fly = flights[nb[1]]
            if fly and nb[1] ~= na[1] then
                local t = na[2] + Travel.FLIGHT_OVERHEAD + fly + nb[2]
                if t < best then best, mode, from, to, air = t, "fly", na, nb, fly end
            end
        end
    end
    return best, mode, from, to, air
end

-- Another continent: the fastest boat, zeppelin or other link. Returns the seconds, the
-- link and whether it is taken from its b end.
local function crossing(self, a, b)
    local best, link, back
    for _, l in ipairs(self.links) do
        for pass = 1, 2 do
            local from, to = l.a, l.b
            if pass == 2 then from, to = l.b, l.a end
            if from.c == a.c and to.c == b.c then
                local t1, t2 = self:Land(a, from), self:Land(to, b)
                if t1 and t2 and (not best or t1 + l.secs + t2 < best) then best, link, back = t1 + l.secs + t2, l, pass == 2 end
            end
        end
    end
    return best, link, back
end

--- Seconds from a to b and how: "walk", "fly", "boat" (any transport) or "unknown".
function T:Seconds(a, b)
    if a.c == b.c then
        local seconds, mode = self:Land(a, b)
        return seconds, mode
    end
    local best = crossing(self, a, b)
    if best then return best, "boat" end
    return Travel.NO_ROUTE, "unknown"
end

-- A point of a route: { name (flight point, harbour; nil for where we are and where we are going), loc }.
local function nodePoint(self, id)
    local loc, p = self.nodes[id], self.nodePoints[id]
    return { name = self.nodeNames[id], node = id,
        loc = { c = loc.c, x = loc.x, y = loc.y, map = p and p.map, mx = p and p.mx, my = p and p.my } }
end

-- The legs of Land(a, b), added to `legs`. `from` and `to` are the points for a and b.
local function landLegs(self, legs, a, b, from, to)
    local seconds, mode, na, nb, air = self:Land(a, b)
    if not seconds then return nil end
    if mode == "walk" then
        legs[#legs + 1] = { kind = "walk", from = from, to = to, seconds = seconds }
        return seconds
    end
    local off, on = nodePoint(self, na[1]), nodePoint(self, nb[1])
    legs[#legs + 1] = { kind = "walk", from = from, to = off, seconds = na[2] }
    -- One leg however many flight points the path passes: the game's flight map takes a
    -- click on the far end and flies through the points in between.
    legs[#legs + 1] = { kind = "fly", from = off, to = on, seconds = Travel.FLIGHT_OVERHEAD + air }
    legs[#legs + 1] = { kind = "walk", from = on, to = to, seconds = nb[2] }
    return seconds
end

--- The way from a to b behind Seconds(a, b): the same choice and the same total.
--- Returns { seconds, mode, legs = { { kind = "walk"|"fly"|"boat", from, to, seconds,
---           name, transport (boat legs: the link's name and its kind, "Boat", "Zeppelin", ...) }, ... } }
--- where from and to are { name, loc, node (flight node id) }: a flight point or a harbour, or
--- only { loc } for a and b themselves. A walk leg can be zero seconds long (standing at the
--- flight master). No known way (mode "unknown"): no legs, and Travel.NO_ROUTE seconds.
function T:Route(a, b)
    local legs = {}
    local from, to = { loc = a }, { loc = b }
    if a.c == b.c then
        local seconds, mode = self:Land(a, b)
        landLegs(self, legs, a, b, from, to)
        return { seconds = seconds, mode = mode, legs = legs }
    end
    local best, link, back = crossing(self, a, b)
    if not best then return { seconds = Travel.NO_ROUTE, mode = "unknown", legs = legs } end
    local on = { name = back and link.bName or link.aName, loc = back and link.b or link.a }
    local off = { name = back and link.aName or link.bName, loc = back and link.a or link.b }
    landLegs(self, legs, a, on.loc, from, on)
    legs[#legs + 1] = { kind = "boat", from = on, to = off, seconds = link.secs, name = link.name, transport = link.kind }
    landLegs(self, legs, off.loc, b, off, to)
    return { seconds = best, mode = "boat", legs = legs }
end
