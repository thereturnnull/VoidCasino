-- ============================================================================
-- VoidCasino - Core/Dice.lua
-- Shared Pure-Texture Pip Dice UI, Roll Animator & Street Craps Rule Helpers
-- ============================================================================

local ADDON_NAME, ns = ...
local COLORS = ns.COLORS

local Dice = {}
ns.Dice = Dice

local CFG = {
    ROLL_STEP_SEC = 0.06,
    JITTER_PX     = 3,
    POINTS        = { 4, 5, 6, 8, 9, 10 },
    PASS_ODDS = {
        [4]  = { 2, 1, "2:1" },
        [5]  = { 3, 2, "3:2" },
        [6]  = { 6, 5, "6:5" },
        [8]  = { 6, 5, "6:5" },
        [9]  = { 3, 2, "3:2" },
        [10] = { 2, 1, "2:1" },
    },
    LAY_ODDS = {
        [4]  = { 1, 2, "1:2" },
        [5]  = { 2, 3, "2:3" },
        [6]  = { 5, 6, "5:6" },
        [8]  = { 5, 6, "5:6" },
        [9]  = { 2, 3, "2:3" },
        [10] = { 1, 2, "1:2" },
    },
    PIP_COORDS = {
        TL = { -1,  1 },
        TR = {  1,  1 },
        ML = { -1,  0 },
        MC = {  0,  0 },
        MR = {  1,  0 },
        BL = { -1, -1 },
        BR = {  1, -1 },
    },
    PIP_ORDER = { "TL", "TR", "ML", "MC", "MR", "BL", "BR" },
    PIP_MAP = {
        [1] = { MC = true },
        [2] = { TL = true, BR = true },
        [3] = { TL = true, MC = true, BR = true },
        [4] = { TL = true, TR = true, BL = true, BR = true },
        [5] = { TL = true, TR = true, MC = true, BL = true, BR = true },
        [6] = { TL = true, TR = true, ML = true, MR = true, BL = true, BR = true },
    },
    HIGHLIGHT_STYLES = {
        NONE  = { face = { 0.11, 0.10, 0.15, 1.00 }, border = COLORS.purpleBright, pip = COLORS.textLight },
        WIN   = { face = COLORS.winGreenDim,           border = COLORS.winGreen,     pip = { 1.00, 1.00, 1.00, 1.00 } },
        LOSS  = { face = COLORS.crashRedDim,           border = COLORS.crashRed,     pip = { 1.00, 0.85, 0.88, 1.00 } },
        POINT = { face = COLORS.purpleDim,             border = COLORS.gold,         pip = COLORS.gold },
        PUSH  = { face = COLORS.goldDim,               border = COLORS.gold,         pip = COLORS.textLight },
    },
}

Dice.POINTS    = CFG.POINTS
Dice.PASS_ODDS = CFG.PASS_ODDS
Dice.LAY_ODDS  = CFG.LAY_ODDS

-- ============================================================================
-- Street Craps Rules & Payout Helpers
-- ============================================================================
function Dice.EvaluateStreetRoll(point, total)
    local t = tonumber(total) or 0
    if not point then
        if t == 7 or t == 11 then
            return "NATURAL"
        elseif t == 2 or t == 3 then
            return "CRAPS"
        elseif t == 12 then
            return "BAR12"
        elseif t == 4 or t == 5 or t == 6 or t == 8 or t == 9 or t == 10 then
            return "POINT_SET"
        end
        return "NEUTRAL"
    end

    if t == point then
        return "POINT_MADE"
    elseif t == 7 then
        return "SEVEN_OUT"
    end
    return "NEUTRAL"
end

function Dice.GetRollCallout(d1, d2)
    local a = tonumber(d1) or 1
    local b = tonumber(d2) or 1
    local total = a + b
    local hard = (a == b)
    if total == 2 then return "Snake Eyes" end
    if total == 3 then return "Ace Deuce" end
    if total == 4 then return hard and "Hard Four" or "Easy Four" end
    if total == 5 then return "Fever Five" end
    if total == 6 then return hard and "Hard Six" or "Easy Six" end
    if total == 7 then return "Seven" end
    if total == 8 then return hard and "Hard Eight" or "Easy Eight" end
    if total == 9 then return "Nina Nine" end
    if total == 10 then return hard and "Hard Ten" or "Easy Ten" end
    if total == 11 then return "Yo-Eleven" end
    if total == 12 then return "Boxcars" end
    return tostring(total)
end

function Dice.GetOddsSpec(side, point)
    if not point then return nil end
    if side == "DONTPASS" then
        return CFG.LAY_ODDS[point]
    end
    return CFG.PASS_ODDS[point]
end

-- ============================================================================
-- Pure-Texture Pip Die & Paired Roll Animator
-- ============================================================================
function Dice.CreateDieFrame(parent, size)
    local sz = size or 72
    local holder = CreateFrame("Frame", nil, parent)
    holder:SetSize(sz, sz)

    local face = CreateFrame("Frame", nil, holder)
    face:SetSize(sz, sz)
    face:SetPoint("CENTER", 0, 0)
    ns.StyleBox(face, CFG.HIGHLIGHT_STYLES.NONE.face, CFG.HIGHLIGHT_STYLES.NONE.border)

    local inner = CreateFrame("Frame", nil, face)
    inner:SetPoint("TOPLEFT", 4, -4)
    inner:SetPoint("BOTTOMRIGHT", -4, 4)
    ns.StyleBox(inner, { 0.07, 0.07, 0.10, 0.85 }, COLORS.border)

    local pipSize = math.max(6, math.floor(sz * 0.16))
    local offset = math.floor(sz * 0.24)
    local pips = {}

    for _, key in ipairs(CFG.PIP_ORDER) do
        local coord = CFG.PIP_COORDS[key]
        local pip = inner:CreateTexture(nil, "OVERLAY")
        pip:SetSize(pipSize, pipSize)
        pip:SetPoint("CENTER", inner, "CENTER", coord[1] * offset, coord[2] * offset)
        pip:SetColorTexture(unpack(CFG.HIGHLIGHT_STYLES.NONE.pip))
        pip:Hide()
        pips[key] = pip
    end

    local currentVal = 1
    local currentHL = "NONE"

    function holder:SetValue(val)
        local v = math.floor(tonumber(val) or 1)
        if v < 1 then v = 1 elseif v > 6 then v = 6 end
        currentVal = v
        local active = CFG.PIP_MAP[v]
        for key, tex in pairs(pips) do
            if active[key] then
                tex:Show()
            else
                tex:Hide()
            end
        end
    end

    function holder:GetValue()
        return currentVal
    end

    function holder:SetHighlight(mode)
        local st = CFG.HIGHLIGHT_STYLES[mode] or CFG.HIGHLIGHT_STYLES.NONE
        currentHL = mode or "NONE"
        ns.StyleBox(face, st.face, st.border)
        for _, tex in pairs(pips) do
            tex:SetColorTexture(unpack(st.pip))
        end
    end

    function holder:GetHighlight()
        return currentHL
    end

    function holder:SetJitter(dx, dy)
        face:ClearAllPoints()
        face:SetPoint("CENTER", holder, "CENTER", dx or 0, dy or 0)
    end

    holder:SetValue(1)
    holder:SetHighlight("NONE")
    return holder
end

function Dice.CreateDicePair(parent, size, gap)
    local sz = size or 72
    local g = gap or 22
    local container = CreateFrame("Frame", nil, parent)
    container:SetSize((sz * 2) + g, sz)

    local d1 = Dice.CreateDieFrame(container, sz)
    d1:SetPoint("LEFT", container, "LEFT", 0, 0)

    local d2 = Dice.CreateDieFrame(container, sz)
    d2:SetPoint("RIGHT", container, "RIGHT", 0, 0)

    container.d1 = d1
    container.d2 = d2

    local anim = {
        rolling   = false,
        elapsed   = 0,
        stepAccum = 0,
        duration  = 0.60,
        targetD1  = 3,
        targetD2  = 4,
        onDone    = nil,
    }

    local function SnapAndFinish(fireCallback)
        local cb = anim.onDone
        anim.rolling = false
        anim.onDone = nil
        d1:SetJitter(0, 0)
        d2:SetJitter(0, 0)
        d1:SetValue(anim.targetD1)
        d2:SetValue(anim.targetD2)
        if fireCallback and cb then
            cb()
        end
    end

    local function RandomFace()
        return math.floor(ns.NextRandomFloat() * 6) + 1
    end

    local function RandomJitter()
        return math.floor((ns.NextRandomFloat() * 2 - 1) * CFG.JITTER_PX + 0.5)
    end

    container:SetScript("OnUpdate", function(_, dt)
        if not anim.rolling then return end
        anim.elapsed = anim.elapsed + dt
        anim.stepAccum = anim.stepAccum + dt

        if anim.elapsed >= anim.duration then
            SnapAndFinish(true)
            return
        end

        if anim.stepAccum >= CFG.ROLL_STEP_SEC then
            anim.stepAccum = 0
            d1:SetValue(RandomFace())
            d2:SetValue(RandomFace())
            d1:SetJitter(RandomJitter(), RandomJitter())
            d2:SetJitter(RandomJitter(), RandomJitter())
        end
    end)

    function container:SetValues(v1, v2)
        anim.rolling = false
        anim.onDone = nil
        d1:SetJitter(0, 0)
        d2:SetJitter(0, 0)
        d1:SetValue(v1)
        d2:SetValue(v2)
    end

    function container:SetHighlight(mode)
        d1:SetHighlight(mode)
        d2:SetHighlight(mode)
    end

    function container:IsRolling()
        return anim.rolling
    end

    function container:RollTo(finalD1, finalD2, duration, onComplete)
        anim.targetD1 = finalD1
        anim.targetD2 = finalD2
        anim.onDone = onComplete

        local dur = tonumber(duration) or 0.60
        if dur <= 0 then
            SnapAndFinish(true)
            return
        end

        anim.duration = dur
        anim.elapsed = 0
        anim.stepAccum = CFG.ROLL_STEP_SEC
        anim.rolling = true
    end

    function container:FinishImmediately()
        if anim.rolling then
            SnapAndFinish(true)
        end
    end

    function container:CancelAnimation()
        anim.rolling = false
        anim.onDone = nil
        d1:SetJitter(0, 0)
        d2:SetJitter(0, 0)
    end

    return container
end
