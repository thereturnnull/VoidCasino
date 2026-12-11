-- ============================================================================
-- VoidCasino - PvP/MultiRoom.lua
-- Multi-Player PvP Staging Rooms (2-40 Players) & 2-Phase Commit-Reveal RNG
-- ============================================================================

local ADDON_NAME, ns = ...
local Net = ns.Net
local PvP = ns.PvP

local CFG = {
    MAX_PLAYERS      = 40,
    OPEN_TTL         = 60,
    OPEN_REBROADCAST = 20,
    JOIN_TIMEOUT     = 8,
    COMMIT_WINDOW    = 10,
    REVEAL_TIMEOUT   = 15,
    STAGING_HOST_TTL = 75,
}

PvP.MP_CFG = CFG

local mpState = {
    openRooms   = {}, -- [roomId] = { roomId, modeId, wager, startCap, channel, hostKey, hostDisplay, playerCount, maxPlayers, expiresAt, dismissed, notified }
    pendingJoin = nil, -- { roomId, modeId, channel, wager, startCap, hostKey, hostDisplay, expiresAt }
    room        = nil, -- Active staging or match room
}

-- ============================================================================
-- Deterministic Multi-Seed PRNG & Helpers
-- ============================================================================
local function CleanField(raw)
    local s = Net.SanitizeToken(tostring(raw or ""))
    return string.gsub(s, "[~]", "")
end

local function GetModeLabel(modeId)
    local mod = modeId and PvP.GetModeInfo and PvP.GetModeInfo(modeId)
    return (mod and mod.label) or "PvP"
end

local function SanitizeModeParam(modeId, rawVal)
    local mod = modeId and PvP.GetModeInfo and PvP.GetModeInfo(modeId)
    if mod and mod.supportsMineCount then
        return PvP.SanitizeMineCount(rawVal)
    end
    return PvP.SanitizeStartCap(rawVal)
end

local function GetRoomWireParam(room)
    local mod = room and PvP.GetModeInfo and PvP.GetModeInfo(room.modeId)
    if mod and mod.supportsMineCount then
        return room.mineCount or 4
    end
    return room.startCap or 10000
end

local function FormatRoomParamText(modeId, startCap, mineCount)
    local mod = modeId and PvP.GetModeInfo and PvP.GetModeInfo(modeId)
    if mod and mod.supportsMineCount then
        return string.format("%d Mines", PvP.SanitizeMineCount(mineCount))
    elseif mod and mod.supportsStartCap then
        return string.format("Cap %s", PvP.FormatCapShort(startCap))
    end
    return "Standard"
end

local function CreateSharedRNGMulti(seedsList, roomId)
    local sorted = {}
    for _, s in ipairs(seedsList) do
        table.insert(sorted, tostring(s))
    end
    table.sort(sorted)

    local rev = {}
    for i = #sorted, 1, -1 do
        table.insert(rev, sorted[i])
    end

    local joined = table.concat(sorted, "|")
    local revJoined = table.concat(rev, "|")
    local h1 = Net.HashString32(joined .. ":" .. tostring(roomId))
    local h2 = Net.HashString32(revJoined .. ":" .. tostring(roomId) .. ":VC")
    local hashHex = h1 .. h2

    local rngState = tonumber(h1, 16) or 1337
    if rngState <= 0 then rngState = 1337 end

    local rng = {}
    function rng:NextFloat()
        rngState = (rngState * 48271) % 2147483647
        if rngState == 0 then rngState = 987654321 end
        return (rngState - 1) / 2147483646
    end
    function rng:Roll(maxVal)
        local n = math.max(1, math.floor(tonumber(maxVal) or 100))
        local r = math.floor(self:NextFloat() * n) + 1
        if r < 1 then r = 1 end
        if r > n then r = n end
        return r
    end
    return rng, hashHex
end

local function RebuildPlayerMap(room)
    local map = {}
    for _, p in ipairs(room.players) do
        map[p.key] = p
    end
    room.playerByKey = map
end

local function RefundMPEscrow(room)
    if not room or (room.escrowLocked or 0) <= 0 then
        PvP.ClearEscrowRecord()
        return
    end
    ns.AddCredits(room.escrowLocked)
    room.escrowLocked = 0
    PvP.ClearEscrowRecord()
end

local function BroadcastMPOpen(room)
    if not room or not room.isHost or room.phase ~= "STAGING" then return end
    if not Net.CanSend(room.channel) then return end
    local wagerCents = math.floor((room.wager or 0) * 100 + 0.5)
    local hostDisp = CleanField(room.hostDisplay)
    local pkt = string.format("PVP:MP_OPEN:%s:%s:%d:%d:%d:%d:%s",
        room.roomId, room.modeId, wagerCents, GetRoomWireParam(room),
        #room.players, room.maxPlayers or CFG.MAX_PLAYERS, hostDisp)
    Net.SendImmediate(room.channel, pkt)
    room.lastOpenSent = GetTime()
end

local function BroadcastMPState(room)
    if not room or not room.isHost or room.phase ~= "STAGING" then return end
    if not Net.CanSend(room.channel) then return end
    local entries = {}
    for _, p in ipairs(room.players) do
        table.insert(entries, CleanField(p.key) .. "~" .. CleanField(p.display))
    end
    local chatFlag = room.chatAnnounce and 1 or 0
    local pkt = string.format("PVP:MP_STATE:%s:%d:%d:%s",
        room.roomId, GetRoomWireParam(room), chatFlag, table.concat(entries, "|"))
    Net.Enqueue(room.channel, pkt, nil, "MP_STATE_" .. room.roomId)
    BroadcastMPOpen(room)
end

local function AbortMPRoom(reasonText, refund, broadcastAbort)
    local room = mpState.room
    if not room then return end
    if broadcastAbort and room.isHost and Net.CanSend(room.channel) then
        Net.SendImmediate(room.channel, "PVP:MP_ABORT:" .. room.roomId .. ":" .. CleanField(reasonText or "ABORT"))
    end
    if refund then
        RefundMPEscrow(room)
    else
        PvP.ClearEscrowRecord()
    end
    local mod = PvP.GetModeInfo(room.modeId)
    mpState.room = nil
    if mod and mod.OnMatchEnd then
        mod:OnMatchEnd(room, { aborted = true, reason = reasonText })
    end
    DEFAULT_CHAT_FRAME:AddMessage("|cffe63946[VoidCasino PvP]|r " .. (reasonText or "Multi-player match aborted."))
    if ns.SetHashText then ns.SetHashText("PvP Match Ended") end
    if ns.RefreshHub then ns.RefreshHub() end
    PvP:RefreshUI()
end

local function NotifyMPOpenRoom(open)
    if not open or open.notified then return end
    open.notified = true

    if PvP:IsBusy() or PvP:IsInMPRoom() then
        open.dismissed = true
        return
    end

    local mod = PvP.GetModeInfo(open.modeId)
    local modeLabel = mod and mod.label or open.modeId
    local wagerStr = PvP.FormatWagerText(open.wager)
    local paramStr = FormatRoomParamText(open.modeId, open.startCap, open.mineCount)

    if open.channel == "GUILD" then
        -- Guild open tables stay quiet in the Lobby + one chat notice (no popup toast)
        open.dismissed = true
        DEFAULT_CHAT_FRAME:AddMessage(string.format(
            "|cff9d4edd[VoidCasino PvP]|r |cffffffff%s|r opened a Guild |cffd8b4fe%s|r table (%s, %s) — open |cffffffff/vcasino|r -> |cff9d4eddPvP|r to join.",
            open.hostDisplay, modeLabel, wagerStr, paramStr
        ))
        return
    end

    local notifyMode = ns.Settings and ns.Settings.GetPvPNotifyMode() or "TOAST"
    if ns.UpdatePvPBadge then
        ns.UpdatePvPBadge(PvP:GetIncomingCount())
    end
    if notifyMode == "TOAST" then
        if PvP.RefreshToast then PvP.RefreshToast() end
        if not (ns.IsHubShown and ns.IsHubShown()) then
            DEFAULT_CHAT_FRAME:AddMessage(string.format(
                "|cff9d4edd[VoidCasino PvP]|r |cffffffff%s|r opened a %s |cffd8b4fe%s|r table (%s, %s).",
                open.hostDisplay, open.channel, modeLabel, wagerStr, paramStr
            ))
        end
    else
        DEFAULT_CHAT_FRAME:AddMessage(string.format(
            "|cff9d4edd[VoidCasino PvP]|r |cffffffff%s|r opened a %s |cffd8b4fe%s|r table (%s, %s) — open |cffffffff/vcasino|r -> |cff9d4eddPvP|r to join.",
            open.hostDisplay, open.channel, modeLabel, wagerStr, paramStr
        ))
    end
end

-- ============================================================================
-- Public State Queries & Lobby Helpers
-- ============================================================================
function PvP:IsInMPRoom()
    return mpState.room ~= nil or mpState.pendingJoin ~= nil
end

function PvP:IsMPBusy()
    local room = mpState.room
    if not room then return false end
    if room.phase == "HANDSHAKE_COMMIT" or room.phase == "HANDSHAKE_REVEAL" then
        return true
    end
    if room.phase == "ACTIVE" and not room.isSpectating then
        return true
    end
    return false
end

function PvP:GetActiveMPRoom()
    return mpState.room
end

function PvP:GetOpenMPRooms()
    local list = {}
    for _, rm in pairs(mpState.openRooms) do
        table.insert(list, rm)
    end
    return list
end

function PvP:GetMPAlertRoom(roomId)
    if roomId then
        local rm = mpState.openRooms[roomId]
        if rm and not rm.dismissed and rm.channel ~= "GUILD" and Net.CanSend(rm.channel) then
            return rm
        end
        return nil
    end
    local best = nil
    for _, rm in pairs(mpState.openRooms) do
        if not rm.dismissed and rm.channel ~= "GUILD" and Net.CanSend(rm.channel) then
            if not best or rm.expiresAt > best.expiresAt then
                best = rm
            end
        end
    end
    return best
end

function PvP:GetMPAlertCount()
    local c = 0
    for _, rm in pairs(mpState.openRooms) do
        if not rm.dismissed and rm.channel ~= "GUILD" and Net.CanSend(rm.channel) then
            c = c + 1
        end
    end
    return c
end

function PvP:DismissMPToast(roomId)
    local rm = mpState.openRooms[roomId]
    if rm then
        rm.dismissed = true
    end
    if ns.UpdatePvPBadge then ns.UpdatePvPBadge(self:GetIncomingCount()) end
    if self.RefreshToast then self.RefreshToast() end
end

-- ============================================================================
-- Staging Room Creation, Joining & Configuration
-- ============================================================================
function PvP:HostMPRoom(channel, modeId, rawWager, rawParam)
    if self:IsBusy() or self:IsInMPRoom() then
        DEFAULT_CHAT_FRAME:AddMessage("|cffe63946[VoidCasino PvP]|r Finish or leave your current match/room first.")
        return
    end
    if not Net.CanSend(channel) then
        DEFAULT_CHAT_FRAME:AddMessage("|cffe63946[VoidCasino PvP]|r Not in a valid " .. tostring(channel) .. " to host a table.")
        return
    end

    local wager, err = PvP.ParseWagerForMode(modeId, rawWager)
    if err then
        DEFAULT_CHAT_FRAME:AddMessage("|cffe63946[VoidCasino PvP]|r " .. err)
        return
    end

    local mod = PvP.GetModeInfo(modeId)
    if not mod or not mod.supportsMultiPlayer then
        DEFAULT_CHAT_FRAME:AddMessage("|cffe63946[VoidCasino PvP]|r Selected mode does not support multi-player rooms.")
        return
    end

    local now = GetTime()
    local roomId = PvP.NextUniqueId("R")
    local myKey = PvP.CanonicalKey(UnitName("player") or "Player")
    local myDisp = ns.GetMyFormattedName()
    local startCap = mod.supportsMineCount and 10000 or PvP.SanitizeStartCap(rawParam)
    local mineCount = mod.supportsMineCount and PvP.SanitizeMineCount(rawParam) or 4

    local room = {
        roomId        = roomId,
        matchId       = roomId,
        modeId        = modeId,
        modeTag       = mod.tag or "PvP",
        isMultiPlayer = true,
        channel       = channel,
        wager         = wager,
        startCap      = startCap,
        mineCount     = mineCount,
        maxPlayers    = CFG.MAX_PLAYERS,
        chatAnnounce  = false,
        hostKey       = myKey,
        hostDisplay   = myDisp,
        isHost        = true,
        myKey         = myKey,
        phase         = "STAGING",
        phaseStartedAt = now,
        lastOpenSent  = now,
        lastHostTime  = now,
        escrowLocked  = 0,
        players       = {
            { key = myKey, display = myDisp, isHost = true, alive = true },
        },
        playerByKey   = {},
        earlyReveals  = {},
        peerSeq       = {},
        actionSeq     = 0,
        isSpectating  = false,
        settled       = false,
    }
    RebuildPlayerMap(room)
    mpState.room = room

    BroadcastMPOpen(room)
    BroadcastMPState(room)

    if ns.OpenHubToPvP then
        ns.OpenHubToPvP(modeId)
    end
    self:RefreshUI()
end

function PvP:JoinMPRoom(roomId)
    local open = mpState.openRooms[roomId]
    if not open then
        DEFAULT_CHAT_FRAME:AddMessage("|cffe63946[VoidCasino PvP]|r That open table is no longer available.")
        if self.RefreshToast then self.RefreshToast() end
        return
    end
    if self:IsBusy() or self:IsInMPRoom() then
        DEFAULT_CHAT_FRAME:AddMessage("|cffe63946[VoidCasino PvP]|r Finish or leave your current match/room first.")
        return
    end
    if not Net.CanSend(open.channel) then
        DEFAULT_CHAT_FRAME:AddMessage("|cffe63946[VoidCasino PvP]|r You are no longer in that " .. tostring(open.channel) .. ".")
        return
    end
    if open.wager <= 0 or ((ns.db and ns.db.credits or 0) + 1e-6) < open.wager then
        DEFAULT_CHAT_FRAME:AddMessage(string.format("|cffe63946[VoidCasino PvP]|r Need %.2f C to join this table.", open.wager))
        return
    end

    open.dismissed = true
    if ns.UpdatePvPBadge then ns.UpdatePvPBadge(self:GetIncomingCount()) end
    if self.RefreshToast then self.RefreshToast() end

    local myDisp = CleanField(ns.GetMyFormattedName())
    mpState.pendingJoin = {
        roomId      = roomId,
        modeId      = open.modeId,
        channel     = open.channel,
        wager       = open.wager,
        startCap    = open.startCap,
        mineCount   = open.mineCount,
        hostKey     = open.hostKey,
        hostDisplay = open.hostDisplay,
        expiresAt   = GetTime() + CFG.JOIN_TIMEOUT,
    }

    Net.SendImmediate(open.channel, string.format("PVP:MP_JOIN:%s:%s", roomId, myDisp))
    if ns.OpenHubToPvP then
        ns.OpenHubToPvP(open.modeId)
    end
    self:RefreshUI()
end

function PvP:UpdateMPRoomConfig(rawParam, chatAnnounce)
    local room = mpState.room
    if not room or not room.isHost or room.phase ~= "STAGING" then return end
    if rawParam ~= nil then
        local mod = PvP.GetModeInfo(room.modeId)
        if mod and mod.supportsMineCount then
            room.mineCount = PvP.SanitizeMineCount(rawParam)
        else
            room.startCap = PvP.SanitizeStartCap(rawParam)
        end
    end
    if chatAnnounce ~= nil then
        room.chatAnnounce = chatAnnounce and true or false
    end
    BroadcastMPState(room)
    self:RefreshUI()
end

function PvP:LeaveMPRoom()
    if mpState.pendingJoin and not mpState.room then
        mpState.pendingJoin = nil
        self:RefreshUI()
        return
    end

    local room = mpState.room
    if not room then return end

    if room.phase == "STAGING" then
        local modeLabel = GetModeLabel(room.modeId)
        if room.isHost then
            if Net.CanSend(room.channel) then
                Net.SendImmediate(room.channel, "PVP:MP_CLOSE:" .. room.roomId)
            end
            DEFAULT_CHAT_FRAME:AddMessage("|cff888899[VoidCasino PvP]|r Closed " .. modeLabel .. " staging room.")
        else
            if Net.CanSend(room.channel) then
                Net.SendImmediate(room.channel, "PVP:MP_LEAVE:" .. room.roomId)
            end
            DEFAULT_CHAT_FRAME:AddMessage("|cff888899[VoidCasino PvP]|r Left " .. modeLabel .. " staging room.")
        end
        mpState.room = nil
        if ns.RefreshHub then ns.RefreshHub() end
        self:RefreshUI()
        return
    end

    if room.phase == "ACTIVE" and room.isSpectating then
        local mod = PvP.GetModeInfo(room.modeId)
        mpState.room = nil
        if mod and mod.OnMatchEnd then
            mod:OnMatchEnd(room, { leftSpectate = true })
        end
        if ns.RefreshHub then ns.RefreshHub() end
        self:RefreshUI()
    end
end

-- ============================================================================
-- 2-Phase N-Player Commit-Reveal Handshake
-- ============================================================================
local function TryFinalizeMPReveal()
    local room = mpState.room
    if not room or room.phase ~= "HANDSHAKE_REVEAL" then return end

    local seedsList = {}
    for _, p in ipairs(room.players) do
        if not p.seed then return end
        table.insert(seedsList, p.seed)
    end

    local rng, hashHex = CreateSharedRNGMulti(seedsList, room.roomId)
    room.rng = rng
    room.verifiedHash = hashHex
    room.phase = "ACTIVE"
    room.phaseStartedAt = GetTime()

    if ns.db and ns.db.activePvpEscrow then
        ns.db.activePvpEscrow.hash = hashHex
        ns.db.activePvpEscrow.playerCount = #room.players
    end
    if ns.SetHashText then
        ns.SetHashText("PvP Verified Seed: " .. hashHex)
    end

    local mod = PvP.GetModeInfo(room.modeId)
    if mod and mod.OnMatchStart then
        mod:OnMatchStart(room)
    end
    PvP:RefreshUI()
end

local function HostLockCommittedRoster()
    local room = mpState.room
    if not room or not room.isHost or room.phase ~= "HANDSHAKE_COMMIT" then return end

    local committed = {}
    for _, p in ipairs(room.players) do
        if p.commit then
            table.insert(committed, p)
        end
    end
    table.sort(committed, function(a, b) return a.key < b.key end)

    if #committed < 2 then
        AbortMPRoom("Need at least 2 committed players to start. Escrow refunded.", true, true)
        return
    end

    room.players = committed
    RebuildPlayerMap(room)
    room.phase = "HANDSHAKE_REVEAL"
    room.phaseStartedAt = GetTime()

    if ns.db and ns.db.activePvpEscrow then
        ns.db.activePvpEscrow.playerCount = #room.players
        ns.db.activePvpEscrow.opponent = string.format("%d-Player Pod", #room.players)
    end

    local pairsOut = {}
    for _, p in ipairs(room.players) do
        if p.key == room.myKey then
            p.seed = room.mySeed
        end
        table.insert(pairsOut, CleanField(p.key) .. "~" .. p.commit)
    end

    Net.SendImmediate(room.channel, string.format("PVP:MP_LOCK:%s:%s", room.roomId, table.concat(pairsOut, "|")))
    Net.Enqueue(room.channel, string.format("PVP:MP_REVEAL:%s:%s", room.roomId, room.mySeed))

    -- Drain any early reveals buffered while in commit phase
    for senderKey, seed in pairs(room.earlyReveals) do
        local p = room.playerByKey[senderKey]
        if p and not p.seed then
            if Net.HashString32(seed) ~= p.commit then
                AbortMPRoom("Commit-reveal verification failed! Escrow refunded.", true, true)
                return
            end
            p.seed = seed
        end
    end
    room.earlyReveals = {}

    TryFinalizeMPReveal()
    PvP:RefreshUI()
end

function PvP:StartMPRoom()
    local room = mpState.room
    if not room or not room.isHost or room.phase ~= "STAGING" then return end
    if #room.players < 2 then
        DEFAULT_CHAT_FRAME:AddMessage("|cffe63946[VoidCasino PvP]|r Need at least 2 players to start.")
        return
    end
    if not Net.CanSend(room.channel) then
        DEFAULT_CHAT_FRAME:AddMessage("|cffe63946[VoidCasino PvP]|r Channel unavailable — cannot start.")
        return
    end

    local ok, res = ns.DeductExactCredits(room.wager)
    if not ok then
        DEFAULT_CHAT_FRAME:AddMessage("|cffe63946[VoidCasino PvP]|r Could not lock escrow: " .. tostring(res))
        return
    end

    room.escrowLocked = res
    if ns.db then
        ns.db.activePvpEscrow = {
            matchId     = room.roomId,
            modeId      = room.modeId,
            modeTag     = room.modeTag,
            opponent    = string.format("%d-Player Pod", #room.players),
            playerCount = #room.players,
            wager       = res,
            hash        = room.roomId,
        }
    end

    Net.SendImmediate(room.channel, "PVP:MP_CLOSE:" .. room.roomId)

    room.phase = "HANDSHAKE_COMMIT"
    room.phaseStartedAt = GetTime()
    room.earlyReveals = {}
    room.mySeed = string.format("%d_%d_%d", GetServerTime and GetServerTime() or 0, math.floor(ns.NextRandomFloat() * 1e9), math.floor((GetTime() or 0) * 1000))
    room.myCommit = Net.HashString32(room.mySeed)

    local keys = {}
    for _, p in ipairs(room.players) do
        p.commit = (p.key == room.myKey) and room.myCommit or nil
        p.seed = nil
        p.alive = true
        table.insert(keys, CleanField(p.key))
    end

    local chatFlag = room.chatAnnounce and 1 or 0
    local pkt = string.format("PVP:MP_START:%s:%d:%d:%s", room.roomId, GetRoomWireParam(room), chatFlag, table.concat(keys, ","))
    Net.SendImmediate(room.channel, pkt)
    self:RefreshUI()
end

-- ============================================================================
-- Active Match Actions, Forfeit & Payout Settlement
-- ============================================================================
function PvP:SendMPAction(actionType, payload)
    local room = mpState.room
    if not room or room.phase ~= "ACTIVE" then return false end
    if not Net.CanSend(room.channel) then return false end
    room.actionSeq = (room.actionSeq or 0) + 1
    local safeType = Net.SanitizeToken(tostring(actionType or "ACT"))
    local safePay = string.gsub(tostring(payload or ""), "[\r\n]", "")
    Net.SendImmediate(room.channel, string.format("PVP:MP_ACT:%s:%d:%s:%s", room.roomId, room.actionSeq, safeType, safePay))
    return true
end

function PvP:SettleMPElimination(reasonText)
    local room = mpState.room
    if not room or room.settled then return end
    room.settled = true
    room.isSpectating = true
    room.escrowLocked = 0
    PvP.ClearEscrowRecord()

    local totalP = math.max(2, #room.players)
    ns.RecordPvPOutcome(room.modeId, room.modeTag, nil, false, false, room.wager, room.verifiedHash or room.roomId, 0, totalP)

    DEFAULT_CHAT_FRAME:AddMessage(string.format(
        "|cffe63946[VoidCasino PvP]|r Eliminated in %s (-%.2f C%s) — spectating or click Leave Match.",
        room.modeTag, room.wager, reasonText and (", " .. reasonText) or ""
    ))
    if ns.RefreshHub then ns.RefreshHub() end
    self:RefreshUI()
end

function PvP:ForfeitMPMatch()
    local room = mpState.room
    if not room or room.phase ~= "ACTIVE" or room.isSpectating then return end
    if Net.CanSend(room.channel) then
        Net.SendImmediate(room.channel, "PVP:MP_FORFEIT:" .. room.roomId)
    end
    self:SettleMPElimination("Forfeit")
    local mod = PvP.GetModeInfo(room.modeId)
    if mod and mod.OnPlayerForfeit then
        mod:OnPlayerForfeit(room, room.myKey)
    end
end

function PvP:ConcludeMPMatch(winnerKey, reasonText)
    local room = mpState.room
    if not room then return end
    mpState.room = nil
    PvP.ClearEscrowRecord()

    local totalP = math.max(2, #room.players)
    local wager = room.wager or 0
    local totalPot = math.floor(wager * totalP * 100 + 0.5) / 100
    local iWon = (winnerKey == room.myKey)

    if iWon and not room.settled then
        if totalPot > 0 then
            ns.AddCredits(totalPot)
            ns.RecordPvPOutcome(room.modeId, room.modeTag, nil, true, false, wager, room.verifiedHash or room.roomId, totalPot, totalP)
        end
        local profit = math.max(0, totalPot - wager)
        DEFAULT_CHAT_FRAME:AddMessage(string.format(
            "|cff9d4edd[VoidCasino PvP]|r Victory in %d-player %s! +%.2f C profit (Pot: %.2f C).",
            totalP, room.modeTag, profit, totalPot
        ))
    elseif not room.settled then
        if wager > 0 then
            ns.RecordPvPOutcome(room.modeId, room.modeTag, nil, false, false, wager, room.verifiedHash or room.roomId, 0, totalP)
        end
        local winDisp = (room.playerByKey[winnerKey] and room.playerByKey[winnerKey].display) or "Winner"
        DEFAULT_CHAT_FRAME:AddMessage(string.format(
            "|cff9d4edd[VoidCasino PvP]|r %s won the %d-player %s pot (%.2f C).",
            winDisp, totalP, room.modeTag, totalPot
        ))
    else
        local winDisp = (room.playerByKey[winnerKey] and room.playerByKey[winnerKey].display) or "Winner"
        DEFAULT_CHAT_FRAME:AddMessage(string.format(
            "|cff9d4edd[VoidCasino PvP]|r Match concluded — %s won the %.2f C pot.",
            winDisp, totalPot
        ))
    end

    local mod = PvP.GetModeInfo(room.modeId)
    if mod and mod.OnMatchEnd then
        mod:OnMatchEnd(room, { won = iWon, winnerKey = winnerKey, reason = reasonText })
    end
    if ns.RefreshHub then ns.RefreshHub() end
    self:RefreshUI()
end

function PvP:ConcludeMPMatchSplit(winnerKeys, reasonText)
    local room = mpState.room
    if not room or type(winnerKeys) ~= "table" or #winnerKeys == 0 then return end
    mpState.room = nil
    PvP.ClearEscrowRecord()

    local winSet = {}
    local winNames = {}
    for _, k in ipairs(winnerKeys) do
        winSet[k] = true
        local p = room.playerByKey[k]
        table.insert(winNames, (p and p.display) or ns.FormatPlayerName(k))
    end
    local splitNames = table.concat(winNames, ", ")

    local totalP = math.max(2, #room.players)
    local wager = room.wager or 0
    local totalPot = math.floor(wager * totalP * 100 + 0.5) / 100
    local share = math.floor((totalPot / #winnerKeys) * 100 + 1e-6) / 100
    local iSplit = winSet[room.myKey] and true or false

    if iSplit and not room.settled then
        if share > 0 then
            ns.AddCredits(share)
            ns.RecordPvPOutcome(room.modeId, room.modeTag, nil, false, true, wager, room.verifiedHash or room.roomId, share, totalP)
        end
        DEFAULT_CHAT_FRAME:AddMessage(string.format(
            "|cfff5c747[VoidCasino PvP]|r %s Pot Split (%d-way)! Received %.2f C (Pot: %.2f C — %s).",
            room.modeTag, #winnerKeys, share, totalPot, splitNames
        ))
    elseif not room.settled then
        if wager > 0 then
            ns.RecordPvPOutcome(room.modeId, room.modeTag, nil, false, false, wager, room.verifiedHash or room.roomId, 0, totalP)
        end
        DEFAULT_CHAT_FRAME:AddMessage(string.format(
            "|cfff5c747[VoidCasino PvP]|r %d-player %s ended in a %d-way pot split (%s — %.2f C each).",
            totalP, room.modeTag, #winnerKeys, splitNames, share
        ))
    else
        DEFAULT_CHAT_FRAME:AddMessage(string.format(
            "|cfff5c747[VoidCasino PvP]|r Match concluded — %d-way pot split (%s — %.2f C each).",
            #winnerKeys, splitNames, share
        ))
    end

    local mod = PvP.GetModeInfo(room.modeId)
    if mod and mod.OnMatchEnd then
        mod:OnMatchEnd(room, { isSplit = true, winnerKeys = winnerKeys, share = share, reason = reasonText })
    end
    if ns.RefreshHub then ns.RefreshHub() end
    self:RefreshUI()
end

-- ============================================================================
-- Incoming MP Packet Handler
-- ============================================================================
function PvP:HandleMPPacket(cmd, body, channel, sender, strippedSender)
    local now = GetTime()
    local senderKey = PvP.CanonicalKey(strippedSender)

    if cmd == "MP_OPEN" then
        local roomId, modeId, centsStr, capStr, cntStr, maxStr, hostDispRaw = string.match(
            body, "^([^:]+):([^:]+):(%d+):(%d+):(%d+):(%d+):(.*)$"
        )
        local mod = modeId and PvP.GetModeInfo(modeId)
        if not roomId or not mod or mod.isPlaceholder or not mod.supportsMultiPlayer then return end
        local wager = (tonumber(centsStr) or 0) / 100
        if wager < 0.01 then return end
        local hostDisp = (hostDispRaw and hostDispRaw ~= "") and ns.FormatPlayerName(hostDispRaw) or ns.FormatPlayerName(strippedSender)
        local existing = mpState.openRooms[roomId]
        local entry = existing or {
            roomId      = roomId,
            modeId      = modeId,
            wager       = wager,
            channel     = channel,
            hostKey     = senderKey,
            hostDisplay = hostDisp,
            notified    = false,
            dismissed   = false,
        }
        if mod.supportsMineCount then
            entry.mineCount = PvP.SanitizeMineCount(capStr)
        else
            entry.startCap = PvP.SanitizeStartCap(capStr)
        end
        entry.playerCount = math.max(1, tonumber(cntStr) or 1)
        entry.maxPlayers  = math.min(CFG.MAX_PLAYERS, math.max(2, tonumber(maxStr) or CFG.MAX_PLAYERS))
        entry.expiresAt   = now + CFG.OPEN_TTL
        mpState.openRooms[roomId] = entry
        if mpState.room and mpState.room.roomId == roomId and not mpState.room.isHost and mpState.room.phase == "STAGING" then
            mpState.room.lastHostTime = now
        end
        NotifyMPOpenRoom(entry)
        self:RefreshUI()

    elseif cmd == "MP_CLOSE" then
        local roomId = string.match(body, "^([^:]+)$")
        if not roomId then return end
        if mpState.openRooms[roomId] then
            mpState.openRooms[roomId] = nil
            if ns.UpdatePvPBadge then ns.UpdatePvPBadge(self:GetIncomingCount()) end
            if self.RefreshToast then self.RefreshToast() end
        end
        if mpState.pendingJoin and mpState.pendingJoin.roomId == roomId then
            mpState.pendingJoin = nil
            DEFAULT_CHAT_FRAME:AddMessage("|cffe63946[VoidCasino PvP]|r Room was closed by host.")
        end
        if mpState.room and mpState.room.roomId == roomId and mpState.room.phase == "STAGING" and not mpState.room.isHost then
            local closedMode = GetModeLabel(mpState.room.modeId)
            mpState.room = nil
            DEFAULT_CHAT_FRAME:AddMessage("|cffe63946[VoidCasino PvP]|r Host closed the " .. closedMode .. " staging room.")
        end
        self:RefreshUI()

    elseif cmd == "MP_JOIN" then
        local roomId, dispRaw = string.match(body, "^([^:]+):?(.*)$")
        local room = mpState.room
        if not room or not room.isHost or room.roomId ~= roomId or room.phase ~= "STAGING" then return end
        if room.playerByKey[senderKey] then
            BroadcastMPState(room)
            return
        end
        if #room.players >= room.maxPlayers then return end
        local disp = (dispRaw and dispRaw ~= "") and ns.FormatPlayerName(dispRaw) or ns.FormatPlayerName(strippedSender)
        table.insert(room.players, { key = senderKey, display = disp, isHost = false, alive = true })
        RebuildPlayerMap(room)
        BroadcastMPState(room)
        self:RefreshUI()

    elseif cmd == "MP_LEAVE" then
        local roomId = string.match(body, "^([^:]+)$")
        local room = mpState.room
        if not room or not room.isHost or room.roomId ~= roomId or room.phase ~= "STAGING" then return end
        for i, p in ipairs(room.players) do
            if p.key == senderKey and not p.isHost then
                table.remove(room.players, i)
                RebuildPlayerMap(room)
                BroadcastMPState(room)
                self:RefreshUI()
                return
            end
        end

    elseif cmd == "MP_STATE" then
        local roomId, capStr, chatFlag, entriesStr = string.match(body, "^([^:]+):(%d+):(%d+):(.*)$")
        if not roomId then return end
        local myKey = PvP.CanonicalKey(UnitName("player") or "Player")
        local parsed = {}
        local iAmListed = false
        for tok in string.gmatch(entriesStr or "", "[^|]+") do
            local k, d = string.match(tok, "^([^~]+)~(.*)$")
            if k and k ~= "" then
                table.insert(parsed, {
                    key     = k,
                    display = (d and d ~= "") and d or ns.FormatPlayerName(k),
                    isHost  = (k == senderKey),
                    alive   = true,
                })
                if k == myKey then iAmListed = true end
            end
        end

        if mpState.pendingJoin and mpState.pendingJoin.roomId == roomId then
            if not iAmListed then return end
            local pj = mpState.pendingJoin
            local mod = PvP.GetModeInfo(pj.modeId)
            local isMineMode = mod and mod.supportsMineCount
            mpState.pendingJoin = nil
            mpState.openRooms[roomId] = nil
            mpState.room = {
                roomId         = roomId,
                matchId        = roomId,
                modeId         = pj.modeId,
                modeTag        = mod and mod.tag or "PvP",
                isMultiPlayer  = true,
                channel        = pj.channel,
                wager          = pj.wager,
                startCap       = isMineMode and 10000 or PvP.SanitizeStartCap(capStr),
                mineCount      = isMineMode and PvP.SanitizeMineCount(capStr) or 4,
                maxPlayers     = CFG.MAX_PLAYERS,
                chatAnnounce   = (chatFlag == "1"),
                hostKey        = senderKey,
                hostDisplay    = pj.hostDisplay,
                isHost         = false,
                myKey          = myKey,
                phase          = "STAGING",
                phaseStartedAt = now,
                lastHostTime   = now,
                escrowLocked   = 0,
                players        = parsed,
                playerByKey    = {},
                earlyReveals   = {},
                peerSeq        = {},
                actionSeq      = 0,
                isSpectating   = false,
                settled        = false,
            }
            RebuildPlayerMap(mpState.room)
            if ns.UpdatePvPBadge then ns.UpdatePvPBadge(self:GetIncomingCount()) end
            if self.RefreshToast then self.RefreshToast() end
            self:RefreshUI()
            return
        end

        local room = mpState.room
        if room and room.roomId == roomId and not room.isHost and room.phase == "STAGING" and senderKey == room.hostKey then
            if not iAmListed then
                local removedMode = GetModeLabel(room.modeId)
                mpState.room = nil
                DEFAULT_CHAT_FRAME:AddMessage("|cffe63946[VoidCasino PvP]|r Removed from " .. removedMode .. " room.")
            else
                local mod = PvP.GetModeInfo(room.modeId)
                if mod and mod.supportsMineCount then
                    room.mineCount = PvP.SanitizeMineCount(capStr)
                else
                    room.startCap = PvP.SanitizeStartCap(capStr)
                end
                room.chatAnnounce = (chatFlag == "1")
                room.players = parsed
                room.lastHostTime = now
                RebuildPlayerMap(room)
            end
            self:RefreshUI()
        end

    elseif cmd == "MP_START" then
        local roomId, capStr, chatFlag, keysCSV = string.match(body, "^([^:]+):(%d+):(%d+):(.*)$")
        local room = mpState.room
        if not room or room.isHost or room.roomId ~= roomId or room.phase ~= "STAGING" then return end
        if senderKey ~= room.hostKey then return end
        mpState.openRooms[roomId] = nil

        local listed = {}
        for k in string.gmatch(keysCSV or "", "[^,]+") do
            listed[k] = true
        end
        if not listed[room.myKey] then
            mpState.room = nil
            DEFAULT_CHAT_FRAME:AddMessage("|cffe63946[VoidCasino PvP]|r Room started without you.")
            self:RefreshUI()
            return
        end

        local ok, res = ns.DeductExactCredits(room.wager)
        if not ok then
            mpState.room = nil
            DEFAULT_CHAT_FRAME:AddMessage("|cffe63946[VoidCasino PvP]|r Could not lock escrow: " .. tostring(res))
            self:RefreshUI()
            return
        end

        local mod = PvP.GetModeInfo(room.modeId)
        if mod and mod.supportsMineCount then
            room.mineCount = PvP.SanitizeMineCount(capStr)
        else
            room.startCap = PvP.SanitizeStartCap(capStr)
        end
        room.chatAnnounce = (chatFlag == "1")
        room.escrowLocked = res
        room.phase = "HANDSHAKE_COMMIT"
        room.phaseStartedAt = now
        room.earlyReveals = {}

        local filtered = {}
        for _, p in ipairs(room.players) do
            if listed[p.key] then
                p.commit = nil
                p.seed = nil
                p.alive = true
                table.insert(filtered, p)
            end
        end
        room.players = filtered
        RebuildPlayerMap(room)

        if ns.db then
            ns.db.activePvpEscrow = {
                matchId     = room.roomId,
                modeId      = room.modeId,
                modeTag     = room.modeTag,
                opponent    = string.format("%d-Player Pod", #room.players),
                playerCount = #room.players,
                wager       = res,
                hash        = room.roomId,
            }
        end

        room.mySeed = string.format("%d_%d_%d", GetServerTime and GetServerTime() or 0, math.floor(ns.NextRandomFloat() * 1e9), math.floor((GetTime() or 0) * 1000))
        room.myCommit = Net.HashString32(room.mySeed)
        if room.playerByKey[room.myKey] then
            room.playerByKey[room.myKey].commit = room.myCommit
        end

        Net.SendImmediate(room.channel, string.format("PVP:MP_COMMIT:%s:%s", room.roomId, room.myCommit))
        self:RefreshUI()

    elseif cmd == "MP_COMMIT" then
        local roomId, commitHash = string.match(body, "^([^:]+):([%x]+)$")
        local room = mpState.room
        if not room or room.roomId ~= roomId or room.phase ~= "HANDSHAKE_COMMIT" then return end
        local p = room.playerByKey[senderKey]
        if not p then return end
        p.commit = commitHash
        if room.isHost then
            local allReady = true
            for _, pl in ipairs(room.players) do
                if not pl.commit then
                    allReady = false
                    break
                end
            end
            if allReady then
                HostLockCommittedRoster()
            else
                self:RefreshUI()
            end
        else
            self:RefreshUI()
        end

    elseif cmd == "MP_LOCK" then
        local roomId, pairsStr = string.match(body, "^([^:]+):(.*)$")
        local room = mpState.room
        if not room or room.isHost or room.roomId ~= roomId or room.phase ~= "HANDSHAKE_COMMIT" then return end
        if senderKey ~= room.hostKey then return end

        local locked = {}
        local iAmLocked = false
        for tok in string.gmatch(pairsStr or "", "[^|]+") do
            local k, c = string.match(tok, "^([^~]+)~([%x]+)$")
            if k and c then
                local existing = room.playerByKey[k]
                table.insert(locked, {
                    key     = k,
                    display = (existing and existing.display) or ns.FormatPlayerName(k),
                    isHost  = (k == room.hostKey),
                    commit  = c,
                    seed    = (k == room.myKey) and room.mySeed or nil,
                    alive   = true,
                })
                if k == room.myKey then iAmLocked = true end
            end
        end

        if not iAmLocked or #locked < 2 then
            AbortMPRoom("Missed commit window — wager refunded.", true, false)
            return
        end

        room.players = locked
        RebuildPlayerMap(room)
        room.phase = "HANDSHAKE_REVEAL"
        room.phaseStartedAt = now

        if ns.db and ns.db.activePvpEscrow then
            ns.db.activePvpEscrow.playerCount = #room.players
            ns.db.activePvpEscrow.opponent = string.format("%d-Player Pod", #room.players)
        end

        Net.SendImmediate(room.channel, string.format("PVP:MP_REVEAL:%s:%s", room.roomId, room.mySeed))

        for rKey, rSeed in pairs(room.earlyReveals) do
            local p = room.playerByKey[rKey]
            if p and not p.seed then
                if Net.HashString32(rSeed) ~= p.commit then
                    AbortMPRoom("Commit-reveal verification failed! Escrow refunded.", true, false)
                    return
                end
                p.seed = rSeed
            end
        end
        room.earlyReveals = {}

        TryFinalizeMPReveal()
        self:RefreshUI()

    elseif cmd == "MP_REVEAL" then
        local roomId, seed = string.match(body, "^([^:]+):(.+)$")
        local room = mpState.room
        if not room or room.roomId ~= roomId then return end
        if room.phase == "HANDSHAKE_COMMIT" then
            room.earlyReveals[senderKey] = seed
            return
        end
        if room.phase ~= "HANDSHAKE_REVEAL" then return end
        local p = room.playerByKey[senderKey]
        if not p then return end
        if Net.HashString32(seed) ~= p.commit then
            AbortMPRoom("Commit-reveal verification failed! Escrow refunded.", true, true)
            return
        end
        p.seed = seed
        TryFinalizeMPReveal()
        self:RefreshUI()

    elseif cmd == "MP_ABORT" then
        local roomId, reason = string.match(body, "^([^:]+):?(.*)$")
        local room = mpState.room
        if not room or room.roomId ~= roomId then return end
        if room.phase == "ACTIVE" then return end
        AbortMPRoom((reason and reason ~= "") and ("Match aborted: " .. reason) or "Match aborted — escrow refunded.", true, false)

    elseif cmd == "MP_ACT" then
        local roomId, seqStr, actionType, payload = string.match(body, "^([^:]+):(%d+):([^:]+):?(.*)$")
        local room = mpState.room
        local seq = tonumber(seqStr)
        if not room or room.roomId ~= roomId or room.phase ~= "ACTIVE" or not seq then return end
        if not room.playerByKey[senderKey] then return end
        if seq <= (room.peerSeq[senderKey] or 0) then return end
        room.peerSeq[senderKey] = seq
        local mod = PvP.GetModeInfo(room.modeId)
        if mod and mod.OnAction then
            mod:OnAction(room, actionType, payload, senderKey)
        end
        self:RefreshUI()

    elseif cmd == "MP_FORFEIT" then
        local roomId = string.match(body, "^([^:]+)$")
        local room = mpState.room
        if not room or room.roomId ~= roomId or room.phase ~= "ACTIVE" then return end
        if not room.playerByKey[senderKey] then return end
        local mod = PvP.GetModeInfo(room.modeId)
        if mod and mod.OnPlayerForfeit then
            mod:OnPlayerForfeit(room, senderKey)
        end
        self:RefreshUI()
    end
end

-- ============================================================================
-- Ticker & Group Roster Maintenance
-- ============================================================================
function PvP:OnMPGroupRosterUpdate()
    local room = mpState.room
    if not room then return end
    if Net.CanSend(room.channel) then return end

    if room.phase == "STAGING" then
        local modeLabel = GetModeLabel(room.modeId)
        mpState.room = nil
        DEFAULT_CHAT_FRAME:AddMessage("|cffe63946[VoidCasino PvP]|r Left " .. tostring(room.channel) .. " — " .. modeLabel .. " staging room closed.")
        self:RefreshUI()
    elseif room.phase == "HANDSHAKE_COMMIT" or room.phase == "HANDSHAKE_REVEAL" then
        AbortMPRoom("Left group during handshake — escrow refunded.", true, false)
    elseif room.phase == "ACTIVE" and not room.isSpectating then
        self:SettleMPElimination("Left Group")
        mpState.room = nil
        local mod = PvP.GetModeInfo(room.modeId)
        if mod and mod.OnMatchEnd then
            mod:OnMatchEnd(room, { aborted = true, reason = "Left Group" })
        end
        self:RefreshUI()
    end
end

function PvP:TickMP(now)
    local changed = false

    for id, rm in pairs(mpState.openRooms) do
        if now >= rm.expiresAt then
            mpState.openRooms[id] = nil
            changed = true
        end
    end
    if changed and ns.UpdatePvPBadge then
        ns.UpdatePvPBadge(self:GetIncomingCount())
    end

    if mpState.pendingJoin and now >= mpState.pendingJoin.expiresAt then
        DEFAULT_CHAT_FRAME:AddMessage("|cffe63946[VoidCasino PvP]|r No response from " .. mpState.pendingJoin.hostDisplay .. " — join timed out.")
        mpState.pendingJoin = nil
        changed = true
    end

    local room = mpState.room
    if room then
        if room.phase == "STAGING" then
            if room.isHost then
                if (now - (room.lastOpenSent or 0)) >= CFG.OPEN_REBROADCAST then
                    BroadcastMPOpen(room)
                end
            else
                if (now - (room.lastHostTime or now)) >= CFG.STAGING_HOST_TTL then
                    local modeLabel = GetModeLabel(room.modeId)
                    mpState.room = nil
                    DEFAULT_CHAT_FRAME:AddMessage("|cffe63946[VoidCasino PvP]|r Host went offline — left " .. modeLabel .. " staging room.")
                    changed = true
                end
            end
        elseif room.phase == "HANDSHAKE_COMMIT" then
            if (now - room.phaseStartedAt) >= CFG.COMMIT_WINDOW then
                if room.isHost then
                    HostLockCommittedRoster()
                    changed = true
                elseif (now - room.phaseStartedAt) >= (CFG.COMMIT_WINDOW + 6) then
                    AbortMPRoom("Commit lock timed out — escrow refunded.", true, false)
                    return true
                end
            end
        elseif room.phase == "HANDSHAKE_REVEAL" then
            if (now - room.phaseStartedAt) >= CFG.REVEAL_TIMEOUT then
                AbortMPRoom("A player failed to reveal their seed — all wagers refunded.", true, true)
                return true
            end
        end
    end

    return changed
end
