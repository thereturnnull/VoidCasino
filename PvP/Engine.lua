-- ============================================================================
-- VoidCasino - PvP/Engine.lua
-- PvP Matchmaking, Open Lobby, Direct 1v1 Challenges, Toast/Chat Alerts,
-- Escrow Accounting, Heartbeat Timeout & Commit-Reveal Fairness Engine
-- ============================================================================

local ADDON_NAME, ns = ...
local COLORS = ns.COLORS
local Net = ns.Net

local CFG = {
    CHALLENGE_TTL             = 45,
    OUTGOING_TTL              = 45,
    OPEN_TABLE_TTL            = 60,
    OPEN_REBROADCAST_INTERVAL = 25,
    HEARTBEAT_INTERVAL        = 10,
    HEARTBEAT_TIMEOUT         = 50,
    HANDSHAKE_TIMEOUT         = 20,
    MAX_INCOMING              = 3,
    MAX_OPEN_TABLES           = 5,
    TICK_CADENCE              = 0.5,
    START_CAP_MIN             = 2,
    START_CAP_MAX             = 1000000,
    START_CAP_DEFAULT         = 10000,
    MINE_COUNT_MIN            = 1,
    MINE_COUNT_MAX            = 12,
    MINE_COUNT_DEFAULT        = 4,
}

local state = {
    initialized   = false,
    selectedMode  = "CRAPS",
    openChannel   = "GUILD",
    lobbyTab      = "DIRECT",
    startCap      = 10000,
    mineCount     = 4,
    incoming      = {}, -- [matchId] = { matchId, modeId, wager, peerTarget, peerDisplay, expiresAt, startCap, mineCount }
    openTables    = {}, -- [offerId] = { offerId, modeId, wager, channel, hostTarget, hostDisplay, expiresAt }
    outgoing      = nil, -- { matchId, modeId, wager, peerTarget, peerDisplay, expiresAt, isOpenTake, startCap }
    hostedOffer   = nil, -- { offerId, modeId, wager, channel, lastBroadcast, expiresAt }
    match         = nil, -- Active 1v1 match table
    tickAccum     = 0,
    idCounter     = 0,
}

local ui = {
    lobby         = nil,
    toast         = nil,
    shells        = {}, -- [modeId] = shellObj
    modeDropdown  = nil,
    chanDropdown  = nil,
    capDropdown   = nil,
    incomingRows  = {},
    openRows      = {},
    incEmpty      = nil,
    openEmpty     = nil,
    statsText     = nil,
    wagerTitle    = nil,
    wagerInput    = nil,
    wagerHalf     = nil,
    wager2x       = nil,
    wagerMax      = nil,
    capRow        = nil,
    capInput      = nil,
    mineRow       = nil,
    mineDropdown  = nil,
    mineInput     = nil,
    matchSection  = nil,
    tabDirectBtn  = nil,
    tabOpenBtn    = nil,
    directPane    = nil,
    openPane      = nil,
    openModeHint  = nil,
    oppInput      = nil,
    chalBtn       = nil,
    postBtn       = nil,
    statusText    = nil,
    statusActBtn  = nil,
}

local PvP = {}
ns.PvP = PvP

-- ============================================================================
-- Internal Helpers & Deterministic Shared PRNG
-- ============================================================================
local function GetModeInfo(modeId)
    return ns.PvPModes and ns.PvPModes[modeId] or nil
end

local function NextUniqueId(prefix)
    state.idCounter = (state.idCounter % 9999) + 1
    local t = GetServerTime and GetServerTime() or 0
    local r = math.floor(ns.NextRandomFloat() * 46655)
    return string.format("%s%s%s%s", prefix or "M", Net.EncodeB36(t % 46656), Net.EncodeB36(r), Net.EncodeB36(state.idCounter))
end

local function CreateSharedRNG(seedA, seedB, matchId)
    local s1, s2 = tostring(seedA), tostring(seedB)
    if s1 > s2 then s1, s2 = s2, s1 end
    local h1 = Net.HashString32(s1 .. ":" .. s2 .. ":" .. tostring(matchId))
    local h2 = Net.HashString32(s2 .. ":" .. s1 .. ":VC")
    local hashHex = h1 .. h2
    local rngState = tonumber(h1, 16) or 1337
    if rngState <= 0 then rngState = 1337 end

    local rng = {}
    function rng:NextFloat()
        rngState = (rngState * 48271) % 2147483647
        if rngState == 0 then rngState = 987654321 end
        return (rngState % 1000000) / 1000000
    end
    function rng:Roll(maxVal)
        local n = math.max(1, math.floor(tonumber(maxVal) or 100))
        return math.floor(self:NextFloat() * n) + 1
    end
    return rng, hashHex
end

local function FormatWagerText(wager)
    return string.format("%.2f C", tonumber(wager) or 0)
end

local function SanitizeStartCap(raw)
    local n = math.floor(tonumber(raw) or CFG.START_CAP_DEFAULT)
    if n ~= n or n == math.huge then n = CFG.START_CAP_DEFAULT end
    if n < CFG.START_CAP_MIN then n = CFG.START_CAP_MIN end
    if n > CFG.START_CAP_MAX then n = CFG.START_CAP_MAX end
    return n
end

local function FormatCapShort(cap)
    local n = tonumber(cap) or CFG.START_CAP_DEFAULT
    if n >= 1000000 and (n % 1000000 == 0) then
        return string.format("%dM", n / 1000000)
    elseif n >= 1000 and (n % 1000 == 0) then
        return string.format("%dK", n / 1000)
    end
    return tostring(n)
end

local function SanitizeMineCount(raw)
    local n = math.floor(tonumber(raw) or CFG.MINE_COUNT_DEFAULT)
    if n ~= n or n == math.huge then n = CFG.MINE_COUNT_DEFAULT end
    if n < CFG.MINE_COUNT_MIN then n = CFG.MINE_COUNT_MIN end
    if n > CFG.MINE_COUNT_MAX then n = CFG.MINE_COUNT_MAX end
    return n
end

local function FormatModeParamShort(modeId, startCap, mineCount)
    local mod = GetModeInfo(modeId)
    if mod and mod.supportsMineCount then
        return string.format("%d Mines", SanitizeMineCount(mineCount))
    elseif mod and mod.supportsStartCap then
        return string.format("Cap: %s", FormatCapShort(startCap))
    end
    return ""
end

local function CanonicalKey(rawName)
    local stripped = ns.StripRealm and ns.StripRealm(rawName or "") or tostring(rawName or "")
    return string.lower(string.match(stripped, "^%s*(.-)%s*$") or "")
end

PvP.CFG                  = CFG
PvP.NextUniqueId         = NextUniqueId
PvP.GetModeInfo          = GetModeInfo
PvP.FormatWagerText      = FormatWagerText
PvP.SanitizeStartCap     = SanitizeStartCap
PvP.SanitizeMineCount    = SanitizeMineCount
PvP.FormatCapShort       = FormatCapShort
PvP.FormatModeParamShort = FormatModeParamShort
PvP.CanonicalKey         = CanonicalKey

function PvP:GetIncomingCount()
    local c = 0
    for _ in pairs(state.incoming) do c = c + 1 end
    if self.GetMPAlertCount then
        c = c + (self:GetMPAlertCount() or 0)
    end
    return c
end

function PvP:Is1v1Busy()
    if not state.match then return false end
    local p = state.match.phase
    return p == "HANDSHAKE_COMMIT" or p == "HANDSHAKE_REVEAL" or p == "ACTIVE"
end

function PvP:IsInMPRoom()
    return false
end

function PvP:IsBusy()
    if self:Is1v1Busy() then return true end
    if self.IsMPBusy and self:IsMPBusy() then return true end
    return false
end

function PvP:GetActiveMatch()
    if state.match then return state.match end
    if self.GetActiveMPRoom then return self:GetActiveMPRoom() end
    return nil
end

function PvP:RegisterMode(id, moduleTable)
    if type(id) ~= "string" or type(moduleTable) ~= "table" then return end
    ns.PvPModes[id] = moduleTable
    for _, existing in ipairs(ns.PvPOrder) do
        if existing.id == id then return end
    end
    table.insert(ns.PvPOrder, {
        id                  = id,
        label               = moduleTable.label or id,
        tag                 = moduleTable.tag or id,
        isPlaceholder       = moduleTable.isPlaceholder and true or false,
        supportsMultiPlayer = moduleTable.supportsMultiPlayer and true or false,
        supportsStartCap    = moduleTable.supportsStartCap and true or false,
        supportsMineCount   = moduleTable.supportsMineCount and true or false,
    })
end

-- ============================================================================
-- Challenge Notification Toast & Chat Controller
-- ============================================================================
local function EnsureToastFrame()
    if ui.toast then return ui.toast end

    local f = CreateFrame("Frame", "VoidCasinoPvPToast", UIParent)
    f:SetSize(316, 108)
    f:SetPoint("TOP", UIParent, "TOP", 0, -110)
    f:SetFrameStrata("DIALOG")
    f:SetMovable(true)
    f:SetClampedToScreen(true)
    f:EnableMouse(true)
    f:RegisterForDrag("LeftButton")
    f:SetScript("OnDragStart", f.StartMoving)
    f:SetScript("OnDragStop", f.StopMovingOrSizing)
    ns.StyleBox(f, COLORS.bgMain, COLORS.purpleBright)
    f:Hide()

    local bar = CreateFrame("Frame", nil, f)
    bar:SetPoint("TOPLEFT", 1, -1)
    bar:SetPoint("TOPRIGHT", -1, -1)
    bar:SetHeight(24)
    ns.StyleBox(bar, COLORS.bgPanel, COLORS.border)

    f.hdrText = bar:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    f.hdrText:SetPoint("LEFT", 10, 0)
    f.hdrText:SetText("|cff9d4eddVOIDCASINO PVP CHALLENGE|r")

    f.timerText = bar:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    f.timerText:SetPoint("RIGHT", -10, 0)
    f.timerText:SetText("45s")

    f.bodyText = f:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    f.bodyText:SetPoint("TOPLEFT", 12, -32)
    f.bodyText:SetPoint("TOPRIGHT", -12, -32)
    f.bodyText:SetJustifyH("LEFT")

    f.acceptBtn = ns.CreateCustomButton(f, 136, 26, "Accept", true)
    f.acceptBtn:SetPoint("BOTTOMLEFT", 12, 10)
    f.acceptBtn:SetScript("OnClick", function()
        if not f.currentMatchId then return end
        if f.currentKind == "MP_OPEN" and PvP.JoinMPRoom then
            PvP:JoinMPRoom(f.currentMatchId)
        else
            PvP:AcceptIncoming(f.currentMatchId)
        end
    end)

    f.declineBtn = ns.CreateCustomButton(f, 136, 26, "Decline", false)
    f.declineBtn:SetPoint("BOTTOMRIGHT", -12, 10)
    f.declineBtn:SetScript("OnClick", function()
        if not f.currentMatchId then return end
        if f.currentKind == "MP_OPEN" and PvP.DismissMPToast then
            PvP:DismissMPToast(f.currentMatchId)
        else
            PvP:DeclineIncoming(f.currentMatchId)
        end
    end)

    ui.toast = f
    return f
end

local function RefreshToast()
    local mode = ns.Settings and ns.Settings.GetPvPNotifyMode() or "TOAST"
    if mode ~= "TOAST" then
        if ui.toast then ui.toast:Hide() end
        return
    end

    local f = ui.toast
    if f and f.currentMatchId then
        if f.currentKind ~= "MP_OPEN" and state.incoming[f.currentMatchId] then
            local inv = state.incoming[f.currentMatchId]
            local mod = GetModeInfo(inv.modeId)
            local rem = math.max(0, math.ceil(inv.expiresAt - GetTime()))
            f.hdrText:SetText("|cff9d4eddVOIDCASINO PVP CHALLENGE|r")
            f.acceptBtn.label:SetText("Accept")
            f.declineBtn.label:SetText("Decline")
            f.timerText:SetText(string.format("|cfff5c747%ds|r", rem))
            f.bodyText:SetText(string.format("|cffffffff%s|r challenges you to |cffd8b4fe%s|r\nWager: |cff9d4edd%s|r",
                inv.peerDisplay, mod and mod.label or inv.modeId, FormatWagerText(inv.wager)))
            return
        elseif f.currentKind == "MP_OPEN" and PvP.GetMPAlertRoom then
            local mpRoom = PvP:GetMPAlertRoom(f.currentMatchId)
            if mpRoom then
                local mod = GetModeInfo(mpRoom.modeId)
                local rem = math.max(0, math.ceil(mpRoom.expiresAt - GetTime()))
                f.hdrText:SetText("|cff9d4eddVOIDCASINO GROUP TABLE|r")
                f.acceptBtn.label:SetText("Join Table")
                f.declineBtn.label:SetText("Dismiss")
                f.timerText:SetText(string.format("|cfff5c747%ds|r", rem))
                local paramStr = FormatModeParamShort(mpRoom.modeId, mpRoom.startCap, mpRoom.mineCount)
                local paramTag = (paramStr ~= "") and ("  |cff888899" .. paramStr .. "|r") or ""
                f.bodyText:SetText(string.format("|cffffffff%s|r opened |cffd8b4fe%s|r (%s • %d/%d)\nWager: |cff9d4edd%s|r%s",
                    mpRoom.hostDisplay, mod and mod.label or mpRoom.modeId, mpRoom.channel,
                    mpRoom.playerCount or 1, mpRoom.maxPlayers or 40,
                    FormatWagerText(mpRoom.wager), paramTag))
                return
            end
        end
    end

    -- Find next available incoming challenge or group open room
    local nextInv = nil
    for _, inv in pairs(state.incoming) do
        if not nextInv or inv.expiresAt > nextInv.expiresAt then
            nextInv = inv
        end
    end
    if nextInv then
        local toast = EnsureToastFrame()
        toast.currentKind = "CHAL"
        toast.currentMatchId = nextInv.matchId
        toast:Show()
        RefreshToast()
        return
    end

    local nextMP = PvP.GetMPAlertRoom and PvP:GetMPAlertRoom() or nil
    if nextMP then
        local toast = EnsureToastFrame()
        toast.currentKind = "MP_OPEN"
        toast.currentMatchId = nextMP.roomId
        toast:Show()
        RefreshToast()
        return
    end

    if f then
        f.currentKind = nil
        f.currentMatchId = nil
        f:Hide()
    end
end

PvP.RefreshToast = RefreshToast

local function NotifyIncomingChallenge(inv)
    local mod = GetModeInfo(inv.modeId)
    local modeLabel = mod and mod.label or inv.modeId
    local wagerStr = FormatWagerText(inv.wager)
    local notifyMode = ns.Settings and ns.Settings.GetPvPNotifyMode() or "TOAST"

    if ns.UpdatePvPBadge then
        ns.UpdatePvPBadge(PvP:GetIncomingCount())
    end

    if notifyMode == "TOAST" then
        local toast = EnsureToastFrame()
        toast.currentKind = "CHAL"
        toast.currentMatchId = inv.matchId
        toast:Show()
        RefreshToast()
        if not (ns.IsHubShown and ns.IsHubShown()) then
            DEFAULT_CHAT_FRAME:AddMessage(string.format(
                "|cff9d4edd[VoidCasino PvP]|r |cffffffff%s|r challenged you to |cffd8b4fe%s|r (%s).",
                inv.peerDisplay, modeLabel, wagerStr
            ))
        end
    else
        if ui.toast then ui.toast:Hide() end
        DEFAULT_CHAT_FRAME:AddMessage(string.format(
            "|cff9d4edd[VoidCasino PvP]|r |cffffffff%s|r challenged you to |cffd8b4fe%s|r (%s) — open |cffffffff/vcasino|r -> |cff9d4eddPvP|r to respond.",
            inv.peerDisplay, modeLabel, wagerStr
        ))
    end
end

-- ============================================================================
-- Escrow, Commit-Reveal Handshake & Match Lifecycle
-- ============================================================================
local function ClearEscrowRecord()
    if ns.db then
        ns.db.activePvpEscrow = nil
    end
end

PvP.ClearEscrowRecord = ClearEscrowRecord

local function RefundMatchEscrow(match)
    if not match or (match.escrowLocked or 0) <= 0 then
        ClearEscrowRecord()
        return
    end
    ns.AddCredits(match.escrowLocked)
    match.escrowLocked = 0
    ClearEscrowRecord()
end

local function CreateMatchState(matchId, modeId, wager, peerTarget, peerDisplay, isHost, startCap, mineCount)
    local now = GetTime()
    local mod = GetModeInfo(modeId)
    return {
        matchId           = matchId,
        modeId            = modeId,
        modeTag           = mod and mod.tag or "PvP",
        isMultiPlayer     = false,
        startCap          = startCap or 10000,
        mineCount         = mineCount or 4,
        wager             = wager or 0,
        peerTarget        = peerTarget,
        peerDisplay       = peerDisplay,
        isHost            = isHost and true or false,
        phase             = "HANDSHAKE_COMMIT",
        phaseStartedAt    = now,
        lastPeerTime      = now,
        lastPingSent      = now,
        escrowLocked      = 0,
        mySeed            = nil,
        myCommit          = nil,
        oppCommit         = nil,
        oppSeed           = nil,
        rng               = nil,
        verifiedHash      = nil,
        outSeq            = 0,
        inSeq             = 0,
        incomingDrawOffer = false,
        outgoingDrawOffer = false,
    }
end

local function AbortMatch(reasonText, refund)
    local m = state.match
    if not m then return end
    if refund then
        RefundMatchEscrow(m)
    else
        ClearEscrowRecord()
    end
    local mod = GetModeInfo(m.modeId)
    state.match = nil
    if mod and mod.OnMatchEnd then
        mod:OnMatchEnd(m, { aborted = true, reason = reasonText })
    end
    DEFAULT_CHAT_FRAME:AddMessage("|cffe63946[VoidCasino PvP]|r " .. (reasonText or "Match aborted."))
    if ns.SetHashText then ns.SetHashText("PvP Match Ended") end
    if ns.RefreshHub then ns.RefreshHub() end
    PvP:RefreshUI()
end

local function TryAdvanceHandshake()
    local m = state.match
    if not m then return end

    if m.phase == "HANDSHAKE_COMMIT" and m.myCommit and m.oppCommit then
        m.phase = "HANDSHAKE_REVEAL"
        m.phaseStartedAt = GetTime()
        Net.SendImmediate("WHISPER", string.format("PVP:REVEAL:%s:%s", m.matchId, m.mySeed), m.peerTarget)
    end

    if m.phase == "HANDSHAKE_REVEAL" and m.mySeed and m.oppSeed then
        if Net.HashString32(m.oppSeed) ~= m.oppCommit then
            AbortMatch("Commit-reveal verification failed! Wager refunded.", true)
            return
        end

        local rng, hashHex = CreateSharedRNG(m.mySeed, m.oppSeed, m.matchId)
        m.rng = rng
        m.verifiedHash = hashHex
        m.phase = "ACTIVE"
        m.phaseStartedAt = GetTime()
        m.lastPeerTime = GetTime()
        m.lastPingSent = GetTime()

        if ns.db and ns.db.activePvpEscrow then
            ns.db.activePvpEscrow.hash = hashHex
        end

        if ns.SetHashText then
            ns.SetHashText("PvP Verified Seed: " .. hashHex)
        end

        local mod = GetModeInfo(m.modeId)
        if mod and mod.OnMatchStart then
            mod:OnMatchStart(m)
        end
        PvP:RefreshUI()
    end
end

local function EnterCommitPhase(m)
    state.match = m
    state.outgoing = nil
    if state.hostedOffer then
        Net.SendImmediate(state.hostedOffer.channel, "PVP:CLOSE:" .. state.hostedOffer.offerId)
        state.hostedOffer = nil
    end

    if m.wager > 0 then
        local ok, res = ns.DeductExactCredits(m.wager)
        if not ok then
            Net.SendImmediate("WHISPER", string.format("PVP:DECLINE:%s:NO_CREDITS", m.matchId), m.peerTarget)
            state.match = nil
            DEFAULT_CHAT_FRAME:AddMessage("|cffe63946[VoidCasino PvP]|r Could not lock escrow: " .. tostring(res))
            PvP:RefreshUI()
            return false
        end
        m.escrowLocked = res
        if ns.db then
            ns.db.activePvpEscrow = {
                matchId  = m.matchId,
                modeId   = m.modeId,
                modeTag  = m.modeTag,
                opponent = m.peerDisplay,
                wager    = m.escrowLocked,
                hash     = m.matchId,
            }
        end
    else
        Net.SendImmediate("WHISPER", string.format("PVP:DECLINE:%s:INVALID_WAGER", m.matchId), m.peerTarget)
        state.match = nil
        DEFAULT_CHAT_FRAME:AddMessage("|cffe63946[VoidCasino PvP]|r Minimum PvP wager is 0.01 C.")
        PvP:RefreshUI()
        return false
    end

    m.mySeed = string.format("%d_%d_%d", GetServerTime and GetServerTime() or 0, math.floor(ns.NextRandomFloat() * 1e9), math.floor((GetTime() or 0) * 1000))
    m.myCommit = Net.HashString32(m.mySeed)
    Net.SendImmediate("WHISPER", string.format("PVP:COMMIT:%s:%s", m.matchId, m.myCommit), m.peerTarget)

    if ns.OpenHubToPvP then
        ns.OpenHubToPvP(m.modeId)
    end
    TryAdvanceHandshake()
    PvP:RefreshUI()
    return true
end

function PvP:ConcludeMatch(won, isDraw, reasonText)
    local m = state.match
    if not m then return end
    state.match = nil
    ClearEscrowRecord()

    local wager = m.escrowLocked or 0
    if wager > 0 then
        if isDraw then
            ns.AddCredits(wager)
        elseif won then
            ns.AddCredits(wager * 2)
        end
        ns.RecordPvPOutcome(m.modeId, m.modeTag, m.peerDisplay, won, isDraw, wager, m.verifiedHash or m.matchId)
    end

    local mod = GetModeInfo(m.modeId)
    if mod and mod.OnMatchEnd then
        mod:OnMatchEnd(m, { won = won, isDraw = isDraw, reason = reasonText })
    end

    local statusTag
    if isDraw then
        statusTag = string.format("Match cancelled — %.2f C refunded", wager)
    elseif won then
        statusTag = string.format("Victory vs %s! +%.2f C profit", m.peerDisplay, wager)
    else
        statusTag = string.format("Defeat vs %s (-%.2f C)", m.peerDisplay, wager)
    end
    DEFAULT_CHAT_FRAME:AddMessage("|cff9d4edd[VoidCasino PvP]|r " .. statusTag .. (reasonText and (" (" .. reasonText .. ")") or ""))

    if ns.RefreshHub then ns.RefreshHub() end
    PvP:RefreshUI()
end

function PvP:SendAction(actionType, payload)
    local m = state.match
    if not m or m.phase ~= "ACTIVE" then return false end
    m.outSeq = m.outSeq + 1
    local safeType = Net.SanitizeToken(tostring(actionType or "PING"))
    local safePay  = string.gsub(tostring(payload or ""), "[\r\n]", "")
    Net.SendImmediate("WHISPER", string.format("PVP:ACT:%s:%d:%s:%s", m.matchId, m.outSeq, safeType, safePay), m.peerTarget)
    return true
end

function PvP:ForfeitMatch()
    local m = state.match
    if not m then return end
    Net.SendImmediate("WHISPER", "PVP:FORFEIT:" .. m.matchId, m.peerTarget)
    self:ConcludeMatch(false, false, "Forfeit")
end

function PvP:RequestMutualCancel()
    local m = state.match
    if not m then return end
    if m.incomingDrawOffer then
        self:RespondMutualCancel(true)
        return
    end
    m.outgoingDrawOffer = true
    Net.SendImmediate("WHISPER", "PVP:DRAW_REQ:" .. m.matchId, m.peerTarget)
    DEFAULT_CHAT_FRAME:AddMessage("|cff9d4edd[VoidCasino PvP]|r Sent mutual cancel & refund request to " .. m.peerDisplay .. ".")
    self:RefreshUI()
end

function PvP:RespondMutualCancel(accept)
    local m = state.match
    if not m then return end
    m.incomingDrawOffer = false
    if accept then
        Net.SendImmediate("WHISPER", "PVP:DRAW_ACK:" .. m.matchId, m.peerTarget)
        self:ConcludeMatch(false, true, "Mutual Cancel")
    else
        Net.SendImmediate("WHISPER", "PVP:DRAW_NO:" .. m.matchId, m.peerTarget)
        self:RefreshUI()
    end
end

-- ============================================================================
-- Challenge & Open Table Actions
-- ============================================================================
local function ParseWagerForMode(modeId, rawWager)
    local mod = GetModeInfo(modeId)
    if not mod then return nil, "Unknown PvP mode" end
    if mod.isPlaceholder then
        return nil, (mod.label or modeId) .. " is coming soon — wagering unlocks at launch."
    end
    local val = math.floor((tonumber(rawWager) or 0) * 100 + 1e-6) / 100
    if val < 0.01 then
        return nil, "Minimum wager is 0.01 C"
    end
    if ((ns.db and ns.db.credits or 0) + 1e-6) < val then
        return nil, "Insufficient credits"
    end
    return val, nil
end

PvP.ParseWagerForMode = ParseWagerForMode

function PvP:SendDirectChallenge(targetRaw, modeId, rawWager, rawStartCap, rawMineCount)
    if self:IsBusy() or self:IsInMPRoom() then
        DEFAULT_CHAT_FRAME:AddMessage("|cffe63946[VoidCasino PvP]|r Finish or leave your active match/room first.")
        return
    end
    if state.outgoing then
        DEFAULT_CHAT_FRAME:AddMessage("|cffe63946[VoidCasino PvP]|r Cancel your pending outgoing challenge first.")
        return
    end

    local target = string.match(tostring(targetRaw or ""), "^%s*(.-)%s*$") or ""
    if target == "" then
        DEFAULT_CHAT_FRAME:AddMessage("|cffe63946[VoidCasino PvP]|r Enter an opponent name or click Target.")
        return
    end
    if ns.IsSelfSender and ns.IsSelfSender(target) then
        DEFAULT_CHAT_FRAME:AddMessage("|cffe63946[VoidCasino PvP]|r You cannot challenge yourself.")
        return
    end

    local wager, err = ParseWagerForMode(modeId, rawWager)
    if err then
        DEFAULT_CHAT_FRAME:AddMessage("|cffe63946[VoidCasino PvP]|r " .. err)
        return
    end

    local mod = GetModeInfo(modeId)
    local startCap = (mod and mod.supportsStartCap) and SanitizeStartCap(rawStartCap) or nil
    local mineCount = (mod and mod.supportsMineCount) and SanitizeMineCount(rawMineCount) or nil
    local matchId = NextUniqueId("C")
    local wagerCents = math.floor(wager * 100 + 0.5)
    local myDisplay = Net.SanitizeToken(ns.GetMyFormattedName())
    local targetDisp = ns.FormatPlayerName(target)

    state.outgoing = {
        matchId     = matchId,
        modeId      = modeId,
        wager       = wager,
        startCap    = startCap,
        mineCount   = mineCount,
        peerTarget  = target,
        peerDisplay = targetDisp,
        expiresAt   = GetTime() + CFG.OUTGOING_TTL,
        isOpenTake  = false,
    }

    local extra = ""
    if startCap then extra = extra .. ":cap=" .. tostring(startCap) end
    if mineCount then extra = extra .. ":mines=" .. tostring(mineCount) end
    local pkt = string.format("PVP:CHAL:%s:%s:%d:0:%s%s", matchId, modeId, wagerCents, myDisplay, extra)
    Net.SendImmediate("WHISPER", pkt, target)
    DEFAULT_CHAT_FRAME:AddMessage(string.format("|cff9d4edd[VoidCasino PvP]|r Challenged |cffffffff%s|r (%s).", targetDisp, FormatWagerText(wager)))
    self:RefreshUI()
end

function PvP:CancelOutgoing()
    if not state.outgoing then return end
    local out = state.outgoing
    state.outgoing = nil
    Net.SendImmediate("WHISPER", "PVP:CANCEL:" .. out.matchId, out.peerTarget)
    self:RefreshUI()
end

function PvP:AcceptIncoming(matchId)
    local inv = state.incoming[matchId]
    if not inv then return end
    if self:IsBusy() or self:IsInMPRoom() then
        DEFAULT_CHAT_FRAME:AddMessage("|cffe63946[VoidCasino PvP]|r Finish or leave your active match/room before accepting another.")
        return
    end
    local mod = GetModeInfo(inv.modeId)
    if not mod or mod.isPlaceholder then
        state.incoming[matchId] = nil
        Net.SendImmediate("WHISPER", string.format("PVP:DECLINE:%s:UNAVAILABLE", inv.matchId), inv.peerTarget)
        if ns.UpdatePvPBadge then ns.UpdatePvPBadge(self:GetIncomingCount()) end
        RefreshToast()
        self:RefreshUI()
        return
    end
    if inv.wager <= 0 or ((ns.db and ns.db.credits or 0) + 1e-6) < inv.wager then
        DEFAULT_CHAT_FRAME:AddMessage(string.format("|cffe63946[VoidCasino PvP]|r Need %.2f C to accept.", inv.wager))
        return
    end

    state.incoming[matchId] = nil
    if ns.UpdatePvPBadge then ns.UpdatePvPBadge(self:GetIncomingCount()) end
    RefreshToast()

    local wagerCents = math.floor(inv.wager * 100 + 0.5)
    local myDisplay = Net.SanitizeToken(ns.GetMyFormattedName())
    local extra = ""
    if inv.startCap then extra = extra .. ":cap=" .. tostring(inv.startCap) end
    if inv.mineCount then extra = extra .. ":mines=" .. tostring(inv.mineCount) end
    local pkt = string.format("PVP:ACCEPT:%s:%s:%d:0:%s%s", inv.matchId, inv.modeId, wagerCents, myDisplay, extra)
    Net.SendImmediate("WHISPER", pkt, inv.peerTarget)

    local m = CreateMatchState(inv.matchId, inv.modeId, inv.wager, inv.peerTarget, inv.peerDisplay, false, inv.startCap, inv.mineCount)
    EnterCommitPhase(m)
end

function PvP:DeclineIncoming(matchId)
    local inv = state.incoming[matchId]
    if not inv then return end
    state.incoming[matchId] = nil
    Net.SendImmediate("WHISPER", string.format("PVP:DECLINE:%s:DECLINED", inv.matchId), inv.peerTarget)
    if ns.UpdatePvPBadge then ns.UpdatePvPBadge(self:GetIncomingCount()) end
    RefreshToast()
    self:RefreshUI()
end

function PvP:PostOpenTable(channel, modeId, rawWager)
    if self:IsBusy() or self:IsInMPRoom() then
        DEFAULT_CHAT_FRAME:AddMessage("|cffe63946[VoidCasino PvP]|r Finish or leave your active match/room first.")
        return
    end
    if state.hostedOffer then
        self:CancelOpenTable()
        return
    end
    if not Net.CanSend(channel) then
        DEFAULT_CHAT_FRAME:AddMessage("|cffe63946[VoidCasino PvP]|r Not in a valid " .. tostring(channel) .. " to post an open table.")
        return
    end

    local wager, err = ParseWagerForMode(modeId, rawWager)
    if err then
        DEFAULT_CHAT_FRAME:AddMessage("|cffe63946[VoidCasino PvP]|r " .. err)
        return
    end

    local now = GetTime()
    local offerId = NextUniqueId("T")
    state.hostedOffer = {
        offerId       = offerId,
        modeId        = modeId,
        wager         = wager,
        channel       = channel,
        lastBroadcast = now,
        expiresAt     = now + CFG.OPEN_TABLE_TTL,
    }

    local wagerCents = math.floor(wager * 100 + 0.5)
    local myDisplay = Net.SanitizeToken(ns.GetMyFormattedName())
    local pkt = string.format("PVP:OPEN:%s:%s:%d:0:%s", offerId, modeId, wagerCents, myDisplay)
    Net.SendImmediate(channel, pkt)
    self:RefreshUI()
end

function PvP:CancelOpenTable()
    if not state.hostedOffer then return end
    local offer = state.hostedOffer
    state.hostedOffer = nil
    Net.SendImmediate(offer.channel, "PVP:CLOSE:" .. offer.offerId)
    self:RefreshUI()
end

function PvP:JoinOpenTable(offerId)
    local offer = state.openTables[offerId]
    if not offer then return end
    if self:IsBusy() or self:IsInMPRoom() or state.outgoing then
        DEFAULT_CHAT_FRAME:AddMessage("|cffe63946[VoidCasino PvP]|r Finish or leave your current match/room/request first.")
        return
    end
    local mod = GetModeInfo(offer.modeId)
    if not mod or mod.isPlaceholder then
        DEFAULT_CHAT_FRAME:AddMessage("|cffe63946[VoidCasino PvP]|r That PvP mode is not available yet.")
        return
    end
    if offer.wager <= 0 or ((ns.db and ns.db.credits or 0) + 1e-6) < offer.wager then
        DEFAULT_CHAT_FRAME:AddMessage(string.format("|cffe63946[VoidCasino PvP]|r Need %.2f C to join this table.", offer.wager))
        return
    end

    local myDisplay = Net.SanitizeToken(ns.GetMyFormattedName())
    state.outgoing = {
        matchId     = offer.offerId,
        modeId      = offer.modeId,
        wager       = offer.wager,
        peerTarget  = offer.hostTarget,
        peerDisplay = offer.hostDisplay,
        expiresAt   = GetTime() + 15,
        isOpenTake  = true,
    }
    Net.SendImmediate("WHISPER", string.format("PVP:TAKE:%s:%s", offer.offerId, myDisplay), offer.hostTarget)
    self:RefreshUI()
end

-- ============================================================================
-- Incoming Wire Packet Router
-- ============================================================================
local function HandlePvPPacket(message, channel, sender, strippedSender)
    if string.sub(message, 1, 4) ~= "PVP:" then return end
    local rest = string.sub(message, 5)
    local cmd, body = string.match(rest, "^([^:]+):?(.*)$")
    if not cmd then return end

    local now = GetTime()

    if string.sub(cmd, 1, 3) == "MP_" then
        if PvP.HandleMPPacket then
            PvP:HandleMPPacket(cmd, body, channel, sender, strippedSender)
        end
        return
    end

    if cmd == "OPEN" then
        local offerId, modeId, centsStr, demoStr, dispRaw = string.match(body, "^([^:]+):([^:]+):(%d+):(%d+):(.*)$")
        local mod = modeId and GetModeInfo(modeId)
        if not offerId or not mod or mod.isPlaceholder then return end
        local wager = (tonumber(centsStr) or 0) / 100
        if demoStr == "1" or wager < 0.01 then return end
        local hostDisp = (dispRaw and dispRaw ~= "") and ns.FormatPlayerName(dispRaw) or ns.FormatPlayerName(strippedSender)
        state.openTables[offerId] = {
            offerId     = offerId,
            modeId      = modeId,
            wager       = wager,
            channel     = channel,
            hostTarget  = sender,
            hostDisplay = hostDisp,
            expiresAt   = now + CFG.OPEN_TABLE_TTL,
        }
        PvP:RefreshUI()

    elseif cmd == "CLOSE" then
        local offerId = string.match(body, "^([^:]+)$")
        if offerId and state.openTables[offerId] then
            state.openTables[offerId] = nil
            PvP:RefreshUI()
        end

    elseif cmd == "TAKE" then
        local offerId, dispRaw = string.match(body, "^([^:]+):?(.*)$")
        local host = state.hostedOffer
        if not host or host.offerId ~= offerId or PvP:IsBusy() then
            Net.SendImmediate("WHISPER", string.format("PVP:DECLINE:%s:BUSY", tostring(offerId or "")), sender)
            return
        end
        if host.wager <= 0 or ((ns.db and ns.db.credits or 0) + 1e-6) < host.wager then
            Net.SendImmediate("WHISPER", string.format("PVP:DECLINE:%s:NO_CREDITS", offerId), sender)
            PvP:CancelOpenTable()
            return
        end
        local peerDisp = (dispRaw and dispRaw ~= "") and ns.FormatPlayerName(dispRaw) or ns.FormatPlayerName(strippedSender)
        local wagerCents = math.floor(host.wager * 100 + 0.5)
        local myDisplay = Net.SanitizeToken(ns.GetMyFormattedName())
        Net.SendImmediate("WHISPER", string.format("PVP:ACCEPT:%s:%s:%d:0:%s", host.offerId, host.modeId, wagerCents, myDisplay), sender)
        local m = CreateMatchState(host.offerId, host.modeId, host.wager, sender, peerDisp, true)
        EnterCommitPhase(m)

    elseif cmd == "CHAL" then
        local matchId, modeId, centsStr, demoStr, dispRaw, extra = string.match(body, "^([^:]+):([^:]+):(%d+):(%d+):([^:]+):?(.*)$")
        local mod = modeId and GetModeInfo(modeId)
        if not matchId then return end
        local wager = (tonumber(centsStr) or 0) / 100
        if not mod or mod.isPlaceholder or demoStr == "1" or wager < 0.01 then
            Net.SendImmediate("WHISPER", string.format("PVP:DECLINE:%s:UNAVAILABLE", matchId), sender)
            return
        end
        if state.incoming[matchId] then return end
        local capStr = string.match(extra or "", "cap=(%d+)")
        local minesStr = string.match(extra or "", "mines=(%d+)")
        local startCap = capStr and SanitizeStartCap(capStr) or nil
        local mineCount = minesStr and SanitizeMineCount(minesStr) or nil
        local peerDisp = (dispRaw and dispRaw ~= "") and ns.FormatPlayerName(dispRaw) or ns.FormatPlayerName(strippedSender)
        local inv = {
            matchId     = matchId,
            modeId      = modeId,
            wager       = wager,
            startCap    = startCap,
            mineCount   = mineCount,
            peerTarget  = sender,
            peerDisplay = peerDisp,
            expiresAt   = now + CFG.CHALLENGE_TTL,
        }
        state.incoming[matchId] = inv
        NotifyIncomingChallenge(inv)
        PvP:RefreshUI()

    elseif cmd == "ACCEPT" then
        local matchId, modeId, centsStr, demoStr, dispRaw, extra = string.match(body, "^([^:]+):([^:]+):(%d+):(%d+):([^:]+):?(.*)$")
        local out = state.outgoing
        if not out or out.matchId ~= matchId then return end
        if PvP:IsBusy() or PvP:IsInMPRoom() then
            Net.SendImmediate("WHISPER", "PVP:CANCEL:" .. matchId, sender)
            state.outgoing = nil
            return
        end
        local capStr = string.match(extra or "", "cap=(%d+)")
        local minesStr = string.match(extra or "", "mines=(%d+)")
        local startCap = (capStr and SanitizeStartCap(capStr)) or out.startCap
        local mineCount = (minesStr and SanitizeMineCount(minesStr)) or out.mineCount
        local peerDisp = (dispRaw and dispRaw ~= "") and ns.FormatPlayerName(dispRaw) or out.peerDisplay
        local m = CreateMatchState(matchId, out.modeId, out.wager, sender, peerDisp, not out.isOpenTake, startCap, mineCount)
        state.openTables[matchId] = nil
        EnterCommitPhase(m)

    elseif cmd == "DECLINE" or cmd == "CANCEL" then
        local matchId, reason = string.match(body, "^([^:]+):?(.*)$")
        if state.outgoing and state.outgoing.matchId == matchId then
            local disp = state.outgoing.peerDisplay
            state.outgoing = nil
            state.openTables[matchId] = nil
            DEFAULT_CHAT_FRAME:AddMessage(string.format("|cffe63946[VoidCasino PvP]|r %s declined/unavailable (%s).", disp, reason ~= "" and reason or "Declined"))
            PvP:RefreshUI()
        elseif state.incoming[matchId] then
            state.incoming[matchId] = nil
            if ns.UpdatePvPBadge then ns.UpdatePvPBadge(PvP:GetIncomingCount()) end
            RefreshToast()
            PvP:RefreshUI()
        elseif state.match and state.match.matchId == matchId and state.match.phase ~= "ACTIVE" then
            AbortMatch("Opponent cancelled before match start.", true)
        end

    elseif cmd == "COMMIT" then
        local matchId, commitHash = string.match(body, "^([^:]+):([%x]+)$")
        local m = state.match
        if not m or m.matchId ~= matchId then return end
        m.oppCommit = commitHash
        m.lastPeerTime = now
        TryAdvanceHandshake()

    elseif cmd == "REVEAL" then
        local matchId, oppSeed = string.match(body, "^([^:]+):(.+)$")
        local m = state.match
        if not m or m.matchId ~= matchId then return end
        m.oppSeed = oppSeed
        m.lastPeerTime = now
        TryAdvanceHandshake()

    elseif cmd == "ACT" then
        local matchId, seqStr, actionType, payload = string.match(body, "^([^:]+):(%d+):([^:]+):?(.*)$")
        local m = state.match
        local seq = tonumber(seqStr)
        if not m or m.matchId ~= matchId or m.phase ~= "ACTIVE" or not seq then return end
        if seq <= m.inSeq then return end
        m.inSeq = seq
        m.lastPeerTime = now
        local mod = GetModeInfo(m.modeId)
        if mod and mod.OnAction then
            mod:OnAction(m, actionType, payload)
        end
        PvP:RefreshUI()

    elseif cmd == "PING" then
        local matchId = string.match(body, "^([^:]+)$")
        local m = state.match
        if not m or m.matchId ~= matchId then return end
        m.lastPeerTime = now
        Net.SendImmediate("WHISPER", "PVP:PONG:" .. m.matchId, m.peerTarget)
        PvP:RefreshUI()

    elseif cmd == "PONG" then
        local matchId = string.match(body, "^([^:]+)$")
        local m = state.match
        if not m or m.matchId ~= matchId then return end
        m.lastPeerTime = now
        PvP:RefreshUI()

    elseif cmd == "FORFEIT" then
        local matchId = string.match(body, "^([^:]+)$")
        local m = state.match
        if not m or m.matchId ~= matchId then return end
        PvP:ConcludeMatch(true, false, "Opponent Forfeited")

    elseif cmd == "DRAW_REQ" then
        local matchId = string.match(body, "^([^:]+)$")
        local m = state.match
        if not m or m.matchId ~= matchId then return end
        m.lastPeerTime = now
        if m.outgoingDrawOffer then
            Net.SendImmediate("WHISPER", "PVP:DRAW_ACK:" .. m.matchId, m.peerTarget)
            PvP:ConcludeMatch(false, true, "Mutual Cancel")
        else
            m.incomingDrawOffer = true
            DEFAULT_CHAT_FRAME:AddMessage("|cff9d4edd[VoidCasino PvP]|r " .. m.peerDisplay .. " offered Mutual Cancel & Refund.")
            PvP:RefreshUI()
        end

    elseif cmd == "DRAW_ACK" then
        local matchId = string.match(body, "^([^:]+)$")
        local m = state.match
        if not m or m.matchId ~= matchId then return end
        PvP:ConcludeMatch(false, true, "Mutual Cancel")

    elseif cmd == "DRAW_NO" then
        local matchId = string.match(body, "^([^:]+)$")
        local m = state.match
        if not m or m.matchId ~= matchId then return end
        m.outgoingDrawOffer = false
        m.lastPeerTime = now
        DEFAULT_CHAT_FRAME:AddMessage("|cffe63946[VoidCasino PvP]|r " .. m.peerDisplay .. " declined Mutual Cancel.")
        PvP:RefreshUI()
    end
end

-- ============================================================================
-- Shared Match Shell Builder (Used by All PvP Mode Views)
-- ============================================================================
function PvP:BuildMatchShell(parent, modeInfo)
    local root = CreateFrame("Frame", nil, parent)
    root:SetAllPoints()
    ns.StyleBox(root, COLORS.bgPanel, COLORS.border)

    local header = CreateFrame("Frame", nil, root)
    header:SetPoint("TOPLEFT", 1, -1)
    header:SetPoint("TOPRIGHT", -1, -1)
    header:SetHeight(50)
    ns.StyleBox(header, COLORS.bgMain, COLORS.border)

    local titleText = header:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    titleText:SetPoint("TOPLEFT", 12, -7)

    local seedText = header:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    seedText:SetPoint("BOTTOMLEFT", 12, 7)

    local pingText = header:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    pingText:SetPoint("TOPRIGHT", -12, -6)

    local forfeitBtn = ns.CreateCustomButton(header, 64, 21, "Forfeit", false)
    forfeitBtn.label:SetFontObject("GameFontHighlightSmall")
    forfeitBtn:SetPoint("BOTTOMRIGHT", -10, 5)
    forfeitBtn:SetScript("OnClick", function()
        local active = PvP:GetActiveMatch()
        if active and active.isMultiPlayer and PvP.ForfeitMPMatch then
            PvP:ForfeitMPMatch()
        else
            PvP:ForfeitMatch()
        end
    end)

    local leaveBtn = ns.CreateCustomButton(header, 92, 21, "Leave Room", false)
    leaveBtn.label:SetFontObject("GameFontHighlightSmall")
    leaveBtn:SetPoint("BOTTOMRIGHT", -10, 5)
    leaveBtn:SetScript("OnClick", function()
        if PvP.LeaveMPRoom then PvP:LeaveMPRoom() end
    end)
    leaveBtn:Hide()

    local cancelBtn = ns.CreateCustomButton(header, 88, 21, "Offer Cancel", false)
    cancelBtn.label:SetFontObject("GameFontHighlightSmall")
    cancelBtn:SetPoint("RIGHT", forfeitBtn, "LEFT", -6, 0)
    cancelBtn:SetScript("OnClick", function() PvP:RequestMutualCancel() end)

    local lobbyBtn = ns.CreateCustomButton(header, 108, 21, "Open PvP Lobby", true)
    lobbyBtn.label:SetFontObject("GameFontHighlightSmall")
    lobbyBtn:SetPoint("BOTTOMRIGHT", -10, 5)
    lobbyBtn:SetScript("OnClick", function()
        if ns.SelectPvPView then ns.SelectPvPView("LOBBY") end
    end)

    -- Mutual Cancel Offer Banner
    local drawBanner = CreateFrame("Frame", nil, root)
    drawBanner:SetPoint("TOPLEFT", header, "BOTTOMLEFT", 8, -4)
    drawBanner:SetPoint("TOPRIGHT", header, "BOTTOMRIGHT", -8, -4)
    drawBanner:SetHeight(28)
    ns.StyleBox(drawBanner, COLORS.goldDim, COLORS.gold)
    drawBanner:Hide()

    local drawLabel = drawBanner:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    drawLabel:SetPoint("LEFT", 10, 0)
    drawLabel:SetText("|cfff5c747Opponent offered Mutual Cancel & Refund.|r")

    local keepBtn = ns.CreateCustomButton(drawBanner, 84, 20, "Keep Playing", false)
    keepBtn.label:SetFontObject("GameFontHighlightSmall")
    keepBtn:SetPoint("RIGHT", -6, 0)
    keepBtn:SetScript("OnClick", function() PvP:RespondMutualCancel(false) end)

    local ackBtn = ns.CreateCustomButton(drawBanner, 92, 20, "Accept Cancel", true)
    ackBtn.label:SetFontObject("GameFontHighlightSmall")
    ackBtn:SetPoint("RIGHT", keepBtn, "LEFT", -6, 0)
    ackBtn:SetScript("OnClick", function() PvP:RespondMutualCancel(true) end)

    local body = CreateFrame("Frame", nil, root)
    body:SetPoint("TOPLEFT", header, "BOTTOMLEFT", 0, -2)
    body:SetPoint("BOTTOMRIGHT", -1, 1)

    local shell = {
        root   = root,
        header = header,
        body   = body,
    }

    function shell:Refresh()
        local m = PvP:GetActiveMatch()
        if m and m.modeId == modeInfo.id then
            if m.isMultiPlayer then
                local totalP = #(m.players or {})
                local aliveP = 0
                for _, p in ipairs(m.players or {}) do
                    if p.alive ~= false then aliveP = aliveP + 1 end
                end
                local potStr = string.format("|cffd8b4fePot: %.2f C|r", (m.wager or 0) * math.max(1, totalP))

                lobbyBtn:Hide()
                cancelBtn:Hide()
                drawBanner:Hide()
                body:SetPoint("TOPLEFT", header, "BOTTOMLEFT", 0, -2)

                if m.phase == "STAGING" then
                    titleText:SetText(string.format("|cff9d4edd%s|r  |cffffffffStaging (%d/%d)|r  |cff888899•|r  %s",
                        modeInfo.label, totalP, m.maxPlayers or 40, potStr))
                    local paramStr = FormatModeParamShort(m.modeId, m.startCap, m.mineCount)
                    local paramPart = (paramStr ~= "") and (paramStr .. "  •  ") or ""
                    seedText:SetText(string.format("|cff888899%s Room  •  %s%s|r",
                        tostring(m.channel or "GROUP"), paramPart,
                        m.isHost and "You are Host — click Start Match when ready." or "Waiting for Host to start match..."))
                    pingText:SetText(string.format("|cffd8b4fe%s|r", tostring(m.channel or "GROUP")))
                    forfeitBtn:Hide()
                    leaveBtn.label:SetText(m.isHost and "Cancel Room" or "Leave Room")
                    leaveBtn:Show()
                elseif m.phase == "HANDSHAKE_COMMIT" or m.phase == "HANDSHAKE_REVEAL" then
                    local cCount, rCount = 0, 0
                    for _, p in ipairs(m.players or {}) do
                        if p.commit then cCount = cCount + 1 end
                        if p.seed then rCount = rCount + 1 end
                    end
                    titleText:SetText(string.format("|cff9d4edd%s|r  |cffffffff%d Players|r  |cff888899•|r  %s",
                        modeInfo.label, totalP, potStr))
                    if m.phase == "HANDSHAKE_COMMIT" then
                        seedText:SetText(string.format("|cfff5c747Phase 1 Commit: %d/%d locked...|r", cCount, totalP))
                    else
                        seedText:SetText(string.format("|cfff5c747Phase 2 Reveal: %d/%d verified...|r", rCount, totalP))
                    end
                    pingText:SetText("|cff888899Syncing|r")
                    forfeitBtn:Hide()
                    leaveBtn:Hide()
                else
                    titleText:SetText(string.format("|cff9d4edd%s|r  |cffffffff%d/%d Alive|r  |cff888899•|r  %s",
                        modeInfo.label, aliveP, totalP, potStr))
                    seedText:SetText(string.format("|cff42d98fVerified Seed:|r |cffd8b4fe%s|r", m.verifiedHash or ""))
                    pingText:SetText(string.format("|cff42d98f%s Live|r", tostring(m.channel or "GROUP")))
                    if m.isSpectating then
                        forfeitBtn:Hide()
                        leaveBtn.label:SetText("Leave Match")
                        leaveBtn:Show()
                    else
                        leaveBtn:Hide()
                        forfeitBtn:Show()
                    end
                end
                return
            end

            local potStr = string.format("|cffd8b4fePot: %.2f C|r", (m.wager or 0) * 2)
            titleText:SetText(string.format("|cff9d4edd%s|r  |cffffffffvs %s|r  |cff888899•|r  %s", modeInfo.label, m.peerDisplay, potStr))

            if m.phase == "ACTIVE" then
                seedText:SetText(string.format("|cff42d98fVerified Seed:|r |cffd8b4fe%s|r", m.verifiedHash or ""))
                local age = math.max(0, math.floor(GetTime() - (m.lastPeerTime or GetTime())))
                if age <= 15 then
                    pingText:SetText("|cff42d98fPeer Live|r")
                else
                    pingText:SetText(string.format("|cfff5c747No Ping %ds/%ds|r", age, CFG.HEARTBEAT_TIMEOUT))
                end
            else
                seedText:SetText("|cfff5c747Commit-Reveal Handshake in progress...|r")
                pingText:SetText("|cff888899Syncing|r")
            end

            lobbyBtn:Hide()
            leaveBtn:Hide()
            forfeitBtn:Show()
            cancelBtn:Show()
            cancelBtn.label:SetText(m.outgoingDrawOffer and "Cancel Sent" or "Offer Cancel")
            ns.SetButtonEnabled(cancelBtn, m.phase == "ACTIVE" and not m.outgoingDrawOffer)

            if m.incomingDrawOffer then
                drawBanner:Show()
                body:SetPoint("TOPLEFT", header, "BOTTOMLEFT", 0, -34)
            else
                drawBanner:Hide()
                body:SetPoint("TOPLEFT", header, "BOTTOMLEFT", 0, -2)
            end
        else
            titleText:SetText(string.format("|cff9d4edd%s|r  |cff888899— No Active Match|r", modeInfo.label))
            local summary = (modeInfo.GetRulesSummary and modeInfo:GetRulesSummary())
                or modeInfo.rulesSummary
                or "Challenge a friend or post an open table in the PvP Lobby."
            seedText:SetText("|cff888899" .. summary .. "|r")
            pingText:SetText(modeInfo.isPlaceholder and "|cfff5c747Coming Soon|r" or "|cff888899Standby|r")
            forfeitBtn:Hide()
            leaveBtn:Hide()
            cancelBtn:Hide()
            drawBanner:Hide()
            lobbyBtn:Show()
            body:SetPoint("TOPLEFT", header, "BOTTOMLEFT", 0, -2)
        end
    end

    ui.shells[modeInfo.id] = shell
    shell:Refresh()
    return shell
end

-- ============================================================================
-- PvP Lobby Builder (796x340) & UI Refresh
-- ============================================================================
local function SelectLobbyMode(modeId)
    state.selectedMode = modeId
    PvP:RefreshUI()
    if ns.RefreshRulesPopoverIfShown then
        ns.RefreshRulesPopoverIfShown()
    end
end

local function SelectOpenChannel(chan)
    state.openChannel = chan
    PvP:RefreshUI()
end

local function SelectLobbyTab(tab)
    state.lobbyTab = (tab == "OPEN") and "OPEN" or "DIRECT"
    PvP:RefreshUI()
end

local function MatchCapPreset(val)
    local n = tonumber(val)
    if n == 100 or n == 1000 or n == 10000 or n == 100000 then
        return n
    end
    return "CUSTOM"
end

local function MatchMinePreset(val)
    local n = tonumber(val)
    if n == 3 or n == 4 or n == 6 or n == 8 then
        return n
    end
    return "CUSTOM"
end

function PvP:RefreshUI()
    for _, shell in pairs(ui.shells) do
        shell:Refresh()
    end
    for _, info in ipairs(ns.PvPOrder) do
        local mod = ns.PvPModes[info.id]
        if mod and mod.Refresh then mod:Refresh() end
    end
    if ns.RefreshRulesPopoverIfShown then ns.RefreshRulesPopoverIfShown() end

    if not ui.lobby or not ui.lobby:IsShown() then return end

    -- Personal PvP Stats
    local stats = (ns.db and ns.db.pvpStats) or { wins = 0, losses = 0, draws = 0, netProfit = 0, streak = 0 }
    local net = stats.netProfit or 0
    local netCol = (net >= 0) and "|cff42d98f+" or "|cffe63946"
    ui.statsText:SetText(string.format("|cff888899Record:|r |cffffffff%dW-%dL-%dD|r  %s%.2f C|r  |cff888899Streak:%d|r",
        stats.wins or 0, stats.losses or 0, stats.draws or 0, netCol, net, stats.streak or 0))

    -- Mode Dropdown Sync
    if ui.modeDropdown and ui.modeDropdown:GetValue() ~= state.selectedMode then
        ui.modeDropdown:SetValue(state.selectedMode, true)
    end

    -- Wager & Optional Start Cap / Mine Count Controls vs Coming Soon Placeholder Lock
    local selMod = GetModeInfo(state.selectedMode)
    local isComingSoon = selMod and selMod.isPlaceholder
    local showCap = selMod and selMod.supportsStartCap and not isComingSoon
    local showMine = selMod and selMod.supportsMineCount and not isComingSoon
    local isMPMode = selMod and selMod.supportsMultiPlayer and not isComingSoon

    if ui.capRow then
        ui.capRow:SetShown(showCap and true or false)
    end
    if ui.mineRow then
        ui.mineRow:SetShown(showMine and true or false)
    end

    if ui.matchSection then
        ui.matchSection:ClearAllPoints()
        if showCap and ui.capRow then
            ui.matchSection:SetPoint("TOPLEFT", ui.capRow, "BOTTOMLEFT", 0, -10)
        elseif showMine and ui.mineRow then
            ui.matchSection:SetPoint("TOPLEFT", ui.mineRow, "BOTTOMLEFT", 0, -10)
        else
            ui.matchSection:SetPoint("TOPLEFT", ui.wagerInput, "BOTTOMLEFT", 0, -14)
        end
    end

    if isComingSoon then
        ui.wagerTitle:SetText("|cfff5c747Coming Soon — Full Escrow Ready at Launch|r")
        ui.wagerInput:EnableMouse(false)
        ui.wagerInput:SetAlpha(0.5)
        ns.SetButtonEnabled(ui.wagerHalf, false)
        ns.SetButtonEnabled(ui.wager2x, false)
        ns.SetButtonEnabled(ui.wagerMax, false)
    else
        ui.wagerTitle:SetText("|cff888899Wager (Credits):|r")
        ui.wagerInput:EnableMouse(true)
        ui.wagerInput:SetAlpha(1.0)
        ns.SetButtonEnabled(ui.wagerHalf, true)
        ns.SetButtonEnabled(ui.wager2x, true)
        ns.SetButtonEnabled(ui.wagerMax, true)
    end

    -- Channel Dropdown Sync
    if ui.chanDropdown and ui.chanDropdown:GetValue() ~= state.openChannel then
        ui.chanDropdown:SetValue(state.openChannel, true)
    end

    local busy = self:IsBusy()
    local inMPRoom = self:IsInMPRoom()
    local mpRoom = self.GetActiveMPRoom and self:GetActiveMPRoom() or nil

    if state.hostedOffer or (mpRoom and mpRoom.isHost) then
        state.lobbyTab = "OPEN"
    end

    local isDirectTab = (state.lobbyTab ~= "OPEN")
    if ui.tabDirectBtn and ui.tabOpenBtn then
        ui.tabDirectBtn.isPrimary = isDirectTab
        ui.tabDirectBtn.customCol = isDirectTab and COLORS.purpleBtn or COLORS.bgInput
        ns.StyleBox(ui.tabDirectBtn, ui.tabDirectBtn.customCol, isDirectTab and COLORS.purpleBright or COLORS.border)

        ui.tabOpenBtn.isPrimary = not isDirectTab
        ui.tabOpenBtn.customCol = (not isDirectTab) and COLORS.purpleBtn or COLORS.bgInput
        ns.StyleBox(ui.tabOpenBtn, ui.tabOpenBtn.customCol, (not isDirectTab) and COLORS.purpleBright or COLORS.border)
    end
    if ui.directPane then ui.directPane:SetShown(isDirectTab) end
    if ui.openPane then ui.openPane:SetShown(not isDirectTab) end

    if ui.openModeHint then
        if isComingSoon then
            ui.openModeHint:SetText("|cfff5c747Mode coming soon — hosting locked.|r")
        elseif isMPMode then
            ui.openModeHint:SetText("|cff888899Hosts a 2-40P elimination room on channel.|r")
        else
            ui.openModeHint:SetText("|cff888899Broadcasts a 1v1 open table invite.|r")
        end
    end

    ns.SetButtonEnabled(ui.chalBtn, not busy and not inMPRoom and not state.outgoing and not isComingSoon)
    if state.hostedOffer then
        ui.postBtn.label:SetText("Cancel Open Table")
        ui.postBtn.isPrimary = false
        ui.postBtn.customCol = COLORS.crashRedDim
        ns.StyleBox(ui.postBtn, COLORS.crashRedDim, COLORS.crashRed)
        ns.SetButtonEnabled(ui.postBtn, true)
    elseif mpRoom and mpRoom.isHost then
        ui.postBtn.label:SetText("Open Staging Room")
        ui.postBtn.isPrimary = true
        ui.postBtn.customCol = COLORS.purpleBtn
        ns.StyleBox(ui.postBtn, COLORS.purpleBtn, COLORS.purpleBright)
        ns.SetButtonEnabled(ui.postBtn, true)
    else
        ui.postBtn.label:SetText(isMPMode and "Host Multi-Player Table" or "Post Open Table")
        ui.postBtn.isPrimary = true
        ui.postBtn.customCol = COLORS.purpleBtn
        ns.StyleBox(ui.postBtn, COLORS.purpleBtn, COLORS.purpleBright)
        ns.SetButtonEnabled(ui.postBtn, not busy and not inMPRoom and not isComingSoon)
    end

    -- Incoming Direct Challenges List (Top 3)
    local now = GetTime()
    local incList = {}
    for _, inv in pairs(state.incoming) do
        table.insert(incList, inv)
    end
    table.sort(incList, function(a, b) return a.expiresAt < b.expiresAt end)

    for i = 1, CFG.MAX_INCOMING do
        local row = ui.incomingRows[i]
        local inv = incList[i]
        if inv then
            local mod = GetModeInfo(inv.modeId)
            local rem = math.max(0, math.ceil(inv.expiresAt - now))
            row.matchId = inv.matchId
            row.left:SetText(string.format("|cffffffff%s|r  |cff9d4edd[%s]|r", inv.peerDisplay, mod and mod.tag or inv.modeId))
            row.mid:SetText(string.format("%s  |cff888899(%ds)|r", FormatWagerText(inv.wager), rem))
            ns.SetButtonEnabled(row.acceptBtn, not busy)
            row:Show()
        else
            row.matchId = nil
            row:Hide()
        end
    end
    if ui.incEmpty then
        ui.incEmpty:SetShown(#incList == 0)
    end

    -- Open Tables List (Top 5: 1v1 + Multi-Player Rooms)
    local openList = {}
    for _, tbl in pairs(state.openTables) do
        table.insert(openList, {
            isMP        = false,
            id          = tbl.offerId,
            modeId      = tbl.modeId,
            wager       = tbl.wager,
            channel     = tbl.channel,
            hostDisplay = tbl.hostDisplay,
            expiresAt   = tbl.expiresAt,
        })
    end
    if self.GetOpenMPRooms then
        for _, rm in ipairs(self:GetOpenMPRooms()) do
            table.insert(openList, {
                isMP        = true,
                id          = rm.roomId,
                modeId      = rm.modeId,
                wager       = rm.wager,
                channel     = rm.channel,
                hostDisplay = rm.hostDisplay,
                playerCount = rm.playerCount or 1,
                maxPlayers  = rm.maxPlayers or 40,
                startCap    = rm.startCap or 10000,
                mineCount   = rm.mineCount or 4,
                expiresAt   = rm.expiresAt,
            })
        end
    end
    table.sort(openList, function(a, b) return a.expiresAt > b.expiresAt end)

    for i = 1, CFG.MAX_OPEN_TABLES do
        local row = ui.openRows[i]
        local tbl = openList[i]
        if tbl then
            local mod = GetModeInfo(tbl.modeId)
            local chTag = (tbl.channel == "GUILD") and "G" or ((tbl.channel == "RAID") and "R" or "P")
            row.offerId = tbl.id
            row.isMP = tbl.isMP
            if tbl.isMP then
                local paramTag = ""
                if mod and mod.supportsMineCount then
                    paramTag = "·" .. string.format("%dM", SanitizeMineCount(tbl.mineCount))
                elseif mod and mod.supportsStartCap then
                    paramTag = "·" .. FormatCapShort(tbl.startCap)
                end
                row.left:SetText(string.format("|cff9d4edd[%s]|r |cffffffff%s|r  |cffd8b4fe%s|r |cff888899(%d/%d%s)|r",
                    chTag, tbl.hostDisplay, mod and mod.tag or tbl.modeId,
                    tbl.playerCount, tbl.maxPlayers, paramTag))
            else
                row.left:SetText(string.format("|cff9d4edd[%s]|r |cffffffff%s|r  |cffd8b4fe%s|r",
                    chTag, tbl.hostDisplay, mod and mod.label or tbl.modeId))
            end
            row.mid:SetText(FormatWagerText(tbl.wager))
            ns.SetButtonEnabled(row.joinBtn, not busy and not inMPRoom and not state.outgoing)
            row:Show()
        else
            row.offerId = nil
            row.isMP = false
            row:Hide()
        end
    end
    if ui.openEmpty then
        ui.openEmpty:SetShown(#openList == 0)
    end

    -- Bottom Status Strip
    if state.match then
        local mod = GetModeInfo(state.match.modeId)
        ui.statusText:SetText(string.format("|cff42d98fActive Match:|r %s vs %s (%s)",
            mod and mod.label or state.match.modeId, state.match.peerDisplay, state.match.phase))
        ui.statusActBtn.label:SetText("Open Match")
        ui.statusActBtn:Show()
    elseif mpRoom then
        local mod = GetModeInfo(mpRoom.modeId)
        local pCount = #(mpRoom.players or {})
        local roleWord = mpRoom.isHost and "Hosting" or (mpRoom.isSpectating and "Spectating" or "Joined")
        ui.statusText:SetText(string.format("|cff42d98f%s:|r %s (%d/%d · %s)",
            roleWord, mod and mod.label or mpRoom.modeId, pCount, mpRoom.maxPlayers or 40, mpRoom.phase))
        ui.statusActBtn.label:SetText("Open Room")
        ui.statusActBtn:Show()
    elseif state.outgoing then
        local rem = math.max(0, math.ceil(state.outgoing.expiresAt - now))
        ui.statusText:SetText(string.format("|cfff5c747Waiting on %s (%ds)...|r", state.outgoing.peerDisplay, rem))
        ui.statusActBtn.label:SetText("Cancel")
        ui.statusActBtn:Show()
    elseif state.hostedOffer then
        local mod = GetModeInfo(state.hostedOffer.modeId)
        ui.statusText:SetText(string.format("|cffd8b4feHosting Open Table:|r %s on %s", mod and mod.label or state.hostedOffer.modeId, state.hostedOffer.channel))
        ui.statusActBtn:Hide()
    else
        ui.statusText:SetText("|cff888899Ready — challenge a player or join an open table.|r")
        ui.statusActBtn:Hide()
    end
end

function PvP:BuildLobby(parent)
    if ui.lobby then return ui.lobby end

    local lobby = CreateFrame("Frame", nil, parent)
    lobby:SetAllPoints()
    lobby:Hide()
    ui.lobby = lobby

    -- Left Control Panel (256x340)
    local left = CreateFrame("Frame", nil, lobby)
    left:SetPoint("TOPLEFT", 0, 0)
    left:SetSize(256, 340)
    ns.StyleBox(left, COLORS.bgPanel, COLORS.border)

    local modeLbl = left:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    modeLbl:SetPoint("TOPLEFT", 10, -10)
    modeLbl:SetText("|cff888899Game Mode:|r")

    state.selectedMode = nil
    for _, info in ipairs(ns.PvPOrder) do
        if not info.isPlaceholder then
            state.selectedMode = info.id
            break
        end
    end
    if not state.selectedMode and ns.PvPOrder[1] then
        state.selectedMode = ns.PvPOrder[1].id
    end

    local modeOpts = {}
    for _, info in ipairs(ns.PvPOrder) do
        local suffix = info.isPlaceholder and " (Soon)" or (info.supportsMultiPlayer and " (1v1 / 2-40P)" or " (1v1)")
        table.insert(modeOpts, {
            value    = info.id,
            label    = info.label .. suffix,
            disabled = false,
        })
    end
    ui.modeDropdown = ns.CreateDropdown(left, 236, 24, {
        onChange = function(val)
            SelectLobbyMode(val)
        end,
    })
    ui.modeDropdown:SetPoint("TOPLEFT", 10, -24)
    ui.modeDropdown:SetOptions(modeOpts)
    ui.modeDropdown:SetValue(state.selectedMode, true)

    ui.wagerTitle = left:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    ui.wagerTitle:SetPoint("TOPLEFT", 10, -56)

    ui.wagerInput = ns.CreateEditBox(left, 106, 24, "10.00")
    ui.wagerInput:SetPoint("TOPLEFT", 10, -70)

    local function ScaleWager(mult, isMax)
        local credits = ns.db and ns.db.credits or 0
        if isMax then
            ui.wagerInput:SetText(string.format("%.2f", credits))
            return
        end
        local cur = tonumber(ui.wagerInput:GetText()) or 10
        local nxt = math.max(0.01, math.min(credits, math.floor(cur * mult * 100 + 0.5) / 100))
        ui.wagerInput:SetText(string.format("%.2f", nxt))
    end

    ui.wagerHalf = ns.CreateCustomButton(left, 38, 24, "1/2", false)
    ui.wagerHalf.label:SetFontObject("GameFontHighlightSmall")
    ui.wagerHalf:SetPoint("LEFT", ui.wagerInput, "RIGHT", 4, 0)
    ui.wagerHalf:SetScript("OnClick", function() ScaleWager(0.5, false) end)

    ui.wager2x = ns.CreateCustomButton(left, 38, 24, "2x", false)
    ui.wager2x.label:SetFontObject("GameFontHighlightSmall")
    ui.wager2x:SetPoint("LEFT", ui.wagerHalf, "RIGHT", 4, 0)
    ui.wager2x:SetScript("OnClick", function() ScaleWager(2.0, false) end)

    ui.wagerMax = ns.CreateCustomButton(left, 44, 24, "Max", false)
    ui.wagerMax.label:SetFontObject("GameFontHighlightSmall")
    ui.wagerMax:SetPoint("LEFT", ui.wager2x, "RIGHT", 4, 0)
    ui.wagerMax:SetScript("OnClick", function() ScaleWager(1.0, true) end)

    local capRow = CreateFrame("Frame", nil, left)
    capRow:SetPoint("TOPLEFT", 10, -102)
    capRow:SetSize(236, 40)
    capRow:Hide()
    ui.capRow = capRow

    local capLbl = capRow:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    capLbl:SetPoint("TOPLEFT", 0, 0)
    capLbl:SetText("|cff888899Start Cap:|r")

    ui.capDropdown = ns.CreateDropdown(capRow, 126, 24, {
        onChange = function(val)
            if val == "CUSTOM" then
                if ui.capInput then ui.capInput:SetFocus() end
                return
            end
            state.startCap = SanitizeStartCap(val)
            if ui.capInput then
                ui.capInput:SetText(tostring(state.startCap))
            end
        end,
    })
    ui.capDropdown:SetPoint("TOPLEFT", 0, -14)
    ui.capDropdown:SetOptions({
        { value = 100,      label = "100" },
        { value = 1000,     label = "1,000" },
        { value = 10000,    label = "10,000" },
        { value = 100000,   label = "100,000" },
        { value = "CUSTOM", label = "Custom" },
    })
    ui.capDropdown:SetValue(MatchCapPreset(state.startCap), true)

    ui.capInput = ns.CreateEditBox(capRow, 104, 24, tostring(state.startCap))
    ui.capInput:SetPoint("LEFT", ui.capDropdown, "RIGHT", 6, 0)
    ui.capInput:SetScript("OnTextChanged", function(self, userInput)
        if not userInput then return end
        local n = tonumber(self:GetText())
        if n and n >= 2 then
            state.startCap = SanitizeStartCap(n)
            if ui.capDropdown then
                ui.capDropdown:SetValue(MatchCapPreset(state.startCap), true)
            end
        elseif ui.capDropdown then
            ui.capDropdown:SetValue("CUSTOM", true)
        end
    end)

    local mineRow = CreateFrame("Frame", nil, left)
    mineRow:SetPoint("TOPLEFT", 10, -102)
    mineRow:SetSize(236, 40)
    mineRow:Hide()
    ui.mineRow = mineRow

    local mineLbl = mineRow:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    mineLbl:SetPoint("TOPLEFT", 0, 0)
    mineLbl:SetText("|cff888899Mines (4x4 Grid):|r")

    ui.mineDropdown = ns.CreateDropdown(mineRow, 126, 24, {
        onChange = function(val)
            if val == "CUSTOM" then
                if ui.mineInput then ui.mineInput:SetFocus() end
                return
            end
            state.mineCount = SanitizeMineCount(val)
            if ui.mineInput then
                ui.mineInput:SetText(tostring(state.mineCount))
            end
        end,
    })
    ui.mineDropdown:SetPoint("TOPLEFT", 0, -14)
    ui.mineDropdown:SetOptions({
        { value = 3,        label = "3 (19%)" },
        { value = 4,        label = "4 (25%)" },
        { value = 6,        label = "6 (38%)" },
        { value = 8,        label = "8 (50%)" },
        { value = "CUSTOM", label = "Custom" },
    })
    ui.mineDropdown:SetValue(MatchMinePreset(state.mineCount), true)

    ui.mineInput = ns.CreateEditBox(mineRow, 104, 24, tostring(state.mineCount))
    ui.mineInput:SetPoint("LEFT", ui.mineDropdown, "RIGHT", 6, 0)
    ui.mineInput:SetScript("OnTextChanged", function(self, userInput)
        if not userInput then return end
        local n = tonumber(self:GetText())
        if n and n >= 1 then
            state.mineCount = SanitizeMineCount(n)
            if ui.mineDropdown then
                ui.mineDropdown:SetValue(MatchMinePreset(state.mineCount), true)
            end
        elseif ui.mineDropdown then
            ui.mineDropdown:SetValue("CUSTOM", true)
        end
    end)

    -- Segmented Match Hosting Section (Direct 1v1 | Open Table)
    local matchSection = CreateFrame("Frame", nil, left)
    matchSection:SetPoint("TOPLEFT", ui.wagerInput, "BOTTOMLEFT", 0, -14)
    matchSection:SetSize(236, 140)
    ui.matchSection = matchSection

    ui.tabDirectBtn = ns.CreateCustomButton(matchSection, 116, 24, "Direct 1v1", true)
    ui.tabDirectBtn.label:SetFontObject("GameFontHighlightSmall")
    ui.tabDirectBtn:SetPoint("TOPLEFT", 0, 0)
    ui.tabDirectBtn:SetScript("OnClick", function() SelectLobbyTab("DIRECT") end)

    ui.tabOpenBtn = ns.CreateCustomButton(matchSection, 116, 24, "Open Table", false)
    ui.tabOpenBtn.label:SetFontObject("GameFontHighlightSmall")
    ui.tabOpenBtn:SetPoint("TOPRIGHT", 0, 0)
    ui.tabOpenBtn:SetScript("OnClick", function() SelectLobbyTab("OPEN") end)

    local directPane = CreateFrame("Frame", nil, matchSection)
    directPane:SetPoint("TOPLEFT", 0, -32)
    directPane:SetPoint("BOTTOMRIGHT", 0, 0)
    ui.directPane = directPane

    local oppLbl = directPane:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    oppLbl:SetPoint("TOPLEFT", 0, 0)
    oppLbl:SetText("|cff888899Opponent (Whisper):|r")

    ui.oppInput = ns.CreateEditBox(directPane, 166, 24, "")
    ui.oppInput:SetPoint("TOPLEFT", 0, -14)

    local targetBtn = ns.CreateCustomButton(directPane, 66, 24, "Target", false)
    targetBtn.label:SetFontObject("GameFontHighlightSmall")
    targetBtn:SetPoint("LEFT", ui.oppInput, "RIGHT", 4, 0)
    targetBtn:SetScript("OnClick", function()
        if UnitExists("target") and UnitIsPlayer("target") then
            local name, realm = UnitName("target")
            if name and not (ns.IsSelfSender and ns.IsSelfSender(name)) then
                local full = (realm and realm ~= "") and (name .. "-" .. realm) or name
                ui.oppInput:SetText(full)
                return
            end
        end
        DEFAULT_CHAT_FRAME:AddMessage("|cffe63946[VoidCasino PvP]|r Select another player as your target first.")
    end)

    ui.chalBtn = ns.CreateCustomButton(directPane, 236, 28, "Send 1v1 Challenge", true)
    ui.chalBtn.label:SetFontObject("GameFontHighlightSmall")
    ui.chalBtn:SetPoint("TOPLEFT", 0, -48)
    ui.chalBtn:SetScript("OnClick", function()
        local capVal = ui.capInput and ui.capInput:GetText() or state.startCap
        local mineVal = ui.mineInput and ui.mineInput:GetText() or state.mineCount
        PvP:SendDirectChallenge(ui.oppInput:GetText(), state.selectedMode, ui.wagerInput:GetText(), capVal, mineVal)
    end)

    local openPane = CreateFrame("Frame", nil, matchSection)
    openPane:SetPoint("TOPLEFT", 0, -32)
    openPane:SetPoint("BOTTOMRIGHT", 0, 0)
    openPane:Hide()
    ui.openPane = openPane

    local openLbl = openPane:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    openLbl:SetPoint("TOPLEFT", 0, 0)
    openLbl:SetText("|cff888899Broadcast Channel:|r")

    ui.chanDropdown = ns.CreateDropdown(openPane, 236, 24, {
        onChange = function(val)
            SelectOpenChannel(val)
        end,
    })
    ui.chanDropdown:SetPoint("TOPLEFT", 0, -14)
    ui.chanDropdown:SetOptions({
        { value = "GUILD", label = "Guild" },
        { value = "PARTY", label = "Party" },
        { value = "RAID",  label = "Raid" },
    })
    ui.chanDropdown:SetValue(state.openChannel, true)

    ui.openModeHint = openPane:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    ui.openModeHint:SetPoint("TOPLEFT", 0, -44)

    ui.postBtn = ns.CreateCustomButton(openPane, 236, 28, "Post Open Table", true)
    ui.postBtn.label:SetFontObject("GameFontHighlightSmall")
    ui.postBtn:SetPoint("TOPLEFT", 0, -64)
    ui.postBtn:SetScript("OnClick", function()
        local selMod = GetModeInfo(state.selectedMode)
        local mpRoom = PvP.GetActiveMPRoom and PvP:GetActiveMPRoom() or nil
        if mpRoom and mpRoom.isHost then
            if ns.SelectPvPView then ns.SelectPvPView(mpRoom.modeId) end
            return
        end
        if selMod and selMod.supportsMultiPlayer and PvP.HostMPRoom then
            local paramVal = selMod.supportsMineCount
                and (ui.mineInput and ui.mineInput:GetText() or state.mineCount)
                or (ui.capInput and ui.capInput:GetText() or state.startCap)
            PvP:HostMPRoom(state.openChannel, state.selectedMode, ui.wagerInput:GetText(), paramVal)
        else
            PvP:PostOpenTable(state.openChannel, state.selectedMode, ui.wagerInput:GetText())
        end
    end)

    -- Right Browser Panel (530x340)
    local right = CreateFrame("Frame", nil, lobby)
    right:SetPoint("TOPLEFT", left, "TOPRIGHT", 10, 0)
    right:SetPoint("BOTTOMRIGHT", 0, 0)
    ns.StyleBox(right, COLORS.bgPanel, COLORS.border)

    local incTitle = right:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    incTitle:SetPoint("TOPLEFT", 12, -10)
    incTitle:SetText("|cff9d4eddIncoming Direct Challenges|r")

    ui.statsText = right:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    ui.statsText:SetPoint("TOPRIGHT", -12, -10)

    ui.incEmpty = right:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    ui.incEmpty:SetPoint("TOP", 0, -76)
    ui.incEmpty:SetText("|cff555566No pending direct challenges.|r")

    for i = 1, CFG.MAX_INCOMING do
        local row = CreateFrame("Frame", nil, right)
        row:SetPoint("TOPLEFT", 10, -28 - (i - 1) * 38)
        row:SetPoint("TOPRIGHT", -10, -28 - (i - 1) * 38)
        row:SetHeight(34)
        ns.StyleBox(row, COLORS.bgInput, COLORS.border)

        row.left = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        row.left:SetPoint("LEFT", 8, 0)

        row.mid = row:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
        row.mid:SetPoint("CENTER", -18, 0)

        row.declineBtn = ns.CreateCustomButton(row, 58, 22, "Decline", false)
        row.declineBtn.label:SetFontObject("GameFontHighlightSmall")
        row.declineBtn:SetPoint("RIGHT", -6, 0)
        row.declineBtn:SetScript("OnClick", function()
            if row.matchId then PvP:DeclineIncoming(row.matchId) end
        end)

        row.acceptBtn = ns.CreateCustomButton(row, 58, 22, "Accept", true)
        row.acceptBtn.label:SetFontObject("GameFontHighlightSmall")
        row.acceptBtn:SetPoint("RIGHT", row.declineBtn, "LEFT", -4, 0)
        row.acceptBtn:SetScript("OnClick", function()
            if row.matchId then PvP:AcceptIncoming(row.matchId) end
        end)

        row:Hide()
        ui.incomingRows[i] = row
    end

    local openTitle = right:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    openTitle:SetPoint("TOPLEFT", 12, -148)
    openTitle:SetText("|cff9d4eddOpen Tables (Guild / Party / Raid)|r")

    ui.openEmpty = right:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    ui.openEmpty:SetPoint("TOP", 0, -220)
    ui.openEmpty:SetText("|cff555566No open tables in Guild, Party, or Raid.|r")

    for i = 1, CFG.MAX_OPEN_TABLES do
        local row = CreateFrame("Frame", nil, right)
        row:SetPoint("TOPLEFT", 10, -166 - (i - 1) * 28)
        row:SetPoint("TOPRIGHT", -10, -166 - (i - 1) * 28)
        row:SetHeight(25)
        ns.StyleBox(row, COLORS.bgInput, COLORS.border)

        row.left = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        row.left:SetPoint("LEFT", 8, 0)

        row.mid = row:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
        row.mid:SetPoint("RIGHT", -68, 0)

        row.joinBtn = ns.CreateCustomButton(row, 52, 19, "Join", true)
        row.joinBtn.label:SetFontObject("GameFontHighlightSmall")
        row.joinBtn:SetPoint("RIGHT", -5, 0)
        row.joinBtn:SetScript("OnClick", function()
            if not row.offerId then return end
            if row.isMP and PvP.JoinMPRoom then
                PvP:JoinMPRoom(row.offerId)
            else
                PvP:JoinOpenTable(row.offerId)
            end
        end)

        row:Hide()
        ui.openRows[i] = row
    end

    local statusBar = CreateFrame("Frame", nil, right)
    statusBar:SetPoint("BOTTOMLEFT", 10, 8)
    statusBar:SetPoint("BOTTOMRIGHT", -10, 8)
    statusBar:SetHeight(26)
    ns.StyleBox(statusBar, COLORS.bgInput, COLORS.border)

    ui.statusText = statusBar:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    ui.statusText:SetPoint("LEFT", 10, 0)

    ui.statusActBtn = ns.CreateCustomButton(statusBar, 82, 20, "Cancel", false)
    ui.statusActBtn.label:SetFontObject("GameFontHighlightSmall")
    ui.statusActBtn:SetPoint("RIGHT", -5, 0)
    ui.statusActBtn:SetScript("OnClick", function()
        if state.match then
            if ns.SelectPvPView then ns.SelectPvPView(state.match.modeId) end
        elseif PvP.GetActiveMPRoom and PvP:GetActiveMPRoom() then
            local rm = PvP:GetActiveMPRoom()
            if ns.SelectPvPView then ns.SelectPvPView(rm.modeId) end
        elseif state.outgoing then
            PvP:CancelOutgoing()
        end
    end)

function PvP:GetSelectedMode()
    return state.selectedMode
end

function PvP:GetLobbyRules()
    local maxP = (self.MP_CFG and self.MP_CFG.MAX_PLAYERS) or 40
    local selId = state.selectedMode or "CRAPS"
    local mod = GetModeInfo(selId)

    local extra = nil
    if mod then
        local modRules = mod.GetRules and mod:GetRules() or nil
        local summary = (mod.GetRulesSummary and mod:GetRulesSummary())
            or mod.rulesSummary
            or (modRules and modRules.subtitle)
            or "Select mode to play."
        local previewRows = {}
        if modRules and modRules.rules then
            for i = 1, math.min(3, #modRules.rules) do
                table.insert(previewRows, modRules.rules[i])
            end
        end
        extra = {
            header = "SELECTED MODE — " .. string.upper(mod.label or selId),
            lines  = { summary },
            rules  = previewRows,
        }
    end

    return {
        title        = "PVP ARENA LOBBY",
        subtitle     = string.format("Direct 1v1 & Open Tables (2–%dP)", maxP),
        howTo        = {
            "Choose a mode and wager, then send a Direct 1v1 whisper or host an Open Table.",
            "Guild, Party, and Raid tables support 2P duels or multi-player rooms (where enabled).",
            "Set wager to 0 C for Safe Test Mode (no bankroll, stats, or leaderboard impact).",
        },
        rules        = {
            { label = "Escrow & Payout",  value = "Full wager locked on start; winner takes pot" },
            { label = "Invite / Open TTL", value = string.format("%ds Direct • %ds Open Table", CFG.CHALLENGE_TTL, CFG.OPEN_TABLE_TTL) },
            { label = "Fairness RNG",     value = "Commit-Reveal shared deterministic seed" },
            { label = "Disconnect Guard", value = string.format("%ds heartbeat timeout + mutual Cancel", CFG.HEARTBEAT_TIMEOUT) },
        },
        extraSection = extra,
    }
end

    lobby:SetScript("OnShow", function() PvP:RefreshUI() end)
    self:RefreshUI()
    return lobby
end

-- ============================================================================
-- Initialization & 0.5s Maintenance Ticker
-- ============================================================================
function PvP:OnGroupRosterUpdate()
    if state.hostedOffer and not Net.CanSend(state.hostedOffer.channel) then
        state.hostedOffer = nil
        self:RefreshUI()
    end
    if self.OnMPGroupRosterUpdate then
        self:OnMPGroupRosterUpdate()
    end
end

function PvP:Init()
    if state.initialized then return end
    state.initialized = true

    Net.RegisterHandler("PVP", HandlePvPPacket)

    local ticker = CreateFrame("Frame", "VoidCasinoPvPFrame", UIParent)
    ticker:SetScript("OnUpdate", function(self, elapsed)
        state.tickAccum = state.tickAccum + elapsed
        if state.tickAccum < CFG.TICK_CADENCE then return end
        state.tickAccum = 0

        local now = GetTime()
        local changed = false

        -- Expire incoming challenges
        for id, inv in pairs(state.incoming) do
            if now >= inv.expiresAt then
                state.incoming[id] = nil
                changed = true
            end
        end
        if changed and ns.UpdatePvPBadge then
            ns.UpdatePvPBadge(PvP:GetIncomingCount())
        end

        -- Expire outgoing challenge
        if state.outgoing and now >= state.outgoing.expiresAt then
            DEFAULT_CHAT_FRAME:AddMessage("|cff888899[VoidCasino PvP]|r Challenge to " .. state.outgoing.peerDisplay .. " expired.")
            state.outgoing = nil
            changed = true
        end

        -- Expire remote open tables
        for id, tbl in pairs(state.openTables) do
            if now >= tbl.expiresAt then
                state.openTables[id] = nil
                changed = true
            end
        end

        -- Rebroadcast or expire local open table
        if state.hostedOffer then
            local host = state.hostedOffer
            if now >= host.expiresAt then
                PvP:CancelOpenTable()
                changed = true
            elseif (now - host.lastBroadcast) >= CFG.OPEN_REBROADCAST_INTERVAL then
                host.lastBroadcast = now
                local wagerCents = math.floor(host.wager * 100 + 0.5)
                local myDisplay = Net.SanitizeToken(ns.GetMyFormattedName())
                Net.SendImmediate(host.channel, string.format("PVP:OPEN:%s:%s:%d:0:%s",
                    host.offerId, host.modeId, wagerCents, myDisplay))
            end
        end

        -- Active match handshake timeout & heartbeat
        local m = state.match
        if m then
            if m.phase == "HANDSHAKE_COMMIT" or m.phase == "HANDSHAKE_REVEAL" then
                if (now - m.phaseStartedAt) >= CFG.HANDSHAKE_TIMEOUT then
                    AbortMatch("Handshake timed out. Escrow refunded.", true)
                    return
                end
            elseif m.phase == "ACTIVE" then
                if (now - m.lastPingSent) >= CFG.HEARTBEAT_INTERVAL then
                    m.lastPingSent = now
                    Net.SendImmediate("WHISPER", "PVP:PING:" .. m.matchId, m.peerTarget)
                end
                if (now - m.lastPeerTime) >= CFG.HEARTBEAT_TIMEOUT then
                    PvP:ConcludeMatch(true, false, "Opponent Disconnected / Timeout")
                    return
                end
            end
        end

        if PvP.TickMP then
            if PvP:TickMP(now) then
                changed = true
            end
        end

        RefreshToast()
        local activeMPRoom = PvP.GetActiveMPRoom and PvP:GetActiveMPRoom() or nil
        if changed or (ui.lobby and ui.lobby:IsShown()) or m or activeMPRoom then
            PvP:RefreshUI()
        end
    end)
end
