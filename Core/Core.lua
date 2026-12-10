-- ============================================================================
-- VoidCasino - Core/Core.lua
-- PRNG, Formatting, Registries, Unified Bankroll, PvP Escrow & Addon Events
-- ============================================================================

local ADDON_NAME, ns = ...

local EventFrame = CreateFrame("Frame", "VoidCasinoEventFrame", UIParent)

-- Unified Bankroll Constants
ns.STARTING_CREDITS = 1000
ns.REFILL_COOLDOWN  = 3600 -- 1 hour (3600 seconds) when balance hits 0
ns.DB_SEASON        = 1    -- Increment to perform a clean one-time wipe across clients

-- Solo Game Module Registry & Leaderboard Definitions
ns.GameOrder = {
    { id = "CRASH",     label = "Crash",       tag = "Crash" },
    { id = "BLACKJACK", label = "Blackjack",   tag = "BJ" },
    { id = "ROULETTE",  label = "Roulette",    tag = "Roul" },
    { id = "POKER",     label = "Video Poker", tag = "Poker" },
    { id = "HILO",      label = "Hi-Lo",       tag = "HiLo" },
    { id = "CRAPS",     label = "Craps",       tag = "Craps" },
    { id = "MINES",     label = "Mines",       tag = "Mines" },
}

ns.LeaderboardTabs = {
    { id = "OVERALL",   short = "Hub",   title = "Top 5 — Current Balance",     feedTitle = "Top 5 — All-Time Peak Credits" },
    { id = "CRASH",     short = "Crash", title = "Crash — Highest Cashout",     feedTitle = "Recent Crash Wins" },
    { id = "BLACKJACK", short = "BJ",    title = "Blackjack — Biggest Win",     feedTitle = "Recent Blackjack Wins" },
    { id = "ROULETTE",  short = "Roul",  title = "Roulette — Biggest Spin Win", feedTitle = "Recent Roulette Wins" },
    { id = "POKER",     short = "Poker", title = "Video Poker — Biggest Win",   feedTitle = "Recent Video Poker Wins" },
    { id = "HILO",      short = "HiLo",  title = "Hi-Lo — Highest Multiplier",  feedTitle = "Recent Hi-Lo Wins" },
    { id = "CRAPS",     short = "Craps", title = "Craps — Biggest Win",         feedTitle = "Recent Craps Wins" },
    { id = "MINES",     short = "Mines", title = "Mines — Highest Multiplier",  feedTitle = "Mines — Biggest Payout" },
}

ns.Games    = ns.Games or {}
ns.PvPOrder = ns.PvPOrder or {}
ns.PvPModes = ns.PvPModes or {}

function ns.RegisterGame(id, moduleTable)
    ns.Games[id] = moduleTable
end

function ns.NormalizeGameId(raw)
    if not raw then return "CRASH" end
    local up = string.upper(tostring(raw))
    if up == "CRASH" then return "CRASH" end
    if up == "BJ" or up == "BLACKJACK" then return "BLACKJACK" end
    if up == "ROUL" or up == "ROULETTE" then return "ROULETTE" end
    if up == "POKER" or up == "VIDEO POKER" then return "POKER" end
    if up == "HILO" or up == "HI-LO" or up == "HI LO" then return "HILO" end
    if up == "CRAPS" or up == "DICE" then return "CRAPS" end
    if up == "MINES" or up == "MINE" or up == "MINESWEEPER" then return "MINES" end
    return "CRASH"
end

function ns.GetGameTag(gameId)
    local norm = ns.NormalizeGameId(gameId)
    for _, info in ipairs(ns.GameOrder) do
        if info.id == norm then return info.tag end
    end
    return "Crash"
end

local function CreateEmptyGameRecords()
    return {
        CRASH     = { mult = 0, payout = 0 },
        BLACKJACK = { mult = 0, payout = 0 },
        ROULETTE  = { mult = 0, payout = 0 },
        POKER     = { mult = 0, payout = 0 },
        HILO      = { mult = 0, payout = 0 },
        CRAPS     = { mult = 0, payout = 0 },
        MINES     = { mult = 0, payout = 0 },
        MINES_PAY = { mult = 0, payout = 0 },
    }
end

function ns.EnsureGameRecords(targetDb)
    if type(targetDb.gameRecords) ~= "table" then
        targetDb.gameRecords = CreateEmptyGameRecords()
    end
    for _, info in ipairs(ns.GameOrder) do
        if type(targetDb.gameRecords[info.id]) ~= "table" then
            targetDb.gameRecords[info.id] = { mult = 0, payout = 0 }
        end
    end
    if type(targetDb.gameRecords.MINES_PAY) ~= "table" then
        targetDb.gameRecords.MINES_PAY = { mult = 0, payout = 0 }
    end
end

function ns.EnsurePvPData(targetDb)
    if type(targetDb) ~= "table" then return end
    if type(targetDb.pvpStats) ~= "table" then
        targetDb.pvpStats = {}
    end
    targetDb.pvpStats.wins       = targetDb.pvpStats.wins or 0
    targetDb.pvpStats.losses     = targetDb.pvpStats.losses or 0
    targetDb.pvpStats.draws      = targetDb.pvpStats.draws or 0
    targetDb.pvpStats.netProfit  = targetDb.pvpStats.netProfit or 0
    targetDb.pvpStats.streak     = targetDb.pvpStats.streak or 0
    targetDb.pvpStats.bestStreak = targetDb.pvpStats.bestStreak or 0

    if type(targetDb.settings) ~= "table" then
        targetDb.settings = {}
    end
    if targetDb.settings.pvpChallengeNotify ~= "TOAST" and targetDb.settings.pvpChallengeNotify ~= "CHAT" then
        targetDb.settings.pvpChallengeNotify = "TOAST"
    end
    if targetDb.settings.showMinimapButton == nil then
        targetDb.settings.showMinimapButton = true
    end
    if type(targetDb.settings.minimapAngle) ~= "number" then
        targetDb.settings.minimapAngle = 220
    end
end

-- ============================================================================
-- Deterministic 32-Bit PRNG & Hash Mixer (Pure Lua 5.1)
-- ============================================================================
local prngState = 1337

function ns.MixSeed(seedVal)
    local s = math.floor(math.abs(seedVal)) % 2147483647
    if s == 0 then s = 987654321 end
    s = (s * 48271) % 2147483647
    return s
end

function ns.NextRandomFloat()
    prngState = ns.MixSeed(prngState + math.floor(GetTime() * 1000))
    return (prngState % 1000000) / 1000000
end

function ns.GenerateRoundHash(salt)
    local h1 = ns.MixSeed(prngState * 31 + math.floor((salt or 1) * 100))
    local h2 = ns.MixSeed(h1 * 17 + GetServerTime())
    local h3 = ns.MixSeed(h2 * 13 + prngState)
    local h4 = ns.MixSeed(h3 * 29 + 7919)
    return string.format("%08x%08x%08x%08x", h1, h2, h3, h4)
end

-- ============================================================================
-- Formatting & Player Name Helpers ("First L." Format)
-- ============================================================================
function ns.FormatCredits(amount)
    return string.format("%.2f", amount or 0)
end

function ns.FormatClock(seconds)
    if seconds <= 0 then return "00:00" end
    local m = math.floor(seconds / 60)
    local s = math.floor(seconds % 60)
    return string.format("%02d:%02d", m, s)
end

function ns.StripRealm(fullName)
    if not fullName or fullName == "" then return "Unknown" end

    local realm = GetRealmName and GetRealmName()
    if realm and realm ~= "" then
        local escaped = string.gsub(realm, "([%(%)%.%%%+%-%*%?%[%]%^%$])", "%%%1")
        local stripped = string.match(fullName, "^(.-)%-" .. escaped .. "$")
        if stripped then return stripped end
    end

    local normRealm = GetNormalizedRealmName and GetNormalizedRealmName()
    if normRealm and normRealm ~= "" then
        local escaped = string.gsub(normRealm, "([%(%)%.%%%+%-%*%?%[%]%^%$])", "%%%1")
        local stripped = string.match(fullName, "^(.-)%-" .. escaped .. "$")
        if stripped then return stripped end
    end

    return string.match(fullName, "^(.-)%-[^%-]+$") or fullName
end

function ns.IsSelfSender(sender)
    if not sender or sender == "" then return false end
    local myName = UnitName("player") or ""
    if myName == "" then return false end

    local strippedSender = string.lower(ns.StripRealm(sender))
    local shortSender    = string.lower(Ambiguate and Ambiguate(sender, "short") or strippedSender)
    local myLower        = string.lower(ns.StripRealm(myName))

    if strippedSender == myLower or shortSender == myLower then
        return true
    end
    if UnitIsUnit and (UnitIsUnit(sender, "player") or UnitIsUnit(strippedSender, "player")) then
        return true
    end
    return false
end

function ns.FormatPlayerName(rawName, optionalSurname)
    if not rawName or rawName == "" then return "Unknown" end
    local clean = ns.StripRealm(rawName)

    if string.match(clean, "^%S+%s+%a%.$") then
        local f, l = string.match(clean, "^(%S+)%s+(%a)%.$")
        f = string.upper(string.sub(f, 1, 1)) .. string.lower(string.sub(f, 2))
        return f .. " " .. string.upper(l) .. "."
    end

    if optionalSurname and optionalSurname ~= "" then
        local f = string.upper(string.sub(clean, 1, 1)) .. string.lower(string.sub(clean, 2))
        local l = string.upper(string.sub(optionalSurname, 1, 1))
        return f .. " " .. l .. "."
    end

    local first, last = string.match(clean, "^(%S+)[%s_]+(%S+)")
    if first and last and #last >= 1 then
        first = string.upper(string.sub(first, 1, 1)) .. string.lower(string.sub(first, 2))
        return first .. " " .. string.upper(string.sub(last, 1, 1)) .. "."
    end

    local camelFirst, camelLast = string.match(clean, "^(%u%l+)(%u%l*)$")
    if camelFirst and camelLast then
        return camelFirst .. " " .. string.sub(camelLast, 1, 1) .. "."
    end

    local guildMapped = ns.GetGuildFormattedName and ns.GetGuildFormattedName(clean)
    if guildMapped then
        return guildMapped
    end

    return string.upper(string.sub(clean, 1, 1)) .. string.sub(clean, 2)
end

function ns.GetMyFormattedName()
    local baseName = UnitName("player") or "Player"
    if string.find(baseName, "[%s_]") then
        return ns.FormatPlayerName(baseName)
    end
    local guildMapped = ns.GetGuildFormattedName and ns.GetGuildFormattedName(baseName)
    if guildMapped then
        return guildMapped
    end
    if UnitPVPName then
        local pvpName = UnitPVPName("player")
        if pvpName and string.find(pvpName, "^" .. baseName .. "%s+%S+") then
            return ns.FormatPlayerName(pvpName)
        end
    end
    return ns.FormatPlayerName(baseName)
end

-- ============================================================================
-- Unified Bankroll & Cross-Game Outcome API
-- ============================================================================
local function TouchLocalBalance()
    local db = ns.db
    if not db then return end
    local now = GetServerTime and GetServerTime() or 0
    if now > (db.balanceTs or 0) then
        db.balanceTs = now
        db.balanceSeq = 1
    else
        db.balanceTs = db.balanceTs or now
        db.balanceSeq = (db.balanceSeq or 0) + 1
    end
end

function ns.HasActiveWager()
    for _, mod in pairs(ns.Games) do
        if mod.IsBusy and mod:IsBusy() then
            return true
        end
    end
    if ns.PvP and ns.PvP.IsBusy and ns.PvP:IsBusy() then
        return true
    end
    return false
end

function ns.CheckBankrollRefill()
    local db = ns.db
    if not db then return false end
    local now = GetServerTime()
    local refilled = false

    if db.credits < 0.01 and not ns.HasActiveWager() then
        if not db.emptyTimestamp or db.emptyTimestamp == 0 then
            db.emptyTimestamp = now
        else
            local elapsed = now - db.emptyTimestamp
            if elapsed >= ns.REFILL_COOLDOWN then
                db.credits = ns.STARTING_CREDITS
                db.emptyTimestamp = 0
                TouchLocalBalance()
                refilled = true
                DEFAULT_CHAT_FRAME:AddMessage("|cff9d4edd[VoidCasino]|r 1-hour lockout expired! Bankroll automatically refilled to |cffd8b4fe1,000.00|r credits.")
                if ns.BroadcastLiveBalance then ns.BroadcastLiveBalance() end
            end
        end
    else
        db.emptyTimestamp = 0
    end
    return refilled
end

function ns.DeductCredits(amount)
    ns.CheckBankrollRefill()
    local db = ns.db
    if not db then return false, 0 end
    local rawAmt = tonumber(amount) or 0
    if rawAmt ~= rawAmt or rawAmt == math.huge or rawAmt <= 0 then return false, 0 end
    local req = math.floor(rawAmt * 100 + 1e-6) / 100
    if req <= 0 then return false, 0 end
    if req > db.credits then
        req = math.floor(db.credits * 100 + 1e-6) / 100
    end
    if req < 0.01 then
        DEFAULT_CHAT_FRAME:AddMessage("|cffe63946[VoidCasino]|r Balance is 0.00! Wait for the 1-hour auto-refill timer to restore your 1,000 credits.")
        return false, 0
    end
    db.credits = math.max(0, math.floor((db.credits - req) * 100 + 0.5) / 100)
    TouchLocalBalance()
    return true, req
end

function ns.DeductExactCredits(amount)
    ns.CheckBankrollRefill()
    local db = ns.db
    if not db then return false, "Database unavailable" end
    local rawAmt = tonumber(amount) or 0
    if rawAmt ~= rawAmt or rawAmt == math.huge or rawAmt <= 0 then
        return false, "Invalid wager amount"
    end
    local req = math.floor(rawAmt * 100 + 1e-6) / 100
    if req < 0.01 then
        return false, "Minimum wager is 0.01 C"
    end
    if (db.credits + 1e-6) < req then
        return false, string.format("Need %.2f C (you have %.2f C)", req, db.credits or 0)
    end
    db.credits = math.max(0, math.floor((db.credits - req) * 100 + 0.5) / 100)
    TouchLocalBalance()
    return true, req
end

function ns.AddCredits(amount)
    local db = ns.db
    if not db then return end
    local rawAmt = tonumber(amount) or 0
    if rawAmt ~= rawAmt or rawAmt == math.huge or rawAmt <= 0 then return end
    local add = math.floor(rawAmt * 100 + 1e-6) / 100
    if add <= 0 then return end
    db.credits = math.floor((db.credits + add) * 100 + 0.5) / 100
    if db.credits > (db.peakBalance or 0) then
        db.peakBalance = db.credits
    end
    TouchLocalBalance()
end

function ns.RecordGameOutcome(gameRaw, won, betAmt, multVal, profitVal, shortHash)
    local db = ns.db
    if not db then return end
    ns.EnsureGameRecords(db)

    local gameId = ns.NormalizeGameId(gameRaw)
    local gameTag = ns.GetGameTag(gameId)
    local playerName = ns.GetMyFormattedName()
    local hash = shortHash or string.sub(ns.GenerateRoundHash(multVal), 1, 16)
    if ns.MarkSentRoundHash then ns.MarkSentRoundHash(hash) end

    if won then
        db.wins = (db.wins or 0) + 1
        db.netProfit = math.floor(((db.netProfit or 0) + profitVal) * 100 + 0.5) / 100
        if db.credits > (db.peakBalance or 0) then
            db.peakBalance = db.credits
        end

        local curBest = db.gameRecords[gameId]
        local isBetter = ns.IsBetterGameRecord and ns.IsBetterGameRecord(gameId, multVal, profitVal, curBest)
        if isBetter then
            db.gameRecords[gameId] = {
                mult   = multVal,
                payout = profitVal,
            }
        end
        if gameId == "MINES" then
            local curPayBest = db.gameRecords.MINES_PAY
            if ns.IsBetterGameRecord and ns.IsBetterGameRecord("MINES_PAY", multVal, profitVal, curPayBest) then
                db.gameRecords.MINES_PAY = {
                    mult   = multVal,
                    payout = profitVal,
                }
            end
        end
    else
        db.losses = (db.losses or 0) + 1
        db.netProfit = math.floor(((db.netProfit or 0) - betAmt) * 100 + 0.5) / 100
    end
    if math.abs(db.netProfit) < 0.005 then
        db.netProfit = 0
    end

    local entry = {
        game   = gameId,
        tag    = gameTag,
        player = playerName,
        isSelf = true,
        bet    = betAmt,
        mult   = multVal,
        profit = profitVal,
        won    = won,
        hash   = hash,
    }

    table.insert(db.betLog, 1, entry)
    while #db.betLog > 30 do
        table.remove(db.betLog)
    end

    if ns.VerifyAndSyncGuildState and ns.VerifyAndSyncGuildState() then
        local liveBal = db.credits or 0
        local peakBal = db.peakBalance or liveBal
        if won then
            if ns.AddLocalFeedWin then
                ns.AddLocalFeedWin(gameId, gameTag, playerName, multVal, profitVal, hash)
            end
            local gRec = db.gameRecords[gameId]
            ns.SendGuildPacket(string.format("WIN:%s:%.2f:%.2f:%.2f:%.2f:%.2f:%.2f:%.2f:%s:%s",
                gameId, betAmt, multVal, profitVal,
                gRec.mult or multVal, gRec.payout or profitVal,
                liveBal, peakBal, hash, playerName))
        else
            ns.SendGuildPacket(string.format("LOSS:%s:%.2f:%.2f:%.2f:%.2f:%s:%s",
                gameId, betAmt, multVal, liveBal, peakBal, hash, playerName))
        end
    end

    ns.CheckBankrollRefill()
    if ns.RefreshHub then ns.RefreshHub() end
end

function ns.RecordPvPOutcome(modeId, modeTag, opponentDisplay, won, isDraw, wagerAmt, shortHash, payoutAmt, playerCount)
    local db = ns.db
    if not db then return end
    ns.EnsurePvPData(db)

    local wager = tonumber(wagerAmt) or 0
    if wager <= 0 then
        -- Safe Handshake Test Mode (0 C): no bankroll, stat, or leaderboard side effects
        return
    end

    local stats = db.pvpStats
    local pCount = math.max(2, math.floor(tonumber(playerCount) or 2))
    local oppName = (pCount > 2) and string.format("%d-Player Pod", pCount) or ns.FormatPlayerName(opponentDisplay or "Opponent")
    local hash = shortHash or string.sub(ns.GenerateRoundHash(wager), 1, 16)
    local totalPayout = won and (tonumber(payoutAmt) or (wager * 2)) or (isDraw and (tonumber(payoutAmt) or wager) or 0)
    local splitProfit = isDraw and math.max(0, math.floor((totalPayout - wager) * 100 + 0.5) / 100) or 0
    local winProfit = won and math.max(0, math.floor((totalPayout - wager) * 100 + 0.5) / 100) or splitProfit

    if isDraw then
        stats.draws = (stats.draws or 0) + 1
        if splitProfit > 0 then
            db.netProfit = math.floor(((db.netProfit or 0) + splitProfit) * 100 + 0.5) / 100
            stats.netProfit = math.floor(((stats.netProfit or 0) + splitProfit) * 100 + 0.5) / 100
            if db.credits > (db.peakBalance or 0) then
                db.peakBalance = db.credits
            end
        end
    elseif won then
        db.wins = (db.wins or 0) + 1
        stats.wins = (stats.wins or 0) + 1
        stats.streak = (stats.streak or 0) + 1
        if stats.streak > (stats.bestStreak or 0) then
            stats.bestStreak = stats.streak
        end
        db.netProfit = math.floor(((db.netProfit or 0) + winProfit) * 100 + 0.5) / 100
        stats.netProfit = math.floor(((stats.netProfit or 0) + winProfit) * 100 + 0.5) / 100
        if db.credits > (db.peakBalance or 0) then
            db.peakBalance = db.credits
        end
    else
        db.losses = (db.losses or 0) + 1
        stats.losses = (stats.losses or 0) + 1
        stats.streak = 0
        db.netProfit = math.floor(((db.netProfit or 0) - wager) * 100 + 0.5) / 100
        stats.netProfit = math.floor(((stats.netProfit or 0) - wager) * 100 + 0.5) / 100
    end

    if math.abs(db.netProfit or 0) < 0.005 then db.netProfit = 0 end
    if math.abs(stats.netProfit or 0) < 0.005 then stats.netProfit = 0 end

    local entry = {
        game        = modeId,
        tag         = modeTag or "PvP",
        player      = ns.GetMyFormattedName(),
        opponent    = oppName,
        playerCount = pCount,
        isSelf      = true,
        isPvP       = true,
        bet         = wager,
        mult        = (won or isDraw) and (totalPayout / wager) or 0.0,
        profit      = winProfit,
        won         = won and true or false,
        isDraw      = isDraw and true or false,
        hash        = hash,
    }

    table.insert(db.betLog, 1, entry)
    while #db.betLog > 30 do
        table.remove(db.betLog)
    end

    if ns.VerifyAndSyncGuildState and ns.VerifyAndSyncGuildState() and ns.BroadcastLiveBalance then
        ns.BroadcastLiveBalance()
    end

    ns.CheckBankrollRefill()
    if ns.RefreshHub then ns.RefreshHub() end
end

-- ============================================================================
-- Initialization & Events
-- ============================================================================
EventFrame:RegisterEvent("ADDON_LOADED")
EventFrame:RegisterEvent("PLAYER_ENTERING_WORLD")
EventFrame:RegisterEvent("GUILD_ROSTER_UPDATE")
EventFrame:RegisterEvent("PLAYER_GUILD_UPDATE")
EventFrame:RegisterEvent("GROUP_ROSTER_UPDATE")
EventFrame:RegisterEvent("CHAT_MSG_ADDON")

EventFrame:SetScript("OnEvent", function(self, event, ...)
    if event == "ADDON_LOADED" then
        local loadedName = ...
        if loadedName == ADDON_NAME then
            if type(VoidCasinoDB) ~= "table" or VoidCasinoDB.dbSeason ~= ns.DB_SEASON then
                VoidCasinoDB = {
                    dbSeason         = ns.DB_SEASON,
                    credits          = ns.STARTING_CREDITS,
                    peakBalance      = ns.STARTING_CREDITS,
                    balanceTs        = GetServerTime and GetServerTime() or 0,
                    balanceSeq       = 1,
                    emptyTimestamp   = 0,
                    wins             = 0,
                    losses           = 0,
                    netProfit        = 0,
                    guildName        = "",
                    gameRecords      = CreateEmptyGameRecords(),
                    crashHistory     = {},
                    crashPersonalLog = {},
                    bjPersonalLog    = {},
                    hiloHistory      = {},
                    hiloPersonalLog  = {},
                    roulHistory      = {},
                    roulPersonalLog  = {},
                    pokerPersonalLog = {},
                    crapsHistory     = {},
                    crapsPersonalLog = {},
                    minesHistory     = {},
                    minesPersonalLog = {},
                    betLog           = {},
                }
            end

            VoidCasinoDB.dbSeason         = VoidCasinoDB.dbSeason or ns.DB_SEASON
            VoidCasinoDB.credits          = VoidCasinoDB.credits or ns.STARTING_CREDITS
            VoidCasinoDB.peakBalance      = math.max(VoidCasinoDB.peakBalance or ns.STARTING_CREDITS, VoidCasinoDB.credits)
            VoidCasinoDB.balanceTs        = VoidCasinoDB.balanceTs or (GetServerTime and GetServerTime() or 0)
            VoidCasinoDB.balanceSeq       = VoidCasinoDB.balanceSeq or 1
            VoidCasinoDB.emptyTimestamp   = VoidCasinoDB.emptyTimestamp or 0
            VoidCasinoDB.wins             = VoidCasinoDB.wins or 0
            VoidCasinoDB.losses           = VoidCasinoDB.losses or 0
            VoidCasinoDB.netProfit        = VoidCasinoDB.netProfit or 0
            VoidCasinoDB.guildName        = VoidCasinoDB.guildName or ""
            VoidCasinoDB.crashHistory     = VoidCasinoDB.crashHistory or {}
            VoidCasinoDB.crashPersonalLog = VoidCasinoDB.crashPersonalLog or {}
            VoidCasinoDB.bjPersonalLog    = VoidCasinoDB.bjPersonalLog or {}
            VoidCasinoDB.hiloHistory      = VoidCasinoDB.hiloHistory or {}
            VoidCasinoDB.hiloPersonalLog  = VoidCasinoDB.hiloPersonalLog or {}
            VoidCasinoDB.roulHistory      = VoidCasinoDB.roulHistory or {}
            VoidCasinoDB.roulPersonalLog  = VoidCasinoDB.roulPersonalLog or {}
            VoidCasinoDB.pokerPersonalLog = VoidCasinoDB.pokerPersonalLog or {}
            VoidCasinoDB.crapsHistory     = VoidCasinoDB.crapsHistory or {}
            VoidCasinoDB.crapsPersonalLog = VoidCasinoDB.crapsPersonalLog or {}
            VoidCasinoDB.minesHistory     = VoidCasinoDB.minesHistory or {}
            VoidCasinoDB.minesPersonalLog = VoidCasinoDB.minesPersonalLog or {}
            VoidCasinoDB.betLog           = VoidCasinoDB.betLog or {}

            ns.EnsureGameRecords(VoidCasinoDB)
            ns.EnsurePvPData(VoidCasinoDB)

            if (VoidCasinoDB.highestCashoutMult or 0) > (VoidCasinoDB.gameRecords.CRASH.mult or 0) then
                VoidCasinoDB.gameRecords.CRASH.mult   = VoidCasinoDB.highestCashoutMult
                VoidCasinoDB.gameRecords.CRASH.payout = VoidCasinoDB.highestPayout or 0
            end

            ns.db = VoidCasinoDB
            prngState = ns.MixSeed(GetServerTime() + math.floor(GetTime() * 1000))

            if ns.InitAccountLeaderboardDB then ns.InitAccountLeaderboardDB() end

            -- Reconcile any abandoned mid-match PvP escrow from disconnect /reload
            if type(VoidCasinoDB.activePvpEscrow) == "table" then
                local esc = VoidCasinoDB.activePvpEscrow
                VoidCasinoDB.activePvpEscrow = nil
                if (esc.wager or 0) > 0 then
                    local pCount = math.max(2, math.floor(tonumber(esc.playerCount) or 2))
                    ns.RecordPvPOutcome(esc.modeId or "PVP", esc.modeTag or "PvP", esc.opponent or "Opponent", false, false, esc.wager, esc.hash, nil, pCount)
                    if pCount > 2 then
                        DEFAULT_CHAT_FRAME:AddMessage(string.format(
                            "|cffe63946[VoidCasino PvP]|r Abandoned %d-player %s match settled as forfeit loss (|cffffffff%.2f C|r).",
                            pCount,
                            tostring(esc.modeTag or esc.modeId or "PvP"),
                            esc.wager
                        ))
                    else
                        DEFAULT_CHAT_FRAME:AddMessage(string.format(
                            "|cffe63946[VoidCasino PvP]|r Abandoned match vs %s settled as forfeit loss (|cffffffff%.2f C|r).",
                            ns.FormatPlayerName(esc.opponent or "Opponent"),
                            esc.wager
                        ))
                    end
                end
            end

            ns.CheckBankrollRefill()
            if ns.VerifyAndSyncGuildState then ns.VerifyAndSyncGuildState() end
            if ns.PvP and ns.PvP.Init then ns.PvP:Init() end
            if ns.BuildHub then ns.BuildHub() end
            if ns.Minimap and ns.Minimap.Init then ns.Minimap:Init() end
        end

    elseif event == "PLAYER_ENTERING_WORLD" then
        ns.CheckBankrollRefill()
        if ns.VerifyAndSyncGuildState and ns.VerifyAndSyncGuildState() then
            if ns.RequestGuildLeaderboardSync then ns.RequestGuildLeaderboardSync() end
        end
        if ns.RefreshHub then ns.RefreshHub() end
        if ns.Minimap and ns.Minimap.Refresh then ns.Minimap:Refresh() end

    elseif event == "GUILD_ROSTER_UPDATE" or event == "PLAYER_GUILD_UPDATE" then
        if ns.VerifyAndSyncGuildState then ns.VerifyAndSyncGuildState() end
        if ns.RefreshClanDrawer then ns.RefreshClanDrawer() end
        if ns.PvP and ns.PvP.OnGroupRosterUpdate then ns.PvP:OnGroupRosterUpdate() end

    elseif event == "GROUP_ROSTER_UPDATE" then
        if ns.PvP and ns.PvP.OnGroupRosterUpdate then ns.PvP:OnGroupRosterUpdate() end

    elseif event == "CHAT_MSG_ADDON" then
        if ns.Net and ns.Net.DispatchIncoming then
            ns.Net.DispatchIncoming(...)
        end
    end
end)
