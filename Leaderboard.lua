-- ============================================================================
-- VoidCasino - Leaderboard.lua
-- Account-Wide Persistent Guild Leaderboards & Self-Correcting Gossip Sync
-- ============================================================================

local ADDON_NAME, ns = ...

-- Sync & Validation Constants (Pure Lua 5.1 / Interface 16001)
local SYNC_TOP_N        = 5
local LIVE_RECENT_EXTRA = 3
local FEED_SYNC_N       = 12
local MAX_FEED_ENTRIES  = 30
local MAX_PACKET_LEN    = 230
local CHUNK_SLICE_LEN   = 205
local SEND_INTERVAL     = 0.25
local BOARD_COOLDOWN    = 4.0
local DIGEST_COOLDOWN   = 3.0
local CHUNK_TIMEOUT     = 15.0

local MAX_SANE_CREDITS  = 1e12
local MAX_SANE_MULT     = 1e6
local MAX_FUTURE_SKEW   = 86400

local B36_CHARS = "0123456789abcdefghijklmnopqrstuvwxyz"

local BOARD_CODES = { "L", "P", "C", "B", "R", "K", "H", "F" }

local CODE_TO_GAME = {
    C = "CRASH",
    B = "BLACKJACK",
    R = "ROULETTE",
    K = "POKER",
    H = "HILO",
}

local GAME_TO_CODE = {
    CRASH     = "C",
    BLACKJACK = "B",
    ROULETTE  = "R",
    POKER     = "K",
    HILO      = "H",
}

-- Runtime Caches & Queues
local guildRosterCache      = {}
local guildFormattedNameMap = {}
local sentRoundHashes       = {}

local activeGuildName       = ""
local activeBucket          = nil

local outboundQueue         = {}
local pendingReplies        = {}
local chunkBuffers          = {}
local lastSentBoardTime     = {}
local lastObservedBoardTime = {}

local lastSyncRequestTime   = 0
local lastSyncReplyTime     = 0
local lastDigestReplyTime   = 0
local outboundChunkId       = 0
local sendElapsed           = 0
local cleanupElapsed        = 0

-- ============================================================================
-- Pure Lua 5.1 Hashing, Base-36 Codec & Input Sanity Helpers
-- ============================================================================
local function HashString32(str)
    local h = 2166136261
    local len = string.len(str or "")
    for i = 1, len do
        h = (h * 131 + string.byte(str, i)) % 4294967291
    end
    return string.format("%08x", h)
end

local function EncodeB36(n)
    local val = math.floor(tonumber(n) or 0)
    if val ~= val or val == math.huge or val <= 0 then
        return "0"
    end
    local digits = {}
    while val > 0 do
        local rem = val % 36
        table.insert(digits, string.sub(B36_CHARS, rem + 1, rem + 1))
        val = math.floor(val / 36)
    end
    local out = {}
    for i = #digits, 1, -1 do
        table.insert(out, digits[i])
    end
    return table.concat(out)
end

local function DecodeB36(s)
    if type(s) ~= "string" or s == "" then return nil end
    if not string.match(s, "^[0-9a-zA-Z]+$") then return nil end
    local v = tonumber(s, 36)
    if not v or v ~= v or v == math.huge or v < 0 then return nil end
    return math.floor(v)
end

local function ToCents(num)
    local n = tonumber(num) or 0
    if n ~= n or n == math.huge or n < 0 then return 0 end
    return math.floor(n * 100 + 0.5)
end

local function FromCents(cents)
    return (tonumber(cents) or 0) / 100
end

local function IsSaneNumber(val, maxVal)
    if type(val) ~= "number" then return false end
    if val ~= val or val == math.huge or val == -math.huge then return false end
    if val < 0 or val > maxVal then return false end
    return true
end

local function IsSaneTimestamp(ts)
    if type(ts) ~= "number" then return false end
    if ts ~= ts or ts == math.huge or ts == -math.huge or ts < 0 then return false end
    local maxAllowed = (GetServerTime and GetServerTime() or 0) + MAX_FUTURE_SKEW
    return ts <= maxAllowed
end

local function SanitizeWireName(raw)
    if type(raw) ~= "string" then return nil end
    local cleaned = string.gsub(raw, "[:;,\r\n|]", "")
    cleaned = string.match(cleaned, "^%s*(.-)%s*$") or ""
    if cleaned == "" then return nil end
    return ns.FormatPlayerName(cleaned)
end

local function SanitizeHashToken(raw, fallbackStr)
    local cleaned = ""
    if type(raw) == "string" then
        cleaned = string.gsub(raw, "[^%w]", "")
    end
    if cleaned == "" then
        cleaned = HashString32(fallbackStr or "")
    end
    return string.sub(cleaned, 1, 16)
end

-- ============================================================================
-- Account-Wide Storage & Legacy Migration
-- ============================================================================
local function CreateEmptyClanRecords()
    return {
        LIVE      = {},
        PEAK      = {},
        CRASH     = {},
        BLACKJACK = {},
        ROULETTE  = {},
        POKER     = {},
        HILO      = {},
    }
end

local function EnsureClanRecordTables(records)
    if type(records) ~= "table" then
        return CreateEmptyClanRecords()
    end
    if type(records.OVERALL) == "table" and type(records.PEAK) ~= "table" then
        records.PEAK = records.OVERALL
        records.OVERALL = nil
    end
    records.LIVE      = type(records.LIVE) == "table" and records.LIVE or {}
    records.PEAK      = type(records.PEAK) == "table" and records.PEAK or {}
    records.CRASH     = type(records.CRASH) == "table" and records.CRASH or {}
    records.BLACKJACK = type(records.BLACKJACK) == "table" and records.BLACKJACK or {}
    records.ROULETTE  = type(records.ROULETTE) == "table" and records.ROULETTE or {}
    records.POKER     = type(records.POKER) == "table" and records.POKER or {}
    records.HILO      = type(records.HILO) == "table" and records.HILO or {}
    return records
end

local function GetGuildStorageKey(guildName)
    local realm = (GetNormalizedRealmName and GetNormalizedRealmName())
        or (GetRealmName and GetRealmName())
        or "Default"
    return guildName .. "|" .. realm
end

function ns.InitAccountLeaderboardDB()
    if type(VoidCasinoAccountDB) ~= "table" or VoidCasinoAccountDB.dbSeason ~= ns.DB_SEASON then
        VoidCasinoAccountDB = {
            dbSeason = ns.DB_SEASON,
            guilds   = {},
        }
    end
    if type(VoidCasinoAccountDB.guilds) ~= "table" then
        VoidCasinoAccountDB.guilds = {}
    end
end

local function EnsureGuildBucket(guildName)
    ns.InitAccountLeaderboardDB()
    local key = GetGuildStorageKey(guildName)
    local bucket = VoidCasinoAccountDB.guilds[key]
    if type(bucket) ~= "table" then
        bucket = {
            records = CreateEmptyClanRecords(),
            feed    = {},
        }
        VoidCasinoAccountDB.guilds[key] = bucket
    end
    bucket.records = EnsureClanRecordTables(bucket.records)
    if type(bucket.feed) ~= "table" then
        bucket.feed = {}
    end
    return bucket
end

function ns.GetActiveClanRecords()
    if activeBucket and type(activeBucket.records) == "table" then
        return activeBucket.records
    end
    return {}
end

function ns.GetActiveClanFeed()
    if activeBucket and type(activeBucket.feed) == "table" then
        return activeBucket.feed
    end
    return {}
end

function ns.GetActiveGuildName()
    return activeGuildName or ""
end

function ns.GetGuildFormattedName(key)
    return guildFormattedNameMap[key]
end

function ns.MarkSentRoundHash(hash)
    if hash and hash ~= "" then
        sentRoundHashes[hash] = true
    end
end

-- ============================================================================
-- Conflict-Free Per-Entry Merge Rules (Zero Regression)
-- ============================================================================
function ns.IsBetterGameRecord(gameId, newMult, newPay, existing)
    if not existing then return true end
    local oldMult = existing.mult or 0
    local oldPay  = existing.payout or 0
    if gameId == "CRASH" or gameId == "HILO" then
        if newMult ~= oldMult then return newMult > oldMult end
        return newPay > oldPay
    else
        if newPay ~= oldPay then return newPay > oldPay end
        return newMult > oldMult
    end
end

local function IsNewerLiveStamp(newTs, newSeq, oldTs, oldSeq)
    if newTs ~= oldTs then
        return newTs > oldTs
    end
    return newSeq > oldSeq
end

local function MergeLiveEntry(records, displayKey, liveVal, ts, seq)
    if not IsSaneNumber(liveVal, MAX_SANE_CREDITS) then return "SAME" end
    local stampTs  = math.floor(tonumber(ts) or 0)
    local stampSeq = math.floor(tonumber(seq) or 0)
    if not IsSaneTimestamp(stampTs) or stampSeq < 0 then return "SAME" end

    local cleanKey = ns.FormatPlayerName(displayKey)
    local roundedVal = FromCents(ToCents(liveVal))
    local existing = records.LIVE[cleanKey]

    if not existing or existing.val == nil then
        records.LIVE[cleanKey] = { val = roundedVal, ts = stampTs, seq = stampSeq }
        return "UPDATED"
    end

    local oldTs  = math.floor(existing.ts or 0)
    local oldSeq = math.floor(existing.seq or 0)
    local oldCents = ToCents(existing.val or 0)
    local newCents = ToCents(roundedVal)

    if IsNewerLiveStamp(stampTs, stampSeq, oldTs, oldSeq) then
        records.LIVE[cleanKey] = { val = roundedVal, ts = stampTs, seq = stampSeq }
        return "UPDATED"
    elseif IsNewerLiveStamp(oldTs, oldSeq, stampTs, stampSeq) then
        return "LOCAL_NEWER"
    elseif newCents ~= oldCents then
        -- Same timestamp & sequence (e.g., legacy ts=0, seq=0 sync); accept change
        if oldTs == 0 and oldSeq == 0 then
            records.LIVE[cleanKey] = { val = roundedVal, ts = 0, seq = 0 }
            return "UPDATED"
        end
    end
    return "SAME"
end

local function MergePeakEntry(records, displayKey, peakVal)
    if not IsSaneNumber(peakVal, MAX_SANE_CREDITS) or peakVal <= 0 then return "SAME" end
    local cleanKey = ns.FormatPlayerName(displayKey)
    local roundedVal = FromCents(ToCents(peakVal))
    local existing = records.PEAK[cleanKey]
    local newCents = ToCents(roundedVal)
    local oldCents = existing and ToCents(existing.val or 0) or 0

    if not existing or newCents > oldCents then
        records.PEAK[cleanKey] = { val = roundedVal }
        return "UPDATED"
    elseif oldCents > newCents then
        return "LOCAL_NEWER"
    end
    return "SAME"
end

local function MergeGameEntry(records, gameId, displayKey, multVal, payVal)
    if not IsSaneNumber(multVal, MAX_SANE_MULT) then return "SAME" end
    if not IsSaneNumber(payVal, MAX_SANE_CREDITS) then return "SAME" end
    if multVal <= 0 and payVal <= 0 then return "SAME" end

    local board = records[gameId]
    if not board then return "SAME" end

    local cleanKey = ns.FormatPlayerName(displayKey)
    local rMult = FromCents(ToCents(multVal))
    local rPay  = FromCents(ToCents(payVal))
    local existing = board[cleanKey]

    if not existing then
        board[cleanKey] = { mult = rMult, payout = rPay }
        return "UPDATED"
    end

    local eMult = FromCents(ToCents(existing.mult or 0))
    local ePay  = FromCents(ToCents(existing.payout or 0))
    if rMult == eMult and rPay == ePay then
        return "SAME"
    end

    if ns.IsBetterGameRecord(gameId, rMult, rPay, { mult = eMult, payout = ePay }) then
        board[cleanKey] = { mult = rMult, payout = rPay }
        return "UPDATED"
    end
    return "LOCAL_NEWER"
end

local function SortAndTrimFeed(feed)
    table.sort(feed, function(a, b)
        local ta = a.ts or 0
        local tb = b.ts or 0
        if ta ~= tb then return ta > tb end
        return (a.hash or "") > (b.hash or "")
    end)
    while #feed > MAX_FEED_ENTRIES do
        table.remove(feed)
    end
end

local function MergeFeedEntry(feed, entry)
    if type(feed) ~= "table" or type(entry) ~= "table" then return false end
    local gameId = ns.NormalizeGameId(entry.game)
    local multVal = tonumber(entry.mult) or 0
    local profitVal = tonumber(entry.profit) or 0
    local ts = math.floor(tonumber(entry.ts) or 0)
    if not IsSaneNumber(multVal, MAX_SANE_MULT) or not IsSaneNumber(profitVal, MAX_SANE_CREDITS) then
        return false
    end
    if multVal <= 0 and profitVal <= 0 then return false end
    if not IsSaneTimestamp(ts) then return false end

    local dispName = SanitizeWireName(entry.player)
    if not dispName then return false end

    local fallback = gameId .. ":" .. dispName .. ":" .. ToCents(multVal) .. ":" .. ToCents(profitVal) .. ":" .. ts
    local hashTok = SanitizeHashToken(entry.hash, fallback)

    for _, existing in ipairs(feed) do
        local exHash = existing.hash
        if exHash and exHash == hashTok then
            if (existing.ts or 0) == 0 and ts > 0 then
                existing.ts = ts
                SortAndTrimFeed(feed)
                return true
            end
            return false
        end
    end

    table.insert(feed, {
        game   = gameId,
        tag    = ns.GetGameTag(gameId),
        player = dispName,
        mult   = FromCents(ToCents(multVal)),
        profit = FromCents(ToCents(profitVal)),
        ts     = ts,
        hash   = hashTok,
    })
    SortAndTrimFeed(feed)
    return true
end

function ns.AddLocalFeedWin(gameId, gameTag, playerName, multVal, profitVal, hash)
    if not ns.VerifyAndSyncGuildState() or not activeBucket then return end
    local now = GetServerTime and GetServerTime() or 0
    MergeFeedEntry(activeBucket.feed, {
        game   = gameId,
        tag    = gameTag,
        player = playerName,
        mult   = multVal,
        profit = profitVal,
        ts     = now,
        hash   = hash,
    })
end

-- ============================================================================
-- Migration from v2.5.2 Per-Character SavedVariables
-- ============================================================================
local function MigrateLegacyCharacterRecords(db, bucket, currentGuild)
    if not db or db.migratedToAccountDB then return end
    if db.guildName ~= currentGuild then
        db.clanRecords = nil
        db.clanFeed = nil
        db.migratedToAccountDB = true
        return
    end

    if type(db.clanRecords) == "table" then
        local legacy = db.clanRecords
        if type(legacy.LIVE) == "table" then
            for playerName, rec in pairs(legacy.LIVE) do
                if type(rec) == "table" and rec.val ~= nil then
                    MergeLiveEntry(bucket.records, playerName, rec.val, rec.ts or 0, rec.seq or 0)
                end
            end
        end
        local peakSrc = type(legacy.PEAK) == "table" and legacy.PEAK or legacy.OVERALL
        if type(peakSrc) == "table" then
            for playerName, rec in pairs(peakSrc) do
                if type(rec) == "table" and (rec.val or 0) > 0 then
                    MergePeakEntry(bucket.records, playerName, rec.val)
                end
            end
        end
        for _, info in ipairs(ns.GameOrder) do
            local board = legacy[info.id]
            if type(board) == "table" then
                for playerName, rec in pairs(board) do
                    if type(rec) == "table" then
                        MergeGameEntry(bucket.records, info.id, playerName, rec.mult or 0, rec.payout or 0)
                    end
                end
            end
        end
    end

    if type(db.clanFeed) == "table" then
        for idx, win in ipairs(db.clanFeed) do
            if type(win) == "table" then
                MergeFeedEntry(bucket.feed, {
                    game   = win.game,
                    player = win.player,
                    mult   = win.mult,
                    profit = win.profit,
                    ts     = win.ts or 0,
                    hash   = win.hash or HashString32("legacy:" .. idx .. ":" .. tostring(win.player) .. ":" .. tostring(win.profit)),
                })
            end
        end
    end

    db.clanRecords = nil
    db.clanFeed = nil
    db.migratedToAccountDB = true
end

-- ============================================================================
-- Guild Roster Cache & Guild State Verification
-- ============================================================================
function ns.RefreshGuildRosterCache()
    guildRosterCache = {}
    guildFormattedNameMap = {}
    if not IsInGuild or not IsInGuild() then return end
    local numTotal = GetNumGuildMembers and GetNumGuildMembers() or 0
    for i = 1, numTotal do
        local name, _, _, _, _, _, publicNote = GetGuildRosterInfo(i)
        if name then
            local stripped = ns.StripRealm(name)
            local shortKey = Ambiguate and Ambiguate(name, "short") or stripped
            guildRosterCache[shortKey] = true
            guildRosterCache[stripped] = true

            if string.find(stripped, "[%s_]") then
                guildFormattedNameMap[shortKey] = ns.FormatPlayerName(stripped)
            elseif publicNote and string.match(publicNote, "^%a+$") then
                guildFormattedNameMap[shortKey] = ns.FormatPlayerName(stripped, publicNote)
            else
                guildFormattedNameMap[shortKey] = ns.FormatPlayerName(stripped)
            end
        end
    end
    local rawSelf = UnitName("player")
    if rawSelf then
        guildRosterCache[ns.StripRealm(rawSelf)] = true
    end
end

function ns.VerifyAndSyncGuildState()
    local db = ns.db
    if not db then return false end
    if ns.EnsureGameRecords then ns.EnsureGameRecords(db) end

    if not IsInGuild or not IsInGuild() then
        activeGuildName = ""
        activeBucket = nil
        if db.guildName ~= "" then
            db.guildName = ""
        end
        return false
    end

    local currentGuild = GetGuildInfo("player")
    if not currentGuild or currentGuild == "" then
        if C_GuildInfo and C_GuildInfo.GuildRoster then
            C_GuildInfo.GuildRoster()
        end
        return false
    end

    ns.RefreshGuildRosterCache()
    activeGuildName = currentGuild
    activeBucket = EnsureGuildBucket(currentGuild)
    MigrateLegacyCharacterRecords(db, activeBucket, currentGuild)

    local myDisplay = ns.GetMyFormattedName()

    if db.guildName ~= currentGuild then
        db.guildName = currentGuild
        local cleanBetLog = {}
        for _, entry in ipairs(db.betLog or {}) do
            if entry.isSelf or entry.player == myDisplay then
                entry.player = myDisplay
                table.insert(cleanBetLog, entry)
            end
        end
        db.betLog = cleanBetLog
    end

    local nowTs = db.balanceTs or (GetServerTime and GetServerTime() or 0)
    local seq   = db.balanceSeq or 1
    MergeLiveEntry(activeBucket.records, myDisplay, db.credits or 0, nowTs, seq)

    if (db.credits or 0) > (db.peakBalance or 0) then
        db.peakBalance = db.credits
    end
    if (db.peakBalance or 0) > 0 then
        MergePeakEntry(activeBucket.records, myDisplay, db.peakBalance)
    end

    for _, info in ipairs(ns.GameOrder) do
        local rec = db.gameRecords and db.gameRecords[info.id]
        if rec and ((rec.mult or 0) > 0 or (rec.payout or 0) > 0) then
            MergeGameEntry(activeBucket.records, info.id, myDisplay, rec.mult or 0, rec.payout or 0)
        end
    end

    return true
end

-- ============================================================================
-- Canonical Board Snapshots, Hashes & Compact Serialization
-- ============================================================================
local function GetSortedBoardTop(records, feed, boardCode, limit)
    if boardCode == "F" then
        local out = {}
        local count = math.min(limit or FEED_SYNC_N, #(feed or {}))
        for i = 1, count do
            table.insert(out, feed[i])
        end
        return out
    end

    if boardCode == "L" or boardCode == "P" then
        local boardName = (boardCode == "L") and "LIVE" or "PEAK"
        local board = records and records[boardName] or {}
        local sorted = {}
        for playerName, rec in pairs(board) do
            if type(rec) == "table" and rec.val ~= nil then
                if boardCode == "L" or (rec.val or 0) > 0 then
                    table.insert(sorted, {
                        name = ns.FormatPlayerName(playerName),
                        val  = rec.val or 0,
                        ts   = rec.ts or 0,
                        seq  = rec.seq or 0,
                    })
                end
            end
        end
        table.sort(sorted, function(a, b)
            if a.val == b.val then return a.name < b.name end
            return a.val > b.val
        end)
        if limit and #sorted > limit then
            local trimmed = {}
            for i = 1, limit do trimmed[i] = sorted[i] end
            return trimmed
        end
        return sorted
    end

    local gameId = CODE_TO_GAME[boardCode]
    local board = gameId and records and records[gameId] or {}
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
    local isMultRanked = (gameId == "CRASH" or gameId == "HILO")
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
    if limit and #sorted > limit then
        local trimmed = {}
        for i = 1, limit do trimmed[i] = sorted[i] end
        return trimmed
    end
    return sorted
end

local function ComputeBoardHash(boardCode)
    local records = ns.GetActiveClanRecords()
    local feed    = ns.GetActiveClanFeed()
    local limit   = (boardCode == "F") and FEED_SYNC_N or SYNC_TOP_N
    local items   = GetSortedBoardTop(records, feed, boardCode, limit)
    if #items == 0 then
        return HashString32("EMPTY:" .. boardCode)
    end

    local parts = {}
    if boardCode == "L" then
        for _, item in ipairs(items) do
            table.insert(parts, item.name .. "," .. ToCents(item.val) .. "," .. (item.ts or 0) .. "," .. (item.seq or 0))
        end
    elseif boardCode == "P" then
        for _, item in ipairs(items) do
            table.insert(parts, item.name .. "," .. ToCents(item.val))
        end
    elseif boardCode == "F" then
        for _, item in ipairs(items) do
            local gCode = GAME_TO_CODE[ns.NormalizeGameId(item.game)] or "C"
            table.insert(parts, gCode .. "," .. (item.player or "?") .. "," .. ToCents(item.mult) .. "," .. ToCents(item.profit) .. "," .. (item.ts or 0) .. "," .. string.sub(item.hash or "", 1, 8))
        end
    else
        for _, item in ipairs(items) do
            table.insert(parts, item.name .. "," .. ToCents(item.mult) .. "," .. ToCents(item.payout))
        end
    end
    return HashString32(table.concat(parts, ";"))
end

local function IsBoardNonEmpty(boardCode)
    local records = ns.GetActiveClanRecords()
    local feed    = ns.GetActiveClanFeed()
    if boardCode == "F" then
        return #(feed or {}) > 0
    elseif boardCode == "L" then
        return next(records.LIVE or {}) ~= nil
    elseif boardCode == "P" then
        return next(records.PEAK or {}) ~= nil
    end
    local gameId = CODE_TO_GAME[boardCode]
    return gameId and next(records[gameId] or {}) ~= nil
end

local function BuildDigestPayload()
    local parts = {}
    for _, code in ipairs(BOARD_CODES) do
        table.insert(parts, code .. "=" .. ComputeBoardHash(code))
    end
    return "DIG:" .. tostring(ns.DB_SEASON) .. ":" .. table.concat(parts, ",")
end

local function SerializeBoardPayload(boardCode, extraLiveNames)
    local records = ns.GetActiveClanRecords()
    local feed    = ns.GetActiveClanFeed()
    local entries = {}

    if boardCode == "L" then
        local included = {}
        local top = GetSortedBoardTop(records, feed, "L", SYNC_TOP_N)
        for _, item in ipairs(top) do
            included[item.name] = item
            table.insert(entries, string.format("%s,%s,%s,%s",
                item.name, EncodeB36(ToCents(item.val)), EncodeB36(item.ts or 0), EncodeB36(item.seq or 0)))
        end

        -- Include recently updated non-Top-5 balances so balance drops propagate proactively
        local byRecency = {}
        for playerName, rec in pairs(records.LIVE or {}) do
            if type(rec) == "table" and rec.val ~= nil then
                local disp = ns.FormatPlayerName(playerName)
                if not included[disp] and (rec.ts or 0) > 0 then
                    table.insert(byRecency, {
                        name = disp,
                        val  = rec.val or 0,
                        ts   = rec.ts or 0,
                        seq  = rec.seq or 0,
                    })
                end
            end
        end
        table.sort(byRecency, function(a, b)
            if a.ts ~= b.ts then return a.ts > b.ts end
            if a.seq ~= b.seq then return a.seq > b.seq end
            return a.name < b.name
        end)
        for i = 1, math.min(LIVE_RECENT_EXTRA, #byRecency) do
            local item = byRecency[i]
            included[item.name] = item
            table.insert(entries, string.format("%s,%s,%s,%s",
                item.name, EncodeB36(ToCents(item.val)), EncodeB36(item.ts), EncodeB36(item.seq)))
        end

        -- Include any specific ghost-leader names whose stale entries need eviction
        if type(extraLiveNames) == "table" then
            for name, _ in pairs(extraLiveNames) do
                local disp = ns.FormatPlayerName(name)
                local rec = records.LIVE and records.LIVE[disp]
                if rec and rec.val ~= nil and not included[disp] then
                    included[disp] = rec
                    table.insert(entries, string.format("%s,%s,%s,%s",
                        disp, EncodeB36(ToCents(rec.val)), EncodeB36(rec.ts or 0), EncodeB36(rec.seq or 0)))
                end
            end
        end

    elseif boardCode == "P" then
        local top = GetSortedBoardTop(records, feed, "P", SYNC_TOP_N)
        for _, item in ipairs(top) do
            table.insert(entries, string.format("%s,%s", item.name, EncodeB36(ToCents(item.val))))
        end

    elseif boardCode == "F" then
        local top = GetSortedBoardTop(records, feed, "F", FEED_SYNC_N)
        for _, item in ipairs(top) do
            local gCode = GAME_TO_CODE[ns.NormalizeGameId(item.game)] or "C"
            local hash8 = string.sub(SanitizeHashToken(item.hash, ""), 1, 8)
            table.insert(entries, string.format("%s,%s,%s,%s,%s,%s",
                gCode,
                item.player or "Unknown",
                EncodeB36(ToCents(item.mult)),
                EncodeB36(ToCents(item.profit)),
                EncodeB36(item.ts or 0),
                hash8))
        end

    else
        local top = GetSortedBoardTop(records, feed, boardCode, SYNC_TOP_N)
        for _, item in ipairs(top) do
            table.insert(entries, string.format("%s,%s,%s",
                item.name, EncodeB36(ToCents(item.mult)), EncodeB36(ToCents(item.payout))))
        end
    end

    return "LB:" .. tostring(ns.DB_SEASON) .. ":" .. boardCode .. ":" .. table.concat(entries, ";")
end

-- ============================================================================
-- Paced Outbound Queue, Chunking/Reassembly & Jittered Reply Scheduler
-- ============================================================================
local function RawSendGuildMessage(payload)
    if not IsInGuild or not IsInGuild() then return end
    if not C_ChatInfo or not C_ChatInfo.SendAddonMessage then return end
    if #payload > 255 then return end
    C_ChatInfo.SendAddonMessage(ns.ADDON_PREFIX, payload, "GUILD")
end

local function EnqueueGuildMessage(payload, dedupKey)
    if not payload or payload == "" then return end
    if not ns.VerifyAndSyncGuildState() then return end

    if dedupKey then
        for i = #outboundQueue, 1, -1 do
            if outboundQueue[i].key == dedupKey then
                table.remove(outboundQueue, i)
            end
        end
    end

    if #payload <= MAX_PACKET_LEN then
        table.insert(outboundQueue, { msg = payload, key = dedupKey })
        return
    end

    outboundChunkId = (outboundChunkId % 46655) + 1
    local idTok = EncodeB36(outboundChunkId)
    local totalLen = #payload
    local chunks = {}
    local pos = 1
    while pos <= totalLen do
        local slice = string.sub(payload, pos, pos + CHUNK_SLICE_LEN - 1)
        table.insert(chunks, slice)
        pos = pos + CHUNK_SLICE_LEN
    end
    local total = #chunks
    for idx, slice in ipairs(chunks) do
        local pkt = string.format("CH:%s:%d/%d:%s", idTok, idx, total, slice)
        if #pkt <= 255 then
            table.insert(outboundQueue, { msg = pkt, key = dedupKey })
        end
    end
end

local function ScheduleBoardReply(boardCode, extraLiveNames)
    if not IsBoardNonEmpty(boardCode) then return end
    local now = GetTime()
    local hasUrgentExtras = (boardCode == "L" and type(extraLiveNames) == "table" and next(extraLiveNames) ~= nil)
    local lastSent = lastSentBoardTime[boardCode] or 0
    if not hasUrgentExtras and (now - lastSent) < BOARD_COOLDOWN then
        return
    end

    local delay = 0.4 + ns.NextRandomFloat() * 2.0
    local targetTime = now + delay
    local existing = pendingReplies[boardCode]
    if existing then
        if targetTime < existing.fireAt then
            existing.fireAt = targetTime
        end
        if hasUrgentExtras then
            existing.extraLiveNames = existing.extraLiveNames or {}
            for name, _ in pairs(extraLiveNames) do
                existing.extraLiveNames[name] = true
            end
        end
    else
        local extrasCopy = nil
        if hasUrgentExtras then
            extrasCopy = {}
            for name, _ in pairs(extraLiveNames) do
                extrasCopy[name] = true
            end
        end
        pendingReplies[boardCode] = {
            fireAt         = targetTime,
            extraLiveNames = extrasCopy,
        }
    end
end

local function CancelBoardReply(boardCode)
    pendingReplies[boardCode] = nil
end

-- ============================================================================
-- Gossip Sync Handlers & Legacy v2.5.2 Compatibility
-- ============================================================================
local function HandleDigestMessage(rest)
    local seasonStr, hashList = string.match(rest, "^([^:]+):(.*)$")
    if tonumber(seasonStr) ~= ns.DB_SEASON or not hashList then return end

    local now = GetTime()
    for code, remoteHash in string.gmatch(hashList, "(%u)=([%x]+)") do
        if IsBoardNonEmpty(code) then
            local localHash = ComputeBoardHash(code)
            if localHash ~= remoteHash and (now - (lastObservedBoardTime[code] or 0)) >= DIGEST_COOLDOWN then
                ScheduleBoardReply(code)
            end
        end
    end
end

local function CheckIfLocalTopHasBetter(boardCode, seenKeys, worstIncoming)
    local records = ns.GetActiveClanRecords()
    local feed    = ns.GetActiveClanFeed()
    local limit   = (boardCode == "F") and FEED_SYNC_N or SYNC_TOP_N
    local localTop = GetSortedBoardTop(records, feed, boardCode, limit)
    if #localTop == 0 then return false end

    if boardCode == "L" then
        for _, item in ipairs(localTop) do
            if not seenKeys[item.name] then
                if not worstIncoming or item.val > worstIncoming.val then
                    return true
                end
            end
        end
        return false
    elseif boardCode == "P" then
        for _, item in ipairs(localTop) do
            if not seenKeys[item.name] then
                if not worstIncoming or item.val > worstIncoming.val then
                    return true
                end
            end
        end
        return false
    elseif boardCode == "F" then
        for _, item in ipairs(localTop) do
            local key = item.hash or ""
            if not seenKeys[key] then
                if not worstIncoming or (item.ts or 0) > (worstIncoming.ts or 0) then
                    return true
                end
            end
        end
        return false
    else
        local gameId = CODE_TO_GAME[boardCode]
        for _, item in ipairs(localTop) do
            if not seenKeys[item.name] then
                if not worstIncoming or ns.IsBetterGameRecord(gameId, item.mult, item.payout, worstIncoming) then
                    return true
                end
            end
        end
        return false
    end
end

local function HandleBoardMessage(rest)
    local seasonStr, boardCode, body = string.match(rest, "^([^:]+):(%u):(.*)$")
    if tonumber(seasonStr) ~= ns.DB_SEASON or not boardCode or not activeBucket then return end

    lastObservedBoardTime[boardCode] = GetTime()

    local records = activeBucket.records
    local feed    = activeBucket.feed
    local anyLocalUpdated = false
    local localWasBetter  = false
    local ghostFixNames   = {}
    local seenKeys        = {}
    local incomingCount   = 0
    local worstIncoming   = nil

    if body and body ~= "" then
        for token in string.gmatch(body, "([^;]+)") do
            if boardCode == "L" then
                local rawName, valB36, tsB36, seqB36 = string.match(token, "^([^,]+),([^,]+),([^,]+),([^,]+)$")
                local dispName = SanitizeWireName(rawName)
                local valCents = DecodeB36(valB36)
                local ts       = DecodeB36(tsB36)
                local seq      = DecodeB36(seqB36)
                if dispName and valCents and ts and seq then
                    local val = FromCents(valCents)
                    local status = MergeLiveEntry(records, dispName, val, ts, seq)
                    if status == "UPDATED" then
                        anyLocalUpdated = true
                    elseif status == "LOCAL_NEWER" then
                        localWasBetter = true
                        ghostFixNames[dispName] = true
                    end
                    seenKeys[dispName] = true
                    incomingCount = incomingCount + 1
                    if incomingCount <= SYNC_TOP_N then
                        if not worstIncoming or val < worstIncoming.val then
                            worstIncoming = { val = val }
                        end
                    end
                end

            elseif boardCode == "P" then
                local rawName, valB36 = string.match(token, "^([^,]+),([^,]+)$")
                local dispName = SanitizeWireName(rawName)
                local valCents = DecodeB36(valB36)
                if dispName and valCents then
                    local val = FromCents(valCents)
                    local status = MergePeakEntry(records, dispName, val)
                    if status == "UPDATED" then
                        anyLocalUpdated = true
                    elseif status == "LOCAL_NEWER" then
                        localWasBetter = true
                    end
                    seenKeys[dispName] = true
                    incomingCount = incomingCount + 1
                    if not worstIncoming or val < worstIncoming.val then
                        worstIncoming = { val = val }
                    end
                end

            elseif boardCode == "F" then
                local gCode, rawName, multB36, payB36, tsB36, hashTok =
                    string.match(token, "^([^,]+),([^,]+),([^,]+),([^,]+),([^,]+),([^,]*)$")
                local gameId = CODE_TO_GAME[gCode]
                local dispName = SanitizeWireName(rawName)
                local multCents = DecodeB36(multB36)
                local payCents  = DecodeB36(payB36)
                local ts        = DecodeB36(tsB36)
                if gameId and dispName and multCents and payCents and ts then
                    local multVal = FromCents(multCents)
                    local payVal  = FromCents(payCents)
                    local inserted = MergeFeedEntry(feed, {
                        game   = gameId,
                        player = dispName,
                        mult   = multVal,
                        profit = payVal,
                        ts     = ts,
                        hash   = hashTok,
                    })
                    if inserted then
                        anyLocalUpdated = true
                    end
                    local key = SanitizeHashToken(hashTok, gameId .. ":" .. dispName .. ":" .. multCents .. ":" .. payCents .. ":" .. ts)
                    seenKeys[key] = true
                    incomingCount = incomingCount + 1
                    if not worstIncoming or ts < worstIncoming.ts then
                        worstIncoming = { ts = ts }
                    end
                end

            else
                local gameId = CODE_TO_GAME[boardCode]
                if gameId then
                    local rawName, multB36, payB36 = string.match(token, "^([^,]+),([^,]+),([^,]+)$")
                    local dispName  = SanitizeWireName(rawName)
                    local multCents = DecodeB36(multB36)
                    local payCents  = DecodeB36(payB36)
                    if dispName and multCents and payCents then
                        local multVal = FromCents(multCents)
                        local payVal  = FromCents(payCents)
                        local status = MergeGameEntry(records, gameId, dispName, multVal, payVal)
                        if status == "UPDATED" then
                            anyLocalUpdated = true
                        elseif status == "LOCAL_NEWER" then
                            localWasBetter = true
                        end
                        seenKeys[dispName] = true
                        incomingCount = incomingCount + 1
                        if not worstIncoming or ns.IsBetterGameRecord(gameId, worstIncoming.mult, worstIncoming.payout, { mult = multVal, payout = payVal }) then
                            worstIncoming = { mult = multVal, payout = payVal }
                        end
                    end
                end
            end
        end
    end

    local cap = (boardCode == "F") and FEED_SYNC_N or SYNC_TOP_N
    if incomingCount < cap then
        worstIncoming = nil
    end
    if not localWasBetter and CheckIfLocalTopHasBetter(boardCode, seenKeys, worstIncoming) then
        localWasBetter = true
    end

    if localWasBetter then
        ScheduleBoardReply(boardCode, ghostFixNames)
    else
        CancelBoardReply(boardCode)
    end

    if anyLocalUpdated then
        if boardCode == "F" and ns.RefreshHub then
            ns.RefreshHub()
        elseif ns.RefreshClanDrawer then
            ns.RefreshClanDrawer()
        end
    end
end

local function ProcessGuildCommand(strippedSender, message)
    local db = ns.db
    if not db or not activeBucket then return end

    local cmd, rest = string.match(message, "^([^:]+):?(.*)$")
    if not cmd then return end

    if cmd == "DIG" then
        HandleDigestMessage(rest)

    elseif cmd == "LB" then
        HandleBoardMessage(rest)

    elseif cmd == "SYNC_REQ" then
        local now = GetTime()
        if (now - lastSyncReplyTime) >= 2.0 then
            lastSyncReplyTime = now
            ns.BroadcastMyBestRecords()
        end
        if (now - lastDigestReplyTime) >= 5.0 then
            lastDigestReplyTime = now
            EnqueueGuildMessage(BuildDigestPayload(), "DIG")
        end

    elseif cmd == "BAL" then
        local liveStr, peakStr, customDisplay = string.match(rest, "^([^:]+):([^:]+):?(.*)$")
        if not liveStr then return end
        local displayKey = (customDisplay and customDisplay ~= "")
            and ns.FormatPlayerName(customDisplay)
            or ns.FormatPlayerName(strippedSender)
        local nowTs = GetServerTime and GetServerTime() or 0
        MergeLiveEntry(activeBucket.records, displayKey, tonumber(liveStr), nowTs, 0)
        MergePeakEntry(activeBucket.records, displayKey, tonumber(peakStr) or 0)
        if ns.RefreshClanDrawer then ns.RefreshClanDrawer() end

    elseif cmd == "SYNC_REP" then
        local liveStr, peakStr, cPair, bPair, rPair, pPair, hPair, customDisplay =
            string.match(rest, "^([^:]+):([^:]+):([^:,]+,[^:]+):([^:,]+,[^:]+):([^:,]+,[^:]+):([^:,]+,[^:]+):([^:,]+,[^:]+):?(.*)$")
        if not liveStr then
            liveStr, peakStr, cPair, bPair, rPair, pPair, customDisplay =
                string.match(rest, "^([^:]+):([^:]+):([^:,]+,[^:]+):([^:,]+,[^:]+):([^:,]+,[^:]+):([^:,]+,[^:]+):?(.*)$")
            hPair = nil
        end
        if not liveStr then return end

        local displayKey = (customDisplay and customDisplay ~= "")
            and ns.FormatPlayerName(customDisplay)
            or ns.FormatPlayerName(strippedSender)
        local nowTs = GetServerTime and GetServerTime() or 0

        MergeLiveEntry(activeBucket.records, displayKey, tonumber(liveStr), nowTs, 0)
        MergePeakEntry(activeBucket.records, displayKey, tonumber(peakStr) or 0)

        local pairsMap = {
            CRASH     = cPair,
            BLACKJACK = bPair,
            ROULETTE  = rPair,
            POKER     = pPair,
            HILO      = hPair,
        }
        for gid, pairStr in pairs(pairsMap) do
            if pairStr then
                local mStr, pStr = string.match(pairStr, "^([^,]+),([^,]+)$")
                MergeGameEntry(activeBucket.records, gid, displayKey, tonumber(mStr) or 0, tonumber(pStr) or 0)
            end
        end

        if ns.RefreshClanDrawer then ns.RefreshClanDrawer() end

    elseif cmd == "WIN" then
        local gameRaw, betStr, multStr, profStr, bestMStr, bestPStr, liveStr, peakStr, hashStr, customDisplay =
            string.match(rest, "^([^:]+):([^:]+):([^:]+):([^:]+):([^:]+):([^:]+):([^:]+):([^:]+):([^:]*):?(.*)$")
        if not gameRaw then return end
        if hashStr and hashStr ~= "" and sentRoundHashes[hashStr] then return end

        local gameId   = ns.NormalizeGameId(gameRaw)
        local gameTag  = ns.GetGameTag(gameId)
        local betAmt   = tonumber(betStr) or 0
        local multVal  = tonumber(multStr) or 0
        local profVal  = tonumber(profStr) or 0
        local bestMult = tonumber(bestMStr) or multVal
        local bestPay  = tonumber(bestPStr) or profVal
        local liveVal  = tonumber(liveStr)
        local peakVal  = tonumber(peakStr) or 0
        local displayKey = (customDisplay and customDisplay ~= "")
            and ns.FormatPlayerName(customDisplay)
            or ns.FormatPlayerName(strippedSender)

        if multVal > 0 or profVal > 0 then
            local nowTs = GetServerTime and GetServerTime() or 0
            MergeLiveEntry(activeBucket.records, displayKey, liveVal, nowTs, 0)
            MergePeakEntry(activeBucket.records, displayKey, peakVal)
            MergeGameEntry(activeBucket.records, gameId, displayKey, bestMult, bestPay)

            MergeFeedEntry(activeBucket.feed, {
                game   = gameId,
                player = displayKey,
                mult   = multVal,
                profit = profVal,
                ts     = nowTs,
                hash   = hashStr,
            })

            table.insert(db.betLog, 1, {
                game   = gameId,
                tag    = gameTag,
                player = displayKey,
                isSelf = false,
                bet    = betAmt,
                mult   = multVal,
                profit = profVal,
                won    = true,
                hash   = hashStr or "GuildSync",
            })
            while #db.betLog > 30 do
                table.remove(db.betLog)
            end

            if ns.RefreshHub then ns.RefreshHub() end
        end

    elseif cmd == "LOSS" then
        local gameRaw, betStr, multStr, liveStr, peakStr, hashStr, customDisplay =
            string.match(rest, "^([^:]+):([^:]+):([^:]+):([^:]+):([^:]+):([^:]*):?(.*)$")
        if not gameRaw then return end
        if hashStr and hashStr ~= "" and sentRoundHashes[hashStr] then return end

        local gameId  = ns.NormalizeGameId(gameRaw)
        local gameTag = ns.GetGameTag(gameId)
        local betAmt  = tonumber(betStr) or 0
        local multVal = tonumber(multStr) or 1.00
        local liveVal = tonumber(liveStr)
        local peakVal = tonumber(peakStr) or 0
        local displayKey = (customDisplay and customDisplay ~= "")
            and ns.FormatPlayerName(customDisplay)
            or ns.FormatPlayerName(strippedSender)

        if betAmt > 0 then
            local nowTs = GetServerTime and GetServerTime() or 0
            MergeLiveEntry(activeBucket.records, displayKey, liveVal, nowTs, 0)
            MergePeakEntry(activeBucket.records, displayKey, peakVal)

            table.insert(db.betLog, 1, {
                game   = gameId,
                tag    = gameTag,
                player = displayKey,
                isSelf = false,
                bet    = betAmt,
                mult   = multVal,
                profit = 0,
                won    = false,
                hash   = hashStr or "GuildSync",
            })
            while #db.betLog > 30 do
                table.remove(db.betLog)
            end
            if ns.RefreshHub then ns.RefreshHub() end
        end
    end
end

function ns.HandleIncomingGuildPacket(prefix, message, channel, sender)
    if prefix ~= ns.ADDON_PREFIX or channel ~= "GUILD" then return end
    if not ns.VerifyAndSyncGuildState() then return end
    if ns.IsSelfSender(sender) then return end

    local strippedSender = ns.StripRealm(sender)
    local shortSender = Ambiguate and Ambiguate(sender, "short") or strippedSender
    if not strippedSender or strippedSender == "" then return end

    if next(guildRosterCache) ~= nil and not (guildRosterCache[shortSender] or guildRosterCache[strippedSender]) then
        ns.RefreshGuildRosterCache()
        if next(guildRosterCache) ~= nil and not (guildRosterCache[shortSender] or guildRosterCache[strippedSender]) then
            return
        end
    end

    if string.sub(message, 1, 3) == "CH:" then
        local idTok, idxStr, totStr, slice = string.match(message, "^CH:([^:]+):(%d+)/(%d+):(.*)$")
        local idx = tonumber(idxStr)
        local tot = tonumber(totStr)
        if not idTok or not idx or not tot or tot < 1 or tot > 32 or idx < 1 or idx > tot then
            return
        end
        local bufKey = strippedSender .. ":" .. idTok
        local buf = chunkBuffers[bufKey]
        if not buf or buf.total ~= tot then
            buf = {
                total    = tot,
                received = 0,
                parts    = {},
                expires  = GetTime() + CHUNK_TIMEOUT,
            }
            chunkBuffers[bufKey] = buf
        end
        if not buf.parts[idx] then
            buf.parts[idx] = slice
            buf.received = buf.received + 1
        end
        if buf.received >= buf.total then
            chunkBuffers[bufKey] = nil
            local fullMsg = table.concat(buf.parts)
            ProcessGuildCommand(strippedSender, fullMsg)
        end
        return
    end

    ProcessGuildCommand(strippedSender, message)
end

-- ============================================================================
-- Public Broadcast & Sync API
-- ============================================================================
function ns.SendGuildPacket(payload)
    if not ns.VerifyAndSyncGuildState() then return end
    if not payload or payload == "" then return end
    if #payload <= MAX_PACKET_LEN then
        RawSendGuildMessage(payload)
    else
        EnqueueGuildMessage(payload)
    end
end

function ns.BroadcastLiveBalance()
    local db = ns.db
    if not db then return end
    local myDisplay = ns.GetMyFormattedName()
    local msg = string.format("BAL:%.2f:%.2f:%s",
        db.credits or 0,
        db.peakBalance or db.credits or ns.STARTING_CREDITS,
        myDisplay
    )
    ns.SendGuildPacket(msg)
end

function ns.BroadcastMyBestRecords()
    local db = ns.db
    if not db then return end
    if ns.EnsureGameRecords then ns.EnsureGameRecords(db) end
    local myDisplay = ns.GetMyFormattedName()
    local c = db.gameRecords.CRASH
    local b = db.gameRecords.BLACKJACK
    local r = db.gameRecords.ROULETTE
    local p = db.gameRecords.POKER
    local h = db.gameRecords.HILO
    local msg = string.format(
        "SYNC_REP:%.2f:%.2f:%.2f,%.2f:%.2f,%.2f:%.2f,%.2f:%.2f,%.2f:%.2f,%.2f:%s",
        db.credits or 0,
        db.peakBalance or ns.STARTING_CREDITS,
        c.mult or 0, c.payout or 0,
        b.mult or 0, b.payout or 0,
        r.mult or 0, r.payout or 0,
        p.mult or 0, p.payout or 0,
        h.mult or 0, h.payout or 0,
        myDisplay
    )
    ns.SendGuildPacket(msg)
end

function ns.RequestGuildLeaderboardSync(force)
    local now = GetTime()
    local cooldown = force and 2.0 or 5.0
    if (now - lastSyncRequestTime) < cooldown then return end
    lastSyncRequestTime = now

    if C_GuildInfo and C_GuildInfo.GuildRoster then
        C_GuildInfo.GuildRoster()
    end
    if not ns.VerifyAndSyncGuildState() then return end

    EnqueueGuildMessage(BuildDigestPayload(), "DIG")
    ns.SendGuildPacket("SYNC_REQ")
    ns.BroadcastMyBestRecords()
end

-- ============================================================================
-- Background Scheduler (Pure Lua OnUpdate: Send Queue + Jitter Replies)
-- ============================================================================
local SyncFrame = CreateFrame("Frame", "VoidCasinoSyncFrame", UIParent)
SyncFrame:SetScript("OnUpdate", function(self, elapsed)
    if #outboundQueue == 0 and next(pendingReplies) == nil and next(chunkBuffers) == nil then
        return
    end

    local now = GetTime()

    for code, entry in pairs(pendingReplies) do
        if now >= entry.fireAt then
            pendingReplies[code] = nil
            if ns.VerifyAndSyncGuildState() and IsBoardNonEmpty(code) then
                lastSentBoardTime[code] = now
                EnqueueGuildMessage(SerializeBoardPayload(code, entry.extraLiveNames), "LB:" .. code)
            end
        end
    end

    sendElapsed = sendElapsed + elapsed
    if sendElapsed >= SEND_INTERVAL and #outboundQueue > 0 then
        sendElapsed = 0
        local item = table.remove(outboundQueue, 1)
        if item and item.msg then
            RawSendGuildMessage(item.msg)
        end
    elseif #outboundQueue == 0 then
        sendElapsed = SEND_INTERVAL
    end

    cleanupElapsed = cleanupElapsed + elapsed
    if cleanupElapsed >= 5.0 then
        cleanupElapsed = 0
        for key, buf in pairs(chunkBuffers) do
            if now >= buf.expires then
                chunkBuffers[key] = nil
            end
        end
    end
end)
