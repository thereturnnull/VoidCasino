-- ============================================================================
-- VoidCasino - PvP/HighCard.lua
-- Ace-High Showdown PvP Mode (1v1 Best-of-3 & 2-40P War Elimination Rooms)
-- Powered by Core/Cards.lua, PvP/Engine.lua & PvP/MultiRoom.lua
-- ============================================================================

local ADDON_NAME, ns = ...
local COLORS = ns.COLORS
local Cards  = ns.Cards
local Net    = ns.Net
local PvP    = ns.PvP

local HighCard = {
    id                  = "HIGHCARD",
    label               = "High Card",
    tag                 = "HCard",
    isPlaceholder       = false,
    supportsMultiPlayer = true,
    rulesSummary        = "Ace-High showdown (1v1 Best-of-3 or 2-40P rooms); ties trigger War.",
}

local CFG = {
    WIN_SCORE_1V1    = 2,
    DRAW_LIMIT_SEC   = 15.0,
    HOST_RESOLVE_SEC = 18.0,
    FAILSAFE_SEC     = 22.0,
    REVEAL_1V1_SEC   = 2.20,
    REVEAL_MP_SEC    = 2.60,
    SETTLE_DELAY_SEC = 1.30,
    STAGING_PER_PAGE = 18,
    QUEUE_PER_PAGE   = 9,
    SUIT_ORDER       = { S = 4, H = 3, D = 2, C = 1 },
    SUIT_NAMES       = { S = "Spades", H = "Hearts", D = "Diamonds", C = "Clubs" },
    RANK_NAMES       = { A = "Ace", K = "King", Q = "Queen", J = "Jack" },
}

local ST = {
    matchId           = nil,
    isMultiPlayer     = false,
    phase             = "IDLE", -- "IDLE", "DRAWING", "REVEAL", "SETTLING"
    roundNum          = 1,
    stepNum           = 0,
    warCount          = 0,
    warTiedRank       = nil,
    myScore           = 0,
    oppScore          = 0,
    players           = {}, -- Canonical key-sorted roster
    roundPlayers      = {}, -- Participants in the active/just-revealed step
    drawn             = {},
    tableHighCard     = nil,
    tableLeaders      = {},
    roundStartAt      = 0,
    phaseEndAt        = 0,
    hostResolveSent   = false,
    pendingNextAction = nil, -- "WAR", "NEXT_ROUND", "WIN"
    winnerKey         = nil,
    settled           = false,
    myKey             = "",
    oppKey            = "",
    stagingPage       = 1,
    queuePage         = 1,
    calloutText       = "|cffd8b4feHIGH CARD — READY|r",
    statusText        = "|cff888899Waiting for match start...|r",
    feed              = {},
}

local UI = {
    shell          = nil,
    idleBox        = nil,
    stagingBox     = nil,
    active1v1Box   = nil,
    activeMPBox    = nil,
    -- Staging UI
    stgChanLbl     = nil,
    stgPotLbl      = nil,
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
    -- 1v1 Active UI
    v1MyNameLbl    = nil,
    v1MyScoreLbl   = nil,
    v1RoundLbl     = nil,
    v1OppScoreLbl  = nil,
    v1OppNameLbl   = nil,
    v1TimerText    = nil,
    v1CalloutLbl   = nil,
    v1StatusLbl    = nil,
    v1MyTopLbl     = nil,
    v1MyCard       = nil,
    v1MyBadge      = nil,
    v1OppTopLbl    = nil,
    v1OppCard      = nil,
    v1OppBadge     = nil,
    v1DrawBtn      = nil,
    v1FeedText     = nil,
    -- Multi-Player Active UI
    mpRoundLbl     = nil,
    mpWarLbl       = nil,
    mpPotLbl       = nil,
    mpTimerText    = nil,
    mpCalloutBox   = nil,
    mpCalloutLbl   = nil,
    mpStatusLbl    = nil,
    mpSpotWrap     = nil,
    mpSpotMyLbl    = nil,
    mpSpotMyCard   = nil,
    mpSpotMyBadge  = nil,
    mpSpotVsLbl    = nil,
    mpSpotReadyLbl = nil,
    mpSpotHiLbl    = nil,
    mpSpotHiCard   = nil,
    mpSpotHiBadge  = nil,
    mpFinWrap      = nil,
    mpFinSlots     = {},
    mpDrawBtn      = nil,
    mpSpecWrap     = nil,
    mpSpecLeaveBtn = nil,
    mpFeedText     = nil,
    mpQueueTitle   = nil,
    mpQueuePageLbl = nil,
    mpQueuePrevBtn = nil,
    mpQueueNextBtn = nil,
    mpQueueRows    = {},
    tickerFrame    = nil,
}

-- ============================================================================
-- Helpers & Deterministic Commit-Reveal Deck Engine
-- ============================================================================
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
    local txt = #ST.feed > 0 and table.concat(ST.feed, "\n") or "|cff888899Match log ready...|r"
    if UI.v1FeedText then UI.v1FeedText:SetText(txt) end
    if UI.mpFeedText then UI.mpFeedText:SetText(txt) end
end

local function FormatCardChat(card)
    if not card then return "?" end
    local r = CFG.RANK_NAMES[card.rank] or tostring(card.rank)
    local s = CFG.SUIT_NAMES[card.suit] or tostring(card.suit)
    return r .. " of " .. s
end

local function FormatCardShortColor(card)
    if not card then return "?" end
    local isRed = (card.suit == "H" or card.suit == "D")
    local col = isRed and "|cfff95c70" or "|cffd8b4fe"
    return col .. tostring(card.rank) .. tostring(card.suit) .. "|r"
end

local function FormatRankColor(card)
    if not card then return "?" end
    local isRed = (card.suit == "H" or card.suit == "D")
    local col = isRed and "|cfff95c70" or "|cffd8b4fe"
    return col .. tostring(card.rank) .. "|r"
end

local function GetMatchPot(match)
    local count = math.max(2, #ST.players)
    return (match and match.wager or 0) * count
end

local function GetPlayerByKey(key)
    for _, p in ipairs(ST.players) do
        if p.key == key then return p end
    end
    return nil
end

local function SyncAliveFlag(match, player, isAlive)
    player.alive = isAlive and true or false
    if match and match.playerByKey and match.playerByKey[player.key] then
        match.playerByKey[player.key].alive = player.alive
    end
end

local function CountAlivePlayers()
    local alive = 0
    local survivors = {}
    for _, p in ipairs(ST.players) do
        if p.alive then
            alive = alive + 1
            table.insert(survivors, p)
        end
    end
    return alive, survivors
end

local function AllAliveDrawn()
    local anyAlive = false
    for _, p in ipairs(ST.players) do
        if p.alive then
            anyAlive = true
            if not ST.drawn[p.key] then
                return false
            end
        end
    end
    return anyAlive
end

local function ClearAllCards()
    if UI.v1MyCard then UI.v1MyCard:Clear() end
    if UI.v1OppCard then UI.v1OppCard:Clear() end
    if UI.mpSpotMyCard then UI.mpSpotMyCard:Clear() end
    if UI.mpSpotHiCard then UI.mpSpotHiCard:Clear() end
    for i = 1, 4 do
        if UI.mpFinSlots[i] and UI.mpFinSlots[i].card then
            UI.mpFinSlots[i].card:Clear()
        end
    end
end

local function DealRoundCards(match)
    local deck = {}
    for _, suit in ipairs(Cards.SUITS) do
        for _, rank in ipairs(Cards.RANKS) do
            table.insert(deck, { rank = rank, suit = suit })
        end
    end

    for i = #deck, 2, -1 do
        local j = match.rng:Roll(i)
        deck[i], deck[j] = deck[j], deck[i]
    end

    ST.stepNum = ST.stepNum + 1
    ST.drawn = {}
    ST.hostResolveSent = false
    ST.tableHighCard = nil
    ST.tableLeaders = {}
    ST.roundPlayers = {}

    local idx = 1
    for _, p in ipairs(ST.players) do
        if p.alive then
            local card = deck[idx]
            idx = idx + 1
            p.roundCard = card
            p.roundRankVal = Cards.GetRankValue(card.rank, true)
            p.lastOutcome = nil
            table.insert(ST.roundPlayers, p)
        else
            p.roundCard = nil
            p.roundRankVal = 0
        end
    end

    ST.phase = "DRAWING"
    ST.roundStartAt = GetTime()

    local myP = GetPlayerByKey(ST.myKey)
    if ST.warCount > 0 then
        ST.calloutText = string.format("|cfff5c747WAR #%d — TIED ON %s!|r", ST.warCount, tostring(ST.warTiedRank or "?"))
        if ST.isMultiPlayer then
            ST.statusText = (myP and myP.alive)
                and string.format("|cfff5c747%d War finalists! Click your card or Draw War Card.|r", #ST.roundPlayers)
                or string.format("|cff888899Spectating %d War finalists...|r", #ST.roundPlayers)
        else
            ST.statusText = "|cfff5c747Tiebreaker War! Click your card or Draw War Card.|r"
        end
    else
        if ST.isMultiPlayer then
            ST.calloutText = string.format("|cffd8b4feROUND %d — %d PLAYERS DRAW|r", ST.roundNum, #ST.roundPlayers)
            ST.statusText = "|cff42d98fClick your card or Draw Card to lock in your draw!|r"
        else
            ST.calloutText = string.format("|cffd8b4feROUND %d — ACE-HIGH DRAW|r", ST.roundNum)
            ST.statusText = "|cff42d98fClick your card or Draw Card (Best-of-3).|r"
        end
    end

    HighCard:Refresh()
end

-- ============================================================================
-- Round Resolution, War Transitions & Settlement
-- ============================================================================
local function FinalizeMatchSettlement(match)
    if ST.settled then return end
    ST.settled = true

    local winKey = ST.winnerKey or ST.myKey
    local winP = GetPlayerByKey(winKey)

    if match.isMultiPlayer then
        local totalPot = GetMatchPot(match)
        local winName = winP and winP.display or "Winner"
        local cardDesc = (winP and winP.roundCard) and (" with " .. FormatCardChat(winP.roundCard)) or ""
        AnnounceChat(match, string.format("[VoidCasino] %s WINS the High Card pot of %.2f C%s!", winName, totalPot, cardDesc))
        PvP:ConcludeMPMatch(winKey, string.format("High Card (%s)", winName))
    else
        local iWon = (winKey == ST.myKey)
        PvP:ConcludeMatch(iWon, false, string.format("High Card %d-%d", ST.myScore, ST.oppScore))
    end
end

local function AdvanceAfterReveal(match)
    local act = ST.pendingNextAction
    ST.pendingNextAction = nil

    if act == "WIN" then
        ST.phase = "SETTLING"
        ST.phaseEndAt = GetTime() + CFG.SETTLE_DELAY_SEC
        HighCard:Refresh()
        return
    elseif act == "WAR" then
        DealRoundCards(match)
        return
    else
        ST.roundNum = ST.roundNum + 1
        ST.warCount = 0
        ST.warTiedRank = nil
        DealRoundCards(match)
    end
end

local function Resolve1v1Round(match)
    local myP = GetPlayerByKey(ST.myKey)
    local oppP = GetPlayerByKey(ST.oppKey)
    if not myP or not oppP or not myP.roundCard or not oppP.roundCard then return end

    local myVal = myP.roundRankVal or 0
    local oppVal = oppP.roundRankVal or 0
    local stepTag = (ST.warCount > 0) and string.format("[R%d·W%d]", ST.roundNum, ST.warCount) or string.format("[R%d]", ST.roundNum)

    if myVal == oppVal then
        ST.warCount = ST.warCount + 1
        ST.warTiedRank = myP.roundCard.rank
        myP.lastOutcome = "WAR"
        oppP.lastOutcome = "WAR"
        ST.pendingNextAction = "WAR"
        ST.calloutText = string.format("|cfff5c747WAR! TIED ON %s|r", tostring(myP.roundCard.rank))
        ST.statusText = string.format("|cfff5c747Both drew %s! Advancing to War #%d...|r", myP.roundCard.rank, ST.warCount)
        AppendFeed(string.format("|cfff5c747%s|r You %s vs %s — |cfff5c747WAR!|r",
            stepTag, FormatCardShortColor(myP.roundCard), FormatCardShortColor(oppP.roundCard)))
    elseif myVal > oppVal then
        ST.myScore = ST.myScore + 1
        myP.lastOutcome = "WIN"
        oppP.lastOutcome = "LOSS"
        if ST.myScore >= CFG.WIN_SCORE_1V1 then
            ST.winnerKey = ST.myKey
            ST.pendingNextAction = "WIN"
            ST.calloutText = string.format("|cff42d98fYOU WIN THE MATCH (%d-%d)!|r", ST.myScore, ST.oppScore)
            ST.statusText = string.format("|cff42d98f%s beats %s — settling %.2f C pot...|r",
                myP.roundCard.rank, oppP.roundCard.rank, (match.wager or 0) * 2)
        else
            ST.pendingNextAction = "NEXT_ROUND"
            ST.calloutText = string.format("|cff42d98fYOU WIN ROUND %d!|r", ST.roundNum)
            ST.statusText = string.format("|cff42d98f%s beats %s! Score: %d - %d|r",
                myP.roundCard.rank, oppP.roundCard.rank, ST.myScore, ST.oppScore)
        end
        AppendFeed(string.format("|cff42d98f%s|r You %s > %s %s — You win!",
            stepTag, FormatCardShortColor(myP.roundCard), match.peerDisplay, FormatCardShortColor(oppP.roundCard)))
    else
        ST.oppScore = ST.oppScore + 1
        myP.lastOutcome = "LOSS"
        oppP.lastOutcome = "WIN"
        if ST.oppScore >= CFG.WIN_SCORE_1V1 then
            ST.winnerKey = ST.oppKey
            ST.pendingNextAction = "WIN"
            ST.calloutText = string.format("|cffe63946%s WINS (%d-%d)|r", string.upper(match.peerDisplay), ST.oppScore, ST.myScore)
            ST.statusText = string.format("|cffe63946%s beats %s — settling match...|r",
                oppP.roundCard.rank, myP.roundCard.rank)
        else
            ST.pendingNextAction = "NEXT_ROUND"
            ST.calloutText = string.format("|cffe63946%s WINS ROUND %d|r", string.upper(match.peerDisplay), ST.roundNum)
            ST.statusText = string.format("|cffe63946%s beats %s! Score: %d - %d|r",
                oppP.roundCard.rank, myP.roundCard.rank, ST.myScore, ST.oppScore)
        end
        AppendFeed(string.format("|cffe63946%s|r You %s < %s %s — %s wins",
            stepTag, FormatCardShortColor(myP.roundCard), match.peerDisplay, FormatCardShortColor(oppP.roundCard), match.peerDisplay))
    end

    ST.phase = "REVEAL"
    ST.phaseEndAt = GetTime() + CFG.REVEAL_1V1_SEC
    HighCard:Refresh()
end

local function ResolveMPRound(match, roundAlive)
    local bestVal = -1
    local leaders = {}
    for _, p in ipairs(roundAlive) do
        local v = p.roundRankVal or 0
        if v > bestVal then
            bestVal = v
            leaders = { p }
        elseif v == bestVal then
            table.insert(leaders, p)
        end
    end
    if #leaders == 0 then return end

    ST.tableLeaders = leaders
    -- Pick top suit visually for Spotlight card display when tied
    local bestSpot = leaders[1]
    for i = 2, #leaders do
        local curS = CFG.SUIT_ORDER[leaders[i].roundCard and leaders[i].roundCard.suit or "C"] or 0
        local bestS = CFG.SUIT_ORDER[bestSpot.roundCard and bestSpot.roundCard.suit or "C"] or 0
        if curS > bestS then
            bestSpot = leaders[i]
        end
    end
    ST.tableHighCard = bestSpot.roundCard

    local stepLabel = (ST.warCount > 0) and string.format("War #%d", ST.warCount) or string.format("Round %d", ST.roundNum)
    local stepTag = (ST.warCount > 0) and string.format("[W%d]", ST.warCount) or string.format("[R%d]", ST.roundNum)

    if #leaders == 1 then
        local winP = leaders[1]
        for _, p in ipairs(roundAlive) do
            if p.key == winP.key then
                p.lastOutcome = "WIN"
            else
                SyncAliveFlag(match, p, false)
                p.eliminatedStep = ST.stepNum
                p.lastOutcome = "OUT"
            end
        end

        ST.winnerKey = winP.key
        ST.pendingNextAction = "WIN"
        local winName = (winP.key == ST.myKey) and "You" or winP.display
        ST.calloutText = string.format("|cff42d98f%s WINS WITH %s!|r", string.upper(winName), tostring(winP.roundCard.rank))
        ST.statusText = string.format("|cff42d98f%s takes the %.2f C pot!|r", winName, GetMatchPot(match))
        AppendFeed(string.format("|cff42d98f%s|r %s won with %s (Pot: %.2f C)",
            stepTag, winName, FormatCardShortColor(winP.roundCard), GetMatchPot(match)))
    else
        local elimCount = 0
        local leaderNames = {}
        local leaderSet = {}
        for _, lp in ipairs(leaders) do
            leaderSet[lp.key] = true
            lp.lastOutcome = "WAR"
            table.insert(leaderNames, (lp.key == ST.myKey) and "You" or lp.display)
        end

        for _, p in ipairs(roundAlive) do
            if not leaderSet[p.key] then
                SyncAliveFlag(match, p, false)
                p.eliminatedStep = ST.stepNum
                p.lastOutcome = "OUT"
                elimCount = elimCount + 1
            end
        end

        local myP = GetPlayerByKey(ST.myKey)
        if myP and not myP.alive and not match.isSpectating then
            PvP:SettleMPElimination("Outdrawn in " .. stepLabel)
        end

        ST.warCount = ST.warCount + 1
        ST.warTiedRank = leaders[1].roundCard.rank
        ST.pendingNextAction = "WAR"

        ST.calloutText = string.format("|cfff5c747WAR! %d TIED ON %s|r", #leaders, tostring(ST.warTiedRank))
        ST.statusText = string.format("|cfff5c747%s advance to War #%d (%d eliminated)!|r",
            table.concat(leaderNames, ", "), ST.warCount, elimCount)
        AppendFeed(string.format("|cfff5c747%s|r %d-way tie on %s (%s) — %d out!",
            stepTag, #leaders, tostring(ST.warTiedRank), table.concat(leaderNames, ", "), elimCount))

        local chatNames = {}
        for _, lp in ipairs(leaders) do table.insert(chatNames, lp.display) end
        AnnounceChat(match, string.format("[VoidCasino] %s TIE on %s! %s advance to War #%d (%d eliminated).",
            stepLabel, tostring(ST.warTiedRank), table.concat(chatNames, ", "), ST.warCount, elimCount))
    end

    ST.phase = "REVEAL"
    ST.phaseEndAt = GetTime() + CFG.REVEAL_MP_SEC
    HighCard:Refresh()
end

local function ResolveRound(match)
    local active = PvP:GetActiveMatch()
    if not active or active.matchId ~= match.matchId or ST.settled or ST.phase ~= "DRAWING" then return end

    local roundAlive = {}
    for _, p in ipairs(ST.players) do
        if p.alive then
            ST.drawn[p.key] = true
            table.insert(roundAlive, p)
        end
    end
    if #roundAlive == 0 then return end

    if match.isMultiPlayer then
        ResolveMPRound(match, roundAlive)
    else
        Resolve1v1Round(match)
    end
end

local function SubmitLocalDraw(wasAuto)
    local match = PvP:GetActiveMatch()
    if not match or match.modeId ~= HighCard.id or match.phase ~= "ACTIVE" then return end
    if ST.phase ~= "DRAWING" then return end
    if match.isMultiPlayer and match.isSpectating then return end

    local myP = GetPlayerByKey(ST.myKey)
    if not myP or not myP.alive or ST.drawn[ST.myKey] then return end

    ST.drawn[ST.myKey] = true
    local actName = wasAuto and "AUTO_DRAW" or "DRAW"
    local payload = tostring(ST.stepNum)
    if match.isMultiPlayer then
        PvP:SendMPAction(actName, payload)
    else
        PvP:SendAction(actName, payload)
    end

    if AllAliveDrawn() then
        ResolveRound(match)
    else
        ST.statusText = "|cffd8b4feCard drawn! Waiting on remaining players to reveal...|r"
        HighCard:Refresh()
    end
end

-- ============================================================================
-- PvP Module Contract
-- ============================================================================
function HighCard:OnMatchStart(match)
    ST.matchId           = match.matchId
    ST.isMultiPlayer     = match.isMultiPlayer and true or false
    ST.roundNum          = 1
    ST.stepNum           = 0
    ST.warCount          = 0
    ST.warTiedRank       = nil
    ST.myScore           = 0
    ST.oppScore          = 0
    ST.drawn             = {}
    ST.roundPlayers      = {}
    ST.tableHighCard     = nil
    ST.tableLeaders      = {}
    ST.pendingNextAction = nil
    ST.winnerKey         = nil
    ST.settled           = false
    ST.feed              = {}
    ST.stagingPage       = 1
    ST.queuePage         = 1
    ST.myKey             = match.myKey or PvP.CanonicalKey(UnitName("player") or "Player")

    ClearAllCards()

    local list = {}
    if match.isMultiPlayer then
        for _, p in ipairs(match.players or {}) do
            table.insert(list, {
                key            = p.key,
                display        = p.display,
                alive          = true,
                eliminatedStep = nil,
                roundCard      = nil,
                roundRankVal   = 0,
                lastOutcome    = nil,
            })
        end
    else
        local oppKey = PvP.CanonicalKey(match.peerTarget or match.peerDisplay or "Opponent")
        if oppKey == ST.myKey then oppKey = oppKey .. "_opp" end
        ST.oppKey = oppKey
        table.insert(list, {
            key          = ST.myKey,
            display      = ns.GetMyFormattedName(),
            alive        = true,
            roundCard    = nil,
            roundRankVal = 0,
        })
        table.insert(list, {
            key          = oppKey,
            display      = match.peerDisplay,
            alive        = true,
            roundCard    = nil,
            roundRankVal = 0,
        })
    end
    table.sort(list, function(a, b) return a.key < b.key end)
    ST.players = list

    if match.isMultiPlayer then
        AppendFeed(string.format("|cff42d98f[Start]|r %d players, Single Showdown + War (Pot: %.2f C).", #ST.players, GetMatchPot(match)))
        AnnounceChat(match, string.format("[VoidCasino] High Card started! %d players, Pot: %.2f C!", #ST.players, GetMatchPot(match)))
    else
        AppendFeed(string.format("|cff42d98f[Start]|r 1v1 Best-of-3 vs %s (Ace-High, ties trigger War).", match.peerDisplay))
    end

    DealRoundCards(match)
end

function HighCard:OnAction(match, actionType, payload, senderKey)
    if not match or match.matchId ~= ST.matchId or ST.settled then return end
    local actorKey = senderKey or ST.oppKey
    local stepNum = tonumber(payload)
    if not stepNum then return end

    if stepNum == (ST.stepNum + 1) and ST.phase == "REVEAL" then
        AdvanceAfterReveal(match)
    end
    if ST.phase ~= "DRAWING" or stepNum ~= ST.stepNum then return end

    if actionType == "DRAW" or actionType == "AUTO_DRAW" then
        local p = GetPlayerByKey(actorKey)
        if not p or not p.alive then return end
        ST.drawn[actorKey] = true
        if AllAliveDrawn() then
            ResolveRound(match)
        else
            self:Refresh()
        end
    elseif actionType == "RESOLVE" then
        if match.isMultiPlayer and actorKey ~= match.hostKey then return end
        ResolveRound(match)
    end
end

function HighCard:OnPlayerForfeit(match, playerKey)
    if not match or match.matchId ~= ST.matchId or ST.settled then return end
    local target = GetPlayerByKey(playerKey)
    if not target or not target.alive then return end

    SyncAliveFlag(match, target, false)
    target.eliminatedStep = ST.stepNum
    target.lastOutcome = "FORFEIT"
    ST.drawn[playerKey] = nil
    if ST.phase == "DRAWING" then
        for i = #ST.roundPlayers, 1, -1 do
            if ST.roundPlayers[i].key == playerKey then
                table.remove(ST.roundPlayers, i)
                break
            end
        end
    end

    local disp = (target.key == ST.myKey) and "You" or target.display
    AppendFeed(string.format("|cffe63946[Forfeit]|r %s left the match — OUT!", disp))

    local aliveCount, survivors = CountAlivePlayers()
    if match.isMultiPlayer then
        AnnounceChat(match, string.format("[VoidCasino] %s forfeited and is OUT! (%d alive)", target.display, aliveCount))
    end

    if aliveCount <= 1 then
        local winP = survivors[1]
        ST.winnerKey = winP and winP.key or ST.myKey
        ST.pendingNextAction = "WIN"
        local winName = (winP and winP.key == ST.myKey) and "You" or (winP and winP.display or "Survivor")
        ST.calloutText = string.format("|cff42d98f%s WINS BY SURVIVAL!|r", string.upper(winName))
        ST.statusText = string.format("|cff42d98fSettling %.2f C pot...|r", GetMatchPot(match))
        ST.phase = "SETTLING"
        ST.phaseEndAt = GetTime() + CFG.SETTLE_DELAY_SEC
    elseif ST.phase == "DRAWING" and AllAliveDrawn() then
        ResolveRound(match)
        return
    end

    self:Refresh()
end

function HighCard:OnMatchEnd()
    ClearAllCards()
    ST.phase = "IDLE"
    ST.matchId = nil
    ST.isMultiPlayer = false
    ST.players = {}
    ST.roundPlayers = {}
    ST.drawn = {}
    ST.tableHighCard = nil
    ST.tableLeaders = {}
    ST.settled = true
    self:Refresh()
end

function HighCard:OnShow()
    self:Refresh()
end

function HighCard:OnHide()
    if ST.phase == "SETTLING" and not ST.settled then
        local m = PvP:GetActiveMatch()
        if m and m.modeId == self.id then
            FinalizeMatchSettlement(m)
        end
    end
end

-- ============================================================================
-- View Refresh (Idle / Staging / 1v1 Arena / Multi-Player Arena)
-- ============================================================================
local function RefreshStagingView(m)
    local players = m.players or {}
    local totalP = #players
    local totalPot = (m.wager or 0) * math.max(1, totalP)

    UI.stgChanLbl:SetText(string.format("|cff9d4edd%s|r  |cff888899•|r  Wager: |cffffffff%.2f C|r",
        tostring(m.channel or "GROUP"), m.wager or 0))
    UI.stgPotLbl:SetText(string.format("|cffd8b4feLive Pot: %.2f C|r  |cff888899(%d/%d Players)|r",
        totalPot, totalP, m.maxPlayers or 40))

    local canEditHost = (m.isHost and m.phase == "STAGING")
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

local function ApplyCardVisual(cardFrame, player, isDrawing, isClickable, isDimmed)
    if not cardFrame or not player then return end
    if isDrawing or not player.roundCard then
        cardFrame:SetDimmed(isDimmed and true or false)
        cardFrame:SetFaceDown(true)
        cardFrame:SetHighlight("NONE")
    else
        cardFrame:SetCard(player.roundCard)
        cardFrame:SetDimmed(isDimmed and true or false)
        if player.lastOutcome == "WIN" then
            cardFrame:SetHighlight("WIN")
        elseif player.lastOutcome == "LOSS" or player.lastOutcome == "OUT" then
            cardFrame:SetHighlight("LOSS")
        elseif player.lastOutcome == "WAR" then
            cardFrame:SetHighlight("HELD")
        else
            cardFrame:SetHighlight("NONE")
        end
    end
    cardFrame:EnableMouse(isClickable and true or false)
end

local function Refresh1v1Arena(m)
    local myP = GetPlayerByKey(ST.myKey)
    local oppP = GetPlayerByKey(ST.oppKey)
    local isDraw = (ST.phase == "DRAWING")
    local myDrawn = ST.drawn[ST.myKey] and true or false
    local oppDrawn = ST.drawn[ST.oppKey] and true or false
    local canClickDraw = (isDraw and not myDrawn)

    UI.v1MyNameLbl:SetText("|cffffffffYou|r")
    UI.v1MyScoreLbl:SetText(string.format("|cffd8b4fe%d|r", ST.myScore))
    UI.v1OppScoreLbl:SetText(string.format("|cffd8b4fe%d|r", ST.oppScore))
    UI.v1OppNameLbl:SetText(string.format("|cffffffff%s|r", m.peerDisplay))

    if ST.warCount > 0 then
        UI.v1RoundLbl:SetText(string.format("|cfff5c747ROUND %d • WAR #%d|r", ST.roundNum, ST.warCount))
    else
        UI.v1RoundLbl:SetText(string.format("|cffffffffROUND %d|r |cff888899• First to %d|r", ST.roundNum, CFG.WIN_SCORE_1V1))
    end

    UI.v1MyTopLbl:SetText("|cffffffffYou|r")
    UI.v1OppTopLbl:SetText(string.format("|cffffffff%s|r", m.peerDisplay))

    ApplyCardVisual(UI.v1MyCard, myP, isDraw, canClickDraw, false)
    ApplyCardVisual(UI.v1OppCard, oppP, isDraw, false, false)

    if isDraw then
        UI.v1MyBadge:SetText(myDrawn and "|cffd8b4feREADY|r" or "|cff42d98fClick to Draw|r")
        UI.v1OppBadge:SetText(oppDrawn and "|cffd8b4feREADY|r" or "|cfff5c747WAITING...|r")
    else
        local myOut = myP and myP.lastOutcome
        local oppOut = oppP and oppP.lastOutcome
        UI.v1MyBadge:SetText((myOut == "WIN" and "|cff42d98fWIN|r") or (myOut == "LOSS" and "|cffe63946LOSS|r") or "|cfff5c747WAR!|r")
        UI.v1OppBadge:SetText((oppOut == "WIN" and "|cff42d98fWIN|r") or (oppOut == "LOSS" and "|cffe63946LOSS|r") or "|cfff5c747WAR!|r")
    end

    UI.v1CalloutLbl:SetText(ST.calloutText)
    UI.v1StatusLbl:SetText(ST.statusText)

    if isDraw then
        local rem = math.max(0, math.ceil(CFG.DRAW_LIMIT_SEC - (GetTime() - ST.roundStartAt)))
        local col = (rem <= 5) and "|cffe63946" or "|cfff5c747"
        UI.v1TimerText:SetText(string.format("%s%ds|r", col, rem))
    else
        UI.v1TimerText:SetText("")
    end

    ns.SetButtonEnabled(UI.v1DrawBtn, canClickDraw)
    if ST.phase == "SETTLING" then
        UI.v1DrawBtn.label:SetText("Match Complete")
    elseif not isDraw then
        UI.v1DrawBtn.label:SetText((ST.pendingNextAction == "WAR") and "War Incoming..." or "Revealing...")
    elseif myDrawn then
        UI.v1DrawBtn.label:SetText("Locked In")
    else
        UI.v1DrawBtn.label:SetText((ST.warCount > 0) and "Draw War Card" or "Draw Card")
    end

    if UI.v1FeedText then
        UI.v1FeedText:SetText(#ST.feed > 0 and table.concat(ST.feed, "\n") or "|cff888899Match log ready...|r")
    end
end

local function BuildRankedSidebarList()
    local list = {}
    for _, p in ipairs(ST.players) do
        table.insert(list, p)
    end

    local activeRoundSet = {}
    for _, rp in ipairs(ST.roundPlayers) do
        activeRoundSet[rp.key] = true
    end

    if ST.phase == "DRAWING" then
        table.sort(list, function(a, b)
            if a.alive ~= b.alive then return a.alive end
            if a.alive then
                local ad = ST.drawn[a.key] and 1 or 0
                local bd = ST.drawn[b.key] and 1 or 0
                if ad ~= bd then return ad > bd end
            else
                local ae = a.eliminatedStep or 0
                local be = b.eliminatedStep or 0
                if ae ~= be then return ae > be end
            end
            return a.key < b.key
        end)
    else
        table.sort(list, function(a, b)
            local ar = activeRoundSet[a.key] and 1 or 0
            local br = activeRoundSet[b.key] and 1 or 0
            if ar ~= br then return ar > br end
            if ar == 1 then
                local av = a.roundRankVal or 0
                local bv = b.roundRankVal or 0
                if av ~= bv then return av > bv end
                local as = CFG.SUIT_ORDER[a.roundCard and a.roundCard.suit or "C"] or 0
                local bs = CFG.SUIT_ORDER[b.roundCard and b.roundCard.suit or "C"] or 0
                if as ~= bs then return as > bs end
            else
                local ae = a.eliminatedStep or 0
                local be = b.eliminatedStep or 0
                if ae ~= be then return ae > be end
            end
            return a.key < b.key
        end)
    end

    return list, activeRoundSet
end

local function RefreshMPArena(m)
    local aliveCount = CountAlivePlayers()
    local totalP = #ST.players
    local totalPot = GetMatchPot(m)
    local isDraw = (ST.phase == "DRAWING")
    local myP = GetPlayerByKey(ST.myKey)
    local myDrawn = ST.drawn[ST.myKey] and true or false
    local canClickDraw = (isDraw and myP and myP.alive and not myDrawn and not m.isSpectating)

    if ST.warCount > 0 then
        UI.mpRoundLbl:SetText(string.format("|cfff5c747WAR #%d|r  |cff888899•|r  |cfff5c747%d/%d Alive|r", ST.warCount, aliveCount, totalP))
        UI.mpWarLbl:SetText(string.format("|cfff5c747Tied on %s|r", tostring(ST.warTiedRank or "?")))
    else
        UI.mpRoundLbl:SetText(string.format("|cffffffffROUND %d|r  |cff888899•|r  |cff42d98f%d/%d Alive|r", ST.roundNum, aliveCount, totalP))
        UI.mpWarLbl:SetText("|cff888899Ace-High|r")
    end
    UI.mpPotLbl:SetText(string.format("|cffd8b4fePot: %.2f C|r", totalPot))

    if isDraw then
        local rem = math.max(0, math.ceil(CFG.DRAW_LIMIT_SEC - (GetTime() - ST.roundStartAt)))
        local col = (rem <= 5) and "|cffe63946" or "|cfff5c747"
        UI.mpTimerText:SetText(string.format("%s%ds|r", col, rem))
    else
        UI.mpTimerText:SetText("")
    end

    if ST.warCount > 0 then
        ns.StyleBox(UI.mpCalloutBox, COLORS.goldDim, COLORS.gold)
    else
        ns.StyleBox(UI.mpCalloutBox, COLORS.bgPanel, COLORS.purpleBright)
    end
    UI.mpCalloutLbl:SetText(ST.calloutText)
    UI.mpStatusLbl:SetText(ST.statusText)

    -- Dynamic Showcase: Finalist Showdown (2-4 active round players) vs Spotlight (5+ players)
    local roundCount = #ST.roundPlayers
    local useFinalists = (roundCount >= 2 and roundCount <= 4)

    if useFinalists then
        UI.mpSpotWrap:Hide()
        UI.mpFinWrap:Show()

        local slotW = (roundCount <= 3) and 112 or 106
        local gap = 12
        local totalW = roundCount * slotW + (roundCount - 1) * gap
        local startX = -totalW / 2 + slotW / 2

        for i = 1, 4 do
            local slot = UI.mpFinSlots[i]
            local p = ST.roundPlayers[i]
            if p and i <= roundCount then
                local isMe = (p.key == ST.myKey)
                local pDrawn = ST.drawn[p.key] and true or false
                local cardClickable = (isMe and canClickDraw)
                slot:SetWidth(slotW)
                slot:ClearAllPoints()
                slot:SetPoint("CENTER", startX + (i - 1) * (slotW + gap), 0)

                slot.nameLbl:SetText(isMe and "|cff42d98fYou|r" or ("|cffffffff" .. p.display .. "|r"))
                ApplyCardVisual(slot.card, p, isDraw, cardClickable, false)

                if isDraw then
                    if isMe and not pDrawn then
                        slot.badgeLbl:SetText("|cff42d98fClick to Draw|r")
                    elseif pDrawn then
                        slot.badgeLbl:SetText("|cffd8b4feREADY|r")
                    else
                        slot.badgeLbl:SetText("|cfff5c747WAITING|r")
                    end
                else
                    local out = p.lastOutcome
                    slot.badgeLbl:SetText((out == "WIN" and "|cff42d98fWIN|r")
                        or (out == "WAR" and "|cfff5c747WAR!|r")
                        or "|cffe63946OUT|r")
                end
                slot:Show()
            else
                slot.card:Clear()
                slot:Hide()
            end
        end
    else
        UI.mpFinWrap:Hide()
        UI.mpSpotWrap:Show()

        local isSpec = m.isSpectating or not (myP and myP.alive)
        local myDimmed = isSpec and isDraw
        UI.mpSpotMyLbl:SetText(isSpec and "|cff888899You (Spectating)|r" or "|cffffffffYou|r")
        ApplyCardVisual(UI.mpSpotMyCard, myP, isDraw, canClickDraw, myDimmed)

        if isSpec then
            UI.mpSpotMyBadge:SetText((myP and myP.roundCard and not isDraw) and "|cffe63946OUT|r" or "|cff888899Eliminated|r")
        elseif isDraw then
            UI.mpSpotMyBadge:SetText(myDrawn and "|cffd8b4feREADY|r" or "|cff42d98fClick to Draw|r")
        else
            local myOut = myP and myP.lastOutcome
            UI.mpSpotMyBadge:SetText((myOut == "WIN" and "|cff42d98fWIN|r")
                or (myOut == "WAR" and "|cfff5c747WAR!|r")
                or "|cffe63946OUT|r")
        end

        local drawnCount = 0
        for _, rp in ipairs(ST.roundPlayers) do
            if ST.drawn[rp.key] then drawnCount = drawnCount + 1 end
        end

        if isDraw then
            UI.mpSpotVsLbl:SetText((ST.warCount > 0) and "|cfff5c747WAR|r" or "|cff9d4eddVS|r")
            UI.mpSpotReadyLbl:SetText(string.format("|cffd8b4fe%d / %d|r\n|cff888899Ready|r", drawnCount, roundCount))
            UI.mpSpotHiLbl:SetText("|cffd8b4feTable High|r")
            UI.mpSpotHiCard:SetDimmed(false)
            UI.mpSpotHiCard:SetFaceDown(true)
            UI.mpSpotHiCard:SetHighlight("NONE")
            UI.mpSpotHiCard:EnableMouse(false)
            UI.mpSpotHiBadge:SetText("|cff888899Hidden|r")
        else
            local numLeaders = #ST.tableLeaders
            local topCard = ST.tableHighCard
            UI.mpSpotVsLbl:SetText((numLeaders > 1) and "|cfff5c747TIE!|r" or "|cff42d98fHIGH|r")
            UI.mpSpotReadyLbl:SetText(topCard and string.format("|cff888899Top Rank:|r\n|cffffffff%s|r", tostring(topCard.rank)) or "")
            if topCard then
                UI.mpSpotHiCard:SetCard(topCard)
                UI.mpSpotHiCard:SetDimmed(false)
                UI.mpSpotHiCard:SetHighlight((numLeaders > 1) and "HELD" or "WIN")
                UI.mpSpotHiCard:EnableMouse(false)
            end
            if numLeaders == 1 and ST.tableLeaders[1] then
                local lp = ST.tableLeaders[1]
                UI.mpSpotHiLbl:SetText("|cff42d98f" .. ((lp.key == ST.myKey) and "You" or lp.display) .. "|r")
                UI.mpSpotHiBadge:SetText("|cff42d98fWINNER|r")
            elseif numLeaders > 1 then
                UI.mpSpotHiLbl:SetText(string.format("|cfff5c747%d Tied on %s|r", numLeaders, tostring(topCard and topCard.rank or "?")))
                UI.mpSpotHiBadge:SetText("|cfff5c747ADVANCE TO WAR|r")
            else
                UI.mpSpotHiLbl:SetText("|cffd8b4feTable High|r")
                UI.mpSpotHiBadge:SetText("")
            end
        end
    end

    -- Bottom Draw / Spectate Controls
    if m.isSpectating then
        UI.mpDrawBtn:Hide()
        UI.mpSpecWrap:Show()
    else
        UI.mpSpecWrap:Hide()
        UI.mpDrawBtn:Show()
        ns.SetButtonEnabled(UI.mpDrawBtn, canClickDraw)
        if ST.phase == "SETTLING" then
            UI.mpDrawBtn.label:SetText("Match Complete")
        elseif not isDraw then
            UI.mpDrawBtn.label:SetText((ST.pendingNextAction == "WAR") and "War Incoming..." or "Revealing...")
        elseif myDrawn then
            UI.mpDrawBtn.label:SetText("Locked In")
        else
            UI.mpDrawBtn.label:SetText((ST.warCount > 0) and "Draw War Card" or "Draw Card")
        end
    end

    if UI.mpFeedText then
        UI.mpFeedText:SetText(#ST.feed > 0 and table.concat(ST.feed, "\n") or "|cff888899Match feed ready...|r")
    end

    -- Right Ranked Sidebar (9 rows/page)
    local ranked, activeRoundSet = BuildRankedSidebarList()
    local maxPages = math.max(1, math.ceil(#ranked / CFG.QUEUE_PER_PAGE))
    if ST.queuePage > maxPages then ST.queuePage = maxPages end
    if ST.queuePage < 1 then ST.queuePage = 1 end

    UI.mpQueueTitle:SetText(string.format("|cff9d4eddPlayers (%d Alive)|r", aliveCount))
    UI.mpQueuePageLbl:SetText(string.format("%d/%d", ST.queuePage, maxPages))
    ns.SetButtonEnabled(UI.mpQueuePrevBtn, ST.queuePage > 1)
    ns.SetButtonEnabled(UI.mpQueueNextBtn, ST.queuePage < maxPages)

    local startIdx = (ST.queuePage - 1) * CFG.QUEUE_PER_PAGE + 1
    for i = 1, CFG.QUEUE_PER_PAGE do
        local row = UI.mpQueueRows[i]
        local pIdx = startIdx + i - 1
        local p = ranked[pIdx]
        if p then
            local isMe = (p.key == ST.myKey)
            local nameStr = isMe and "You" or p.display
            row.suitIcon:Hide()
            row.right:ClearAllPoints()
            row.right:SetPoint("RIGHT", -6, 0)

            if ST.phase == "SETTLING" and p.key == ST.winnerKey then
                row.left:SetText(string.format("|cff42d98f%d. %s|r", pIdx, nameStr))
                row.right:SetText("|cff42d98fWIN|r")
                ns.StyleBox(row, COLORS.winGreenDim, COLORS.winGreen)
            elseif not isDraw and activeRoundSet[p.key] and p.roundCard then
                local card = p.roundCard
                local coords = Cards.SUIT_COORDS[card.suit] or Cards.SUIT_COORDS.S
                row.suitIcon:SetTexCoord(coords[1], coords[2], coords[3], coords[4])
                row.suitIcon:Show()
                row.right:ClearAllPoints()
                row.right:SetPoint("RIGHT", row.suitIcon, "LEFT", -3, 0)
                row.right:SetText(FormatRankColor(card))

                if p.lastOutcome == "WIN" then
                    row.left:SetText(string.format("|cff42d98f%d. %s|r", pIdx, nameStr))
                    ns.StyleBox(row, COLORS.winGreenDim, COLORS.winGreen)
                elseif p.lastOutcome == "WAR" then
                    row.left:SetText(string.format("|cfff5c747%d. %s|r", pIdx, nameStr))
                    ns.StyleBox(row, COLORS.goldDim, COLORS.gold)
                else
                    row.left:SetText(string.format("|cff888899%d. %s|r", pIdx, nameStr))
                    ns.StyleBox(row, COLORS.crashRedDim, COLORS.crashRed)
                end
            elseif not p.alive then
                row.left:SetText(string.format("|cff555566%d. %s|r", pIdx, nameStr))
                if p.lastOutcome == "FORFEIT" then
                    row.right:SetText("|cffe63946QUIT|r")
                else
                    row.right:SetText(string.format("|cff888899OUT S%d|r", p.eliminatedStep or 1))
                end
                ns.StyleBox(row, COLORS.bgMain, COLORS.border)
            else
                local ready = ST.drawn[p.key]
                row.left:SetText(string.format("%s%d.|r |cffffffff%s|r", ready and "|cffd8b4fe" or "|cff888899", pIdx, nameStr))
                row.right:SetText(ready and "|cffd8b4feREADY|r" or "|cfff5c747DRAW|r")
                ns.StyleBox(row, ready and COLORS.purpleDim or COLORS.bgInput, ready and COLORS.purpleBright or COLORS.border)
            end
            row:Show()
        else
            row:Hide()
        end
    end
end

function HighCard:GetRulesSummary()
    local maxP = (PvP.MP_CFG and PvP.MP_CFG.MAX_PLAYERS) or 40
    local bestOf = (CFG.WIN_SCORE_1V1 * 2) - 1
    return string.format("Ace-High showdown (1v1 Best-of-%d or 2–%dP War rooms); %ds draw timer.",
        bestOf, maxP, math.floor(CFG.DRAW_LIMIT_SEC))
end

function HighCard:GetRules()
    local maxP = (PvP.MP_CFG and PvP.MP_CFG.MAX_PLAYERS) or 40
    local bestOf = (CFG.WIN_SCORE_1V1 * 2) - 1
    local liveRows = nil
    local m = PvP:GetActiveMatch()
    if m and m.modeId == self.id and m.phase == "ACTIVE" and ST.phase ~= "IDLE" then
        if m.isMultiPlayer then
            local alive = CountAlivePlayers()
            liveRows = {
                { label = "Active Pod", value = string.format("Round %d%s • %d Alive", ST.roundNum, (ST.warCount > 0) and (" (War x" .. ST.warCount .. ")") or "", alive) },
            }
        else
            liveRows = {
                { label = "1v1 Match", value = string.format("Round %d%s • Score %d–%d", ST.roundNum, (ST.warCount > 0) and " (War!)" or "", ST.myScore, ST.oppScore) },
            }
        end
    end
    return {
        title    = "HIGH CARD PVP",
        subtitle = string.format("Ace-High Showdown • 1v1 Bo%d & 2–%dP War Rooms", bestOf, maxP),
        howTo    = {
            "Every alive player simultaneously draws 1 card from a fresh 52-card deck.",
            "Highest card rank wins (A > K > Q > J > 10..2); suits never break ties.",
            "Ties trigger War among tied players until a single winner claims the round or pot.",
        },
        rules    = {
            { label = "1v1 Duel Format",   value = string.format("Best-of-%d (first to %d wins)", bestOf, CFG.WIN_SCORE_1V1) },
            { label = "Multi-Player (2–" .. maxP .. "P)", value = "Single-Showdown + War elimination" },
            { label = "Deck & Tiebreak",   value = "Fresh 52-card deck/step • Ties -> War" },
            { label = "Draw Timer",        value = string.format("%ds simultaneous auto-draw", math.floor(CFG.DRAW_LIMIT_SEC)) },
        },
        live     = liveRows,
    }
end

function HighCard:Refresh()
    if not UI.shell then return end
    UI.shell:Refresh()

    local m = PvP:GetActiveMatch()
    if not m or m.modeId ~= self.id then
        UI.stagingBox:Hide()
        UI.active1v1Box:Hide()
        UI.activeMPBox:Hide()
        UI.idleBox:Show()
        return
    end

    if m.isMultiPlayer and (m.phase == "STAGING" or m.phase == "HANDSHAKE_COMMIT" or m.phase == "HANDSHAKE_REVEAL") then
        UI.idleBox:Hide()
        UI.active1v1Box:Hide()
        UI.activeMPBox:Hide()
        UI.stagingBox:Show()
        RefreshStagingView(m)
    elseif m.phase == "ACTIVE" and ST.phase ~= "IDLE" then
        UI.idleBox:Hide()
        UI.stagingBox:Hide()
        if m.isMultiPlayer then
            UI.active1v1Box:Hide()
            UI.activeMPBox:Show()
            RefreshMPArena(m)
        else
            UI.activeMPBox:Hide()
            UI.active1v1Box:Show()
            Refresh1v1Arena(m)
        end
    else
        UI.stagingBox:Hide()
        UI.active1v1Box:Hide()
        UI.activeMPBox:Hide()
        UI.idleBox:Show()
    end
end

-- ============================================================================
-- Frame Builders (Pure Texture, Zero BackdropTemplate)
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

    local rulesBox = CreateFrame("Frame", nil, leftCfg)
    rulesBox:SetPoint("TOPLEFT", 10, -52)
    rulesBox:SetSize(236, 58)
    ns.StyleBox(rulesBox, COLORS.bgInput, COLORS.border)

    local rulesLbl = rulesBox:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    rulesLbl:SetPoint("TOPLEFT", 8, -7)
    rulesLbl:SetPoint("BOTTOMRIGHT", -8, 6)
    rulesLbl:SetJustifyH("LEFT")
    rulesLbl:SetJustifyV("TOP")
    rulesLbl:SetText("|cffd8b4feSingle-Showdown + War:|r Everyone draws from a fresh 52-card deck. Highest Ace-high card wins; tied leaders advance to War!")

    local chatWrap, chatSw = ns.CreateToggleSwitch(leftCfg, "Announce in Chat", function(newState)
        PvP:UpdateMPRoomConfig(nil, newState)
    end)
    chatWrap:SetPoint("TOPLEFT", 10, -118)
    chatWrap:SetWidth(236)
    UI.stgChatWrap = chatWrap
    UI.stgChatSwitch = chatSw

    UI.stgSyncLbl = leftCfg:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    UI.stgSyncLbl:SetPoint("TOPLEFT", 10, -150)
    UI.stgSyncLbl:SetWidth(236)
    UI.stgSyncLbl:SetJustifyH("LEFT")

    UI.stgStartBtn = ns.CreateCustomButton(leftCfg, 236, 26, "Start Match", true)
    UI.stgStartBtn:SetPoint("BOTTOMLEFT", 10, 38)
    UI.stgStartBtn:SetScript("OnClick", function() PvP:StartMPRoom() end)

    UI.stgLeaveBtn = ns.CreateCustomButton(leftCfg, 236, 22, "Leave Room", false)
    UI.stgLeaveBtn.label:SetFontObject("GameFontHighlightSmall")
    UI.stgLeaveBtn:SetPoint("BOTTOMLEFT", 10, 10)
    UI.stgLeaveBtn:SetScript("OnClick", function() PvP:LeaveMPRoom() end)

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
        HighCard:Refresh()
    end)

    UI.stgPageLbl = roster:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    UI.stgPageLbl:SetPoint("RIGHT", UI.stgNextBtn, "LEFT", -6, 0)

    UI.stgPrevBtn = ns.CreateCustomButton(roster, 22, 18, "<", false)
    UI.stgPrevBtn.label:SetFontObject("GameFontHighlightSmall")
    UI.stgPrevBtn:SetPoint("RIGHT", UI.stgPageLbl, "LEFT", -6, 0)
    UI.stgPrevBtn:SetScript("OnClick", function()
        ST.stagingPage = math.max(1, ST.stagingPage - 1)
        HighCard:Refresh()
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

local function Build1v1UI(parent)
    local box = CreateFrame("Frame", nil, parent)
    box:SetAllPoints()
    box:Hide()

    local scoreBar = CreateFrame("Frame", nil, box)
    scoreBar:SetPoint("TOPLEFT", 8, -6)
    scoreBar:SetPoint("TOPRIGHT", -8, -6)
    scoreBar:SetHeight(30)
    ns.StyleBox(scoreBar, COLORS.bgMain, COLORS.border)

    UI.v1MyNameLbl = scoreBar:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    UI.v1MyNameLbl:SetPoint("LEFT", 12, 0)

    UI.v1MyScoreLbl = scoreBar:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
    UI.v1MyScoreLbl:SetPoint("CENTER", -92, 0)

    UI.v1RoundLbl = scoreBar:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    UI.v1RoundLbl:SetPoint("CENTER", 0, 0)

    UI.v1OppScoreLbl = scoreBar:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
    UI.v1OppScoreLbl:SetPoint("CENTER", 92, 0)

    UI.v1OppNameLbl = scoreBar:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    UI.v1OppNameLbl:SetPoint("RIGHT", -12, 0)

    local felt = CreateFrame("Frame", nil, box)
    felt:SetPoint("TOPLEFT", 8, -40)
    felt:SetPoint("BOTTOMRIGHT", -8, 56)
    ns.StyleBox(felt, COLORS.bgInput, COLORS.border)

    UI.v1MyCard = Cards.CreateCardFrame(felt, 70, 100)
    UI.v1MyCard:SetPoint("CENTER", -185, -2)
    UI.v1MyCard:SetOnClick(function() SubmitLocalDraw(false) end)

    UI.v1MyTopLbl = felt:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    UI.v1MyTopLbl:SetPoint("BOTTOM", UI.v1MyCard, "TOP", 0, 4)

    UI.v1MyBadge = felt:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    UI.v1MyBadge:SetPoint("TOP", UI.v1MyCard, "BOTTOM", 0, -4)

    UI.v1OppCard = Cards.CreateCardFrame(felt, 70, 100)
    UI.v1OppCard:SetPoint("CENTER", 185, -2)

    UI.v1OppTopLbl = felt:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    UI.v1OppTopLbl:SetPoint("BOTTOM", UI.v1OppCard, "TOP", 0, 4)

    UI.v1OppBadge = felt:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    UI.v1OppBadge:SetPoint("TOP", UI.v1OppCard, "BOTTOM", 0, -4)

    UI.v1TimerText = felt:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
    UI.v1TimerText:SetPoint("CENTER", 0, 38)

    UI.v1CalloutLbl = felt:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    UI.v1CalloutLbl:SetPoint("CENTER", 0, 6)

    UI.v1StatusLbl = felt:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    UI.v1StatusLbl:SetPoint("TOP", UI.v1CalloutLbl, "BOTTOM", 0, -6)
    UI.v1StatusLbl:SetWidth(240)
    UI.v1StatusLbl:SetJustifyH("CENTER")

    local bottomBar = CreateFrame("Frame", nil, box)
    bottomBar:SetPoint("BOTTOMLEFT", 8, 6)
    bottomBar:SetPoint("BOTTOMRIGHT", -8, 6)
    bottomBar:SetHeight(46)
    ns.StyleBox(bottomBar, COLORS.bgMain, COLORS.border)

    UI.v1DrawBtn = ns.CreateCustomButton(bottomBar, 156, 32, "Draw Card", true)
    UI.v1DrawBtn:SetPoint("LEFT", 10, 0)
    UI.v1DrawBtn:SetScript("OnClick", function() SubmitLocalDraw(false) end)

    UI.v1FeedText = bottomBar:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    UI.v1FeedText:SetPoint("LEFT", UI.v1DrawBtn, "RIGHT", 14, 0)
    UI.v1FeedText:SetPoint("RIGHT", -10, 0)
    UI.v1FeedText:SetJustifyH("LEFT")
    UI.v1FeedText:SetJustifyV("MIDDLE")

    return box
end

local function BuildMPUI(parent)
    local box = CreateFrame("Frame", nil, parent)
    box:SetAllPoints()
    box:Hide()

    local arena = CreateFrame("Frame", nil, box)
    arena:SetPoint("TOPLEFT", 8, -6)
    arena:SetPoint("BOTTOMRIGHT", -260, 6)
    ns.StyleBox(arena, COLORS.bgInput, COLORS.border)

    local topBar = CreateFrame("Frame", nil, arena)
    topBar:SetPoint("TOPLEFT", 6, -6)
    topBar:SetPoint("TOPRIGHT", -6, -6)
    topBar:SetHeight(24)
    ns.StyleBox(topBar, COLORS.bgMain, COLORS.border)

    UI.mpRoundLbl = topBar:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    UI.mpRoundLbl:SetPoint("LEFT", 8, 0)

    UI.mpWarLbl = topBar:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    UI.mpWarLbl:SetPoint("CENTER", -10, 0)

    UI.mpPotLbl = topBar:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    UI.mpPotLbl:SetPoint("RIGHT", -42, 0)

    UI.mpTimerText = topBar:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    UI.mpTimerText:SetPoint("RIGHT", -8, 0)

    UI.mpCalloutBox = CreateFrame("Frame", nil, arena)
    UI.mpCalloutBox:SetPoint("TOPLEFT", 6, -34)
    UI.mpCalloutBox:SetPoint("TOPRIGHT", -6, -34)
    UI.mpCalloutBox:SetHeight(40)
    ns.StyleBox(UI.mpCalloutBox, COLORS.bgPanel, COLORS.purpleBright)

    UI.mpCalloutLbl = UI.mpCalloutBox:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    UI.mpCalloutLbl:SetPoint("TOP", 0, -5)

    UI.mpStatusLbl = UI.mpCalloutBox:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    UI.mpStatusLbl:SetPoint("TOP", UI.mpCalloutLbl, "BOTTOM", 0, -3)
    UI.mpStatusLbl:SetPoint("LEFT", 6, 0)
    UI.mpStatusLbl:SetPoint("RIGHT", -6, 0)
    UI.mpStatusLbl:SetJustifyH("CENTER")

    local bottomBar = CreateFrame("Frame", nil, arena)
    bottomBar:SetPoint("BOTTOMLEFT", 6, 6)
    bottomBar:SetPoint("BOTTOMRIGHT", -6, 6)
    bottomBar:SetHeight(54)
    ns.StyleBox(bottomBar, COLORS.bgMain, COLORS.border)

    UI.mpDrawBtn = ns.CreateCustomButton(bottomBar, 142, 34, "Draw Card", true)
    UI.mpDrawBtn:SetPoint("LEFT", 8, 0)
    UI.mpDrawBtn:SetScript("OnClick", function() SubmitLocalDraw(false) end)

    local specWrap = CreateFrame("Frame", nil, bottomBar)
    specWrap:SetPoint("LEFT", 8, 0)
    specWrap:SetSize(142, 42)
    specWrap:Hide()
    UI.mpSpecWrap = specWrap

    local specTxt = specWrap:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    specTxt:SetPoint("TOP", 0, -2)
    specTxt:SetText("|cfff5c747Spectating|r")

    UI.mpSpecLeaveBtn = ns.CreateCustomButton(specWrap, 128, 22, "Leave Match", false)
    UI.mpSpecLeaveBtn.label:SetFontObject("GameFontHighlightSmall")
    UI.mpSpecLeaveBtn:SetPoint("BOTTOM", 0, 2)
    UI.mpSpecLeaveBtn:SetScript("OnClick", function() PvP:LeaveMPRoom() end)

    UI.mpFeedText = bottomBar:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    UI.mpFeedText:SetPoint("LEFT", UI.mpDrawBtn, "RIGHT", 10, 0)
    UI.mpFeedText:SetPoint("RIGHT", -8, 0)
    UI.mpFeedText:SetJustifyH("LEFT")
    UI.mpFeedText:SetJustifyV("MIDDLE")

    local felt = CreateFrame("Frame", nil, arena)
    felt:SetPoint("TOPLEFT", 6, -78)
    felt:SetPoint("BOTTOMRIGHT", -6, 64)
    ns.StyleBox(felt, COLORS.bgPanel, COLORS.border)

    -- Sub-view A: Spotlight Showcase (5+ players)
    local spotWrap = CreateFrame("Frame", nil, felt)
    spotWrap:SetAllPoints()
    UI.mpSpotWrap = spotWrap

    UI.mpSpotMyCard = Cards.CreateCardFrame(spotWrap, 64, 90)
    UI.mpSpotMyCard:SetPoint("CENTER", -122, -1)
    UI.mpSpotMyCard:SetOnClick(function() SubmitLocalDraw(false) end)

    UI.mpSpotMyLbl = spotWrap:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    UI.mpSpotMyLbl:SetPoint("BOTTOM", UI.mpSpotMyCard, "TOP", 0, 3)

    UI.mpSpotMyBadge = spotWrap:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    UI.mpSpotMyBadge:SetPoint("TOP", UI.mpSpotMyCard, "BOTTOM", 0, -3)

    UI.mpSpotVsLbl = spotWrap:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
    UI.mpSpotVsLbl:SetPoint("CENTER", 0, 14)

    UI.mpSpotReadyLbl = spotWrap:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    UI.mpSpotReadyLbl:SetPoint("TOP", UI.mpSpotVsLbl, "BOTTOM", 0, -4)
    UI.mpSpotReadyLbl:SetJustifyH("CENTER")

    UI.mpSpotHiCard = Cards.CreateCardFrame(spotWrap, 64, 90)
    UI.mpSpotHiCard:SetPoint("CENTER", 122, -1)

    UI.mpSpotHiLbl = spotWrap:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    UI.mpSpotHiLbl:SetPoint("BOTTOM", UI.mpSpotHiCard, "TOP", 0, 3)

    UI.mpSpotHiBadge = spotWrap:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    UI.mpSpotHiBadge:SetPoint("TOP", UI.mpSpotHiCard, "BOTTOM", 0, -3)

    -- Sub-view B: Finalist Showdown (2-4 players & War rounds)
    local finWrap = CreateFrame("Frame", nil, felt)
    finWrap:SetAllPoints()
    finWrap:Hide()
    UI.mpFinWrap = finWrap

    for i = 1, 4 do
        local slot = CreateFrame("Frame", nil, finWrap)
        slot:SetSize(106, 126)

        slot.card = Cards.CreateCardFrame(slot, 64, 90)
        slot.card:SetPoint("CENTER", 0, -1)
        slot.card:SetOnClick(function() SubmitLocalDraw(false) end)

        slot.nameLbl = slot:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        slot.nameLbl:SetPoint("BOTTOM", slot.card, "TOP", 0, 3)
        slot.nameLbl:SetWidth(104)
        slot.nameLbl:SetJustifyH("CENTER")

        slot.badgeLbl = slot:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
        slot.badgeLbl:SetPoint("TOP", slot.card, "BOTTOM", 0, -3)

        slot:Hide()
        UI.mpFinSlots[i] = slot
    end

    -- Right Ranked Sidebar (9 rows/page)
    local sidebar = CreateFrame("Frame", nil, box)
    sidebar:SetPoint("TOPLEFT", arena, "TOPRIGHT", 6, 0)
    sidebar:SetPoint("BOTTOMRIGHT", -8, 6)
    ns.StyleBox(sidebar, COLORS.bgMain, COLORS.border)

    UI.mpQueueTitle = sidebar:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    UI.mpQueueTitle:SetPoint("TOPLEFT", 8, -8)

    UI.mpQueueNextBtn = ns.CreateCustomButton(sidebar, 20, 18, ">", false)
    UI.mpQueueNextBtn.label:SetFontObject("GameFontHighlightSmall")
    UI.mpQueueNextBtn:SetPoint("TOPRIGHT", -6, -6)
    UI.mpQueueNextBtn:SetScript("OnClick", function()
        ST.queuePage = ST.queuePage + 1
        HighCard:Refresh()
    end)

    UI.mpQueuePageLbl = sidebar:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    UI.mpQueuePageLbl:SetPoint("RIGHT", UI.mpQueueNextBtn, "LEFT", -4, 0)

    UI.mpQueuePrevBtn = ns.CreateCustomButton(sidebar, 20, 18, "<", false)
    UI.mpQueuePrevBtn.label:SetFontObject("GameFontHighlightSmall")
    UI.mpQueuePrevBtn:SetPoint("RIGHT", UI.mpQueuePageLbl, "LEFT", -4, 0)
    UI.mpQueuePrevBtn:SetScript("OnClick", function()
        ST.queuePage = math.max(1, ST.queuePage - 1)
        HighCard:Refresh()
    end)

    for i = 1, CFG.QUEUE_PER_PAGE do
        local row = CreateFrame("Frame", nil, sidebar)
        row:SetPoint("TOPLEFT", 6, -30 - (i - 1) * 23)
        row:SetPoint("TOPRIGHT", -6, -30 - (i - 1) * 23)
        row:SetHeight(21)
        ns.StyleBox(row, COLORS.bgInput, COLORS.border)

        row.left = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        row.left:SetPoint("LEFT", 6, 0)
        row.left:SetPoint("RIGHT", -64, 0)
        row.left:SetJustifyH("LEFT")

        row.suitIcon = row:CreateTexture(nil, "ARTWORK")
        row.suitIcon:SetSize(12, 12)
        row.suitIcon:SetPoint("RIGHT", -6, 0)
        row.suitIcon:SetTexture(Cards.SUIT_TEXTURE)
        row.suitIcon:Hide()

        row.right = row:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
        row.right:SetPoint("RIGHT", -6, 0)

        row:Hide()
        UI.mpQueueRows[i] = row
    end

    return box
end

function HighCard:Build(parent)
    local shell = PvP:BuildMatchShell(parent, self)
    UI.shell = shell

    local idleBox = ns.CreatePlaceholderView(
        shell.body,
        "HIGH CARD PVP",
        "|cffd8b4feAce-High Showdown — 1v1 Best-of-3 & 2-40P Group Rooms|r",
        {
            "Fresh 52-card Commit-Reveal deck every round; Ace is high (A > K > Q > J > 10..2).",
            "1v1 duels play Best-of-3; 2-40P group rooms play Single-Showdown (tied leaders advance to War).",
            "15s simultaneous draw & reveal keeps duels and raid tables fast.",
        }
    )
    idleBox:Show()
    UI.idleBox      = idleBox
    UI.stagingBox   = BuildStagingUI(shell.body)
    UI.active1v1Box = Build1v1UI(shell.body)
    UI.activeMPBox  = BuildMPUI(shell.body)

    if not UI.tickerFrame then
        local lastUiSec = -1
        UI.tickerFrame = CreateFrame("Frame", "VoidCasinoPvPHighCardTicker", UIParent)
        UI.tickerFrame:SetScript("OnUpdate", function()
            if ST.phase == "IDLE" then return end
            local m = PvP:GetActiveMatch()
            if not m or m.modeId ~= HighCard.id or m.phase ~= "ACTIVE" then
                ST.phase = "IDLE"
                return
            end

            local now = GetTime()
            if ST.phase == "DRAWING" then
                local elapsed = now - ST.roundStartAt
                local myP = GetPlayerByKey(ST.myKey)

                if myP and myP.alive and not ST.drawn[ST.myKey] and not m.isSpectating and elapsed >= CFG.DRAW_LIMIT_SEC then
                    SubmitLocalDraw(true)
                    return
                end

                local canResolveHost = (m.isMultiPlayer and m.isHost) or (not m.isMultiPlayer)
                if canResolveHost and not ST.hostResolveSent and elapsed >= CFG.HOST_RESOLVE_SEC then
                    ST.hostResolveSent = true
                    local payload = tostring(ST.stepNum)
                    if m.isMultiPlayer then
                        PvP:SendMPAction("RESOLVE", payload)
                    else
                        PvP:SendAction("RESOLVE", payload)
                    end
                    ResolveRound(m)
                    return
                end

                if elapsed >= CFG.FAILSAFE_SEC then
                    ResolveRound(m)
                    return
                end

                local rem = math.max(0, math.ceil(CFG.DRAW_LIMIT_SEC - elapsed))
                if rem ~= lastUiSec then
                    lastUiSec = rem
                    local col = (rem <= 5) and "|cffe63946" or "|cfff5c747"
                    local timerStr = string.format("%s%ds|r", col, rem)
                    if UI.v1TimerText and UI.active1v1Box and UI.active1v1Box:IsShown() then
                        UI.v1TimerText:SetText(timerStr)
                    end
                    if UI.mpTimerText and UI.activeMPBox and UI.activeMPBox:IsShown() then
                        UI.mpTimerText:SetText(timerStr)
                    end
                end
            elseif ST.phase == "REVEAL" then
                if now >= ST.phaseEndAt then
                    AdvanceAfterReveal(m)
                end
            elseif ST.phase == "SETTLING" then
                if now >= ST.phaseEndAt and not ST.settled then
                    FinalizeMatchSettlement(m)
                end
            end
        end)
    end

    self:Refresh()
    return shell.root
end

PvP:RegisterMode(HighCard.id, HighCard)
