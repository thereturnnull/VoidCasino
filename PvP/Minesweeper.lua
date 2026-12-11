-- ============================================================================
-- VoidCasino - PvP/Minesweeper.lua
-- Russian Roulette Minesweeper PvP (1v1 Duels & 2-40P Rooms)
-- 4x4 Shrinking Minefield -> 3x3 Sudden Death (3 Mines) -> Even Pot Split
-- ============================================================================

local ADDON_NAME, ns = ...
local COLORS = ns.COLORS
local Net    = ns.Net
local PvP    = ns.PvP

local Minesweeper = {
    id                  = "MINESWEEPER",
    label               = "Minesweeper",
    tag                 = "Mines",
    isPlaceholder       = false,
    supportsMultiPlayer = true,
    supportsMineCount   = true,
    rulesSummary        = "4x4 shrinking minefield (1v1 or 2-40P) with 3x3 Sudden Death tiebreaker.",
}

local CFG = {
    PICK_LIMIT_SEC   = 15.0,
    HOST_RESOLVE_SEC = 18.0,
    FAILSAFE_SEC     = 22.0,
    REVEAL_SEC       = 2.40,
    SETTLE_DELAY_SEC = 1.40,
    MAIN_DIM         = 4,
    SD_DIM           = 3,
    SD_MINES         = 3,
    STAGING_PER_PAGE = 18,
    QUEUE_PER_PAGE   = 9,
    MINE_PRESETS     = {
        { 3, "3 (19%)" },
        { 4, "4 (25%)" },
        { 6, "6 (38%)" },
        { 8, "8 (50%)" },
    },
}

local ST = {
    matchId           = nil,
    isMultiPlayer     = false,
    phase             = "IDLE", -- "IDLE", "PICKING", "REVEAL", "SETTLING"
    configMines       = 4,
    gridDim           = 4,
    isSuddenDeath     = false,
    boardNum          = 1,
    roundNum          = 1,
    tiles             = {},
    players           = {},
    picks             = {},
    roundStartAt      = 0,
    phaseEndAt        = 0,
    hostResolveSent   = false,
    pendingNextAction = nil, -- "NEXT_ROUND", "RELOAD", "SUDDEN_DEATH", "WIN", "SPLIT"
    winnerKeys        = {},
    settled           = false,
    myKey             = "",
    oppKey            = "",
    stagingPage       = 1,
    queuePage         = 1,
    calloutText       = "|cffd8b4feMINESWEEPER — READY|r",
    statusText        = "|cff888899Waiting for match start...|r",
    feed              = {},
}

local UI = {
    shell          = nil,
    idleBox        = nil,
    stagingBox     = nil,
    activeBox      = nil,
    -- Staging UI
    stgChanLbl     = nil,
    stgPotLbl      = nil,
    stgMineInput   = nil,
    stgMineApply   = nil,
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
    riskLbl        = nil,
    potLbl         = nil,
    timerText      = nil,
    gridWrap       = nil,
    tiles          = {},
    calloutBox     = nil,
    calloutLbl     = nil,
    statusLbl      = nil,
    lockCard       = nil,
    lockLbl        = nil,
    boardStatsLbl  = nil,
    specBanner     = nil,
    specLeaveBtn   = nil,
    feedBox        = nil,
    feedText       = nil,
    lastLayoutDim  = nil,
    lastLayoutSD   = nil,
    -- Sidebar
    queueTitle     = nil,
    queuePageLbl   = nil,
    queuePrevBtn   = nil,
    queueNextBtn   = nil,
    queueRows      = {},
    tickerFrame    = nil,
}

-- ============================================================================
-- Helpers & Deterministic Board / Auto-Pick Engine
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
    while #ST.feed > 4 do
        table.remove(ST.feed)
    end
    if UI.feedText then
        UI.feedText:SetText(table.concat(ST.feed, "\n"))
    end
end

local function TileLabel(idx, dim)
    local d = dim or ST.gridDim or 4
    local zero = idx - 1
    local row = math.floor(zero / d) + 1
    local col = (zero % d) + 1
    return string.char(64 + col) .. tostring(row)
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

local function CountHiddenStats()
    local hiddenMines, hiddenSafe, hiddenTotal = 0, 0, 0
    local total = ST.gridDim * ST.gridDim
    for i = 1, total do
        local t = ST.tiles[i]
        if t and t.state == "HIDDEN" then
            hiddenTotal = hiddenTotal + 1
            if t.isMine then
                hiddenMines = hiddenMines + 1
            else
                hiddenSafe = hiddenSafe + 1
            end
        end
    end
    return hiddenMines, hiddenSafe, hiddenTotal
end

local function AllAlivePicked()
    local anyAlive = false
    for _, p in ipairs(ST.players) do
        if p.alive then
            anyAlive = true
            if not ST.picks[p.key] then
                return false
            end
        end
    end
    return anyAlive
end

local function GenerateBoard(rng, dim, mineCount)
    local total = dim * dim
    local mines = math.max(1, math.min(total - 1, math.floor(tonumber(mineCount) or 4)))
    local order = {}
    for i = 1, total do
        order[i] = i
    end
    for i = total, 2, -1 do
        local j = rng:Roll(i)
        order[i], order[j] = order[j], order[i]
    end
    local mineSet = {}
    for i = 1, mines do
        mineSet[order[i]] = true
    end
    ST.tiles = {}
    for i = 1, total do
        ST.tiles[i] = {
            isMine      = mineSet[i] and true or false,
            state       = "HIDDEN", -- "HIDDEN", "SAFE", "BOOM", "REVEALED_MINE"
            pickers     = {},
            roundPicked = nil,
        }
    end
end

local function ComputeDeterministicAutoPick(verifiedHash, roundNum, playerKey)
    local unrevealed = {}
    local total = ST.gridDim * ST.gridDim
    for i = 1, total do
        if ST.tiles[i] and ST.tiles[i].state == "HIDDEN" then
            table.insert(unrevealed, i)
        end
    end
    if #unrevealed == 0 then return 1 end
    local seedStr = tostring(verifiedHash or ST.matchId or "VC") .. ":AUTO:" .. tostring(roundNum) .. ":" .. tostring(playerKey)
    local h = Net.HashString32(seedStr)
    local num = tonumber(h, 16) or 0
    return unrevealed[(num % #unrevealed) + 1]
end

local function LayoutGrid(dim)
    if not UI.gridWrap then return end
    local d = (dim == 3) and 3 or 4
    local tileSize = (d == 3) and 58 or 44
    local gap = (d == 3) and 6 or 4
    local pad = (d == 3) and 5 or 4
    local total = d * d
    UI.lastLayoutDim = d
    UI.lastLayoutSD = ST.isSuddenDeath and true or false

    if ST.isSuddenDeath then
        ns.StyleBox(UI.gridWrap, COLORS.crashRedDim, COLORS.crashRed)
    else
        ns.StyleBox(UI.gridWrap, COLORS.bgMain, COLORS.purpleBright)
    end

    for i = 1, 16 do
        local btn = UI.tiles[i]
        if btn then
            if i <= total then
                local row = math.floor((i - 1) / d)
                local col = (i - 1) % d
                btn:SetSize(tileSize, tileSize)
                btn:ClearAllPoints()
                btn:SetPoint("TOPLEFT", pad + col * (tileSize + gap), -pad - row * (tileSize + gap))
                btn.coordLbl:SetText(TileLabel(i, d))
                btn:Show()
            else
                btn:Hide()
            end
        end
    end
end

-- ============================================================================
-- Round Resolution, Sudden Death & Settlement
-- ============================================================================
local function FinalizeMatchSettlement(match)
    if ST.settled then return end
    ST.settled = true

    if ST.pendingNextAction == "SPLIT" then
        local keys = ST.winnerKeys or {}
        if match.isMultiPlayer then
            local totalPot = GetMatchPot(match)
            local share = (#keys > 0) and (math.floor((totalPot / #keys) * 100 + 1e-6) / 100) or 0
            local names = {}
            for _, k in ipairs(keys) do
                local p = GetPlayerByKey(k)
                table.insert(names, p and p.display or ns.FormatPlayerName(k))
            end
            AnnounceChat(match, string.format("[VoidCasino] Sudden Death TIE! %s split the %.2f C pot (%.2f C each)!",
                table.concat(names, ", "), totalPot, share))
            PvP:ConcludeMPMatchSplit(keys, "Sudden Death Split")
        else
            PvP:ConcludeMatch(false, true, "Sudden Death Tie — Pot Split")
        end
        return
    end

    local winnerKey = (ST.winnerKeys and ST.winnerKeys[1]) or ST.myKey
    local winnerObj = GetPlayerByKey(winnerKey)
    if match.isMultiPlayer then
        local totalPot = GetMatchPot(match)
        local winName = winnerObj and winnerObj.display or "Survivor"
        AnnounceChat(match, string.format("[VoidCasino] %s WINS the Minesweeper pot of %.2f C!", winName, totalPot))
        PvP:ConcludeMPMatch(winnerKey, string.format("Last Survivor (%s)", winName))
    else
        local iWon = (winnerKey == ST.myKey)
        PvP:ConcludeMatch(iWon, false, "Minesweeper Survivor")
    end
end

local function BeginPickingRound()
    ST.picks = {}
    ST.phase = "PICKING"
    ST.roundStartAt = GetTime()
    ST.hostResolveSent = false

    local hm, _, ht = CountHiddenStats()
    local pct = (ht > 0) and math.floor((hm / ht) * 100 + 0.5) or 0
    local myP = GetPlayerByKey(ST.myKey)
    if ST.isSuddenDeath then
        ST.calloutText = string.format("|cffe63946SUDDEN DEATH — R%d (3x3)|r", ST.roundNum)
    else
        ST.calloutText = string.format("|cffd8b4feROUND %d — %d/%d MINES (%d%%)|r", ST.roundNum, hm, ht, pct)
    end

    if myP and myP.alive then
        ST.statusText = "|cff42d98fClick an unrevealed ? tile to lock in your pick!|r"
    else
        ST.statusText = "|cff888899Spectating remaining players...|r"
    end
    Minesweeper:Refresh()
end

local function AdvanceAfterReveal(match)
    local act = ST.pendingNextAction
    ST.pendingNextAction = nil

    if act == "WIN" or act == "SPLIT" then
        ST.phase = "SETTLING"
        ST.phaseEndAt = GetTime() + CFG.SETTLE_DELAY_SEC
        Minesweeper:Refresh()
        return
    elseif act == "SUDDEN_DEATH" then
        ST.isSuddenDeath = true
        ST.gridDim = CFG.SD_DIM
        ST.boardNum = ST.boardNum + 1
        ST.roundNum = ST.roundNum + 1
        GenerateBoard(match.rng, CFG.SD_DIM, CFG.SD_MINES)
        LayoutGrid(CFG.SD_DIM)
        local aliveCount = CountAlivePlayers()
        AppendFeed(string.format("|cfff5c747[SD]|r 3x3 Sudden Death! %d finalists, 3 mines (33%%).", aliveCount))
        AnnounceChat(match, string.format("[VoidCasino] SUDDEN DEATH! %d finalists move to a 3x3 grid with 3 mines!", aliveCount))
        BeginPickingRound()
        return
    elseif act == "RELOAD" then
        ST.boardNum = ST.boardNum + 1
        ST.roundNum = ST.roundNum + 1
        local mines = ST.isSuddenDeath and CFG.SD_MINES or ST.configMines
        GenerateBoard(match.rng, ST.gridDim, mines)
        LayoutGrid(ST.gridDim)
        AppendFeed(string.format("|cffd8b4fe[Board %d]|r Chamber reloaded (%dx%d, %d mines).", ST.boardNum, ST.gridDim, ST.gridDim, mines))
        BeginPickingRound()
        return
    else
        ST.roundNum = ST.roundNum + 1
        BeginPickingRound()
    end
end

local function ResolveRound(match)
    local active = PvP:GetActiveMatch()
    if not active or active.matchId ~= match.matchId or ST.settled or ST.phase ~= "PICKING" then return end

    local roundAlive = {}
    for _, p in ipairs(ST.players) do
        if p.alive then
            table.insert(roundAlive, p)
        end
    end
    if #roundAlive == 0 then return end

    -- Ensure every alive player has a deterministic fallback pick if called via failsafe
    for _, p in ipairs(roundAlive) do
        if not ST.picks[p.key] then
            ST.picks[p.key] = ComputeDeterministicAutoPick(match.verifiedHash, ST.roundNum, p.key)
        end
    end

    local boomNames = {}
    local safeNames = {}

    for _, p in ipairs(roundAlive) do
        local tIdx = ST.picks[p.key]
        local tile = ST.tiles[tIdx]
        local tLabel = TileLabel(tIdx, ST.gridDim)
        local dispName = (p.key == ST.myKey) and "You" or p.display

        p.lastTileIdx = tIdx
        p.lastTileLabel = tLabel

        if tile then
            table.insert(tile.pickers, { key = p.key, display = p.display, isMine = tile.isMine })
            tile.roundPicked = ST.roundNum
            if tile.isMine then
                tile.state = "BOOM"
                p.alive = false
                p.eliminatedRound = ST.roundNum
                p.lastOutcome = "BOOM"
                table.insert(boomNames, dispName .. "(" .. tLabel .. ")")
            else
                if tile.state ~= "BOOM" then
                    tile.state = "SAFE"
                end
                p.lastOutcome = "SAFE"
                table.insert(safeNames, dispName .. "(" .. tLabel .. ")")
            end
        end
    end

    local aliveAfter, survivors = CountAlivePlayers()
    local revealAllMines = false

    if #boomNames > 0 and #safeNames > 0 then
        AppendFeed(string.format("|cffe63946[R%d]|r BOOM: %s | |cff42d98fSafe: %d|r", ST.roundNum, table.concat(boomNames, ", "), #safeNames))
    elseif #boomNames > 0 then
        AppendFeed(string.format("|cffe63946[R%d]|r ALL HIT MINES: %s", ST.roundNum, table.concat(boomNames, ", ")))
    else
        AppendFeed(string.format("|cff42d98f[R%d]|r All %d safe! (%s)", ST.roundNum, #safeNames, table.concat(safeNames, ", ")))
    end

    -- Settle MP elimination immediately ONLY if the match continues with >= 1 survivor
    if match.isMultiPlayer and not match.isSpectating and aliveAfter >= 1 then
        local myP = GetPlayerByKey(ST.myKey)
        if myP and not myP.alive then
            PvP:SettleMPElimination("Hit a mine")
        end
    end

    if aliveAfter == 1 then
        local winP = survivors[1]
        local winName = (winP.key == ST.myKey) and "You" or winP.display
        ST.winnerKeys = { winP.key }
        ST.pendingNextAction = "WIN"
        revealAllMines = true
        ST.calloutText = string.format("|cff42d98f%s SURVIVED!|r", string.upper(winName))
        ST.statusText = string.format("|cff42d98f%s won the %.2f C pot!|r", winName, GetMatchPot(match))
        if match.isMultiPlayer and #boomNames > 0 then
            AnnounceChat(match, string.format("[VoidCasino] Round %d BOOM: %s — %s is the last survivor!",
                ST.roundNum, table.concat(boomNames, ", "), winP.display))
        end
    elseif aliveAfter == 0 then
        revealAllMines = true
        if not ST.isSuddenDeath then
            -- 1st Mutual Wipeout on 4x4: revive all finalists for 3x3 Sudden Death
            for _, p in ipairs(roundAlive) do
                p.alive = true
                p.eliminatedRound = nil
                p.lastOutcome = "SD"
            end
            ST.pendingNextAction = "SUDDEN_DEATH"
            ST.calloutText = "|cfff5c747MUTUAL WIPEOUT — SUDDEN DEATH!|r"
            ST.statusText = string.format("|cfff5c747All %d finalists hit mines! Shrinking to 3x3 (3 mines)...|r", #roundAlive)
        else
            -- 2nd Mutual Wipeout on 3x3 Sudden Death: split pot evenly among finalists
            local splitKeys = {}
            for _, p in ipairs(roundAlive) do
                p.lastOutcome = "SPLIT"
                table.insert(splitKeys, p.key)
            end
            ST.winnerKeys = splitKeys
            ST.pendingNextAction = "SPLIT"
            local share = math.floor((GetMatchPot(match) / math.max(1, #splitKeys)) * 100 + 1e-6) / 100
            ST.calloutText = "|cfff5c747SUDDEN DEATH TIE — POT SPLIT!|r"
            ST.statusText = string.format("|cfff5c747%d finalists split the pot (%.2f C each)!|r", #splitKeys, share)
        end
    else
        local hm, hs = CountHiddenStats()
        if hm == 0 or hs == 0 then
            ST.pendingNextAction = "RELOAD"
            revealAllMines = true
            ST.calloutText = "|cffd8b4feCHAMBER CLEARED — RELOADING!|r"
            ST.statusText = string.format("|cffd8b4fe%d survivors advance — loading fresh %dx%d grid...|r", aliveAfter, ST.gridDim, ST.gridDim)
        else
            ST.pendingNextAction = "NEXT_ROUND"
            if #boomNames > 0 then
                ST.calloutText = string.format("|cffe63946%d ELIMINATED — %d ALIVE|r", #boomNames, aliveAfter)
            else
                ST.calloutText = string.format("|cff42d98fALL %d SURVIVED ROUND %d|r", aliveAfter, ST.roundNum)
            end
            ST.statusText = string.format("|cff888899%d mines, %d safe tiles left for Round %d...|r", hm, hs, ST.roundNum + 1)
        end
        if match.isMultiPlayer and #boomNames > 0 then
            AnnounceChat(match, string.format("[VoidCasino] Round %d BOOM: %s (%d/%d alive)",
                ST.roundNum, table.concat(boomNames, ", "), aliveAfter, #ST.players))
        end
    end

    if revealAllMines then
        local total = ST.gridDim * ST.gridDim
        for i = 1, total do
            local t = ST.tiles[i]
            if t and t.state == "HIDDEN" and t.isMine then
                t.state = "REVEALED_MINE"
            end
        end
    end

    ST.phase = "REVEAL"
    ST.phaseEndAt = GetTime() + CFG.REVEAL_SEC
    Minesweeper:Refresh()
end

local function SubmitLocalPick(tileIdx, wasAuto)
    local match = PvP:GetActiveMatch()
    if not match or match.modeId ~= Minesweeper.id or match.phase ~= "ACTIVE" then return end
    if ST.phase ~= "PICKING" then return end

    local myP = GetPlayerByKey(ST.myKey)
    if not myP or not myP.alive or ST.picks[ST.myKey] then return end

    local total = ST.gridDim * ST.gridDim
    if not tileIdx or tileIdx < 1 or tileIdx > total then return end
    local tile = ST.tiles[tileIdx]
    if not tile or tile.state ~= "HIDDEN" then return end

    ST.picks[ST.myKey] = tileIdx
    local actName = wasAuto and "AUTO_PICK" or "PICK"
    local payload = string.format("%d:%d", ST.roundNum, tileIdx)
    if match.isMultiPlayer then
        PvP:SendMPAction(actName, payload)
    else
        PvP:SendAction(actName, payload)
    end

    if AllAlivePicked() then
        ResolveRound(match)
    else
        ST.statusText = string.format("|cffd8b4feLocked %s! Waiting on remaining players...|r", TileLabel(tileIdx, ST.gridDim))
        Minesweeper:Refresh()
    end
end

-- ============================================================================
-- PvP Module Contract
-- ============================================================================
function Minesweeper:OnMatchStart(match)
    ST.matchId           = match.matchId
    ST.isMultiPlayer     = match.isMultiPlayer and true or false
    ST.configMines       = PvP.SanitizeMineCount(match.mineCount or 4)
    ST.gridDim           = CFG.MAIN_DIM
    ST.isSuddenDeath     = false
    ST.boardNum          = 1
    ST.roundNum          = 1
    ST.picks             = {}
    ST.pendingNextAction = nil
    ST.winnerKeys        = {}
    ST.settled           = false
    ST.feed              = {}
    ST.stagingPage       = 1
    ST.queuePage         = 1
    ST.myKey             = match.myKey or PvP.CanonicalKey(UnitName("player") or "Player")

    local list = {}
    if match.isMultiPlayer then
        for _, p in ipairs(match.players or {}) do
            table.insert(list, {
                key             = p.key,
                display         = p.display,
                alive           = true,
                eliminatedRound = nil,
                lastTileIdx     = nil,
                lastTileLabel   = nil,
                lastOutcome     = nil,
            })
        end
        table.sort(list, function(a, b) return a.key < b.key end)
    else
        local oppKey = PvP.CanonicalKey(match.peerTarget or match.peerDisplay or "Opponent")
        if oppKey == ST.myKey then oppKey = oppKey .. "_opp" end
        ST.oppKey = oppKey
        table.insert(list, { key = ST.myKey, display = ns.GetMyFormattedName(), alive = true })
        table.insert(list, { key = oppKey, display = match.peerDisplay, alive = true })
        table.sort(list, function(a, b) return a.key < b.key end)
    end

    ST.players = list
    GenerateBoard(match.rng, CFG.MAIN_DIM, ST.configMines)
    LayoutGrid(CFG.MAIN_DIM)

    local pct = math.floor((ST.configMines / 16) * 100 + 0.5)
    AppendFeed(string.format("|cff42d98f[Start]|r %d players on 4x4 grid (%d mines, %d%% R1).", #ST.players, ST.configMines, pct))

    if match.isMultiPlayer then
        AnnounceChat(match, string.format("[VoidCasino] Minesweeper started! %d players, 4x4 grid (%d mines), Pot: %.2f C!",
            #ST.players, ST.configMines, GetMatchPot(match)))
    end

    BeginPickingRound()
end

function Minesweeper:OnAction(match, actionType, payload, senderKey)
    if not match or match.matchId ~= ST.matchId or ST.settled then return end
    local actorKey = senderKey or ST.oppKey

    if actionType == "PICK" or actionType == "AUTO_PICK" then
        local rStr, tStr = string.match(tostring(payload or ""), "^(%d+):(%d+)$")
        local rNum = tonumber(rStr)
        local tIdx = tonumber(tStr)
        if not rNum or not tIdx then return end

        if rNum == (ST.roundNum + 1) and ST.phase == "REVEAL" then
            AdvanceAfterReveal(match)
        end
        if ST.phase ~= "PICKING" or rNum ~= ST.roundNum then return end

        local p = GetPlayerByKey(actorKey)
        if not p or not p.alive then return end

        local total = ST.gridDim * ST.gridDim
        if tIdx < 1 or tIdx > total then return end
        local tile = ST.tiles[tIdx]
        if not tile or tile.state ~= "HIDDEN" then return end

        ST.picks[actorKey] = tIdx
        if AllAlivePicked() then
            ResolveRound(match)
        else
            self:Refresh()
        end

    elseif actionType == "RESOLVE" then
        if match.isMultiPlayer and actorKey ~= match.hostKey then return end
        local rStr, listStr = string.match(tostring(payload or ""), "^(%d+):(.*)$")
        local rNum = tonumber(rStr)
        if not rNum then return end

        if rNum == (ST.roundNum + 1) and ST.phase == "REVEAL" then
            AdvanceAfterReveal(match)
        end
        if ST.phase ~= "PICKING" or rNum ~= ST.roundNum then return end

        local total = ST.gridDim * ST.gridDim
        for tok in string.gmatch(listStr or "", "[^,]+") do
            local k, tStr = string.match(tok, "^([^=]+)=(%d+)$")
            local tIdx = tonumber(tStr)
            local p = k and GetPlayerByKey(k)
            if p and p.alive and not ST.picks[k] and tIdx and tIdx >= 1 and tIdx <= total then
                if ST.tiles[tIdx] and ST.tiles[tIdx].state == "HIDDEN" then
                    ST.picks[k] = tIdx
                end
            end
        end
        ResolveRound(match)
    end
end

function Minesweeper:OnPlayerForfeit(match, playerKey)
    if not match or match.matchId ~= ST.matchId or ST.settled then return end
    local target = GetPlayerByKey(playerKey)
    if not target or not target.alive then return end

    target.alive = false
    target.eliminatedRound = ST.roundNum
    target.lastOutcome = "FORFEIT"
    ST.picks[playerKey] = nil

    local disp = (target.key == ST.myKey) and "You" or target.display
    AppendFeed(string.format("|cffe63946[Forfeit]|r %s left the match — OUT!", disp))

    local aliveCount, survivors = CountAlivePlayers()
    if match.isMultiPlayer then
        AnnounceChat(match, string.format("[VoidCasino] %s forfeited and is OUT! (%d alive)", target.display, aliveCount))
    end

    if aliveCount <= 1 then
        local winP = survivors[1]
        ST.winnerKeys = { winP and winP.key or ST.myKey }
        ST.pendingNextAction = "WIN"
        local winName = (winP and winP.key == ST.myKey) and "You" or (winP and winP.display or "Survivor")
        ST.calloutText = string.format("|cff42d98f%s WINS BY SURVIVAL!|r", string.upper(winName))
        ST.statusText = string.format("|cff42d98fSettling %.2f C pot...|r", GetMatchPot(match))
        ST.phase = "SETTLING"
        ST.phaseEndAt = GetTime() + CFG.SETTLE_DELAY_SEC
    elseif ST.phase == "PICKING" and AllAlivePicked() then
        ResolveRound(match)
        return
    end

    self:Refresh()
end

function Minesweeper:OnMatchEnd()
    ST.phase = "IDLE"
    ST.matchId = nil
    ST.isMultiPlayer = false
    ST.players = {}
    ST.tiles = {}
    ST.picks = {}
    ST.settled = true
    self:Refresh()
end

function Minesweeper:OnShow()
    self:Refresh()
end

function Minesweeper:OnHide()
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
    local mines = PvP.SanitizeMineCount(m.mineCount or 4)
    local pct = math.floor((mines / 16) * 100 + 0.5)

    UI.stgChanLbl:SetText(string.format("|cff9d4edd%s|r  |cff888899•|r  Wager: |cffffffff%.2f C|r",
        tostring(m.channel or "GROUP"), m.wager or 0))
    UI.stgPotLbl:SetText(string.format("|cffd8b4feLive Pot: %.2f C|r  |cff888899(%d/%d • %d%% R1)|r",
        totalPot, totalP, m.maxPlayers or 40, pct))

    if not UI.stgMineInput:HasFocus() then
        UI.stgMineInput:SetText(tostring(mines))
    end
    local canEditHost = (m.isHost and m.phase == "STAGING")
    UI.stgMineInput:EnableMouse(canEditHost)
    UI.stgMineInput:SetAlpha(canEditHost and 1.0 or 0.55)
    ns.SetButtonEnabled(UI.stgMineApply, canEditHost)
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

local function RefreshTileButton(btn, idx, m)
    local tile = ST.tiles[idx]
    if not tile then return end

    local myP = GetPlayerByKey(ST.myKey)
    local myPick = ST.picks[ST.myKey]
    local isMyCurrentPick = (ST.phase == "PICKING" and myPick == idx)
    local canClick = (ST.phase == "PICKING" and myP and myP.alive and not myPick and tile.state == "HIDDEN" and not m.isSpectating)

    btn.mineGroup:Hide()
    btn.mineGroup:SetAlpha(1.0)
    btn.centerLbl:Show()
    btn.badgeLbl:SetText("")

    if tile.state == "HIDDEN" then
        if isMyCurrentPick then
            ns.StyleBox(btn, COLORS.purpleDim, COLORS.purpleBright)
            btn.centerLbl:SetText("|cffd8b4feLOCK|r")
            btn.coordLbl:SetTextColor(unpack(COLORS.textLight))
            btn.badgeLbl:SetText("|cffd8b4feYOU|r")
        else
            ns.StyleBox(btn, COLORS.bgPanel, canClick and COLORS.purpleBtn or COLORS.border)
            btn.centerLbl:SetText(canClick and "|cffd8b4fe?|r" or "|cff555566?|r")
            btn.coordLbl:SetTextColor(unpack(COLORS.textMuted))
        end
    elseif tile.state == "SAFE" then
        ns.StyleBox(btn, COLORS.winGreenDim, COLORS.winGreen)
        btn.centerLbl:SetText("|cff42d98fOK|r")
        btn.coordLbl:SetTextColor(unpack(COLORS.winGreen))
        if #tile.pickers > 0 then
            local hasMe = false
            for _, pk in ipairs(tile.pickers) do if pk.key == ST.myKey then hasMe = true break end end
            btn.badgeLbl:SetText(hasMe and (#tile.pickers > 1 and ("|cff42d98fYOU+" .. (#tile.pickers - 1) .. "|r") or "|cff42d98fYOU|r")
                or ("|cff42d98fx" .. #tile.pickers .. "|r"))
        end
    elseif tile.state == "BOOM" then
        ns.StyleBox(btn, COLORS.crashRedDim, COLORS.crashRed)
        btn.centerLbl:Hide()
        btn.mineGroup:Show()
        btn.coordLbl:SetTextColor(unpack(COLORS.crashRed))
        if #tile.pickers > 0 then
            local hasMe = false
            for _, pk in ipairs(tile.pickers) do if pk.key == ST.myKey then hasMe = true break end end
            btn.badgeLbl:SetText(hasMe and (#tile.pickers > 1 and ("|cffe63946YOU+" .. (#tile.pickers - 1) .. "|r") or "|cffe63946YOU|r")
                or ("|cffe63946x" .. #tile.pickers .. "|r"))
        end
    elseif tile.state == "REVEALED_MINE" then
        ns.StyleBox(btn, COLORS.goldDim, COLORS.gold)
        btn.centerLbl:Hide()
        btn.mineGroup:SetAlpha(0.75)
        btn.mineGroup:Show()
        btn.coordLbl:SetTextColor(unpack(COLORS.gold))
    end

    if canClick then
        btn:Enable()
    else
        btn:Disable()
    end
end

local function RefreshActiveArena(m)
    local aliveCount = CountAlivePlayers()
    local totalP = #ST.players
    local totalPot = GetMatchPot(m)
    local hm, hs, ht = CountHiddenStats()
    local pct = (ht > 0) and math.floor((hm / ht) * 100 + 0.5) or 0

    if ST.isSuddenDeath then
        UI.roundLbl:SetText(string.format("|cffe63946SUDDEN DEATH R%d|r  |cff888899•|r  |cfff5c747%d/%d Alive|r", ST.roundNum, aliveCount, totalP))
    else
        UI.roundLbl:SetText(string.format("|cffffffffROUND %d (4x4)|r  |cff888899•|r  |cff42d98f%d/%d Alive|r", ST.roundNum, aliveCount, totalP))
    end
    UI.riskLbl:SetText(string.format("|cfff5c747%d Mines / %d Left (%d%%)|r", hm, ht, pct))
    UI.potLbl:SetText(string.format("|cffd8b4fePot: %.2f C|r", totalPot))

    if ST.phase == "PICKING" then
        local rem = math.max(0, math.ceil(CFG.PICK_LIMIT_SEC - (GetTime() - ST.roundStartAt)))
        local col = (rem <= 5) and "|cffe63946" or "|cfff5c747"
        UI.timerText:SetText(string.format("%s%ds|r", col, rem))
    else
        UI.timerText:SetText("")
    end

    if UI.lastLayoutDim ~= ST.gridDim or UI.lastLayoutSD ~= (ST.isSuddenDeath and true or false) then
        LayoutGrid(ST.gridDim)
    end

    local totalTiles = ST.gridDim * ST.gridDim
    for i = 1, totalTiles do
        RefreshTileButton(UI.tiles[i], i, m)
    end

    if ST.isSuddenDeath then
        ns.StyleBox(UI.calloutBox, COLORS.crashRedDim, COLORS.crashRed)
    else
        ns.StyleBox(UI.calloutBox, COLORS.bgPanel, COLORS.purpleBright)
    end
    UI.calloutLbl:SetText(ST.calloutText)
    UI.statusLbl:SetText(ST.statusText)

    local lockedCount = 0
    for _, p in ipairs(ST.players) do
        if p.alive and ST.picks[p.key] then
            lockedCount = lockedCount + 1
        end
    end
    if ST.phase == "PICKING" then
        UI.lockLbl:SetText(string.format("|cffd8b4feLocked In:|r |cffffffff%d / %d|r", lockedCount, aliveCount))
    elseif ST.phase == "REVEAL" then
        UI.lockLbl:SetText("|cfff5c747Revealing Tiles...|r")
    else
        UI.lockLbl:SetText("|cff42d98fMatch Complete|r")
    end
    UI.boardStatsLbl:SetText(string.format("|cff888899Board #%d (%dx%d)  •  Safe Remaining: %d|r", ST.boardNum, ST.gridDim, ST.gridDim, hs))

    local showSpec = m.isMultiPlayer and m.isSpectating
    UI.specBanner:SetShown(showSpec and true or false)
    if UI.feedBox then
        UI.feedBox:ClearAllPoints()
        if showSpec then
            UI.feedBox:SetPoint("TOPLEFT", UI.specBanner, "BOTTOMLEFT", 0, -6)
        else
            UI.feedBox:SetPoint("TOPLEFT", UI.lockCard, "BOTTOMLEFT", 0, -6)
        end
        UI.feedBox:SetPoint("BOTTOMRIGHT", 0, 0)
    end

    if UI.feedText then
        UI.feedText:SetText(#ST.feed > 0 and table.concat(ST.feed, "\n") or "|cff888899Match feed ready...|r")
    end

    -- Right Player Status Sidebar (9 rows/page)
    local maxPages = math.max(1, math.ceil(totalP / CFG.QUEUE_PER_PAGE))
    if ST.queuePage > maxPages then ST.queuePage = maxPages end
    if ST.queuePage < 1 then ST.queuePage = 1 end

    UI.queueTitle:SetText(string.format("|cff9d4eddPlayers (%d Alive)|r", aliveCount))
    UI.queuePageLbl:SetText(string.format("%d/%d", ST.queuePage, maxPages))
    ns.SetButtonEnabled(UI.queuePrevBtn, ST.queuePage > 1)
    ns.SetButtonEnabled(UI.queueNextBtn, ST.queuePage < maxPages)

    local winSet = {}
    for _, k in ipairs(ST.winnerKeys or {}) do winSet[k] = true end

    local startIdx = (ST.queuePage - 1) * CFG.QUEUE_PER_PAGE + 1
    for i = 1, CFG.QUEUE_PER_PAGE do
        local row = UI.queueRows[i]
        local pIdx = startIdx + i - 1
        local p = ST.players[pIdx]
        if p then
            local isMe = (p.key == ST.myKey)
            local nameStr = isMe and "You" or p.display
            if ST.phase == "SETTLING" and winSet[p.key] then
                local tag = (ST.pendingNextAction == "SPLIT") and "|cfff5c747SPLIT|r" or "|cff42d98fWIN|r"
                row.left:SetText(string.format("|cff42d98f%d. %s|r", pIdx, nameStr))
                row.right:SetText(tag)
                ns.StyleBox(row, COLORS.winGreenDim, COLORS.winGreen)
            elseif not p.alive then
                row.left:SetText(string.format("|cff555566%d. %s|r", pIdx, nameStr))
                if p.lastOutcome == "FORFEIT" then
                    row.right:SetText(string.format("|cffe63946QUIT R%d|r", p.eliminatedRound or 1))
                else
                    row.right:SetText(string.format("|cffe63946BOOM %s|r", p.lastTileLabel or ""))
                end
                ns.StyleBox(row, COLORS.bgMain, COLORS.border)
            elseif ST.phase == "PICKING" then
                if ST.picks[p.key] then
                    row.left:SetText(string.format("|cffd8b4fe%d.|r |cffffffff%s|r", pIdx, nameStr))
                    row.right:SetText("|cffd8b4feLOCKED|r")
                    ns.StyleBox(row, COLORS.purpleDim, COLORS.purpleBright)
                else
                    row.left:SetText(string.format("|cff888899%d.|r |cffffffff%s|r", pIdx, nameStr))
                    row.right:SetText("|cfff5c747PICKING|r")
                    ns.StyleBox(row, COLORS.bgInput, COLORS.border)
                end
            else
                row.left:SetText(string.format("|cff42d98f%d.|r |cffffffff%s|r", pIdx, nameStr))
                if p.lastOutcome == "SD" then
                    row.right:SetText("|cfff5c747SD|r")
                    ns.StyleBox(row, COLORS.goldDim, COLORS.gold)
                elseif p.lastTileLabel then
                    row.right:SetText(string.format("|cff42d98fSAFE %s|r", p.lastTileLabel))
                    ns.StyleBox(row, COLORS.winGreenDim, COLORS.winGreen)
                else
                    row.right:SetText("|cff42d98fALIVE|r")
                    ns.StyleBox(row, COLORS.bgInput, COLORS.border)
                end
            end
            row:Show()
        else
            row:Hide()
        end
    end
end

function Minesweeper:GetRulesSummary()
    local maxP = (PvP.MP_CFG and PvP.MP_CFG.MAX_PLAYERS) or 40
    return string.format("%dx%d shrinking minefield (1v1 or 2–%dP) • %dx%d Sudden Death (%d mines) • %ds pick.",
        CFG.MAIN_DIM, CFG.MAIN_DIM, maxP, CFG.SD_DIM, CFG.SD_DIM, CFG.SD_MINES, math.floor(CFG.PICK_LIMIT_SEC))
end

function Minesweeper:GetRules()
    local maxP = (PvP.MP_CFG and PvP.MP_CFG.MAX_PLAYERS) or 40
    local minM = (PvP.CFG and PvP.CFG.MINE_COUNT_MIN) or 1
    local maxM = (PvP.CFG and PvP.CFG.MINE_COUNT_MAX) or 12
    local liveRows = nil
    local m = PvP:GetActiveMatch()
    if m and m.modeId == self.id then
        if m.phase == "ACTIVE" and ST.phase ~= "IDLE" then
            local hm, hs, ht = CountHiddenStats()
            local alive = CountAlivePlayers()
            liveRows = {
                { label = "Active Board", value = string.format("%dx%d • %d/%d Mines (%d Safe) • %d Alive", ST.gridDim, ST.gridDim, hm, ht, hs, alive) },
            }
        else
            local mines = (PvP.SanitizeMineCount and PvP.SanitizeMineCount(m.mineCount)) or 4
            liveRows = {
                { label = "Room Setup", value = string.format("%d Mines on %dx%d • %d Players", mines, CFG.MAIN_DIM, CFG.MAIN_DIM, math.max(1, #(m.players or {}))) },
            }
        end
    end
    return {
        title    = "MINESWEEPER PVP",
        subtitle = string.format("%dx%d Shrinking Minefield • 1v1 & 2–%dP Rooms", CFG.MAIN_DIM, CFG.MAIN_DIM, maxP),
        howTo    = {
            "Each round, alive players secretly pick one hidden tile on the shared grid.",
            "Safe tiles stay cleared, shrinking the board; hitting a mine eliminates you!",
            "If all remaining players bust on the same round, Sudden Death decides the pot.",
        },
        rules    = {
            { label = "Main Grid & Mines", value = string.format("%dx%d (%d–%d mines; reloads when cleared)", CFG.MAIN_DIM, CFG.MAIN_DIM, minM, maxM) },
            { label = "Sudden Death",      value = string.format("%dx%d grid with %d mines on total wipeout", CFG.SD_DIM, CFG.SD_DIM, CFG.SD_MINES) },
            { label = "Double Wipeout",    value = "Tie in Sudden Death splits pot evenly" },
            { label = "Pick Timer",        value = string.format("%ds deterministic auto-pick", math.floor(CFG.PICK_LIMIT_SEC)) },
        },
        live     = liveRows,
    }
end

function Minesweeper:Refresh()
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
-- Frame Builders (Pure Texture, Zero BackdropTemplate)
-- ============================================================================
local function CreateMineArt(parent)
    local g = CreateFrame("Frame", nil, parent)
    g:SetSize(28, 28)
    g:SetPoint("CENTER", 0, -2)

    local hSpike = g:CreateTexture(nil, "ARTWORK")
    hSpike:SetSize(24, 3)
    hSpike:SetPoint("CENTER")
    hSpike:SetColorTexture(0.15, 0.14, 0.18, 1)

    local vSpike = g:CreateTexture(nil, "ARTWORK")
    vSpike:SetSize(3, 24)
    vSpike:SetPoint("CENTER")
    vSpike:SetColorTexture(0.15, 0.14, 0.18, 1)

    local corners = {
        { -6, 6 }, { 6, 6 }, { -6, -6 }, { 6, -6 },
    }
    for _, off in ipairs(corners) do
        local pip = g:CreateTexture(nil, "ARTWORK")
        pip:SetSize(4, 4)
        pip:SetPoint("CENTER", off[1], off[2])
        pip:SetColorTexture(0.15, 0.14, 0.18, 1)
    end

    local body = g:CreateTexture(nil, "OVERLAY")
    body:SetSize(16, 16)
    body:SetPoint("CENTER")
    body:SetColorTexture(0.06, 0.05, 0.08, 1)

    local core = g:CreateTexture(nil, "OVERLAY", nil, 2)
    core:SetSize(8, 8)
    core:SetPoint("CENTER")
    core:SetColorTexture(unpack(COLORS.crashRed))

    local spark = g:CreateTexture(nil, "OVERLAY", nil, 3)
    spark:SetSize(3, 3)
    spark:SetPoint("CENTER", -1, 1)
    spark:SetColorTexture(1.0, 0.78, 0.35, 1)

    g:Hide()
    return g
end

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

    local mineHdr = leftCfg:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    mineHdr:SetPoint("TOPLEFT", 10, -52)
    mineHdr:SetText("|cff888899Mines on 4x4 Grid (1 - 12):|r")

    UI.stgMineInput = ns.CreateEditBox(leftCfg, 152, 22, "4")
    UI.stgMineInput:SetPoint("TOPLEFT", 10, -68)

    UI.stgMineApply = ns.CreateCustomButton(leftCfg, 78, 22, "Set", false)
    UI.stgMineApply.label:SetFontObject("GameFontHighlightSmall")
    UI.stgMineApply:SetPoint("LEFT", UI.stgMineInput, "RIGHT", 6, 0)
    UI.stgMineApply:SetScript("OnClick", function()
        local val = PvP.SanitizeMineCount(UI.stgMineInput:GetText())
        UI.stgMineInput:SetText(tostring(val))
        PvP:UpdateMPRoomConfig(val, nil)
    end)

    for idx, spec in ipairs(CFG.MINE_PRESETS) do
        local pBtn = ns.CreateCustomButton(leftCfg, 56, 20, spec[2], false)
        pBtn.label:SetFontObject("GameFontHighlightSmall")
        pBtn:SetPoint("TOPLEFT", 10 + (idx - 1) * 60, -94)
        pBtn:SetScript("OnClick", function()
            UI.stgMineInput:SetText(tostring(spec[1]))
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
        Minesweeper:Refresh()
    end)

    UI.stgPageLbl = roster:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    UI.stgPageLbl:SetPoint("RIGHT", UI.stgNextBtn, "LEFT", -6, 0)

    UI.stgPrevBtn = ns.CreateCustomButton(roster, 22, 18, "<", false)
    UI.stgPrevBtn.label:SetFontObject("GameFontHighlightSmall")
    UI.stgPrevBtn:SetPoint("RIGHT", UI.stgPageLbl, "LEFT", -6, 0)
    UI.stgPrevBtn:SetScript("OnClick", function()
        ST.stagingPage = math.max(1, ST.stagingPage - 1)
        Minesweeper:Refresh()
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

    UI.riskLbl = topBar:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    UI.riskLbl:SetPoint("CENTER", -18, 0)

    UI.potLbl = topBar:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    UI.potLbl:SetPoint("RIGHT", -42, 0)

    UI.timerText = topBar:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    UI.timerText:SetPoint("RIGHT", -8, 0)

    -- Left Interactive Minefield Grid (196x196)
    local gridWrap = CreateFrame("Frame", nil, arena)
    gridWrap:SetSize(196, 196)
    gridWrap:SetPoint("TOPLEFT", 8, -36)
    ns.StyleBox(gridWrap, COLORS.bgMain, COLORS.purpleBright)
    UI.gridWrap = gridWrap

    for i = 1, 16 do
        local idx = i
        local btn = CreateFrame("Button", nil, gridWrap)
        btn:SetSize(44, 44)
        ns.StyleBox(btn, COLORS.bgPanel, COLORS.border)

        btn.coordLbl = btn:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
        btn.coordLbl:SetPoint("TOPLEFT", 3, -2)

        btn.centerLbl = btn:CreateFontString(nil, "OVERLAY", "GameFontNormal")
        btn.centerLbl:SetPoint("CENTER", 0, -2)
        btn.centerLbl:SetText("?")

        btn.badgeLbl = btn:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
        btn.badgeLbl:SetPoint("BOTTOMRIGHT", -2, 2)

        btn.mineGroup = CreateMineArt(btn)

        btn:SetScript("OnClick", function()
            SubmitLocalPick(idx, false)
        end)

        btn:SetScript("OnEnter", function(self)
            local tile = ST.tiles[idx]
            local m = PvP:GetActiveMatch()
            local myP = GetPlayerByKey(ST.myKey)
            local canClick = (ST.phase == "PICKING" and myP and myP.alive and not ST.picks[ST.myKey] and tile and tile.state == "HIDDEN" and m and not m.isSpectating)
            if canClick then
                self.bgTex:SetColorTexture(unpack(COLORS.bgHover))
            end

            if GameTooltip and tile and idx <= (ST.gridDim * ST.gridDim) then
                GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
                GameTooltip:SetText("Tile " .. TileLabel(idx, ST.gridDim), 0.85, 0.71, 1.0)
                if tile.state == "HIDDEN" then
                    GameTooltip:AddLine(canClick and "Click to lock in this tile." or "Unrevealed tile.", 0.75, 0.75, 0.82)
                elseif tile.state == "REVEALED_MINE" then
                    GameTooltip:AddLine("Untouched Mine", 0.96, 0.78, 0.28)
                else
                    local header = (tile.state == "BOOM") and "Detonated Mine (Round " .. tostring(tile.roundPicked or 1) .. ")" or "Safe Tile (Round " .. tostring(tile.roundPicked or 1) .. ")"
                    if tile.state == "BOOM" then
                        GameTooltip:AddLine(header, 0.92, 0.24, 0.32)
                    else
                        GameTooltip:AddLine(header, 0.26, 0.85, 0.56)
                    end
                    for _, pk in ipairs(tile.pickers or {}) do
                        local disp = (pk.key == ST.myKey) and "You" or pk.display
                        GameTooltip:AddLine(" - " .. disp, 1, 1, 1)
                    end
                end
                GameTooltip:Show()
            end
        end)

        btn:SetScript("OnLeave", function()
            if GameTooltip then GameTooltip:Hide() end
            local m = PvP:GetActiveMatch()
            if m and m.modeId == Minesweeper.id then
                RefreshTileButton(btn, idx, m)
            end
        end)

        UI.tiles[idx] = btn
    end

    -- Center Info Column (Right of Grid)
    local infoCol = CreateFrame("Frame", nil, arena)
    infoCol:SetPoint("TOPLEFT", gridWrap, "TOPRIGHT", 8, 0)
    infoCol:SetPoint("BOTTOMRIGHT", -8, 6)

    UI.calloutBox = CreateFrame("Frame", nil, infoCol)
    UI.calloutBox:SetPoint("TOPLEFT", 0, 0)
    UI.calloutBox:SetPoint("TOPRIGHT", 0, 0)
    UI.calloutBox:SetHeight(54)
    ns.StyleBox(UI.calloutBox, COLORS.bgPanel, COLORS.purpleBright)

    UI.calloutLbl = UI.calloutBox:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    UI.calloutLbl:SetPoint("TOP", 0, -9)

    UI.statusLbl = UI.calloutBox:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    UI.statusLbl:SetPoint("TOP", UI.calloutLbl, "BOTTOM", 0, -4)
    UI.statusLbl:SetPoint("LEFT", 6, 0)
    UI.statusLbl:SetPoint("RIGHT", -6, 0)
    UI.statusLbl:SetJustifyH("CENTER")

    UI.lockCard = CreateFrame("Frame", nil, infoCol)
    UI.lockCard:SetPoint("TOPLEFT", UI.calloutBox, "BOTTOMLEFT", 0, -6)
    UI.lockCard:SetPoint("TOPRIGHT", UI.calloutBox, "BOTTOMRIGHT", 0, -6)
    UI.lockCard:SetHeight(40)
    ns.StyleBox(UI.lockCard, COLORS.bgMain, COLORS.border)

    UI.lockLbl = UI.lockCard:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    UI.lockLbl:SetPoint("TOP", 0, -6)

    UI.boardStatsLbl = UI.lockCard:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    UI.boardStatsLbl:SetPoint("BOTTOM", 0, 6)

    UI.specBanner = CreateFrame("Frame", nil, infoCol)
    UI.specBanner:SetPoint("TOPLEFT", UI.lockCard, "BOTTOMLEFT", 0, -6)
    UI.specBanner:SetPoint("TOPRIGHT", UI.lockCard, "BOTTOMRIGHT", 0, -6)
    UI.specBanner:SetHeight(24)
    ns.StyleBox(UI.specBanner, COLORS.goldDim, COLORS.gold)
    UI.specBanner:Hide()

    local specTxt = UI.specBanner:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    specTxt:SetPoint("LEFT", 8, 0)
    specTxt:SetText("|cfff5c747ELIMINATED — Spectating|r")

    UI.specLeaveBtn = ns.CreateCustomButton(UI.specBanner, 84, 18, "Leave Match", false)
    UI.specLeaveBtn.label:SetFontObject("GameFontHighlightSmall")
    UI.specLeaveBtn:SetPoint("RIGHT", -4, 0)
    UI.specLeaveBtn:SetScript("OnClick", function() PvP:LeaveMPRoom() end)

    local feedBox = CreateFrame("Frame", nil, infoCol)
    feedBox:SetPoint("TOPLEFT", UI.lockCard, "BOTTOMLEFT", 0, -6)
    feedBox:SetPoint("BOTTOMRIGHT", 0, 0)
    ns.StyleBox(feedBox, COLORS.bgMain, COLORS.border)
    UI.feedBox = feedBox

    UI.feedText = feedBox:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    UI.feedText:SetPoint("TOPLEFT", 8, -6)
    UI.feedText:SetPoint("BOTTOMRIGHT", -8, 6)
    UI.feedText:SetJustifyH("LEFT")
    UI.feedText:SetJustifyV("TOP")

    -- Right Player Status Sidebar (9 rows/page)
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
        ST.queuePage = ST.queuePage + 1
        Minesweeper:Refresh()
    end)

    UI.queuePageLbl = sidebar:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    UI.queuePageLbl:SetPoint("RIGHT", UI.queueNextBtn, "LEFT", -4, 0)

    UI.queuePrevBtn = ns.CreateCustomButton(sidebar, 20, 18, "<", false)
    UI.queuePrevBtn.label:SetFontObject("GameFontHighlightSmall")
    UI.queuePrevBtn:SetPoint("RIGHT", UI.queuePageLbl, "LEFT", -4, 0)
    UI.queuePrevBtn:SetScript("OnClick", function()
        ST.queuePage = math.max(1, ST.queuePage - 1)
        Minesweeper:Refresh()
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

        row.right = row:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
        row.right:SetPoint("RIGHT", -6, 0)

        row:Hide()
        UI.queueRows[i] = row
    end

    return box
end

function Minesweeper:Build(parent)
    local shell = PvP:BuildMatchShell(parent, self)
    UI.shell = shell

    local idleBox = ns.CreatePlaceholderView(
        shell.body,
        "MINESWEEPER PVP",
        "|cffd8b4feRussian Roulette Minefield — 1v1 & 2-40P Rooms|r",
        {
            "Shared shrinking 4x4 grid (default 4 mines). Every round, alive players secretly pick one tile.",
            "Safe tiles stay cleared, raising odds each round. Hit a mine and you're eliminated!",
            "Mutual wipeout on 4x4 triggers a 3x3 Sudden Death (3 mines); tie again to split the pot evenly.",
        }
    )
    idleBox:Show()
    UI.idleBox = idleBox
    UI.stagingBox = BuildStagingUI(shell.body)
    UI.activeBox  = BuildActiveUI(shell.body)

    if not UI.tickerFrame then
        local lastUiSec = -1
        UI.tickerFrame = CreateFrame("Frame", "VoidCasinoPvPMinesweeperTicker", UIParent)
        UI.tickerFrame:SetScript("OnUpdate", function()
            if ST.phase == "IDLE" then return end
            local m = PvP:GetActiveMatch()
            if not m or m.modeId ~= Minesweeper.id or m.phase ~= "ACTIVE" then
                ST.phase = "IDLE"
                return
            end

            local now = GetTime()
            if ST.phase == "PICKING" then
                local elapsed = now - ST.roundStartAt
                local myP = GetPlayerByKey(ST.myKey)

                if myP and myP.alive and not ST.picks[ST.myKey] and elapsed >= CFG.PICK_LIMIT_SEC then
                    local autoTile = ComputeDeterministicAutoPick(m.verifiedHash, ST.roundNum, ST.myKey)
                    SubmitLocalPick(autoTile, true)
                    return
                end

                if m.isHost and not ST.hostResolveSent and elapsed >= CFG.HOST_RESOLVE_SEC then
                    ST.hostResolveSent = true
                    local pairsOut = {}
                    for _, p in ipairs(ST.players) do
                        if p.alive then
                            local tIdx = ST.picks[p.key] or ComputeDeterministicAutoPick(m.verifiedHash, ST.roundNum, p.key)
                            ST.picks[p.key] = tIdx
                            table.insert(pairsOut, p.key .. "=" .. tostring(tIdx))
                        end
                    end
                    local payload = string.format("%d:%s", ST.roundNum, table.concat(pairsOut, ","))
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

                local rem = math.max(0, math.ceil(CFG.PICK_LIMIT_SEC - elapsed))
                if rem ~= lastUiSec then
                    lastUiSec = rem
                    if UI.timerText and UI.activeBox and UI.activeBox:IsShown() then
                        local col = (rem <= 5) and "|cffe63946" or "|cfff5c747"
                        UI.timerText:SetText(string.format("%s%ds|r", col, rem))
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

PvP:RegisterMode(Minesweeper.id, Minesweeper)
