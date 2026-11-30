-- Catch log: counts casts, catches, and items per zone and sub-zone, keeps a
-- lifetime journal of every item caught, records, and a history of sessions.
--
-- A session runs from login to logout and survives /reload. Logging back in
-- within JOIN_SECONDS of logging out (a disconnect, say) continues it.
--
-- Saved per character, in ReelDB.chars[name] (ns.Data() returns it):
--   zones[zone][sub] = { casts, catches, items }
--   fish[itemID]     = { count, link, quality, first, firstZone, last }
--   sessions         = list, oldest first; the last one is current:
--                      { start, first, last, seen, casts, catches,
--                        fish, bonus, items, zones = { zone -> fish } }
--   records.stack    = { qty, link, time, zone }
--   catches          = list, oldest first, one row per item per catch:
--                      { time, zone, subzone, x, y, itemID, qty, skill, level, wait }
--                      wait: seconds from the cast to the catch, to a tenth (nil on catches from
--                      before 1.11, or when the cast wasn't seen)
--                      (saved as gaps between times, real times in memory: SaveFormat.lua)
--   id               = 16 random hex characters, made once; the site knows the
--                      character's pastes by it
--
-- Times are the server's clock (ns.Now).

local _, ns = ...
local L = ns.L

local JOIN_SECONDS = 600

local data -- this character's saved data

function ns.Data()
    return data
end

local function InitData(d)
    d.zones = d.zones or {}
    d.fish = d.fish or {}
    d.sessions = d.sessions or {}
    d.records = d.records or {}
    d.catches = d.catches or {}
    return d
end
ns.InitData = InitData -- Stats uses it on other characters' tables too

local function NewSession()
    return { start = ns.Now(), casts = 0, catches = 0, fish = 0, bonus = 0, items = {}, zones = {} }
end

-- Placeholder until the saved session is picked on PLAYER_ENTERING_WORLD.
ns.session = NewSession()

function ns.ZoneEntry()
    -- Right after a loading screen the game can report "" for a moment.
    local zone = GetZoneText()
    if not zone or zone == "" then zone = "Unknown" end
    local sub = GetSubZoneText()
    if not sub or sub == "" then sub = zone end
    data.zones[zone] = data.zones[zone] or {}
    local entry = data.zones[zone][sub]
    if not entry then
        entry = { casts = 0, catches = 0, items = {} }
        data.zones[zone][sub] = entry
    end
    return entry, zone, sub
end

function ns.SortedItems(items)
    local list = {}
    for _, item in pairs(items) do
        list[#list + 1] = item
    end
    table.sort(list, function(a, b) return a.count > b.count end)
    return list
end

local function AddItem(items, id, link, qty, quality)
    local item = items[id]
    if not item then
        item = { count = 0 }
        items[id] = item
    end
    item.count = item.count + qty
    item.link = link
    item.quality = quality
    return item
end

-- Starts a fresh session. The current one is dropped if nothing was cast.
function ns.StartSession()
    local list = data.sessions
    local current = list[#list]
    if current and current.casts == 0 then list[#list] = nil end
    ns.session = NewSession()
    list[#list + 1] = ns.session
    ns.Fire("REEL_DATA_CHANGED")
end

-- A character's id: random, mixed with the character's name and the moment it's made, so two
-- characters can't draw the same one even if the client seeds its random numbers the same way.
local function Hash16(s)
    local h = 5381
    for i = 1, #s do h = (h * 33 + s:byte(i)) % 65536 end
    return h
end

local function NewId()
    local seed = table.concat({ GetUnitName and GetUnitName("player", true) or "", ns.Now(), GetTime and GetTime() or 0,
        debugprofilestop and debugprofilestop() or 0, math.random(0, 2147483647) }, "|")
    local parts = {}
    for k = 1, 4 do parts[k] = (Hash16(seed .. k) + math.random(0, 65535)) % 65536 end
    return string.format("%04x%04x%04x%04x", parts[1], parts[2], parts[3], parts[4])
end

-- Clears every character's catch data. Each keeps its id, which is how the site knows its journal:
-- a new one would be refused under the name the old one claimed.
function ns.ResetData()
    local kept = {}
    for k, d in pairs(ReelDB.chars) do kept[k] = InitData({ id = d.id }) end
    ReelDB.chars = kept
    local key = ns.CharKey()
    data = InitData(ReelDB.chars[key] or {})
    data.id = data.id or NewId()
    ReelDB.chars[key] = data
    ns.StartSession()
end

-- Forever has no realms, and UnitName returns the first and last names, so
-- the full name ("Biscuits Mcgravy") identifies a character.
function ns.CharKey()
    local first, last = UnitName("player")
    if last and last ~= "" then return first .. " " .. last end
    return first
end

ns.On("REEL_READY", function()
    -- Catch data used to be shared by every character; that beta data is dropped.
    ReelDB.zones, ReelDB.fish, ReelDB.sessions, ReelDB.records = nil, nil, nil, nil
    ReelDB.chars = ReelDB.chars or {}
    local key = ns.CharKey()
    -- Early 0.9.0 keys were "First-Realm" or "First"; each character moves its
    -- own over when it logs in.
    local first = UnitName("player")
    local old = {}
    for k in pairs(ReelDB.chars) do
        if k ~= key and (k == first or k:match("^(.-)%-") == first) then old[#old + 1] = k end
    end
    for _, k in ipairs(old) do
        ReelDB.chars[key] = ReelDB.chars[key] or ReelDB.chars[k]
        ReelDB.chars[k] = nil
    end
    data = InitData(ReelDB.chars[key] or {})
    ReelDB.chars[key] = data
    data.id = data.id or NewId()
    -- 1.0.0-beta.3's reset left other characters as { id } alone; Stats reads every one.
    for _, d in pairs(ReelDB.chars) do InitData(d) end
end)

local picked = false
ns.On("PLAYER_ENTERING_WORLD", function(isInitialLogin)
    if picked or not data then return end -- also fires on every loading screen
    picked = true
    local list = data.sessions
    local current = list[#list]
    local resume = current and (not isInitialLogin
        or (current.seen and ns.Now() - current.seen <= JOIN_SECONDS))
    if resume then
        ns.session = current
        ns.Fire("REEL_DATA_CHANGED")
    else
        ns.StartSession()
    end
end)

ns.On("PLAYER_LOGOUT", function()
    ns.session.seen = ns.Now()
end)

-- Casts and catches per skill (base plus lure, gear and buffs) in each spot, so the site can work out
-- the skill a zone needs and the skill where nothing gets away. skillCell is this cast's { casts, catches }.
local skillCell

ns.On("REEL_CAST", function()
    local session = ns.session
    session.casts = session.casts + 1
    local now = ns.Now()
    session.first = session.first or now
    session.last = now
    local entry = ns.ZoneEntry()
    entry.casts = entry.casts + 1
    skillCell = nil
    local rank, bonus = ns.FishingSkill()
    if rank then
        local total = rank + (bonus or 0)
        entry.skills = entry.skills or {}
        skillCell = entry.skills[total] or { 0, 0 }
        entry.skills[total] = skillCell
        skillCell[1] = skillCell[1] + 1
    end
    ns.Fire("REEL_DATA_CHANGED")
end)

-- One catch per cast: the loot window can open twice for one bobber
-- (closed and reopened with a full bag), and that must not count twice.
-- LOOT_READY comes first and is the one that fires with auto-loot on, when the
-- window never opens; LOOT_OPENED stays in case a client skips LOOT_READY.
local counted = false
local castAt -- GetTime() of the cast now in the water, for each catch's wait
ns.On("REEL_CAST", function() counted = false; castAt = GetTime() end)

local function OnLoot()
    if not data or not IsFishingLoot() or counted then return end
    counted = true
    local now = ns.Now()
    local session = ns.session
    local entry, zone, sub = ns.ZoneEntry()
    local map = ns.MapID()
    if map then
        data.maps = data.maps or {}
        data.maps[zone] = map
    end
    local x, y = ns.MapPosition()
    local skill = ns.FishingSkill()
    local level = UnitLevel("player")
    local wait = castAt and GetTime() - castAt
    castAt = nil
    if wait and (wait <= 0 or wait > 40) then wait = nil end
    if wait then wait = math.floor(wait * 10 + 0.5) / 10 end
    entry.catches = entry.catches + 1
    if skillCell then skillCell[2] = skillCell[2] + 1 end
    session.catches = session.catches + 1
    session.last = now
    local shown -- the first item, for the bar
    local caught = {} -- for REEL_CATCH: { id, qty } per item
    for slot = 1, GetNumLootItems() do
        local link = GetLootSlotLink(slot)
        local id = link and tonumber(link:match("item:(%d+)"))
        if id then
            local _, _, qty, _, quality = GetLootSlotInfo(slot)
            qty = qty or 1
            AddItem(entry.items, id, link, qty, quality)
            AddItem(session.items, id, link, qty, quality)
            session.fish = session.fish + qty
            session.zones[zone] = (session.zones[zone] or 0) + qty
            table.insert(data.catches, { now, zone, sub, x, y, id, qty, skill, level, wait })

            local fish = AddItem(data.fish, id, link, qty, quality)
            if not fish.first then
                fish.first, fish.firstZone = now, zone
            end
            fish.last = now

            local stack = data.records.stack
            if not stack or qty > stack.qty then
                data.records.stack = { qty = qty, link = link, time = now, zone = zone }
            end
            shown = shown or { id = id, link = link }
            caught[#caught + 1] = { id = id, qty = qty }
        end
    end
    if shown then ns.ShowCatch(shown.id, shown.link, data.fish[shown.id].count) end
    ns.Fire("REEL_DATA_CHANGED")
    ns.Fire("REEL_CATCH", caught)
end
ns.On("LOOT_READY", OnLoot)
ns.On("LOOT_OPENED", OnLoot)

-- A session's pace: seconds from its first cast to its last cast or catch, catches per hour and
-- seconds per catch over that time. Nil until there's a catch and some time between the two.
function ns.SessionPace(s)
    local seconds = s.first and s.last and s.last - s.first
    if not seconds or seconds <= 0 or (s.catches or 0) == 0 then return end
    return seconds, s.catches * 3600 / seconds, seconds / s.catches
end

-- "42 fish this session (+6 bonus)"; the bonus part only with Luremaster. In the bar's foot;
-- the number turns amber while a catch is showing.
ns.RegisterBarSegment({
    key = "session",
    label = L["Fish this session"],
    name = L["Session"],
    group = "session",
    order = 40,
    icon = "Interface\\Icons\\INV_Misc_1H_Bucket_B_01",
    text = function()
        local color = ns.BarCatchShowing() and "ffffd27a" or "ffefe3cc"
        local n = "|c" .. color .. ns.session.fish .. "|r"
        local value, tip = string.format(L["%s fish"], n), string.format(L["%s fish this session"], ns.session.fish)
        if ns.HasLuremaster() then
            value = value .. string.format(" |cff4fd13a(+%d)|r", ns.LuremasterCount())
            tip = tip .. string.format(L[" (+%d bonus)"], ns.LuremasterCount())
        end
        return { value = value, short = n, tip = tip, reserve = string.format(L["%s fish"], "888"), reserveShort = "888" }
    end,
})

-- "38 catches an hour" this session. Off until turned on on the Bar page.
ns.RegisterBarSegment({
    key = "catchRate",
    label = L["Catches per hour"],
    name = L["Pace"],
    group = "session",
    order = 41,
    defaultOff = true,
    icon = "Interface\\Icons\\INV_Misc_PocketWatch_02",
    text = function()
        local _, perHour = ns.SessionPace(ns.session)
        if not perHour then return { value = "-", short = "-", tip = L["Catches an hour: after the first catch"], reserve = string.format(L["%s an hour"], "888"), reserveShort = string.format(L["%s/h"], "888") } end
        local n = math.floor(perHour + 0.5)
        return { value = string.format(L["%s an hour"], n), short = string.format(L["%s/h"], n), tip = string.format(L["%s catches an hour"], n), reserve = string.format(L["%s an hour"], "888"), reserveShort = string.format(L["%s/h"], "888") }
    end,
})
