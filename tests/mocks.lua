-- tests/mocks.lua: stand-ins for the WoW client (and TomTom) used by the addon's runtime files.

local M = {}

-- name -> the global's value before we replaced it (a sentinel stands for nil)
local NONE = {}
local originals = {}

local function set(name, value)
    if originals[name] == nil then
        local before = rawget(_G, name)
        originals[name] = before == nil and NONE or before
    end
    _G[name] = value
end
M.set = set

function M.reset()
    for name, before in pairs(originals) do
        if before == NONE then _G[name] = nil else _G[name] = before end
    end
    originals = {}
end

function M.makeTomTom()
    local T = {}
    function T:IsCrazyArrowEmpty() return true end
    function T:AddWaypoint() return {} end
    function T:RemoveWaypoint() end
    function T:IsValidWaypoint() return true end
    function T:DefaultCallbacks() return {} end
    return T
end

--- Install client basics. opts.tomtom = table|false, opts.versions = {Name = "x"}, opts.loaded = {Name = bool}
function M.install(opts)
    opts = opts or {}
    M.reset()
    local versions = { TomTom = "v4.4.1-release" }
    for k, v in pairs(opts.versions or {}) do versions[k] = v end
    local loaded = { TomTom = opts.tomtom ~= false }
    for k, v in pairs(opts.loaded or {}) do loaded[k] = v end
    set("C_AddOns", {
        GetAddOnMetadata = function(name, field)
            if field == "Version" and loaded[name] then return versions[name] end
        end,
        IsAddOnLoaded = function(name) return loaded[name] == true end,
    })
    if opts.tomtom ~= false then set("TomTom", opts.tomtom or M.makeTomTom()) end
    M.printed = {}
    set("print", function(...)
        local parts = {}
        for i = 1, select("#", ...) do parts[#parts + 1] = tostring(select(i, ...)) end
        M.printed[#M.printed + 1] = table.concat(parts, " ")
    end)
    M.frames = {}
    set("CreateFrame", function(kind, name)
        local f = M.widget(kind or "Frame")
        f.name = name
        -- the frame ns.Async drives its jobs with (see M.asyncFrame)
        local caller = debug.getinfo(2, "S")
        f.isAsync = caller and caller.source:find("Async%.lua$") ~= nil or nil
        M.frames[#M.frames + 1] = f
        if name then set(name, f) end
        return f
    end)
    set("UIParent", M.widget("Frame"))
    M.tooltip = M.widget("GameTooltip")
    M.tooltip.lines = {}
    function M.tooltip:SetOwner() self.lines = {} end
    function M.tooltip:AddLine(text) self.lines[#self.lines + 1] = text end
    function M.tooltip:AddDoubleLine(left, right) self.lines[#self.lines + 1] = left .. " | " .. right end
    set("GameTooltip", M.tooltip)
    M.clock = 0
    set("debugprofilestop", function() return M.clock end)
    set("GetTime", function() return M.clock / 1000 end)
    M.timers = {}
    set("C_Timer", { After = function(_, fn) M.timers[#M.timers + 1] = fn end })
    set("SlashCmdList", {})
end

--- A stand-in for any frame, texture or font string: remembers scripts, events, text, points
--- and visibility; every other method exists and does nothing (getters return 0).
function M.widget(kind)
    local w = { kind = kind, scripts = {}, events = {}, shown = true, children = {}, points = {} }
    function w:SetScript(name, fn) self.scripts[name] = fn end
    function w:HookScript(name, fn)
        local before = self.scripts[name]
        self.scripts[name] = function(...) if before then before(...) end; fn(...) end
    end
    function w:GetScript(name) return self.scripts[name] end
    function w:RegisterEvent(e) self.events[e] = true end
    function w:SetText(t) self.text = t end
    function w:GetText() return self.text end
    function w:Show() self.shown = true end
    function w:Hide() self.shown = false end
    function w:IsShown() return self.shown end
    function w:SetHeight(h) self.height = h end
    function w:GetHeight() return self.height or 0 end
    function w:SetSize(wd, h) self.width, self.height = wd, h end
    function w:ClearAllPoints() self.points = {} end
    function w:SetPoint(...) self.points[#self.points + 1] = { ... } end
    function w:GetPoint(i) local p = self.points[i or 1]; if p then return p[1], p[2], p[3], p[4], p[5] end end
    local function child(kind2)
        return function(self)
            local c = M.widget(kind2)
            c.parent = self
            self.children[#self.children + 1] = c
            return c
        end
    end
    w.CreateTexture, w.CreateFontString = child("Texture"), child("FontString")
    return setmetatable(w, { __index = function(_, key)
        if type(key) == "string" and key:match("^Get") then return function() return 0 end end
        if type(key) == "string" and key:match("^%u") then return function() end end
        return nil
    end })
end

--- The frame that drives background jobs (ns.Async), or nil when none is running.
--- (Told apart by who made it: other unnamed frames with an OnUpdate script, such as the flight
--- map's watcher while the map is open, are not background jobs.)
function M.asyncFrame()
    for i = #M.frames, 1, -1 do
        local f = M.frames[i]
        if f.isAsync and f.scripts.OnUpdate then return f end
    end
end

--- Run timers set with C_Timer.After and background jobs until nothing is left.
function M.settle(max)
    for _ = 1, max or 5000 do
        if #M.timers > 0 then
            local fns = M.timers
            M.timers = {}
            for _, fn in ipairs(fns) do fn() end
        end
        local f = M.asyncFrame()
        if f then
            M.clock = M.clock + 1
            f.scripts.OnUpdate(f, 0.02)
        elseif #M.timers == 0 then
            return true
        end
    end
    return false
end

--- Fire an event on every frame that registered it.
function M.fire(event, ...)
    for _, f in ipairs(M.frames) do
        if f.events[event] and f.scripts.OnEvent then f.scripts.OnEvent(f, event, ...) end
    end
end

--- Fire PLAYER_LOGIN on every frame that registered it.
function M.login()
    for _, f in ipairs(M.frames) do
        if f.events.PLAYER_LOGIN then f.scripts.OnEvent(f, "PLAYER_LOGIN") end
    end
end

return M
