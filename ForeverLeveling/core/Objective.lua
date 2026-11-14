-- core/Objective.lua: what the search maximises. Pure Lua.
-- An evaluator judges a route; the search loop (ns.Search) asks it for a number after every
-- round. Stream-0 content: the evaluator is today's R:worth, unchanged.
local _, ns = ...
local Objective = {}
ns.Objective = Objective

Objective.MODE = "worth"     -- later: "dinkelbach"
Objective.POLISH = false     -- later: polish after a repair

local Ev = {}
Ev.__index = Ev

--- An evaluator for route `r` with `overhead` seconds before the first stop.
function Objective.New(r, overhead)
    return setmetatable({ r = r, overhead = overhead }, Ev)
end

--- obj (larger is better; units depend on MODE), worth (today's R:worth, XP/s), memo
--- (opaque: lets objOf value this route again later without restoring it)
function Ev:eval()
    local w = self.r:worth(self.overhead)
    return w, w, w
end

--- obj of a route remembered by its memo, under the current parameters
function Ev:objOf(memo) return memo end

--- the magnitude used for relative margins around `ref` (worth: ref itself)
function Ev:scale(ref) return ref end

--- the search loop calls this every round; true when the objective's parameters changed
function Ev:newEpoch(round, bestMemo) return false end

--- polish after a repair; `touched` = the stops placed during the repair. No-op for now.
function Objective.Polish(r, ev, touched, S) end

return Objective
