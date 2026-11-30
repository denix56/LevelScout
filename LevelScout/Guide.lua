-- Guide.lua: one waypoint for the current step. TomTom's arrow when TomTom is there, else the
-- game's own map pin. Only waypoints created here are ever removed.
--
-- The way to the current step is worked out from where the player stands (ns.Travel:Route):
-- when it starts at a flight master or a harbour, the waypoint points there first, and at the
-- step itself as soon as the flight has begun (the flight master is behind us then), and the
-- way is worked out afresh on landing.
--
-- On foot the waypoint is not the place itself but a spot Guide.LOOK_AHEAD yards ahead on the way there along the
-- walk graph (core/Roads.lua; the plan's travel object's graph), moved on as the player walks and worked out again
-- when they leave it; its title is the place's. In the air, while the hearthstone is the way, close to the place and
-- wherever the graph has no way, it is the place itself, as before. See `spotAhead`.
--   Guide.Follow(step, title, travel)  the Engine: this is the current step (nil: none)
--   Guide.Tick()                       about once a second: the player has moved
--   Guide.Trip()                       the way as it stands, for the window (see `evaluate`)
--   Guide.Pointed()                    the step pointed at by hand, for the window to highlight
--   Guide.ArrowHidden()                why the waypoint cannot be drawn here (instance, other continent)
--   Guide.Distance(step)               yards to a step: along the walk the waypoint follows, else straight
--   Guide.Show(step, title)            point at this step and stay there (a click in the window);
--                                      the way to it is worked out the same way, so the waypoint
--                                      goes to the flight master or harbour first when it starts there

local _, ns = ...
local Game, TomTom, Geo = ns.Game, ns.TomTom, ns.Geo

local Guide = {}
ns.Guide = Guide

Guide.mode = "none" -- "tomtom" | "map" | "none"
Guide.SETTLE = 2    -- a different way must come out this many times in a row before the waypoint moves
local shownKey
local shownLoc      -- where the waypoint is
local followed     -- { step, title, travel }: the plan's current step, as the Engine gave it
local trip          -- the way to it as last worked out (see `evaluate`)
local manual        -- { step, title, trip, pending }: the player pointed the arrow somewhere by hand; it
                    -- stays there until the next plan (trip and pending as for the followed step)
local lastTravel    -- the ns.Travel object of the last plan (the way to a step pointed at by hand)
local pending       -- { key, count, trip }: a different way that has not settled yet
local riding        -- on a flight path right now
local lastSeen      -- { loc, t }: where the player was at the last look (to notice a flight)
Guide.FLIGHT_SPEED = 20 -- yards per second no mount reaches: moving faster than this is a flight
Guide.PATH = true         -- on foot the waypoint goes along the walk (the plan's walk graph, Travel.ROADS), a spot
                          -- LOOK_AHEAD yards ahead (off: straight at the place, as before)
Guide.LOOK_AHEAD = 35     -- yards along the way to the spot (as ForeverDB's arrow); the place itself when it is this
                          -- close in a straight line, or the way is this short
Guide.OFF_PATH = 35       -- yards off the way: further, and it is worked out again from where we stand
Guide.NUDGE = 10          -- yards the spot moves on before the waypoint is moved (a move is a remove and an add)
Guide.RETRY = 3           -- seconds between two workings-out of the way to the same place (a new place: at once)
Guide.PATH_EXPAND = 4000  -- nodes one search may take (about 13 ms): a guard; each search stays inside one ball
                          -- (2,000 yards of walk, at most about 800 nodes in the data)
local walk  -- the way on foot the waypoint follows (see `walkTo`), or nil
local ahead -- { loc, x, y, tx, ty, title }: the spot the waypoint was last put at, while it is at one (else nil)

local function clear()
    TomTom.Clear()
    Game.ClearMapWaypoint()
    Guide.mode, shownKey, shownLoc = "none", nil, nil
end

-- Point at a step (nil clears). Does nothing when that step is already shown.
local function show(step, title)
    local loc = step and step.loc
    if not loc or not loc.map or not loc.mx then
        if shownKey then clear() end
        return Guide.mode
    end
    local key = string.format("%d:%.1f:%.1f:%s", loc.map, loc.mx, loc.my, tostring(title))
    if key == shownKey then return Guide.mode end
    clear()
    if TomTom.Set(loc.map, loc.mx / 100, loc.my / 100, title) then
        Guide.mode = "tomtom"
    elseif Game.SetMapWaypoint(loc.map, loc.mx / 100, loc.my / 100) then
        Guide.mode = "map"
    end
    shownKey, shownLoc = key, loc
    return Guide.mode
end

local function mapName(map)
    return map and ((ns.Zones and ns.Zones.Name(map)) or Game.MapName(map) or ("Map " .. tostring(map))) or nil
end

-- Where the player stands, as a location; nil inside an instance or on a map we do not know.
local function whereWeAre()
    local map, x, y = Game.GetPosition(Geo.HasMap)
    if not map then return nil end
    return Geo.Loc(map, x * 100, y * 100)
end

-- The way from where the player stands to a step:
--   { seconds, legs (from ns.Travel:Route, each end with its zone's name where known),
--     zone = the step's zone name when it is not the zone we are in (else nil),
--     rides = the fly and boat legs in order, first = rides[1],
--     target = { loc, name } where the waypoint goes instead of the step: the flight master or
--              harbour of the first ride (nil: the step itself),
--     key = what tells one way from another: the rides' ends and the zone }
-- nil when the position is unknown (inside an instance).
local function evaluate(step, travel)
    if not step or not step.loc or not step.loc.map then return nil end
    local here = whereWeAre()
    if not here then return nil end
    -- the plan has the hearthstone for this step (Planner.HEARTH): used now when it is ready, else its wait is said
    local stone, wait
    if step.hearth then
        local h = Game.GetHearth()
        if h.left == 0 and not Game.IsDead() then
            stone = { loc = step.hearth.loc, name = step.hearth.name, cast = step.hearth.cast, min = 0 }
        elseif (h.left or 0) > 0 then
            wait = h.left
        end
    end
    local route = travel and travel:Route(here, step.loc, stone) or nil
    local out = { seconds = route and route.seconds, legs = route and route.legs or {}, rides = {},
        zone = nil, stoneWait = wait }
    -- the step's zone when it is not the one we are in (zones, not the maps the points were
    -- recorded on: a camp's spots can be on the continent map)
    local zoneOf = ns.Zones and ns.Zones.ZoneAt
    local hereZone = zoneOf and zoneOf(here) or here.map
    local stepZone = zoneOf and zoneOf(step.loc, { hereZone }) or step.loc.map
    if stepZone ~= hereZone then out.zone = mapName(stepZone) end
    local parts = { out.zone or "" }
    for _, leg in ipairs(out.legs) do
        for _, point in ipairs({ leg.from, leg.to }) do
            if point.name and not point.loc.map then point.loc = Geo.OnMap(point.loc) or point.loc end
            if point.name and point.loc.map and not point.zone then point.zone = mapName(point.loc.map) end
        end
        if leg.kind ~= "walk" then
            out.rides[#out.rides + 1] = leg
            parts[#parts + 1] = leg.kind .. ":" .. tostring(leg.from.name) .. ">" .. tostring(leg.to.name)
        end
    end
    out.first = out.rides[1]
    -- (a hearth starts where we are: the waypoint stays on the step)
    if out.first and out.first.kind ~= "hearth" and out.first.from.loc.map and out.first.from.loc.mx then out.target = out.first.from end
    out.key = table.concat(parts, "|")
    return out
end

-- Is the player on a flight path? The game says so where it can; where it cannot, moving
-- faster than any mount between two looks is taken for one.
local function inFlight()
    local here = whereWeAre()
    local now, fast = Game.Now(), false
    if here and lastSeen then
        local d, dt = Geo.Dist(lastSeen.loc, here), now - lastSeen.t
        fast = d ~= nil and dt > 0 and dt < 5 and d / dt > Guide.FLIGHT_SPEED
    end
    if here then lastSeen = { loc = here, t = now } end
    return Game.OnTaxi() or fast
end

-- The way on foot from where we stand to a place, on graph G:
--   { G, c, tx, ty (the place it is for), u (the node it starts at), t (when it was worked out),
--     n, xs, ys (its points in world yards: the nodes, then the place itself), at (yards along it at each point),
--     s, k (yards along it and segment of where we were on it), partial (the place is further than a ball: the way
--     goes as far as where it leaves the ball, Roads.Exit), rest (then: the yards from there to the place) }
-- n is nil when there is no way (the place or we are not near the graph, two parts of it, the guard).
local function walkTo(G, here, loc, now)
    local Roads = ns.Roads
    local w = { G = G, c = here.c, tx = loc.x, ty = loc.y, t = now }
    local u, v = Roads.Snap(G, here), Roads.Snap(G, loc)
    w.u = u
    if not (u and v) then return w end
    local yards = Roads.Between(G, u, v)
    if not yards then return w end
    local to, rest = v, nil
    if yards > G.opts.radius then
        local exit, after, before = Roads.Exit(G, u, v)
        if not exit then return w end
        -- (an exit this close would be walked at once: the whole way instead, within the guard)
        if before >= 4 * Guide.LOOK_AHEAD then to, rest = exit, after end
    end
    local nodes = Roads.Path(G, u, to, Guide.PATH_EXPAND)
    if not nodes then return w end
    local xs, ys, at, n = {}, {}, { 0 }, 0
    for i = 1, #nodes do
        n = n + 1
        xs[n], ys[n] = Roads.NodeXY(G, nodes[i])
    end
    if not rest then
        -- the last point is the place itself, not its node (a step in a cave is past the entrance)
        local dx, dy = loc.x - xs[n], loc.y - ys[n]
        if dx * dx + dy * dy > 0.25 then n = n + 1; xs[n], ys[n] = loc.x, loc.y end
    end
    if n < 2 then return w end
    for i = 2, n do
        local dx, dy = xs[i] - xs[i - 1], ys[i] - ys[i - 1]
        at[i] = at[i - 1] + math.sqrt(dx * dx + dy * dy)
    end
    w.n, w.xs, w.ys, w.at, w.s, w.k = n, xs, ys, at, 0, 1
    if rest then
        local _, sv = Roads.Snap(G, loc)
        w.partial, w.rest = true, rest + (sv or 0)
    end
    return w
end

-- The nearest point of the way to (x, y) among its segments from LOOK_AHEAD yards behind where we were on it (w.s)
-- to 3 x LOOK_AHEAD ahead (a way that turns back past us is not taken a bend early): yards from it, yards along the
-- way, its segment. Pure: it changes nothing, so Guide.Distance can ask too. (At least one segment is always
-- looked at: w.k <= n - 1, and at[k] <= lo < hi after the walk back.)
local function project(w, x, y)
    local xs, ys, at = w.xs, w.ys, w.at
    local lo, hi = w.s - Guide.LOOK_AHEAD, w.s + 3 * Guide.LOOK_AHEAD
    local k = w.k
    while k > 1 and at[k] > lo do k = k - 1 end
    local bestD, bestS, bestK
    while k < w.n and at[k] <= hi do
        local ax, ay = xs[k], ys[k]
        local dx, dy = xs[k + 1] - ax, ys[k + 1] - ay
        local l2 = dx * dx + dy * dy
        local t = l2 > 0 and ((x - ax) * dx + (y - ay) * dy) / l2 or 0
        if t < 0 then t = 0 elseif t > 1 then t = 1 end
        local qx, qy = ax + t * dx - x, ay + t * dy - y
        local d = qx * qx + qy * qy
        if not bestD or d < bestD then bestD, bestS, bestK = d, at[k] + t * (at[k + 1] - at[k]), k end
        k = k + 1
    end
    return math.sqrt(bestD), bestS, bestK
end

-- The point s yards along the way (from segment k on), and whether it is the way's end.
local function along(w, s, k)
    local xs, ys, at, n = w.xs, w.ys, w.at, w.n
    if s >= at[n] then return xs[n], ys[n], true end
    while k < n - 1 and at[k + 1] < s do k = k + 1 end
    local len = at[k + 1] - at[k]
    local t = len > 0 and (s - at[k]) / len or 0
    return xs[k] + t * (xs[k + 1] - xs[k]), ys[k] + t * (ys[k + 1] - ys[k]), false
end

local function samePlace(w, loc) return math.abs(w.tx - loc.x) < 1 and math.abs(w.ty - loc.y) < 1 end

-- May the way be worked out again from here? Not within RETRY seconds of the last time, nor from the node it was
-- worked out from (that gives the same way: a player in a cave snaps to the entrance, far off the way).
local function again(w, G, here, now)
    if now - w.t < Guide.RETRY then return false end
    local u = ns.Roads.Snap(G, here)
    return u ~= nil and u ~= w.u
end

-- The spot the waypoint goes to on the way on foot to a place: x, y (world yards) LOOK_AHEAD yards ahead of where we
-- are on it, and where we stand; nil: straight at the place (no way to follow, or close to it). The graph is the
-- plan's own and only one it has decoded already: a decode here would be a hitch. The way is kept for the same
-- graph and place; a failed one is tried again like a left one (`again`). A partial way that has come within
-- 4 x LOOK_AHEAD of its end is worked out again from here, so the spot never runs past the end of it.
local function spotAhead(loc, travel)
    if not (Guide.PATH and ns.Roads and travel and travel.roads and travel.RoadGraph and loc and loc.x) then return nil end
    local here = whereWeAre()
    if not here or here.c ~= loc.c then return nil end
    local dx, dy = loc.x - here.x, loc.y - here.y
    if dx * dx + dy * dy <= Guide.LOOK_AHEAD * Guide.LOOK_AHEAD then return nil end
    local G = travel:RoadGraph(here.c, true)
    if not G then return nil end
    local now, w = Game.Now(), walk
    if not (w and w.G == G and samePlace(w, loc)) or (not w.n and again(w, G, here, now)) then
        w = walkTo(G, here, loc, now)
        walk = w
    end
    if not w.n then return nil end
    local off, s, k = project(w, here.x, here.y)
    if (off > Guide.OFF_PATH or (w.partial and w.at[w.n] - s < 4 * Guide.LOOK_AHEAD)) and again(w, G, here, now) then
        w = walkTo(G, here, loc, now)
        walk = w
        if not w.n then return nil end
        off, s, k = project(w, here.x, here.y)
    end
    w.s, w.k = s, k
    local x, y, theEnd = along(w, s + Guide.LOOK_AHEAD, k)
    if theEnd and not w.partial then return nil end -- the place itself
    return x, y, here
end

-- Point at a place along the way on foot (see spotAhead), under the title it has anyway. The waypoint stays where
-- it is while the spot has moved on less than NUDGE yards: a move is a remove and an add.
local function aim(loc, title, travel)
    local x, y, here = spotAhead(loc, travel)
    local spot
    if x then
        local a = ahead
        if a and a.title == title and math.abs(a.tx - loc.x) < 1 and math.abs(a.ty - loc.y) < 1
            and (a.x - x) ^ 2 + (a.y - y) ^ 2 < Guide.NUDGE * Guide.NUDGE then
            return show({ loc = a.loc }, title)
        end
        spot = Geo.OnMap(Geo.WorldLoc(loc.c, x, y), here.map)
    end
    if not spot then
        ahead = nil
        return show({ loc = loc }, title)
    end
    ahead = { loc = spot, x = x, y = y, tx = loc.x, ty = loc.y, title = title }
    return show({ loc = spot }, title)
end

-- The waypoint for a step and the way to it: where the way starts (a flight master, a harbour) until the ride has
-- begun, else the step itself; on foot a spot along the walk to either (`aim`). The title is the same as it was
-- before the spot: only the position changes.
local function pointAt(step, title, way, travel)
    if way and way.target and not riding then
        return aim(way.target.loc, ns.Format and ns.Format.TripTitle(way) or title, travel)
    end
    -- the way starts with the hearthstone: the arrow is at the step it takes us to, named for it (straight: the
    -- stone takes us there, not our feet)
    if way and way.first and way.first.kind == "hearth" and not riding and ns.Format then
        ahead = nil
        return show(step, ns.Format.TripTitle(way) .. ": " .. tostring(title))
    end
    if riding then -- in the air: straight at the step, as before
        ahead = nil
        return show(step, title)
    end
    return aim(step.loc, title, travel)
end

-- The way as it stands after another look (`now`), and what is still settling: the same way
-- is refreshed at once, a different one must come out Guide.SETTLE times in a row.
local function settle(way, waiting, now)
    if not now or not way or now.key == way.key then
        return now or way, nil -- (no position: the last way stays)
    elseif waiting and waiting.key == now.key and waiting.count + 1 >= Guide.SETTLE then
        return now, nil
    end
    return way, { key = now.key, count = (waiting and waiting.key == now.key) and waiting.count + 1 or 1 }
end

local function point()
    if manual then return pointAt(manual.step, manual.title, manual.trip, lastTravel) end
    if not followed then return show(nil) end
    return pointAt(followed.step, followed.title, trip, followed.travel)
end

--- Point at a step and keep the waypoint there until the Engine publishes its next plan
--- (nil clears). The way to it is worked out like the way to the current step (with the last
--- plan's travel object): when it starts with a flight or a boat, the waypoint goes to the
--- flight master or harbour first. Does nothing when that is already shown.
function Guide.Show(step, title)
    if not step then
        manual = nil
        return show(nil)
    end
    manual = { step = step, title = title, trip = evaluate(step, lastTravel) }
    return point()
end

--- The Engine's current step (nil: none), its waypoint title, and the ns.Travel object of the
--- plan (nil: the way is not worked out; the waypoint is the step). Points the waypoint.
--- `fresh`: the way is taken at once even for the same step (the plan knows new flight points:
--- nothing has to settle).
function Guide.Follow(step, title, travel, keepPointed, fresh)
    if not step then
        followed, trip, pending, manual = nil, nil, nil, nil
        walk, ahead = nil, nil
        return show(nil)
    end
    local was, loc = followed and followed.step.loc, step.loc
    local same = was and loc and was.map == loc.map and was.mx == loc.mx and was.my == loc.my and followed.title == title
    followed = { step = step, title = title, travel = travel }
    lastTravel = travel or lastTravel
    -- A step pointed at by hand stays pointed at through a new plan as long as the Engine says
    -- it is still there (a flight, a zone change and quest events all plan again; the player is
    -- still on the way to it). Otherwise the arrow goes back to the route.
    if not keepPointed then manual = nil end
    if same and trip and not fresh then
        Guide.Tick() -- the same step as before: a different way has to settle first
    else
        trip, pending = evaluate(step, travel), nil
        if manual and fresh then manual.trip, manual.pending = evaluate(manual.step, lastTravel) or manual.trip, nil end
    end
    return point()
end

--- The player has moved: work out the way again (to the current step, and to a step pointed
--- at by hand, which is where the waypoint then is). The waypoint and Guide.Trip() change only
--- when a different way (other flight points, another harbour, no flight any more) has come
--- out Guide.SETTLE times in a row; the times of the same way are refreshed at once.
--- Once a flight has begun the waypoint goes to the step itself: the flight master is behind
--- us. Nothing is worked out in the air; on landing the way from there is taken at once.
function Guide.Tick()
    if not followed then return Guide.mode end
    -- Dead or a ghost: the way is not worked out again (the run from the graveyard would point at
    -- another flight master); the waypoint stays as it was at death until we are alive again.
    if Game.IsDead() then
        pending, lastSeen = nil, nil
        if manual then manual.pending = nil end
        return Guide.mode
    end
    if inFlight() then
        riding, pending = true, nil
        if manual then manual.pending = nil end
        return point()
    end
    if riding then
        riding, pending = false, nil
        trip = evaluate(followed.step, followed.travel) or trip
        if manual then manual.trip, manual.pending = evaluate(manual.step, lastTravel) or manual.trip, nil end
        return point()
    end
    trip, pending = settle(trip, pending, evaluate(followed.step, followed.travel))
    if manual then manual.trip, manual.pending = settle(manual.trip, manual.pending, evaluate(manual.step, lastTravel)) end
    return point()
end

--- The way to the Engine's current step as it stands (see `evaluate`), or nil.
function Guide.Trip() return trip end

--- The step the player pointed the arrow at by hand (Guide.Show), while it lasts:
--- { step, title, trip (the way to it, as Guide.Trip) }, or nil.
function Guide.Pointed() return manual end

function Guide.Clear()
    followed, trip, pending, manual, riding = nil, nil, nil, nil, nil
    walk, ahead = nil, nil
    clear()
end

--- Why the waypoint cannot be drawn where the player is (TomTom hides its arrow, and the game
--- its pin, when it is on another continent or the player is in an instance), or nil: it can,
--- there is no waypoint, or the player's position is not known.
---   "instance"           the player is in an instance
---   "continent", name    the waypoint is on another continent (its name; nil when not known)
function Guide.ArrowHidden()
    if Guide.mode == "none" or not shownLoc then return nil end
    if Game.InInstance() then return "instance" end
    local map, x, y = Game.GetPosition(Geo.HasMap)
    if not map then return nil end
    local here, there = Geo.Loc(map, x * 100, y * 100), Geo.Loc(shownLoc.map, shownLoc.mx, shownLoc.my)
    -- (a map without geometry is its own continent here, not in the game: nothing is said)
    if here.c < 0 or there.c < 0 or here.c == there.c then return nil end
    return "continent", mapName(Geo.ContinentMap(there.c))
end

--- Yards from the player to a step: along the way on foot while the waypoint follows one to that step (from where we
--- stand to the way, then along it, and for a far step on from where the way worked out ends, as the planner counts
--- it), else in a straight line; never the yards to the spot ahead. nil: no position (instance), another continent.
function Guide.Distance(step)
    if not step or not step.loc then return nil end
    local here = whereWeAre()
    if not here then return nil end
    local w, loc = walk, step.loc
    if ahead and w and w.n and w.c == here.c and loc.x and samePlace(w, loc) then
        local off, s = project(w, here.x, here.y)
        if off <= Guide.OFF_PATH then return off + w.at[w.n] - s + (w.rest or 0) end
    end
    return Geo.Dist(here, loc)
end
