-- ============================================================================
-- VoidCasino - PvP/Craps.lua
-- 1v1 Best-of-3 Alternating Shooter vs. Fader Street Craps (Bar 12 Push)
-- ============================================================================

local ADDON_NAME, ns = ...
local COLORS = ns.COLORS
local Dice   = ns.Dice

local PvPCraps = {
    id            = "CRAPS",
    label         = "Street Craps",
    tag           = "Craps",
    isPlaceholder = false,
    rulesSummary  = "1v1 Best-of-3 alternating Shooter (Pass) vs. Fader (Don't Pass); Bar 12 Push.",
}

local CFG = {
    WIN_SCORE        = 2,
    ROLL_DURATION    = 0.60,
    ROUND_PAUSE_SEC  = 1.60,
    SETTLE_DELAY_SEC = 1.00,
    TURN_LIMIT_SEC   = 30.0,
    PEER_GRACE_SEC   = 33.0,
    POINTS           = { 4, 5, 6, 8, 9, 10 },
}

local ST = {
    matchId       = nil,
    phase         = "IDLE", -- "IDLE", "WAIT_ROLL", "ANIMATING", "ROUND_PAUSE", "SETTLING"
    roundNum      = 1,
    myScore       = 0,
    oppScore      = 0,
    hostIsShooter = true,
    point         = nil,
    rollIndex     = 0,
    turnStartAt   = 0,
    pauseUntil    = 0,
    settleAt      = 0,
    settled       = false,
    lastD1        = 3,
    lastD2        = 4,
    calloutText   = "|cffd8b4feSTREET CRAPS — READY|r",
    statusText    = "|cff888899Waiting for match start...|r",
    feed          = {},
}

local UI = {
    shell       = nil,
    idleBox     = nil,
    activeBox   = nil,
    myNameRole  = nil,
    myScoreLbl  = nil,
    roundLbl    = nil,
    oppScoreLbl = nil,
    oppNameRole = nil,
    pointBoxes  = {},
    dicePair    = nil,
    timerText   = nil,
    calloutLbl  = nil,
    statusLbl   = nil,
    rollBtn     = nil,
    turnHintLbl = nil,
    feedText    = nil,
    tickerFrame = nil,
}

-- ============================================================================
-- Helpers
-- ============================================================================
local function IsMyShooterTurn(match)
    if not match then return false end
    return (match.isHost and ST.hostIsShooter) or ((not match.isHost) and (not ST.hostIsShooter))
end

local function AppendFeed(line)
    table.insert(ST.feed, 1, line)
    while #ST.feed > 3 do
        table.remove(ST.feed)
    end
    if UI.feedText then
        UI.feedText:SetText(table.concat(ST.feed, "\n"))
    end
end

local function AdvanceToNextRound(match)
    ST.roundNum = ST.roundNum + 1
    ST.hostIsShooter = not ST.hostIsShooter
    ST.point = nil
    ST.phase = "WAIT_ROLL"
    ST.turnStartAt = GetTime()
    if UI.dicePair then
        UI.dicePair:SetHighlight("NONE")
    end
    local iAmShooter = IsMyShooterTurn(match)
    ST.calloutText = string.format("|cffd8b4feROUND %d — COME-OUT ROLL|r", ST.roundNum)
    if iAmShooter then
        ST.statusText = "|cff42d98fYour turn as Shooter (Pass Line) — click Roll Dice.|r"
    else
        ST.statusText = string.format("|cfff5c747You are Fader (Don't Pass) — waiting on %s to roll.|r", match and match.peerDisplay or "Opponent")
    end
    PvPCraps:Refresh()
end

-- ============================================================================
-- Deterministic Roll Execution & Settlement
-- ============================================================================
local function ResolveLandedRoll(match, d1, d2, wasAuto)
    local active = ns.PvP:GetActiveMatch()
    if not active or active.matchId ~= match.matchId or ST.settled then
        return
    end

    local total = d1 + d2
    local callout = Dice.GetRollCallout(d1, d2)
    local ev = Dice.EvaluateStreetRoll(ST.point, total)
    local iAmShooter = IsMyShooterTurn(match)
    local rollerName = iAmShooter and "You" or match.peerDisplay
    local autoTag = wasAuto and " [Auto]" or ""

    local roundWinner = nil -- "SHOOTER" or "FADER"
    if not ST.point then
        if ev == "NATURAL" then
            roundWinner = "SHOOTER"
        elseif ev == "CRAPS" then
            roundWinner = "FADER"
        elseif ev == "BAR12" then
            UI.dicePair:SetHighlight("PUSH")
            ST.calloutText = string.format("|cfff5c747%d — BOXCARS • BAR 12 PUSH|r", total)
            ST.statusText = string.format("|cfff5c747Bar 12 Push%s! Shooter rolls Come-Out again.|r", autoTag)
            AppendFeed(string.format("|cfff5c747[R%d]|r %s rolled 12%s — Bar 12 Push (re-roll)", ST.roundNum, rollerName, autoTag))
            ST.phase = "WAIT_ROLL"
            ST.turnStartAt = GetTime()
            PvPCraps:Refresh()
            return
        elseif ev == "POINT_SET" then
            ST.point = total
            UI.dicePair:SetHighlight("POINT")
            ST.calloutText = string.format("|cfff5c747%d — %s • POINT SET|r", total, string.upper(callout))
            ST.statusText = string.format("|cffd8b4fePoint is %d!|r Shooter needs %d; Fader needs 7.", total, total)
            AppendFeed(string.format("|cffd8b4fe[R%d]|r %s rolled %d%s — Point %d ON", ST.roundNum, rollerName, total, autoTag, total))
            ST.phase = "WAIT_ROLL"
            ST.turnStartAt = GetTime()
            PvPCraps:Refresh()
            return
        end
    else
        if ev == "POINT_MADE" then
            roundWinner = "SHOOTER"
        elseif ev == "SEVEN_OUT" then
            roundWinner = "FADER"
        else
            UI.dicePair:SetHighlight("NONE")
            ST.calloutText = string.format("|cffffffff%d|r — %s", total, string.upper(callout))
            ST.statusText = string.format("|cff888899Rolled %d%s — Point %d remains ON.|r", total, autoTag, ST.point)
            AppendFeed(string.format("|cff888899[R%d]|r %s rolled %d%s (Point %d)", ST.roundNum, rollerName, total, autoTag, ST.point))
            ST.phase = "WAIT_ROLL"
            ST.turnStartAt = GetTime()
            PvPCraps:Refresh()
            return
        end
    end

    -- A round was decided (SHOOTER or FADER won)
    local iWonRound = (roundWinner == "SHOOTER" and iAmShooter) or (roundWinner == "FADER" and not iAmShooter)
    if iWonRound then
        ST.myScore = ST.myScore + 1
        UI.dicePair:SetHighlight("WIN")
    else
        ST.oppScore = ST.oppScore + 1
        UI.dicePair:SetHighlight("LOSS")
    end

    local winVerb = (ev == "NATURAL" and "Natural")
        or (ev == "CRAPS" and "Craps")
        or (ev == "POINT_MADE" and ("Point " .. tostring(ST.point) .. " Made"))
        or "Seven Out"
    local winnerLabel = iWonRound and "You win Round" or (match.peerDisplay .. " wins Round")
    local hlCol = iWonRound and "|cff42d98f" or "|cffe63946"

    ST.calloutText = string.format("%s%d — %s • %s!|r", hlCol, total, string.upper(callout), string.upper(winVerb))
    ST.statusText = string.format("%s%s %d!|r Score: %d - %d", hlCol, winnerLabel, ST.roundNum, ST.myScore, ST.oppScore)
    AppendFeed(string.format("%s[R%d]|r %s rolled %d%s (%s) — %s %d",
        hlCol, ST.roundNum, rollerName, total, autoTag, winVerb, winnerLabel, ST.roundNum))

    if ST.myScore >= CFG.WIN_SCORE or ST.oppScore >= CFG.WIN_SCORE then
        ST.phase = "SETTLING"
        ST.settleAt = GetTime() + CFG.SETTLE_DELAY_SEC
    else
        ST.phase = "ROUND_PAUSE"
        ST.pauseUntil = GetTime() + CFG.ROUND_PAUSE_SEC
    end
    PvPCraps:Refresh()
end

local function PerformDeterministicRoll(match, idx, wasAuto)
    ST.rollIndex = idx
    local d1 = match.rng:Roll(6)
    local d2 = match.rng:Roll(6)
    ST.lastD1 = d1
    ST.lastD2 = d2
    ST.phase = "ANIMATING"
    ST.calloutText = "|cffd8b4feROLLING THE BONES...|r"
    ST.statusText = wasAuto and "|cfff5c747Turn timer expired — auto-rolling...|r" or "|cff888899Dice in flight...|r"
    if UI.dicePair then
        UI.dicePair:SetHighlight("NONE")
        UI.dicePair:RollTo(d1, d2, CFG.ROLL_DURATION, function()
            ResolveLandedRoll(match, d1, d2, wasAuto)
        end)
    else
        ResolveLandedRoll(match, d1, d2, wasAuto)
    end
    PvPCraps:Refresh()
end

local function TriggerLocalRoll(wasAuto)
    local match = ns.PvP:GetActiveMatch()
    if not match or match.modeId ~= PvPCraps.id or match.phase ~= "ACTIVE" then return end
    if ST.phase ~= "WAIT_ROLL" or not IsMyShooterTurn(match) then return end

    local nextIdx = ST.rollIndex + 1
    ns.PvP:SendAction(wasAuto and "AUTO_ROLL" or "ROLL", tostring(nextIdx))
    PerformDeterministicRoll(match, nextIdx, wasAuto)
end

-- ============================================================================
-- PvP Module Contract
-- ============================================================================
function PvPCraps:OnMatchStart(match)
    ST.matchId = match.matchId
    ST.roundNum = 1
    ST.myScore = 0
    ST.oppScore = 0
    ST.point = nil
    ST.rollIndex = 0
    ST.settled = false
    ST.feed = {}
    ST.lastD1 = 3
    ST.lastD2 = 4

    -- Consume strictly 1 shared Commit-Reveal RNG call for Round 1 Shooter
    ST.hostIsShooter = (match.rng:Roll(2) == 1)
    ST.phase = "WAIT_ROLL"
    ST.turnStartAt = GetTime()

    if UI.dicePair then
        UI.dicePair:SetValues(ST.lastD1, ST.lastD2)
        UI.dicePair:SetHighlight("NONE")
    end

    local iStart = IsMyShooterTurn(match)
    ST.calloutText = "|cffd8b4feROUND 1 — COME-OUT ROLL|r"
    if iStart then
        ST.statusText = "|cff42d98fCoin flip won! You shoot first (Pass Line).|r"
        AppendFeed("|cff42d98f[Start]|r Commit-Reveal flip: You shoot Round 1 (Pass).")
    else
        ST.statusText = string.format("|cfff5c747%s shoots first — you fade (Don't Pass).|r", match.peerDisplay)
        AppendFeed(string.format("|cfff5c747[Start]|r Commit-Reveal flip: %s shoots Round 1.", match.peerDisplay))
    end
    self:Refresh()
end

function PvPCraps:OnAction(match, actionType, payload)
    if not match or match.matchId ~= ST.matchId then return end
    if actionType == "ROLL" or actionType == "AUTO_ROLL" then
        local idx = tonumber(payload)
        if not idx or idx ~= (ST.rollIndex + 1) then return end
        if ST.phase == "ROUND_PAUSE" then
            AdvanceToNextRound(match)
        end
        if ST.phase ~= "WAIT_ROLL" then return end
        PerformDeterministicRoll(match, idx, actionType == "AUTO_ROLL")
    end
end

function PvPCraps:OnMatchEnd()
    if UI.dicePair then
        UI.dicePair:CancelAnimation()
    end
    ST.phase = "IDLE"
    ST.matchId = nil
    ST.point = nil
    ST.settled = true
    self:Refresh()
end

function PvPCraps:Refresh()
    if not UI.shell then return end
    UI.shell:Refresh()

    local m = ns.PvP:GetActiveMatch()
    local isLive = m and m.modeId == self.id and m.phase == "ACTIVE"
    if not isLive then
        UI.activeBox:Hide()
        UI.idleBox:Show()
        return
    end

    UI.idleBox:Hide()
    UI.activeBox:Show()

    local iAmShooter = IsMyShooterTurn(m)
    local myRoleStr = iAmShooter and "|cff9d4eddSHOOTER (Pass)|r" or "|cfff5c747FADER (Don't)|r"
    local oppRoleStr = iAmShooter and "|cfff5c747FADER (Don't)|r" or "|cff9d4eddSHOOTER (Pass)|r"

    UI.myNameRole:SetText(string.format("|cffffffffYou|r  %s", myRoleStr))
    UI.myScoreLbl:SetText(string.format("|cffd8b4fe%d|r", ST.myScore))
    UI.roundLbl:SetText(string.format("|cffffffffROUND %d|r |cff888899• First to %d|r", ST.roundNum, CFG.WIN_SCORE))
    UI.oppScoreLbl:SetText(string.format("|cffd8b4fe%d|r", ST.oppScore))
    UI.oppNameRole:SetText(string.format("%s  |cffffffff%s|r", oppRoleStr, m.peerDisplay))

    for _, p in ipairs(CFG.POINTS) do
        local box = UI.pointBoxes[p]
        if box then
            if ST.point == p then
                ns.StyleBox(box, COLORS.goldDim, COLORS.gold)
                box.num:SetTextColor(unpack(COLORS.gold))
                box.tag:SetText("|cfff5c747ON|r")
            else
                ns.StyleBox(box, COLORS.bgInput, COLORS.border)
                box.num:SetTextColor(unpack(COLORS.textMuted))
                box.tag:SetText("")
            end
        end
    end

    UI.calloutLbl:SetText(ST.calloutText)
    UI.statusLbl:SetText(ST.statusText)

    local canRoll = (ST.phase == "WAIT_ROLL" and iAmShooter)
    ns.SetButtonEnabled(UI.rollBtn, canRoll)
    if ST.phase == "ANIMATING" then
        UI.rollBtn.label:SetText("Rolling...")
        UI.turnHintLbl:SetText("|cff888899Dice rolling...|r")
    elseif ST.phase == "ROUND_PAUSE" then
        UI.rollBtn.label:SetText("Swapping Roles...")
        UI.turnHintLbl:SetText("|cfff5c747Next round starting...|r")
    elseif ST.phase == "SETTLING" then
        UI.rollBtn.label:SetText("Match Complete")
        UI.turnHintLbl:SetText("|cff42d98fSettling pot...|r")
    elseif iAmShooter then
        UI.rollBtn.label:SetText(ST.point and ("Roll for " .. ST.point) or "Roll Come-Out")
        UI.turnHintLbl:SetText("|cff42d98fYour roll (Pass rules)|r")
    else
        UI.rollBtn.label:SetText("Opponent's Roll")
        UI.turnHintLbl:SetText("|cfff5c747Root for 7 (or 2/3 Come-Out)|r")
    end

    if ST.phase == "WAIT_ROLL" then
        local rem = math.max(0, math.ceil(CFG.TURN_LIMIT_SEC - (GetTime() - ST.turnStartAt)))
        local col = (rem <= 8) and "|cffe63946" or "|cfff5c747"
        UI.timerText:SetText(string.format("%s%ds|r", col, rem))
    else
        UI.timerText:SetText("")
    end

    if UI.feedText then
        UI.feedText:SetText(#ST.feed > 0 and table.concat(ST.feed, "\n") or "|cff888899Match log ready...|r")
    end
end

function PvPCraps:GetRulesSummary()
    local bestOf = (CFG.WIN_SCORE * 2) - 1
    return string.format("1v1 Best-of-%d alternating Shooter (Pass) vs. Fader (Don't Pass); Bar 12 Push • %ds auto-roll.",
        bestOf, math.floor(CFG.TURN_LIMIT_SEC))
end

function PvPCraps:GetRules()
    local bestOf = (CFG.WIN_SCORE * 2) - 1
    local liveRows = nil
    local m = ns.PvP:GetActiveMatch()
    if m and m.modeId == self.id and m.phase == "ACTIVE" and ST.phase ~= "IDLE" then
        local role = IsMyShooterTurn(m) and "Shooter (Pass)" or "Fader (Don't Pass)"
        local ptText = ST.point and ("Point " .. tostring(ST.point)) or "Come-Out"
        liveRows = {
            { label = "Active Match", value = string.format("R%d (%d–%d) • %s • %s", ST.roundNum, ST.myScore, ST.oppScore, role, ptText) },
        }
    end
    return {
        title    = "STREET CRAPS PVP",
        subtitle = string.format("1v1 Best-of-%d • Alternating Shooter vs. Fader", bestOf),
        howTo    = {
            "Commit-Reveal RNG picks the Round 1 Shooter; roles swap after every round.",
            "Shooter rolls under Pass rules; Fader wins on Don't Pass outcomes.",
            string.format("First to %d round wins takes the 2x escrow pot.", CFG.WIN_SCORE),
        },
        rules    = {
            { label = "Format",          value = string.format("Best-of-%d (first to %d wins)", bestOf, CFG.WIN_SCORE) },
            { label = "Shooter (Pass)",  value = "Come-Out 7/11 or hit the Point" },
            { label = "Fader (Don't)",   value = "Come-Out 2/3 or Seven Out" },
            { label = "Bar 12 Rule",     value = "Come-Out 12 pushes & re-rolls" },
            { label = "Turn Timer",      value = string.format("%ds auto-roll keeps duels moving", math.floor(CFG.TURN_LIMIT_SEC)) },
        },
        live     = liveRows,
    }
end

function PvPCraps:OnShow()
    self:Refresh()
end

function PvPCraps:OnHide()
    if ST.phase == "SETTLING" and not ST.settled then
        local m = ns.PvP:GetActiveMatch()
        if m and m.modeId == self.id then
            ST.settled = true
            ns.PvP:ConcludeMatch(ST.myScore > ST.oppScore, false, string.format("Street Craps %d-%d", ST.myScore, ST.oppScore))
        end
    end
end

-- ============================================================================
-- Frame & Ticker Construction
-- ============================================================================
function PvPCraps:Build(parent)
    local shell = ns.PvP:BuildMatchShell(parent, self)
    UI.shell = shell

    local idleBox = ns.CreatePlaceholderView(
        shell.body,
        "STREET CRAPS PVP",
        "|cffd8b4fe1v1 Best-of-3 Alternating Shooter vs. Fader|r",
        {
            "Commit-Reveal RNG picks Round 1 Shooter; roles swap after every round.",
            "Shooter plays Pass Line (7/11 or Point); Fader plays Don't Pass (2/3 or 7-Out; Bar 12 Push).",
            "First to 2 round wins takes the full 2x escrow pot. 30s auto-roll keeps play moving.",
        }
    )
    idleBox:Show()
    UI.idleBox = idleBox

    local activeBox = CreateFrame("Frame", nil, shell.body)
    activeBox:SetAllPoints()
    activeBox:Hide()
    UI.activeBox = activeBox

    -- 1. Top Scoreboard Strip
    local scoreBar = CreateFrame("Frame", nil, activeBox)
    scoreBar:SetPoint("TOPLEFT", 8, -6)
    scoreBar:SetPoint("TOPRIGHT", -8, -6)
    scoreBar:SetHeight(32)
    ns.StyleBox(scoreBar, COLORS.bgMain, COLORS.border)

    UI.myNameRole = scoreBar:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    UI.myNameRole:SetPoint("LEFT", 10, 0)

    UI.myScoreLbl = scoreBar:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
    UI.myScoreLbl:SetPoint("CENTER", -84, 0)

    UI.roundLbl = scoreBar:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    UI.roundLbl:SetPoint("CENTER", 0, 0)

    UI.oppScoreLbl = scoreBar:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
    UI.oppScoreLbl:SetPoint("CENTER", 84, 0)

    UI.oppNameRole = scoreBar:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    UI.oppNameRole:SetPoint("RIGHT", -10, 0)

    -- 2. Compact Point Rail (6 boxes across 462px)
    local rail = CreateFrame("Frame", nil, activeBox)
    rail:SetSize(462, 26)
    rail:SetPoint("TOP", 0, -42)

    for idx, p in ipairs(CFG.POINTS) do
        local box = CreateFrame("Frame", nil, rail)
        box:SetSize(72, 26)
        box:SetPoint("LEFT", (idx - 1) * 78, 0)
        ns.StyleBox(box, COLORS.bgInput, COLORS.border)

        box.num = box:CreateFontString(nil, "OVERLAY", "GameFontNormal")
        box.num:SetPoint("CENTER", -6, 0)
        box.num:SetText(tostring(p))

        box.tag = box:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
        box.tag:SetPoint("RIGHT", -6, 0)

        UI.pointBoxes[p] = box
    end

    -- 3. Center Dice Arena
    local arena = CreateFrame("Frame", nil, activeBox)
    arena:SetPoint("TOPLEFT", 8, -72)
    arena:SetPoint("BOTTOMRIGHT", -8, 64)
    ns.StyleBox(arena, COLORS.bgInput, COLORS.border)

    UI.timerText = arena:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    UI.timerText:SetPoint("TOPRIGHT", -12, -8)

    UI.dicePair = Dice.CreateDicePair(arena, 60, 18)
    UI.dicePair:SetPoint("TOP", 0, -10)
    UI.dicePair:SetValues(ST.lastD1, ST.lastD2)

    UI.calloutLbl = arena:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    UI.calloutLbl:SetPoint("TOP", UI.dicePair, "BOTTOM", 0, -8)

    UI.statusLbl = arena:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    UI.statusLbl:SetPoint("TOP", UI.calloutLbl, "BOTTOM", 0, -4)
    UI.statusLbl:SetWidth(740)
    UI.statusLbl:SetJustifyH("CENTER")

    -- 4. Bottom Action & Roll Feed Bar
    local bottomBar = CreateFrame("Frame", nil, activeBox)
    bottomBar:SetPoint("BOTTOMLEFT", 8, 6)
    bottomBar:SetPoint("BOTTOMRIGHT", -8, 6)
    bottomBar:SetHeight(54)
    ns.StyleBox(bottomBar, COLORS.bgMain, COLORS.border)

    UI.rollBtn = ns.CreateCustomButton(bottomBar, 160, 34, "Roll Come-Out", true)
    UI.rollBtn:SetPoint("LEFT", 10, 4)
    UI.rollBtn:SetScript("OnClick", function() TriggerLocalRoll(false) end)

    UI.turnHintLbl = bottomBar:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    UI.turnHintLbl:SetPoint("TOPLEFT", UI.rollBtn, "BOTTOMLEFT", 2, -2)

    UI.feedText = bottomBar:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    UI.feedText:SetPoint("LEFT", UI.rollBtn, "RIGHT", 16, -2)
    UI.feedText:SetPoint("RIGHT", -10, -2)
    UI.feedText:SetJustifyH("LEFT")
    UI.feedText:SetJustifyV("MIDDLE")

    -- 5. OnUpdate Timer Driver (Turn Countdown, 30s/33s Auto-Roll & Round Transitions)
    if not UI.tickerFrame then
        local lastUiSec = -1
        UI.tickerFrame = CreateFrame("Frame", "VoidCasinoPvPCrapsTicker", UIParent)
        UI.tickerFrame:SetScript("OnUpdate", function()
            if ST.phase == "IDLE" then return end
            local m = ns.PvP:GetActiveMatch()
            if not m or m.modeId ~= PvPCraps.id or m.phase ~= "ACTIVE" then
                ST.phase = "IDLE"
                return
            end

            local now = GetTime()
            if ST.phase == "WAIT_ROLL" then
                local elapsed = now - ST.turnStartAt
                if IsMyShooterTurn(m) then
                    if elapsed >= CFG.TURN_LIMIT_SEC then
                        TriggerLocalRoll(true)
                        return
                    end
                else
                    if elapsed >= CFG.PEER_GRACE_SEC then
                        local nextIdx = ST.rollIndex + 1
                        ns.PvP:SendAction("AUTO_ROLL", tostring(nextIdx))
                        PerformDeterministicRoll(m, nextIdx, true)
                        return
                    end
                end

                local rem = math.max(0, math.ceil(CFG.TURN_LIMIT_SEC - elapsed))
                if rem ~= lastUiSec then
                    lastUiSec = rem
                    if UI.timerText and UI.activeBox and UI.activeBox:IsShown() then
                        local col = (rem <= 8) and "|cffe63946" or "|cfff5c747"
                        UI.timerText:SetText(string.format("%s%ds|r", col, rem))
                    end
                end
            elseif ST.phase == "ROUND_PAUSE" then
                if now >= ST.pauseUntil then
                    AdvanceToNextRound(m)
                end
            elseif ST.phase == "SETTLING" then
                if now >= ST.settleAt and not ST.settled then
                    ST.settled = true
                    ns.PvP:ConcludeMatch(ST.myScore > ST.oppScore, false, string.format("Street Craps %d-%d", ST.myScore, ST.oppScore))
                end
            end
        end)
    end

    self:Refresh()
    return shell.root
end

ns.PvP:RegisterMode(PvPCraps.id, PvPCraps)
