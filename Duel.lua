-- Fishing duels: a quick, not-serious race between two R.E.E.L. players (design: ROADMAP.md,
-- "Fishing duels", decided 2026-11-29; mockups site/art/ui/mockup/duels/duels-1.png).
--
-- Challenge by right-clicking a player ("Fishing Duel", right under the game's Duel) or with
-- /reel duel First Last, which reaches anyone on the hidden ReelFishers channel (Guild.lua joins it).
-- Two races: first to 5 fish, and most fish in 5 minutes (a tie goes to sudden death: next fish wins).
-- Only fish count (FishData's fish and the trophy fish), not junk. Both screens count down 3-2-1-Go,
-- and a fish counts only if its cast started after Go: an addon can't stop an early cast.
--
-- Everything goes over the channel, addressed by name, because addon whispers mostly don't arrive
-- (18 of the first 20 players heard were missed). Every message is "DUEL", kind, to, duel id, ...:
--   C race   challenge          A   accept            N why   no ("no", "busy")
--   G        go (the challenger, on an accept; both count down from it)
--   S times  my counted fish, seconds after Go in tenths, comma separated; sent on every catch
--            and every HEARTBEAT seconds, whole, so a dropped message is mended by the next one
--   Q        I give up
--   W        who's open to duels? addressed to "*": every copy that's open, fishing right now and
--            not dueling answers
--   H        I'm open (the answer to W)
-- "Open to fishing duels" (General page, on by default): off, a challenge is turned down with
-- N "closed" and W goes unanswered. Not fishing right now (no cast in FISHING_NOW seconds): a
-- challenge is turned down with N "notfishing" and W goes unanswered, so nobody gets a duel they
-- aren't ready for. /reel duel lists friends and guild first, then up to WHO_SHOW in all.
-- A player not heard from for SILENT seconds shows "Waiting for ..." and forfeits WAIT seconds later.
-- A result is final once it has held for GRACE seconds, so a score still on its way can change it.
-- The duel is kept in ReelDB.duel and picks up again after a /reload. Finished duels are kept per
-- character in ns.Data().duels for halsudsworth.com, which counts one only when both players' agree.

local _, ns = ...
local L = ns.L

local PREFIX, TAG, CHANNEL = "REEL", "DUEL", "ReelFishers"
local TARGET = 5           -- first to 5 fish
local MINUTES = 300        -- most fish in 5 minutes
local COUNTDOWN = 3
local ASK_SECONDS = 60     -- a challenge waits this long for an answer
local HEARTBEAT = 15
local SILENT = 45          -- not heard from this long: "Waiting for ..."
local WAIT = 120           -- then this long before it's a forfeit
local GRACE = 3
local SHOW_AFTER = 30      -- the result stays on the bar this long
local RESUME = 150         -- a /reload within this long picks the duel back up
local KEEP = 200           -- finished duels kept per character
local RETRY_CODES = { [3] = true, [8] = true, [9] = true }
local GAFFER_JACK = 6717   -- in FishData, but it's gears
local WHO_WAIT = 4         -- seconds /reel duel listens for who's open
local WHO_SPREAD = 1.5     -- answers to W spread over this long, so they don't all go at once
local WHO_SHOW = 10        -- the most /reel duel lists: friends and guild always, strangers fill the rest
local FISHING_NOW = 300    -- cast within this long: fishing right now, so findable and challengeable

ns.RegisterDefaults({
    duelOpen = true, -- open to fishing duels: shows up in /reel duel and gets challenges
})

local RACES = { first5 = L["First to 5 fish"], most5 = L["Most fish in 5 minutes"] }

local duel           -- the running duel (ReelDB.duel), or nil
local asked = {}     -- duel id -> the challenge shown to us, while its popup is up
local lastCast = 0   -- GetTime() of the last Fishing cast

local function Lower(s) return (s or ""):lower() end
local function FirstName(name) return (name or ""):match("^(%S+)") or name or "?" end

local function IsFish(id)
    if ns.FISH and ns.FISH[id] then return id ~= GAFFER_JACK end
    local c = ns.CATCHES and ns.CATCHES[id]
    return c ~= nil and c.kind == "trophy"
end
ns.DuelCountsFish = IsFish

local function ChannelId()
    local id = GetChannelName(CHANNEL)
    return id and id > 0 and id or nil
end

local function Send(kind, to, id, a, tries)
    local ch = ChannelId()
    if not (ch and C_ChatInfo and C_ChatInfo.SendAddonMessage) then return end
    local text = table.concat({ TAG, kind, to, id, a or "" }, "\t")
    local result = C_ChatInfo.SendAddonMessage(PREFIX, text, "CHANNEL", tostring(ch))
    tries = tries or 0
    if RETRY_CODES[result] and tries < 2 then
        C_Timer.After(2, function() Send(kind, to, id, a, tries + 1) end)
    end
    return result
end

local function Times(list)
    local out = {}
    for i, t in ipairs(list) do out[i] = string.format("%.1f", t) end
    return table.concat(out, ",")
end

local function ParseTimes(s)
    local out = {}
    for v in (s or ""):gmatch("[^,]+") do
        local t = tonumber(v)
        if t then out[#out + 1] = t end
    end
    table.sort(out)
    return out
end

local function SendScore()
    if duel and duel.state == "on" and not duel.test then Send("S", duel.opp, duel.id, Times(duel.mine)) end
end

local function Refresh()
    if ns.UpdateBar then ns.UpdateBar() end
end

-- Counting -------------------------------------------------------------------

local function CountTo(list, limit)
    local n = 0
    for _, t in ipairs(list) do if t <= limit then n = n + 1 end end
    return n
end

local function FirstAfter(list, limit)
    for _, t in ipairs(list) do if t > limit then return t end end
end

-- Who has won so far, from both lists: "me", "them" or nil. Equal times go to the name that sorts first.
local function Leader(d)
    local function Earlier(a, b)
        if a and b then
            if a ~= b then return a < b and "me" or "them" end
            return Lower(ns.CharKey()) < Lower(d.opp) and "me" or "them"
        end
        return (a and "me") or (b and "them") or nil
    end
    if d.race == "first5" then
        return Earlier(d.mine[TARGET], d.theirs[TARGET])
    end
    if GetTime() - d.goAt < MINUTES + GRACE then return end
    local m, t = CountTo(d.mine, MINUTES), CountTo(d.theirs, MINUTES)
    if m ~= t then return m > t and "me" or "them" end
    return Earlier(FirstAfter(d.mine, MINUTES), FirstAfter(d.theirs, MINUTES))
end

local function Score(d)
    if d.race == "most5" and GetTime() - d.goAt >= MINUTES then
        local m, t = CountTo(d.mine, MINUTES), CountTo(d.theirs, MINUTES)
        if m == t then return #d.mine, #d.theirs end -- sudden death: the next fish shows
        return m, t
    end
    return math.min(#d.mine, TARGET), math.min(#d.theirs, TARGET)
end

local function Keep(d, won, how)
    local data = ns.Data and ns.Data()
    if not data or d.test then return end -- a practice duel isn't a real result
    data.duels = data.duels or {}
    local m, t = Score(d)
    local list = data.duels
    -- sd: settled in sudden death (tied when the 5 minutes ran out), for the site's badge
    local sd = d.race == "most5" and how == "score" and CountTo(d.mine, MINUTES) == CountTo(d.theirs, MINUTES) or nil
    list[#list + 1] = { id = d.id, t = d.started or ns.Now(), opp = d.opp, race = d.race, won = won, how = how,
        score = { m, t }, mine = Times(d.mine), theirs = Times(d.theirs), items = table.concat(d.items or {}, ","), sd = sd }
    while #list > KEEP do table.remove(list, 1) end
end

local function Finish(won, how)
    local d = duel
    if not d or d.state == "done" then return end
    d.state, d.won, d.how, d.doneAt = "done", won, how, GetTime()
    local m, t = Score(d)
    Keep(d, won, how)
    if how == "quit" then
        ns.Print(won and string.format(L["%s gave up the fishing duel. You win."], d.opp) or L["You gave up the fishing duel."])
    elseif how == "left" then
        ns.Print(won and string.format(L["%s left the fishing duel. You win."], d.opp) or L["You left the fishing duel."])
    elseif won then
        ns.Print(string.format(L["Fishing duel: you beat %s, %d to %d."], d.opp, m, t))
    else
        ns.Print(string.format(L["Fishing duel: %s won, %d to %d."], d.opp, t, m))
    end
    if PlaySound and SOUNDKIT then pcall(PlaySound, won and SOUNDKIT.UI_QUEST_ROLLING_FORWARD_01 or SOUNDKIT.IG_QUEST_FAILED) end
    Refresh()
end

-- The countdown ----------------------------------------------------------------

local count -- the 3-2-1-Go frame
local function Countdown(d)
    if not count then
        count = CreateFrame("Frame", "ReelDuelCountdown", UIParent)
        count:SetSize(600, 260)
        count:SetPoint("CENTER", UIParent, "CENTER", 0, 140)
        count:SetFrameStrata("HIGH")
        count.title = count:CreateFontString(nil, "OVERLAY", "GameFontHighlightLarge")
        count.title:SetPoint("TOP", 0, 0)
        count.big = count:CreateFontString(nil, "OVERLAY", "GameFontNormalHuge")
        count.big:SetPoint("CENTER", 0, 0)
        pcall(count.big.SetFont, count.big, STANDARD_TEXT_FONT, 96, "THICKOUTLINE")
        count.note = count:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
        count.note:SetPoint("BOTTOM", 0, 0)
        count.note:SetText(L["A fish counts only if its cast started after Go"])
        count:SetScript("OnUpdate", function(self)
            local c = duel
            if not c or c.state == "done" then self:Hide() return end
            local left = c.goAt - GetTime()
            if left > 0 then
                self.big:SetText(tostring(math.ceil(left)))
                self.big:SetTextColor(1, 0.82, 0)
                self:SetAlpha(1)
            elseif left > -1.5 then
                self.big:SetText(L["Go!"])
                self.big:SetTextColor(0.43, 0.86, 0.43)
                self:SetAlpha(math.min(1, (left + 1.5) / 0.5))
            else
                self:Hide()
            end
        end)
    end
    count.title:SetText(string.format(L["Fishing duel with %s: %s"], d.opp, RACES[d.race] or d.race))
    count:SetAlpha(1)
    count:Show()
end

local function Start(d)
    d.state, d.goAt, d.started = "on", GetTime() + COUNTDOWN, ns.Now()
    d.mine, d.theirs, d.items, d.heard = {}, {}, {}, GetTime() -- items: which fish each of mine was
    duel = d
    ReelDB.duel = d
    Countdown(d)
    Refresh()
end

-- Asking -------------------------------------------------------------------------

local function Busy()
    return duel and duel.state ~= "done"
end

local function FishingNow()
    return lastCast > 0 and GetTime() - lastCast < FISHING_NOW
end

function ns.ChallengeDuel(name, race)
    name = strtrim(name or "")
    if name == "" then return end
    if Lower(name) == Lower(ns.CharKey()) then ns.Print(L["You can't duel yourself."]) return end
    if Busy() then ns.Print(L["You're already in a fishing duel. /reel duel quit leaves it."]) return end
    if not ChannelId() then ns.Print(L["R.E.E.L. hasn't joined its channel yet. Try again in a moment."]) return end
    local id = string.format("%x%x", math.random(0, 65535), math.random(0, 65535))
    duel = { id = id, opp = name, race = race, state = "asking", role = "challenger", askedAt = GetTime() }
    ReelDB.duel = duel
    Send("C", name, id, race)
    ns.Print(string.format(L["Fishing duel challenge sent to %s: %s."], name, RACES[race]))
    C_Timer.After(ASK_SECONDS + 5, function()
        if duel and duel.id == id and duel.state == "asking" then
            duel = nil; ReelDB.duel = nil
            ns.Print(string.format(L["No answer from %s."], name))
        end
    end)
end

-- the race picker, for the right-click menu and /reel duel
local function PickRace(name)
    if MenuUtil and MenuUtil.CreateContextMenu then
        MenuUtil.CreateContextMenu(UIParent, function(_, root)
            root:CreateTitle(string.format(L["Fishing duel with %s"], name))
            for _, race in ipairs({ "first5", "most5" }) do
                root:CreateButton(RACES[race], function() ns.ChallengeDuel(name, race) end)
            end
        end)
    else
        StaticPopup_Show("REEL_DUEL_PICK", name, nil, { name = name })
    end
end

StaticPopupDialogs.REEL_DUEL_PICK = {
    text = L["Fishing duel with %s"],
    button1 = L["First to 5 fish"], button2 = CANCEL or "Cancel", button3 = L["Most fish in 5 minutes"],
    OnAccept = function(_, data) if data then ns.ChallengeDuel(data.name, "first5") end end,
    OnAlt = function(_, data) if data then ns.ChallengeDuel(data.name, "most5") end end,
    timeout = 0, whileDead = true, hideOnEscape = true,
}

StaticPopupDialogs.REEL_DUEL_ASK = {
    text = "%s",
    button1 = ACCEPT or "Accept", button2 = DECLINE or "Decline",
    OnAccept = function(_, data)
        if not data then return end
        asked[data.id] = nil
        if Busy() then Send("N", data.from, data.id, "busy") return end
        duel = { id = data.id, opp = data.from, race = data.race, state = "accepted", role = "accepter", askedAt = GetTime() }
        ReelDB.duel = duel
        Send("A", data.from, data.id)
        C_Timer.After(10, function()
            if duel and duel.id == data.id and duel.state == "accepted" then
                duel = nil; ReelDB.duel = nil
                ns.Print(string.format(L["The fishing duel with %s didn't start."], data.from))
            end
        end)
    end,
    OnCancel = function(_, data)
        if not data then return end
        asked[data.id] = nil
        Send("N", data.from, data.id, "no")
    end,
    OnUpdate = function(self)
        local data = self.data
        if not (data and self.text and self.text.SetText) then return end
        local left = math.max(0, data.until_ - GetTime())
        self.text:SetText(data.line .. "\n|cff8a7a63" .. string.format(L["Expires in %s"], ns.FormatTime(left)) .. "|r")
    end,
    timeout = ASK_SECONDS, whileDead = true, hideOnEscape = true, showAlert = true,
}

local function Asked(from, id, race)
    if not RACES[race] then return end
    if not ReelDB.settings.duelOpen then Send("N", from, id, "closed") return end
    if Busy() then Send("N", from, id, "busy") return end
    if not FishingNow() then Send("N", from, id, "notfishing") return end
    local line = string.format(L["%s challenges you to a fishing duel: %s"], from, RACES[race])
    local data = { from = from, id = id, race = race, line = line, until_ = GetTime() + ASK_SECONDS }
    asked[id] = data
    StaticPopup_Show("REEL_DUEL_ASK", line, nil, data)
    if PlaySound and SOUNDKIT then pcall(PlaySound, SOUNDKIT.READY_CHECK) end
end

-- Messages -------------------------------------------------------------------------

ns.On("CHAT_MSG_ADDON", function(prefix, text, channel, sender)
    if prefix ~= PREFIX or channel ~= "CHANNEL" or not sender or not ReelDB then return end
    local tag, kind, to, id, a = strsplit("\t", text or "")
    if tag ~= TAG then return end
    sender = sender:gsub("%-.*$", "")
    local me = ns.CharKey()
    if Lower(sender) == Lower(me) then return end
    -- who's open: asked of everyone; answered by each copy that's open, fishing and not dueling
    if kind == "W" and to == "*" then
        if ReelDB.settings.duelOpen and FishingNow() and not Busy() then
            C_Timer.After(math.random() * WHO_SPREAD, function() Send("H", sender, id) end)
        end
        return
    end
    if Lower(to) ~= Lower(me) then return end
    ReelDB.duelLog = ReelDB.duelLog or {}
    table.insert(ReelDB.duelLog, { t = ns.Now(), from = sender, kind = kind, id = id })
    while #ReelDB.duelLog > 40 do table.remove(ReelDB.duelLog, 1) end

    if kind == "C" then return Asked(sender, id, a) end
    if kind == "H" then return ns.DuelHeardOpen(sender, id) end
    local d = duel
    if not d or d.id ~= id or Lower(d.opp) ~= Lower(sender) then return end
    d.opp = sender -- their own spelling of their name
    if kind == "A" and d.state == "asking" then
        Send("G", sender, id)
        Start(d)
    elseif kind == "G" and d.state == "accepted" then
        Start(d)
    elseif kind == "N" and d.state == "asking" then
        duel = nil; ReelDB.duel = nil
        local why = a == "busy" and L["%s is already in a fishing duel."] or a == "closed" and L["%s isn't taking fishing duels."]
            or a == "notfishing" and L["%s isn't fishing right now."] or L["%s declined the fishing duel."]
        ns.Print(string.format(why, sender))
    elseif kind == "S" and d.state == "on" then
        d.theirs, d.heard = ParseTimes(a), GetTime()
        Refresh()
    elseif kind == "Q" and d.state == "on" then
        Finish(true, "quit")
    end
end)

-- Casting and catching ----------------------------------------------------------------

ns.On("REEL_CAST", function() lastCast = GetTime() end)

ns.On("REEL_CATCH", function(items)
    local d = duel
    if not (d and d.state == "on") or lastCast < d.goAt then return end
    local at = GetTime() - d.goAt
    local added = false
    for _, item in ipairs(items or {}) do
        if IsFish(item.id) then
            d.items = d.items or {}
            for _ = 1, item.qty or 1 do d.mine[#d.mine + 1] = at; d.items[#d.items + 1] = item.id end
            added = true
        end
    end
    if added then SendScore(); Refresh() end
end)

-- Every second: heartbeats, silence, the clock and the result.
local sinceBeat = 0
local function Tick()
    local d = duel
    if not d then return end
    d.saved = GetTime()
    if d.state == "done" then
        if GetTime() - (d.doneAt or 0) > SHOW_AFTER then
            duel = nil; ReelDB.duel = nil
            Refresh()
        end
        return
    end
    if d.state ~= "on" or GetTime() < d.goAt then return end
    if d.test then -- the pretend opponent lands a fish every 15 to 25 seconds
        d.heard = GetTime()
        d.nextFake = d.nextFake or d.goAt + math.random(15, 25)
        if GetTime() >= d.nextFake then
            d.theirs[#d.theirs + 1] = GetTime() - d.goAt
            d.nextFake = GetTime() + math.random(15, 25)
            Refresh()
        end
    end
    sinceBeat = sinceBeat + 1
    if sinceBeat >= HEARTBEAT then sinceBeat = 0; SendScore() end
    if GetTime() - d.heard > SILENT + WAIT then return Finish(true, "left") end
    local lead = Leader(d)
    if lead ~= d.lead then d.lead, d.leadAt = lead, GetTime() end
    if lead and GetTime() - d.leadAt >= GRACE then Finish(lead == "me", "score") end
end

-- A /reload (or a quick relog) mid-duel picks it back up; longer away and it's lost.
ns.On("REEL_READY", function()
    local d = ReelDB.duel
    ReelDB.duel = nil
    if d and d.state == "on" and d.goAt and d.saved and GetTime() - d.saved < RESUME then
        duel = d
        ReelDB.duel = d
        d.heard = GetTime()
        C_Timer.After(5, SendScore)
    elseif d and d.state == "on" then
        duel = d
        Finish(false, "left")
        duel = nil
    end
    C_Timer.NewTicker(1, Tick)
end)

-- /reel duel ...
function ns.DuelCommand(rest)
    rest = strtrim(rest or "")
    local lower = Lower(rest)
    -- /reel duel test [most]: a practice duel against a pretend opponent, nothing sent or kept
    local practice = lower:match("^test%s*(.*)$")
    if practice then
        if Busy() then ns.Print(L["You're already in a fishing duel. /reel duel quit leaves it."]) return end
        Start({ id = "test", opp = L["Practice Angler"], race = practice:find("^most") and "most5" or "first5", test = true })
        return
    end
    if lower == "quit" or lower == "leave" then
        local d = duel
        if not d or d.state == "done" then ns.Print(L["You're not in a fishing duel."]) return end
        if d.state == "on" then
            if not d.test then Send("Q", d.opp, d.id) end
            Finish(false, "quit")
        else duel = nil; ReelDB.duel = nil; ns.Print(L["Fishing duel called off."]); Refresh() end
        return
    end
    local name = rest
    if name == "" and UnitIsPlayer and UnitIsPlayer("target") then
        local first, last = UnitName("target")
        name = (last and last ~= "") and (first .. " " .. last) or first
    end
    if not name or name == "" then return ns.DuelWho() end
    if Lower(name) == Lower(ns.CharKey()) then ns.Print(L["You can't duel yourself."]) return end
    PickRace(name)
end

-- The right-click menu: "Fishing Duel" right under the game's Duel, with the races in a submenu.
local MENUS = { "PLAYER", "TARGET", "FOCUS", "PARTY", "RAID_PLAYER", "FRIEND", "ENEMY_PLAYER", "GUILD",
    "CHAT_ROSTER", "COMMUNITIES_WOW_MEMBER", "COMMUNITIES_GUILD_MEMBER" }

-- A secret value (the client hides some names from addons, as on an NPC's target menu) can't be
-- compared or read at all: those menus get no line.
local function Secret(v) return issecretvalue and issecretvalue(v) end

local function MenuName(context)
    if not context then return end
    if context.unit then
        -- a unit menu: only players, never an NPC
        if not (UnitIsPlayer and UnitIsPlayer(context.unit)) then return end
        local first, last = UnitName(context.unit)
        if Secret(first) or Secret(last) then return end
        if first then return (last and last ~= "") and (first .. " " .. last) or first end
    end
    local name = context.name
    if Secret(name) or Secret(context.server) then return end
    if type(name) ~= "string" or name == "" then return end
    name = name:gsub("%-", " ")
    if not name:find(" ") and type(context.server) == "string" and context.server ~= "" then
        name = name .. " " .. context.server
    end
    return name
end

local function Races(button, name)
    for _, race in ipairs({ "first5", "most5" }) do
        button:CreateButton(RACES[race], function() ns.ChallengeDuel(name, race) end)
    end
end

-- Friends and guild members by name, "first last" lowercased (a "-" in a roster name read as the space).
local function Norm(s) return Lower((s or ""):gsub("%-", " ")) end
local function Known()
    local friends, guild = {}, {}
    if C_FriendList and C_FriendList.GetNumFriends and C_FriendList.GetFriendInfoByIndex then
        for i = 1, C_FriendList.GetNumFriends() or 0 do
            local f = C_FriendList.GetFriendInfoByIndex(i)
            if f and f.name then friends[Norm(f.name)] = true end
        end
    end
    if IsInGuild and IsInGuild() and GetNumGuildMembers and GetGuildRosterInfo then
        for i = 1, GetNumGuildMembers() or 0 do
            local name = GetGuildRosterInfo(i)
            if name then guild[Norm(name)] = true end
        end
    end
    return friends, guild
end

-- Who to show: friends, then guild, then strangers picked at random to fill WHO_SHOW. Returns the
-- list ({ name, label }) and how many strangers were left out.
local function Pick(names)
    local friends, guild = Known()
    local known, strangers = {}, {}
    for _, n in ipairs(names) do
        local k = Norm(n)
        if friends[k] then known[#known + 1] = { name = n, label = string.format(L["%s (friend)"], n), rank = 1 }
        elseif guild[k] then known[#known + 1] = { name = n, label = string.format(L["%s (guild)"], n), rank = 2 }
        else strangers[#strangers + 1] = n end
    end
    table.sort(known, function(a, b)
        if a.rank ~= b.rank then return a.rank < b.rank end
        return a.name < b.name
    end)
    for i = #strangers, 2, -1 do
        local j = math.random(i)
        strangers[i], strangers[j] = strangers[j], strangers[i]
    end
    local room = math.max(0, WHO_SHOW - #known)
    local kept = {}
    for i = 1, math.min(room, #strangers) do kept[i] = strangers[i] end
    table.sort(kept)
    for _, n in ipairs(kept) do known[#known + 1] = { name = n, label = n } end
    return known, #strangers - #kept
end

-- /reel duel with no one targeted: asks the channel who's fishing right now and open to duels,
-- listens WHO_WAIT seconds, then lists them in chat and in a menu to challenge from (each name, its races).
local whoAsk
function ns.DuelWho()
    if not ChannelId() then ns.Print(L["R.E.E.L. hasn't joined its channel yet. Try again in a moment."]) return end
    local id = string.format("%x%x", math.random(0, 65535), math.random(0, 65535))
    whoAsk = { id = id, names = {} }
    Send("W", "*", id)
    -- the guild roster, fresh for when the answers are in
    if C_GuildInfo and C_GuildInfo.GuildRoster then C_GuildInfo.GuildRoster() elseif GuildRoster then GuildRoster() end
    ns.Print(L["Looking for players fishing right now who are open to duels..."])
    C_Timer.After(WHO_WAIT, function()
        local ask = whoAsk
        if not ask or ask.id ~= id then return end
        whoAsk = nil
        if #ask.names == 0 then
            ns.Print(L["Nobody fishing right now is open to duels."])
            return
        end
        local list, more = Pick(ask.names)
        local labels = {}
        for i, p in ipairs(list) do labels[i] = p.label end
        local shown = table.concat(labels, ", ")
        if more > 0 then shown = string.format(L["%s, and %d more"], shown, more) end
        ns.Print(string.format(L["Fishing right now and open to duels: %s. Pick one from the menu, or type /reel duel First Last."], shown))
        if MenuUtil and MenuUtil.CreateContextMenu then
            MenuUtil.CreateContextMenu(UIParent, function(_, root)
                root:CreateTitle(L["Open to fishing duels"])
                for _, p in ipairs(list) do Races(root:CreateButton(p.label), p.name) end
            end)
        end
    end)
end

function ns.DuelHeardOpen(name, id)
    local ask = whoAsk
    if not ask or ask.id ~= id then return end
    for _, n in ipairs(ask.names) do if Lower(n) == Lower(name) then return end end
    ask.names[#ask.names + 1] = name
end

-- Appended at the end with root:CreateButton, the way Blizzard's own guide (11_0_0_MenuImplementationGuide)
-- shows. Putting it right under Duel took MenuUtil.CreateButton + root:Insert, which didn't take (in game
-- 2026-11-29: Duel found, insert refused), and a game "blocked from an action" message came with it.
local function AddToMenu(_, root, context)
    local name = MenuName(context)
    if not name or Lower(name) == Lower(ns.CharKey()) then return end
    Races(root:CreateButton(L["Fishing Duel"]), name)
end

ns.DuelMenuName = MenuName -- for the load test

if Menu and Menu.ModifyMenu and MenuUtil then
    for _, which in ipairs(MENUS) do
        Menu.ModifyMenu("MENU_UNIT_" .. which, AddToMenu)
    end
end

-- The bar ---------------------------------------------------------------------------------

local segment = {
    key = "duel",
    label = L["Fishing duel score"],
    name = L["Duel"],
    group = "session",
    order = 50,
    icon = "Interface\\Icons\\INV_Fishingpole_02",
}
segment.text = function()
    local d = duel
    if not d or not (d.state == "on" or d.state == "done") then return nil end
    local opp = FirstName(d.opp)
    local m, t = Score(d)
    local sub, value, short
    local ink, grey, amber, gold = "ffefe3cc", "ffa0a0a0", "fff2b24a", "ffffd100"
    if d.race == "first5" then sub = L["first to 5"]
    else
        local left = d.goAt + MINUTES - GetTime()
        sub = left > 0 and string.format(L["%s left"], ns.FormatTime(math.min(MINUTES, left))) or L["sudden death"]
    end
    if d.state == "done" then
        value = "|c" .. gold .. string.format(d.won and L["You won %d to %d"] or L["You lost %d to %d"], m, t) .. "|r"
        short = string.format("%d-%d", m, t)
    elseif GetTime() - d.heard > SILENT then
        local left = d.heard + SILENT + WAIT - GetTime()
        value = "|c" .. amber .. string.format(L["Waiting for %s %s"], opp, ns.FormatTime(left)) .. "|r"
        short = "|c" .. amber .. ns.FormatTime(left) .. "|r"
    else
        local tied = d.race == "most5" and GetTime() - d.goAt >= MINUTES and m == t
        local c1, c2 = tied and amber or ink, tied and amber or grey
        value = "|c" .. c1 .. string.format(L["You %d"], m) .. "|r   |c" .. c2 .. opp .. " " .. t .. "|r"
        short = string.format("%d-%d", m, t)
    end
    segment.name = L["Duel"] .. " · " .. sub
    return { value = value, short = short, tip = string.format(L["Fishing duel with %s"], d.opp),
        reserve = string.format(L["Waiting for %s %s"], "Mmmmmmmm", "8:88"), reserveShort = "88-88" }, true
end
ns.RegisterBarSegment(segment)

function ns.DuelState() return duel end
