-- tools/import/foreverdb.lua: loads ForeverDB's data files (Data/*.lua, as listed in its TOC)
-- inside the sandbox and returns its addon table. ForeverDB's code files are not run.
local here = ...
local Sandbox = assert(loadfile(here .. "/sandbox.lua"))(here)
local Client = assert(loadfile(here .. "/client.lua"))(here)

local M = {}

-- The Data/ files of a folder that has no TOC (a download of a few data files): their names, sorted.
local function dataFiles(addonDir)
    local out = {}
    local ls = assert(io.popen(string.format("ls %q", addonDir .. "/Data")), "cannot list " .. addonDir .. "/Data")
    for name in ls:lines() do
        if name:match("%.lua$") then out[#out + 1] = "Data/" .. name end
    end
    ls:close()
    table.sort(out)
    return out
end

--- Loads the data files; with `only` (a Lua pattern on the path relative to the folder, such as
--- "^Data/Routes_"), just those. A folder without ForeverDB.toc is read file by file in name order,
--- which is enough for a part of the data (the routes).
function M.Load(addonDir, faction, only)
    local toc = addonDir .. "/ForeverDB.toc"
    local state = { faction = faction or "Alliance", class = "WARRIOR", metadata = {} }
    local hasToc = io.open(toc, "rb")
    if hasToc then hasToc:close() end
    state.metadata.ForeverDB = hasToc and Sandbox.TocMetadata(toc) or {}
    local env = Client.NewEnv(state)
    local ns, loaded, failed = {}, {}, {}
    for _, file in ipairs(hasToc and Sandbox.TocFiles(toc) or dataFiles(addonDir)) do
        if file:match("^Data/") and (not only or file:match(only)) then
            local ok, err = pcall(Sandbox.RunFile, env, addonDir .. "/" .. file, "ForeverDB", ns)
            if ok then loaded[#loaded + 1] = file else failed[#failed + 1] = file .. ": " .. tostring(err) end
        end
    end
    return ns, { loaded = loaded, failed = failed, version = state.metadata.ForeverDB.Version }
end

return M
