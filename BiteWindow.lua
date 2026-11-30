-- The bite window: how long after a cast your fish usually bite, learned from your own catches,
-- and four quiet cues for it, each on its own switch (/reel bite). A test build (2026-11-29):
-- the switches are slash commands only, and the words are English only, until it's decided
-- which cues stay.
--
-- What's measured is the cast to the loot, so your own reaction time is in it. Only casts that
-- caught something count. Until ten catches are in, the window is a rough guess (GUESS).
--
--   bar    the R.E.E.L. bar: a band on the cast countdown where your bites usually come,
--          lit while the countdown is in it (Bar.lua draws it, asking ns.BiteWindow)
--   edges  the screen's edges warm a little while a bite is likely
--   reel   a soft reel click as the window opens
--   tick   a quiet tick through the window, quicker towards its end

local _, ns = ...

ns.RegisterDefaults({
    biteBar = true, biteEdges = true, biteReel = true, biteTick = true,
})

local KEEP = 100          -- waits remembered
local LEARNED = 10        -- waits needed before the window is your own
local GUESS = { 3, 12 }   -- seconds, a rough start (not measured)
local SOUNDS = "Interface\\AddOns\\Reel\\Sounds\\"
local CUES = { bar = "biteBar", edges = "biteEdges", reel = "biteReel", tick = "biteTick" }

local castAt      -- GetTime() of the cast now in the water
local channeling = false

-- The window as seconds after the cast (from, to), and whether it's learned: the middle 60% of
-- the remembered waits.
function ns.BiteWindow()
    local waits = ReelDB and ReelDB.biteWaits
    if not waits or #waits < LEARNED then return GUESS[1], GUESS[2], false end
    local sorted = {}
    for i, w in ipairs(waits) do sorted[i] = w end
    table.sort(sorted)
    local function at(p) return sorted[math.max(1, math.min(#sorted, math.floor(#sorted * p + 0.5)))] end
    return at(0.2), at(0.8), true
end

function ns.BiteCue(name)
    return ReelDB and ReelDB.settings[CUES[name]] and true or false
end

-- The cast now in the water: its start (GetTime), or nil.
function ns.BiteCast() return channeling and castAt or nil end

ns.On("REEL_CAST", function()
    castAt = GetTime()
    channeling = true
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
        nextTick = GetTime() + 0.9
    end
    if inside and ns.BiteCue("tick") and GetTime() >= nextTick then
        Play("bite-tick.ogg")
        local share = (t - lo) / math.max(0.5, hi - lo)
        nextTick = GetTime() + (1.1 - 0.7 * math.min(1, share))
    end
    -- the edges fade in over half a second and out over a second
    local want = (inside and ns.BiteCue("edges")) and 1 or 0
    glow = want > glow and math.min(want, glow + elapsed * 2) or math.max(want, glow - elapsed)
    if glow > 0 and not edges then BuildEdges() end
    if edges then edges:SetAlpha(glow * 0.35) end
end)

-- /reel bite: the window and the switches. /reel bite bar|edges|reel|tick turns one on or off;
-- /reel bite reset forgets the waits.
function ns.BiteCommand(arg)
    arg = strtrim(arg or "")
    local s = ReelDB.settings
    if CUES[arg] then
        s[CUES[arg]] = not s[CUES[arg]]
        ns.Print(string.format("Bite window %s: %s", arg, s[CUES[arg]] and "on" or "off"))
        if ns.UpdateBar then ns.UpdateBar() end
        return
    elseif arg == "reset" then
        ReelDB.biteWaits = {}
        ns.Print("Bite window: waits forgotten, back to the rough guess.")
        return
    end
    local lo, hi, learned = ns.BiteWindow()
    local n = ReelDB.biteWaits and #ReelDB.biteWaits or 0
    ns.Print(string.format("Bite window: %.1f to %.1f seconds after the cast (%s, %d catches timed).",
        lo, hi, learned and "yours" or "a rough guess until 10", n))
    local list = {}
    for _, name in ipairs({ "bar", "edges", "reel", "tick" }) do
        list[#list + 1] = name .. " " .. (ns.BiteCue(name) and "on" or "off")
    end
    ns.Print("  " .. table.concat(list, ", ") .. ".  /reel bite <name> turns one on or off; /reel bite reset forgets the waits.")
end
