-- Stranglethorn Fishing Extravaganza: a Speckled Tastyfish counter on the bar,
-- shown only while the contest runs (Sundays 2-4 PM server time), and then only in Stranglethorn
-- or with Tastyfish in your bags. It turns
-- green once you have enough to turn in.
--
-- Contest details are from Icy Veins' Forever fishing guide: catch 40
-- Speckled Tastyfish and bring them to Riggle Bassbait in Booty Bay.
--
-- /reel derby shows the counter outside contest hours, for testing.

local _, ns = ...
local L = ns.L

local FISH = 19807 -- Speckled Tastyfish (by ID, so non-English clients count too)
local GOAL = 40
local COIN = 274026 -- Extravagant Extravaganza Coin, the Forever derby prize
local SUNDAY, START_HOUR, END_HOUR = 1, 14, 16

local GetItemCountCompat = C_Item and C_Item.GetItemCount or GetItemCount

local testMode = false

-- Uses the calendar's clock, which is server (realm) time.
local function ContestRunning()
    if testMode then return true end
    local now = C_DateAndTime and C_DateAndTime.GetCurrentCalendarTime and C_DateAndTime.GetCurrentCalendarTime()
    if not now then return false end
    return now.weekday == SUNDAY and now.hour >= START_HOUR and now.hour < END_HOUR
end

function ns.ToggleDerbyTest()
    testMode = not testMode
    ns.Print(string.format(L["Derby counter test mode %s."], testMode and L["on"] or L["off"]))
    ns.UpdateBar()
end

-- Lifetime derby coins, per character: every rise in the coin count is
-- "earned", every fall is "spent". The count the last time we looked is kept
-- so a relog doesn't count the coins you already had. Bank included, so
-- moving coins to the bank isn't "spent". Only runs from bag events, never
-- at login, where an empty bag cache would read as spending everything.
local function TrackCoins()
    local data = ns.Data()
    if not data then return end
    local count = GetItemCountCompat(COIN, true)
    local derby = data.derby
    if not derby then
        derby = { earned = 0, spent = 0, seen = count }
        data.derby = derby
    end
    if count > derby.seen then
        derby.earned = derby.earned + (count - derby.seen)
    elseif count < derby.seen then
        derby.spent = derby.spent + (derby.seen - count)
    end
    if count ~= derby.seen then
        derby.seen = count
        ns.Fire("REEL_DATA_CHANGED")
    end
end

ns.On("BAG_UPDATE_DELAYED", TrackCoins)

-- Master Anglers: Riggle yells each winner to the whole zone ("We have a winner! Shame is
-- one of our Master Anglers this week!", seen in a Forever beta video). Every one heard is
-- kept with the time, so the site can list each Sunday's winners from anyone's journal. Forever
-- has no realms; the yell only reaches the hearer's own Ruleset, and the site files it under the
-- journal's Ruleset. The same name twice within a few hours is one win.
local WINNER = "^We have a winner! (.-) is one of our Master Anglers this week!"

local RIGGLE = 15077

local function IsRiggle(sender, guid)
    if sender == "Riggle Bassbait" then return true end
    local id = type(guid) == "string" and guid:match("^Creature%-%d+%-%d+%-%d+%-%d+%-(%d+)%-")
    return tonumber(id) == RIGGLE
end

-- A yell's text, sender and GUID can arrive as secret values, which an addon can't compare or
-- read; then the yell is skipped.
local function Readable(text, sender, guid)
    if not issecretvalue then return true end
    return not (issecretvalue(text) or issecretvalue(sender) or issecretvalue(guid))
end

ns.On("CHAT_MSG_MONSTER_YELL", function(text, sender, _, _, _, _, _, _, _, _, _, guid)
    if not Readable(text, sender, guid) then return end
    if type(text) ~= "string" or not IsRiggle(sender, guid) then return end
    local data = ns.Data()
    if not data then return end
    -- Every line he yells is kept as heard, the winner line too, so its exact wording can be
    -- read later (once a day, at most 30 lines).
    data.yells = data.yells or {}
    local now = ns.Now()
    local heard = false
    for _, y in ipairs(data.yells) do
        if y[2] == text and now - y[1] < 86400 then heard = true; break end
    end
    if not heard then
        if #data.yells >= 30 then table.remove(data.yells, 1) end
        table.insert(data.yells, { now, text })
    end
    local name = text:match(WINNER)
    if not name then return end
    data.wins = data.wins or {}
    for _, w in ipairs(data.wins) do
        if w[2] == name and now - w[1] < 6 * 3600 then return end
    end
    table.insert(data.wins, { now, name })
    ns.Fire("REEL_DATA_CHANGED")
end)

-- Combined across characters when the Records tab shows all of them.
function ns.DerbyCoins(chars)
    local earned, spent, held = 0, 0, 0
    for _, d in pairs(chars) do
        if d.derby then
            earned, spent, held = earned + d.derby.earned, spent + d.derby.spent, held + d.derby.seen
        end
    end
    return earned, spent, held
end

ns.RegisterBarSegment({
    key = "derby",
    label = L["Tastyfish"],
    hint = L["Sundays"], -- dim, beside it on the Bar page
    name = L["Tastyfish"],
    group = "status",
    order = 5,
    icon = function() return (C_Item and C_Item.GetItemIconByID or GetItemIcon)(FISH) end,
    text = function()
        if not ContestRunning() then return end
        local count = GetItemCountCompat(FISH)
        -- The prizes on Forever are gone in about 30 minutes, not the two hours (the user, 2026-11-29),
        -- and Riggle yells nothing when they are, so the counter only comes up for someone at the
        -- contest: in Stranglethorn or carrying Tastyfish. /reel derby still shows it anywhere.
        if not testMode and count == 0 and ns.EnglishZone(GetZoneText()) ~= "Stranglethorn Vale" then return end
        local t = string.format("%d/%d", count, GOAL)
        if count >= GOAL then
            return { value = "|cff4fd13a" .. t .. "|r", tip = string.format(L["Tastyfish %s - turn in to Riggle Bassbait"], t) }, true
        end
        return { value = t, tip = "Tastyfish " .. t }, true
    end,
})
