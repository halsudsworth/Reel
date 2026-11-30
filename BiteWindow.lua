-- The bite window: nothing bites in the first QUIET seconds of a cast, then a bite can come any
-- time until the cast runs out. The same every cast (the user's catches timed 2026-11-29/30: none
-- before 6.9 s, the rest spread to the end; learning a window per player was tried and dropped,
-- since the game sets the bite and a moving window made the sound different every cast). Six
-- cues, each switched on the Bite window page in Options (/reel bite opens it).
--
--   bar    the R.E.E.L. bar: a band on the cast countdown from the end of the quiet start to the
--          end of the cast, lit once the countdown is in it (Bar.lua draws it, asking ns.BiteWindow)
--   edges  the screen's edges swell softly with the slow ticks, then hold a steady glow
--   reel   a soft reel roll as the quiet start ends
--   ring   a ring a little above the screen's middle that fills like a clock hand over the cast,
--          slate blue through the quiet start and amber after
--   line   a thin line a little below the screen's middle that grows from its centre out over the
--          cast, slate blue in the middle for the quiet start and amber beyond
--   tick   ticks from then on like a dropped ball's bounces: each gap a set share of the one
--          before, so they pile up faster and faster and run out with the cast

local _, ns = ...

ns.RegisterDefaults({
    biteBar = true, biteEdges = false, biteReel = true, biteTick = true, biteRing = true, biteLine = true,
    biteOn = true, biteRingScale = 100, biteLineScale = 100,
    -- biteRingX, biteRingY, biteLineX, biteLineY: offsets from the screen's middle
})

local QUIET = 6           -- seconds after the cast before anything bites (a catch at 6.9 s, 2026-11-30)
local CAST = 27           -- seconds a cast lasts, when the channel doesn't say
local TICK_FIRST = 1.0   -- seconds to the first tick after the reel roll
local TICK_MIN = 0.04    -- the closest two ticks come
local EDGE_RISE = 0.12    -- seconds a pulse takes to swell
local EDGE_FADE = 0.45    -- seconds a pulse takes to fade
local EDGE_SLOWEST = 0.4  -- the closest two pulses come (under 3 a second); past that the edges hold steady
local EDGE_MAX = 0.45     -- the edges at their brightest (the screen's rim is 0.8 of this)
local SOUNDS = "Interface\\AddOns\\Reel\\Sounds\\"
local CUES = { bar = "biteBar", edges = "biteEdges", reel = "biteReel", tick = "biteTick", ring = "biteRing", line = "biteLine" }
local TEXTURES = "Interface\\AddOns\\Reel\\Textures\\"

local castAt      -- GetTime() of the cast now in the water
local castLength = CAST
local channeling = false

-- The window as seconds after the cast: from the end of the quiet start to the end of the cast.
function ns.BiteWindow()
    return QUIET, castLength
end

function ns.BiteCue(name)
    return ReelDB and ReelDB.settings.biteOn and ReelDB.settings[CUES[name]] and true or false
end

-- The cast now in the water: its start (GetTime), or nil.
function ns.BiteCast() return channeling and castAt or nil end

ns.On("REEL_READY", function()
    -- test: the screen edges off once, so the ring and line are seen on their own
    if not ReelDB.biteEdgesOffOnce then ReelDB.biteEdgesOffOnce = true; ReelDB.settings.biteEdges = false end
end)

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
    Side("TOPLEFT", "TOPRIGHT", nil, size, "VERTICAL", 0, 0.8)
    Side("BOTTOMLEFT", "BOTTOMRIGHT", nil, size, "VERTICAL", 0.8, 0)
    Side("TOPLEFT", "BOTTOMLEFT", size, nil, "HORIZONTAL", 0.8, 0)
    Side("TOPRIGHT", "BOTTOMRIGHT", size, nil, "HORIZONTAL", 0, 0.8)
    edges:SetAlpha(0)
    edges:Show()
end

local function Play(file)
    if PlaySoundFile then pcall(PlaySoundFile, SOUNDS .. file, "SFX") end
end

-- Ring and line: steady marks in the middle of the screen that fill over the whole cast, slate blue
-- through the quiet start (nothing bites yet) and amber from then on, with a notch where the quiet
-- start ends. They sit at fixed places (the addon can't see where the bobber is) and never flash.
local RING_SIZE = 0.1     -- the ring's width, as a share of the screen's height
local RING_UP = 0.07      -- how far above the middle, as a share of the screen's height
local LINE_WIDTH = 0.44   -- the line at full, as a share of the screen's height
local LINE_DOWN = 0.07    -- how far below the middle
local AMBER = { 0.95, 0.70, 0.29 }
local QUIET_COLOR = { 0.45, 0.60, 0.72 }
local marks
local function BuildMarks()
    marks = CreateFrame("Frame", nil, UIParent)
    marks:SetAllPoints(UIParent)
    marks:SetFrameStrata("BACKGROUND")
    marks:SetIgnoreParentAlpha(true)
    marks:EnableMouse(false)
    local h = UIParent:GetHeight()
    -- each mark is dragged into place and sized with the wheel while moving (Move ring and line)
    local function Draggable(f, xKey, yKey, scaleKey)
        f:SetMovable(true)
        f:SetClampedToScreen(true)
        f:RegisterForDrag("LeftButton")
        f:SetScript("OnDragStart", function(self) self:StartMoving() end)
        f:SetScript("OnDragStop", function(self)
            self:StopMovingOrSizing()
            local x, y = self:GetCenter()
            local ux, uy = UIParent:GetCenter()
            ReelDB.settings[xKey], ReelDB.settings[yKey] = x - ux, y - uy
            ns.PlaceBiteRing()
        end)
        -- the mouse wheel over it sizes it, 10% a notch
        f:SetScript("OnMouseWheel", function(_, delta)
            local s = ReelDB.settings
            s[scaleKey] = math.max(40, math.min(300, (s[scaleKey] or 100) + 10 * delta))
            ns.PlaceBiteRing()
        end)
    end
    local ring = CreateFrame("Frame", nil, marks)
    Draggable(ring, "biteRingX", "biteRingY", "biteRingScale")
    ring.track = ring:CreateTexture(nil, "BACKGROUND")
    ring.track:SetAllPoints(); ring.track:SetTexture(TEXTURES .. "bite-ring")
    ring.track:SetVertexColor(0, 0, 0, 0.45)
    -- two sweeps over the whole cast: amber underneath, slate blue on top; the blue one stops where
    -- the quiet start ends, so the blue part stays blue and the amber carries on past it
    local function Sweep(color, level)
        local ok, cd = pcall(CreateFrame, "Cooldown", nil, ring, "CooldownFrameTemplate")
        if not ok or not cd then return nil end
        cd:SetAllPoints()
        cd:SetFrameLevel(ring:GetFrameLevel() + level)
        if cd.SetSwipeTexture then cd:SetSwipeTexture(TEXTURES .. "bite-ring") end
        if cd.SetSwipeColor then cd:SetSwipeColor(color[1], color[2], color[3], 0.95) end
        if cd.SetDrawEdge then cd:SetDrawEdge(false) end
        if cd.SetDrawBling then cd:SetDrawBling(false) end
        if cd.SetHideCountdownNumbers then cd:SetHideCountdownNumbers(true) end
        if cd.SetReverse then cd:SetReverse(true) end
        return cd
    end
    ring.cd = Sweep(AMBER, 1)
    ring.quiet = Sweep(QUIET_COLOR, 2)
    -- the notch where the quiet start ends, on the ring's track (placed each cast)
    ring.top = CreateFrame("Frame", nil, ring)   -- above both sweeps
    ring.top:SetAllPoints(); ring.top:SetFrameLevel(ring:GetFrameLevel() + 3)
    ring.notch = ring.top:CreateTexture(nil, "OVERLAY")
    ring.notch:SetColorTexture(1, 1, 1, 0.8)
    marks.ring = ring
    local line = CreateFrame("Frame", nil, marks)
    Draggable(line, "biteLineX", "biteLineY", "biteLineScale")
    line:SetHitRectInsets(0, 0, -12, -12)   -- easier to grab than its 4 pixels
    line.track = line:CreateTexture(nil, "BACKGROUND")
    line.track:SetAllPoints(); line.track:SetColorTexture(0, 0, 0, 0.35)
    line.fill = line:CreateTexture(nil, "ARTWORK")
    line.fill:SetPoint("CENTER"); line.fill:SetHeight(4)
    line.fill:SetColorTexture(AMBER[1], AMBER[2], AMBER[3], 0.95)
    line.quiet = line:CreateTexture(nil, "OVERLAY")
    line.quiet:SetPoint("CENTER"); line.quiet:SetHeight(4)
    line.quiet:SetColorTexture(QUIET_COLOR[1], QUIET_COLOR[2], QUIET_COLOR[3], 0.95)
    line.notches = {}
    for i = 1, 2 do
        local n = line:CreateTexture(nil, "OVERLAY")
        n:SetSize(2, 12); n:SetColorTexture(1, 1, 1, 0.8)
        line.notches[i] = n
    end
    marks.line = line
    -- while moving: what to do, above the ring, and Done under it
    marks.hint = marks:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    marks.hint:SetPoint("BOTTOM", ring, "TOP", 0, 12)
    marks.hint:SetText(ns.L["Drag the ring and line where you want them. Scroll over one to resize it."])
    marks.done = ns.W.Button(marks, ns.L["Done"], 90, function() ns.MoveBiteMarks(false) end)
    marks.done:SetPoint("TOP", ring, "BOTTOM", 0, -12)
    marks.hint:Hide(); marks.done:Hide()
    marks:SetAlpha(0)
    ns.PlaceBiteRing()
end

-- The ring's size and place from the settings, and its tick where the quiet start ends.
local function PlaceNotch(lo, hi)
    local ring = marks.ring
    local angle = 2 * math.pi * lo / hi
    local radius = ring:GetWidth() * 57 / 128
    ring.notch:ClearAllPoints()
    ring.notch:SetPoint("CENTER", ring, "CENTER", radius * math.sin(angle), radius * math.cos(angle))
    if ring.notch.SetRotation then ring.notch:SetRotation(-angle) end
    local line = marks.line
    local half = line:GetWidth() * lo / hi / 2
    line.notches[1]:ClearAllPoints(); line.notches[1]:SetPoint("CENTER", line, "CENTER", -half, 0)
    line.notches[2]:ClearAllPoints(); line.notches[2]:SetPoint("CENTER", line, "CENTER", half, 0)
end

function ns.PlaceBiteRing()
    if not marks then return end
    local s, ring = ReelDB.settings, marks.ring
    local h = UIParent:GetHeight()
    local size = h * RING_SIZE * (s.biteRingScale or 100) / 100
    ring:SetSize(size, size)
    ring:ClearAllPoints()
    ring:SetPoint("CENTER", UIParent, "CENTER", s.biteRingX or 0, s.biteRingY or h * RING_UP)
    ring.notch:SetSize(2, size * 12 / 128)   -- a thin tick across the ring's band
    local line = marks.line
    line:SetSize(h * LINE_WIDTH * (s.biteLineScale or 100) / 100, 4)
    line:ClearAllPoints()
    line:SetPoint("CENTER", UIParent, "CENTER", s.biteLineX or 0, s.biteLineY or -h * LINE_DOWN)
    PlaceNotch(ns.BiteWindow())
end

local marksCast, marksAlpha, quietStopped = nil, 0, false
local previewing, moving = false, false

-- Moving the ring and line: Options closes so the screen is clear; Done brings the page back.
function ns.MoveBiteMarks(on)
    moving = on
    if on then
        if SettingsPanel and SettingsPanel:IsShown() then HideUIPanel(SettingsPanel) end
    else
        ns.OpenOptions("Bite window")
    end
end
local function UpdateMarks(elapsed, start, lo, hi, t)
    local ringOn, lineOn = ns.BiteCue("ring"), ns.BiteCue("line")
    local live = start and t <= hi
    local unlocked = moving and (ringOn or lineOn)
    if moving and not unlocked then moving = false end
    local want = ((live and (ringOn or lineOn)) or unlocked) and 1 or 0
    if want == 0 and marksAlpha == 0 then return end
    if not marks then BuildMarks() end
    -- moving: the marks stand still, part filled, above other frames, to be dragged into place
    if unlocked and not live then
        if not previewing then
            previewing = true
            marksCast = nil
            marks:SetFrameStrata("HIGH")
            marks.ring:EnableMouse(true); marks.line:EnableMouse(true)
            marks.ring:EnableMouseWheel(true); marks.line:EnableMouseWheel(true)
            marks.hint:Show(); marks.done:Show()
            marks.ring:SetShown(ringOn); marks.line:SetShown(lineOn)
            local lo, hi = ns.BiteWindow()
            local shown = { [marks.ring.cd or 0] = 0.6, [marks.ring.quiet or 0] = lo / hi }
            for cd, share in pairs(shown) do
                if cd ~= 0 then
                    if cd.Resume then cd:Resume() end
                    cd:Show()
                    cd:SetCooldown(GetTime() - hi * share, hi)
                    if cd.Pause then cd:Pause() end
                end
            end
            PlaceNotch(lo, hi)
            local w = marks.line:GetWidth()
            marks.line.fill:SetWidth(w * 0.6); marks.line.quiet:SetWidth(w * lo / hi)
        end
    elseif previewing then
        previewing = false
        marks:SetFrameStrata("BACKGROUND")
        marks.ring:EnableMouse(false); marks.line:EnableMouse(false)
        marks.ring:EnableMouseWheel(false); marks.line:EnableMouseWheel(false)
        marks.hint:Hide(); marks.done:Hide()
    end
    if live then
        local quiet = t < lo
        marks.ring:SetShown(ringOn)
        marks.line:SetShown(lineOn)
        if marksCast ~= start then
            marksCast, quietStopped = start, false
            if marks.ring.cd then
                if marks.ring.cd.Resume then marks.ring.cd:Resume() end
                marks.ring.cd:SetCooldown(start, hi)
            end
            local q = marks.ring.quiet
            if q then
                if q.Resume then q:Resume() end
                q:Show(); q:SetCooldown(start, hi)
            end
            -- the notches where the quiet start ends: clockwise from the top on the ring, either side
            -- of the middle on the line
            PlaceNotch(lo, hi)
        end
        -- the blue sweep stops at the end of the quiet start: set it to exactly that point and pause
        -- it (without Pause in the client, it's hidden and the amber shows the whole way)
        local q = marks.ring.quiet
        if q and not quiet and not quietStopped then
            quietStopped = true
            if q.Pause then
                q:SetCooldown(GetTime() - lo, hi)
                q:Pause()
            else
                q:Hide()
            end
        end
        -- the line keeps both: slate blue in the middle for the quiet start, amber beyond
        local w = marks.line:GetWidth()
        marks.line.fill:SetWidth(math.max(1, w * math.min(1, t / hi)))
        marks.line.quiet:SetWidth(math.max(1, w * math.min(t, lo) / hi))
    end
    -- in over a third of a second, out over a second
    marksAlpha = want > marksAlpha and math.min(1, marksAlpha + elapsed * 3) or math.max(0, marksAlpha - elapsed)
    marks:SetAlpha(marksAlpha)
end

-- Every frame while a cast is in the water: the edges' glow, the reel click and the ticks.
local driver = CreateFrame("Frame")
local reeled, nextTick, glow = false, 0, 0
local gap, shrink = TICK_FIRST, 1
local pulseAt, steadyFrom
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
    local beat = false
    if inside and GetTime() >= nextTick then
        beat = gap >= EDGE_SLOWEST
        if ns.BiteCue("tick") then Play("bite-tick.ogg") end
        gap = math.max(TICK_MIN, gap * shrink)
        nextTick = GetTime() + gap
    end
    -- the edges swell and fade with each tick while the ticks are slow (never more than about 2.5
    -- a second); once the ticks come faster than that the edges stop pulsing and hold a steady
    -- glow that builds to full as the cast runs out
    local now = GetTime()
    if not inside or not ns.BiteCue("edges") then
        pulseAt, steadyFrom = nil, nil
    elseif beat then
        pulseAt = now
    elseif gap < EDGE_SLOWEST and not steadyFrom then
        steadyFrom = t
    end
    local want = 0
    if steadyFrom then
        want = 0.6 + 0.4 * math.min(1, (t - steadyFrom) / math.max(0.5, hi - steadyFrom))
    elseif inside and ns.BiteCue("edges") then
        -- each pulse peaks on its tick: it swells over the EDGE_RISE before and fades after
        if pulseAt then want = math.max(0, 1 - (now - pulseAt) / EDGE_FADE) end
        local ahead = nextTick - now
        if gap >= EDGE_SLOWEST and ahead < EDGE_RISE then want = math.max(want, 1 - ahead / EDGE_RISE) end
    end
    -- toward the steady glow it eases in; after the cast it fades over a second
    if steadyFrom and want > glow then glow = math.min(want, glow + elapsed * 2)
    elseif inside and ns.BiteCue("edges") then glow = want
    else glow = math.max(0, glow - elapsed) end
    if glow > 0 and not edges then BuildEdges() end
    if edges then edges:SetAlpha(glow * EDGE_MAX) end
    UpdateMarks(elapsed, start, lo, hi, t)
end)

-- /reel bite opens the Bite window page in Options.
function ns.BiteCommand()
    ns.OpenOptions("Bite window")
end

-- The Bite window page in Options: one switch for it all, the cues by where they show, then moving,
-- sizing and resetting the ring and line.
ns.RegisterPage({
    name = "Bite window",
    order = 16,
    build = function(panel)
        local s = ReelDB.settings
        local L, W = ns.L, ns.W
        local cues, others = {}, {}

        local function Refresh()
            for _, c in ipairs(others) do c.Refresh() end
            for _, c in ipairs(cues) do c.Refresh(); c:SetActive(s.biteOn) end
        end

        local on = W.Checkbox(panel, L["Show the bite window"],
            function() return s.biteOn end,
            function(v) s.biteOn = v; if ns.UpdateBar then ns.UpdateBar() end; Refresh() end)
        on:SetPoint("TOPLEFT")
        others[#others + 1] = on
        local note = W.Note(panel, string.format(L["No fish bites in the first %d seconds of a cast. After that one can bite any time until the cast runs out."], QUIET), ns.CONTENT_WIDTH - 30)
        note:SetPoint("TOPLEFT", on, "BOTTOMLEFT", 26, 0)

        local above, aboveX = note, -26
        local function Head(text)
            local h = W.Text(panel, 13, W.C.amber2)
            h:SetText(text)
            h:SetPoint("TOPLEFT", above, "BOTTOMLEFT", aboveX, -16)
            above, aboveX = h, 0
        end
        local function Cue(name, text)
            local cb = W.Checkbox(panel, text,
                function() return s[CUES[name]] end,
                function(v) s[CUES[name]] = v; if ns.UpdateBar then ns.UpdateBar() end end)
            cb:SetPoint("TOPLEFT", above, "BOTTOMLEFT", aboveX, -4)
            cues[#cues + 1] = cb
            above, aboveX = cb, 0
        end
        Head(L["On screen"])
        Cue("ring", L["Ring"])
        Cue("line", L["Line"])
        local colours = W.Note(panel, L["Blue while nothing can bite yet, amber once a fish can."], ns.CONTENT_WIDTH - 30)
        colours:SetPoint("TOPLEFT", above, "BOTTOMLEFT", 26, 0)
        above, aboveX = colours, -26
        Cue("edges", L["Glow at the screen's edges"])
        Head(L["Sounds"])
        Cue("reel", L["Reel click when bites can start"])
        Cue("tick", L["Ticks that speed up until the cast ends"])
        Head(L["Fishing bar"])
        Cue("bar", L["Band on the cast countdown"])

        local move = W.Button(panel, L["Move ring and line"], 150, function() ns.MoveBiteMarks(true) end)
        move:SetPoint("TOPLEFT", above, "BOTTOMLEFT", 0, -20)
        local reset = W.Button(panel, L["Reset ring and line"], 150, function()
            s.biteRingX, s.biteRingY, s.biteRingScale = nil, nil, 100
            s.biteLineX, s.biteLineY, s.biteLineScale = nil, nil, 100
            ns.PlaceBiteRing()
            Refresh()
        end)
        reset:SetPoint("TOPLEFT", move, "BOTTOMLEFT", 0, -8)
        local ringSize = W.Slider(panel, L["Ring size"], 40, 300, 10, "%",
            function() return s.biteRingScale or 100 end,
            function(v) s.biteRingScale = v; ns.PlaceBiteRing() end)
        local lineSize = W.Slider(panel, L["Line size"], 40, 300, 10, "%",
            function() return s.biteLineScale or 100 end,
            function(v) s.biteLineScale = v; ns.PlaceBiteRing() end)
        ringSize:SetPoint("TOPLEFT", reset, "BOTTOMLEFT", W.Room(80, ringSize, lineSize), -18)
        lineSize:SetPoint("TOPLEFT", ringSize, "BOTTOMLEFT", 0, -22)
        others[#others + 1] = ringSize
        others[#others + 1] = lineSize

        return Refresh
    end,
})
