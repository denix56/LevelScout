-- Guide.lua: one waypoint for the current step. TomTom's arrow when TomTom is there, else the
-- game's own map pin. Only waypoints created here are ever removed.

local _, ns = ...
local Game, TomTom, Geo = ns.Game, ns.TomTom, ns.Geo

local Guide = {}
ns.Guide = Guide

Guide.mode = "none" -- "tomtom" | "map" | "none"
local shownKey

local function clear()
    TomTom.Clear()
    Game.ClearMapWaypoint()
    Guide.mode, shownKey = "none", nil
end

--- Point at a step (nil clears). Does nothing when that step is already shown.
function Guide.Show(step, title)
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
    shownKey = key
    return Guide.mode
end

function Guide.Clear() clear() end

--- Straight-line yards from the player to a step, or nil (instance, other continent).
function Guide.Distance(step)
    if not step or not step.loc then return nil end
    local map, x, y = Game.GetPosition(Geo.HasMap)
    if not map then return nil end
    return Geo.Dist(Geo.Loc(map, x * 100, y * 100), step.loc)
end
