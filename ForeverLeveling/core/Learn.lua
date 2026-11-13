-- core/Learn.lua: what the planner learns from play, one sample at a time. Pure Lua: no game API.
--
-- Two small online estimators. Both start from the database figure and move towards what this
-- player really sees as samples come in; neither keeps the samples themselves.
--
--   Pace        how this character's seconds per kill, per collected item and per object compare
--               with players' typical pace (Cost.Pace). Kept as the running mean of
--               log(own / typical), so one number carries over from one level band to the next,
--               and the last PACE_MEMORY samples count most (gear and talents change the pace).
--   Drop rates  kills and drops counted per item and mob: a Beta-Binomial estimate whose prior
--               is the database rate, worth DROP_PRIOR_KILLS kills.

local _, ns = ...

local Learn = {}
ns.Learn = Learn

local log, exp, min, max = math.log, math.exp, math.min, math.max

Learn.PACE_KEYS = { c = true, i = true, o = true } -- the Cost.Pace values that are learned
Learn.PACE_PRIOR = 3        -- the typical pace counts as this many samples of our own
Learn.PACE_MEMORY = 20      -- samples after which older ones fade (each new one then weighs 1/20)
Learn.PACE_MAX_RATIO = 4    -- a sample counts as at most this many times faster or slower than typical
Learn.DROP_PRIOR_KILLS = 20 -- the database drop rate counts as this many kills of our own
Learn.DROP_UNKNOWN_RATE = 0.35  -- where the estimate starts when the database has no rate...
Learn.DROP_UNKNOWN_KILLS = 4    -- ...worth this many kills...
Learn.DROP_UNKNOWN_MIN = 5      -- ...and used only after this many kills of our own

--- One pace sample: `ratio` = own seconds / typical seconds for `key` ("c", "i" or "o").
--- `store` is { [key] = { n = samples counted (capped), m = mean of log(ratio) } }.
--- Returns true when the sample was taken.
function Learn.AddPace(store, key, ratio)
    if type(store) ~= "table" or not Learn.PACE_KEYS[key] then return false end
    if type(ratio) ~= "number" or ratio ~= ratio or ratio <= 0 or ratio == math.huge then return false end
    local x = log(max(1 / Learn.PACE_MAX_RATIO, min(Learn.PACE_MAX_RATIO, ratio)))
    local rec = store[key]
    if type(rec) ~= "table" or type(rec.n) ~= "number" or type(rec.m) ~= "number" then
        rec = { n = 0, m = 0 }
        store[key] = rec
    end
    rec.n = min(rec.n + 1, Learn.PACE_MEMORY)
    rec.m = rec.m + (x - rec.m) / rec.n
    return true
end

--- What to multiply the typical pace for `key` by: 1 with no samples, the character's own
--- ratio once it has many.
function Learn.PaceFactor(store, key)
    local rec = type(store) == "table" and store[key] or nil
    if type(rec) ~= "table" or type(rec.n) ~= "number" or type(rec.m) ~= "number" or rec.n <= 0 then return 1 end
    return exp(rec.m * rec.n / (rec.n + Learn.PACE_PRIOR))
end

--- The typical pace (from Cost.Pace) adjusted to this character. Returns a new table.
function Learn.Pace(base, store)
    local out = {}
    for key, value in pairs(base) do
        out[key] = Learn.PACE_KEYS[key] and value * Learn.PaceFactor(store, key) or value
    end
    return out
end

local function dropKey(itemId, npcId) return itemId .. ":" .. npcId end

--- Count `kills` of a mob made while the item was wanted, and `drops` of the item from it.
--- `store` is { ["itemId:npcId"] = { k = kills, d = drops } }.
function Learn.AddDrops(store, itemId, npcId, kills, drops)
    if type(store) ~= "table" or not itemId or not npcId then return false end
    local key = dropKey(itemId, npcId)
    local rec = store[key]
    if type(rec) ~= "table" then
        rec = { k = 0, d = 0 }
        store[key] = rec
    end
    rec.k = (tonumber(rec.k) or 0) + (kills or 0)
    rec.d = (tonumber(rec.d) or 0) + (drops or 0)
    return true
end

--- Our own counts for an item from a mob: kills, drops (0, 0 when there are none).
function Learn.DropCounts(store, itemId, npcId)
    local rec = type(store) == "table" and store[dropKey(itemId, npcId)] or nil
    if type(rec) ~= "table" then return 0, 0 end
    return tonumber(rec.k) or 0, tonumber(rec.d) or 0
end

--- The drop chance to plan with: the database rate `prior` (0..1 or nil) moved towards our own
--- counts. Returns the rate (nil when nothing is known) and true when our counts changed it.
function Learn.DropRate(prior, store, itemId, npcId)
    local kills, drops = Learn.DropCounts(store, itemId, npcId)
    if kills <= 0 then return prior, false end
    drops = min(drops, kills) -- two items from one kill still count as one drop
    if prior then
        local weight = Learn.DROP_PRIOR_KILLS
        return (prior * weight + drops) / (weight + kills), true
    end
    if kills < Learn.DROP_UNKNOWN_MIN then return nil, false end
    local weight = Learn.DROP_UNKNOWN_KILLS
    return (Learn.DROP_UNKNOWN_RATE * weight + drops) / (weight + kills), true
end
