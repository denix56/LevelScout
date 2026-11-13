-- core/Travel.lua: seconds to get from one location to another. Pure Lua: no game API.
-- Walking is straight-line distance times a detour factor. Known flight paths and
-- boats/zeppelins are used when they are faster.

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
            self.links[#self.links + 1] = { a = Geo.WorldLoc(l.a[1], l.a[2], l.a[3]),
                b = Geo.WorldLoc(l.b[1], l.b[2], l.b[3]), secs = (l.wait or 120) + (l.ride or 90), name = l.name }
        end
    end
    self.nodes, self.edges, self.fromCache = {}, {}, {}
    local travel = world and world.travel
    if travel and opts.knownNodes and next(opts.knownNodes) then
        local flySpeed = (travel.speeds and travel.speeds.fly) or 32
        for id, n in pairs(travel.nodes or {}) do
            if opts.knownNodes[id] then self.nodes[id] = Geo.WorldLoc(n[1], n[2], n[3]) end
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
    local a, b
    for id, nloc in pairs(self.nodes) do
        local w = self:Walk(loc, nloc)
        if w then
            if not a or w < a[2] then a, b = { id, w }, a
            elseif not b or w < b[2] then b = { id, w } end
        end
    end
    return a, b
end

-- Same continent: walk, or walk-fly-walk when flight paths make it faster.
function T:Land(a, b)
    local walk = self:Walk(a, b)
    if not walk then return nil end
    if not self.hasFlights or walk < Travel.MIN_WALK_FOR_FLIGHT then return walk, "walk" end
    local best, mode = walk, "walk"
    local a1, a2 = self:NearestNodes(a)
    local b1, b2 = self:NearestNodes(b)
    for _, na in ipairs({ a1, a2 }) do
        local flights = self:FlightsFrom(na[1])
        for _, nb in ipairs({ b1, b2 }) do
            local fly = flights[nb[1]]
            if fly and nb[1] ~= na[1] then
                local t = na[2] + Travel.FLIGHT_OVERHEAD + fly + nb[2]
                if t < best then best, mode = t, "fly" end
            end
        end
    end
    return best, mode
end

--- Seconds from a to b and how: "walk", "fly", "boat" (any transport) or "unknown".
function T:Seconds(a, b)
    if a.c == b.c then return self:Land(a, b) end
    local best
    for _, l in ipairs(self.links) do
        for pass = 1, 2 do
            local from, to = l.a, l.b
            if pass == 2 then from, to = l.b, l.a end
            if from.c == a.c and to.c == b.c then
                local t1, t2 = self:Land(a, from), self:Land(to, b)
                if t1 and t2 and (not best or t1 + l.secs + t2 < best) then best = t1 + l.secs + t2 end
            end
        end
    end
    if best then return best, "boat" end
    return Travel.NO_ROUTE, "unknown"
end
