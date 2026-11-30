-- /reel debug: records what the client reports about fishing skill, lure,
-- and buffs into ReelDB.debug, so it can be read from the SavedVariables
-- file after a /reload (the game has no copy-paste out of chat).

local _, ns = ...

local function Pack(...)
    return { n = select("#", ...), ... }
end

local function Try(fn, ...)
    if type(fn) ~= "function" then return "missing" end
    local result = Pack(pcall(fn, ...))
    if not result[1] then return "error: " .. tostring(result[2]) end
    table.remove(result, 1)
    result.n = result.n - 1
    return result
end

function ns.Debug()
    local d = { time = date("%Y-%m-%d %H:%M:%S"), build = Pack(GetBuildInfo()) }

    d.GetProfessions = Try(GetProfessions)
    local fishing = type(d.GetProfessions) == "table" and d.GetProfessions[4]
    if fishing then
        d.GetProfessionInfo = Try(GetProfessionInfo, fishing)
    end
    d.GetNumSkillLines = Try(GetNumSkillLines)
    if C_TradeSkillUI then
        d.ProfessionInfoBySkillLine356 = Try(C_TradeSkillUI.GetProfessionInfoBySkillLineID, 356)
    else
        d.ProfessionInfoBySkillLine356 = "no C_TradeSkillUI"
    end
    d.GetWeaponEnchantInfo = Try(GetWeaponEnchantInfo)
    d.locale = GetLocale and GetLocale()
    d.mapHere = ns.MapID()
    d.maps = {}
    if C_Map and C_Map.GetMapInfo then
        for id = 1, 3000 do
            local ok, info = pcall(C_Map.GetMapInfo, id)
            if ok and info and info.name and (info.mapType == 3 or info.mapType == 2) then
                d.maps[#d.maps + 1] = { id = id, name = info.name, type = info.mapType, parent = info.parentMapID }
            end
        end
    else
        d.maps = "no C_Map.GetMapInfo"
    end
    d.FishingSkill = Pack(ns.FishingSkill())

    d.buffs = {}
    for _, aura in ipairs(ns.PlayerBuffs()) do -- the out-of-combat cache; auras are secret in combat
        local desc = C_Spell and C_Spell.GetSpellDescription and C_Spell.GetSpellDescription(aura.spellId)
        d.buffs[#d.buffs + 1] = { name = aura.name, spellId = aura.spellId, description = desc, points = aura.points }
    end

    -- Equipped items whose tooltip mentions fishing (hats, poles, etc.).
    d.gear = {}
    if C_TooltipInfo and C_TooltipInfo.GetInventoryItem then
        for slot = 1, 19 do
            local info = C_TooltipInfo.GetInventoryItem("player", slot)
            if info and info.lines then
                for _, line in ipairs(info.lines) do
                    local t = line.leftText
                    -- English "fishing", the client's own word, or any number on the pole (a lure's line)
                    if t and (t:lower():find("fishing") or t:lower():find(ns.FishingWord(), 1, true)
                        or (slot == 16 and t:find("%d"))) then
                        d.gear[#d.gear + 1] = { slot = slot, item = GetInventoryItemLink("player", slot), line = t }
                    end
                end
            end
        end
    else
        d.gear = "no C_TooltipInfo"
    end

    -- Character name calls, to find the one that includes the last name.
    d.names = {
        UnitName = Try(UnitName, "player"),
        UnitFullName = Try(UnitFullName, "player"),
        GetUnitName = Try(GetUnitName, "player", true),
        UnitPVPName = Try(UnitPVPName, "player"),
    }
    if C_PlayerInfo and C_PlayerInfo.GetName and PlayerLocation and PlayerLocation.CreateFromUnit then
        d.names.C_PlayerInfo_GetName = Try(C_PlayerInfo.GetName, PlayerLocation:CreateFromUnit("player"))
    else
        d.names.C_PlayerInfo_GetName = "missing"
    end
    if C_TooltipInfo and C_TooltipInfo.GetUnit then
        local info = C_TooltipInfo.GetUnit("player")
        d.names.tooltip = {}
        for _, line in ipairs(info and info.lines or {}) do
            d.names.tooltip[#d.names.tooltip + 1] = line.leftText
        end
    end

    -- Which sound and targeting settings this client has (nil = doesn't exist).
    local GetCVarValue = C_CVar and C_CVar.GetCVar or GetCVar
    d.cvars = {}
    for _, cvar in ipairs({
        "Sound_MasterVolume", "Sound_SFXVolume", "Sound_MusicVolume", "Sound_AmbienceVolume",
        "Sound_DialogVolume", "Sound_EnableAllSound", "Sound_EnableSFX", "Sound_EnableMusic",
        "Sound_EnableAmbience", "Sound_EnableDialog", "Sound_EnableEmoteSounds",
        "Sound_EnablePetSounds", "Sound_EnableErrorSpeech", "Sound_EnableSoundWhenGameIsInBG",
        "Sound_EnableReverb", "Sound_EnablePositionalLowPassFilter", "Sound_EnableDSPEffects",
        "Sound_EnableArmorFoleySoundForSelf", "Sound_EnableArmorFoleySoundForOthers",
        "Sound_ListenerAtCharacter", "Sound_NumChannels",
        "SoftTargetInteract", "SoftTargetIconInteract", "SoftTargetIconGameObject",
        -- Immersion page
        "UnitNameOwn", "UnitNameFriendlyPlayerName", "nameplateShowAll", "nameplateShowFriendlyPlayers",
        "autoLootDefault", "enableFloatingCombatText",
        "graphicsQuality", "graphicsLiquidDetail", "graphicsPBRLiquidDetail", "graphicsViewDistance",
        "graphicsEnvironmentDetail", "graphicsGroundClutter", "graphicsShadowQuality",
        "graphicsParticleDensity", "graphicsSSAO", "graphicsDepthEffects",
    }) do
        d.cvars[cvar] = GetCVarValue(cvar) or "MISSING"
    end
    d.IsGraphicsSettingValueSupported = IsGraphicsSettingValueSupported ~= nil
    d.SaveView = SaveView ~= nil
    d.TooltipDataProcessor = TooltipDataProcessor ~= nil
    d.MuteSoundFile = MuteSoundFile ~= nil
    d.UnmuteSoundFile = UnmuteSoundFile ~= nil

    -- The bar's last catch: when, which item, and whether the catch display was shown and visible.
    d.lastCatch = ReelDB.debugCatch or "none yet: catch a fish, then /reel debug again"

    -- What the client says each fished loot came from (pool object or not); see below.
    d.lootSources = ReelDB.debugLoot or "none yet: fish a few times, then /reel debug again"

    -- Settings an option asked for that this client doesn't have.
    d.missingCVars = {}
    for cvar in pairs(ns.missingCVars) do d.missingCVars[#d.missingCVars + 1] = cvar end

    -- Events this client doesn't have, skipped at load.
    d.missingEvents = ns.missingEvents or {}

    ReelDB.debug = d
    ns.Print("Debug info saved. Type /reload so it's written to disk.")
end

-- The last 20 fishing loot windows with GetLootSourceInfo for each slot, to learn
-- whether the client names the pool a catch came out of.
local LOOT_KEEP = 20
local logged = false -- one entry per cast, whichever loot event comes first
ns.On("REEL_CAST", function() logged = false end)
local function OnLoot(event)
    if not IsFishingLoot() or logged then return end
    logged = true
    local entry = { time = date("%Y-%m-%d %H:%M:%S"), event = event, zone = GetZoneText(), sub = GetSubZoneText(), slots = {} }
    for slot = 1, GetNumLootItems() do
        entry.slots[#entry.slots + 1] = {
            item = GetLootSlotLink(slot),
            source = GetLootSourceInfo and Pack(GetLootSourceInfo(slot)) or "missing",
        }
    end
    ReelDB.debugLoot = ReelDB.debugLoot or {}
    table.insert(ReelDB.debugLoot, 1, entry)
    for i = #ReelDB.debugLoot, LOOT_KEEP + 1, -1 do ReelDB.debugLoot[i] = nil end
end
ns.On("LOOT_READY", function() OnLoot("LOOT_READY") end)
ns.On("LOOT_OPENED", function() OnLoot("LOOT_OPENED") end)

-- /reel debug sound: logs in to voice chat, then runs the mic test on
-- every input device in turn, DEVICE_SECONDS each, counting the sound-level
-- events (VOICE_CHAT_AUDIO_CAPTURE_ENERGY) each one delivers. Blizzard's own
-- meter (Blizzard_SettingsDefinitions_Shared/Audio.lua) is driven by the same
-- call and event, so a device with no events here gives the game no audio.
-- Casts and loot are logged on the same timeline. Results go to
-- ReelDB.debugSound; the original device is put back at the end.

local DEVICE_SECONDS = 6
local MAX_ENERGY_SAMPLES = 20 -- per device
local SOUND_EVENTS = {
    "VOICE_CHAT_LOGIN", "VOICE_CHAT_ERROR", "VOICE_CHAT_CONNECTION_SUCCESS",
    "VOICE_CHAT_AUDIO_CAPTURE_STARTED", "VOICE_CHAT_AUDIO_CAPTURE_STOPPED",
    "UNIT_SPELLCAST_CHANNEL_START", "UNIT_SPELLCAST_CHANNEL_STOP", "LOOT_OPENED",
}

local soundFrame
local recording

local function Round(v)
    return type(v) == "number" and math.floor(v * 1000 + 0.5) / 1000 or v
end

local function VoiceState()
    local vc = C_VoiceChat
    if not vc then return "no C_VoiceChat" end
    local GetCVarValue = C_CVar and C_CVar.GetCVar or GetCVar
    local cvars = {}
    for _, cvar in ipairs({ "EnableVoiceChat", "VoiceInputDevice", "VoiceOutputDevice",
        "VoiceChatMasterVolumeScale", "VoiceVADSensitivity", "VoiceChatMode", "VoiceInputVolume" }) do
        cvars[cvar] = GetCVarValue(cvar) or "MISSING"
    end
    return {
        IsEnabled = Try(vc.IsEnabled),
        IsLoggedIn = Try(vc.IsLoggedIn),
        IsVoiceChatConnected = Try(vc.IsVoiceChatConnected),
        ConnectionStatusCode = Try(vc.GetCurrentVoiceChatConnectionStatusCode),
        ActiveVoiceProviderID = Try(vc.GetActiveVoiceProviderID),
        CanPlayerUseVoiceChat = Try(vc.CanPlayerUseVoiceChat),
        IsMuted = Try(vc.IsMuted),
        GetInputVolume = Try(vc.GetInputVolume),
        GetMasterVolumeScale = Try(vc.GetMasterVolumeScale),
        GetVADSensitivity = Try(vc.GetVADSensitivity),
        cvars = cvars,
    }
end

local function StopSound(reason)
    if not recording then return end
    local d = recording
    recording = nil
    soundFrame:UnregisterAllEvents()
    Try(C_VoiceChat and C_VoiceChat.EndLocalCapture)
    if d.originalDevice and C_VoiceChat and C_VoiceChat.SetInputDevice then
        d.restoreDevice = Try(C_VoiceChat.SetInputDevice, d.originalDevice)
    end
    d.stopped = reason
    d.stateAfter = VoiceState()
    ns.Print("Sound test done. Type /reload so it's written to disk.")
end

function ns.DebugSound()
    if recording then
        StopSound("stopped early")
        return
    end
    if not (C_VoiceChat and C_VoiceChat.BeginLocalCapture and C_VoiceChat.GetAvailableInputDevices) then
        ns.Print("This client has no C_VoiceChat capture.")
        return
    end
    local d = { time = date("%Y-%m-%d %H:%M:%S"), log = {}, devices = {} }
    d.stateBefore = VoiceState()
    d.originalDevice = C_VoiceChat.GetInputDevice and C_VoiceChat.GetInputDevice()
        or (C_CVar and C_CVar.GetCVar or GetCVar)("VoiceInputDevice")

    local devices = C_VoiceChat.GetAvailableInputDevices() or {}
    local current -- the device entry being tested
    local start = GetTime()

    soundFrame = soundFrame or CreateFrame("Frame")
    for _, event in ipairs(SOUND_EVENTS) do pcall(soundFrame.RegisterEvent, soundFrame, event) end
    pcall(soundFrame.RegisterEvent, soundFrame, "VOICE_CHAT_AUDIO_CAPTURE_ENERGY")
    soundFrame:SetScript("OnEvent", function(_, event, ...)
        if event == "VOICE_CHAT_AUDIO_CAPTURE_ENERGY" then
            if not current then return end
            local isSpeaking, energy = ...
            current.energyEvents = current.energyEvents + 1
            if energy and energy > current.maxEnergy then current.maxEnergy = energy end
            if isSpeaking then current.speakingEvents = current.speakingEvents + 1 end
            if current.energyEvents <= MAX_ENERGY_SAMPLES then
                current.samples[#current.samples + 1] = { Round(GetTime() - start), isSpeaking, Round(energy) }
            end
            return
        end
        if event:find("^UNIT_SPELLCAST") and ... ~= "player" then return end
        local entry = { Round(GetTime() - start), event }
        for i = 1, select("#", ...) do entry[#entry + 1] = Round((select(i, ...))) end
        d.log[#d.log + 1] = entry
    end)

    local index = 0
    local function NextDevice()
        if recording ~= d then return end
        Try(C_VoiceChat.EndLocalCapture)
        index = index + 1
        local device = devices[index]
        if not device then
            StopSound("all devices tested")
            return
        end
        current = {
            name = device.displayName, deviceID = device.deviceID,
            energyEvents = 0, speakingEvents = 0, maxEnergy = 0, samples = {},
            at = Round(GetTime() - start),
        }
        current.SetInputDevice = Try(C_VoiceChat.SetInputDevice, device.deviceID)
        current.SetInputVolume = Try(C_VoiceChat.SetInputVolume, 100)
        current.BeginLocalCapture = Try(C_VoiceChat.BeginLocalCapture, true)
        d.devices[index] = current
        ns.Print(string.format("Testing input %d/%d: %s", index, #devices, device.displayName))
        C_Timer.After(DEVICE_SECONDS, NextDevice)
    end

    d.Login = Try(C_VoiceChat.Login)
    recording = d
    ReelDB.debugSound = d
    ns.Print(string.format("Sound test: %d input devices, %ds each. Talk and fish the whole time.", #devices, DEVICE_SECONDS))
    C_Timer.After(3, NextDevice) -- give the login a moment
end

-- The game's "R.E.E.L. has been blocked from an action only available to the Blizzard UI": which
-- function, kept in ReelDB.blocked (last 20) for reading from the saved file, since the client's
-- taint log didn't appear when turned on (2026-11-29).
local function Blocked(event, addon, func)
    if not ReelDB then return end
    ReelDB.blocked = ReelDB.blocked or {}
    local list = ReelDB.blocked
    list[#list + 1] = { t = ns.Now(), event = event, addon = addon, func = func,
        stack = debugstack and debugstack(2, 12, 0) or nil, combat = InCombatLockdown() }
    while #list > 20 do table.remove(list, 1) end
end
ns.On("ADDON_ACTION_BLOCKED", function(addon, func) Blocked("ADDON_ACTION_BLOCKED", addon, func) end)
ns.On("ADDON_ACTION_FORBIDDEN", function(addon, func) Blocked("ADDON_ACTION_FORBIDDEN", addon, func) end)

-- Tooltips of things in the world (not units, items or our own frames), kept in ReelDB.worldTips
-- (last 200, one per text and spot) with where the player stood: to learn whether R.E.E.L. can
-- read a fishing pool's name ("School of Deviate Fish") when the mouse passes over it, as other
-- fishing addons do. "secret" means the client hid the text from addons. Test, 2026-11-29.
local function WorldTip(tt)
    if not ReelDB then return end
    local owner = tt.GetOwner and tt:GetOwner()
    if owner and owner ~= UIParent and owner ~= WorldFrame then return end
    if tt.GetUnit and tt:GetUnit() then return end
    if tt.GetItem and tt:GetItem() then return end
    local name = tt.GetName and tt:GetName()
    local fs = name and _G[name .. "TextLeft1"]
    local text = fs and fs:GetText()
    local secret = issecretvalue and text ~= nil and issecretvalue(text) or false
    if secret then text = "(secret)" end
    if type(text) ~= "string" or text == "" then return end
    local fs2 = _G[name .. "TextLeft2"]
    local line2 = fs2 and fs2:IsShown() and fs2:GetText() or nil
    if line2 and issecretvalue and issecretvalue(line2) then line2 = "(secret)" end
    local map, x, y = ns.MapID(), ns.MapPosition()
    ReelDB.worldTips = ReelDB.worldTips or {}
    local list = ReelDB.worldTips
    for _, e in ipairs(list) do
        if e.text == text and e.map == map and (not x or not e.x or (math.abs(e.x - x) < 1 and math.abs(e.y - y) < 1)) then
            e.n, e.last = e.n + 1, ns.Now()
            return
        end
    end
    list[#list + 1] = { t = ns.Now(), last = ns.Now(), n = 1, text = text, line2 = type(line2) == "string" and line2 or nil,
        secret = secret, map = map, x = x, y = y, zone = GetRealZoneText(), sub = GetSubZoneText() }
    while #list > 200 do table.remove(list, 1) end
end
-- Raw log, no filters (ReelDB.tipLog, last 60): every GameTooltip OnShow, and every change of its
-- first line seen by a half-second check (a tooltip already open that only changes its text doesn't
-- fire OnShow). For finding out why a pool's tooltip didn't reach worldTips (2026-11-29).
local lastLine
local function Safe(v)
    if v == nil then return nil end
    if issecretvalue and issecretvalue(v) then return "(secret)" end
    return tostring(v)
end
local function TipLog(how)
    if not ReelDB or not GameTooltip then return end
    local fs = _G.GameTooltipTextLeft1
    local text = fs and fs:GetText()
    local owner = GameTooltip:GetOwner()
    local unit = GameTooltip.GetUnit and select(2, GameTooltip:GetUnit())
    local item = GameTooltip.GetItem and select(2, GameTooltip:GetItem())
    local x, y = ns.MapPosition()
    ReelDB.tipLog = ReelDB.tipLog or {}
    local list = ReelDB.tipLog
    list[#list + 1] = { t = ns.Now(), how = how, text = Safe(text),
        owner = owner and Safe(owner.GetName and owner:GetName() or "(no name)") or nil,
        unit = Safe(unit), item = Safe(item), x = x, y = y }
    while #list > 60 do table.remove(list, 1) end
end
-- Counts for this session (ReelDB.tipStats, replaced at each load): how often each hook ran, and
-- the last errors, so a hook that never runs or always fails shows up.
local stats = { shows = 0, ticks = 0, changes = 0, dataCalls = 0, errors = {} }
local function Try(where, f, ...)
    local ok, err = pcall(f, ...)
    if not ok then
        local e = stats.errors
        e[#e + 1] = where .. ": " .. tostring(err)
        while #e > 10 do table.remove(e, 1) end
    end
    if ReelDB then ReelDB.tipStats = stats end
end
if GameTooltip then
    GameTooltip:HookScript("OnShow", function(tt)
        stats.shows = stats.shows + 1
        Try("WorldTip", WorldTip, tt)
        Try("TipLog", TipLog, "show")
        Try("lastLine", function() local fs = _G.GameTooltipTextLeft1; lastLine = Safe(fs and fs:GetText()) end)
    end)
    C_Timer.NewTicker(0.5, function()
        stats.ticks = stats.ticks + 1
        Try("tick", function()
            if not GameTooltip:IsShown() then lastLine = nil; return end
            local fs = _G.GameTooltipTextLeft1
            local text = Safe(fs and fs:GetText())
            if text ~= lastLine then
                lastLine = text
                stats.changes = stats.changes + 1
                Try("TipLog", TipLog, "changed")
                Try("WorldTip", WorldTip, GameTooltip)
            end
        end)
    end)
end
-- The newer tooltip system, where the client has it: every tooltip's data, whatever frame shows it.
stats.hasProcessor = TooltipDataProcessor ~= nil and TooltipDataProcessor.AddTooltipPostCall ~= nil
if stats.hasProcessor then
    local all = Enum and Enum.TooltipDataType and (TooltipDataProcessor.AllTypes or "ALL")
    Try("AddTooltipPostCall", TooltipDataProcessor.AddTooltipPostCall, all, function(tt, data)
        stats.dataCalls = stats.dataCalls + 1
        Try("dataCall", function()
            if not ReelDB then return end
            ReelDB.tipData = ReelDB.tipData or {}
            local list = ReelDB.tipData
            local line = data and data.lines and data.lines[1]
            list[#list + 1] = { t = ns.Now(), type = Safe(data and data.type), id = Safe(data and data.id),
                text = Safe(line and line.leftText), frame = Safe(tt and tt.GetName and tt:GetName()) }
            while #list > 60 do table.remove(list, 1) end
        end)
    end)
end
