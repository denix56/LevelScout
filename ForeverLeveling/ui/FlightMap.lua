-- ui/FlightMap.lua: marks the flight point to fly to on the flight master's map.
-- When the way to the current step (or to the step pointed at by hand) starts with a flight,
-- the destination's pin gets a pulsing ring and a line in its tooltip. The player still picks
-- the flight; nothing is clicked for them.
--
-- For the modern flight map (FlightMapFrame, a map canvas whose pins carry taxiNodeData).
-- Its pins come from a pool and are reused for other flight points, so the ring is put on the
-- right pin again every FlightMap.EVERY seconds while the map is open.

local _, ns = ...
local Game, Guide = ns.Game, ns.Guide

local FlightMap = {}
ns.FlightMap = FlightMap

FlightMap.EVERY = 0.3 -- seconds between looks while the flight map is open
FlightMap.PIN_TEMPLATE = "FlightMap_FlightPointPinTemplate"
FlightMap.TOOLTIP = "ForeverLeveling: fly here"
local RING = "Interface\\Buttons\\UI-ActionButton-Border"
local COLOR = { 0.35, 1, 0.45 }

local watcher           -- child of the flight map: runs only while it is shown
local ring              -- the highlight, a child of the pin it is on
local marked            -- the pin the ring is on
local hooked = setmetatable({}, { __mode = "k" }) -- pins whose tooltip we add a line to
local told              -- the destination we said is missing from this map (once per opening)

--- The flight point the way starts with: { node, name }, or nil when it does not start with a flight.
function FlightMap.Destination()
    local pointed = Guide.Pointed()
    local way = pointed and pointed.trip or Guide.Trip()
    local first = way and way.first
    if not first or first.kind ~= "fly" or not first.to or not first.to.node then return nil end
    return { node = first.to.node, name = first.to.name }
end

local function buildRing()
    ring = CreateFrame("Frame")
    local tex = ring:CreateTexture(nil, "OVERLAY")
    tex:SetTexture(RING)
    tex:SetBlendMode("ADD")
    tex:SetVertexColor(COLOR[1], COLOR[2], COLOR[3])
    tex:SetAllPoints(ring)
    local pulse = ring:CreateAnimationGroup()
    pulse:SetLooping("BOUNCE")
    local fade = pulse:CreateAnimation("Alpha")
    fade:SetFromAlpha(1)
    fade:SetToAlpha(0.35)
    fade:SetDuration(0.6)
    ring.pulse = pulse
end

local function unmark()
    marked = nil
    if ring then
        ring.pulse:Stop()
        ring:Hide()
    end
end

local function mark(pin)
    if marked == pin and ring and ring:IsShown() then return end
    if not ring then buildRing() end
    marked = pin
    ring:SetParent(pin)
    ring:ClearAllPoints()
    ring:SetPoint("CENTER", pin, "CENTER", 0, 0)
    -- the border texture's ring fills about half of its square
    local size = math.max(pin:GetWidth() or 0, pin:GetHeight() or 0, 12) * 3.4
    ring:SetSize(size, size)
    ring:SetFrameLevel((pin:GetFrameLevel() or 1) + 1)
    ring:Show()
    ring.pulse:Play()
    -- the pin's own tooltip is drawn first; our line goes under it
    if not hooked[pin] then
        hooked[pin] = true
        pin:HookScript("OnEnter", function(self)
            local tip = rawget(_G, "GameTooltip")
            if self ~= marked or not ring or not ring:IsShown() or not tip or not tip:IsShown() then return end
            tip:AddLine(FlightMap.TOOLTIP, COLOR[1], COLOR[2], COLOR[3])
            tip:Show()
        end)
    end
end

-- The pin of a flight point on the open flight map (nil: not on it), and whether it can be flown to.
local function findPin(map, node)
    if type(map.EnumeratePinsByTemplate) ~= "function" then return nil end
    for pin in map:EnumeratePinsByTemplate(FlightMap.PIN_TEMPLATE) do
        local data = pin.taxiNodeData
        if type(data) == "table" and data.nodeID == node then
            -- Enum.FlightPathState: 0 current, 1 reachable, 2 unreachable
            return pin, data.state ~= 2
        end
    end
    return nil
end

--- Put the ring on the destination's pin (or take it away). Called while the flight map is open.
function FlightMap.Refresh()
    local map = rawget(_G, "FlightMapFrame")
    if not map or not map:IsShown() then return unmark() end
    local dest = FlightMap.Destination()
    if not dest then return unmark() end
    local ok, pin, reachable = pcall(findPin, map, dest.node)
    if ok and pin and reachable then return mark(pin) end
    unmark()
    -- the pins are drawn a moment after the map opens: only say so once they are there
    if ok and told ~= dest.node and (pin or FlightMap.pinsDrawn(map)) then
        told = dest.node
        ns.Print("%s is not a flight you can take from here.", tostring(dest.name or "The flight point of your route"))
    end
end

--- True once the flight map has drawn its pins.
function FlightMap.pinsDrawn(map)
    if type(map.EnumeratePinsByTemplate) ~= "function" then return false end
    local ok, any = pcall(function()
        for _ in map:EnumeratePinsByTemplate(FlightMap.PIN_TEMPLATE) do return true end
        return false
    end)
    return ok and any
end

-- The flight map is loaded on demand, the first time a flight master is talked to.
local function watch()
    local map = rawget(_G, "FlightMapFrame")
    if watcher or not map then return watcher ~= nil end
    watcher = CreateFrame("Frame", nil, map)
    local since = 0
    watcher:SetScript("OnUpdate", function(_, elapsed)
        since = since + elapsed
        if since < FlightMap.EVERY then return end
        since = 0
        FlightMap.Refresh()
    end)
    watcher:SetScript("OnHide", unmark)
    return true
end

--- Called once at login.
function FlightMap.Start()
    Game.Listen({ "TAXIMAP_OPENED", "TAXIMAP_CLOSED" }, function(event)
        if event == "TAXIMAP_CLOSED" then
            told = nil
            return unmark()
        end
        told = nil
        -- our handler can run before the game's own has loaded and shown the map
        if watch() then
            FlightMap.Refresh()
        elseif rawget(_G, "C_Timer") then
            Game.After(0, function() if watch() then FlightMap.Refresh() end end)
        end
    end)
end
