-- ============================================================================
-- VoidCasino - Games/Mines.lua
-- Solo 5x5 Casino Mines | Selectable 1-24 Mines | 1% House Edge (99% RTP)
-- ============================================================================

local ADDON_NAME, ns = ...
local COLORS = ns.COLORS

local Mines = {}

local CFG = {
    GRID_DIM         = 5,
    TOTAL_TILES      = 25,
    MIN_MINES        = 1,
    MAX_MINES        = 24,
    DEFAULT_MINES    = 3,
    HOUSE_EDGE_PCT   = 1, -- 99% RTP
    MAX_MULT         = 100000,
    NUM_TICKER_PILLS = 10,
    NUM_HISTORY_ROWS = 5,
    MINE_PRESETS     = { 1, 3, 5, 10, 24 },
}

local ST = {
    state            = "IDLE", -- "IDLE" or "ACTIVE"
    selectedMines    = CFG.DEFAULT_MINES,
    activeMines      = CFG.DEFAULT_MINES,
    activeBet        = 0,
    gemsFound        = 0,
    roundHash        = "",
    shortHash        = "",
    board            = {},
    lastOutcome      = nil, -- "WIN", "BUST", or nil
    lastMult         = 0,
    lastProfit       = 0,
    statusBannerText = "|cff888899Choose your bet & mines, then Start Game|r",
}

local UI = {
    frame         = nil,
    actionBtn     = nil,
    actionBtnText = nil,
    randomBtn     = nil,
    betInput      = nil,
    btnHalf       = nil,
    btn2x         = nil,
    btnMax        = nil,
    mineMinusBtn  = nil,
    mineInput     = nil,
    minePlusBtn   = nil,
    presetBtns    = {},
    personalRows  = {},
    tickerPills   = {},
    tiles         = {},
    multCard      = nil,
    multValText   = nil,
    multSubText   = nil,
    payoutText    = nil,
    nextMultText  = nil,
    nextProfText  = nil,
    chanceText    = nil,
    gemsText      = nil,
    statusCard    = nil,
    statusText    = nil,
}

-- ============================================================================
-- Combinatorial Math & Persistence Helpers
-- ============================================================================
local function ClampMines(raw)
    local n = math.floor(tonumber(raw) or CFG.DEFAULT_MINES)
    if n ~= n or n == math.huge then n = CFG.DEFAULT_MINES end
    if n < CFG.MIN_MINES then n = CFG.MIN_MINES end
    if n > CFG.MAX_MINES then n = CFG.MAX_MINES end
    return n
end

local function ComputeMultiplier(mineCount, gemsFound)
    local k = math.floor(tonumber(gemsFound) or 0)
    if k <= 0 then return 1.0 end
    local m = ClampMines(mineCount)
    local safeTotal = CFG.TOTAL_TILES - m
    if k > safeTotal then k = safeTotal end

    local raw = (100 - CFG.HOUSE_EDGE_PCT) / 100
    for i = 0, k - 1 do
        raw = raw * ((CFG.TOTAL_TILES - i) / (safeTotal - i))
    end
    local floored = math.floor(raw * 100 + 1e-9) / 100
    if floored < 1.01 then floored = 1.01 end
    if floored > CFG.MAX_MULT then floored = CFG.MAX_MULT end
    return floored
end

local function ComputePayout(betAmt, mult)
    if (betAmt or 0) <= 0 then return 0 end
    return math.floor(betAmt * mult * 100 + 1e-6) / 100
end

local function ComputeProfit(betAmt, mult)
    local payout = ComputePayout(betAmt, mult)
    return math.max(0, math.floor((payout - (betAmt or 0)) * 100 + 0.5) / 100)
end

local function LogMinesPersonal(entry)
    local db = ns.db
    if not db then return end
    db.minesPersonalLog = db.minesPersonalLog or {}
    table.insert(db.minesPersonalLog, 1, entry)
    while #db.minesPersonalLog > 15 do
        table.remove(db.minesPersonalLog)
    end
end

local function LogMinesTicker(multVal, won, minesCount)
    local db = ns.db
    if not db then return end
    db.minesHistory = db.minesHistory or {}
    table.insert(db.minesHistory, 1, {
        mult  = multVal or 0,
        won   = won and true or false,
        mines = minesCount or CFG.DEFAULT_MINES,
    })
    while #db.minesHistory > 15 do
        table.remove(db.minesHistory)
    end
end

local function GenerateBoard(mineCount)
    local mines = ClampMines(mineCount)
    local order = {}
    for i = 1, CFG.TOTAL_TILES do
        order[i] = i
    end
    for i = CFG.TOTAL_TILES, 2, -1 do
        local j = math.floor(ns.NextRandomFloat() * i) + 1
        if j < 1 then j = 1 end
        if j > i then j = i end
        order[i], order[j] = order[j], order[i]
    end
    local mineSet = {}
    for i = 1, mines do
        mineSet[order[i]] = true
    end
    ST.board = {}
    for i = 1, CFG.TOTAL_TILES do
        ST.board[i] = {
            isMine = mineSet[i] and true or false,
            state  = "HIDDEN", -- "HIDDEN", "GEM", "BOOM", "GEM_UNPICKED", "MINE_UNPICKED"
        }
    end
end

local function RevealRemainingBoard()
    for i = 1, CFG.TOTAL_TILES do
        local t = ST.board[i]
        if t and t.state == "HIDDEN" then
            t.state = t.isMine and "MINE_UNPICKED" or "GEM_UNPICKED"
        end
    end
end

-- ============================================================================
-- Pure-Texture Tile Art
-- ============================================================================
local function CreateGemArt(parent)
    local g = CreateFrame("Frame", nil, parent)
    g:SetSize(26, 26)
    g:SetPoint("CENTER")

    local outerH = g:CreateTexture(nil, "ARTWORK")
    outerH:SetSize(22, 10)
    outerH:SetPoint("CENTER")
    outerH:SetColorTexture(0.08, 0.36, 0.22, 1)

    local outerV = g:CreateTexture(nil, "ARTWORK")
    outerV:SetSize(10, 22)
    outerV:SetPoint("CENTER")
    outerV:SetColorTexture(0.08, 0.36, 0.22, 1)

    local body = g:CreateTexture(nil, "OVERLAY")
    body:SetSize(16, 16)
    body:SetPoint("CENTER")
    body:SetColorTexture(unpack(COLORS.winGreen))

    local inner = g:CreateTexture(nil, "OVERLAY", nil, 2)
    inner:SetSize(10, 10)
    inner:SetPoint("CENTER")
    inner:SetColorTexture(0.56, 0.96, 0.78, 1)

    local glint = g:CreateTexture(nil, "OVERLAY", nil, 3)
    glint:SetSize(4, 4)
    glint:SetPoint("CENTER", -2, 2)
    glint:SetColorTexture(0.90, 1.00, 0.95, 1)

    g:Hide()
    return g
end

local function CreateMineArt(parent)
    local g = CreateFrame("Frame", nil, parent)
    g:SetSize(28, 28)
    g:SetPoint("CENTER")

    local hSpike = g:CreateTexture(nil, "ARTWORK")
    hSpike:SetSize(26, 3)
    hSpike:SetPoint("CENTER")
    hSpike:SetColorTexture(0.16, 0.14, 0.19, 1)

    local vSpike = g:CreateTexture(nil, "ARTWORK")
    vSpike:SetSize(3, 26)
    vSpike:SetPoint("CENTER")
    vSpike:SetColorTexture(0.16, 0.14, 0.19, 1)

    local corners = {
        { -6, 6 }, { 6, 6 }, { -6, -6 }, { 6, -6 },
    }
    for _, off in ipairs(corners) do
        local pip = g:CreateTexture(nil, "ARTWORK")
        pip:SetSize(4, 4)
        pip:SetPoint("CENTER", off[1], off[2])
        pip:SetColorTexture(0.16, 0.14, 0.19, 1)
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

-- ============================================================================
-- Game Actions (Start, Reveal, Cash Out, Random Pick)
-- ============================================================================
local function FinishCashOut(isFullClear)
    if ST.state ~= "ACTIVE" or ST.gemsFound < 1 then return end

    local mult   = ComputeMultiplier(ST.activeMines, ST.gemsFound)
    local payout = ComputePayout(ST.activeBet, mult)
    local profit = ComputeProfit(ST.activeBet, mult)

    ns.AddCredits(payout)
    RevealRemainingBoard()

    ST.state       = "IDLE"
    ST.lastOutcome = "WIN"
    ST.lastMult    = mult
    ST.lastProfit  = profit

    if isFullClear then
        ST.statusBannerText = string.format("|cff42d98fBOARD CLEARED! %.2fx (+%.2f C)|r", mult, profit)
    else
        ST.statusBannerText = string.format("|cff42d98fCASHED OUT @ %.2fx (+%.2f C)|r", mult, profit)
    end

    LogMinesTicker(mult, true, ST.activeMines)
    LogMinesPersonal({
        mines  = ST.activeMines,
        gems   = ST.gemsFound,
        bet    = ST.activeBet,
        mult   = mult,
        profit = profit,
        won    = true,
    })

    ns.RecordGameOutcome("MINES", true, ST.activeBet, mult, profit, ST.shortHash)
    ns.SetHashText("Mines SHA-Seed: " .. ST.shortHash .. " (Win)")
    Mines:Refresh()
end

local function RevealTile(idx)
    if ST.state ~= "ACTIVE" then return end
    local tile = ST.board[idx]
    if not tile or tile.state ~= "HIDDEN" then return end

    if tile.isMine then
        tile.state = "BOOM"
        RevealRemainingBoard()

        ST.state            = "IDLE"
        ST.lastOutcome      = "BUST"
        ST.lastMult         = 0
        ST.lastProfit       = 0
        ST.statusBannerText = string.format("|cffe63946BOOM! Hit a mine (-%.2f C)|r", ST.activeBet)

        LogMinesTicker(0, false, ST.activeMines)
        LogMinesPersonal({
            mines  = ST.activeMines,
            gems   = ST.gemsFound,
            bet    = ST.activeBet,
            mult   = 0,
            profit = 0,
            won    = false,
        })

        ns.RecordGameOutcome("MINES", false, ST.activeBet, 0, 0, ST.shortHash)
        ns.SetHashText("Mines SHA-Seed: " .. ST.shortHash .. " (Bust)")
        Mines:Refresh()
        return
    end

    tile.state = "GEM"
    ST.gemsFound = ST.gemsFound + 1

    local maxSafe = CFG.TOTAL_TILES - ST.activeMines
    if ST.gemsFound >= maxSafe then
        FinishCashOut(true)
        return
    end

    local curMult = ComputeMultiplier(ST.activeMines, ST.gemsFound)
    ST.statusBannerText = string.format("|cff42d98f%d gem%s found (%.2fx) — Cash Out or keep going!|r",
        ST.gemsFound, (ST.gemsFound == 1) and "" or "s", curMult)
    Mines:Refresh()
end

local function StartRound()
    if ST.state == "ACTIVE" then
        FinishCashOut(false)
        return
    end

    local rawBet = tonumber(UI.betInput and UI.betInput:GetText()) or 0
    local ok, actualBet = ns.DeductCredits(rawBet)
    if not ok then
        if ns.db and (ns.db.credits or 0) >= 0.01 then
            ST.statusBannerText = "|cffe63946Enter a valid bet amount|r"
            Mines:Refresh()
        end
        return
    end

    if UI.betInput then
        UI.betInput:SetText(string.format("%.2f", actualBet))
    end

    local mines = ClampMines(UI.mineInput and UI.mineInput:GetText() or ST.selectedMines)
    ST.selectedMines    = mines
    ST.activeMines      = mines
    ST.activeBet        = actualBet
    ST.gemsFound        = 0
    ST.lastOutcome      = nil
    ST.lastMult         = 0
    ST.lastProfit       = 0
    ST.roundHash        = ns.GenerateRoundHash(actualBet * 100 + mines)
    ST.shortHash        = string.sub(ST.roundHash, 1, 16)
    ST.state            = "ACTIVE"
    ST.statusBannerText = string.format("|cffd8b4fe%d mine%s hidden — pick any tile!|r",
        mines, (mines == 1) and "" or "s")

    GenerateBoard(mines)
    ns.SetHashText("Mines SHA-Seed: " .. ST.shortHash)
    if ns.RefreshHub then ns.RefreshHub() end
    Mines:Refresh()
end

local function PickRandomTile()
    if ST.state ~= "ACTIVE" then return end
    local hidden = {}
    for i = 1, CFG.TOTAL_TILES do
        if ST.board[i] and ST.board[i].state == "HIDDEN" then
            table.insert(hidden, i)
        end
    end
    if #hidden == 0 then return end
    local pick = math.floor(ns.NextRandomFloat() * #hidden) + 1
    if pick < 1 then pick = 1 end
    if pick > #hidden then pick = #hidden end
    RevealTile(hidden[pick])
end

local function SetMineCount(val)
    if ST.state == "ACTIVE" then return end
    ST.selectedMines = ClampMines(val)
    if UI.mineInput and not UI.mineInput:HasFocus() then
        UI.mineInput:SetText(tostring(ST.selectedMines))
    end
    Mines:Refresh()
end

-- ============================================================================
-- Visual Refresh
-- ============================================================================
local function RefreshTile(btn, idx)
    local t = ST.board[idx]
    local isActive = (ST.state == "ACTIVE")

    btn.gemArt:Hide()
    btn.gemArt:SetAlpha(1.0)
    btn.mineArt:Hide()
    btn.mineArt:SetAlpha(1.0)
    btn.qText:Show()

    if not t then
        ns.StyleBox(btn, COLORS.bgPanel, COLORS.border)
        btn.qText:SetText("|cff444455?|r")
        btn:Disable()
        return
    end

    if t.state == "HIDDEN" then
        ns.StyleBox(btn, COLORS.bgPanel, isActive and COLORS.purpleBtn or COLORS.border)
        btn.qText:SetText(isActive and "|cffd8b4fe?|r" or "|cff444455?|r")
        if isActive then btn:Enable() else btn:Disable() end
    elseif t.state == "GEM" then
        ns.StyleBox(btn, COLORS.winGreenDim, COLORS.winGreen)
        btn.qText:Hide()
        btn.gemArt:Show()
        btn:Disable()
    elseif t.state == "BOOM" then
        ns.StyleBox(btn, COLORS.crashRedDim, COLORS.crashRed)
        btn.qText:Hide()
        btn.mineArt:Show()
        btn:Disable()
    elseif t.state == "GEM_UNPICKED" then
        ns.StyleBox(btn, COLORS.bgMain, COLORS.border)
        btn.qText:Hide()
        btn.gemArt:SetAlpha(0.42)
        btn.gemArt:Show()
        btn:Disable()
    elseif t.state == "MINE_UNPICKED" then
        ns.StyleBox(btn, COLORS.bgMain, COLORS.gold)
        btn.qText:Hide()
        btn.mineArt:SetAlpha(0.55)
        btn.mineArt:Show()
        btn:Disable()
    end
end

function Mines:IsBusy()
    return ST.state == "ACTIVE"
end

function Mines:Refresh()
    if not UI.frame then return end
    local db = ns.db
    local isActive = (ST.state == "ACTIVE")
    local mines = isActive and ST.activeMines or ST.selectedMines
    local betVal = isActive and ST.activeBet or math.max(0, tonumber(UI.betInput and UI.betInput:GetText()) or 0)

    -- Left Controls
    if UI.betInput then
        UI.betInput:EnableMouse(not isActive)
        UI.betInput:SetAlpha(isActive and 0.55 or 1.0)
    end
    if UI.mineInput then
        if not UI.mineInput:HasFocus() then
            UI.mineInput:SetText(tostring(mines))
        end
        UI.mineInput:EnableMouse(not isActive)
        UI.mineInput:SetAlpha(isActive and 0.55 or 1.0)
    end
    ns.SetButtonEnabled(UI.btnHalf, not isActive)
    ns.SetButtonEnabled(UI.btn2x, not isActive)
    ns.SetButtonEnabled(UI.btnMax, not isActive)
    ns.SetButtonEnabled(UI.mineMinusBtn, not isActive and mines > CFG.MIN_MINES)
    ns.SetButtonEnabled(UI.minePlusBtn, not isActive and mines < CFG.MAX_MINES)

    for idx, pBtn in ipairs(UI.presetBtns) do
        local pVal = CFG.MINE_PRESETS[idx]
        local activePreset = (mines == pVal)
        pBtn.isPrimary = activePreset
        pBtn.customCol = activePreset and COLORS.purpleBtn or COLORS.bgInput
        ns.StyleBox(pBtn, pBtn.customCol, activePreset and COLORS.purpleBright or COLORS.border)
        ns.SetButtonEnabled(pBtn, not isActive)
    end

    if isActive then
        if ST.gemsFound >= 1 then
            local curMult = ComputeMultiplier(ST.activeMines, ST.gemsFound)
            local payout  = ComputePayout(ST.activeBet, curMult)
            UI.actionBtnText:SetText(string.format("Cash Out (%.2f C)", payout))
            UI.actionBtn.isPrimary = true
            UI.actionBtn.customCol = COLORS.winGreenDim
            ns.StyleBox(UI.actionBtn, COLORS.winGreenDim, COLORS.winGreen)
            ns.SetButtonEnabled(UI.actionBtn, true)
        else
            UI.actionBtnText:SetText("Pick a Tile...")
            UI.actionBtn.isPrimary = false
            UI.actionBtn.customCol = COLORS.bgInput
            ns.StyleBox(UI.actionBtn, COLORS.bgInput, COLORS.border)
            ns.SetButtonEnabled(UI.actionBtn, false)
        end
        ns.SetButtonEnabled(UI.randomBtn, true)
    else
        UI.actionBtnText:SetText("Start Game")
        UI.actionBtn.isPrimary = true
        UI.actionBtn.customCol = COLORS.purpleBtn
        ns.StyleBox(UI.actionBtn, COLORS.purpleBtn, COLORS.purpleBright)
        ns.SetButtonEnabled(UI.actionBtn, true)
        ns.SetButtonEnabled(UI.randomBtn, false)
    end

    -- 5x5 Tiles
    for i = 1, CFG.TOTAL_TILES do
        if UI.tiles[i] then
            RefreshTile(UI.tiles[i], i)
        end
    end

    -- Telemetry Stack
    local maxSafe = CFG.TOTAL_TILES - mines
    local nextGemIdx = isActive and (ST.gemsFound + 1) or 1
    local remTiles = CFG.TOTAL_TILES - (isActive and ST.gemsFound or 0)
    local remSafe  = math.max(0, maxSafe - (isActive and ST.gemsFound or 0))
    local safePct  = (remTiles > 0) and ((remSafe / remTiles) * 100) or 0

    if isActive then
        if ST.gemsFound >= 1 then
            local curMult = ComputeMultiplier(mines, ST.gemsFound)
            local payout  = ComputePayout(betVal, curMult)
            local profit  = ComputeProfit(betVal, curMult)
            ns.StyleBox(UI.multCard, COLORS.winGreenDim, COLORS.winGreen)
            UI.multSubText:SetText("|cff42d98fCURRENT MULTIPLIER|r")
            UI.multValText:SetText(string.format("|cff42d98f%.2fx|r", curMult))
            UI.payoutText:SetText(string.format("Payout: |cffffffff%.2f C|r  |cff42d98f(+%.2f)|r", payout, profit))
        else
            ns.StyleBox(UI.multCard, COLORS.bgPanel, COLORS.purpleBright)
            UI.multSubText:SetText("|cffd8b4feACTIVE ROUND — 0 GEMS|r")
            UI.multValText:SetText("|cffffffff1.00x|r")
            UI.payoutText:SetText(string.format("Bet Locked: |cffffffff%.2f C|r", betVal))
        end
    elseif ST.lastOutcome == "WIN" then
        ns.StyleBox(UI.multCard, COLORS.winGreenDim, COLORS.winGreen)
        UI.multSubText:SetText("|cff42d98fLAST ROUND — CASHED OUT|r")
        UI.multValText:SetText(string.format("|cff42d98f%.2fx|r", ST.lastMult))
        UI.payoutText:SetText(string.format("Net Profit: |cff42d98f+%.2f C|r", ST.lastProfit))
    elseif ST.lastOutcome == "BUST" then
        ns.StyleBox(UI.multCard, COLORS.crashRedDim, COLORS.crashRed)
        UI.multSubText:SetText("|cffe63946LAST ROUND — BUSTED|r")
        UI.multValText:SetText("|cffe639460.00x|r")
        UI.payoutText:SetText(string.format("Lost Wager: |cffe63946-%.2f C|r", ST.activeBet))
    else
        local firstMult = ComputeMultiplier(mines, 1)
        ns.StyleBox(UI.multCard, COLORS.bgPanel, COLORS.purpleBright)
        UI.multSubText:SetText("|cff8888991ST GEM MULTIPLIER|r")
        UI.multValText:SetText(string.format("|cffd8b4fe%.2fx|r", firstMult))
        UI.payoutText:SetText(string.format("1st Gem Profit: |cff42d98f+%.2f C|r", ComputeProfit(betVal, firstMult)))
    end

    if nextGemIdx <= maxSafe then
        local nextMult = ComputeMultiplier(mines, nextGemIdx)
        local nextProf = ComputeProfit(betVal, nextMult)
        UI.nextMultText:SetText(string.format("|cffd8b4fe%.2fx|r", nextMult))
        UI.nextProfText:SetText(string.format("|cff42d98f+%.2f C|r", nextProf))
    else
        UI.nextMultText:SetText("|cff888899—|r")
        UI.nextProfText:SetText("|cff888899—|r")
    end
    UI.chanceText:SetText(string.format("|cfff5c747%.1f%%|r", safePct))
    UI.gemsText:SetText(string.format("|cffffffff%d/%d|r Gems  •  |cffe63946%d|r Mines",
        isActive and ST.gemsFound or 0, maxSafe, mines))

    if UI.statusText then
        UI.statusText:SetText(ST.statusBannerText)
    end

    -- Ticker Pills
    local hist = (db and db.minesHistory) or {}
    for i = 1, CFG.NUM_TICKER_PILLS do
        local pill = UI.tickerPills[i]
        local item = hist[i]
        if item then
            pill:Show()
            if item.won then
                ns.StyleBox(pill, COLORS.winGreenDim, COLORS.winGreen)
                pill.text:SetText(string.format("|cff42d98f%.2fx|r", item.mult or 0))
            else
                ns.StyleBox(pill, COLORS.crashRedDim, COLORS.crashRed)
                pill.text:SetText("|cffe63946BOOM|r")
            end
        else
            pill:Hide()
        end
    end

    -- Personal History Rows
    local log = (db and db.minesPersonalLog) or {}
    for i = 1, CFG.NUM_HISTORY_ROWS do
        local row = UI.personalRows[i]
        local entry = log[i]
        if entry then
            row:Show()
            row.left:SetText(string.format("|cffffffff%dG|r |cff888899(%dM)|r", entry.gems or 0, entry.mines or 3))
            if entry.won then
                row.bgTex:SetColorTexture(unpack(COLORS.purpleDim))
                row.right:SetText(string.format("|cffd8b4fe%.2fx|r |cff42d98f+%.2f|r", entry.mult or 0, entry.profit or 0))
            else
                row.bgTex:SetColorTexture(unpack(COLORS.crashRedDim))
                row.right:SetText(string.format("|cffe63946-%.2f|r", entry.bet or 0))
            end
        else
            row:Hide()
        end
    end

    if ns.RefreshRulesPopoverIfShown then ns.RefreshRulesPopoverIfShown() end
end

local function FormatComma(n)
    local s = tostring(math.floor(tonumber(n) or 0))
    local k
    while true do
        s, k = string.gsub(s, "^(-?%d+)(%d%d%d)", "%1,%2")
        if k == 0 then break end
    end
    return s
end

function Mines:GetRules()
    local rtp = 100 - CFG.HOUSE_EDGE_PCT
    local mines = (ST.state == "ACTIVE") and ST.activeMines or ST.selectedMines
    local safeTiles = CFG.TOTAL_TILES - mines
    local firstMult = ComputeMultiplier(mines, 1)
    local clearMult = ComputeMultiplier(mines, safeTiles)
    return {
        title    = "MINES",
        subtitle = string.format("%dx%d Grid • %d–%d Mines • %g%% Edge (%g%% RTP)",
            CFG.GRID_DIM, CFG.GRID_DIM, CFG.MIN_MINES, CFG.MAX_MINES, CFG.HOUSE_EDGE_PCT, rtp),
        howTo    = {
            "Set your bet and mine count, then click Start Game to hide mines on the board.",
            "Click tiles (or Pick Random Tile) to uncover safe gems and boost your multiplier.",
            "Click Cash Out after 1+ gems to bank your payout; hitting any mine busts the bet.",
        },
        rules    = {
            { label = "Board & Mines",    value = string.format("%dx%d (%d tiles) • %d–%d Mines", CFG.GRID_DIM, CFG.GRID_DIM, CFG.TOTAL_TILES, CFG.MIN_MINES, CFG.MAX_MINES) },
            { label = "House Edge / RTP", value = string.format("%g%% Edge (%g%% RTP)", CFG.HOUSE_EDGE_PCT, rtp) },
            { label = "Max Multiplier",   value = string.format("%sx (auto-cashout on full clear)", FormatComma(CFG.MAX_MULT)) },
        },
        live     = {
            { label = string.format("Setup (%d Mines)", mines), value = string.format("%d Gems • 1st: %.2fx • Clear: %.2fx", safeTiles, firstMult, clearMult) },
        },
    }
end

function Mines:OnShow()
    if ST.state == "ACTIVE" and ST.shortHash ~= "" then
        ns.SetHashText("Mines SHA-Seed: " .. ST.shortHash)
    elseif ST.shortHash ~= "" then
        ns.SetHashText("Mines SHA-Seed: " .. ST.shortHash)
    else
        ns.SetHashText(string.format("Mines — %dx%d Grid | %d-%d Mines | %g%% House Edge",
            CFG.GRID_DIM, CFG.GRID_DIM, CFG.MIN_MINES, CFG.MAX_MINES, CFG.HOUSE_EDGE_PCT))
    end
    self:Refresh()
end

function Mines:OnHide()
end

-- ============================================================================
-- Frame Construction (Zero BackdropTemplate)
-- ============================================================================
function Mines:Build(parent)
    UI.frame = CreateFrame("Frame", "VoidCasinoMinesFrame", parent)
    UI.frame:SetAllPoints()

    -- 1. Left Control Panel (230 x 340)
    local left = CreateFrame("Frame", nil, UI.frame)
    left:SetPoint("TOPLEFT", 0, 0)
    left:SetSize(230, 340)
    ns.StyleBox(left, COLORS.bgPanel, COLORS.border)

    UI.actionBtn = ns.CreateCustomButton(left, 206, 38, "Start Game", true)
    UI.actionBtn:SetPoint("TOP", 0, -10)
    UI.actionBtnText = UI.actionBtn.label
    UI.actionBtn:SetScript("OnClick", StartRound)

    UI.randomBtn = ns.CreateCustomButton(left, 206, 24, "Pick Random Tile", false)
    UI.randomBtn.label:SetFontObject("GameFontHighlightSmall")
    UI.randomBtn:SetPoint("TOP", UI.actionBtn, "BOTTOM", 0, -6)
    UI.randomBtn:SetScript("OnClick", PickRandomTile)

    local betLbl = left:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    betLbl:SetPoint("TOPLEFT", 12, -84)
    betLbl:SetText("Bet Amount")
    betLbl:SetTextColor(unpack(COLORS.textMuted))

    local betBox = CreateFrame("Frame", nil, left)
    betBox:SetSize(206, 28)
    betBox:SetPoint("TOPLEFT", 12, -98)
    ns.StyleBox(betBox, COLORS.bgInput, COLORS.border)

    UI.betInput = CreateFrame("EditBox", nil, betBox)
    UI.betInput:SetSize(96, 24)
    UI.betInput:SetPoint("LEFT", 8, 0)
    UI.betInput:SetFontObject("GameFontHighlight")
    UI.betInput:SetAutoFocus(false)
    UI.betInput:SetText("100")
    UI.betInput:SetScript("OnEscapePressed", function(self) self:ClearFocus() end)
    UI.betInput:SetScript("OnEnterPressed", function(self) self:ClearFocus() end)
    UI.betInput:SetScript("OnTextChanged", function(_, userInput)
        if userInput then Mines:Refresh() end
    end)

    UI.btnMax = ns.CreateCustomButton(betBox, 36, 22, "Max", false)
    UI.btnMax.label:SetFontObject("GameFontHighlightSmall")
    UI.btnMax:SetPoint("RIGHT", -3, 0)
    UI.btnMax:SetScript("OnClick", function()
        ns.CheckBankrollRefill()
        local bal = (ns.db and ns.db.credits) or 0
        UI.betInput:SetText(string.format("%.2f", math.max(0, bal)))
        Mines:Refresh()
    end)

    UI.btn2x = ns.CreateCustomButton(betBox, 32, 22, "2x", false)
    UI.btn2x.label:SetFontObject("GameFontHighlightSmall")
    UI.btn2x:SetPoint("RIGHT", UI.btnMax, "LEFT", -3, 0)
    UI.btn2x:SetScript("OnClick", function()
        local cur = tonumber(UI.betInput:GetText()) or 0
        local bal = (ns.db and ns.db.credits) or 0
        local nxt = math.min(bal, cur * 2)
        if bal >= 1 then nxt = math.max(1, nxt) else nxt = math.max(0, math.floor(nxt * 100 + 1e-6) / 100) end
        UI.betInput:SetText(string.format("%.2f", nxt))
        Mines:Refresh()
    end)

    UI.btnHalf = ns.CreateCustomButton(betBox, 32, 22, "1/2", false)
    UI.btnHalf.label:SetFontObject("GameFontHighlightSmall")
    UI.btnHalf:SetPoint("RIGHT", UI.btn2x, "LEFT", -3, 0)
    UI.btnHalf:SetScript("OnClick", function()
        local cur = tonumber(UI.betInput:GetText()) or 0
        local bal = (ns.db and ns.db.credits) or 0
        local nxt = math.floor((cur / 2) * 100 + 1e-6) / 100
        if bal >= 1 then nxt = math.max(1, nxt)
        elseif bal > 0 then nxt = math.max(0.01, math.min(bal, nxt))
        else nxt = 0 end
        UI.betInput:SetText(string.format("%.2f", nxt))
        Mines:Refresh()
    end)

    local mineLbl = left:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    mineLbl:SetPoint("TOPLEFT", 12, -132)
    mineLbl:SetText(string.format("Mines (%d - %d)", CFG.MIN_MINES, CFG.MAX_MINES))
    mineLbl:SetTextColor(unpack(COLORS.textMuted))

    UI.mineMinusBtn = ns.CreateCustomButton(left, 28, 24, "-", false)
    UI.mineMinusBtn:SetPoint("TOPLEFT", 12, -146)
    UI.mineMinusBtn:SetScript("OnClick", function()
        SetMineCount(ST.selectedMines - 1)
    end)

    UI.mineInput = ns.CreateEditBox(left, 142, 24, tostring(CFG.DEFAULT_MINES))
    UI.mineInput:SetPoint("LEFT", UI.mineMinusBtn, "RIGHT", 4, 0)
    UI.mineInput:SetJustifyH("CENTER")
    UI.mineInput:SetScript("OnTextChanged", function(self, userInput)
        if not userInput or ST.state == "ACTIVE" then return end
        local n = tonumber(self:GetText())
        if n then
            ST.selectedMines = ClampMines(n)
            Mines:Refresh()
        end
    end)

    UI.minePlusBtn = ns.CreateCustomButton(left, 28, 24, "+", false)
    UI.minePlusBtn:SetPoint("LEFT", UI.mineInput, "RIGHT", 4, 0)
    UI.minePlusBtn:SetScript("OnClick", function()
        SetMineCount(ST.selectedMines + 1)
    end)

    for idx, val in ipairs(CFG.MINE_PRESETS) do
        local pBtn = ns.CreateCustomButton(left, 38, 20, tostring(val), false)
        pBtn.label:SetFontObject("GameFontHighlightSmall")
        pBtn:SetPoint("TOPLEFT", 12 + (idx - 1) * 42, -174)
        pBtn:SetScript("OnClick", function()
            SetMineCount(val)
        end)
        UI.presetBtns[idx] = pBtn
    end

    local histLbl = left:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    histLbl:SetPoint("TOPLEFT", 12, -204)
    histLbl:SetText("Recent Rounds")
    histLbl:SetTextColor(unpack(COLORS.textMuted))

    for i = 1, CFG.NUM_HISTORY_ROWS do
        local row = CreateFrame("Frame", nil, left)
        row:SetSize(206, 20)
        row:SetPoint("TOPLEFT", 12, -220 - (i - 1) * 23)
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

    -- 2. Right Interactive Minefield & Telemetry Panel (554 x 340)
    local right = CreateFrame("Frame", nil, UI.frame)
    right:SetPoint("TOPLEFT", left, "TOPRIGHT", 12, 0)
    right:SetPoint("TOPRIGHT", 0, 0)
    right:SetHeight(340)
    ns.StyleBox(right, COLORS.bgPanel, COLORS.border)

    local tickerBar = CreateFrame("Frame", nil, right)
    tickerBar:SetPoint("TOPLEFT", 8, -8)
    tickerBar:SetPoint("TOPRIGHT", -8, -8)
    tickerBar:SetHeight(22)
    tickerBar:SetClipsChildren(true)

    for i = 1, CFG.NUM_TICKER_PILLS do
        local pill = CreateFrame("Frame", nil, tickerBar)
        pill:SetSize(48, 20)
        pill:SetPoint("LEFT", (i - 1) * 52, 0)
        ns.StyleBox(pill, COLORS.bgInput, COLORS.border)
        pill.text = pill:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        pill.text:SetPoint("CENTER")
        pill:Hide()
        UI.tickerPills[i] = pill
    end

    local stage = CreateFrame("Frame", nil, right)
    stage:SetPoint("TOPLEFT", 8, -36)
    stage:SetPoint("BOTTOMRIGHT", -8, 8)
    ns.StyleBox(stage, COLORS.bgInput, COLORS.border)

    -- 5x5 Grid Container (256 x 256)
    local gridWrap = CreateFrame("Frame", nil, stage)
    gridWrap:SetSize(256, 256)
    gridWrap:SetPoint("TOPLEFT", 14, -20)
    ns.StyleBox(gridWrap, COLORS.bgMain, COLORS.purpleBright)

    for i = 1, CFG.TOTAL_TILES do
        local idx = i
        local row = math.floor((i - 1) / CFG.GRID_DIM)
        local col = (i - 1) % CFG.GRID_DIM
        local btn = CreateFrame("Button", nil, gridWrap)
        btn:SetSize(46, 46)
        btn:SetPoint("TOPLEFT", 5 + col * 50, -5 - row * 50)
        ns.StyleBox(btn, COLORS.bgPanel, COLORS.border)

        btn.qText = btn:CreateFontString(nil, "OVERLAY", "GameFontNormal")
        btn.qText:SetPoint("CENTER")
        btn.qText:SetText("?")

        btn.gemArt = CreateGemArt(btn)
        btn.mineArt = CreateMineArt(btn)

        btn:SetScript("OnClick", function()
            RevealTile(idx)
        end)
        btn:SetScript("OnEnter", function(self)
            local t = ST.board[idx]
            if ST.state == "ACTIVE" and t and t.state == "HIDDEN" then
                self.bgTex:SetColorTexture(unpack(COLORS.bgHover))
            end
        end)
        btn:SetScript("OnLeave", function()
            RefreshTile(btn, idx)
        end)

        UI.tiles[idx] = btn
    end

    -- Right Telemetry Stack
    local infoCol = CreateFrame("Frame", nil, stage)
    infoCol:SetPoint("TOPLEFT", gridWrap, "TOPRIGHT", 14, 0)
    infoCol:SetPoint("BOTTOMRIGHT", -14, 20)

    UI.multCard = CreateFrame("Frame", nil, infoCol)
    UI.multCard:SetPoint("TOPLEFT", 0, 0)
    UI.multCard:SetPoint("TOPRIGHT", 0, 0)
    UI.multCard:SetHeight(86)
    ns.StyleBox(UI.multCard, COLORS.bgPanel, COLORS.purpleBright)

    UI.multSubText = UI.multCard:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    UI.multSubText:SetPoint("TOP", 0, -10)

    UI.multValText = UI.multCard:CreateFontString(nil, "OVERLAY", "GameFontNormalHuge")
    UI.multValText:SetPoint("CENTER", 0, 2)

    UI.payoutText = UI.multCard:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    UI.payoutText:SetPoint("BOTTOM", 0, 10)

    local nextCard = CreateFrame("Frame", nil, infoCol)
    nextCard:SetPoint("TOPLEFT", UI.multCard, "BOTTOMLEFT", 0, -10)
    nextCard:SetPoint("TOPRIGHT", UI.multCard, "BOTTOMRIGHT", 0, -10)
    nextCard:SetHeight(96)
    ns.StyleBox(nextCard, COLORS.bgPanel, COLORS.border)

    local nextHdr = nextCard:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    nextHdr:SetPoint("TOPLEFT", 12, -10)
    nextHdr:SetText("|cff888899Next Gem Multiplier|r")

    UI.nextMultText = nextCard:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    UI.nextMultText:SetPoint("TOPRIGHT", -12, -9)

    local profHdr = nextCard:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    profHdr:SetPoint("TOPLEFT", 12, -31)
    profHdr:SetText("|cff888899Profit on Next Gem|r")

    UI.nextProfText = nextCard:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    UI.nextProfText:SetPoint("TOPRIGHT", -12, -31)

    local chanHdr = nextCard:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    chanHdr:SetPoint("TOPLEFT", 12, -52)
    chanHdr:SetText("|cff888899Next Safe Chance|r")

    UI.chanceText = nextCard:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    UI.chanceText:SetPoint("TOPRIGHT", -12, -52)

    UI.gemsText = nextCard:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    UI.gemsText:SetPoint("BOTTOM", 0, 10)

    UI.statusCard = CreateFrame("Frame", nil, infoCol)
    UI.statusCard:SetPoint("TOPLEFT", nextCard, "BOTTOMLEFT", 0, -10)
    UI.statusCard:SetPoint("BOTTOMRIGHT", 0, 0)
    ns.StyleBox(UI.statusCard, COLORS.bgPanel, COLORS.border)

    UI.statusText = UI.statusCard:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    UI.statusText:SetPoint("LEFT", 10, 0)
    UI.statusText:SetPoint("RIGHT", -10, 0)
    UI.statusText:SetJustifyH("CENTER")

    self:Refresh()
    return UI.frame
end

ns.RegisterGame("MINES", Mines)
