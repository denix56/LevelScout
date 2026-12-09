# Design: a red quest waits until it is orange; red mobs postpone a quest; the held route is put right in place

Branch `red-orange`, worktree `/Users/denyssenkin/foreverguide/.claude/worktrees/red-orange`. Do not `git add`
this file. Do not run `./run_tests.sh` or the benches (the user forbids test runs unasked): a syntax check
per changed file is fine, e.g. `./.tools/bin/lua5.1 -e "assert(loadfile('LevelScout/core/Planner.lua'))"`.
No new files under `LevelScout/` (so no mode-755 issue).

## 0. The two requests

1. "you have red quest in your plan at the current step. you should check after each step completed if the
   closest red quest in plan will become at least orange looking from my current lvl and xp and if it is not
   reachable - locally modify plan so i will reach that lvl (like turn in quests or do some other quest in the
   meantime)". Screenshot: level 38, Riverglades; step 1 = work for [43] Smuggler's Paradise (taken, 0/8, red);
   step 2 = turn in [42] It Takes Guts (+3.5k), then "Level 39 from here".
2. (added) "look not only on quest when asserting whether the quest is red, but also the mobs that are around
   the location where the quest is done. if there are regular (non elite) red mobs - postpone the quest".

## 1. Decisions (read these first)

- **Red = 5 or more levels above the player** (`Cost.RED_QUEST` = 5; new `Cost.RED_MOB` = 5 for mobs). Not red
  any more ("orange") at `level - 4`, i.e. `needLevel = level - RED + 1`, for a quest and for a mob alike.
- **A taken red quest that is not complete is a quest for a later level**, exactly like an untaken one: status
  "later" with `needLevel`, then `gatedModel` in `collect` builds it at that level with `gate` = level-ups from
  now, from the character's current level and XP (`ctx.levelUps` = `Cost.LevelUps(level, UnitXP, UnitXPMax)`).
  Its W and T stops may only come after that level-up (existing `gateOf`/`bounds`/`score`). It stays `held`
  (taken): never dropped as slow. Kill times and XP are valued at the gate level (the model is rebuilt at
  `need`, as `gatedModel` already does). Its own kills cannot count toward its own gate (the gate is checked
  against the level-ups reached *before* the stop).
- **Complete in the log: no gate** (confirmed: Model already skips the red rule for `entry.isComplete`; the
  game lets you turn in a red quest, and a complete quest has no work stop, so the mob rule does not touch it).
- **The "red quest comes along" exception is removed** (the `reds` block in `collect`). Reason: it is exactly
  "a red quest in the plan worked while red", and it would flip the moment the player accepts the quest (taken
  → gated → its shared camp stop split off). Untaken red quests were already gated; the only change for them is
  that they no longer come along at today's level. **Flag this to the user.**
- **Red mobs**: a quest whose *work stop* (W, not pickup or turn-in: "where the quest is done") has a regular
  hostile mob 5+ levels above the player within **80 yards** waits for `highest mob level - 4`. Combined by `max`
  with the quest's own orange level, `task.tooHigh` and its minimum level, through the same `needLevel` →
  `gatedModel` → `gate`. Not in a dungeon's plan.
- **Held route repair = one new function `reachGates` in `Planner.Plan`, run at the start of `finish`**, for
  every plan except `exact` and `border` ones:
  1. only for a seeded plan (`opts.seed`: the held route, or a kept order): every quest the rebuilt seed has
     before its level comes out (with its follow-ups) and goes back with `r:try` = cheapest place after its
     level-up, everything else of the route untouched;
  2. every `held` gated quest that is not in the route goes in the same way, nearest gate first;
  3. a `held` gated quest that does not fit (the route never reaches its level) gets XP: the quest not in the
     route with the best XP per added second goes in at its cheapest place, then the next, until it fits; if it
     never fits the route is restored and the quest waits under Later.
  Plus: the slow-quest drop never drops a quest whose removal would leave a `held` quest before its level.
- "Turn in complete quests first": in a held route every complete quest is already in the route (it is `held`)
  and `soon` (runs before) puts its turn-in inside the window, so moving the gated stop after the level-up *is*
  "turn in first, then do the red quest". Pulling turn-ins forward instead was rejected: it is a detour nothing
  prices, while re-inserting the gated stops is priced by the cheapest-insertion rule.
- "Closest red quest": all of them are handled, in route order (`brokenGate` returns the earliest), then the
  unrouted ones by gate (lowest first).
- **Unreachable within `Planner.LEVELS_AHEAD` (3 level-ups)**: `gatedModel` returns nil, the quest is listed
  under Later ("At level N" in the window), not planned. A held route that had it is then `RouteBroken` and is
  planned again once (as for any quest that "now waits for a level").
- Window: work steps of such a quest say "needs level N" (accept steps already do). No change to `grouped()`
  (it merges only accept/turn-in rows and already carries `needLevel`).

## 2. Code changes, file by file

### 2.1 `LevelScout/core/Cost.lua` (after line 13, `Cost.GROUP_CUTOFF`)

```lua
Cost.RED_MOB = 5              -- a mob this many levels above the player cons red: a quest done near one waits (Model)
Cost.RED_MOB_YARDS = 80       -- yards around a stop of work in which such a mob counts: the camp (0 = off)
```

Why 80: it is the project's "same camp" distance (`Planner.ON_THE_WAY_YARDS`). A work stop is the middle of the
densest 150-yard cell of its spawns (`Geo.Cluster`, `Geo.CELL`), so the camp's own spawns are mostly within
~75 yards of it; further out is the next camp, which the route does not walk you through. The whole camp
(`Geo.CELL` plus neighbours, 450 yards) would catch neighbouring sub-zones of another level band.
Measured in Riverglades: every Eastsea Buccaneer spawn (41-42) has an Eastsea Musketeer (42-43) within 80
yards; 56 of 189 have an Eastsea Raider (44-45), 57 an Eastsea Bombardier (43-44).

### 2.2 `LevelScout/core/Model.lua`

a) Doc comment of `Model.Build` (lines 129-144): `"later"   needs a higher level (`needLevel`: its required
level, a red quest (taken or not), its own targets too strong, or red mobs where it is done)`. Remove the
sentence about `m.red`.

b) Lines 200-210 (the red rule) become:

```lua
    -- A red quest (5 or more levels above us) waits until it is orange, also when it is taken: the
    -- planner plans it after the level-up at which it is (Planner: `gate`), or lists it under Later.
    -- Once it is complete only the turn-in is left, and that is planned. (A dungeon's plan takes no
    -- quest for a later level: there a taken one is planned at today's level, as before.)
    local shownLevel = (entry and type(entry.level) == "number" and entry.level > 0) and entry.level or q.level
    if shownLevel - ctx.level >= Cost.RED_QUEST and not (entry and entry.isComplete) and not (taken and ctx.dungeon) then
        m.status, m.needLevel, m.detail = "later", shownLevel - Cost.RED_QUEST + 1, "red quest"
    end
```

`m.red` is gone (its only reader was the `reds` block, removed below).

c) New, between `Model.MinLevel` (ends line 127) and `Model.Build`:

```lua
Model.MOB_CELL = 20 -- yards: the cells the red-mob check keeps each map's regular mobs in (the highest level per cell)

-- Each map's regular mobs (Data.MobSpawns) in cells of MOB_CELL yards, the highest level per cell;
-- made the first time the map is asked about and kept while that data is (a new Init makes new data).
local mobGrids = setmetatable({}, { __mode = "k" })
local function mobGrid(map)
    local sp = ns.Data.MobSpawns(map)
    if not sp then return nil end
    local g = mobGrids[sp]
    if g then return g end
    g = {}
    local C, floor = Model.MOB_CELL, math.floor
    for i = 1, sp.n do
        local l = Geo.Loc(map, sp.mx[i], sp.my[i])
        local key = (floor(l.x / C) + 5000) * 1e4 + (floor(l.y / C) + 5000)
        local lv = sp.lv[i]
        if not g[key] or g[key] < lv then g[key] = lv end
    end
    mobGrids[sp] = g
    return g
end

--- The highest level of a regular mob (Data.MobSpawns) spawning within Cost.RED_MOB_YARDS of `loc` on
--- loc's map (a cell counts when its middle is that close), or nil: none, or no index yet.
function Model.HighestMobNear(loc)
    if not (loc and loc.map and loc.x and loc.y) then return nil end
    local g = mobGrid(loc.map)
    if not g then return nil end
    local C, R, floor = Model.MOB_CELL, Cost.RED_MOB_YARDS, math.floor
    local cx, cy, k = floor(loc.x / C), floor(loc.y / C), ceil(R / C)
    local top
    for dx = -k, k do
        for dy = -k, k do
            local lv = g[(cx + dx + 5000) * 1e4 + (cy + dy + 5000)]
            if lv and (not top or lv > top) then
                local ex, ey = (cx + dx + 0.5) * C - loc.x, (cy + dy + 0.5) * C - loc.y
                if ex * ex + ey * ey <= R * R then top = lv end
            end
        end
    end
    return top
end

-- Red mobs where the quest is done (Cost.RED_MOB): a regular mob 5 or more levels above us within
-- Cost.RED_MOB_YARDS of a stop of its work (its own targets too) makes it wait, as a red quest does,
-- until the level at which none of them is red (their highest level minus 4).
local function redMobs(m, ctx)
    if (Cost.RED_MOB_YARDS or 0) <= 0 then return end
    for _, t in ipairs(m.tasks) do
        local top = t.loc and Model.HighestMobNear(t.loc)
        if top and top - ctx.level >= Cost.RED_MOB then
            if m.status == "ok" then m.status, m.detail = "later", "red mobs where it is done" end
            m.needLevel = max(m.needLevel or 0, top - Cost.RED_MOB + 1)
        end
    end
end
```

(`ceil`, `max` are Model's locals; `Geo` too.) 20-yard cells, k = 4: 81 table reads per work stop.
World coordinates stay under ~25,000 yards, so `+5000` cells and `*1e4` keys cannot collide.

d) At the very end of `Model.Build` (line 373, the last `return m`, after the escort block so an escort keeps
its "escort" status):

```lua
    if not ctx.dungeon and (m.status == "ok" or m.status == "later") then redMobs(m, ctx) end
    return m
```

Not `m.blocked` (blocked means "cannot be accepted yet" / "targets too strong"; red mobs do neither). The
early returns (dungeon's own quests, complete in the log, unlocated) are untouched, which is what we want.

### 2.3 `LevelScout/adapters/Data.lua`

a) `reset()` (line 130): `cache = { quest = {}, npc = {}, object = {}, item = {}, mobs = {} }`.

b) `Data.BuildIndex` (566-659): just before `Data._index = { ... }` (line 657) add the NPC-by-map pass, and add
`npcByMap = npcByMap` to the index table:

```lua
    -- NPCs that may be regular mobs, by the maps they stand on (Data.MobSpawns reads them)
    local npcByMap, npcPut = {}, {}
    local function putNpc(map, id)
        if not map or map <= 0 then return end
        local key = map * 1e7 + id
        if npcPut[key] then return end
        npcPut[key] = true
        local t = npcByMap[map]
        if not t then t = {}; npcByMap[map] = t end
        t[#t + 1] = id
    end
    if merge then
        if checkpoint then checkpoint() end
        merge.MobNpcMaps(putNpc, checkpoint)
        merge.ReleaseNpcCache()
    else
        local nids = {}
        for id in pairs(D.npcs or {}) do nids[#nids + 1] = id end
        table.sort(nids)
        for _, id in ipairs(nids) do
            for _, map in ipairs(entityMaps("n", id)) do putNpc(map, id) end
        end
    end
    for _, t in pairs(npcByMap) do table.sort(t) end
```

(Records mode = the unit tests: every fixture NPC by the maps of its spots; the record filter below decides.)

c) New, in the "Indexes" section after `Data.QuestsInZone`:

```lua
Data.MOB_LEVEL_SPREAD = 5 -- an NPC whose levels span more than this is no regular mob (scaled, or the data is off)
Data.MOB_MIN_SPOTS = 3    -- an NPC with fewer spots on the map is a named NPC, not a camp of mobs

--- Where regular mobs stand on a uiMap, for the red-mob check (ns.Model): { n, mx = {}, my = {}, lv = {} }
--- (their spots on that map, 0-100, and the NPC's highest level), from the NPCs the index puts on the map
--- whose record is rank 0 (not elite, rare elite, boss or rare), with no services (npcFlags 0), friendly to
--- neither faction (QuestieDB marks neutral beasts friendly to both), with known levels at most
--- MOB_LEVEL_SPREAD apart and at least MOB_MIN_SPOTS spots on the map. Kept per map until the next Init.
--- nil before the index is built.
function Data.MobSpawns(map)
    local index = Data._index
    if not (Data.usable and index and index.npcByMap) or type(map) ~= "number" then return nil end
    local hit = cache.mobs[map]
    if hit then return hit end
    local out, n, xs, ys = { mx = {}, my = {}, lv = {} }, 0, {}, {}
    for _, id in ipairs(index.npcByMap[map] or {}) do
        local rec = raw("npcs", id)
        if rec then
            local f = split(rec)
            local lo, hi = num(f[2]) or 0, num(f[3]) or 0
            if hi < lo then hi = lo end
            if (num(f[4]) or 0) == 0 and (num(f[5]) or 0) == 0 and (f[6] or "") == ""
                and hi > 0 and hi - lo <= Data.MOB_LEVEL_SPREAD then
                local k = 0
                for token in (f[7] or ""):gmatch("%S+") do
                    local m, x, y = Data.DecodeSpot(token)
                    if m == map then k = k + 1; xs[k], ys[k] = x, y end
                end
                if k >= Data.MOB_MIN_SPOTS then
                    for i = 1, k do n = n + 1; out.mx[n], out.my[n], out.lv[n] = xs[i], ys[i], hi end
                end
            end
        end
    end
    out.n = n
    cache.mobs[map] = out
    if mode == "merge" then ns.Merge.ReleaseNpcCache() end -- (the spawns of a few hundred NPCs were read)
    return out
end
```

The levels in the record are ForeverDB's observed ones first, then QuestieDB's (`Merge.Npc`); spots are
QuestieDB's spawns plus ForeverDB's observed spots. **Highest level** is used: the con colour is per mob, and
a 40-42 camp shows red 42s to a 37.

### 2.4 `LevelScout/adapters/Merge.lua`

In the "entities" section after `Merge.Npc` (line 750) (needs `uiMapOf`, `F`, `L`, `floor`, all in scope):

```lua
--- NPC ids under this are the original game's. QuestieDB also carries NPCs of other versions of the game
--- (Season of Discovery, Wrath, retail) next to Forever's own; such an NPC counts for the red-mob check only
--- when ForeverDB saw it in Forever, or it belongs to one of Forever's own areas (FOREVER_AREA_FROM on: the
--- original game's areas end near 3,500, QuestieDB's own stand-ins at 10,074; Riverglades is 16591).
Merge.CLASSIC_NPC_TOP = 20000
Merge.FOREVER_AREA_FROM = 15000

local MOB_KEYS = { "rank", "npcFlags", "friendlyToFaction", "zoneID" }

--- The NPCs that may be regular mobs, by the uiMaps they stand on (Data.BuildIndex, once): QuestieDB's NPCs of
--- rank 0, with no services (npcFlags 0), friendly to neither faction, of the original game or confirmed as
--- above. `put(map, id)` for the map of the NPC's own zone (QuestieDB's zoneID) and each map ForeverDB saw it on.
function Merge.MobNpcMaps(put, checkpoint)
    local ids = L.Npc.GetAllIds()
    for i = 1, #ids do
        local id = ids[i]
        local p = L.Npc.GetAll(id, MOB_KEYS)
        if p and (p[1] or 0) == 0 and (p[2] or 0) == 0 and (p[3] == nil or p[3] == "") then
            local area = p[4] or 0
            if id < Merge.CLASSIC_NPC_TOP or area >= Merge.FOREVER_AREA_FROM
                or F.npcLv[id] or F.qfNpcNames[id] or F.qfNpcSpots[id] then
                local map = uiMapOf(area)
                if map then put(map, id) end
                for token in (F.qfNpcSpots[id] or ""):gmatch("%S+") do
                    local n = tonumber(token, 36)
                    if n then put(floor(n / 1e6), id) end
                end
            end
        end
        if checkpoint and i % 250 == 0 then checkpoint() end
    end
end

--- QuestieDB's cache of the NPC fields read for the red-mob check, handed back (as ReleaseQuestCache does).
function Merge.ReleaseNpcCache()
    if rawget(_G, "Questie") or rawget(_G, "QuestieLoader") then return false end
    if type(L) ~= "table" or type(L.InvalidateCache) ~= "function" then return false end
    return (pcall(L.InvalidateCache, "Npc"))
end
```

(`LibQuestieDB.InvalidateCache("Npc")` exists: QuestieDB `src/api.lua:122`, case-insensitive datatype.)
The test mock (`tests/mocks.lua` `fakeQuestieDB`) has `GetAllIds`/`GetAll` and no `InvalidateCache`: fine.

### 2.5 `LevelScout/core/Planner.lua`

a) Constant, after `Planner.TIDY_GATES` (line 37):

```lua
Planner.REACH_GATES = true     -- a kept route's quest before its level goes after it, and a quest you have taken for a
                               -- later level gets the XP to reach it (see reachGates in Plan); false = as before (it waits)
```

b) `collect`:
- line 1481: `local models, order, undecided = {}, {}, {}` (drop `reds`).
- lines 1538-1540: delete the `elseif m.status == "later" and m.red and not m.blocked and #m.tasks > 0 then ...`
  branch; keep `elseif m.status == "later" then later(m) -- (a red quest too, taken or not: planned from the level it is orange)`.
- lines 1639-1679: delete the whole "A red quest normally waits. But when everything it asks for is in a camp ..."
  comment and its `do ... end` block. (`Geo` stays used elsewhere in the file.)
- Nothing else: `later(m)` → `gatedModel(m)` handles taken quests already (no pickup, so the pickup-map check
  is moot), copies `deps`, and the held loop at 1768-1789 runs over `order`, so a gated taken model gets `held`.

c) `describe` (W branch, after `step.group = needsGroup(node) or nil`, line 1862):

```lua
            local g = gateOf(node)
            step.needLevel = g > 0 and (r.level + g) or nil -- (a stop of a quest for a later level: "needs level N")
```

d) `Planner.Plan` doc (2014-2021, `hold`): add "a quest of the seed left before its level moves after it, and a
quest you have taken for a later level gets quests added to reach it (Planner.REACH_GATES, see reachGates)".

e) New Plan-local functions. Put them right after `local collected = lists` (line 2682) and before
`local function finish(searched)`. They use `r`, `opts`, `candidates`, `remaining`, `routedIds`, `checkpoint`,
`sync`, `takeOut`, `ready`, `exclusiveWith`, `gateOf`, `min`, `max` (all in scope there).

```lua
    -- A quest put in the route, as `commit` does, when the order rules and its level leave a place for it.
    local function put(m)
        if not r:try(m, true) then return false end
        remaining[m], routedIds[m.id] = nil, true
        return true
    end

    -- Is a quest you have taken (`held`) before the level it needs?
    local function heldBefore()
        if not r.gated then return false end
        local route, after = r.route, r:profile()
        for i = 2, #route do
            local node, d = route[i], after[i - 1]
            if gateOf(node) > d then
                if node.kind ~= "W" then
                    if node.quest.held then return true end
                else
                    for _, req in ipairs(node.reqs) do
                        if req.quest.held and (req.quest.gate or 0) > d then return true end
                    end
                end
            end
        end
        return false
    end

    -- Make room for a quest you have taken whose level the route never reaches: the quest out of the route
    -- that pays most per added second goes in at its cheapest place, then the next, until the quest fits
    -- after its level-up. When it never does, the route is put back as it was. A bound first: the route's
    -- XP and, for every quest out of it, its reward and its kills at today's level, with the rested bonus on
    -- those kills; when even that falls short of the level, nothing is tried.
    local function raise(m, want)
        local need = r.ups[m.gate]
        if not need then return false end
        local _, xp = r:totals()
        local kills = 0
        for _, c in ipairs(candidates) do
            if remaining[c] and not want[c] and not c.gate and not c.border then
                xp = xp + (c.xp or 0)
                for _, t in ipairs(c.tasks) do kills = kills + (t.kills or 0) * (t.xpPerKill or 0) end
            end
        end
        if xp + kills + min(kills, r.restedBonus) < need then return false end
        local snap = r:snapshot()
        while true do
            if put(m) then return true end
            local best, bestKey
            for _, c in ipairs(candidates) do
                if remaining[c] and not want[c] and not c.gate and not c.border
                    and not exclusiveWith(c, routedIds) and ready(r, c) then
                    local added, gain = r:try(c, false)
                    if added and gain > 0 then
                        local key = gain / max(added, 1)
                        if not best or key > bestKey then best, bestKey = c, key end -- (ties: the lower id)
                    end
                end
                if checkpoint then checkpoint() end
            end
            if not best then break end
            put(best)
        end
        r:restore(snap, candidates)
        sync()
        return false
    end

    -- Quests for a later level put right (Planner.REACH_GATES), before the tidy-up lists what stayed out.
    -- In a route kept from an earlier plan (opts.seed: the route on screen, held or not), a quest left
    -- before the level it needs (its level-up comes later than when the route was made) comes out with what
    -- follows from it and goes back after its level-up, each stop at its cheapest place: the rest of the
    -- route stays as it is. A quest you have taken (`held`) for a later level that is not in the route goes
    -- in the same way, the nearest level first; when the route never gets to its level, quests are added to
    -- reach it (raise). Returns the follow-ups left out because what they follow waits.
    local function reachGates()
        local waits = {}
        if not (Planner.REACH_GATES and r.gated) then return waits end
        local want, list = {}, {}
        local function wants(q)
            if not want[q] then want[q] = true; list[#list + 1] = q end
        end
        if opts.seed then
            for _ = 1, #candidates do
                local m = r:brokenGate()
                if not m or not r.routed[m] then break end
                takeOut(m, wants) -- (onOut sees it and each follow-up taken out with it, in that order)
            end
        end
        for g = 1, Planner.LEVELS_AHEAD do
            for _, m in ipairs(candidates) do
                if m.gate == g and m.held and remaining[m] then wants(m) end
            end
        end
        local tried, progress = {}, true
        while progress do
            progress = false
            for _, m in ipairs(list) do
                if remaining[m] and ready(r, m) and not exclusiveWith(m, routedIds) then
                    if put(m) then
                        progress = true
                    elseif m.gate and m.held and not tried[m] then
                        tried[m] = true
                        if raise(m, want) then progress = true end
                    end
                end
                if checkpoint then checkpoint() end
            end
        end
        for _, m in ipairs(list) do
            if remaining[m] and not m.gate then waits[m] = true end
        end
        return waits
    end
```

Notes for the coder:
- `r:try(m, true)` already rolls back on failure and, on success, sets `r.routed[m]` and the `dependents` links;
  `put` only adds `remaining`/`routedIds` (what `commit` does, but `commit` assumes success).
- The step-1 loop is bounded by `#candidates` (each turn takes at least one routed quest out).
- `raise` is tried once per quest (`tried`); its cost is at most one greedy fill (each turn commits a quest).
- A quest in `list` whose stops `put` cannot place and that is not `held` (e.g. an untaken quest for a later
  level the kept route no longer reaches) stays out and is listed under Later by the existing `m.gate` branch.

f) `finish(searched)` (2683-):
- After the lists copy (after line 2689), before the `for _, m in ipairs(candidates) do if remaining[m] ...` loop:

```lua
        -- Quests for a later level put right first (Planner.REACH_GATES, see reachGates). Not for an exact
        -- seed or the quests taken along: nothing else is added there.
        local waits = (not exact and not border) and reachGates() or {}
```

- In that loop, after the `elseif m.gate then ... end` branch (line 2701-2702), add:

```lua
                elseif waits[m] then
                    lists.later[#lists.later + 1] = listEntry(m, "follows a quest that waits for a level")
```

- The slow-quest drop loop (2736-2762): add `local keepFor = {}` before `while`, add `and not keepFor[m]` to the
  candidate condition (line 2743), and replace the tail after `if not worst then break end` with:

```lua
            -- (dropping it would leave a quest you have taken before its level: it stays, as one it needs)
            local snap = Planner.REACH_GATES and r.gated and not heldBefore() and r:snapshot() or nil
            r:removeQuest(worst)
            if snap and heldBefore() then
                r:restore(snap, candidates)
                sync()
                keepFor[worst] = true
            else
                local e = listEntry(worst, string.format("slow: about %d XP per hour here", floor(worstRatio * 3600)))
                if worst.borderXP then e.xp = worst.borderXP end -- (the XP it pays where it is finished)
                lists.skipped[#lists.skipped + 1] = e
                nRouted = nRouted - 1
            end
```

  (`sync()` there is harmless: nothing later in `finish` reads `remaining`; the second `finish` syncs anyway.)
- `waitForLevels` (TIDY_GATES and the final one) stay as the safety net.

### 2.6 `LevelScout/ui/Format.lua`

`Format.StepDetail`, work branch (`else` at line 110), after `if parts[1] and parts[1].guessed ...` (line 121):

```lua
        if step.needLevel then bits[#bits + 1] = "needs level " .. step.needLevel end
```

(Bits go on the last line for a shared stop, so `tests/test_game_2.lua:342`'s line count is unchanged.)

### 2.7 No change

`ui/Window.lua` (`grouped()` merges accept/turn-in rows only and already carries `needLevel`; "Level N from
here" heading exists), `Engine.lua`, `Tracker.lua`, `Zones.lua`, `Search.lua`, `Classes.lua`.

## 3. How it fits the existing flow

- **"After each step completed"** = the quiet plan of the held route: `Engine` `run` → `hold(z)` →
  `Zones.PlanZone(z, ctx, keep, nil, { front = frontKeys, hold = true })` (Engine.lua:1092) → `Planner.Plan` with
  `opts.seed` + `opts.hold` → `rebuild(seed)` (2207) → `fill(new)` (2542) → `soon(new)` (2544) → `front` (2563)
  → `finish(false)` → **`reachGates`** → listing → (no drops: `not hold`) → `waitForLevels` → `describe`. The
  level-ups come from the current `UnitXP`/`UnitXPMax` each time, so a projection that moved is caught there.
  `Zones.RouteBroken` (Engine.lua:1093) sees every seed quest still there, so the route stays held and quiet.
- **Screenshot case**: seed `[W:<Buccaneer> (43 SP), T:It Takes Guts, P:The Monster Surfaces, T:SP, P:Smuggler's
  Special, ...]`. SP is now a gated model (need 39, gate 1, held). `rebuild` puts it first; `reachGates` step 1
  finds the W stop before its gate, takes SP out (and Smuggler's Special if it follows SP), puts SP's W after
  the level-up reached by It Takes Guts' turn-in (cheapest place there) and its T after it, then the follow-up.
  The window shows It Takes Guts first, "Level 39 from here", then the work with "needs level 39".
  (If an Eastsea Raider, 44-45, is within 80 yards of the chosen camp, the mob rule asks for 41 instead: see risks.)
- **`hold` "only quests taken since"**: unchanged for `fill(new)`; `raise` is the one exception (documented).
- **`soon`** runs before and only moves complete turn-ins earlier (level-ups only get earlier). `front` moves
  P/T stops earlier (never breaks a gate; a gated stop is not fronted, `bounds` says no).
- **`rebuild`**: unchanged; a W of a gated quest is joined to a shared camp stop if the seed had it so; step 1
  takes the quest out of the shared stop (`dropReq`) and `R:add` gives it a private stop (`key#id`) after the
  level-up when the shared one is before it (Planner.lua:808). The next `rebuild` matches private keys already.
- **Drops**: a held quest is never dropped (existing), and now a quest whose removal would leave a held quest
  before its level is not dropped either (`keepFor`). Not scored 0 forever: a held gated quest is either placed
  after its gate or out of the route (listed Later) — never left before it.
- **Full (non-held) plans**: the greedy `fill` places a gated quest after its level-up when reachable (it retries
  every remaining quest each scan); the search's `MendGates` takes a quest before its level out and the repair
  puts it back (held quests bypass `floorRatio`); `finish` → `reachGates` step 2 puts back a held one the search
  left out (with `raise` if needed), for both the searched and the plain route. Step 1 runs only with a seed, so
  the dev switches `IMPROVE_GATES`/`MEND_GATES`/`TIDY_GATES` = false keep their "as before" meaning.
- **Exact / border / seam**: untouched (`reachGates` skipped; `seamSearch` returns before `finish`).

## 4. Edge cases

| Case | Behaviour |
|---|---|
| quest level unknown (`q.level` 0, no `entry.level`) | never red by level; the mob rule still applies |
| `entry.level` from the log differs from data | the log's wins (`shownLevel`, as today) |
| complete in the log | no gate, no mob rule (no tasks): turn-in planned as today |
| taken elite | red rule applies; elite targets are ignored by the mob rule (rank ≠ 0) |
| taken escort | red rule and mob rule (at the escort's stop) apply; failed escort stays listed |
| dungeon plan (`ctx.dungeon`) | taken red planned at today's level as before; no mob rule; no gates |
| class chain plan (`ctx.chain`) | gates apply (chain quests may wait; `fillChain` respects `bounds`); `held` is not set there, so no `raise`; a seeded chain plan gets step 1 |
| border / take-along (`takeAlong`) | gated quests are not taken along (existing `not m.gate`); `reachGates` skipped in border mode |
| `task.tooHigh` | `needLevel` = max of all rules (already `max`); `gatedModel` rebuilds at that level (2 tries) |
| level more than 3 level-ups away / at level cap | `gatedModel` nil → Later ("At level N"); a held route that had it breaks once and is planned again |
| its own kills | cannot count toward its own gate (`gateOf(node) > d` checks level-ups before the stop) |
| several red quests | all handled; route order, then lowest gate |
| `Planner.LEVELS_AHEAD` = 0 | no gated models: a taken red quest is listed Later (before: planned at today's level) |
| red mobs only around pickup/turn-in | ignored (work stops only) |
| index not built yet | `Data.MobSpawns` nil → no mob rule (no error) |
| a mob just across a zone border | not seen (only the stop's map is read) |

## 5. Tests (the coder writes them; nobody runs them now)

All in `tests/test_core.lua`, suite "Planner". Helpers there: `load`, `state`, `quest`, `camp`, `S`, `indexOf`,
`listed`, `has`. With `state({ level = 9, xp = 5300, xpMax = 5400 })` level 10 is 100 route XP away
(`Cost.LevelUps(9, 5300, 5400)` = {100, 6600, 14200}). **Slow Crawl (quest 10)**: its ~560 snail kills pay
~47,000 XP and make level 10 reachable from level 8; remove it (`data.quests[10] = nil`) wherever a test needs
"level 10 is out of reach at level 8" (fixture total without it ≈ 5,000 quest XP + ≈ 2,200 kill XP < 9,900).

### Change

1. **L517** "a red quest waits for later until you take it; once complete it is turned in" → rename "a red quest
   waits until it is orange, also once you take it; once complete it is turned in". Add `data.quests[10] = nil`
   to its `load`. Give `red(extra, st)` a second argument merged into the state. Replace the `taken` assertions:
   `eq(indexOf(taken, "T:30"), nil, "taken but red: level 10 is out of reach")`,
   `ok(has(listed(taken.lists.later), 30))`. Add the reachable case:
   `local soon = red(nil, { level = 9, xp = 5300, xpMax = 5400 })`; `up` = first `i` with `soon.steps[i].levelUp`;
   `w, t = indexOf(soon, "W:m206"), indexOf(soon, "T:30")`; `ok(up and w and t and up < w and w < t, "worked and
   turned in after level 10")`; `eq(soon.steps[w].needLevel, 10, "its work says why it waits")`. Keep failed,
   `strong` (`{ "later", true, 10 }` still holds), done, and "four levels above is orange".
2. **L553** "a red quest comes along when its work is in a camp another quest visits anyway" → replace with
   "a red quest is not done at today's level because another quest kills its mobs: it waits until it is orange".
   `load` with quest 31 (`level = 14, min = 6, xp = 4000, starts/ends n100, objectives "c200:6:C"`) and
   `data.quests[10] = nil`. At `state()` (8): `eq(indexOf(p, "P:31"), nil)`, `eq(indexOf(p, "T:31"), nil)`, Later has
   31 with `needLevel` 10. At `state({ level = 9, xp = 5300, xpMax = 5400 })`: `P:31` after the first levelUp step,
   `steps[P:31].needLevel == 10`, and every work step listing quest 31 comes after the levelUp step (its boars may
   be the shared `W:m200` stop or its own `W:m200#31`). Drop the "same spot", "half", "far", "drops" and "strong"
   sub-cases (they tested the take-along).
3. **L597** "a red quest with no required level in the data is not taken along: ..." → rename "a red quest with no
   required level in the data cannot be taken until 4 below its level". Keep the `MinLevel` and `build` asserts.
   Replace `ok(indexOf(seen.Zones.PlanZone(...), "P:31"), "taken along as before")` with
   `eq(seen.Model.Build(31, seen.Zones.Context(state())).blocked, nil, "a player finished it at 8: it can be taken")`
   and `eq(indexOf(seen.Zones.PlanZone(1, seen.Zones.Context(state())), "P:31"), nil, "red all the same: it waits")`
   (add `data.quests[10] = nil` in that test's `world` loader). The "same mobs, but not taken along" message → "the game won't give it yet".
4. **L808** "a quest you have taken is held, whatever its kind; a failed one is not": in the "held route takes them
   all" part use `ctx(log) = Zones.Context(state({ routeElite = false, log = log, level = 9, xp = 5300, xpMax = 5400 }))`
   (quest 30 at level 14 is red at 9, orange at 10, 100 XP away). Keep `T:30`, `T:40`, `T:6` held; compare the
   kept order with `base.order` **without quest 30's keys** (`P:30`, `W:m206`, `W:m206#30`, `T:30`: the base plan at
   level 9 may plan the untaken quest 30 after its level-up, and once taken it has no accept); add
   `ok(indexOf(held, "T:30") > first levelUp index)`. The `plan10` parts (level 8) are unchanged.

### Add

5. **"the held route moves a taken red quest's work after the level-up it waits for"**: `load` + the quest 30
   "Preserving Knowledge" (level 14, min 6, xp 9000, n100/n100, `c206:5:C`) and Librarian (`"Librarian|9|9|0|0||"
   .. camp(1, 15, 85)`). Log: `{ id = 30, level = 14, isComplete = false, objectives = {{have=0, need=5, finished=false}} }`
   and `{ id = 1, isComplete = true, objectives = {} }` (Boars, 800 XP). State level 9, xp 5300/5400.
   `seed = { "W:m206", "T:30", "T:1", "P:4", "W:o400", "T:4" }`;
   `p = ns.Zones.PlanZone(1, ctx, seed, nil, { hold = true })`. Assert: `indexOf(p, "T:1") < indexOf(p, "W:m206")`;
   W:m206 after the first levelUp step; `T:30` after `W:m206`; the keys `T:1 P:4 W:o400 T:4` keep this order in
   `p.order`; `eq(ns.Zones.RouteBroken(seed, p, {}), nil, "the route still holds")`.
6. **"a held route adds quests to reach the level a taken red quest waits for, and nothing when it cannot"**: same
   fixture plus `data.quests[10] = nil`. Log: quest 30 taken only. Seed `{ "W:m206", "T:30" }`, hold.
   (a) state level 9, `xp = 5000, xpMax = 5400` (400 XP away): `T:30` is in `p`, `W:m206` after the first levelUp
   step, `#p.order > 2`, and some `T:<other>` comes before `W:m206`; `RouteBroken(seed, p, {})` nil.
   (b) state level 8, no XP (level 10 is 9,900 away; everything the fixture has is ≈ 7,200): `eq(#p.order, 0,
   "nothing added for nothing")`, `ok(has(listed(p.lists.later), 30))`, `eq(ns.Zones.RouteBroken(seed, p, {}), 30)`.
7. **"a quest whose work is near a red regular mob waits for the level at which it is not red"**: `load` with
   `data.npcs[207] = "Ridge Stalker|14|14|0|0||" .. camp(1, 41, 61, 3)` (11-18 yards from the Statues stop at
   about (40.5, 60)). `b(level) = ns.Model.Build(4, ns.Zones.Context(state({ level = level })))`.
   `eq({ b(8).status, b(8).needLevel, b(8).detail }, { "later", 10, "red mobs where it is done" })`; `b(8).blocked`
   is nil; `eq(b(10).status, "ok")`. Variants, each its own `load`: elite `"...|14|14|1|0||"` → "ok"; friendly
   `"...|14|14|0|0|A|"` → "ok"; a vendor `"...|14|14|0|128||"` → "ok"; far `camp(1, 56, 60, 3)` (≈155 yards) → "ok";
   two spots only `camp(1, 41, 61, 2)` → "ok"; levels 1-20 `"...|1|20|0|0||"` → "ok". Pickup/turn-in do not count:
   with the stalker at `camp(1, 49.5, 49.5, 3)` (at the Marshal, n100, who gives and ends Statues; about 138 yards
   from the Statues stop and 100 from the boars), `b(8).status == "ok"` for quest 4. Plan: at
   `state({ level = 9, xp = 5300, xpMax = 5400 })` `P:4` comes after the first levelUp step with
   `steps[P:4].needLevel == 10`, and `steps[W:o400].needLevel == 10`. Data: `ns.Data.MobSpawns(1)` on the base
   fixture has `n == 13` (Boar ×7 at 8, High Wolf ×6 at 13; Snail has 2 spots, Ogre is elite, Marshal/Tanner give
   quests and are friendly, Ghost has no spots).

Expect, but cannot predict, changes in the real-data tests and plans (`test_realdata`, `test_search`,
`test_memory`, `test_objective*`, `test_game*`, `test_classes`, benches): more quests wait for a level now. In
particular `test_search.lua:743` "gates: a zone without quests for a later level is planned exactly as without the
fixes" assumes its zone has no gated quest; the mob rule may give it some (then pick a zone/character without, or
assert `r.gated` is false first).

## 6. Docs and changelog

### `docs/planner.md`

- **"Level-ups along the route (stage 2)"** (L223-233):
  - L229 bullet becomes: "**Quests for a later level**: a quest that needs a level the route reaches (its own
    minimum level, a red quest whether you have taken it or not, mobs that are too strong today, or red mobs where
    it is done) is built as it will be at that level and may be placed only after that level-up. Before, it was
    only listed under "later"."
  - L230 bullet "If the level-up moves": append "A route kept from an earlier plan (the route on screen, held or
    not) is put right in place instead: such a quest and what follows from it come out and go back after the
    level-up, each stop at its cheapest place, and the rest of the route stays as it is (`reachGates` in
    `Planner.Plan`, `Planner.REACH_GATES`; 2026-11-28, asked by the player: "you should check after each step
    completed if the closest red quest in plan will become at least orange looking from my current lvl and xp and
    if it is not reachable - locally modify plan so i will reach that lvl"). A quest you have taken (`held`) for a
    later level that is not in the route goes in the same way, the nearest level first; when the route never gets
    there, the quests not in it go in one at a time, the one paying most per added second first, until it fits
    (when even all of them would not do, nothing is added and it waits under "later"). Dropping slow quests never
    drops one a quest you have taken needs before its level. Not benchmarked."
  - L231: "... and "needs level N" on the accept and work steps of such a quest."
  - L233 Limits: add "A red quest you have not taken is accepted only once it is orange, though the game gives it
    earlier when its required level allows."
- **"The route is held"** (L254): after "...the turn-in of a quest complete in the log is brought inside the
  window (below)" add ", and a quest left before the level it needs is moved after it (with quests added for one
  you have taken, see "Level-ups along the route")". First bullet (L255): "or now waits for a level" → "or waits for
  a level the route cannot reach".
- **"Quests you have taken are planned"** (L264): replace "a red quest is planned at today's level, its mobs' level
  in the kill times." with "a red quest waits until it is orange (2026-11-28): its work and turn-in come after the
  level-up at which it is, counted from your level and XP now, with quests added to get there when the route does
  not (see "Level-ups along the route"). Before, it was planned at today's level: at 38, the work for [43]
  Smuggler's Paradise came before turning in [42] It Takes Guts, which levels to 39." And in "A taken quest is not
  planned when ..." add "when the level it waits for (orange, its targets, red mobs where it is done) is more than
  three level-ups away or cannot be reached,".
- **Dungeons** (L682): add "A quest you have taken is planned in a dungeon's plan at today's level even when it is
  red, and red mobs are not looked at there: that plan takes no quest for a later level."
- **"How a quest is modelled" → "Red quests"** (L789-798): rewrite as "**Red quests**: a quest 5 or more levels
  above you (red in the quest log) waits until it is orange (its level minus 4), also when you have taken it: it is
  planned after that level-up when the route gets there (see "Level-ups along the route"), else listed under
  "Later". Once complete, its turn-in is planned (the game lets you turn in a red quest). The game will not give
  you a red quest when its required level is above yours. Where the data has no required level (most Forever-only
  quests), ... (keep the MinLevel text and the Ghostmaw example) ... Before 2026-11-28 a red quest was taken along
  at today's level when at least half of its objectives were in camps another planned quest visits anyway; that is
  gone (it worked a red quest while red, and flipped once the quest was accepted)."
- New bullet right after it: "**Red mobs where a quest is done** (2026-11-28, asked by the player: "look not only
  on quest when asserting whether the quest is red, but also the mobs that are around the location where the
  quest is done. if there are regular (non elite) red mobs - postpone the quest"). A quest waits, as for a later
  level, while a regular mob 5 or more levels above you (`Cost.RED_MOB`) spawns within 80 yards
  (`Cost.RED_MOB_YARDS`) of a stop of its work, its own targets included: until the level at which none of them is
  red (their highest level minus 4). Only work stops count, not where a quest is accepted or turned in. Regular: in
  QuestieDB rank 0 (not elite, rare elite, boss or rare), no services (vendor, trainer, quest giver...), friendly
  to neither faction (QuestieDB marks neutral beasts such as Stonetusk Boars friendly to both), known levels at most
  5 apart (`Data.MOB_LEVEL_SPREAD`), at least 3 spots on the map (`Data.MOB_MIN_SPOTS`: a single named NPC is no
  camp). Its highest level counts (ForeverDB's observed levels first), since a 40-42 camp shows red 42s to a 37.
  QuestieDB also carries NPCs of other versions of the game: one outside the original game's ids (20000 on,
  `Merge.CLASSIC_NPC_TOP`) counts only when ForeverDB saw it in Forever or it belongs to one of Forever's own areas
  (`Merge.FOREVER_AREA_FROM`, 15000 on: Riverglades is area 16591). That leaves out, for example, Ashenvale's
  level-41 Nightmare invaders and Westfall's level-60 SI:7 Agents. Why 80 yards: a stop of work is the middle of
  the densest 150-yard cell of its spawns, so its camp's spawns are mostly within 75 yards; further out is the next
  camp, which the route does not take you through. In Riverglades every Eastsea Buccaneer (41-42) has an Eastsea
  Musketeer (42-43) within 80 yards, and 56 of 189 an Eastsea Raider (44-45). Not looked at: mobs on the way to a
  stop, mobs across a zone border from it, and a dungeon's plan. Cost: the index learns which NPCs stand on which
  map in one pass over QuestieDB's NPCs (`Merge.MobNpcMaps`: 15,571 NPCs, four small fields each, 0.19 s on a
  desktop; QuestieDB's cache of them, about 5 MB, is handed back after); each map's spawns are read the first time
  a plan needs them (`Data.MobSpawns`) and kept in 20-yard cells with the highest level each (`Model.HighestMobNear`),
  so a check is 81 table reads. Not benchmarked."
- **Files** table (L877-885): Data.lua row "... the zone index, where regular mobs stand (`MobSpawns`), world
  tables"; Model.lua row "One quest as stops and tasks; red mobs where it is done".

### `docs/data-format.md`

"The index" paragraph (L38-46), after "It does build the records of the NPCs and objects that start quests (to
know where they stand).": add "It also reads, for every NPC, QuestieDB's rank, npcFlags, friendlyToFaction and
zoneID, to learn which may be regular hostile mobs and on which maps they stand (`Merge.MobNpcMaps`; the red-mob
check reads their records per map, `Data.MobSpawns`), and hands back QuestieDB's cache of those NPC fields too
(`InvalidateCache("Npc")`, not when Questie itself is loaded)."

### `CHANGELOG.md` — new section above `## 0.3.0` (0.3.0 is tagged; nothing after it has a changelog entry)

```markdown
## Unreleased

- **A red quest waits until it is orange**: a quest 5 or more levels above you is no longer worked on while it
  is red, also when you have taken it. Its work and turn-in come after the level-up at which it turns orange (its
  level minus 4), counted from your level and XP now. The route on screen is put right after each step: when that
  level-up comes later than planned, only that quest's steps move after it, and when the route does not reach the
  level at all, the quests that pay most are added until it does. Until then it is listed under Later ("At level
  N"). Before, a red quest you had taken was planned at your level: at 38, [43] Smuggler's Paradise came before
  turning in [42] It Takes Guts, which levels you to 39. A red quest is also no longer done on the side because
  another quest sends you to its camp. Not benchmarked. (For developers: `Planner.REACH_GATES`, false: a quest left
  before its level waits, as before.)
- **Quests near red mobs wait too**: a quest whose work is done within 80 yards of a regular mob (not elite, rare
  or boss) 5 or more levels above you waits for the level at which that mob is no longer red. Elites, friendly
  NPCs and neutral beasts do not count, nor do mobs where you accept or turn in a quest. Not benchmarked. (For
  developers: `Cost.RED_MOB`, `Cost.RED_MOB_YARDS`, 0: off; `Data.MobSpawns`, `Model.HighestMobNear`.)
```

## 7. Risks and open points (could not be settled here)

1. **Removing the take-along exception** changes plans for untaken red quests (they no longer come along at
   today's level). Consistent with the request, but the user should know.
2. **The user's own case may move to level 41, not 39**: Eastsea Raiders (44-45) stand within 80 yards of about
   30% of the Buccaneers. If the chosen Buccaneer camp is one of those, Smuggler's Paradise waits for 41 (three
   level-ups at 38, probably out of reach → Later, the held route is planned again once). Musketeers (42-43, next to
   every Buccaneer) ask for 39, the same as the quest's own orange level.
3. **Data noise** (QuestieDB, checked on the installed 1.1.7 with a read-only probe): Forever's own NPCs often lack
   QuestieDB's faction flag, so a friendly one in a Forever area counts as a mob (e.g. "Shen'dralar Citizen" 60
   ×19 in area 16651, "Sentry Bartley" 40 ×7 in Riverglades); `MOB_MIN_SPOTS` removes the single ones
   (quartermasters, named NPCs). Conversely a real Forever mob in an original-game area that ForeverDB never saw is
   missed (the id/area rule). The 20000/15000 cut-offs come from the data (original-game NPCs with spawns: ids
   under 16,000 bar 3; their areas end at 10,074; Forever areas start at 15,159), not from a source.
4. **Coverage**: an NPC is put on the map of its QuestieDB zone (and ForeverDB's observed maps); 63 of the 4,940
   service-less rank-0 NPCs spawn in more than one area, 28 have spawns but no zone. Mobs across a zone border are
   not seen.
5. **Cost**: +1 pass at the index (0.19 s desktop, measured; not in the game), +one record parse per map on first
   use. `raise` inside a quiet held plan costs up to one greedy fill, only while a taken quest for a later level
   does not fit; the bound check skips hopeless cases. Not measured in game.
6. **Fresh plans may keep slow quests** so a taken quest for a later level can be reached (`raise` + `keepFor`):
   this is the request, but it lowers that zone's score and may shift the ranking/itinerary.
7. **Class chains** can now end "later" because of red mobs where a chain quest is done.
8. **Real-data tests and benches will move** (more quests gated); see section 5. Nothing was run.
9. Neutral vs hostile cannot be told apart for Forever's own NPCs (QuestieDB gives them faction 0); for the
   original game's NPCs `friendlyToFaction` = "AH" marks the neutral beasts, which the filter already leaves out.
   (QuestieDB's `Support.Get("QuestieDB").factionTemplate` would add only 17 neutral NPCs: not used.)
