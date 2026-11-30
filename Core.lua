-- Reel core: saved data, events, fishing detection, and fishing mode.
--
-- Features plug in from their own files:
--   ns.RegisterDefaults({ key = value })   settings with default values
--   ns.RegisterCVars(function(settings, targets) ... end)
--       add CVar overrides to apply while fishing (targets[cvar] = value)
--   ns.RegisterPage({ name, order, build })  a sidebar page (see Window.lua)
--   ns.RegisterBarSegment({ key, label, order, text })  a fishing bar item (see Bar.lua)
--   ns.On(event, fn)                        game events or Reel events:
--       REEL_READY         saved data is loaded
--       REEL_CAST          the player cast Fishing
--       REEL_FISHING_BEGIN first cast of a fishing session
--       REEL_FISHING_END   restoreDelay seconds after the last bobber is gone
--       REEL_DATA_CHANGED  catch data changed
--       REEL_CATCH         a catch was looted: list of { id, qty }

local _, ns = ...
-- Locale.lua loads after this file, so strings here look up ns.L when they run, not at load.

local FISHING_SPELL_ID = 7620 -- base Fishing spell; ranks share the localized name

local GetCVarValue = C_CVar and C_CVar.GetCVar or GetCVar
local SetCVarValue = C_CVar and C_CVar.SetCVar or SetCVar

function ns.Print(msg)
    print("|cff33ccffReel:|r " .. msg)
end

local function SpellName(id)
    if C_Spell and C_Spell.GetSpellName then
        return C_Spell.GetSpellName(id)
    end
    return (GetSpellInfo(id))
end
ns.SpellName = SpellName

-- Zone names in the addon's data (FishData, recipe vendors, event codes) are English; the game
-- gives them in the client's language. Map IDs tie the two together: Hal's calendar lists most
-- zones, these are the rest (IDs from the Forever client's own map tree, /reel debug, 2026-11-16).
local EXTRA_ZONE_IDS = {
    [1418] = "Badlands", [1419] = "Blasted Lands", [1427] = "Searing Gorge",
    [2482] = "Mount Hyjal", [2652] = "Shen'dralas",
}
local toEnglish, toLocal, fishingWord
-- Built again after each loading screen (Core's PLAYER_ENTERING_WORLD), in case a map's name
-- wasn't loaded the first time.
function ns.ResetZoneNames() toEnglish, toLocal, fishingWord = nil, nil, nil end
local function BuildZoneNames()
    toEnglish, toLocal = {}, {}
    local function Add(id, english)
        local name = english
        if C_Map and C_Map.GetMapInfo then
            local ok, info = pcall(C_Map.GetMapInfo, id)
            if ok and info and info.name and info.name ~= "" then name = info.name end
        end
        toEnglish[name] = toEnglish[name] or english
        toLocal[english:lower()] = toLocal[english:lower()] or name
    end
    for id, english in pairs(ns.CALENDAR_DATA and ns.CALENDAR_DATA.maps or {}) do Add(id, english) end
    for id, english in pairs(EXTRA_ZONE_IDS) do Add(id, english) end
end

-- The English name for a zone name this client gives (GetZoneText()), or the name as it is.
function ns.EnglishZone(name)
    if type(name) ~= "string" then return name end
    if not toEnglish then BuildZoneNames() end
    -- then a name from another client language (AreaData.lua), for a journal kept in that language
    return toEnglish[name] or (ns.ZONE_FOREIGN and ns.ZONE_FOREIGN[name]) or name
end

-- This client's name for an English zone name, or the name as it is.
function ns.LocalZone(english)
    if type(english) ~= "string" then return english end
    if not toLocal then BuildZoneNames() end
    return toLocal[english:lower()] or english
end

-- The word for Fishing in this client's language, lowercased ("fishing", "angeln"...): the
-- Fishing spell's own name. For spotting fishing bonuses in tooltips and buff text.
function ns.FishingWord()
    if fishingWord == nil then
        local name = SpellName(7620)
        fishingWord = type(name) == "string" and name ~= "" and name:lower() or false
    end
    return fishingWord or "fishing"
end

-- The server's clock in Unix seconds. time() is the player's own computer clock and can be
-- set to anything, so the journal stamps everything with this.
local warnedClock = false
function ns.Now()
    if GetServerTime then return GetServerTime() end
    if not warnedClock then
        warnedClock = true
        ns.Print(ns.L["This client has no server clock, so catches are timed by your computer's clock. If it's set wrong, so are they."])
    end
    return time()
end

-- The first n letters of a text, counting letters, not bytes: "Понедельник" -> "Пон", where
-- s:sub(1, 3) would cut a Cyrillic or Chinese letter in half.
function ns.FirstLetters(s, n)
    local out, count = {}, 0
    for ch in s:gmatch("[%z\1-\127\194-\244][\128-\191]*") do
        count = count + 1
        if count > n then break end
        out[count] = ch
    end
    return table.concat(out)
end

-- 452 -> "7:32", 4380 -> "1h 13m", 529133 -> "6d 2h"
function ns.FormatTime(seconds)
    seconds = math.max(0, math.floor(seconds))
    if seconds >= 86400 then
        return string.format(ns.L["%dd %dh"], math.floor(seconds / 86400), math.floor(seconds % 86400 / 3600))
    elseif seconds >= 3600 then
        return string.format(ns.L["%dh %dm"], math.floor(seconds / 3600), math.floor(seconds % 3600 / 60))
    end
    return string.format("%d:%02d", math.floor(seconds / 60), seconds % 60)
end

-- Settings ------------------------------------------------------------------

ns.defaults = {}

function ns.RegisterDefaults(defaults)
    for key, value in pairs(defaults) do
        ns.defaults[key] = value
    end
end

-- Events --------------------------------------------------------------------

local handlers = {}
local eventFrame = CreateFrame("Frame")

function ns.On(event, fn)
    if not handlers[event] then
        handlers[event] = {}
        -- pcall: an event this client doesn't have is skipped, not an error that stops the file loading.
        if not event:find("^REEL_") and not pcall(eventFrame.RegisterEvent, eventFrame, event) then
            ns.missingEvents = ns.missingEvents or {}
            table.insert(ns.missingEvents, event)
        end
    end
    table.insert(handlers[event], fn)
end

-- Each handler runs on its own, so one erroring feature doesn't stop the
-- others (and a broken REEL_READY handler can't leave later ones unrun).
function ns.Fire(event, ...)
    local list = handlers[event]
    if not list then return end
    for _, fn in ipairs(list) do
        local ok, err = pcall(fn, ...)
        if not ok then geterrorhandler()(err) end
    end
end

-- Runs fn now, or after combat if secure frames can't be touched right now.
local pendingOutOfCombat = {}
function ns.WhenOutOfCombat(fn)
    if InCombatLockdown() then
        pendingOutOfCombat[#pendingOutOfCombat + 1] = fn
    else
        fn()
    end
end

-- REEL_SAVE comes after every PLAYER_LOGOUT handler, for SaveFormat.lua to put the saved data in
-- its saved form as the very last thing.
eventFrame:SetScript("OnEvent", function(_, event, ...)
    ns.Fire(event, ...)
    if event == "PLAYER_LOGOUT" then ns.Fire("REEL_SAVE") end
end)

-- Fishing mode --------------------------------------------------------------
-- While fishing, features override CVars and the player's own values are put
-- back restoreDelay seconds after the last bobber is gone.

ns.RegisterDefaults({ restoreDelay = 20 })

local providers = {}
-- Settings this client doesn't have (graphicsPBRLiquidDetail where the card can't do that water,
-- say). Listed in /reel debug rather than printed to chat, where it read like an error.
ns.missingCVars = {}
local lastFishing = 0     -- when the last Fishing channel ended (or started)
local channeling = false  -- a Fishing bobber is out right now
local fishing = false     -- between REEL_FISHING_BEGIN and REEL_FISHING_END

function ns.Channeling() return channeling end
function ns.IsFishing() return fishing end

function ns.RegisterCVars(fn)
    providers[#providers + 1] = fn
end

local function Targets()
    local targets = {}
    for _, fn in ipairs(providers) do
        fn(ReelDB.settings, targets)
    end
    return targets
end

local function Wanted()
    return next(Targets()) ~= nil
end

-- Saved originals are kept per character: some CVars (auto-loot) are
-- per-character, so another character logging in must not restore them.
local function SavedKey()
    return ns.CharKey and ns.CharKey() or "?"
end

function ns.Restore()
    local all = ReelDB.savedCVars
    local saved = all and all[SavedKey()]
    if not saved then return end
    for cvar, value in pairs(saved) do
        SetCVarValue(cvar, value)
    end
    all[SavedKey()] = nil
    if next(all) == nil then ReelDB.savedCVars = nil end
end

-- Saves each CVar's original value the first time it is changed, so settings
-- can be adjusted mid-session and restore still returns the player's values.
-- Stored in SavedVariables so a /reload or crash mid-session still restores.
local function Apply()
    ReelDB.savedCVars = ReelDB.savedCVars or {}
    local saved = ReelDB.savedCVars[SavedKey()] or {}
    local targets = Targets()
    for cvar, value in pairs(targets) do
        if saved[cvar] == nil then
            saved[cvar] = GetCVarValue(cvar)
        end
        if saved[cvar] == nil then
            ns.missingCVars[cvar] = true
        else
            SetCVarValue(cvar, value)
        end
    end
    for cvar, original in pairs(saved) do
        if targets[cvar] == nil then
            SetCVarValue(cvar, original)
            saved[cvar] = nil
        end
    end
    ReelDB.savedCVars[SavedKey()] = saved
end

-- Called by pages after any setting changes.
function ns.ApplySettings()
    if not (ReelDB.savedCVars and ReelDB.savedCVars[SavedKey()]) then return end
    if Wanted() then
        Apply()
    else
        ns.Restore()
    end
end

-- True while a bobber is out, and until restoreDelay seconds after it's gone.
function ns.RecentlyFishing()
    return channeling or (lastFishing > 0 and GetTime() - lastFishing < ReelDB.settings.restoreDelay)
end

-- Player buffs ---------------------------------------------------------------

-- Auras are secret to addons in combat, so buffs are read out of combat and
-- the last list is kept until combat ends. Secrecy can start a moment before
-- InCombatLockdown() says so (a mob's first hit), so a read that's refused
-- also falls back to the kept list.
local buffs = {}

local function KeptBuffs()
    -- Drop buffs that ran out since the list was read.
    local now, live = GetTime(), {}
    for _, aura in ipairs(buffs) do
        if not aura.expirationTime or aura.expirationTime == 0 or aura.expirationTime > now then
            live[#live + 1] = aura
        end
    end
    return live
end

function ns.PlayerBuffs()
    if InCombatLockdown() then return KeptBuffs() end
    if not (C_UnitAuras and C_UnitAuras.GetAuraDataByIndex) then return buffs end
    local read = {}
    for i = 1, 40 do
        local ok, aura = pcall(C_UnitAuras.GetAuraDataByIndex, "player", i, "HELPFUL")
        if not ok then return KeptBuffs() end
        if not aura then break end
        read[#read + 1] = aura
    end
    buffs = read
    return buffs
end

local function EndFishing()
    ns.Restore()
    if fishing then
        fishing = false
        ns.Fire("REEL_FISHING_END")
    end
end

-- Fishing mode off now, for Clean View when the player leaves it on purpose. Not in
-- combat, where some of the settings can't be changed; combat has its own handling.
function ns.EndFishingNow()
    if not InCombatLockdown() then EndFishing() end
end

-- Checks again every second after the delay, so a delay changed mid-wait
-- (or a timer landing a hair early) can't leave fishing mode on for good.
local function ScheduleEnd()
    C_Timer.After(ReelDB.settings.restoreDelay, function()
        if ns.RecentlyFishing() then
            if not channeling then C_Timer.After(1, function() if not ns.RecentlyFishing() then EndFishing() end end) end
        else
            EndFishing()
        end
    end)
end

-- Fishing detection ---------------------------------------------------------

local fishingName

ns.On("UNIT_SPELLCAST_CHANNEL_START", function(unit, _, spellID)
    if unit ~= "player" or not fishingName or SpellName(spellID) ~= fishingName then
        return
    end
    channeling = true
    lastFishing = GetTime()
    if not fishing then
        fishing = true
        ns.Fire("REEL_FISHING_BEGIN")
    end
    if Wanted() then Apply() end
    ns.Fire("REEL_CAST")
end)

-- The bobber is gone (caught, missed, or cancelled): start the end delay.
ns.On("UNIT_SPELLCAST_CHANNEL_STOP", function(unit)
    if unit ~= "player" or not channeling then return end
    channeling = false
    lastFishing = GetTime()
    ScheduleEnd()
end)

-- Logging out mid-session: put everything back now rather than on the next
-- login (which might be another character).
ns.On("PLAYER_LOGOUT", function()
    if fishing then EndFishing() end
end)

ns.On("PLAYER_REGEN_ENABLED", function()
    local list = pendingOutOfCombat
    pendingOutOfCombat = {}
    for _, fn in ipairs(list) do -- one failure must not skip the rest
        local ok, err = pcall(fn)
        if not ok then geterrorhandler()(err) end
    end
end)

-- Startup -------------------------------------------------------------------

ns.On("PLAYER_LOGIN", function()
    ReelDB = ReelDB or {}
    ReelDB.settings = ReelDB.settings or {}
    for key, value in pairs(ns.defaults) do
        if ReelDB.settings[key] == nil then
            ReelDB.settings[key] = value
        end
    end
    ReelDB.boost = nil -- replaced by settings.boost in 0.2.0
    ReelDB.biteLog, ReelDB.biteLogOn = nil, nil -- bite recorder removed in 0.9.0
    ReelDB.settings.softInteract = nil -- bobber marker removed in 0.9.0
    ReelDB.settings.lureWarnSeconds = nil -- fixed at 30s in 0.9.0
    for key in pairs(ReelDB.settings) do -- pop-up alerts removed in 0.8.0
        if key:find("^alert") or key == "lureWarn" or key == "campAlert" then
            ReelDB.settings[key] = nil
        end
    end
    if ReelDB.savedSound then -- renamed to savedCVars in 0.3.0
        ReelDB.savedCVars = ReelDB.savedCVars or ReelDB.savedSound
        ReelDB.savedSound = nil
    end
    -- savedCVars became per character in 1.0.0; an old flat { cvar = value }
    -- table left by a crash mid-session belongs to whoever logs in next.
    if ReelDB.savedCVars then
        for _, value in pairs(ReelDB.savedCVars) do
            if type(value) ~= "table" then
                ReelDB.savedCVars = { [SavedKey()] = ReelDB.savedCVars }
                break
            end
        end
    end
    ns.Restore()

    fishingName = SpellName(FISHING_SPELL_ID)
    ns.fishingName = fishingName
    if not fishingName then
        ns.Print(string.format(ns.L["Couldn't look up the Fishing spell (ID %s). Casts won't be detected."], FISHING_SPELL_ID))
    end
    ns.Fire("REEL_READY")
end)

-- The map ID under the player, or nil. Zone names come in the client's language; the ID
-- doesn't, so the site can tell which zone a non-English journal means.
function ns.MapID()
    if not (C_Map and C_Map.GetBestMapForUnit) then return end
    local ok, map = pcall(C_Map.GetBestMapForUnit, "player")
    if ok and type(map) == "number" then return map end
end

-- The player's map position as 0 to 100 percent, one decimal, or nil where the client
-- gives none (instances).
function ns.MapPosition()
    if not (C_Map and C_Map.GetBestMapForUnit) then return end
    local ok, map = pcall(C_Map.GetBestMapForUnit, "player")
    if not (ok and map) then return end
    local okp, p = pcall(C_Map.GetPlayerMapPosition, map, "player")
    if not (okp and p and p.x) then return end
    local x, y = p.x, p.y
    if x == 0 and y == 0 then return end
    return math.floor(x * 1000 + 0.5) / 10, math.floor(y * 1000 + 0.5) / 10
end

-- /reel where: the zone and subzone a catch here would be logged under, and the map
-- position when the client gives one. For checking event spots in game.
function ns.PrintWhere()
    local zone = GetZoneText() or "?"
    local sub = GetSubZoneText()
    if not sub or sub == "" then sub = string.format(ns.L["(none, logged as %s)"], zone) end
    local x, y = ns.MapPosition()
    local pos = x and string.format("  %.1f, %.1f", x, y) or ""
    ns.Print(string.format(ns.L["Zone: %s  Subzone: %s%s"], zone, sub, pos))
end

-- Slash command -------------------------------------------------------------

SLASH_REEL1 = "/reel"
SLASH_REEL2 = "/reelfish" -- Reel Deal also takes /reel
SlashCmdList.REEL = function(msg)
    msg = strtrim(msg or "")
    -- /reel duel First Last keeps its capitals
    local duelArgs = msg:match("^[Dd][Uu][Ee][Ll]%s*(.*)$")
    if duelArgs then return ns.DuelCommand(duelArgs) end
    msg = msg:lower()
    local biteArgs = msg:match("^bite%s*(.*)$")
    if biteArgs and ns.BiteCommand then return ns.BiteCommand(biteArgs) end
    if msg == "reset" then
        ns.ConfirmReset()
    elseif msg == "debug" then
        ns.Debug()
    elseif msg == "debug sound" then
        ns.DebugSound()
    elseif msg == "debug pins" then
        ns.DebugPins()
    elseif msg == "derby" then
        ns.ToggleDerbyTest()
    elseif msg == "where" then
        ns.PrintWhere()
    elseif msg == "event" or msg == "events" then
        ns.ShowEvents()
    elseif msg == "guild" then
        ns.PrintGuild()
    elseif msg == "export" then
        ns.ShowExport()
    elseif msg == "uploader" then
        ns.ToggleUploader()
    elseif msg == "options" or msg == "settings" then
        ns.OpenOptions()
    elseif not ns.ExitCleanView() then
        ns.ToggleWindow()
    end
end

-- Another addon claiming /reel too means one of us loses it; say how to reach this one.
ns.On("PLAYER_LOGIN", function()
    for k, v in pairs(_G) do
        if type(k) == "string" and k:find("^SLASH_") and k ~= "SLASH_REEL1"
            and type(v) == "string" and v:lower() == "/reel" then
            ns.Print(ns.L["Another addon also uses /reel. Type /reelfish to open R.E.E.L."])
            return
        end
    end
end)

ns.On("PLAYER_ENTERING_WORLD", ns.ResetZoneNames)
