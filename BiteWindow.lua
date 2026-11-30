-- The bite window: nothing bites in the first QUIET seconds of a cast, then a bite can come any
-- time until the cast runs out. The same every cast (47 of the user's catches timed 2026-11-29:
-- the first at 7.2 s, the rest spread to the end, none after 26.7 s; learning a window per
-- player was tried and dropped, since the game sets the bite and a moving window made the
-- sound different every cast). Four cues, each on its own switch (/reel bite). A test build:
-- the switches are slash commands only, and the words are English only, until it's decided
-- which cues stay.
--
--   bar    the R.E.E.L. bar: a band on the cast countdown from the end of the quiet start to the
--          end of the cast, lit once the countdown is in it (Bar.lua draws it, asking ns.BiteWindow)
--   edges  the screen's edges come up softly, then warm on to full as the cast runs out
--   reel   a soft reel roll as the quiet start ends
--   tick   ticks from then on like a dropped ball's bounces: each gap a set share of the one
--          before, so they pile up faster and faster and run out with the cast

local _, ns = ...

ns.RegisterDefaults({
    biteBar = true, biteEdges = true, biteReel = true, biteTick = true,
})

local KEEP = 100          -- waits remembered (ReelDB.biteWaits, for checking the timing; not used)
local QUIET = 7           -- seconds after the cast before anything bites
local CAST = 27           -- seconds a cast lasts, when the channel doesn't say
local TICK_FIRST = 1.0   -- seconds to the first tick after the reel roll
local TICK_MIN = 0.04    -- the closest two ticks come
local EDGE_START = 0.7   -- share of full the edges come up to as the quiet start ends
local EDGE_RISE = 3      -- seconds they take to come up to it
local EDGE_CURVE = 1.5   -- how the rest builds over the window: share of the window ^ this
local EDGE_MAX = 0.35    -- the edges at their warmest
local SOUNDS = "Interface\\AddOns\\Reel\\Sounds\\"
local CUES = { bar = "biteBar", edges = "biteEdges", reel = "biteReel", tick = "biteTick" }

local castAt      -- GetTime() of the cast now in the water
local castLength = CAST
local channeling = false

-- The window as seconds after the cast: from the end of the quiet start to the end of the cast.
function ns.BiteWindow()
    return QUIET, castLength
end

function ns.BiteCue(name)
    return ReelDB and ReelDB.settings[CUES[name]] and true or false
end

-- The cast now in the water: its start (GetTime), or nil.
function ns.BiteCast() return channeling and castAt or nil end

ns.On("REEL_CAST", function()
    castAt = GetTime()
    channeling = true
    castLength = CAST
    local _, _, _, startMS, endMS = UnitChannelInfo("player")
    if startMS and endMS and endMS > startMS then castLength = (endMS - startMS) / 1000 end
end)

ns.On("UNIT_SPELLCAST_CHANNEL_STOP", function(unit)
    if unit == "player" then channeling = false end
end)

ns.On("REEL_CATCH", function()
    if not castAt then return end
    local wait = GetTime() - castAt
    castAt = nil
    if wait <= 0 or wait > 40 then return end
    ReelDB.biteWaits = ReelDB.biteWaits or {}
    local waits = ReelDB.biteWaits
    waits[#waits + 1] = math.floor(wait * 10 + 0.5) / 10
    while #waits > KEEP do table.remove(waits, 1) end
end)

-- Edges: four soft amber gradients at the screen's edges.
local edges
local function BuildEdges()
    edges = CreateFrame("Frame", nil, UIParent)
    edges:SetAllPoints(UIParent)
    edges:SetFrameStrata("BACKGROUND")
    edges:SetIgnoreParentAlpha(true)
    edges:EnableMouse(false)
    local size = 140
    local function Side(p1, p2, w, h, orient, fromA, toA)
        local t = edges:CreateTexture(nil, "BACKGROUND")
        t:SetColorTexture(1, 1, 1, 1)
        t:SetPoint(p1); t:SetPoint(p2)
        if w then t:SetWidth(w) end
        if h then t:SetHeight(h) end
        if t.SetGradient and CreateColor then
            t:SetGradient(orient, CreateColor(0.95, 0.70, 0.29, fromA), CreateColor(0.95, 0.70, 0.29, toA))
        end
    end
    Side("TOPLEFT", "TOPRIGHT", nil, size, "VERTICAL", 0, 0.5)
    Side("BOTTOMLEFT", "BOTTOMRIGHT", nil, size, "VERTICAL", 0.5, 0)
    Side("TOPLEFT", "BOTTOMLEFT", size, nil, "HORIZONTAL", 0.5, 0)
    Side("TOPRIGHT", "BOTTOMRIGHT", size, nil, "HORIZONTAL", 0, 0.5)
    edges:SetAlpha(0)
    edges:Show()
end

local function Play(file)
    if PlaySoundFile then pcall(PlaySoundFile, SOUNDS .. file, "SFX") end
end

-- Every frame while a cast is in the water: the edges' glow, the reel click and the ticks.
local driver = CreateFrame("Frame")
local reeled, nextTick, glow = false, 0, 0
local gap, shrink = TICK_FIRST, 1
driver:SetScript("OnUpdate", function(_, elapsed)
    if not ReelDB then return end
    local start = ns.BiteCast()
    local inside, lo, hi, t = false
    if start then
        lo, hi = ns.BiteWindow()
        t = GetTime() - start
        inside = t >= lo and t <= hi
    else
        reeled, nextTick = false, 0
    end
    if inside and not reeled then
        reeled = true
        if ns.BiteCue("reel") then Play("bite-reel.ogg") end
        -- the gaps add up to what's left of the cast: TICK_FIRST / (1 - shrink) = hi - t
        gap = TICK_FIRST
        shrink = math.max(0, 1 - TICK_FIRST / math.max(TICK_FIRST * 2, hi - t))
        nextTick = GetTime() + gap
    end
    if inside and ns.BiteCue("tick") and GetTime() >= nextTick then
        Play("bite-tick.ogg")
        gap = math.max(TICK_MIN, gap * shrink)
        nextTick = GetTime() + gap
    end
    -- the edges build with the ticks: they come up softly as the quiet start ends, then warm on
    -- to full as the cast runs out; after the cast they fade over a second
    local want = 0
    if inside and ns.BiteCue("edges") then
        local share = math.min(1, (t - lo) / math.max(0.5, hi - lo))
        want = EDGE_START * math.min(1, (t - lo) / EDGE_RISE) + (1 - EDGE_START) * share ^ EDGE_CURVE
    end
    glow = want > glow and want or math.max(want, glow - elapsed)
    if glow > 0 and not edges then BuildEdges() end
    if edges then edges:SetAlpha(glow * EDGE_MAX) end
end)

-- /reel bite: the window and the switches. /reel bite bar|edges|reel|tick turns one on or off.
function ns.BiteCommand(arg)
    arg = strtrim(arg or "")
    local s = ReelDB.settings
    if CUES[arg] then
        s[CUES[arg]] = not s[CUES[arg]]
        ns.Print(string.format("Bite window %s: %s", arg, s[CUES[arg]] and "on" or "off"))
        if ns.UpdateBar then ns.UpdateBar() end
        return
    end
    local n = ReelDB.biteWaits and #ReelDB.biteWaits or 0
    ns.Print(string.format("Bite window: from %d seconds after the cast to its end (%d catches timed).", QUIET, n))
    local list = {}
    for _, name in ipairs({ "bar", "edges", "reel", "tick" }) do
        list[#list + 1] = name .. " " .. (ns.BiteCue(name) and "on" or "off")
    end
    ns.Print("  " .. table.concat(list, ", ") .. ".  /reel bite <name> turns one on or off.")
end
