-- ============================================================================
-- VoidCasino - Games/Craps.lua
-- Solo Street Craps | Pass / Don't Pass | Bar 12 Push | 1x-3x True Odds
-- ============================================================================

local ADDON_NAME, ns = ...
local COLORS = ns.COLORS
local Dice   = ns.Dice

local Craps = {}

local CFG = {
    NUM_TICKER_PILLS = 11,
    NUM_HISTORY_ROWS = 4,
    ROLL_DURATION    = 0.60,
    POINTS           = { 4, 5, 6, 8, 9, 10 },
    ODDS_MULTS       = { 0, 1, 2, 3 },
}

local ST = {
    state       = "IDLE", -- "IDLE", "POINT", "ROLLING"
    side        = "PASS", -- "PASS" or "DONTPASS"
    point       = nil,
    baseBet     = 0,
    oddsBet     = 0,
    oddsMult    = 0,
    instantRoll = false,
    lastD1      = 3,
    lastD2      = 4,
    lastTotal   = nil,
    lastCallout = "STREET CRAPS",
    statusText  = "|cff888899Choose Pass or Don't Pass, enter a bet, and roll.|r",
    roundHash   = "",
}

local UI = {
    frame         = nil,
    rollBtn       = nil,
    passBtn       = nil,
    dontPassBtn   = nil,
    betInput      = nil,
    btnHalf       = nil,
    btn2x         = nil,
    btnMax        = nil,
    oddsLabel     = nil,
    oddsBtns      = {},
    instantSwitch = nil,
    personalRows  = {},
    tickerPills   = {},
    puckBadge     = nil,
    pointBoxes    = {},
    dicePair      = nil,
    calloutText   = nil,
    statusBanner  = nil,
    wagerFooter   = nil,
}

-- ============================================================================
-- Helpers & Logging
-- ============================================================================
local function RoundCents(val)
    return math.floor((tonumber(val) or 0) * 100 + 0.5) / 100
end

local function ComputeExpectedProfit(side, point, baseBet, oddsBet)
    if baseBet <= 0 then return 0 end
    local oddsProfit = 0
    if point and oddsBet > 0 then
        local spec = Dice.GetOddsSpec(side, point)
        if spec then
            oddsProfit = (oddsBet * spec[1]) / spec[2]
        end
    end
    return RoundCents(baseBet + oddsProfit)
end

local function LogTicker(total, tone)
    local db = ns.db
    if not db then return end
    db.crapsHistory = db.crapsHistory or {}
    table.insert(db.crapsHistory, 1, {
        total = total,
        tone  = tone, -- "WIN", "LOSS", "POINT", "PUSH", "NEUTRAL"
    })
    while #db.crapsHistory > 15 do
        table.remove(db.crapsHistory)
    end
end

local function LogPersonal(side, point, total, betAmt, delta, outcomeType)
    local db = ns.db
    if not db then return end
    db.crapsPersonalLog = db.crapsPersonalLog or {}
    table.insert(db.crapsPersonalLog, 1, {
        side    = side,
        point   = point,
        total   = total,
        bet     = betAmt,
        delta   = delta,
        outcome = outcomeType, -- "WIN", "LOSS", "PUSH"
    })
    while #db.crapsPersonalLog > 15 do
        table.remove(db.crapsPersonalLog)
    end
end

-- ============================================================================
-- Visual Updates
-- ============================================================================
local function UpdateSideButtons()
    if not UI.passBtn or not UI.dontPassBtn then return end
    local passSel = (ST.side == "PASS")
    UI.passBtn.isPrimary = passSel
    UI.passBtn.customCol = passSel and COLORS.purpleBtn or COLORS.bgInput
    ns.StyleBox(UI.passBtn, UI.passBtn.customCol, passSel and COLORS.purpleBright or COLORS.border)

    local dpSel = (ST.side == "DONTPASS")
    UI.dontPassBtn.isPrimary = dpSel
    UI.dontPassBtn.customCol = dpSel and COLORS.purpleBtn or COLORS.bgInput
    ns.StyleBox(UI.dontPassBtn, UI.dontPassBtn.customCol, dpSel and COLORS.purpleBright or COLORS.border)
end

local function UpdateOddsControls()
    local isPoint = (ST.state == "POINT")
    local spec = ST.point and Dice.GetOddsSpec(ST.side, ST.point) or nil

    if UI.oddsLabel then
        if ST.point and spec then
            UI.oddsLabel:SetText(string.format("|cffd8b4feTrue Odds (%s):|r |cffffffff%.2f C|r", spec[3], ST.oddsBet))
        else
            UI.oddsLabel:SetText("|cff888899True Odds (Unlocks on Point)|r")
        end
    end

    for _, mult in ipairs(CFG.ODDS_MULTS) do
        local btn = UI.oddsBtns[mult]
        if btn then
            ns.SetButtonEnabled(btn, isPoint)
            local active = isPoint and ((mult == 0 and ST.oddsBet < 0.01) or (mult > 0 and ST.oddsMult == mult and ST.oddsBet >= 0.01))
            btn.isPrimary = active
            btn.customCol = active and COLORS.purpleBtn or COLORS.bgInput
            ns.StyleBox(btn, btn.customCol, active and COLORS.purpleBright or COLORS.border)
        end
    end
end

local function UpdatePointRail()
    if UI.puckBadge then
        if ST.point then
            UI.puckBadge:SetText(string.format("|cfff5c747PUCK ON %d|r  |cff888899•  %s|r",
                ST.point, ST.side == "PASS" and "Pass: Hit Point" or "Don't Pass: Hit 7"))
        else
            UI.puckBadge:SetText("|cff888899PUCK OFF  •  Come-Out Roll|r")
        end
    end

    for _, p in ipairs(CFG.POINTS) do
        local box = UI.pointBoxes[p]
        if box then
            local spec = Dice.GetOddsSpec(ST.side, p)
            local isActive = (ST.point == p)
            box.odds:SetText(spec and spec[3] or "")
            if isActive then
                ns.StyleBox(box, COLORS.goldDim, COLORS.gold)
                box.num:SetTextColor(unpack(COLORS.gold))
                box.odds:SetTextColor(unpack(COLORS.textLight))
                box.tag:SetText("|cfff5c747ON|r")
            else
                ns.StyleBox(box, COLORS.bgInput, COLORS.border)
                box.num:SetTextColor(unpack(COLORS.textLight))
                box.odds:SetTextColor(unpack(COLORS.textMuted))
                box.tag:SetText("")
            end
        end
    end
end

local function UpdateFooterAndBanner()
    if UI.calloutText then
        if ST.lastTotal then
            UI.calloutText:SetText(string.format("|cffffffff%d|r  |cff888899—|r  |cffd8b4fe%s|r", ST.lastTotal, string.upper(ST.lastCallout)))
        else
            UI.calloutText:SetText("|cffd8b4feSTREET CRAPS|r")
        end
    end
    if UI.statusBanner then
        UI.statusBanner:SetText(ST.statusText)
    end
    if UI.wagerFooter then
        if ST.state == "POINT" or (ST.state == "ROLLING" and ST.point) then
            local spec = Dice.GetOddsSpec(ST.side, ST.point)
            local potProfit = ComputeExpectedProfit(ST.side, ST.point, ST.baseBet, ST.oddsBet)
            local sideStr = (ST.side == "PASS") and "|cff9d4eddPass|r" or "|cfff5c747Don't Pass|r"
            UI.wagerFooter:SetText(string.format(
                "%s  |cff888899|  Base:|r |cffffffff%.2f C|r  |cff888899|  Odds (%s):|r |cffffffff%.2f C|r  |cff888899|  Win Profit:|r |cff42d98f+%.2f C|r",
                sideStr, ST.baseBet, spec and spec[3] or "-", ST.oddsBet, potProfit
            ))
        elseif ST.side == "PASS" then
            UI.wagerFooter:SetText("|cff9d4eddPass Line:|r 7 or 11 wins 1:1  •  2, 3, or 12 loses  •  4-10 sets Point")
        else
            UI.wagerFooter:SetText("|cfff5c747Don't Pass:|r 2 or 3 wins 1:1  •  12 is Bar Push  •  7 or 11 loses  •  4-10 sets Point")
        end
    end
end

-- ============================================================================
-- Game Actions & Settlement
-- ============================================================================
local function SetOddsMultiplier(mult)
    if ST.state ~= "POINT" or not ST.point then return end
    if mult == 0 then
        if ST.oddsBet > 0 then
            ns.AddCredits(ST.oddsBet)
        end
        ST.oddsBet = 0
        ST.oddsMult = 0
        ns.RefreshHub()
        return
    end

    local desired = RoundCents(ST.baseBet * mult)
    if desired <= 0 then return end

    if desired > ST.oddsBet then
        local delta = RoundCents(desired - ST.oddsBet)
        local ok, actual = ns.DeductCredits(delta)
        if not ok then return end
        ST.oddsBet = RoundCents(ST.oddsBet + actual)
        ST.oddsMult = (math.abs(ST.oddsBet - desired) < 0.01) and mult or 0
    elseif desired < ST.oddsBet then
        local refund = RoundCents(ST.oddsBet - desired)
        ns.AddCredits(refund)
        ST.oddsBet = desired
        ST.oddsMult = mult
    else
        ST.oddsMult = mult
    end

    ns.RefreshHub()
end

local function SettleSoloRoll(d1, d2)
    local total = d1 + d2
    local callout = Dice.GetRollCallout(d1, d2)
    local ev = Dice.EvaluateStreetRoll(ST.point, total)
    local shortHash = string.sub(ST.roundHash ~= "" and ST.roundHash or ns.GenerateRoundHash(total), 1, 16)

    ST.lastD1 = d1
    ST.lastD2 = d2
    ST.lastTotal = total
    ST.lastCallout = callout

    if not ST.point then
        -- Come-Out Roll Resolution
        if ev == "NATURAL" then
            if ST.side == "PASS" then
                local payout = RoundCents(ST.baseBet * 2)
                local profit = RoundCents(ST.baseBet)
                ns.AddCredits(payout)
                UI.dicePair:SetHighlight("WIN")
                LogTicker(total, "WIN")
                LogPersonal(ST.side, nil, total, ST.baseBet, profit, "WIN")
                ST.statusText = string.format("|cff42d98fNATURAL %d! Pass Line wins +%.2f C.|r", total, profit)
                ST.state = "IDLE"
                ST.baseBet = 0
                ST.oddsBet = 0
                ST.oddsMult = 0
                ns.RecordGameOutcome("CRAPS", true, profit, 2.00, profit, shortHash)
            else
                local lost = ST.baseBet
                UI.dicePair:SetHighlight("LOSS")
                LogTicker(total, "LOSS")
                LogPersonal(ST.side, nil, total, lost, lost, "LOSS")
                ST.statusText = string.format("|cffe63946NATURAL %d! Don't Pass loses -%.2f C.|r", total, lost)
                ST.state = "IDLE"
                ST.baseBet = 0
                ST.oddsBet = 0
                ST.oddsMult = 0
                ns.RecordGameOutcome("CRAPS", false, lost, 0.00, 0, shortHash)
            end
        elseif ev == "CRAPS" then
            if ST.side == "DONTPASS" then
                local payout = RoundCents(ST.baseBet * 2)
                local profit = RoundCents(ST.baseBet)
                ns.AddCredits(payout)
                UI.dicePair:SetHighlight("WIN")
                LogTicker(total, "WIN")
                LogPersonal(ST.side, nil, total, ST.baseBet, profit, "WIN")
                ST.statusText = string.format("|cff42d98fCRAPS %d! Don't Pass wins +%.2f C.|r", total, profit)
                ST.state = "IDLE"
                ST.baseBet = 0
                ST.oddsBet = 0
                ST.oddsMult = 0
                ns.RecordGameOutcome("CRAPS", true, profit, 2.00, profit, shortHash)
            else
                local lost = ST.baseBet
                UI.dicePair:SetHighlight("LOSS")
                LogTicker(total, "LOSS")
                LogPersonal(ST.side, nil, total, lost, lost, "LOSS")
                ST.statusText = string.format("|cffe63946CRAPS %d! Pass Line loses -%.2f C.|r", total, lost)
                ST.state = "IDLE"
                ST.baseBet = 0
                ST.oddsBet = 0
                ST.oddsMult = 0
                ns.RecordGameOutcome("CRAPS", false, lost, 0.00, 0, shortHash)
            end
        elseif ev == "BAR12" then
            if ST.side == "DONTPASS" then
                local returned = ST.baseBet
                ns.AddCredits(returned)
                UI.dicePair:SetHighlight("PUSH")
                LogTicker(total, "PUSH")
                LogPersonal(ST.side, nil, total, returned, 0, "PUSH")
                ST.statusText = string.format("|cfff5c747BAR 12 PUSH! %.2f C refunded.|r", returned)
                ST.state = "IDLE"
                ST.baseBet = 0
                ST.oddsBet = 0
                ST.oddsMult = 0
                ns.CheckBankrollRefill()
                if ns.RefreshHub then ns.RefreshHub() end
            else
                local lost = ST.baseBet
                UI.dicePair:SetHighlight("LOSS")
                LogTicker(total, "LOSS")
                LogPersonal(ST.side, nil, total, lost, lost, "LOSS")
                ST.statusText = string.format("|cffe63946BOXCARS 12! Pass Line loses -%.2f C.|r", lost)
                ST.state = "IDLE"
                ST.baseBet = 0
                ST.oddsBet = 0
                ST.oddsMult = 0
                ns.RecordGameOutcome("CRAPS", false, lost, 0.00, 0, shortHash)
            end
        else
            -- Point Established
            ST.point = total
            ST.state = "POINT"
            UI.dicePair:SetHighlight("POINT")
            LogTicker(total, "POINT")
            local spec = Dice.GetOddsSpec(ST.side, total)
            ST.statusText = string.format("|cfff5c747Point is %d!|r Add optional %s True Odds or roll again.", total, spec and spec[3] or "")
            if ns.RefreshHub then ns.RefreshHub() end
        end
    else
        -- Point Phase Resolution
        local activePoint = ST.point
        local totalWager = RoundCents(ST.baseBet + ST.oddsBet)
        if ev == "POINT_MADE" then
            if ST.side == "PASS" then
                local profit = ComputeExpectedProfit("PASS", activePoint, ST.baseBet, ST.oddsBet)
                local totalReturn = RoundCents(totalWager + profit)
                local mult = RoundCents(totalReturn / math.max(0.01, totalWager))
                ns.AddCredits(totalReturn)
                UI.dicePair:SetHighlight("WIN")
                LogTicker(total, "WIN")
                LogPersonal(ST.side, activePoint, total, totalWager, profit, "WIN")
                ST.statusText = string.format("|cff42d98fPOINT %d MADE! Pass wins +%.2f C (%.2fx).|r", activePoint, profit, mult)
                ST.state = "IDLE"
                ST.point = nil
                ST.baseBet = 0
                ST.oddsBet = 0
                ST.oddsMult = 0
                ns.RecordGameOutcome("CRAPS", true, totalWager, mult, profit, shortHash)
            else
                UI.dicePair:SetHighlight("LOSS")
                LogTicker(total, "LOSS")
                LogPersonal(ST.side, activePoint, total, totalWager, totalWager, "LOSS")
                ST.statusText = string.format("|cffe63946POINT %d MADE! Don't Pass loses -%.2f C.|r", activePoint, totalWager)
                ST.state = "IDLE"
                ST.point = nil
                ST.baseBet = 0
                ST.oddsBet = 0
                ST.oddsMult = 0
                ns.RecordGameOutcome("CRAPS", false, totalWager, 0.00, 0, shortHash)
            end
        elseif ev == "SEVEN_OUT" then
            if ST.side == "DONTPASS" then
                local profit = ComputeExpectedProfit("DONTPASS", activePoint, ST.baseBet, ST.oddsBet)
                local totalReturn = RoundCents(totalWager + profit)
                local mult = RoundCents(totalReturn / math.max(0.01, totalWager))
                ns.AddCredits(totalReturn)
                UI.dicePair:SetHighlight("WIN")
                LogTicker(total, "WIN")
                LogPersonal(ST.side, activePoint, total, totalWager, profit, "WIN")
                ST.statusText = string.format("|cff42d98fSEVEN OUT! Don't Pass wins +%.2f C (%.2fx).|r", profit, mult)
                ST.state = "IDLE"
                ST.point = nil
                ST.baseBet = 0
                ST.oddsBet = 0
                ST.oddsMult = 0
                ns.RecordGameOutcome("CRAPS", true, totalWager, mult, profit, shortHash)
            else
                UI.dicePair:SetHighlight("LOSS")
                LogTicker(total, "LOSS")
                LogPersonal(ST.side, activePoint, total, totalWager, totalWager, "LOSS")
                ST.statusText = string.format("|cffe63946SEVEN OUT! Pass Line loses -%.2f C.|r", totalWager)
                ST.state = "IDLE"
                ST.point = nil
                ST.baseBet = 0
                ST.oddsBet = 0
                ST.oddsMult = 0
                ns.RecordGameOutcome("CRAPS", false, totalWager, 0.00, 0, shortHash)
            end
        else
            ST.state = "POINT"
            UI.dicePair:SetHighlight("NONE")
            LogTicker(total, "NEUTRAL")
            ST.statusText = string.format("|cff888899Rolled %d (%s) — roll again for %s.|r",
                total, callout, ST.side == "PASS" and ("Point " .. activePoint) or "7")
            if ns.RefreshHub then ns.RefreshHub() end
        end
    end
end

local function ExecuteRoll()
    if ST.state == "ROLLING" then return end

    if ST.state == "IDLE" then
        local reqBet = tonumber(UI.betInput and UI.betInput:GetText()) or 0
        local ok, actual = ns.DeductCredits(reqBet)
        if not ok then return end
        if UI.betInput then
            UI.betInput:SetText(string.format("%.2f", actual))
        end
        ST.baseBet = actual
        ST.oddsBet = 0
        ST.oddsMult = 0
        ST.point = nil
        ST.roundHash = ns.GenerateRoundHash(actual)
        ns.SetHashText("Roll SHA-Seed: " .. string.sub(ST.roundHash, 1, 24) .. "...")
    elseif ST.state == "POINT" then
        ST.roundHash = ns.GenerateRoundHash(ST.point or 7)
        ns.SetHashText("Roll SHA-Seed: " .. string.sub(ST.roundHash, 1, 24) .. "...")
    else
        return
    end

    local d1 = math.floor(ns.NextRandomFloat() * 6) + 1
    local d2 = math.floor(ns.NextRandomFloat() * 6) + 1

    ST.state = "ROLLING"
    ST.statusText = "|cffd8b4feRolling the bones...|r"
    UI.dicePair:SetHighlight("NONE")
    Craps:Refresh()

    local dur = ST.instantRoll and 0 or CFG.ROLL_DURATION
    UI.dicePair:RollTo(d1, d2, dur, function()
        SettleSoloRoll(d1, d2)
    end)
end

-- ============================================================================
-- Module Contract
-- ============================================================================
function Craps:IsBusy()
    return ST.state == "ROLLING" or ST.state == "POINT"
end

function Craps:Refresh()
    local db = ns.db
    if not UI.frame or not db then return end
    db.crapsHistory     = db.crapsHistory or {}
    db.crapsPersonalLog = db.crapsPersonalLog or {}

    local isIdle    = (ST.state == "IDLE")
    local isRolling = (ST.state == "ROLLING")

    ns.SetButtonEnabled(UI.rollBtn, not isRolling)
    if UI.rollBtn then
        if isRolling then
            UI.rollBtn.label:SetText("Rolling...")
        elseif ST.state == "POINT" and ST.point then
            UI.rollBtn.label:SetText("Roll for Point " .. ST.point)
        else
            UI.rollBtn.label:SetText("Roll Come-Out")
        end
    end

    ns.SetButtonEnabled(UI.passBtn, isIdle)
    ns.SetButtonEnabled(UI.dontPassBtn, isIdle)
    ns.SetButtonEnabled(UI.btnHalf, isIdle)
    ns.SetButtonEnabled(UI.btn2x, isIdle)
    ns.SetButtonEnabled(UI.btnMax, isIdle)
    if UI.betInput then
        if isIdle then
            UI.betInput:Enable()
        else
            UI.betInput:ClearFocus()
            UI.betInput:Disable()
        end
    end

    UpdateSideButtons()
    UpdateOddsControls()
    UpdatePointRail()
    UpdateFooterAndBanner()

    -- Top Roll Ticker Pills
    for i = 1, CFG.NUM_TICKER_PILLS do
        local pill = UI.tickerPills[i]
        local item = db.crapsHistory[i]
        if pill and item then
            pill:Show()
            pill.text:SetText(tostring(item.total))
            if item.tone == "WIN" then
                pill.bgTex:SetColorTexture(unpack(COLORS.purpleBtn))
                pill.text:SetTextColor(1, 1, 1, 1)
            elseif item.tone == "LOSS" then
                pill.bgTex:SetColorTexture(unpack(COLORS.crashRedDim))
                pill.text:SetTextColor(0.95, 0.55, 0.60, 1)
            elseif item.tone == "POINT" or item.tone == "PUSH" then
                pill.bgTex:SetColorTexture(unpack(COLORS.goldDim))
                pill.text:SetTextColor(unpack(COLORS.gold))
            else
                pill.bgTex:SetColorTexture(unpack(COLORS.bgInput))
                pill.text:SetTextColor(unpack(COLORS.textMuted))
            end
        elseif pill then
            pill:Hide()
        end
    end

    -- Left Sidebar Recent Hands
    for i = 1, CFG.NUM_HISTORY_ROWS do
        local row = UI.personalRows[i]
        local entry = db.crapsPersonalLog[i]
        if row and entry then
            row:Show()
            local sideLbl = (entry.side == "DONTPASS") and "Don't" or "Pass"
            local ptStr = entry.point and ("Pt " .. entry.point) or ("CO " .. tostring(entry.total))
            row.left:SetText(string.format("%s |cff888899(%s)|r", sideLbl, ptStr))
            if entry.outcome == "WIN" then
                row.bgTex:SetColorTexture(unpack(COLORS.purpleDim))
                row.right:SetText(string.format("|cffd8b4fe+%.2f|r", entry.delta or 0))
            elseif entry.outcome == "PUSH" then
                row.bgTex:SetColorTexture(unpack(COLORS.goldDim))
                row.right:SetText("|cfff5c747PUSH|r")
            else
                row.bgTex:SetColorTexture(unpack(COLORS.crashRedDim))
                row.right:SetText(string.format("|cffe63946-%.2f|r", entry.delta or entry.bet or 0))
            end
        elseif row then
            row:Hide()
        end
    end

    if ns.RefreshRulesPopoverIfShown then ns.RefreshRulesPopoverIfShown() end
end

function Craps:GetRules()
    local maxOdds = CFG.ODDS_MULTS[#CFG.ODDS_MULTS] or 3
    local pass4 = Dice.GetOddsSpec("PASS", 4)[3]
    local pass5 = Dice.GetOddsSpec("PASS", 5)[3]
    local pass6 = Dice.GetOddsSpec("PASS", 6)[3]
    local lay4  = Dice.GetOddsSpec("DONTPASS", 4)[3]
    local lay5  = Dice.GetOddsSpec("DONTPASS", 5)[3]
    local lay6  = Dice.GetOddsSpec("DONTPASS", 6)[3]

    local liveRows = {
        { label = "Active Side", value = (ST.side == "PASS") and "Pass Line" or "Don't Pass" },
    }
    if ST.point then
        local spec = Dice.GetOddsSpec(ST.side, ST.point)
        table.insert(liveRows, {
            label = "Point & Odds",
            value = string.format("Point %d (%s) • %.2f C Odds", ST.point, spec and spec[3] or "-", ST.oddsBet),
        })
    end

    return {
        title    = "STREET CRAPS",
        subtitle = string.format("Pass / Don't Pass • Bar 12 Push • Up to %dx True Odds", maxOdds),
        howTo    = {
            "Choose Pass Line or Don't Pass, enter your bet, and click Roll Come-Out.",
            "Any Point (4, 5, 6, 8, 9, 10) unlocks optional True Odds up to " .. tostring(maxOdds) .. "x.",
            "Keep rolling until the Point is made or a 7 rolls out.",
        },
        rules    = {
            { label = "Pass Come-Out",     value = "7/11 Win 1:1 • 2/3/12 Lose" },
            { label = "Don't Pass Come-Out", value = "2/3 Win 1:1 • 12 Push • 7/11 Lose" },
            { label = "Point Phase",       value = "Pass needs Point; Don't Pass needs 7" },
            { label = "Pass True Odds",    value = string.format("4/10: %s • 5/9: %s • 6/8: %s (0%% edge)", pass4, pass5, pass6) },
            { label = "Lay True Odds",     value = string.format("4/10: %s • 5/9: %s • 6/8: %s (0%% edge)", lay4, lay5, lay6) },
        },
        live     = liveRows,
    }
end

function Craps:OnShow()
    if ST.roundHash ~= "" then
        ns.SetHashText("Roll SHA-Seed: " .. string.sub(ST.roundHash, 1, 24) .. "...")
    else
        ns.SetHashText("Street Craps — Pass / Don't Pass + True Odds")
    end
    self:Refresh()
end

function Craps:OnHide()
    if ST.state == "ROLLING" and UI.dicePair then
        UI.dicePair:FinishImmediately()
    end
end

function Craps:Build(parent)
    UI.frame = CreateFrame("Frame", "VoidCasinoCrapsFrame", parent)
    UI.frame:SetAllPoints()

    -- 1. Left Controls Panel (230 x 340)
    local leftPanel = CreateFrame("Frame", nil, UI.frame)
    leftPanel:SetPoint("TOPLEFT", 0, 0)
    leftPanel:SetSize(230, 340)
    ns.StyleBox(leftPanel, COLORS.bgPanel, COLORS.border)

    UI.rollBtn = ns.CreateCustomButton(leftPanel, 206, 38, "Roll Come-Out", true)
    UI.rollBtn:SetPoint("TOP", 0, -10)
    UI.rollBtn:SetScript("OnClick", ExecuteRoll)

    UI.passBtn = ns.CreateCustomButton(leftPanel, 100, 24, "Pass Line", true)
    UI.passBtn.label:SetFontObject("GameFontHighlightSmall")
    UI.passBtn:SetPoint("TOPLEFT", 12, -56)
    UI.passBtn:SetScript("OnClick", function()
        if ST.state ~= "IDLE" then return end
        ST.side = "PASS"
        Craps:Refresh()
    end)

    UI.dontPassBtn = ns.CreateCustomButton(leftPanel, 100, 24, "Don't Pass", false)
    UI.dontPassBtn.label:SetFontObject("GameFontHighlightSmall")
    UI.dontPassBtn:SetPoint("TOPRIGHT", -12, -56)
    UI.dontPassBtn:SetScript("OnClick", function()
        if ST.state ~= "IDLE" then return end
        ST.side = "DONTPASS"
        Craps:Refresh()
    end)

    local betLbl = leftPanel:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    betLbl:SetPoint("TOPLEFT", 12, -88)
    betLbl:SetText("Bet Amount")
    betLbl:SetTextColor(unpack(COLORS.textMuted))

    local betBox = CreateFrame("Frame", nil, leftPanel)
    betBox:SetSize(206, 28)
    betBox:SetPoint("TOPLEFT", 12, -102)
    ns.StyleBox(betBox, COLORS.bgInput, COLORS.border)

    UI.betInput = CreateFrame("EditBox", nil, betBox)
    UI.betInput:SetSize(96, 24)
    UI.betInput:SetPoint("LEFT", 8, 0)
    UI.betInput:SetFontObject("GameFontHighlight")
    UI.betInput:SetAutoFocus(false)
    UI.betInput:SetText("100")
    UI.betInput:SetScript("OnEscapePressed", function(self) self:ClearFocus() end)
    UI.betInput:SetScript("OnEnterPressed", function(self) self:ClearFocus() end)

    UI.btnMax = ns.CreateCustomButton(betBox, 36, 22, "Max", false)
    UI.btnMax:SetPoint("RIGHT", -3, 0)
    UI.btnMax:SetScript("OnClick", function()
        if ST.state ~= "IDLE" then return end
        ns.CheckBankrollRefill()
        local bal = (ns.db and ns.db.credits) or 0
        UI.betInput:SetText(string.format("%.2f", math.max(0, bal)))
    end)

    UI.btn2x = ns.CreateCustomButton(betBox, 32, 22, "2x", false)
    UI.btn2x:SetPoint("RIGHT", UI.btnMax, "LEFT", -3, 0)
    UI.btn2x:SetScript("OnClick", function()
        if ST.state ~= "IDLE" then return end
        local cur = tonumber(UI.betInput:GetText()) or 0
        local bal = (ns.db and ns.db.credits) or 0
        local nextVal = math.min(bal, cur * 2)
        if bal >= 1 then
            nextVal = math.max(1, nextVal)
        else
            nextVal = math.max(0, RoundCents(nextVal))
        end
        UI.betInput:SetText(string.format("%.2f", nextVal))
    end)

    UI.btnHalf = ns.CreateCustomButton(betBox, 32, 22, "1/2", false)
    UI.btnHalf:SetPoint("RIGHT", UI.btn2x, "LEFT", -3, 0)
    UI.btnHalf:SetScript("OnClick", function()
        if ST.state ~= "IDLE" then return end
        local cur = tonumber(UI.betInput:GetText()) or 0
        local bal = (ns.db and ns.db.credits) or 0
        local nextVal = math.floor((cur / 2) * 100 + 1e-6) / 100
        if bal >= 1 then
            nextVal = math.max(1, nextVal)
        elseif bal > 0 then
            nextVal = math.max(0.01, math.min(bal, nextVal))
        else
            nextVal = 0
        end
        UI.betInput:SetText(string.format("%.2f", nextVal))
    end)

    -- Optional True Odds Bar
    UI.oddsLabel = leftPanel:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    UI.oddsLabel:SetPoint("TOPLEFT", 12, -138)

    local oddsBar = CreateFrame("Frame", nil, leftPanel)
    oddsBar:SetSize(206, 22)
    oddsBar:SetPoint("TOPLEFT", 12, -152)

    for idx, mult in ipairs(CFG.ODDS_MULTS) do
        local lbl = (mult == 0) and "Off" or (tostring(mult) .. "x")
        local btn = ns.CreateCustomButton(oddsBar, 48, 22, lbl, false)
        btn.label:SetFontObject("GameFontHighlightSmall")
        btn:SetPoint("LEFT", (idx - 1) * 52 + 1, 0)
        btn:SetScript("OnClick", function() SetOddsMultiplier(mult) end)
        UI.oddsBtns[mult] = btn
    end

    -- Instant Roll Toggle
    local instantContainer
    instantContainer, UI.instantSwitch = ns.CreateToggleSwitch(leftPanel, "Instant Roll", function(val)
        ST.instantRoll = val
        if val and ST.state == "ROLLING" and UI.dicePair then
            UI.dicePair:FinishImmediately()
        end
    end)
    instantContainer:SetPoint("TOPLEFT", 12, -182)

    local histLbl = leftPanel:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    histLbl:SetPoint("TOPLEFT", 12, -212)
    histLbl:SetText("Recent Hands")
    histLbl:SetTextColor(unpack(COLORS.textMuted))

    for i = 1, CFG.NUM_HISTORY_ROWS do
        local row = CreateFrame("Frame", nil, leftPanel)
        row:SetSize(206, 22)
        row:SetPoint("TOPLEFT", 12, -228 - (i - 1) * 25)
        ns.StyleBox(row, COLORS.purpleDim, nil)

        row.right = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        row.right:SetPoint("RIGHT", -6, 0)
        row.right:SetJustifyH("RIGHT")

        row.left = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        row.left:SetPoint("LEFT", 6, 0)
        row.left:SetPoint("RIGHT", row.right, "LEFT", -4, 0)
        row.left:SetJustifyH("LEFT")
        row.left:SetWordWrap(false)

        row:Hide()
        UI.personalRows[i] = row
    end

    -- 2. Right Craps Table Panel (554 x 340)
    local rightPanel = CreateFrame("Frame", nil, UI.frame)
    rightPanel:SetPoint("TOPLEFT", leftPanel, "TOPRIGHT", 12, 0)
    rightPanel:SetPoint("TOPRIGHT", 0, 0)
    rightPanel:SetHeight(340)
    ns.StyleBox(rightPanel, COLORS.bgPanel, COLORS.border)

    local tickerBar = CreateFrame("Frame", nil, rightPanel)
    tickerBar:SetPoint("TOPLEFT", 8, -8)
    tickerBar:SetPoint("TOPRIGHT", -8, -8)
    tickerBar:SetHeight(22)
    tickerBar:SetClipsChildren(true)

    for i = 1, CFG.NUM_TICKER_PILLS do
        local pill = CreateFrame("Frame", nil, tickerBar)
        pill:SetSize(44, 20)
        pill:SetPoint("LEFT", (i - 1) * 48, 0)
        ns.StyleBox(pill, COLORS.bgInput, nil)
        pill.text = pill:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        pill.text:SetPoint("CENTER")
        pill:Hide()
        UI.tickerPills[i] = pill
    end

    local stageFrame = CreateFrame("Frame", nil, rightPanel)
    stageFrame:SetPoint("TOPLEFT", 8, -36)
    stageFrame:SetPoint("BOTTOMRIGHT", -8, 8)
    ns.StyleBox(stageFrame, COLORS.bgInput, COLORS.border)

    -- Point Puck Rail
    UI.puckBadge = stageFrame:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    UI.puckBadge:SetPoint("TOP", 0, -8)

    local railFrame = CreateFrame("Frame", nil, stageFrame)
    railFrame:SetSize(522, 46)
    railFrame:SetPoint("TOP", 0, -24)

    for idx, p in ipairs(CFG.POINTS) do
        local box = CreateFrame("Frame", nil, railFrame)
        box:SetSize(82, 46)
        box:SetPoint("LEFT", (idx - 1) * 88, 0)
        ns.StyleBox(box, COLORS.bgInput, COLORS.border)

        box.num = box:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
        box.num:SetPoint("TOP", 0, -5)
        box.num:SetText(tostring(p))

        box.odds = box:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
        box.odds:SetPoint("BOTTOM", 0, 4)

        box.tag = box:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
        box.tag:SetPoint("TOPRIGHT", -5, -4)

        UI.pointBoxes[p] = box
    end

    -- Center Dice Pair
    UI.dicePair = Dice.CreateDicePair(stageFrame, 74, 24)
    UI.dicePair:SetPoint("TOP", 0, -90)
    UI.dicePair:SetValues(ST.lastD1, ST.lastD2)

    UI.calloutText = stageFrame:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
    UI.calloutText:SetPoint("TOP", UI.dicePair, "BOTTOM", 0, -14)

    UI.statusBanner = stageFrame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    UI.statusBanner:SetPoint("TOP", UI.calloutText, "BOTTOM", 0, -8)
    UI.statusBanner:SetWidth(500)
    UI.statusBanner:SetJustifyH("CENTER")

    -- Bottom Active Wager / Rules Strip
    local footerBox = CreateFrame("Frame", nil, stageFrame)
    footerBox:SetPoint("BOTTOMLEFT", 10, 10)
    footerBox:SetPoint("BOTTOMRIGHT", -10, 10)
    footerBox:SetHeight(32)
    ns.StyleBox(footerBox, COLORS.bgPanel, COLORS.border)

    UI.wagerFooter = footerBox:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    UI.wagerFooter:SetPoint("CENTER", 0, 0)

    self:Refresh()
    return UI.frame
end

ns.RegisterGame("CRAPS", Craps)
