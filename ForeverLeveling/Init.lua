-- Init.lua: addon namespace. Every file receives (addonName, ns) from the client;
-- the test harness passes the same pair, so modules never depend on globals for wiring.
local ADDON, ns = ...

ns.name = ADDON or "ForeverLeveling"
ns.version = "0.1.0"

-- Exposed for /dump debugging only. Code inside the addon uses `ns`.
_G.ForeverLeveling = ns

local PREFIX = "|cffffd100ForeverLeveling|r: "

function ns.Print(fmt, ...)
    local msg = select("#", ...) > 0 and string.format(fmt, ...) or tostring(fmt)
    print(PREFIX .. msg)
end
