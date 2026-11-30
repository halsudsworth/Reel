-- /reel export: this character's journal as one string to paste on halsudsworth.com: the catches of
-- the last 30 days (90 days or everything on request). The site adds them to what it already has.
-- The string is "!REEL1!" and the base64 of a JSON document; site/FORMAT.md in the
-- addon's repository is the contract. Times are the server's clock (ns.Now).

local _, ns = ...
local L = ns.L

local PREFIX = "!REEL1!"
-- The largest paste halsudsworth.com takes (8 MB, its web server's limit). The game itself copies
-- out 16 MB whole.
local PASTE_MAX = 8 * 1024 * 1024 - 1

-- JSON ----------------------------------------------------------------------

local ESCAPES = { ['"'] = '\\"', ["\\"] = "\\\\", ["\n"] = "\\n", ["\r"] = "\\r", ["\t"] = "\\t" }

local function Str(s)
    s = tostring(s):gsub('[%c"\\]', function(c)
        return ESCAPES[c] or string.format("\\u%04x", c:byte())
    end)
    return '"' .. s .. '"'
end

-- Whole numbers without a decimal point; map positions to one decimal.
local function Num(n)
    if n == nil then return "null" end
    if n == math.floor(n) then return string.format("%d", n) end
    return string.format("%.1f", n)
end

local function List(values)
    return "[" .. table.concat(values, ",") .. "]"
end

-- { [itemID] = count } as a JSON object with string keys.
local function Counts(counts)
    local ids = {}
    for id in pairs(counts) do ids[#ids + 1] = id end
    table.sort(ids)
    local out = {}
    for _, id in ipairs(ids) do out[#out + 1] = '"' .. id .. '":' .. Num(counts[id]) end
    return "{" .. table.concat(out, ",") .. "}"
end

-- Base64 (RFC 4648, with padding) -------------------------------------------

local B64 = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"

local function Base64(s)
    local out = {}
    for i = 1, #s, 3 do
        local a, b, c = s:byte(i, i + 2)
        local n = a * 65536 + (b or 0) * 256 + (c or 0)
        local c1, c2 = math.floor(n / 262144) % 64, math.floor(n / 4096) % 64
        local c3, c4 = math.floor(n / 64) % 64, n % 64
        out[#out + 1] = B64:sub(c1 + 1, c1 + 1) .. B64:sub(c2 + 1, c2 + 1)
            .. (b and B64:sub(c3 + 1, c3 + 1) or "=") .. (c and B64:sub(c4 + 1, c4 + 1) or "=")
    end
    return table.concat(out)
end
ns.Base64 = Base64

-- The character -------------------------------------------------------------

local REGIONS = { "us", "kr", "eu", "tw", "cn" }

local function Region()
    local name = GetCurrentRegionName and GetCurrentRegionName()
    if name and name ~= "" then return name:lower() end
    return GetCurrentRegion and REGIONS[GetCurrentRegion()] or ""
end

-- The raw region number and the realm number from the player's GUID
-- ("Player-4618-..."), sent alongside region in case the client names no region.
local function RegionId()
    return GetCurrentRegion and GetCurrentRegion() or nil
end

local function RealmId()
    local guid = UnitGUID and UnitGUID("player")
    return guid and tonumber(guid:match("^Player%-(%d+)%-")) or nil
end

-- Nil where the client has no game rules to ask.
local function Ruleset()
    local rules = Enum and Enum.GameRule
    if not (C_GameRules and C_GameRules.IsGameRuleActive and rules) then return end
    if rules.HardcoreRuleset == nil and rules.RPRuleset == nil and rules.PvPRuleset == nil then return end
    local function On(rule) return rule ~= nil and C_GameRules.IsGameRuleActive(rule) end
    if On(rules.HardcoreRuleset) then return "Hardcore" end
    local rp, pvp = On(rules.RPRuleset), On(rules.PvPRuleset)
    if rp and pvp then return "Roleplay-PvP" end
    if rp then return "Roleplay" end
    if pvp then return "PvP" end
    return "Normal"
end

-- Minutes from UTC, -720 to 720.
local function Wrap(minutes)
    minutes = minutes % 1440
    if minutes > 720 then minutes = minutes - 1440 end
    return minutes
end

-- The player's computer clock against UTC.
local function LocalOffset(now)
    local l, u = date("*t", now), date("!*t", now)
    return Wrap((l.hour - u.hour) * 60 + (l.min - u.min))
end

-- The server's clock against UTC, rounded to 15 minutes.
local function ServerOffset(now)
    if not GetGameTime then return 0 end
    local h, m = GetGameTime()
    local u = date("!*t", now)
    return math.floor(Wrap((h - u.hour) * 60 + (m - u.min)) / 15 + 0.5) * 15
end

-- The document --------------------------------------------------------------

-- days: only the catches of the last that many days, nil for every catch. The string then also
-- carries the time of the newest catch it left out ("before"), so the site can tell whether it
-- already has everything up to there.
function ns.ExportString(days)
    local data = ns.Data()
    local now = ns.Now()
    local name, secondary = UnitName("player")
    local rank, _, maxRank = ns.FishingSkill()

    local zl, zi = {}, {}
    local function Zone(z)
        if not zi[z] then zl[#zl + 1] = z; zi[z] = #zl - 1 end
        return zi[z]
    end
    local sl, si = {}, {}
    local function Sub(s)
        if not s then return nil end
        if not si[s] then sl[#sl + 1] = s; si[s] = #sl - 1 end
        return si[s]
    end

    local zones = {}
    for zone, subs in pairs(data.zones) do
        for sub, entry in pairs(subs) do
            local counts = {}
            for id, item in pairs(entry.items) do counts[id] = item.count end
            local skills = {}
            for total, cell in pairs(entry.skills or {}) do
                skills[#skills + 1] = List({ Num(total), Num(cell[1]), Num(cell[2]) })
            end
            zones[#zones + 1] = List({ Num(Zone(zone)), Str(sub), Num(entry.casts), Num(entry.catches), Counts(counts), List(skills) })
        end
    end

    local sessions = {}
    for _, s in ipairs(data.sessions) do
        if s.casts > 0 then
            sessions[#sessions + 1] = List({ Num(s.start), Num(s.first or s.start), Num(s.last or s.start), Num(s.casts), Num(s.catches), Num(s.fish) })
        end
    end

    -- Row: time, zone, x, y, item, qty, skill, level, subzone, wait (seconds from cast to catch, 1.11+).
    local catches, before = {}, nil
    local cutoff = days and now - days * 86400
    for _, c in ipairs(data.catches) do
        if cutoff and c[1] < cutoff then
            if not before or c[1] > before then before = c[1] end
        else
            catches[#catches + 1] = List({ Num(c[1]), Num(Zone(c[2])), Num(c[4]), Num(c[5]), Num(c[6]), Num(c[7]), Num(c[8]), Num(c[9]), Num(Sub(c[3])), Num(c[10]) })
        end
    end

    local wins = {}
    for _, w in ipairs(data.wins or {}) do wins[#wins + 1] = List({ Num(w[1]), Str(w[2]) }) end
    local yells = {}
    for _, y in ipairs(data.yells or {}) do yells[#yells + 1] = List({ Num(y[1]), Str(y[2]) }) end

    -- Finished duels (Duel.lua): id, start, opponent, race, won (1/0), how ("score", "quit", "left"),
    -- my fish, their fish, settled in sudden death (1/0), my catch times (seconds after Go, comma
    -- separated) and which fish each was. The site counts one once both players' agree.
    local duels = {}
    for _, d in ipairs(data.duels or {}) do
        local sc = d.score or {}
        duels[#duels + 1] = List({ Str(d.id), Num(d.t), Str(d.opp), Str(d.race), d.won and "1" or "0", Str(d.how or "score"),
            Num(sc[1] or 0), Num(sc[2] or 0), d.sd and "1" or "0", Str(d.mine or ""), Str(d.items or "") })
    end

    local zlist, zmaps, slist = {}, {}, {}
    for i, z in ipairs(zl) do zlist[i] = Str(z); zmaps[i] = Num(data.maps and data.maps[z] or 0) end
    for i, s in ipairs(sl) do slist[i] = Str(s) end

    local fields = {
        '"v":1',
        '"id":' .. Str(data.id),
        '"name":' .. Str(name or ""),
        '"secondary":' .. Str(secondary or ""),
        '"region":' .. Str(Region()),
        '"regionId":' .. Num(RegionId()),
        '"realmId":' .. Num(RealmId()),
        '"faction":' .. Str(UnitFactionGroup("player") or ""),
        '"class":' .. Str(select(2, UnitClass("player")) or ""),
        '"skill":' .. Num(rank),
        '"skillMax":' .. Num(maxRank),
        '"level":' .. Num(UnitLevel("player")),
        '"made":' .. Num(now),
        '"before":' .. Num(before),
        '"tz":' .. Num(LocalOffset(now)),
        '"stz":' .. Num(ServerOffset(now)),
        '"zl":' .. List(zlist),
        '"zm":' .. List(zmaps),
        '"locale":' .. Str(GetLocale and GetLocale() or ""),
        '"sl":' .. List(slist),
        '"zones":' .. List(zones),
        '"sessions":' .. List(sessions),
        '"catches":' .. List(catches),
        '"wins":' .. List(wins),
        '"yells":' .. List(yells),
        '"duels":' .. List(duels),
        '"events":' .. List((function()
            local out = {}
            for i, s in ipairs(ns.EventStrings and ns.EventStrings() or {}) do out[i] = Str(s) end
            return out
        end)()),
    }
    local ruleset = Ruleset()
    if ruleset then table.insert(fields, 6, '"ruleset":' .. Str(ruleset)) end
    return PREFIX .. Base64("{" .. table.concat(fields, ",") .. "}"), #catches
end

-- R.E.E.L. Uploader (uploader/ in the site's repo; not released): with /reel uploader on, every
-- logout and /reload keeps this character's last 30 days as an export string in its saved data,
-- upload = { made = time, s = string }, for the uploader to send to halsudsworth.com. Made here
-- because class, level, skill and realm are only known in game. Off, nothing is kept.
-- PLAYER_LOGOUT runs before REEL_SAVE, so the catches still have their times.
ns.On("PLAYER_LOGOUT", function()
    local d = ns.Data()
    if not d then return end
    if not (ReelDB.settings and ReelDB.settings.uploader) then d.upload = nil; return end
    local ok, s = pcall(ns.ExportString, 30)
    if ok and s then d.upload = { made = ns.Now(), s = s } end
end)

function ns.ToggleUploader()
    ReelDB.settings.uploader = (not ReelDB.settings.uploader) or nil
    ns.Print(ReelDB.settings.uploader and L["Uploader on: every logout and /reload keeps your last 30 days for R.E.E.L. Uploader."] or L["Uploader off."])
end

-- The window ----------------------------------------------------------------
-- One selected line holding the whole string, so Ctrl+C copies all of it.

local box, text, info, span
local days = 30
local SPANS = {
    { value = 30, text = L["Last 30 days"] },
    { value = 90, text = L["Last 90 days"] },
    { value = 0, text = L["Everything"] },
}

local function BuildBox()
    box = CreateFrame("Frame", "ReelExportFrame", UIParent, "BasicFrameTemplateWithInset")
    box:SetSize(460, 184)
    box:SetPoint("CENTER")
    box:SetFrameStrata("DIALOG")
    box:EnableMouse(true)
    box:SetMovable(true)
    box:RegisterForDrag("LeftButton")
    box:SetScript("OnDragStart", box.StartMoving)
    box:SetScript("OnDragStop", box.StopMovingOrSizing)
    tinsert(UISpecialFrames, "ReelExportFrame") -- close with Escape

    local title = box:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    title:SetPoint("TOP", 0, -5)
    title:SetText(L["Your journal"])

    local how = ns.W.Label(box, L["Ctrl+C to copy, then paste it at halsudsworth.com/paste"], "GameFontHighlight")
    how:SetPoint("TOPLEFT", 16, -36)

    -- How far back: the site adds the catches to what it has, so the last 30 days is enough for
    -- anyone pasting once a month; it says which to choose when a paste doesn't reach back far enough.
    span = ns.W.Dropdown(box, L["Catches"], 130, SPANS, function() return days end,
        function(v) days = v; ns.ShowExport(true) end)
    span:SetPoint("TOPLEFT", how, "BOTTOMLEFT", ns.W.Room(90, span), -12)

    text = CreateFrame("EditBox", nil, box, "InputBoxTemplate")
    text:SetSize(420, 24)
    text:SetPoint("TOPLEFT", 20, -94)
    text:SetAutoFocus(true)
    text:SetMaxLetters(0)
    -- Typing in it puts the string back.
    text:SetScript("OnTextChanged", function(self, user)
        if user then self:SetText(box.value); self:HighlightText() end
    end)
    text:SetScript("OnEscapePressed", function() box:Hide() end)

    info = ns.W.Label(box, "", "GameFontDisableSmall")
    info:SetPoint("TOPLEFT", 16, -128)
end

-- keep: the time frame chosen in the window; otherwise it opens on 30 days.
function ns.ShowExport(keep)
    if not keep then days = 30 end
    local ok, value, count = pcall(ns.ExportString, days > 0 and days or nil)
    if not ok then
        geterrorhandler()(value)
        ns.Print(L["The journal couldn't be exported."])
        return
    end
    if not box then BuildBox() end
    box.value = value
    text:SetText(value)
    text:HighlightText()
    text:SetFocus()
    span.Refresh()
    if #value > PASTE_MAX then
        info:SetText("|cffff6060" .. L["Too big for one paste. Choose the last 90 days."] .. "|r")
    else
        info:SetText(string.format(L["%d catches, %d KB"], count, math.ceil(#value / 1024)))
    end
    box:Show()
end
