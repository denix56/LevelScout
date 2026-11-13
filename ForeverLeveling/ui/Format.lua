-- ui/Format.lua: the words and numbers shown for a plan. Pure Lua: no game API.

local _, ns = ...

local Format = {}
ns.Format = Format

local floor = math.floor

--- 950 -> "950", 21400 -> "21.4k", 183000 -> "183k"
function Format.Number(n)
    n = n or 0
    if n < 1000 then return tostring(floor(n + 0.5)) end
    if n < 100000 then return (string.format("%.1fk", n / 1000):gsub("%.0k$", "k")) end
    return string.format("%.0fk", n / 1000)
end

--- 45 -> "under 1 min", 240 -> "4 min", 5400 -> "1 h 30 min"
function Format.Duration(seconds)
    seconds = seconds or 0
    if seconds < 60 then return "under 1 min" end
    local minutes = floor(seconds / 60 + 0.5)
    if minutes < 60 then return minutes .. " min" end
    local h, m = floor(minutes / 60), minutes % 60
    return m == 0 and (h .. " h") or (h .. " h " .. m .. " min")
end

function Format.Distance(yards)
    if not yards then return nil end
    if yards < 30 then return "here" end
    if yards < 1000 then return floor(yards / 10 + 0.5) * 10 .. " yd" end
    return string.format("%.1fk yd", yards / 1000)
end

local VERB = { kill = "Kill", collect = "Collect", use = "Use", buy = "Buy", ["do"] = "Do", run = "Run" }
Format.LABEL = { accept = "ACCEPT", turnin = "TURN IN", kill = "KILL", collect = "COLLECT", use = "USE", buy = "BUY", ["do"] = "DO",
    run = "DUNGEON" }

-- "Kobold Candles", "Kobold Candles, Gold Dust Exchange", "Kobold Candles +2 more"
local function questNames(step)
    local quests = step.quests or {}
    if #quests > 2 then return quests[1].name .. " +" .. (#quests - 1) .. " more" end
    local names = {}
    for _, q in ipairs(quests) do names[#names + 1] = q.name end
    return table.concat(names, ", ")
end

-- The different things one stop collects or kills: { "Dirty Knucklebones 2/9", "Recovered Tome 0/5" }.
local function partLines(step)
    local out, seen = {}, {}
    for _, p in ipairs(step.parts or {}) do
        local text = p.label or "?"
        if p.total then text = text .. string.format(" %d/%d", p.have or 0, p.total)
        elseif p.need and p.need > 1 then text = text .. " x" .. p.need end
        if not seen[text] then seen[text] = true; out[#out + 1] = text end
    end
    return out
end

--- True when one stop serves several different things (two quests' items from the same mobs).
function Format.IsShared(step)
    return step.kind == "work" and #partLines(step) > 1
end

--- The headline of a step: what to do. Also the waypoint's title.
function Format.StepTitle(step)
    if step.kind == "accept" then return "Accept: " .. questNames(step) end
    if step.kind == "turnin" then return "Turn in: " .. questNames(step) end
    local verb = VERB[step.action] or "Do"
    if step.action == "do" then return questNames(step) end
    if step.action == "run" then return "Run " .. (step.target or "the dungeon") end
    local target = step.target or "?"
    local parts = step.parts or {}
    -- several things from the same mobs: the stop is about the mob
    if Format.IsShared(step) and step.kills and step.from then return "Kill " .. step.from end
    if Format.IsShared(step) then return verb .. " " .. target .. " +" .. (#partLines(step) - 1) .. " more" end
    if #parts == 1 and parts[1].need and parts[1].need > 1 and step.action ~= "buy" then
        return string.format("%s %s x%d", verb, target, parts[1].need)
    end
    return verb .. " " .. target
end
ns.StepTitle = Format.StepTitle

--- The second line: who or where, progress, and what it takes.
function Format.StepDetail(step)
    local bits, lines = {}, nil
    if step.kind ~= "work" then
        if step.target then bits[#bits + 1] = step.target end
        if step.guessed then bits[#bits + 1] = "turn-in place is a guess" end
        if step.needLevel and step.kind == "accept" then bits[#bits + 1] = "needs level " .. step.needLevel end
    else
        local parts = step.parts or {}
        if Format.IsShared(step) then
            lines = partLines(step) -- one line each, so none is cut off
        else
            if step.from and step.from ~= step.target then bits[#bits + 1] = "from " .. step.from end
            if parts[1] and parts[1].total and (parts[1].have or 0) > 0 then
                bits[#bits + 1] = string.format("%d/%d done", parts[1].have, parts[1].total)
            end
        end
        if step.kills and (step.action == "collect" or lines) then bits[#bits + 1] = "about " .. step.kills .. " kills" end
        if parts[1] and parts[1].guessed then bits[#bits + 1] = "count is a guess" end
    end
    if step.action == "run" then
        local n = #(step.quests or {})
        bits[#bits + 1] = string.format("%d quest%s inside", n, n == 1 and "" or "s")
    end
    if step.group then bits[#bits + 1] = "|cffffcc40group|r" end
    bits[#bits + 1] = Format.Duration((step.travel or 0) + (step.seconds or 0))
    local last = table.concat(bits, "  |cff5f646e·|r  ")
    if lines then
        lines[#lines + 1] = last
        return table.concat(lines, "\n"), #lines
    end
    return last, 1
end

--- One line for a whole plan: "12 steps  ·  48 min".
function Format.PlanSummary(plan)
    local n = #plan.steps
    if n == 0 then return "Nothing to do here right now" end
    return string.format("%d step%s  |cff5f646e·|r  %s  |cff5f646e·|r  %s XP", n, n == 1 and "" or "s",
        Format.Duration(plan.seconds), Format.Number(plan.xp))
end

--- "+5% (Well-Rested 5%)" for the engine's view.
function Format.Bonus(view)
    local parts = {}
    for _, b in ipairs(view.xpBuffs or {}) do parts[#parts + 1] = string.format("%s %d%%", b.name, b.bonus * 100 + 0.5) end
    return string.format("+%d%%", (view.xpBonus or 0) * 100 + 0.5) .. (#parts > 0 and (" (" .. table.concat(parts, ", ") .. ")") or "")
end
