-- ============================================================================
-- VoidCasino - PvP/Deathroll.lua
-- Death Roll PvP Mode (1v1 Whisper Duels & 2-40P Raid/Party/Guild Last-Man-Standing)
-- ============================================================================

local ADDON_NAME, ns = ...
local COLORS = ns.COLORS
local Net    = ns.Net
local PvP    = ns.PvP

local Deathroll = {
    id                  = "DEATHROLL",
    label               = "Death Roll",
    tag                 = "DRoll",
    isPlaceholder       = false,
    supportsMultiPlayer = true,
    supportsStartCap    = true,
    rulesSummary        = "Last-Man-Standing 1v1 or 2-40P Raid/Party/Guild countdown from Start Cap to 1.",
}

local CFG = {
    ROLL_DURATION    = 0.55,
    ELIM_PAUSE_SEC   = 1.80,
    SETTLE_DELAY_SEC = 1.20,
    TURN_LIMIT_SEC   = 15.0,
    PEER_GRACE_SEC   = 18.0,
    STAGING_PER_PAGE = 18,
    QUEUE_PER_PAGE   = 9,
    CAP_PRESETS      = {
        { 100,    "100" },
        { 1000,   "1K" },
        { 10000,  "10K" },
        { 100000, "100K" },
    },
}

local ST = {
    matchId         = nil,
    isMultiPlayer   = false,
    phase           = "IDLE", -- "IDLE", "WAIT_ROLL", "ANIMATING", "ELIM_PAUSE", "SETTLING"
    startCap        = 10000,
    currentCap      = 10000,
    roundNum        = 1,
    players         = {},
    turnIndex       = 1,
    rollIndex       = 0,
    turnStartAt     = 0,
    pauseUntil      = 0,
    settleAt        = 0,
    animStartAt     = 0,
    animFromCap     = 10000,
    animTarget      = 1,
    animWasAuto     = false,
    lastRolled      = nil,
    winnerKey       = nil,
    settled         = false,
    myKey           = "",
    stagingPage     = 1,
    queuePage       = 1,
    queueAutoFollow = true,
    calloutText     = "|cffd8b4feDEATH ROLL — READY|r",
    statusText      = "|cff888899Waiting for match start...|r",
    feed            = {},
}

local UI = {
    shell          = nil,
    idleBox        = nil,
    stagingBox     = nil,
    activeBox      = nil,
    -- Staging UI
    stgChanLbl     = nil,
    stgPotLbl      = nil,
    stgCapInput    = nil,
    stgCapApply    = nil,
    stgPresets     = {},
    stgChatSwitch  = nil,
    stgChatWrap    = nil,
    stgSyncLbl     = nil,
    stgStartBtn    = nil,
    stgLeaveBtn    = nil,
    stgRosterTitle = nil,
    stgPageLbl     = nil,
    stgPrevBtn     = nil,
    stgNextBtn     = nil,
    stgSeats       = {},
    -- Active Arena UI
    roundLbl       = nil,
    potLbl         = nil,
    timerText      = nil,
    capBadge       = nil,
    rollBox        = nil,
    rollNumLbl     = nil,
    calloutLbl     = nil,
    statusLbl      = nil,
    specBanner     = nil,
    specLeaveBtn   = nil,
    rollBtn        = nil,
    turnHintLbl    = nil,
    feedText       = nil,
    -- Turn Order Sidebar
    queueTitle     = nil,
    queuePageLbl   = nil,
    queuePrevBtn   = nil,
    queueNextBtn   = nil,
    queueRows      = {},
    tickerFrame    = nil,
}

-- ============================================================================
-- Helpers
-- ============================================================================
local function FormatComma(n)
    local s = tostring(math.floor(tonumber(n) or 0))
    local k
    while true do
        s, k = string.gsub(s, "^(-?%d+)(%d%d%d)", "%1,%2")
        if k == 0 then break end
    end
    return s
end

local function AnnounceChat(match, msg)
    if not match or not match.isMultiPlayer or not match.isHost or not match.chatAnnounce then return end
    local ch = match.channel
    if ch ~= "PARTY" and ch ~= "RAID" and ch ~= "GUILD" then return end
    if not Net.CanSend(ch) then return end
    if SendChatMessage then
        SendChatMessage(msg, ch)
    end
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

local function CountAlivePlayers()
    local alive = 0
    local lastAlive = nil
    for _, p in ipairs(ST.players) do
        if p.alive then
            alive = alive + 1
            lastAlive = p
        end
    end
    return alive, lastAlive
end

local function GetCurrentRoller()
    return ST.players[ST.turnIndex]
end

local function IsMyTurn(match)
    if not match or ST.phase ~= "WAIT_ROLL" then return false end
    local cur = GetCurrentRoller()
    return cur and cur.alive and cur.key == ST.myKey
end

local function FindNextAliveIndex(fromIndex)
    local n = #ST.players
    if n == 0 then return 1 end
    for step = 1, n do
        local idx = ((fromIndex - 1 + step) % n) + 1
        if ST.players[idx] and ST.players[idx].alive then
            return idx
        end
    end
    return fromIndex
end

local function SyncQueueAutoFollow()
    if not ST.queueAutoFollow then return end
    if ST.turnIndex and ST.turnIndex >= 1 then
        ST.queuePage = math.ceil(ST.turnIndex / CFG.QUEUE_PER_PAGE)
    end
end

local function ApplyTensionStyle(box, numLbl, value, cap, isEliminated)
    if not box or not numLbl then return end
    if isEliminated then
        ns.StyleBox(box, COLORS.crashRedDim, COLORS.crashRed)
        numLbl:SetTextColor(unpack(COLORS.crashRed))
    elseif cap and cap <= 15 then
        ns.StyleBox(box, COLORS.crashRedDim, COLORS.crashRed)
        numLbl:SetTextColor(unpack(COLORS.gold))
    elseif cap and cap <= 100 then
        ns.StyleBox(box, COLORS.goldDim, COLORS.gold)
        numLbl:SetTextColor(unpack(COLORS.gold))
    else
        ns.StyleBox(box, COLORS.bgPanel, COLORS.purpleBright)
        numLbl:SetTextColor(unpack(COLORS.textLight))
    end
end

local function GetMatchPot(match)
    local count = math.max(2, #ST.players)
    return (match and match.wager or 0) * count
end

-- ============================================================================
-- Deterministic Roll Execution & Settlement
-- ============================================================================
local function StartNextEliminationRound(match)
    ST.roundNum = ST.roundNum + 1
    ST.currentCap = ST.startCap
    ST.turnIndex = FindNextAliveIndex(ST.turnIndex)
    ST.phase = "WAIT_ROLL"
    ST.turnStartAt = GetTime()
    ST.lastRolled = nil
    ST.queueAutoFollow = true
    SyncQueueAutoFollow()

    local roller = GetCurrentRoller()
    local rollerLabel = (roller and roller.key == ST.myKey) and "You" or (roller and roller.display or "Player")
    ST.calloutText = string.format("|cffd8b4feROUND %d — CAP RESET TO %s|r", ST.roundNum, FormatComma(ST.startCap))
    if roller and roller.key == ST.myKey then
        ST.statusText = string.format("|cff42d98fYour turn! Roll 1 - %s.|r", FormatComma(ST.currentCap))
    else
        ST.statusText = string.format("|cfff5c747Waiting on %s to open Round %d (1 - %s).|r", rollerLabel, ST.roundNum, FormatComma(ST.currentCap))
    end
    Deathroll:Refresh()
end

local function FinalizeMatchSettlement(match)
    if ST.settled then return end
    ST.settled = true
    local winnerKey = ST.winnerKey
    local winnerObj = nil
    for _, p in ipairs(ST.players) do
        if p.key == winnerKey then
            winnerObj = p
            break
        end
    end

    if match.isMultiPlayer then
        local totalPot = GetMatchPot(match)
        local winName = winnerObj and winnerObj.display or "Survivor"
        AnnounceChat(match, string.format("[VoidCasino] %s WINS the Death Roll pot of %.2f C!", winName, totalPot))
        PvP:ConcludeMPMatch(winnerKey, string.format("Last Survivor (%s)", winName))
    else
        local iWon = (winnerKey == ST.myKey)
        PvP:ConcludeMatch(iWon, false, "Death Roll Survivor")
    end
end

local function ResolveLandedRoll(match, rolled, prevCap, wasAuto)
    local active = PvP:GetActiveMatch()
    if not active or active.matchId ~= match.matchId or ST.settled then return end

    local roller = GetCurrentRoller()
    if not roller then return end
    local isMe = (roller.key == ST.myKey)
    local rollerName = isMe and "You" or roller.display
    local autoTag = wasAuto and " [Auto]" or ""

    ST.lastRolled = rolled
    if UI.rollNumLbl then
        UI.rollNumLbl:SetText(FormatComma(rolled))
    end

    if rolled == 1 then
        roller.alive = false
        roller.eliminatedRound = ST.roundNum
        ApplyTensionStyle(UI.rollBox, UI.rollNumLbl, 1, 1, true)

        local aliveCount, lastAlive = CountAlivePlayers()
        ST.calloutText = string.format("|cffe63946%s ROLLED 1 — ELIMINATED!|r", string.upper(rollerName))
        AppendFeed(string.format("|cffe63946[R%d]|r %s rolled 1/%s%s — OUT!", ST.roundNum, rollerName, FormatComma(prevCap), autoTag))

        if match.isMultiPlayer then
            AnnounceChat(match, string.format("[VoidCasino] %s rolled 1 and is ELIMINATED! (%d alive, Cap resets to %s)",
                roller.display, aliveCount, FormatComma(ST.startCap)))
            if isMe and not match.isSpectating then
                PvP:SettleMPElimination("Rolled 1")
            end
        end

        if aliveCount <= 1 then
            ST.winnerKey = lastAlive and lastAlive.key or ST.myKey
            local winName = (lastAlive and lastAlive.key == ST.myKey) and "You" or (lastAlive and lastAlive.display or "Survivor")
            ST.statusText = string.format("|cff42d98f%s survived and wins %.2f C!|r", winName, GetMatchPot(match))
            ST.phase = "SETTLING"
            ST.settleAt = GetTime() + CFG.SETTLE_DELAY_SEC
        else
            ST.statusText = string.format("|cfff5c747%d survivors remain — resetting cap to %s...|r", aliveCount, FormatComma(ST.startCap))
            ST.phase = "ELIM_PAUSE"
            ST.pauseUntil = GetTime() + CFG.ELIM_PAUSE_SEC
        end
        Deathroll:Refresh()
        return
    end

    -- Survived roll (> 1)
    ST.currentCap = rolled
    ApplyTensionStyle(UI.rollBox, UI.rollNumLbl, rolled, rolled, false)
    AppendFeed(string.format("|cffd8b4fe[R%d]|r %s rolled %s/%s%s", ST.roundNum, rollerName, FormatComma(rolled), FormatComma(prevCap), autoTag))

    ST.turnIndex = FindNextAliveIndex(ST.turnIndex)
    ST.phase = "WAIT_ROLL"
    ST.turnStartAt = GetTime()
    ST.queueAutoFollow = true
    SyncQueueAutoFollow()

    local nextP = GetCurrentRoller()
    local nextName = (nextP and nextP.key == ST.myKey) and "You" or (nextP and nextP.display or "Next")
    ST.calloutText = string.format("|cffffffff%s|r rolled |cffd8b4fe%s|r!", rollerName, FormatComma(rolled))
    if nextP and nextP.key == ST.myKey then
        ST.statusText = string.format("|cff42d98fYour turn! Roll 1 - %s.|r", FormatComma(ST.currentCap))
    else
        ST.statusText = string.format("|cff888899%s's turn to roll 1 - %s.|r", nextName, FormatComma(ST.currentCap))
    end
    Deathroll:Refresh()
end

local function PerformDeterministicRoll(match, idx, wasAuto)
    ST.rollIndex = idx
    local cap = ST.currentCap
    local rolled = match.rng:Roll(cap)

    ST.animFromCap = cap
    ST.animTarget  = rolled
    ST.animWasAuto = wasAuto and true or false
    ST.animStartAt = GetTime()
    ST.phase       = "ANIMATING"

    local roller = GetCurrentRoller()
    local rollerName = (roller and roller.key == ST.myKey) and "You" or (roller and roller.display or "Player")
    ST.calloutText = string.format("|cffd8b4fe%s ROLLING 1 - %s...|r", string.upper(rollerName), FormatComma(cap))
    ST.statusText = wasAuto and "|cfff5c747Turn timer expired — auto-rolling...|r" or "|cff888899Dice tumbling...|r"
    Deathroll:Refresh()
end

local function TriggerLocalRoll(wasAuto)
    local match = PvP:GetActiveMatch()
    if not match or match.modeId ~= Deathroll.id or match.phase ~= "ACTIVE" then return end
    if not IsMyTurn(match) then return end

    local nextIdx = ST.rollIndex + 1
    if match.isMultiPlayer then
        PvP:SendMPAction(wasAuto and "AUTO_ROLL" or "ROLL", tostring(nextIdx))
    else
        PvP:SendAction(wasAuto and "AUTO_ROLL" or "ROLL", tostring(nextIdx))
    end
    PerformDeterministicRoll(match, nextIdx, wasAuto)
end

-- ============================================================================
-- PvP Module Contract
-- ============================================================================
function Deathroll:OnMatchStart(match)
    ST.matchId       = match.matchId
    ST.isMultiPlayer = match.isMultiPlayer and true or false
    ST.startCap      = PvP.SanitizeStartCap(match.startCap or 10000)
    ST.currentCap    = ST.startCap
    ST.roundNum      = 1
    ST.rollIndex     = 0
    ST.lastRolled    = nil
    ST.winnerKey     = nil
    ST.settled       = false
    ST.feed          = {}
    ST.stagingPage   = 1
    ST.queuePage     = 1
    ST.queueAutoFollow = true
    ST.myKey         = match.myKey or PvP.CanonicalKey(UnitName("player") or "Player")

    local list = {}
    if match.isMultiPlayer then
        for _, p in ipairs(match.players or {}) do
            table.insert(list, {
                key             = p.key,
                display         = p.display,
                alive           = true,
                eliminatedRound = nil,
            })
        end
        table.sort(list, function(a, b) return a.key < b.key end)
    else
        local oppKey = PvP.CanonicalKey(match.peerTarget or match.peerDisplay or "Opponent")
        if oppKey == ST.myKey then oppKey = oppKey .. "_opp" end
        table.insert(list, { key = ST.myKey, display = ns.GetMyFormattedName(), alive = true })
        table.insert(list, { key = oppKey, display = match.peerDisplay, alive = true })
        table.sort(list, function(a, b) return a.key < b.key end)
    end

    -- Deterministic Fisher-Yates turn order shuffle using shared Commit-Reveal RNG
    for i = #list, 2, -1 do
        local j = match.rng:Roll(i)
        list[i], list[j] = list[j], list[i]
    end

    ST.players = list
    ST.turnIndex = 1
    ST.phase = "WAIT_ROLL"
    ST.turnStartAt = GetTime()

    local firstP = GetCurrentRoller()
    local firstName = (firstP and firstP.key == ST.myKey) and "You" or (firstP and firstP.display or "Player")
    ST.calloutText = string.format("|cffd8b4feROUND 1 — 1 TO %s|r", FormatComma(ST.startCap))
    if firstP and firstP.key == ST.myKey then
        ST.statusText = string.format("|cff42d98fYou roll first! Click Roll 1 - %s.|r", FormatComma(ST.currentCap))
        AppendFeed(string.format("|cff42d98f[Start]|r %d players shuffled. You roll first (1-%s).", #ST.players, FormatComma(ST.startCap)))
    else
        ST.statusText = string.format("|cfff5c747%s rolls first (1 - %s).|r", firstName, FormatComma(ST.currentCap))
        AppendFeed(string.format("|cfff5c747[Start]|r %d players shuffled. %s rolls first (1-%s).", #ST.players, firstName, FormatComma(ST.startCap)))
    end

    if match.isMultiPlayer then
        AnnounceChat(match, string.format("[VoidCasino] Death Roll started! %d players, Cap: 1-%s, Pot: %.2f C!",
            #ST.players, FormatComma(ST.startCap), GetMatchPot(match)))
    end

    self:Refresh()
end

function Deathroll:OnAction(match, actionType, payload)
    if not match or match.matchId ~= ST.matchId then return end
    if actionType ~= "ROLL" and actionType ~= "AUTO_ROLL" then return end

    local idx = tonumber(payload)
    if not idx or idx ~= (ST.rollIndex + 1) then return end

    -- Snap-finish pending animation or elimination pause if a remote roll arrives early
    if ST.phase == "ANIMATING" then
        ResolveLandedRoll(match, ST.animTarget, ST.animFromCap, ST.animWasAuto)
    end
    if ST.phase == "ELIM_PAUSE" then
        StartNextEliminationRound(match)
    end
    if ST.phase ~= "WAIT_ROLL" then return end

    PerformDeterministicRoll(match, idx, actionType == "AUTO_ROLL")
end

function Deathroll:OnPlayerForfeit(match, playerKey)
    if not match or match.matchId ~= ST.matchId or ST.settled then return end
    local targetIdx, targetPlayer = nil, nil
    for i, p in ipairs(ST.players) do
        if p.key == playerKey then
            targetIdx = i
            targetPlayer = p
            break
        end
    end
    if not targetPlayer or not targetPlayer.alive then return end

    targetPlayer.alive = false
    targetPlayer.eliminatedRound = ST.roundNum
    local nameDisp = (targetPlayer.key == ST.myKey) and "You" or targetPlayer.display
    AppendFeed(string.format("|cffe63946[Forfeit]|r %s left the pot — OUT!", nameDisp))

    local aliveCount, lastAlive = CountAlivePlayers()
    if match.isMultiPlayer then
        AnnounceChat(match, string.format("[VoidCasino] %s forfeited and is OUT! (%d alive)", targetPlayer.display, aliveCount))
    end

    if aliveCount <= 1 then
        ST.winnerKey = lastAlive and lastAlive.key or ST.myKey
        local winName = (lastAlive and lastAlive.key == ST.myKey) and "You" or (lastAlive and lastAlive.display or "Survivor")
        ST.calloutText = string.format("|cff42d98f%s WINS BY SURVIVAL!|r", string.upper(winName))
        ST.statusText = string.format("|cff42d98fSettling %.2f C pot...|r", GetMatchPot(match))
        ST.phase = "SETTLING"
        ST.settleAt = GetTime() + CFG.SETTLE_DELAY_SEC
    elseif targetIdx == ST.turnIndex and ST.phase == "WAIT_ROLL" then
        ST.turnIndex = FindNextAliveIndex(ST.turnIndex)
        ST.turnStartAt = GetTime()
        ST.queueAutoFollow = true
        SyncQueueAutoFollow()
        local nextP = GetCurrentRoller()
        local nextName = (nextP and nextP.key == ST.myKey) and "You" or (nextP and nextP.display or "Next")
        ST.statusText = string.format("|cfff5c747%s forfeited — now %s's turn (1 - %s).|r", nameDisp, nextName, FormatComma(ST.currentCap))
    end

    self:Refresh()
end

function Deathroll:OnMatchEnd()
    ST.phase = "IDLE"
    ST.matchId = nil
    ST.isMultiPlayer = false
    ST.players = {}
    ST.settled = true
    self:Refresh()
end

function Deathroll:OnShow()
    self:Refresh()
end

function Deathroll:OnHide()
    if ST.phase == "SETTLING" and not ST.settled then
        local m = PvP:GetActiveMatch()
        if m and m.modeId == self.id then
            FinalizeMatchSettlement(m)
        end
    end
end

-- ============================================================================
-- View Refresh (Idle / Staging / Active Arena)
-- ============================================================================
local function RefreshStagingView(m)
    local players = m.players or {}
    local totalP = #players
    local totalPot = (m.wager or 0) * math.max(1, totalP)

    UI.stgChanLbl:SetText(string.format("|cff9d4edd%s|r  |cff888899•|r  Wager: |cffffffff%.2f C|r",
        tostring(m.channel or "GROUP"), m.wager or 0))
    UI.stgPotLbl:SetText(string.format("|cffd8b4feLive Pot: %.2f C|r  |cff888899(%d/%d)|r",
        totalPot, totalP, m.maxPlayers or 40))

    if not UI.stgCapInput:HasFocus() then
        UI.stgCapInput:SetText(tostring(m.startCap or 10000))
    end
    local canEditHost = (m.isHost and m.phase == "STAGING")
    UI.stgCapInput:EnableMouse(canEditHost)
    UI.stgCapInput:SetAlpha(canEditHost and 1.0 or 0.55)
    ns.SetButtonEnabled(UI.stgCapApply, canEditHost)
    for _, btn in ipairs(UI.stgPresets) do
        ns.SetButtonEnabled(btn, canEditHost)
    end

    UI.stgChatSwitch:SetState(m.chatAnnounce)
    ns.SetButtonEnabled(UI.stgChatSwitch, canEditHost)
    UI.stgChatWrap:SetAlpha(canEditHost and 1.0 or 0.55)

    if m.phase == "STAGING" then
        if m.isHost then
            UI.stgSyncLbl:SetText(totalP >= 2
                and "|cff42d98fReady! Click Start Match when everyone is in.|r"
                or "|cfff5c747Waiting for at least 1 more player to join...|r")
            UI.stgStartBtn:Show()
            ns.SetButtonEnabled(UI.stgStartBtn, totalP >= 2)
            UI.stgLeaveBtn.label:SetText("Cancel Room")
        else
            UI.stgSyncLbl:SetText("|cfff5c747Joined! Waiting for Host to start the match...|r")
            UI.stgStartBtn:Hide()
            UI.stgLeaveBtn.label:SetText("Leave Room")
        end
        ns.SetButtonEnabled(UI.stgLeaveBtn, true)
    elseif m.phase == "HANDSHAKE_COMMIT" then
        local cCount = 0
        for _, p in ipairs(players) do if p.commit then cCount = cCount + 1 end end
        UI.stgSyncLbl:SetText(string.format("|cfff5c747Phase 1 Commit: %d/%d escrow locked...|r", cCount, totalP))
        UI.stgStartBtn:Hide()
        ns.SetButtonEnabled(UI.stgLeaveBtn, false)
    else
        local rCount = 0
        for _, p in ipairs(players) do if p.seed then rCount = rCount + 1 end end
        UI.stgSyncLbl:SetText(string.format("|cff42d98fPhase 2 Reveal: %d/%d seeds verified...|r", rCount, totalP))
        UI.stgStartBtn:Hide()
        ns.SetButtonEnabled(UI.stgLeaveBtn, false)
    end

    -- Paginated 3x6 Roster Grid
    local maxPages = math.max(1, math.ceil(totalP / CFG.STAGING_PER_PAGE))
    if ST.stagingPage > maxPages then ST.stagingPage = maxPages end
    if ST.stagingPage < 1 then ST.stagingPage = 1 end

    UI.stgRosterTitle:SetText(string.format("|cff9d4eddJoined Players (%d/%d)|r", totalP, m.maxPlayers or 40))
    UI.stgPageLbl:SetText(string.format("%d/%d", ST.stagingPage, maxPages))
    ns.SetButtonEnabled(UI.stgPrevBtn, ST.stagingPage > 1)
    ns.SetButtonEnabled(UI.stgNextBtn, ST.stagingPage < maxPages)

    local startIdx = (ST.stagingPage - 1) * CFG.STAGING_PER_PAGE + 1
    for i = 1, CFG.STAGING_PER_PAGE do
        local seat = UI.stgSeats[i]
        local p = players[startIdx + i - 1]
        if p then
            local isSelf = (p.key == m.myKey)
            local tag = p.isHost and " |cfff5c747[Host]|r" or (isSelf and " |cff42d98f(You)|r" or "")
            seat.text:SetText(string.format("|cff888899%d.|r |cffffffff%s|r%s", startIdx + i - 1, p.display, tag))
            ns.StyleBox(seat, isSelf and COLORS.purpleDim or COLORS.bgInput, isSelf and COLORS.purpleBright or COLORS.border)
            seat:Show()
        else
            seat:Hide()
        end
    end
end

local function RefreshActiveArena(m)
    local aliveCount = CountAlivePlayers()
    local totalP = #ST.players
    local totalPot = GetMatchPot(m)

    UI.roundLbl:SetText(string.format("|cffffffffROUND %d|r  |cff888899•|r  |cff42d98f%d/%d Alive|r", ST.roundNum, aliveCount, totalP))
    UI.potLbl:SetText(string.format("|cffd8b4fePot: %.2f C|r", totalPot))
    UI.capBadge:SetText(string.format("|cff888899ROLLING|r  |cffd8b4fe1 — %s|r", FormatComma(ST.currentCap)))

    if ST.phase == "WAIT_ROLL" then
        local rem = math.max(0, math.ceil(CFG.TURN_LIMIT_SEC - (GetTime() - ST.turnStartAt)))
        local col = (rem <= 5) and "|cffe63946" or "|cfff5c747"
        UI.timerText:SetText(string.format("%s%ds|r", col, rem))
    else
        UI.timerText:SetText("")
    end

    if ST.phase ~= "ANIMATING" then
        local shownVal = ST.lastRolled or ST.currentCap
        UI.rollNumLbl:SetText(FormatComma(shownVal))
        ApplyTensionStyle(UI.rollBox, UI.rollNumLbl, shownVal, ST.currentCap, ST.lastRolled == 1)
    end

    UI.calloutLbl:SetText(ST.calloutText)
    UI.statusLbl:SetText(ST.statusText)

    local showSpec = m.isMultiPlayer and m.isSpectating
    UI.specBanner:SetShown(showSpec and true or false)

    local cur = GetCurrentRoller()
    local myTurn = IsMyTurn(m)
    ns.SetButtonEnabled(UI.rollBtn, myTurn)

    if ST.phase == "ANIMATING" then
        UI.rollBtn.label:SetText("Rolling...")
        UI.turnHintLbl:SetText("|cff888899Resolving roll...|r")
    elseif ST.phase == "ELIM_PAUSE" then
        UI.rollBtn.label:SetText("Resetting Cap...")
        UI.turnHintLbl:SetText("|cfff5c747Next round starting...|r")
    elseif ST.phase == "SETTLING" then
        UI.rollBtn.label:SetText("Match Complete")
        UI.turnHintLbl:SetText("|cff42d98fSettling pot...|r")
    elseif myTurn then
        UI.rollBtn.label:SetText("Roll 1 - " .. FormatComma(ST.currentCap))
        UI.turnHintLbl:SetText("|cff42d98fYour roll! Avoid 1!|r")
    elseif m.isSpectating then
        UI.rollBtn.label:SetText("Spectating")
        UI.turnHintLbl:SetText("|cff888899You are eliminated|r")
    else
        local cname = cur and cur.display or "Player"
        UI.rollBtn.label:SetText(cname .. "'s Roll")
        UI.turnHintLbl:SetText(string.format("|cfff5c747Waiting on %s|r", cname))
    end

    if UI.feedText then
        UI.feedText:SetText(#ST.feed > 0 and table.concat(ST.feed, "\n") or "|cff888899Roll feed ready...|r")
    end

    -- Right Turn Order Sidebar (9 rows/page)
    local maxPages = math.max(1, math.ceil(totalP / CFG.QUEUE_PER_PAGE))
    if ST.queuePage > maxPages then ST.queuePage = maxPages end
    if ST.queuePage < 1 then ST.queuePage = 1 end

    UI.queueTitle:SetText(string.format("|cff9d4eddTurn Order (%d Alive)|r", aliveCount))
    UI.queuePageLbl:SetText(string.format("%d/%d", ST.queuePage, maxPages))
    ns.SetButtonEnabled(UI.queuePrevBtn, ST.queuePage > 1)
    ns.SetButtonEnabled(UI.queueNextBtn, ST.queuePage < maxPages)

    local startIdx = (ST.queuePage - 1) * CFG.QUEUE_PER_PAGE + 1
    for i = 1, CFG.QUEUE_PER_PAGE do
        local row = UI.queueRows[i]
        local pIdx = startIdx + i - 1
        local p = ST.players[pIdx]
        if p then
            local isCur = (pIdx == ST.turnIndex and p.alive and ST.phase ~= "SETTLING")
            local isMe = (p.key == ST.myKey)
            local nameStr = isMe and "You" or p.display
            if not p.alive then
                row.left:SetText(string.format("|cff555566%d. %s|r", pIdx, nameStr))
                row.right:SetText(string.format("|cffe63946OUT R%d|r", p.eliminatedRound or 1))
                ns.StyleBox(row, COLORS.bgMain, COLORS.border)
            elseif isCur then
                row.left:SetText(string.format("|cffd8b4fe> %d.|r |cffffffff%s|r", pIdx, nameStr))
                row.right:SetText("|cfff5c747TURN|r")
                ns.StyleBox(row, COLORS.purpleDim, COLORS.purpleBright)
            else
                row.left:SetText(string.format("|cff888899%d.|r |cffffffff%s|r", pIdx, nameStr))
                row.right:SetText("|cff42d98fALIVE|r")
                ns.StyleBox(row, COLORS.bgInput, COLORS.border)
            end
            row:Show()
        else
            row:Hide()
        end
    end
end

function Deathroll:GetRulesSummary()
    local maxP = (PvP.MP_CFG and PvP.MP_CFG.MAX_PLAYERS) or 40
    return string.format("Last-Man-Standing 1v1 or 2–%dP countdown from Start Cap to 1 • %ds turn timer.",
        maxP, math.floor(CFG.TURN_LIMIT_SEC))
end

function Deathroll:GetRules()
    local maxP = (PvP.MP_CFG and PvP.MP_CFG.MAX_PLAYERS) or 40
    local minCap = (PvP.CFG and PvP.CFG.START_CAP_MIN) or 2
    local maxCap = (PvP.CFG and PvP.CFG.START_CAP_MAX) or 1000000
    local liveRows = nil
    local m = PvP:GetActiveMatch()
    if m and m.modeId == self.id then
        local alive = CountAlivePlayers()
        local cap = m.startCap or ST.startCap
        if m.phase == "ACTIVE" and ST.phase ~= "IDLE" then
            liveRows = {
                { label = "Active Match", value = string.format("R%d • Cap 1–%s • %d/%d Alive", ST.roundNum, FormatComma(ST.currentCap), alive, math.max(2, #ST.players)) },
            }
        else
            liveRows = {
                { label = "Room Setup", value = string.format("Start Cap %s • %d Players", FormatComma(cap), math.max(1, #(m.players or {}))) },
            }
        end
    end
    return {
        title    = "DEATH ROLL PVP",
        subtitle = string.format("1v1 & 2–%dP Last-Man-Standing Countdown", maxP),
        howTo    = {
            "Players take turns rolling 1 to the current cap (starting from Host Start Cap).",
            "Each roll becomes the new cap for the next player in turn order.",
            "Rolling 1 eliminates you! In multi-player pods, the cap resets until 1 survivor wins.",
        },
        rules    = {
            { label = "Players",          value = string.format("1v1 Duels or 2–%dP Rooms", maxP) },
            { label = "Start Cap Range",  value = string.format("%s – %s (Default 10,000)", FormatComma(minCap), FormatComma(maxCap)) },
            { label = "Elimination Rule", value = "Roll 1 = eliminated; cap resets on KO" },
            { label = "Turn Timer",       value = string.format("%ds deterministic auto-roll", math.floor(CFG.TURN_LIMIT_SEC)) },
        },
        live     = liveRows,
    }
end

function Deathroll:Refresh()
    if not UI.shell then return end
    UI.shell:Refresh()

    local m = PvP:GetActiveMatch()
    if not m or m.modeId ~= self.id then
        UI.stagingBox:Hide()
        UI.activeBox:Hide()
        UI.idleBox:Show()
        return
    end

    if m.isMultiPlayer and (m.phase == "STAGING" or m.phase == "HANDSHAKE_COMMIT" or m.phase == "HANDSHAKE_REVEAL") then
        UI.idleBox:Hide()
        UI.activeBox:Hide()
        UI.stagingBox:Show()
        RefreshStagingView(m)
    elseif m.phase == "ACTIVE" and ST.phase ~= "IDLE" then
        UI.idleBox:Hide()
        UI.stagingBox:Hide()
        UI.activeBox:Show()
        RefreshActiveArena(m)
    else
        UI.stagingBox:Hide()
        UI.activeBox:Hide()
        UI.idleBox:Show()
    end
end

-- ============================================================================
-- Frame & Ticker Construction
-- ============================================================================
local function BuildStagingUI(parent)
    local box = CreateFrame("Frame", nil, parent)
    box:SetAllPoints()
    box:Hide()

    local leftCfg = CreateFrame("Frame", nil, box)
    leftCfg:SetPoint("TOPLEFT", 8, -6)
    leftCfg:SetPoint("BOTTOMLEFT", 8, 6)
    leftCfg:SetWidth(256)
    ns.StyleBox(leftCfg, COLORS.bgMain, COLORS.border)

    UI.stgChanLbl = leftCfg:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    UI.stgChanLbl:SetPoint("TOPLEFT", 10, -10)

    UI.stgPotLbl = leftCfg:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    UI.stgPotLbl:SetPoint("TOPLEFT", 10, -28)

    local capHdr = leftCfg:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    capHdr:SetPoint("TOPLEFT", 10, -52)
    capHdr:SetText("|cff888899Starting Roll Cap (2 - 1,000,000):|r")

    UI.stgCapInput = ns.CreateEditBox(leftCfg, 152, 22, "10000")
    UI.stgCapInput:SetPoint("TOPLEFT", 10, -68)

    UI.stgCapApply = ns.CreateCustomButton(leftCfg, 78, 22, "Set Cap", false)
    UI.stgCapApply.label:SetFontObject("GameFontHighlightSmall")
    UI.stgCapApply:SetPoint("LEFT", UI.stgCapInput, "RIGHT", 6, 0)
    UI.stgCapApply:SetScript("OnClick", function()
        local capVal = PvP.SanitizeStartCap(UI.stgCapInput:GetText())
        UI.stgCapInput:SetText(tostring(capVal))
        PvP:UpdateMPRoomConfig(capVal, nil)
    end)

    for idx, spec in ipairs(CFG.CAP_PRESETS) do
        local pBtn = ns.CreateCustomButton(leftCfg, 56, 20, spec[2], false)
        pBtn.label:SetFontObject("GameFontHighlightSmall")
        pBtn:SetPoint("TOPLEFT", 10 + (idx - 1) * 60, -94)
        pBtn:SetScript("OnClick", function()
            UI.stgCapInput:SetText(tostring(spec[1]))
            PvP:UpdateMPRoomConfig(spec[1], nil)
        end)
        UI.stgPresets[idx] = pBtn
    end

    local chatWrap, chatSw = ns.CreateToggleSwitch(leftCfg, "Announce in Chat", function(newState)
        PvP:UpdateMPRoomConfig(nil, newState)
    end)
    chatWrap:SetPoint("TOPLEFT", 10, -122)
    chatWrap:SetWidth(236)
    UI.stgChatWrap = chatWrap
    UI.stgChatSwitch = chatSw

    UI.stgSyncLbl = leftCfg:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    UI.stgSyncLbl:SetPoint("TOPLEFT", 10, -152)
    UI.stgSyncLbl:SetWidth(236)
    UI.stgSyncLbl:SetJustifyH("LEFT")

    UI.stgStartBtn = ns.CreateCustomButton(leftCfg, 236, 26, "Start Match", true)
    UI.stgStartBtn:SetPoint("BOTTOMLEFT", 10, 38)
    UI.stgStartBtn:SetScript("OnClick", function() PvP:StartMPRoom() end)

    UI.stgLeaveBtn = ns.CreateCustomButton(leftCfg, 236, 22, "Leave Room", false)
    UI.stgLeaveBtn.label:SetFontObject("GameFontHighlightSmall")
    UI.stgLeaveBtn:SetPoint("BOTTOMLEFT", 10, 10)
    UI.stgLeaveBtn:SetScript("OnClick", function() PvP:LeaveMPRoom() end)

    -- Right Paginated 3x6 Roster Grid
    local roster = CreateFrame("Frame", nil, box)
    roster:SetPoint("TOPLEFT", leftCfg, "TOPRIGHT", 8, 0)
    roster:SetPoint("BOTTOMRIGHT", -8, 6)
    ns.StyleBox(roster, COLORS.bgMain, COLORS.border)

    UI.stgRosterTitle = roster:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    UI.stgRosterTitle:SetPoint("TOPLEFT", 10, -10)

    UI.stgNextBtn = ns.CreateCustomButton(roster, 22, 18, ">", false)
    UI.stgNextBtn.label:SetFontObject("GameFontHighlightSmall")
    UI.stgNextBtn:SetPoint("TOPRIGHT", -8, -7)
    UI.stgNextBtn:SetScript("OnClick", function()
        ST.stagingPage = ST.stagingPage + 1
        Deathroll:Refresh()
    end)

    UI.stgPageLbl = roster:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    UI.stgPageLbl:SetPoint("RIGHT", UI.stgNextBtn, "LEFT", -6, 0)

    UI.stgPrevBtn = ns.CreateCustomButton(roster, 22, 18, "<", false)
    UI.stgPrevBtn.label:SetFontObject("GameFontHighlightSmall")
    UI.stgPrevBtn:SetPoint("RIGHT", UI.stgPageLbl, "LEFT", -6, 0)
    UI.stgPrevBtn:SetScript("OnClick", function()
        ST.stagingPage = math.max(1, ST.stagingPage - 1)
        Deathroll:Refresh()
    end)

    for i = 1, CFG.STAGING_PER_PAGE do
        local col = (i - 1) % 3
        local row = math.floor((i - 1) / 3)
        local seat = CreateFrame("Frame", nil, roster)
        seat:SetSize(160, 34)
        seat:SetPoint("TOPLEFT", 10 + col * 166, -34 - row * 38)
        ns.StyleBox(seat, COLORS.bgInput, COLORS.border)

        seat.text = seat:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        seat.text:SetPoint("LEFT", 7, 0)
        seat.text:SetPoint("RIGHT", -5, 0)
        seat.text:SetJustifyH("LEFT")
        seat:Hide()
        UI.stgSeats[i] = seat
    end

    return box
end

local function BuildActiveUI(parent)
    local box = CreateFrame("Frame", nil, parent)
    box:SetAllPoints()
    box:Hide()

    -- Left/Center Arena
    local arena = CreateFrame("Frame", nil, box)
    arena:SetPoint("TOPLEFT", 8, -6)
    arena:SetPoint("BOTTOMRIGHT", -260, 6)
    ns.StyleBox(arena, COLORS.bgInput, COLORS.border)

    local topBar = CreateFrame("Frame", nil, arena)
    topBar:SetPoint("TOPLEFT", 6, -6)
    topBar:SetPoint("TOPRIGHT", -6, -6)
    topBar:SetHeight(24)
    ns.StyleBox(topBar, COLORS.bgMain, COLORS.border)

    UI.roundLbl = topBar:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    UI.roundLbl:SetPoint("LEFT", 8, 0)

    UI.potLbl = topBar:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    UI.potLbl:SetPoint("CENTER", 10, 0)

    UI.timerText = topBar:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    UI.timerText:SetPoint("RIGHT", -8, 0)

    local stage = CreateFrame("Frame", nil, arena)
    stage:SetPoint("TOPLEFT", 6, -34)
    stage:SetPoint("BOTTOMRIGHT", -6, 58)

    UI.capBadge = stage:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    UI.capBadge:SetPoint("TOP", 0, -4)

    UI.rollBox = CreateFrame("Frame", nil, stage)
    UI.rollBox:SetSize(224, 52)
    UI.rollBox:SetPoint("TOP", 0, -20)
    ns.StyleBox(UI.rollBox, COLORS.bgPanel, COLORS.purpleBright)

    UI.rollNumLbl = UI.rollBox:CreateFontString(nil, "OVERLAY", "GameFontNormalHuge")
    UI.rollNumLbl:SetPoint("CENTER", 0, 0)
    UI.rollNumLbl:SetText("10,000")

    UI.calloutLbl = stage:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    UI.calloutLbl:SetPoint("TOP", UI.rollBox, "BOTTOM", 0, -8)

    UI.statusLbl = stage:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    UI.statusLbl:SetPoint("TOP", UI.calloutLbl, "BOTTOM", 0, -4)
    UI.statusLbl:SetWidth(490)
    UI.statusLbl:SetJustifyH("CENTER")

    UI.specBanner = CreateFrame("Frame", nil, stage)
    UI.specBanner:SetPoint("BOTTOMLEFT", 4, 2)
    UI.specBanner:SetPoint("BOTTOMRIGHT", -4, 2)
    UI.specBanner:SetHeight(22)
    ns.StyleBox(UI.specBanner, COLORS.goldDim, COLORS.gold)
    UI.specBanner:Hide()

    local specTxt = UI.specBanner:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    specTxt:SetPoint("LEFT", 8, 0)
    specTxt:SetText("|cfff5c747ELIMINATED — Spectating remaining survivors|r")

    UI.specLeaveBtn = ns.CreateCustomButton(UI.specBanner, 86, 17, "Leave Match", false)
    UI.specLeaveBtn.label:SetFontObject("GameFontHighlightSmall")
    UI.specLeaveBtn:SetPoint("RIGHT", -4, 0)
    UI.specLeaveBtn:SetScript("OnClick", function() PvP:LeaveMPRoom() end)

    -- Bottom Action & 3-Line Feed Bar
    local bottomBar = CreateFrame("Frame", nil, arena)
    bottomBar:SetPoint("BOTTOMLEFT", 6, 6)
    bottomBar:SetPoint("BOTTOMRIGHT", -6, 6)
    bottomBar:SetHeight(48)
    ns.StyleBox(bottomBar, COLORS.bgMain, COLORS.border)

    UI.rollBtn = ns.CreateCustomButton(bottomBar, 158, 28, "Roll 1 - 10,000", true)
    UI.rollBtn.label:SetFontObject("GameFontHighlightSmall")
    UI.rollBtn:SetPoint("LEFT", 8, 6)
    UI.rollBtn:SetScript("OnClick", function() TriggerLocalRoll(false) end)

    UI.turnHintLbl = bottomBar:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    UI.turnHintLbl:SetPoint("TOPLEFT", UI.rollBtn, "BOTTOMLEFT", 2, -1)

    UI.feedText = bottomBar:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    UI.feedText:SetPoint("LEFT", UI.rollBtn, "RIGHT", 10, 0)
    UI.feedText:SetPoint("RIGHT", -6, 0)
    UI.feedText:SetJustifyH("LEFT")
    UI.feedText:SetJustifyV("MIDDLE")

    -- Right Turn Order Sidebar (9 rows/page)
    local sidebar = CreateFrame("Frame", nil, box)
    sidebar:SetPoint("TOPLEFT", arena, "TOPRIGHT", 6, 0)
    sidebar:SetPoint("BOTTOMRIGHT", -8, 6)
    ns.StyleBox(sidebar, COLORS.bgMain, COLORS.border)

    UI.queueTitle = sidebar:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    UI.queueTitle:SetPoint("TOPLEFT", 8, -8)

    UI.queueNextBtn = ns.CreateCustomButton(sidebar, 20, 18, ">", false)
    UI.queueNextBtn.label:SetFontObject("GameFontHighlightSmall")
    UI.queueNextBtn:SetPoint("TOPRIGHT", -6, -6)
    UI.queueNextBtn:SetScript("OnClick", function()
        ST.queueAutoFollow = false
        ST.queuePage = ST.queuePage + 1
        Deathroll:Refresh()
    end)

    UI.queuePageLbl = sidebar:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    UI.queuePageLbl:SetPoint("RIGHT", UI.queueNextBtn, "LEFT", -4, 0)

    UI.queuePrevBtn = ns.CreateCustomButton(sidebar, 20, 18, "<", false)
    UI.queuePrevBtn.label:SetFontObject("GameFontHighlightSmall")
    UI.queuePrevBtn:SetPoint("RIGHT", UI.queuePageLbl, "LEFT", -4, 0)
    UI.queuePrevBtn:SetScript("OnClick", function()
        ST.queueAutoFollow = false
        ST.queuePage = math.max(1, ST.queuePage - 1)
        Deathroll:Refresh()
    end)

    for i = 1, CFG.QUEUE_PER_PAGE do
        local row = CreateFrame("Frame", nil, sidebar)
        row:SetPoint("TOPLEFT", 6, -30 - (i - 1) * 23)
        row:SetPoint("TOPRIGHT", -6, -30 - (i - 1) * 23)
        row:SetHeight(21)
        ns.StyleBox(row, COLORS.bgInput, COLORS.border)

        row.left = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        row.left:SetPoint("LEFT", 6, 0)
        row.left:SetPoint("RIGHT", -48, 0)
        row.left:SetJustifyH("LEFT")

        row.right = row:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
        row.right:SetPoint("RIGHT", -6, 0)

        row:Hide()
        UI.queueRows[i] = row
    end

    return box
end

function Deathroll:Build(parent)
    local shell = PvP:BuildMatchShell(parent, self)
    UI.shell = shell

    local idleBox = ns.CreatePlaceholderView(
        shell.body,
        "DEATH ROLL PVP",
        "|cffd8b4fe1v1 Duels & 2-40P Raid / Party / Guild Last-Man-Standing|r",
        {
            "Players take turns rolling 1 to the previous roll (starting from Host Start Cap, default 10,000).",
            "Roll 1 and you're eliminated! In 3+ player pods, the cap resets after each elimination until 1 survivor wins the pot.",
            "15s turn timer with deterministic auto-roll keeps big raids moving.",
        }
    )
    idleBox:Show()
    UI.idleBox = idleBox
    UI.stagingBox = BuildStagingUI(shell.body)
    UI.activeBox  = BuildActiveUI(shell.body)

    if not UI.tickerFrame then
        local lastUiSec = -1
        local lastTumble = 0
        UI.tickerFrame = CreateFrame("Frame", "VoidCasinoPvPDeathrollTicker", UIParent)
        UI.tickerFrame:SetScript("OnUpdate", function()
            if ST.phase == "IDLE" then return end
            local m = PvP:GetActiveMatch()
            if not m or m.modeId ~= Deathroll.id or m.phase ~= "ACTIVE" then
                ST.phase = "IDLE"
                return
            end

            local now = GetTime()
            if ST.phase == "ANIMATING" then
                local elapsed = now - ST.animStartAt
                if elapsed >= CFG.ROLL_DURATION then
                    ResolveLandedRoll(m, ST.animTarget, ST.animFromCap, ST.animWasAuto)
                elseif (now - lastTumble) >= 0.05 then
                    lastTumble = now
                    if UI.rollNumLbl then
                        local fake = math.floor(ns.NextRandomFloat() * math.max(1, ST.animFromCap)) + 1
                        UI.rollNumLbl:SetText(FormatComma(fake))
                    end
                end
            elseif ST.phase == "WAIT_ROLL" then
                local elapsed = now - ST.turnStartAt
                if IsMyTurn(m) then
                    if elapsed >= CFG.TURN_LIMIT_SEC then
                        TriggerLocalRoll(true)
                        return
                    end
                else
                    if elapsed >= CFG.PEER_GRACE_SEC then
                        local nextIdx = ST.rollIndex + 1
                        if not m.isMultiPlayer then
                            PvP:SendAction("AUTO_ROLL", tostring(nextIdx))
                        elseif m.isHost then
                            PvP:SendMPAction("AUTO_ROLL", tostring(nextIdx))
                        end
                        PerformDeterministicRoll(m, nextIdx, true)
                        return
                    end
                end

                local rem = math.max(0, math.ceil(CFG.TURN_LIMIT_SEC - elapsed))
                if rem ~= lastUiSec then
                    lastUiSec = rem
                    if UI.timerText and UI.activeBox and UI.activeBox:IsShown() then
                        local col = (rem <= 5) and "|cffe63946" or "|cfff5c747"
                        UI.timerText:SetText(string.format("%s%ds|r", col, rem))
                    end
                end
            elseif ST.phase == "ELIM_PAUSE" then
                if now >= ST.pauseUntil then
                    StartNextEliminationRound(m)
                end
            elseif ST.phase == "SETTLING" then
                if now >= ST.settleAt and not ST.settled then
                    FinalizeMatchSettlement(m)
                end
            end
        end)
    end

    self:Refresh()
    return shell.root
end

PvP:RegisterMode(Deathroll.id, Deathroll)
