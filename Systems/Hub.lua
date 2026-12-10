-- ============================================================================
-- VoidCasino - Systems/Hub.lua
-- Main Window Shell, Solo/PvP Mode Switcher, Stage Mounting, Round Log & Guild Drawer
-- ============================================================================

local ADDON_NAME, ns = ...
local COLORS = ns.COLORS

local MainFrame, ClanDrawer, ClanHeaderSubText
local LbTitleText, ClanWinsTitleText
local BalanceText, LockoutText, ProfitText, HashText
local GameStage
local SoloSectionBtn, PvPSectionBtn
local SoloTabsContainer, PvPTabsContainer
local NavButtons = {}
local PvPNavButtons = {}
local DrawerTabButtons = {}
local MountedFrames = {}
local MountedPvPFrames = {}
local AllBetRows = {}
local LeaderboardRows = {}
local ClanFeedRows = {}

local TOP_N = 5
local activeSection = "SOLO" -- "SOLO" or "PVP"
local activeGameId = "CRASH"
local activePvPView = "LOBBY"
local activeDrawerTab = "OVERALL"
local hubTickAccumulator = 0

function ns.SetHashText(text)
    if HashText then
        HashText:SetText(text or "")
    end
end

function ns.IsHubShown()
    return MainFrame and MainFrame:IsShown() and true or false
end

function ns.CloseClanDrawer()
    if ClanDrawer then
        ClanDrawer:Hide()
    end
end

function ns.UpdatePvPBadge(count)
    if not PvPSectionBtn then return end
    local n = tonumber(count) or 0
    if n > 0 then
        PvPSectionBtn.label:SetText(string.format("|cfff5c747PvP(%d)|r", n))
        if activeSection ~= "PVP" then
            ns.StyleBox(PvPSectionBtn, COLORS.goldDim, COLORS.gold)
            PvPSectionBtn.customCol = COLORS.goldDim
        end
    else
        PvPSectionBtn.label:SetText("PvP")
        local isSelected = (activeSection == "PVP")
        PvPSectionBtn.customCol = isSelected and COLORS.purpleBtn or COLORS.bgInput
        ns.StyleBox(PvPSectionBtn, PvPSectionBtn.customCol, isSelected and COLORS.purpleBright or COLORS.border)
    end
    if ns.Minimap and ns.Minimap.SetPvPBadge then
        ns.Minimap:SetPvPBadge(n)
    end
end

-- ============================================================================
-- Guild Leaderboard Drawer
-- ============================================================================
local function GetDrawerTabInfo(tabId)
    for _, tab in ipairs(ns.LeaderboardTabs) do
        if tab.id == tabId then return tab end
    end
    return ns.LeaderboardTabs[1]
end

local function SelectDrawerTab(tabId)
    activeDrawerTab = tabId
    for id, btn in pairs(DrawerTabButtons) do
        local isSelected = (id == tabId)
        btn.isPrimary = isSelected
        btn.customCol = isSelected and COLORS.purpleBtn or COLORS.bgInput
        ns.StyleBox(btn, btn.customCol, isSelected and COLORS.purpleBright or COLORS.border)
    end
    ns.RefreshClanDrawer()
end

function ns.RefreshClanDrawer()
    if not ClanDrawer or not ClanDrawer:IsShown() or not ns.db then return end
    local db = ns.db
    local inValidGuild = ns.VerifyAndSyncGuildState and ns.VerifyAndSyncGuildState()
    local records = ns.GetActiveClanRecords and ns.GetActiveClanRecords() or {}
    local feed = ns.GetActiveClanFeed and ns.GetActiveClanFeed() or {}
    local tabInfo = GetDrawerTabInfo(activeDrawerTab)

    LbTitleText:SetText(tabInfo.title)
    ClanWinsTitleText:SetText(tabInfo.feedTitle)

    if not inValidGuild then
        ClanHeaderSubText:SetText("|cffe63946No Guild Detected|r")
        for i = 1, TOP_N do LeaderboardRows[i]:Hide() end
        for i = 1, TOP_N do ClanFeedRows[i]:Hide() end
        return
    end

    local activeGuild = (ns.GetActiveGuildName and ns.GetActiveGuildName()) or db.guildName or "Guild"
    ClanHeaderSubText:SetText("|cff9d4edd<" .. activeGuild .. ">|r")
    local myDisplay = ns.GetMyFormattedName()

    if activeDrawerTab == "OVERALL" then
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

        for i = 1, TOP_N do
            local row = LeaderboardRows[i]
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

        for i = 1, TOP_N do
            local row = ClanFeedRows[i]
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
    else
        local board = records[activeDrawerTab] or {}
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
        local isMultRanked = (activeDrawerTab == "CRASH" or activeDrawerTab == "HILO")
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

        for i = 1, TOP_N do
            local row = LeaderboardRows[i]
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
            if winGameId == activeDrawerTab then
                table.insert(filteredWins, win)
                if #filteredWins >= TOP_N then break end
            end
        end

        for i = 1, TOP_N do
            local row = ClanFeedRows[i]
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
-- Hub Header, Lockout & Shared Round Log Refresh
-- ============================================================================
local function UpdateLockoutText()
    local db = ns.db
    if not LockoutText or not db then return end
    if db.emptyTimestamp and db.emptyTimestamp > 0 and db.credits < 0.01 and not ns.HasActiveWager() then
        local rem = ns.REFILL_COOLDOWN - (GetServerTime() - db.emptyTimestamp)
        LockoutText:SetText("|cffe63946Refill in " .. ns.FormatClock(rem) .. "|r")
    else
        LockoutText:SetText("|cff888899Refill: 1h @ 0.00|r")
    end
end

function ns.RefreshHub()
    if not MainFrame or not ns.db then return end
    local db = ns.db
    ns.CheckBankrollRefill()

    BalanceText:SetText("|cffb57edcC|r " .. ns.FormatCredits(db.credits))

    local p = db.netProfit or 0
    local peak = db.peakBalance or db.credits or ns.STARTING_CREDITS
    local peakStr = string.format("|cffd8b4fe%.2f|r", peak)

    if p >= 0 then
        ProfitText:SetText(string.format("P/L: |cff9d4edd+%.2f|r (W:%d/L:%d)  |  Peak: %s", p, db.wins or 0, db.losses or 0, peakStr))
    else
        ProfitText:SetText(string.format("P/L: |cffe63946%.2f|r (W:%d/L:%d)  |  Peak: %s", p, db.wins or 0, db.losses or 0, peakStr))
    end

    UpdateLockoutText()

    -- Shared Bottom Round Log (Always "First L.")
    local myDisplay = ns.GetMyFormattedName()
    for i = 1, 5 do
        local row = AllBetRows[i]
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
                    row.outcome:SetText("|cfff5c747DRAW   0.00|r")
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

    if activeSection == "SOLO" then
        local curMod = activeGameId and ns.Games[activeGameId]
        if curMod and curMod.Refresh then
            curMod:Refresh()
        end
    else
        if ns.PvP and ns.PvP.RefreshUI then
            ns.PvP:RefreshUI()
        end
    end

    if ClanDrawer and ClanDrawer:IsShown() then
        ns.RefreshClanDrawer()
    end
    if ns.Settings and ns.Settings:IsShown() then
        ns.Settings:Refresh()
    end
end

-- ============================================================================
-- Section & Game/PvP View Navigation
-- ============================================================================
local function UpdateSectionButtons()
    local isSolo = (activeSection == "SOLO")
    SoloSectionBtn.isPrimary = isSolo
    SoloSectionBtn.customCol = isSolo and COLORS.purpleBtn or COLORS.bgInput
    ns.StyleBox(SoloSectionBtn, SoloSectionBtn.customCol, isSolo and COLORS.purpleBright or COLORS.border)

    PvPSectionBtn.isPrimary = not isSolo
    PvPSectionBtn.customCol = (not isSolo) and COLORS.purpleBtn or COLORS.bgInput
    ns.StyleBox(PvPSectionBtn, PvPSectionBtn.customCol, (not isSolo) and COLORS.purpleBright or COLORS.border)

    if SoloTabsContainer then SoloTabsContainer:SetShown(isSolo) end
    if PvPTabsContainer then PvPTabsContainer:SetShown(not isSolo) end

    if ns.PvP and ns.PvP.GetIncomingCount then
        ns.UpdatePvPBadge(ns.PvP:GetIncomingCount())
    end
end

local function HideAllStageViews()
    for id, f in pairs(MountedFrames) do
        local mod = ns.Games[id]
        if f:IsShown() and mod and mod.OnHide then
            mod:OnHide()
        end
        f:Hide()
    end
    for id, f in pairs(MountedPvPFrames) do
        if f:IsShown() and id ~= "LOBBY" then
            local mod = ns.PvPModes and ns.PvPModes[id]
            if mod and mod.OnHide then mod:OnHide() end
        end
        f:Hide()
    end
end

function ns.SelectSection(section)
    section = (section == "PVP") and "PVP" or "SOLO"
    if activeSection == section then return end

    if activeSection == "SOLO" then
        local oldMod = activeGameId and ns.Games[activeGameId]
        if oldMod and oldMod.IsBusy and oldMod:IsBusy() then
            DEFAULT_CHAT_FRAME:AddMessage("|cffe63946[VoidCasino]|r Finish or cancel your active bet before switching to PvP.")
            return
        end
    elseif activeSection == "PVP" then
        if ns.PvP and ns.PvP.IsBusy and ns.PvP:IsBusy() then
            DEFAULT_CHAT_FRAME:AddMessage("|cffe63946[VoidCasino]|r Finish, cancel, or forfeit your active PvP match before switching to Solo games.")
            return
        end
    end

    HideAllStageViews()
    activeSection = section
    UpdateSectionButtons()

    if section == "SOLO" then
        local targetId = activeGameId or (ns.GameOrder[1] and ns.GameOrder[1].id) or "CRASH"
        activeGameId = nil
        ns.SelectGame(targetId)
    else
        local targetView = activePvPView or "LOBBY"
        activePvPView = nil
        ns.SelectPvPView(targetView)
    end
end

function ns.SelectGame(gameId)
    if activeSection ~= "SOLO" then
        local prevSection = activeSection
        if prevSection == "PVP" and ns.PvP and ns.PvP.IsBusy and ns.PvP:IsBusy() then
            DEFAULT_CHAT_FRAME:AddMessage("|cffe63946[VoidCasino]|r Finish, cancel, or forfeit your active PvP match before switching games.")
            return
        end
        HideAllStageViews()
        activeSection = "SOLO"
        UpdateSectionButtons()
        activeGameId = nil
    end

    if activeGameId == gameId and MountedFrames[gameId] and MountedFrames[gameId]:IsShown() then
        return
    end

    if activeGameId then
        local oldMod = ns.Games[activeGameId]
        if oldMod and oldMod.IsBusy and oldMod:IsBusy() then
            DEFAULT_CHAT_FRAME:AddMessage("|cffe63946[VoidCasino]|r Finish or cancel your active bet before switching games.")
            return
        end
        if oldMod and oldMod.OnHide then
            oldMod:OnHide()
        end
        if MountedFrames[activeGameId] then
            MountedFrames[activeGameId]:Hide()
        end
    end

    activeGameId = gameId

    for id, btn in pairs(NavButtons) do
        local isSelected = (id == gameId)
        btn.isPrimary = isSelected
        btn.customCol = isSelected and COLORS.purpleBtn or COLORS.bgInput
        ns.StyleBox(btn, btn.customCol, isSelected and COLORS.purpleBright or COLORS.border)
    end

    if MountedFrames[gameId] then
        MountedFrames[gameId]:Show()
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
    if activeSection ~= "PVP" then
        local oldMod = activeGameId and ns.Games[activeGameId]
        if oldMod and oldMod.IsBusy and oldMod:IsBusy() then
            DEFAULT_CHAT_FRAME:AddMessage("|cffe63946[VoidCasino]|r Finish or cancel your active bet before switching to PvP.")
            return
        end
        HideAllStageViews()
        activeSection = "PVP"
        UpdateSectionButtons()
        activePvPView = nil
    end

    -- Prevent leaving an active match or staging room for a different PvP mode tab (allow Lobby inspection or active mode)
    if ns.PvP and (ns.PvP:IsBusy() or (ns.PvP.IsInMPRoom and ns.PvP:IsInMPRoom())) then
        local activeMatch = ns.PvP:GetActiveMatch()
        if activeMatch and viewId ~= "LOBBY" and viewId ~= activeMatch.modeId then
            DEFAULT_CHAT_FRAME:AddMessage("|cffe63946[VoidCasino PvP]|r Finish, leave, or forfeit your active PvP room before switching PvP modes.")
            return
        end
    end

    if activePvPView == viewId and MountedPvPFrames[viewId] and MountedPvPFrames[viewId]:IsShown() then
        if ns.PvP and ns.PvP.RefreshUI then ns.PvP:RefreshUI() end
        return
    end

    if activePvPView and activePvPView ~= "LOBBY" then
        local oldPvP = ns.PvPModes and ns.PvPModes[activePvPView]
        if oldPvP and oldPvP.OnHide then oldPvP:OnHide() end
    end
    if activePvPView and MountedPvPFrames[activePvPView] then
        MountedPvPFrames[activePvPView]:Hide()
    end

    activePvPView = viewId

    for id, btn in pairs(PvPNavButtons) do
        local isSelected = (id == viewId)
        btn.isPrimary = isSelected
        btn.customCol = isSelected and COLORS.purpleBtn or COLORS.bgInput
        ns.StyleBox(btn, btn.customCol, isSelected and COLORS.purpleBright or COLORS.border)
    end

    if MountedPvPFrames[viewId] then
        MountedPvPFrames[viewId]:Show()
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
    if not MainFrame then return end
    ns.CheckBankrollRefill()
    if ns.VerifyAndSyncGuildState() then
        ns.RequestGuildLeaderboardSync()
    end
    MainFrame:Show()
    ns.SelectPvPView(viewId or "LOBBY")
    ns.RefreshHub()
end

-- ============================================================================
-- Hub Builder
-- ============================================================================
function ns.BuildHub()
    MainFrame = CreateFrame("Frame", "VoidCasinoMainFrame", UIParent)
    MainFrame:SetSize(820, 600)
    MainFrame:SetPoint("CENTER")
    MainFrame:SetMovable(true)
    MainFrame:SetClampedToScreen(true)
    MainFrame:EnableMouse(true)
    MainFrame:RegisterForDrag("LeftButton")
    MainFrame:SetScript("OnDragStart", MainFrame.StartMoving)
    MainFrame:SetScript("OnDragStop", MainFrame.StopMovingOrSizing)
    ns.StyleBox(MainFrame, COLORS.bgMain, COLORS.border)
    MainFrame:Hide()

    -- 1. Top Header Bar
    local Header = CreateFrame("Frame", nil, MainFrame)
    Header:SetPoint("TOPLEFT", 1, -1)
    Header:SetPoint("TOPRIGHT", -1, -1)
    Header:SetHeight(42)
    ns.StyleBox(Header, COLORS.bgPanel, COLORS.border)

    local Title = Header:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
    Title:SetPoint("LEFT", 16, 0)
    Title:SetText("|cffffffffVOID|r|cff9d4eddCASINO|r")

    ProfitText = Header:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    ProfitText:SetPoint("LEFT", Title, "RIGHT", 14, 0)

    local CloseBtn = ns.CreateCustomButton(Header, 26, 24, "X", false)
    CloseBtn:SetPoint("RIGHT", -10, 0)
    CloseBtn:SetScript("OnClick", function() MainFrame:Hide() end)

    local SettingsBtn = ns.CreateCustomButton(Header, 58, 24, "Settings", false)
    SettingsBtn.label:SetFontObject("GameFontHighlightSmall")
    SettingsBtn:SetPoint("RIGHT", CloseBtn, "LEFT", -6, 0)

    local ClanBtn = ns.CreateCustomButton(Header, 50, 24, "Guild", true)
    ClanBtn.label:SetFontObject("GameFontHighlightSmall")
    ClanBtn:SetPoint("RIGHT", SettingsBtn, "LEFT", -6, 0)

    local BalBox = CreateFrame("Frame", nil, Header)
    BalBox:SetSize(126, 26)
    BalBox:SetPoint("RIGHT", ClanBtn, "LEFT", -8, 0)
    ns.StyleBox(BalBox, COLORS.bgInput, COLORS.purpleBright)

    BalanceText = BalBox:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    BalanceText:SetPoint("CENTER", 0, 0)

    LockoutText = Header:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    LockoutText:SetPoint("RIGHT", BalBox, "LEFT", -8, 0)

    -- 2. Mode Switcher + Game Switcher Navigation Bar
    local NavBar = CreateFrame("Frame", nil, MainFrame)
    NavBar:SetPoint("TOPLEFT", 12, -50)
    NavBar:SetPoint("TOPRIGHT", -12, -50)
    NavBar:SetHeight(30)

    SoloSectionBtn = ns.CreateCustomButton(NavBar, 55, 28, "Solo", true)
    SoloSectionBtn.label:SetFontObject("GameFontHighlightSmall")
    SoloSectionBtn:SetPoint("LEFT", 0, 0)
    SoloSectionBtn:SetScript("OnClick", function() ns.SelectSection("SOLO") end)

    PvPSectionBtn = ns.CreateCustomButton(NavBar, 55, 28, "PvP", false)
    PvPSectionBtn.label:SetFontObject("GameFontHighlightSmall")
    PvPSectionBtn:SetPoint("LEFT", SoloSectionBtn, "RIGHT", 4, 0)
    PvPSectionBtn:SetScript("OnClick", function() ns.SelectSection("PVP") end)

    local tabsAreaW = 674 -- 796 - (55 + 4 + 55 + 8)

    SoloTabsContainer = CreateFrame("Frame", nil, NavBar)
    SoloTabsContainer:SetPoint("LEFT", PvPSectionBtn, "RIGHT", 8, 0)
    SoloTabsContainer:SetPoint("RIGHT", 0, 0)
    SoloTabsContainer:SetHeight(30)

    local numGames = #ns.GameOrder
    local sGap = 6
    local sTabW = math.floor((tabsAreaW - (sGap * (numGames - 1))) / numGames)
    for i, info in ipairs(ns.GameOrder) do
        local btn = ns.CreateCustomButton(SoloTabsContainer, sTabW, 28, info.label, false)
        btn:SetPoint("LEFT", (i - 1) * (sTabW + sGap), 0)
        btn:SetScript("OnClick", function() ns.SelectGame(info.id) end)
        NavButtons[info.id] = btn
    end

    PvPTabsContainer = CreateFrame("Frame", nil, NavBar)
    PvPTabsContainer:SetPoint("LEFT", PvPSectionBtn, "RIGHT", 8, 0)
    PvPTabsContainer:SetPoint("RIGHT", 0, 0)
    PvPTabsContainer:SetHeight(30)
    PvPTabsContainer:Hide()

    local pvpItems = { { id = "LOBBY", label = "Lobby" } }
    for _, info in ipairs(ns.PvPOrder) do
        table.insert(pvpItems, { id = info.id, label = info.label })
    end
    local numPvP = #pvpItems
    local pGap = 6
    local pTabW = math.floor((tabsAreaW - (pGap * (numPvP - 1))) / numPvP)
    for i, item in ipairs(pvpItems) do
        local btn = ns.CreateCustomButton(PvPTabsContainer, pTabW, 28, item.label, false)
        btn:SetPoint("LEFT", (i - 1) * (pTabW + pGap), 0)
        btn:SetScript("OnClick", function() ns.SelectPvPView(item.id) end)
        PvPNavButtons[item.id] = btn
    end

    -- 3. Center Game Stage Container (340px tall)
    GameStage = CreateFrame("Frame", "VoidCasinoGameStage", MainFrame)
    GameStage:SetPoint("TOPLEFT", 12, -88)
    GameStage:SetPoint("TOPRIGHT", -12, -88)
    GameStage:SetHeight(340)

    for _, info in ipairs(ns.GameOrder) do
        local mod = ns.Games[info.id]
        if mod and mod.Build then
            local frame = mod:Build(GameStage)
            frame:Hide()
            MountedFrames[info.id] = frame
        else
            MountedFrames[info.id] = ns.CreatePlaceholderView(GameStage, info.label)
        end
    end

    if ns.PvP and ns.PvP.BuildLobby then
        local lobbyFrame = ns.PvP:BuildLobby(GameStage)
        lobbyFrame:Hide()
        MountedPvPFrames["LOBBY"] = lobbyFrame
    else
        MountedPvPFrames["LOBBY"] = ns.CreatePlaceholderView(GameStage, "PvP Lobby")
    end

    for _, info in ipairs(ns.PvPOrder) do
        local mod = ns.PvPModes and ns.PvPModes[info.id]
        if mod and mod.Build then
            local frame = mod:Build(GameStage)
            frame:Hide()
            MountedPvPFrames[info.id] = frame
        else
            MountedPvPFrames[info.id] = ns.CreatePlaceholderView(GameStage, info.label)
        end
    end

    -- 4. Bottom Shared Round Log Panel
    local BottomPanel = CreateFrame("Frame", nil, MainFrame)
    BottomPanel:SetPoint("TOPLEFT", GameStage, "BOTTOMLEFT", 0, -10)
    BottomPanel:SetPoint("BOTTOMRIGHT", -12, 12)
    ns.StyleBox(BottomPanel, COLORS.bgPanel, COLORS.border)

    local FeedTitle = BottomPanel:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    FeedTitle:SetPoint("TOPLEFT", 12, -8)
    FeedTitle:SetText("Casino Round Log & Guild Live Feed")
    FeedTitle:SetTextColor(unpack(COLORS.textMuted))

    HashText = BottomPanel:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    HashText:SetPoint("TOPRIGHT", -12, -8)
    HashText:SetTextColor(0.45, 0.45, 0.55, 1)
    HashText:SetText("Round SHA-Seed: Initializing...")

    for i = 1, 5 do
        local row = CreateFrame("Frame", nil, BottomPanel)
        row:SetPoint("TOPLEFT", 10, -26 - (i - 1) * 23)
        row:SetPoint("TOPRIGHT", -10, -26 - (i - 1) * 23)
        row:SetHeight(20)
        ns.StyleBox(row, COLORS.bgInput, nil)

        row.player = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        row.player:SetPoint("LEFT", 10, 0)

        row.hash = row:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
        row.hash:SetPoint("CENTER", 0, 0)

        row.outcome = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        row.outcome:SetPoint("RIGHT", -10, 0)

        row:Hide()
        AllBetRows[i] = row
    end

    -- 5. Pop-Out Guild Leaderboard & Per-Game Filter Side Drawer
    ClanDrawer = CreateFrame("Frame", "VoidCasinoClanDrawer", MainFrame)
    ClanDrawer:SetSize(300, 600)
    ClanDrawer:SetPoint("TOPLEFT", MainFrame, "TOPRIGHT", 6, 0)
    ns.StyleBox(ClanDrawer, COLORS.bgMain, COLORS.border)
    ClanDrawer:Hide()

    local DrawerHeader = CreateFrame("Frame", nil, ClanDrawer)
    DrawerHeader:SetPoint("TOPLEFT", 1, -1)
    DrawerHeader:SetPoint("TOPRIGHT", -1, -1)
    DrawerHeader:SetHeight(42)
    ns.StyleBox(DrawerHeader, COLORS.bgPanel, COLORS.border)

    local DrawerTitle = DrawerHeader:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    DrawerTitle:SetPoint("TOPLEFT", 12, -8)
    DrawerTitle:SetText("|cffffffffGUILD|r |cff9d4eddLEADERBOARD|r")

    ClanHeaderSubText = DrawerHeader:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    ClanHeaderSubText:SetPoint("BOTTOMLEFT", 12, 6)
    ClanHeaderSubText:SetText("|cff888899Syncing...|r")

    local SyncBtn = ns.CreateCustomButton(DrawerHeader, 46, 22, "Sync", false)
    SyncBtn:SetPoint("RIGHT", -36, 0)
    SyncBtn:SetScript("OnClick", function()
        if ns.RequestGuildLeaderboardSync then
            ns.RequestGuildLeaderboardSync(true)
        end
        ns.RefreshClanDrawer()
    end)

    local DrawerClose = ns.CreateCustomButton(DrawerHeader, 22, 22, "X", false)
    DrawerClose:SetPoint("RIGHT", -8, 0)
    DrawerClose:SetScript("OnClick", function() ClanDrawer:Hide() end)

    local DrawerTabBar = CreateFrame("Frame", nil, ClanDrawer)
    DrawerTabBar:SetPoint("TOPLEFT", 10, -48)
    DrawerTabBar:SetPoint("TOPRIGHT", -10, -48)
    DrawerTabBar:SetHeight(24)

    local dGap = 2
    local dTabW = math.floor((280 - (dGap * (#ns.LeaderboardTabs - 1))) / #ns.LeaderboardTabs)
    for i, tab in ipairs(ns.LeaderboardTabs) do
        local btn = ns.CreateCustomButton(DrawerTabBar, dTabW, 22, tab.short, false)
        btn.label:SetFontObject("GameFontHighlightSmall")
        btn:SetPoint("LEFT", (i - 1) * (dTabW + dGap), 0)
        btn:SetScript("OnClick", function()
            SelectDrawerTab(tab.id)
        end)
        DrawerTabButtons[tab.id] = btn
    end

    local LbPanel = CreateFrame("Frame", nil, ClanDrawer)
    LbPanel:SetPoint("TOPLEFT", 10, -78)
    LbPanel:SetPoint("TOPRIGHT", -10, -78)
    LbPanel:SetHeight(245)
    ns.StyleBox(LbPanel, COLORS.bgPanel, COLORS.border)

    LbTitleText = LbPanel:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    LbTitleText:SetPoint("TOPLEFT", 10, -10)
    LbTitleText:SetText("Top 5 — Current Balance")
    LbTitleText:SetTextColor(unpack(COLORS.textMuted))

    for i = 1, TOP_N do
        local row = CreateFrame("Frame", nil, LbPanel)
        row:SetPoint("TOPLEFT", 8, -32 - (i - 1) * 41)
        row:SetPoint("TOPRIGHT", -8, -32 - (i - 1) * 41)
        row:SetHeight(34)
        ns.StyleBox(row, COLORS.bgInput, COLORS.border)

        row.left = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        row.left:SetPoint("LEFT", 8, 0)

        row.right = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        row.right:SetPoint("RIGHT", -8, 0)

        row:Hide()
        LeaderboardRows[i] = row
    end

    local FeedPanel = CreateFrame("Frame", nil, ClanDrawer)
    FeedPanel:SetPoint("TOPLEFT", LbPanel, "BOTTOMLEFT", 0, -10)
    FeedPanel:SetPoint("BOTTOMRIGHT", -10, 12)
    ns.StyleBox(FeedPanel, COLORS.bgPanel, COLORS.border)

    ClanWinsTitleText = FeedPanel:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    ClanWinsTitleText:SetPoint("TOPLEFT", 10, -10)
    ClanWinsTitleText:SetText("Top 5 — All-Time Peak Credits")
    ClanWinsTitleText:SetTextColor(unpack(COLORS.textMuted))

    for i = 1, TOP_N do
        local row = CreateFrame("Frame", nil, FeedPanel)
        row:SetPoint("TOPLEFT", 8, -32 - (i - 1) * 42)
        row:SetPoint("TOPRIGHT", -8, -32 - (i - 1) * 42)
        row:SetHeight(34)
        ns.StyleBox(row, COLORS.purpleDim, nil)

        row.left = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        row.left:SetPoint("LEFT", 8, 0)

        row.right = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        row.right:SetPoint("RIGHT", -8, 0)

        row:Hide()
        ClanFeedRows[i] = row
    end

    -- 6. Build Settings Drawer (mutually exclusive with Guild Drawer)
    if ns.Settings and ns.Settings.BuildDrawer then
        ns.Settings:BuildDrawer(MainFrame)
    end

    ClanBtn:SetScript("OnClick", function()
        if ClanDrawer:IsShown() then
            ClanDrawer:Hide()
        else
            if ns.CloseSettingsDrawer then ns.CloseSettingsDrawer() end
            ns.VerifyAndSyncGuildState()
            ClanDrawer:Show()
            ns.RequestGuildLeaderboardSync()
            SelectDrawerTab(activeDrawerTab)
        end
    end)

    SettingsBtn:SetScript("OnClick", function()
        if ns.ToggleSettingsDrawer then
            ns.ToggleSettingsDrawer()
        end
    end)

    -- 1-second background ticker for bankroll refill countdown
    MainFrame:SetScript("OnUpdate", function(self, elapsed)
        hubTickAccumulator = hubTickAccumulator + elapsed
        if hubTickAccumulator >= 1.0 then
            hubTickAccumulator = 0
            if ns.CheckBankrollRefill() then
                ns.RefreshHub()
            else
                UpdateLockoutText()
            end
        end
    end)

    -- Default to Solo / Crash on main stage & Hub tab in Guild Drawer
    SelectDrawerTab("OVERALL")
    UpdateSectionButtons()
    ns.SelectGame("CRASH")
end

function ns.ToggleHub()
    if not MainFrame then return end
    if MainFrame:IsShown() then
        MainFrame:Hide()
    else
        ns.CheckBankrollRefill()
        if ns.VerifyAndSyncGuildState() then
            ns.RequestGuildLeaderboardSync()
        end
        ns.RefreshHub()
        MainFrame:Show()
    end
end

function ns.OpenHubToSettings()
    if not MainFrame then return end
    if not MainFrame:IsShown() then
        ns.CheckBankrollRefill()
        if ns.VerifyAndSyncGuildState() then
            ns.RequestGuildLeaderboardSync()
        end
        ns.RefreshHub()
        MainFrame:Show()
    end
    if ns.ToggleSettingsDrawer then
        ns.ToggleSettingsDrawer()
    end
end

-- Slash Commands: /vcasino or /voidcasino
SLASH_VOIDCASINO1 = "/vcasino"
SLASH_VOIDCASINO2 = "/voidcasino"
SlashCmdList["VOIDCASINO"] = function()
    ns.ToggleHub()
end
