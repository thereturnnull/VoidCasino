-- ============================================================================
-- VoidCasino - Systems/Hub.lua
-- Compact Hub Shell, Cascading Navigation, Wallet Popover, Collapsible Log & Guild Drawer
-- ============================================================================

local ADDON_NAME, ns = ...
local COLORS = ns.COLORS

local CFG = {
    WIDTH            = 820,
    HEIGHT_COLLAPSED = 430,
    HEIGHT_EXPANDED  = 568,
    HEADER_H         = 42,
    STAGE_H          = 340,
    FOOTER_H         = 26,
    LOG_H            = 132,
    DRAWER_W         = 296,
    TOP_N            = 5,
}

local DRAWER_LABELS = {
    OVERALL   = "Hub Overview (Balance & Peak)",
    CRASH     = "Crash",
    BLACKJACK = "Blackjack",
    ROULETTE  = "Roulette",
    POKER     = "Video Poker",
    HILO      = "Hi-Lo",
    CRAPS     = "Craps",
}

local UI = {
    mainFrame         = nil,
    clanDrawer        = nil,
    clanHeaderSubText = nil,
    drawerDropdown    = nil,
    lbTitleText       = nil,
    clanWinsTitleText = nil,
    playBtn           = nil,
    playLabel         = nil,
    pvpAlertBtn       = nil,
    balBtn            = nil,
    balText           = nil,
    menuBtn           = nil,
    walletPopover     = nil,
    walletRows        = {},
    walletRefillText  = nil,
    gameStage         = nil,
    footerBar         = nil,
    logToggleBtn      = nil,
    latestLogText     = nil,
    hashText          = nil,
    bottomPanel       = nil,
    mountedFrames     = {},
    mountedPvPFrames  = {},
    allBetRows        = {},
    leaderboardRows   = {},
    clanFeedRows      = {},
}

local ST = {
    activeSection    = "SOLO",
    activeGameId     = "CRASH",
    activePvPView    = "LOBBY",
    activeDrawerTab  = "OVERALL",
    roundLogExpanded = false,
    tickAccum        = 0,
    pendingPvPCount  = 0,
}

-- ============================================================================
-- Helpers & Public State Queries
-- ============================================================================
function ns.SetHashText(text)
    if UI.hashText then
        UI.hashText:SetText(text or "")
    end
end

function ns.IsHubShown()
    return UI.mainFrame and UI.mainFrame:IsShown() and true or false
end

function ns.CloseClanDrawer()
    if UI.clanDrawer then
        UI.clanDrawer:Hide()
    end
end

local function PinMainFrameTopLeft()
    local f = UI.mainFrame
    if not f then return end
    local left = f:GetLeft()
    local top = f:GetTop()
    if left and top then
        f:ClearAllPoints()
        f:SetPoint("TOPLEFT", UIParent, "BOTTOMLEFT", left, top)
    end
end

local function GetGameLabel(gameId)
    for _, info in ipairs(ns.GameOrder) do
        if info.id == gameId then return info.label end
    end
    return "Crash"
end

local function GetPvPViewLabel(viewId)
    if viewId == "LOBBY" or not viewId then return "Lobby" end
    for _, info in ipairs(ns.PvPOrder) do
        if info.id == viewId then return info.label end
    end
    return "Lobby"
end

local function UpdatePlaySelectorText()
    if not UI.playLabel then return end
    if ST.activeSection == "SOLO" then
        UI.playLabel:SetText("|cff9d4eddSolo|r |cff666677•|r |cffffffff" .. GetGameLabel(ST.activeGameId) .. "|r")
    else
        UI.playLabel:SetText("|cff9d4eddPvP|r |cff666677•|r |cffffffff" .. GetPvPViewLabel(ST.activePvPView) .. "|r")
    end
end

function ns.UpdatePvPBadge(count)
    local n = tonumber(count) or 0
    ST.pendingPvPCount = n
    if UI.pvpAlertBtn then
        if n > 0 then
            UI.pvpAlertBtn.label:SetText(string.format("|cfff5c747PvP (%d)|r", n))
            UI.pvpAlertBtn:Show()
        else
            UI.pvpAlertBtn:Hide()
        end
    end
    if ns.Minimap and ns.Minimap.SetPvPBadge then
        ns.Minimap:SetPvPBadge(n)
    end
end

-- ============================================================================
-- Round Log Collapse / Expand & Latest Footer Preview
-- ============================================================================
local function SetRoundLogExpanded(expanded)
    ST.roundLogExpanded = expanded and true or false
    if not UI.mainFrame then return end

    PinMainFrameTopLeft()
    if ST.roundLogExpanded then
        if UI.bottomPanel then UI.bottomPanel:Show() end
        if UI.logToggleBtn then
            UI.logToggleBtn.label:SetText("|cffd8b4fev Round Log|r")
            ns.StyleBox(UI.logToggleBtn, COLORS.purpleDim, COLORS.purpleBright)
            UI.logToggleBtn.customCol = COLORS.purpleDim
        end
        UI.mainFrame:SetHeight(CFG.HEIGHT_EXPANDED)
    else
        if UI.bottomPanel then UI.bottomPanel:Hide() end
        if UI.logToggleBtn then
            UI.logToggleBtn.label:SetText("|cff888899> Round Log|r")
            ns.StyleBox(UI.logToggleBtn, COLORS.bgInput, COLORS.border)
            UI.logToggleBtn.customCol = COLORS.bgInput
        end
        UI.mainFrame:SetHeight(CFG.HEIGHT_COLLAPSED)
    end
end

local function ToggleRoundLog()
    SetRoundLogExpanded(not ST.roundLogExpanded)
end

local function FormatLatestPreview(entry)
    if not entry then
        return "|cff666677No rounds logged yet|r"
    end
    local myDisplay = ns.GetMyFormattedName()
    if entry.isPvP then
        local tag = "|cff9d4edd[" .. (entry.tag or "PvP") .. "]|r "
        local targetStr
        if entry.playerCount and entry.playerCount > 2 then
            targetStr = string.format("You (%dP)", entry.playerCount)
        else
            targetStr = "You vs " .. ns.FormatPlayerName(entry.opponent or "Opponent")
        end
        if entry.isDraw then
            if (entry.profit or 0) > 0.005 then
                return string.format("%s|cffffffff%s|r  |cfff5c747SPLIT +%.2f|r", tag, targetStr, entry.profit)
            end
            return string.format("%s|cffffffff%s|r  |cfff5c747DRAW|r", tag, targetStr)
        elseif entry.won then
            return string.format("%s|cffffffff%s|r  |cff42d98f+%.2f|r", tag, targetStr, entry.profit or entry.bet or 0)
        else
            return string.format("%s|cffffffff%s|r  |cffe63946-%.2f|r", tag, targetStr, entry.bet or 0)
        end
    else
        local dispName = entry.isSelf and myDisplay or ns.FormatPlayerName(entry.player or myDisplay)
        local isMe = entry.isSelf or (dispName == myDisplay)
        local who = isMe and "You" or dispName
        local tag = "|cff9d4edd[" .. (entry.tag or ns.GetGameTag(entry.game)) .. "]|r "
        if entry.won then
            return string.format("%s|cffffffff%s|r |cff888899%.2fx|r  |cff42d98f+%.2f|r", tag, who, entry.mult or 0, entry.profit or 0)
        else
            return string.format("%s|cffffffff%s|r |cff888899@%.2fx|r  |cffe63946-%.2f|r", tag, who, entry.mult or 0, entry.bet or 0)
        end
    end
end

-- ============================================================================
-- Header Balance Pill & Wallet Popover
-- ============================================================================
local function GetRefillRemaining()
    local db = ns.db
    if not db then return nil end
    if db.emptyTimestamp and db.emptyTimestamp > 0 and db.credits < 0.01 and not ns.HasActiveWager() then
        return math.max(0, ns.REFILL_COOLDOWN - (GetServerTime() - db.emptyTimestamp))
    end
    return nil
end

local function UpdateBalanceAndLockout()
    local db = ns.db
    if not db or not UI.balBtn or not UI.balText then return end
    local rem = GetRefillRemaining()
    if rem ~= nil then
        UI.balText:SetText("|cffe63946Refill " .. ns.FormatClock(rem) .. "|r")
        ns.StyleBox(UI.balBtn, COLORS.crashRedDim, COLORS.crashRed)
        UI.balBtn.isLockout = true
    else
        UI.balText:SetText("|cffb57edcC|r |cffffffff" .. ns.FormatCredits(db.credits) .. "|r")
        ns.StyleBox(UI.balBtn, COLORS.bgInput, COLORS.purpleBright)
        UI.balBtn.isLockout = false
    end

    if UI.walletPopover and UI.walletPopover:IsShown() and UI.walletRefillText then
        if rem ~= nil then
            UI.walletRefillText:SetText("|cffe63946Bankroll Empty — Refill in " .. ns.FormatClock(rem) .. "|r")
        else
            UI.walletRefillText:SetText("|cff888899Auto-Refill: 1,000 C after 1h at 0.00|r")
        end
    end
end

local function RefreshWalletPopover()
    local db = ns.db
    if not db or not UI.walletPopover then return end

    local p = db.netProfit or 0
    local plStr = (p >= 0)
        and string.format("|cff42d98f+%.2f C|r", p)
        or string.format("|cffe63946%.2f C|r", p)

    local peak = db.peakBalance or db.credits or ns.STARTING_CREDITS
    local pvp = db.pvpStats or { wins = 0, losses = 0, draws = 0, netProfit = 0 }
    local pvpNet = pvp.netProfit or 0
    local pvpStr = string.format("|cffffffff%dW-%dL-%dD|r  (%s%.2f|r)",
        pvp.wins or 0, pvp.losses or 0, pvp.draws or 0,
        (pvpNet >= 0) and "|cff42d98f+" or "|cffe63946", pvpNet)

    if UI.walletRows[1] then
        UI.walletRows[1].val:SetText("|cffb57edcC|r |cffffffff" .. ns.FormatCredits(db.credits) .. "|r")
    end
    if UI.walletRows[2] then
        UI.walletRows[2].val:SetText(plStr)
    end
    if UI.walletRows[3] then
        UI.walletRows[3].val:SetText(string.format("|cffffffff%dW|r / |cff888899%dL|r", db.wins or 0, db.losses or 0))
    end
    if UI.walletRows[4] then
        UI.walletRows[4].val:SetText("|cffd8b4fe" .. ns.FormatCredits(peak) .. " C|r")
    end
    if UI.walletRows[5] then
        UI.walletRows[5].val:SetText(pvpStr)
    end

    UpdateBalanceAndLockout()
end

-- ============================================================================
-- Guild Leaderboard Drawer (296 x 430, Dropdown Filtered)
-- ============================================================================
local function GetDrawerTabInfo(tabId)
    for _, tab in ipairs(ns.LeaderboardTabs) do
        if tab.id == tabId then return tab end
    end
    return ns.LeaderboardTabs[1]
end

local function SelectDrawerTab(tabId)
    ST.activeDrawerTab = tabId
    if UI.drawerDropdown and UI.drawerDropdown:GetValue() ~= tabId then
        UI.drawerDropdown:SetValue(tabId, true)
    end
    ns.RefreshClanDrawer()
end

local function ToggleClanDrawer()
    if not UI.clanDrawer then return end
    if UI.clanDrawer:IsShown() then
        UI.clanDrawer:Hide()
    else
        ns.VerifyAndSyncGuildState()
        UI.clanDrawer:Show()
        ns.RequestGuildLeaderboardSync()
        SelectDrawerTab(ST.activeDrawerTab)
    end
end

function ns.RefreshClanDrawer()
    if not UI.clanDrawer or not UI.clanDrawer:IsShown() or not ns.db then return end
    local db = ns.db
    local inValidGuild = ns.VerifyAndSyncGuildState and ns.VerifyAndSyncGuildState()
    local records = ns.GetActiveClanRecords and ns.GetActiveClanRecords() or {}
    local feed = ns.GetActiveClanFeed and ns.GetActiveClanFeed() or {}
    local tabInfo = GetDrawerTabInfo(ST.activeDrawerTab)

    UI.lbTitleText:SetText(tabInfo.title)
    UI.clanWinsTitleText:SetText(tabInfo.feedTitle)

    if not inValidGuild then
        UI.clanHeaderSubText:SetText("|cffe63946No Guild Detected|r")
        for i = 1, CFG.TOP_N do UI.leaderboardRows[i]:Hide() end
        for i = 1, CFG.TOP_N do UI.clanFeedRows[i]:Hide() end
        return
    end

    local activeGuild = (ns.GetActiveGuildName and ns.GetActiveGuildName()) or db.guildName or "Guild"
    UI.clanHeaderSubText:SetText("|cff9d4edd<" .. activeGuild .. ">|r")
    local myDisplay = ns.GetMyFormattedName()

    if ST.activeDrawerTab == "OVERALL" then
        local liveBoard = records.LIVE or {}
        local liveSorted = {}
        for playerName, rec in pairs(liveBoard) do
            if type(rec) == "table" and rec.val ~= nil then
                table.insert(liveSorted, {
                    name = ns.FormatPlayerName(playerName),
                    val  = rec.val or 0,
                })
            end
        end
        table.sort(liveSorted, function(a, b)
            if a.val == b.val then return a.name < b.name end
            return a.val > b.val
        end)

        for i = 1, CFG.TOP_N do
            local row = UI.leaderboardRows[i]
            local item = liveSorted[i]
            if item then
                row:Show()
                local nameColor = (item.name == myDisplay) and "|cffffffff" or "|cffd8b4fe"
                row.left:SetText(string.format("|cff888899#%d|r %s%s|r", i, nameColor, item.name))
                row.right:SetText(string.format("|cffb57edcC|r |cffffffff%.2f|r", item.val))
            else
                row:Hide()
            end
        end

        local peakBoard = records.PEAK or {}
        local peakSorted = {}
        for playerName, rec in pairs(peakBoard) do
            if type(rec) == "table" and (rec.val or 0) > 0 then
                table.insert(peakSorted, {
                    name = ns.FormatPlayerName(playerName),
                    val  = rec.val or 0,
                })
            end
        end
        table.sort(peakSorted, function(a, b)
            if a.val == b.val then return a.name < b.name end
            return a.val > b.val
        end)

        for i = 1, CFG.TOP_N do
            local row = UI.clanFeedRows[i]
            local item = peakSorted[i]
            if item then
                row:Show()
                local nameColor = (item.name == myDisplay) and "|cffffffff" or "|cffd8b4fe"
                row.left:SetText(string.format("|cff888899#%d|r %s%s|r", i, nameColor, item.name))
                row.right:SetText(string.format("|cffd8b4feC %.2f|r", item.val))
            else
                row:Hide()
            end
        end
    elseif ST.activeDrawerTab == "MINES" then
        local multBoard = records.MINES or {}
        local multSorted = {}
        for playerName, rec in pairs(multBoard) do
            if type(rec) == "table" and ((rec.mult or 0) > 0 or (rec.payout or 0) > 0) then
                table.insert(multSorted, {
                    name   = ns.FormatPlayerName(playerName),
                    mult   = rec.mult or 0,
                    payout = rec.payout or 0,
                })
            end
        end
        table.sort(multSorted, function(a, b)
            if a.mult == b.mult and a.payout == b.payout then return a.name < b.name end
            if a.mult == b.mult then return a.payout > b.payout end
            return a.mult > b.mult
        end)

        for i = 1, CFG.TOP_N do
            local row = UI.leaderboardRows[i]
            local item = multSorted[i]
            if item then
                row:Show()
                local nameColor = (item.name == myDisplay) and "|cffffffff" or "|cffd8b4fe"
                row.left:SetText(string.format("|cff888899#%d|r %s%s|r", i, nameColor, item.name))
                row.right:SetText(string.format("|cff9d4edd%.2fx|r |cff888899(+%.0f)|r", item.mult, item.payout))
            else
                row:Hide()
            end
        end

        local payBoard = records.MINES_PAY or {}
        local paySorted = {}
        for playerName, rec in pairs(payBoard) do
            if type(rec) == "table" and ((rec.mult or 0) > 0 or (rec.payout or 0) > 0) then
                table.insert(paySorted, {
                    name   = ns.FormatPlayerName(playerName),
                    mult   = rec.mult or 0,
                    payout = rec.payout or 0,
                })
            end
        end
        table.sort(paySorted, function(a, b)
            if a.payout == b.payout and a.mult == b.mult then return a.name < b.name end
            if a.payout == b.payout then return a.mult > b.mult end
            return a.payout > b.payout
        end)

        for i = 1, CFG.TOP_N do
            local row = UI.clanFeedRows[i]
            local item = paySorted[i]
            if item then
                row:Show()
                local nameColor = (item.name == myDisplay) and "|cffffffff" or "|cffd8b4fe"
                row.left:SetText(string.format("|cff888899#%d|r %s%s|r", i, nameColor, item.name))
                row.right:SetText(string.format("|cff9d4edd+%.0f|r |cff888899(%.2fx)|r", item.payout, item.mult))
            else
                row:Hide()
            end
        end
    else
        local board = records[ST.activeDrawerTab] or {}
        local sorted = {}
        for playerName, rec in pairs(board) do
            if type(rec) == "table" and ((rec.mult or 0) > 0 or (rec.payout or 0) > 0) then
                table.insert(sorted, {
                    name   = ns.FormatPlayerName(playerName),
                    mult   = rec.mult or 0,
                    payout = rec.payout or 0,
                })
            end
        end
        local isMultRanked = (ST.activeDrawerTab == "CRASH" or ST.activeDrawerTab == "HILO")
        table.sort(sorted, function(a, b)
            if a.mult == b.mult and a.payout == b.payout then
                return a.name < b.name
            end
            if isMultRanked then
                if a.mult == b.mult then return a.payout > b.payout end
                return a.mult > b.mult
            else
                if a.payout == b.payout then return a.mult > b.mult end
                return a.payout > b.payout
            end
        end)

        for i = 1, CFG.TOP_N do
            local row = UI.leaderboardRows[i]
            local item = sorted[i]
            if item then
                row:Show()
                local nameColor = (item.name == myDisplay) and "|cffffffff" or "|cffd8b4fe"
                row.left:SetText(string.format("|cff888899#%d|r %s%s|r", i, nameColor, item.name))
                if isMultRanked then
                    row.right:SetText(string.format("|cff9d4edd%.2fx|r |cff888899(+%.0f)|r", item.mult, item.payout))
                else
                    row.right:SetText(string.format("|cff9d4edd+%.0f|r |cff888899(%.2fx)|r", item.payout, item.mult))
                end
            else
                row:Hide()
            end
        end

        local filteredWins = {}
        for _, win in ipairs(feed) do
            local winGameId = ns.NormalizeGameId(win.game)
            if winGameId == ST.activeDrawerTab then
                table.insert(filteredWins, win)
                if #filteredWins >= CFG.TOP_N then break end
            end
        end

        for i = 1, CFG.TOP_N do
            local row = UI.clanFeedRows[i]
            local win = filteredWins[i]
            if win then
                row:Show()
                local dispName = ns.FormatPlayerName(win.player)
                local nameColor = (dispName == myDisplay) and "|cffffffff" or "|cffd8b4fe"
                row.left:SetText(string.format("%s%s|r |cff888899@%.2fx|r", nameColor, dispName, win.mult))
                row.right:SetText(string.format("|cff9d4edd+%.2f|r", win.profit))
            else
                row:Hide()
            end
        end
    end
end

-- ============================================================================
-- Header Cascading Menus
-- ============================================================================
local function BuildPlayMenuItems()
    local pending = ST.pendingPvPCount or 0
    if ns.PvP and ns.PvP.GetIncomingCount then
        pending = ns.PvP:GetIncomingCount()
    end

    local soloSub = { { type = "header", label = "SOLO GAMES" } }
    for _, info in ipairs(ns.GameOrder) do
        local gid = info.id
        table.insert(soloSub, {
            label     = info.label,
            rightText = "|cff888899" .. info.tag .. "|r",
            selected  = function() return ST.activeSection == "SOLO" and ST.activeGameId == gid end,
            onClick   = function() ns.SelectGame(gid) end,
        })
    end

    local pvpSub = {
        { type = "header", label = "PVP ARENA" },
        {
            label     = "PvP Lobby",
            rightText = (pending > 0) and ("|cfff5c747" .. pending .. " Invite|r") or "|cff888899Tables|r",
            selected  = function() return ST.activeSection == "PVP" and ST.activePvPView == "LOBBY" end,
            onClick   = function() ns.SelectPvPView("LOBBY") end,
        },
        { type = "separator" },
    }
    for _, info in ipairs(ns.PvPOrder) do
        local pid = info.id
        table.insert(pvpSub, {
            label     = info.label,
            rightText = info.isPlaceholder and "|cff888899Soon|r" or ("|cff888899" .. info.tag .. "|r"),
            selected  = function() return ST.activeSection == "PVP" and ST.activePvPView == pid end,
            onClick   = function() ns.SelectPvPView(pid) end,
        })
    end

    return {
        { type = "header", label = "SELECT MODE" },
        {
            id          = "SOLO",
            label       = "Solo Games",
            selected    = function() return ST.activeSection == "SOLO" end,
            subMinWidth = 176,
            submenu     = soloSub,
        },
        {
            id          = "PVP",
            label       = "PvP Arena",
            selected    = function() return ST.activeSection == "PVP" end,
            rightText   = (pending > 0) and ("|cfff5c747" .. pending .. "|r") or nil,
            subMinWidth = 186,
            submenu     = pvpSub,
        },
    }
end

local function BuildUtilityMenuItems()
    return {
        { type = "header", label = "CASINO MENU" },
        {
            label = "Guild Leaderboard",
            checked = function()
                return UI.clanDrawer and UI.clanDrawer:IsShown() and true or false
            end,
            onClick = ToggleClanDrawer,
        },
        {
            label = "Round Log",
            checked = function()
                return ST.roundLogExpanded
            end,
            onClick = ToggleRoundLog,
        },
        { type = "separator" },
        {
            id          = "PREFERENCES",
            label       = "Preferences",
            subMinWidth = 200,
            submenu     = function()
                return (ns.Settings and ns.Settings.BuildMenuItems and ns.Settings:BuildMenuItems()) or {}
            end,
        },
    }
end

local function OpenUtilityMenu(autoSubmenuId)
    if not UI.menuBtn or not ns.Menus then return end
    if autoSubmenuId then
        ns.Menus.Open(UI.menuBtn, BuildUtilityMenuItems, {
            minWidth        = 176,
            align           = "RIGHT",
            autoOpenSubmenu = autoSubmenuId,
        })
    else
        ns.Menus.Toggle(UI.menuBtn, BuildUtilityMenuItems, {
            minWidth = 176,
            align    = "RIGHT",
        })
    end
end

-- ============================================================================
-- Hub Refresh (Header, Wallet Popover, Round Log, Active Stage)
-- ============================================================================
function ns.RefreshHub()
    if not UI.mainFrame or not ns.db then return end
    local db = ns.db
    ns.CheckBankrollRefill()

    UpdateBalanceAndLockout()
    UpdatePlaySelectorText()

    if UI.walletPopover and UI.walletPopover:IsShown() then
        RefreshWalletPopover()
    end

    if UI.latestLogText then
        UI.latestLogText:SetText(FormatLatestPreview(db.betLog[1]))
    end

    local myDisplay = ns.GetMyFormattedName()
    for i = 1, CFG.TOP_N do
        local row = UI.allBetRows[i]
        local entry = db.betLog[i]
        if entry then
            row:Show()
            row.hash:SetText("|cff555566" .. (entry.hash or "") .. "|r")
            if entry.isPvP then
                local modeTag = "|cff9d4edd[" .. (entry.tag or "PvP") .. "]|r "
                if entry.playerCount and entry.playerCount > 2 then
                    row.player:SetText(string.format("%s|cffffffffYou|r |cff888899(%dP Pod)|r   |cffb57edcC|r %.2f", modeTag, entry.playerCount, entry.bet or 0))
                else
                    local oppName = ns.FormatPlayerName(entry.opponent or "Opponent")
                    row.player:SetText(string.format("%s|cffffffffYou|r |cff888899vs|r |cffd8b4fe%s|r   |cffb57edcC|r %.2f", modeTag, oppName, entry.bet or 0))
                end
                if entry.isDraw then
                    row.bgTex:SetColorTexture(unpack(COLORS.goldDim))
                    if (entry.profit or 0) > 0.005 then
                        row.outcome:SetText(string.format("|cfff5c747SPLIT +%.2f|r", entry.profit))
                    else
                        row.outcome:SetText("|cfff5c747DRAW   0.00|r")
                    end
                elseif entry.won then
                    row.bgTex:SetColorTexture(0.16, 0.10, 0.25, 0.75)
                    row.outcome:SetText(string.format("|cffd8b4feWIN   +%.2f|r", entry.profit or entry.bet or 0))
                else
                    row.bgTex:SetColorTexture(0.24, 0.08, 0.12, 0.65)
                    row.outcome:SetText(string.format("|cffe63946LOSS   -%.2f|r", entry.bet or 0))
                end
            else
                local formattedName = entry.isSelf and myDisplay or ns.FormatPlayerName(entry.player or myDisplay)
                local isMe = entry.isSelf or (formattedName == myDisplay)
                local nameCol = isMe and "|cffffffff" or "|cffd8b4fe"
                local gameTag = "|cff9d4edd[" .. (entry.tag or ns.GetGameTag(entry.game)) .. "]|r "
                local clanTag = isMe and "" or " |cff7b2cbf[Clan]|r"
                row.player:SetText(string.format("%s%s%s|r%s   |cffb57edcC|r %.2f", gameTag, nameCol, formattedName, clanTag, entry.bet))
                if entry.won then
                    row.bgTex:SetColorTexture(0.16, 0.10, 0.25, 0.75)
                    row.outcome:SetText(string.format("|cffd8b4fe%.2fx   +%.2f|r", entry.mult, entry.profit))
                else
                    row.bgTex:SetColorTexture(0.24, 0.08, 0.12, 0.65)
                    row.outcome:SetText(string.format("|cffe63946@%.2fx   -%.2f|r", entry.mult, entry.bet))
                end
            end
        else
            row:Hide()
        end
    end

    if ST.activeSection == "SOLO" then
        local curMod = ST.activeGameId and ns.Games[ST.activeGameId]
        if curMod and curMod.Refresh then
            curMod:Refresh()
        end
    else
        if ns.PvP and ns.PvP.RefreshUI then
            ns.PvP:RefreshUI()
        end
    end

    if UI.clanDrawer and UI.clanDrawer:IsShown() then
        ns.RefreshClanDrawer()
    end
end

-- ============================================================================
-- Section & Game/PvP View Navigation
-- ============================================================================
local function HideAllStageViews()
    for id, f in pairs(UI.mountedFrames) do
        local mod = ns.Games[id]
        if f:IsShown() and mod and mod.OnHide then
            mod:OnHide()
        end
        f:Hide()
    end
    for id, f in pairs(UI.mountedPvPFrames) do
        if f:IsShown() and id ~= "LOBBY" then
            local mod = ns.PvPModes and ns.PvPModes[id]
            if mod and mod.OnHide then mod:OnHide() end
        end
        f:Hide()
    end
end

function ns.SelectSection(section)
    section = (section == "PVP") and "PVP" or "SOLO"
    if ST.activeSection == section then return end

    if ST.activeSection == "SOLO" then
        local oldMod = ST.activeGameId and ns.Games[ST.activeGameId]
        if oldMod and oldMod.IsBusy and oldMod:IsBusy() then
            DEFAULT_CHAT_FRAME:AddMessage("|cffe63946[VoidCasino]|r Finish or cancel your active bet before switching to PvP.")
            return
        end
    elseif ST.activeSection == "PVP" then
        if ns.PvP and ns.PvP.IsBusy and ns.PvP:IsBusy() then
            DEFAULT_CHAT_FRAME:AddMessage("|cffe63946[VoidCasino]|r Finish, cancel, or forfeit your active PvP match before switching to Solo games.")
            return
        end
    end

    HideAllStageViews()
    ST.activeSection = section
    UpdatePlaySelectorText()

    if section == "SOLO" then
        local targetId = ST.activeGameId or (ns.GameOrder[1] and ns.GameOrder[1].id) or "CRASH"
        ST.activeGameId = nil
        ns.SelectGame(targetId)
    else
        local targetView = ST.activePvPView or "LOBBY"
        ST.activePvPView = nil
        ns.SelectPvPView(targetView)
    end
end

function ns.SelectGame(gameId)
    if ST.activeSection ~= "SOLO" then
        if ST.activeSection == "PVP" and ns.PvP and ns.PvP.IsBusy and ns.PvP:IsBusy() then
            DEFAULT_CHAT_FRAME:AddMessage("|cffe63946[VoidCasino]|r Finish, cancel, or forfeit your active PvP match before switching games.")
            return
        end
        HideAllStageViews()
        ST.activeSection = "SOLO"
        ST.activeGameId = nil
    end

    if ST.activeGameId == gameId and UI.mountedFrames[gameId] and UI.mountedFrames[gameId]:IsShown() then
        UpdatePlaySelectorText()
        return
    end

    if ST.activeGameId then
        local oldMod = ns.Games[ST.activeGameId]
        if oldMod and oldMod.IsBusy and oldMod:IsBusy() then
            DEFAULT_CHAT_FRAME:AddMessage("|cffe63946[VoidCasino]|r Finish or cancel your active bet before switching games.")
            return
        end
        if oldMod and oldMod.OnHide then
            oldMod:OnHide()
        end
        if UI.mountedFrames[ST.activeGameId] then
            UI.mountedFrames[ST.activeGameId]:Hide()
        end
    end

    ST.activeGameId = gameId
    UpdatePlaySelectorText()

    if UI.mountedFrames[gameId] then
        UI.mountedFrames[gameId]:Show()
    end

    local newMod = ns.Games[gameId]
    if newMod and newMod.OnShow then
        newMod:OnShow()
    else
        ns.SetHashText("Module Status: Standby")
    end

    ns.RefreshHub()
end

function ns.SelectPvPView(viewId)
    viewId = viewId or "LOBBY"
    if ST.activeSection ~= "PVP" then
        local oldMod = ST.activeGameId and ns.Games[ST.activeGameId]
        if oldMod and oldMod.IsBusy and oldMod:IsBusy() then
            DEFAULT_CHAT_FRAME:AddMessage("|cffe63946[VoidCasino]|r Finish or cancel your active bet before switching to PvP.")
            return
        end
        HideAllStageViews()
        ST.activeSection = "PVP"
        ST.activePvPView = nil
    end

    if ns.PvP and (ns.PvP:IsBusy() or (ns.PvP.IsInMPRoom and ns.PvP:IsInMPRoom())) then
        local activeMatch = ns.PvP:GetActiveMatch()
        if activeMatch and viewId ~= "LOBBY" and viewId ~= activeMatch.modeId then
            DEFAULT_CHAT_FRAME:AddMessage("|cffe63946[VoidCasino PvP]|r Finish, leave, or forfeit your active PvP room before switching PvP modes.")
            return
        end
    end

    if ST.activePvPView == viewId and UI.mountedPvPFrames[viewId] and UI.mountedPvPFrames[viewId]:IsShown() then
        UpdatePlaySelectorText()
        if ns.PvP and ns.PvP.RefreshUI then ns.PvP:RefreshUI() end
        return
    end

    if ST.activePvPView and ST.activePvPView ~= "LOBBY" then
        local oldPvP = ns.PvPModes and ns.PvPModes[ST.activePvPView]
        if oldPvP and oldPvP.OnHide then oldPvP:OnHide() end
    end
    if ST.activePvPView and UI.mountedPvPFrames[ST.activePvPView] then
        UI.mountedPvPFrames[ST.activePvPView]:Hide()
    end

    ST.activePvPView = viewId
    UpdatePlaySelectorText()

    if UI.mountedPvPFrames[viewId] then
        UI.mountedPvPFrames[viewId]:Show()
    end

    if viewId == "LOBBY" then
        ns.SetHashText("PvP Arena: Direct 1v1 & Open Tables")
    else
        local mod = ns.PvPModes and ns.PvPModes[viewId]
        if mod and mod.OnShow then
            mod:OnShow()
        else
            ns.SetHashText("PvP Module: Standby")
        end
    end

    ns.RefreshHub()
end

function ns.OpenHubToPvP(viewId)
    if not UI.mainFrame then return end
    ns.CheckBankrollRefill()
    if ns.VerifyAndSyncGuildState() then
        ns.RequestGuildLeaderboardSync()
    end
    UI.mainFrame:Show()
    ns.SelectPvPView(viewId or "LOBBY")
    ns.RefreshHub()
end

-- ============================================================================
-- Hub Builder
-- ============================================================================
local function BuildWalletPopover(parentMainFrame)
    local pop = CreateFrame("Frame", "VoidCasinoWalletPopover", UIParent)
    pop:SetSize(244, 176)
    pop:EnableMouse(true)
    pop:Hide()
    ns.StyleBox(pop, COLORS.bgMenu, COLORS.purpleBright)

    local hdr = pop:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    hdr:SetPoint("TOPLEFT", 12, -10)
    hdr:SetText("|cff9d4eddWALLET & SESSION STATS|r")

    local labels = {
        "Current Balance",
        "Net Session P/L",
        "Solo Record",
        "All-Time Peak",
        "PvP Record",
    }

    for i, text in ipairs(labels) do
        local y = -32 - (i - 1) * 22
        local lbl = pop:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
        lbl:SetPoint("TOPLEFT", 12, y)
        lbl:SetTextColor(unpack(COLORS.textMuted))
        lbl:SetText(text)

        local val = pop:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        val:SetPoint("TOPRIGHT", -12, y)
        val:SetJustifyH("RIGHT")

        UI.walletRows[i] = { lbl = lbl, val = val }
    end

    local sep = pop:CreateTexture(nil, "ARTWORK")
    sep:SetHeight(1)
    sep:SetPoint("BOTTOMLEFT", 10, 32)
    sep:SetPoint("BOTTOMRIGHT", -10, 32)
    sep:SetColorTexture(unpack(COLORS.divider))

    UI.walletRefillText = pop:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    UI.walletRefillText:SetPoint("BOTTOMLEFT", 12, 11)
    UI.walletRefillText:SetPoint("BOTTOMRIGHT", -12, 11)
    UI.walletRefillText:SetJustifyH("LEFT")

    UI.walletPopover = pop
end

local function BuildClanDrawer(parentMainFrame)
    local drawer = CreateFrame("Frame", "VoidCasinoClanDrawer", parentMainFrame)
    drawer:SetSize(CFG.DRAWER_W, CFG.HEIGHT_COLLAPSED)
    drawer:SetPoint("TOPLEFT", parentMainFrame, "TOPRIGHT", 6, 0)
    ns.StyleBox(drawer, COLORS.bgMain, COLORS.border)
    drawer:Hide()
    UI.clanDrawer = drawer

    local header = CreateFrame("Frame", nil, drawer)
    header:SetPoint("TOPLEFT", 1, -1)
    header:SetPoint("TOPRIGHT", -1, -1)
    header:SetHeight(CFG.HEADER_H)
    ns.StyleBox(header, COLORS.bgPanel, COLORS.border)

    local dTitle = header:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    dTitle:SetPoint("TOPLEFT", 12, -8)
    dTitle:SetText("|cffffffffGUILD|r |cff9d4eddLEADERBOARD|r")

    UI.clanHeaderSubText = header:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    UI.clanHeaderSubText:SetPoint("BOTTOMLEFT", 12, 6)
    UI.clanHeaderSubText:SetText("|cff888899Syncing...|r")

    local syncBtn = ns.CreateCustomButton(header, 46, 22, "Sync", false)
    syncBtn.label:SetFontObject("GameFontHighlightSmall")
    syncBtn:SetPoint("RIGHT", -36, 0)
    syncBtn:SetScript("OnClick", function()
        if ns.RequestGuildLeaderboardSync then
            ns.RequestGuildLeaderboardSync(true)
        end
        ns.RefreshClanDrawer()
    end)

    local closeBtn = ns.CreateCustomButton(header, 22, 22, "X", false)
    closeBtn:SetPoint("RIGHT", -8, 0)
    closeBtn:SetScript("OnClick", function() drawer:Hide() end)

    local dd = ns.CreateDropdown(drawer, CFG.DRAWER_W - 20, 24, {
        onChange = function(val)
            SelectDrawerTab(val)
        end,
    })
    dd:SetPoint("TOPLEFT", 10, -48)
    local ddOpts = {}
    for _, tab in ipairs(ns.LeaderboardTabs) do
        table.insert(ddOpts, {
            value = tab.id,
            label = DRAWER_LABELS[tab.id] or tab.short or tab.id,
        })
    end
    dd:SetOptions(ddOpts)
    dd:SetValue("OVERALL", true)
    UI.drawerDropdown = dd

    local lbPanel = CreateFrame("Frame", nil, drawer)
    lbPanel:SetPoint("TOPLEFT", 10, -78)
    lbPanel:SetPoint("TOPRIGHT", -10, -78)
    lbPanel:SetHeight(166)
    ns.StyleBox(lbPanel, COLORS.bgPanel, COLORS.border)

    UI.lbTitleText = lbPanel:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    UI.lbTitleText:SetPoint("TOPLEFT", 10, -8)
    UI.lbTitleText:SetText("Top 5 — Current Balance")
    UI.lbTitleText:SetTextColor(unpack(COLORS.textMuted))

    for i = 1, CFG.TOP_N do
        local row = CreateFrame("Frame", nil, lbPanel)
        row:SetPoint("TOPLEFT", 8, -28 - (i - 1) * 26)
        row:SetPoint("TOPRIGHT", -8, -28 - (i - 1) * 26)
        row:SetHeight(24)
        ns.StyleBox(row, COLORS.bgInput, COLORS.border)

        row.left = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        row.left:SetPoint("LEFT", 8, 0)

        row.right = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        row.right:SetPoint("RIGHT", -8, 0)

        row:Hide()
        UI.leaderboardRows[i] = row
    end

    local feedPanel = CreateFrame("Frame", nil, drawer)
    feedPanel:SetPoint("TOPLEFT", lbPanel, "BOTTOMLEFT", 0, -8)
    feedPanel:SetPoint("BOTTOMRIGHT", -10, 10)
    ns.StyleBox(feedPanel, COLORS.bgPanel, COLORS.border)

    UI.clanWinsTitleText = feedPanel:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    UI.clanWinsTitleText:SetPoint("TOPLEFT", 10, -8)
    UI.clanWinsTitleText:SetText("Top 5 — All-Time Peak Credits")
    UI.clanWinsTitleText:SetTextColor(unpack(COLORS.textMuted))

    for i = 1, CFG.TOP_N do
        local row = CreateFrame("Frame", nil, feedPanel)
        row:SetPoint("TOPLEFT", 8, -28 - (i - 1) * 26)
        row:SetPoint("TOPRIGHT", -8, -28 - (i - 1) * 26)
        row:SetHeight(24)
        ns.StyleBox(row, COLORS.purpleDim, nil)

        row.left = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        row.left:SetPoint("LEFT", 8, 0)

        row.right = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        row.right:SetPoint("RIGHT", -8, 0)

        row:Hide()
        UI.clanFeedRows[i] = row
    end
end

function ns.BuildHub()
    local mainFrame = CreateFrame("Frame", "VoidCasinoMainFrame", UIParent)
    mainFrame:SetSize(CFG.WIDTH, CFG.HEIGHT_COLLAPSED)
    mainFrame:SetPoint("CENTER")
    mainFrame:SetMovable(true)
    mainFrame:SetClampedToScreen(true)
    mainFrame:EnableMouse(true)
    mainFrame:RegisterForDrag("LeftButton")
    mainFrame:SetScript("OnDragStart", function(self)
        if ns.Menus then ns.Menus.CloseAll() end
        self:StartMoving()
    end)
    mainFrame:SetScript("OnDragStop", mainFrame.StopMovingOrSizing)
    mainFrame:SetScript("OnHide", function()
        if ns.Menus then ns.Menus.CloseAll() end
    end)
    ns.StyleBox(mainFrame, COLORS.bgMain, COLORS.border)
    mainFrame:Hide()
    UI.mainFrame = mainFrame

    -- 1. Streamlined 4-Element Top Header (42px)
    local header = CreateFrame("Frame", nil, mainFrame)
    header:SetPoint("TOPLEFT", 1, -1)
    header:SetPoint("TOPRIGHT", -1, -1)
    header:SetHeight(CFG.HEADER_H)
    ns.StyleBox(header, COLORS.bgPanel, COLORS.border)

    local title = header:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
    title:SetPoint("LEFT", 14, 0)
    title:SetText("|cffffffffVOID|r|cff9d4eddCASINO|r")

    local playBtn = CreateFrame("Button", nil, header)
    playBtn:SetSize(186, 26)
    playBtn:SetPoint("LEFT", title, "RIGHT", 14, 0)
    ns.StyleBox(playBtn, COLORS.bgInput, COLORS.purpleBright)

    local playArrow = playBtn:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    playArrow:SetPoint("RIGHT", -8, 0)
    playArrow:SetText("|cff9d4eddv|r")

    UI.playLabel = playBtn:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    UI.playLabel:SetPoint("LEFT", 10, 0)
    UI.playLabel:SetPoint("RIGHT", playArrow, "LEFT", -6, 0)
    UI.playLabel:SetJustifyH("LEFT")
    UI.playLabel:SetWordWrap(false)

    playBtn:SetScript("OnEnter", function(self)
        ns.StyleBox(self, COLORS.bgHover, COLORS.purpleHover)
    end)
    playBtn:SetScript("OnLeave", function(self)
        ns.StyleBox(self, COLORS.bgInput, COLORS.purpleBright)
    end)
    playBtn:SetScript("OnClick", function(self)
        if ns.Menus then
            ns.Menus.Toggle(self, BuildPlayMenuItems, {
                minWidth = 196,
                align    = "LEFT",
            })
        end
    end)
    UI.playBtn = playBtn

    local pvpAlertBtn = ns.CreateCustomButton(header, 72, 24, "PvP (0)", false)
    pvpAlertBtn.label:SetFontObject("GameFontHighlightSmall")
    pvpAlertBtn:SetPoint("LEFT", playBtn, "RIGHT", 8, 0)
    pvpAlertBtn.customCol = COLORS.goldDim
    ns.StyleBox(pvpAlertBtn, COLORS.goldDim, COLORS.gold)
    pvpAlertBtn:SetScript("OnClick", function()
        ns.SelectPvPView("LOBBY")
    end)
    pvpAlertBtn:Hide()
    UI.pvpAlertBtn = pvpAlertBtn

    local closeBtn = ns.CreateCustomButton(header, 24, 24, "X", false)
    closeBtn:SetPoint("RIGHT", -10, 0)
    closeBtn:SetScript("OnClick", function() mainFrame:Hide() end)

    local menuBtn = ns.CreateCustomButton(header, 68, 24, "Menu v", false)
    menuBtn.label:SetFontObject("GameFontHighlightSmall")
    menuBtn:SetPoint("RIGHT", closeBtn, "LEFT", -6, 0)
    menuBtn:SetScript("OnClick", function()
        OpenUtilityMenu(nil)
    end)
    UI.menuBtn = menuBtn

    local balBtn = CreateFrame("Button", nil, header)
    balBtn:SetSize(144, 26)
    balBtn:SetPoint("RIGHT", menuBtn, "LEFT", -8, 0)
    ns.StyleBox(balBtn, COLORS.bgInput, COLORS.purpleBright)

    local balArrow = balBtn:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    balArrow:SetPoint("RIGHT", -8, 0)
    balArrow:SetText("|cff9d4eddv|r")

    UI.balText = balBtn:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    UI.balText:SetPoint("LEFT", 10, 0)
    UI.balText:SetPoint("RIGHT", balArrow, "LEFT", -4, 0)
    UI.balText:SetJustifyH("CENTER")
    UI.balText:SetWordWrap(false)

    balBtn:SetScript("OnEnter", function(self)
        local bg = self.isLockout and COLORS.crashRedDim or COLORS.bgHover
        local brd = self.isLockout and COLORS.crashRed or COLORS.purpleHover
        ns.StyleBox(self, bg, brd)
    end)
    balBtn:SetScript("OnLeave", function(self)
        local bg = self.isLockout and COLORS.crashRedDim or COLORS.bgInput
        local brd = self.isLockout and COLORS.crashRed or COLORS.purpleBright
        ns.StyleBox(self, bg, brd)
    end)
    balBtn:SetScript("OnClick", function(self)
        RefreshWalletPopover()
        if ns.Menus and UI.walletPopover then
            ns.Menus.TogglePopover(UI.walletPopover, self, { align = "RIGHT" })
        end
    end)
    UI.balBtn = balBtn

    BuildWalletPopover(mainFrame)

    -- 2. Center Game Stage Container (796 x 340)
    local gameStage = CreateFrame("Frame", "VoidCasinoGameStage", mainFrame)
    gameStage:SetPoint("TOPLEFT", 12, -50)
    gameStage:SetPoint("TOPRIGHT", -12, -50)
    gameStage:SetHeight(CFG.STAGE_H)
    UI.gameStage = gameStage

    for _, info in ipairs(ns.GameOrder) do
        local mod = ns.Games[info.id]
        if mod and mod.Build then
            local frame = mod:Build(gameStage)
            frame:Hide()
            UI.mountedFrames[info.id] = frame
        else
            UI.mountedFrames[info.id] = ns.CreatePlaceholderView(gameStage, info.label)
        end
    end

    if ns.PvP and ns.PvP.BuildLobby then
        local lobbyFrame = ns.PvP:BuildLobby(gameStage)
        lobbyFrame:Hide()
        UI.mountedPvPFrames["LOBBY"] = lobbyFrame
    else
        UI.mountedPvPFrames["LOBBY"] = ns.CreatePlaceholderView(gameStage, "PvP Lobby")
    end

    for _, info in ipairs(ns.PvPOrder) do
        local mod = ns.PvPModes and ns.PvPModes[info.id]
        if mod and mod.Build then
            local frame = mod:Build(gameStage)
            frame:Hide()
            UI.mountedPvPFrames[info.id] = frame
        else
            UI.mountedPvPFrames[info.id] = ns.CreatePlaceholderView(gameStage, info.label)
        end
    end

    -- 3. Slim Collapsible Footer Bar (26px)
    local footerBar = CreateFrame("Frame", nil, mainFrame)
    footerBar:SetPoint("TOPLEFT", gameStage, "BOTTOMLEFT", 0, -8)
    footerBar:SetPoint("TOPRIGHT", gameStage, "BOTTOMRIGHT", 0, -8)
    footerBar:SetHeight(CFG.FOOTER_H)
    ns.StyleBox(footerBar, COLORS.bgPanel, COLORS.border)
    UI.footerBar = footerBar

    local logToggleBtn = ns.CreateCustomButton(footerBar, 94, 20, "> Round Log", false)
    logToggleBtn.label:SetFontObject("GameFontHighlightSmall")
    logToggleBtn:SetPoint("LEFT", 4, 0)
    logToggleBtn:SetScript("OnClick", ToggleRoundLog)
    UI.logToggleBtn = logToggleBtn

    UI.latestLogText = footerBar:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    UI.latestLogText:SetPoint("LEFT", logToggleBtn, "RIGHT", 8, 0)
    UI.latestLogText:SetWidth(340)
    UI.latestLogText:SetJustifyH("LEFT")
    UI.latestLogText:SetWordWrap(false)

    UI.hashText = footerBar:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    UI.hashText:SetPoint("RIGHT", -10, 0)
    UI.hashText:SetWidth(320)
    UI.hashText:SetJustifyH("RIGHT")
    UI.hashText:SetWordWrap(false)
    UI.hashText:SetTextColor(0.45, 0.45, 0.55, 1)
    UI.hashText:SetText("Round SHA-Seed: Initializing...")

    -- 4. Expandable 5-Row Round Log Drawer (132px, collapsed by default)
    local bottomPanel = CreateFrame("Frame", nil, mainFrame)
    bottomPanel:SetPoint("TOPLEFT", footerBar, "BOTTOMLEFT", 0, -6)
    bottomPanel:SetPoint("TOPRIGHT", footerBar, "BOTTOMRIGHT", 0, -6)
    bottomPanel:SetHeight(CFG.LOG_H)
    ns.StyleBox(bottomPanel, COLORS.bgPanel, COLORS.border)
    bottomPanel:Hide()
    UI.bottomPanel = bottomPanel

    local feedTitle = bottomPanel:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    feedTitle:SetPoint("TOPLEFT", 12, -7)
    feedTitle:SetText("Recent Casino Rounds & Guild Live Feed")
    feedTitle:SetTextColor(unpack(COLORS.textMuted))

    for i = 1, CFG.TOP_N do
        local row = CreateFrame("Frame", nil, bottomPanel)
        row:SetPoint("TOPLEFT", 10, -24 - (i - 1) * 21)
        row:SetPoint("TOPRIGHT", -10, -24 - (i - 1) * 21)
        row:SetHeight(19)
        ns.StyleBox(row, COLORS.bgInput, nil)

        row.player = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        row.player:SetPoint("LEFT", 10, 0)

        row.hash = row:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
        row.hash:SetPoint("CENTER", 0, 0)

        row.outcome = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        row.outcome:SetPoint("RIGHT", -10, 0)

        row:Hide()
        UI.allBetRows[i] = row
    end

    -- 5. Flush Guild Leaderboard Drawer (296 x 430)
    BuildClanDrawer(mainFrame)

    -- 6. 1-Second Bankroll Refill Ticker
    mainFrame:SetScript("OnUpdate", function(self, elapsed)
        ST.tickAccum = ST.tickAccum + elapsed
        if ST.tickAccum >= 1.0 then
            ST.tickAccum = 0
            if ns.CheckBankrollRefill() then
                ns.RefreshHub()
            else
                UpdateBalanceAndLockout()
            end
        end
    end)

    SetRoundLogExpanded(false)
    UpdatePlaySelectorText()
    ns.SelectGame("CRASH")
end

function ns.ToggleHub()
    if not UI.mainFrame then return end
    if UI.mainFrame:IsShown() then
        UI.mainFrame:Hide()
    else
        ns.CheckBankrollRefill()
        if ns.VerifyAndSyncGuildState() then
            ns.RequestGuildLeaderboardSync()
        end
        ns.RefreshHub()
        UI.mainFrame:Show()
    end
end

function ns.OpenHubToSettings()
    if not UI.mainFrame then return end
    if not UI.mainFrame:IsShown() then
        ns.CheckBankrollRefill()
        if ns.VerifyAndSyncGuildState() then
            ns.RequestGuildLeaderboardSync()
        end
        ns.RefreshHub()
        UI.mainFrame:Show()
    end
    OpenUtilityMenu("PREFERENCES")
end

-- Slash Commands: /vcasino or /voidcasino
SLASH_VOIDCASINO1 = "/vcasino"
SLASH_VOIDCASINO2 = "/voidcasino"
SlashCmdList["VOIDCASINO"] = function()
    ns.ToggleHub()
end
