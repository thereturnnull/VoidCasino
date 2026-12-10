-- ============================================================================
-- VoidCasino - Core/Net.lua
-- Shared Addon Messaging Transport, Paced Queue, Chunking & Wire Codecs
-- Pure Lua 5.1 / Interface 16001 (v2.6.0 CH: Wire Compatible)
-- ============================================================================

local ADDON_NAME, ns = ...

local CFG = {
    MAX_PACKET_LEN  = 230,
    CHUNK_SLICE_LEN = 205,
    SEND_INTERVAL   = 0.25,
    CHUNK_TIMEOUT   = 15.0,
    B36_CHARS       = "0123456789abcdefghijklmnopqrstuvwxyz",
}

local state = {
    outboundQueue   = {},
    chunkBuffers    = {},
    handlers        = {},
    handlerOrder    = {},
    outboundChunkId = 0,
    sendElapsed     = 0,
    cleanupElapsed  = 0,
}

if C_ChatInfo and C_ChatInfo.RegisterAddonMessagePrefix then
    C_ChatInfo.RegisterAddonMessagePrefix(ns.ADDON_PREFIX)
end

local Net = {}
ns.Net = Net

-- ============================================================================
-- Pure Lua 5.1 Hashing, Base-36 Codec & Token Sanitization
-- ============================================================================
function Net.HashString32(str)
    local h = 2166136261
    local len = string.len(str or "")
    for i = 1, len do
        h = (h * 131 + string.byte(str, i)) % 4294967291
    end
    return string.format("%08x", h)
end

function Net.EncodeB36(n)
    local val = math.floor(tonumber(n) or 0)
    if val ~= val or val == math.huge or val <= 0 then
        return "0"
    end
    local digits = {}
    while val > 0 do
        local rem = val % 36
        table.insert(digits, string.sub(CFG.B36_CHARS, rem + 1, rem + 1))
        val = math.floor(val / 36)
    end
    local out = {}
    for i = #digits, 1, -1 do
        table.insert(out, digits[i])
    end
    return table.concat(out)
end

function Net.DecodeB36(s)
    if type(s) ~= "string" or s == "" then return nil end
    if not string.match(s, "^[0-9a-zA-Z]+$") then return nil end
    local v = tonumber(s, 36)
    if not v or v ~= v or v == math.huge or v < 0 then return nil end
    return math.floor(v)
end

function Net.SanitizeToken(raw)
    if type(raw) ~= "string" then return "" end
    local cleaned = string.gsub(raw, "[:;,\r\n|]", "")
    return string.match(cleaned, "^%s*(.-)%s*$") or ""
end

-- ============================================================================
-- Channel Validation & Outbound Queue / Chunking
-- ============================================================================
function Net.CanSend(channel, target)
    if not C_ChatInfo or not C_ChatInfo.SendAddonMessage then return false end
    if channel == "GUILD" then
        return IsInGuild and IsInGuild() or false
    elseif channel == "PARTY" then
        return (IsInGroup and IsInGroup() and not (IsInRaid and IsInRaid())) or false
    elseif channel == "RAID" then
        return (IsInRaid and IsInRaid()) or false
    elseif channel == "WHISPER" then
        return type(target) == "string" and target ~= ""
    end
    return false
end

function Net.RawSend(channel, payload, target)
    if not payload or payload == "" then return false end
    if #payload > 255 then return false end
    if not Net.CanSend(channel, target) then return false end
    if channel == "WHISPER" then
        C_ChatInfo.SendAddonMessage(ns.ADDON_PREFIX, payload, "WHISPER", target)
    else
        C_ChatInfo.SendAddonMessage(ns.ADDON_PREFIX, payload, channel)
    end
    return true
end

function Net.Enqueue(channel, payload, target, dedupKey)
    if not payload or payload == "" then return end
    if not Net.CanSend(channel, target) then return end

    if dedupKey then
        local fullKey = channel .. ":" .. tostring(target or "") .. ":" .. dedupKey
        for i = #state.outboundQueue, 1, -1 do
            if state.outboundQueue[i].key == fullKey then
                table.remove(state.outboundQueue, i)
            end
        end
        dedupKey = fullKey
    end

    if #payload <= CFG.MAX_PACKET_LEN then
        table.insert(state.outboundQueue, {
            channel = channel,
            target  = target,
            msg     = payload,
            key     = dedupKey,
        })
        return
    end

    state.outboundChunkId = (state.outboundChunkId % 46655) + 1
    local idTok = Net.EncodeB36(state.outboundChunkId)
    local totalLen = #payload
    local chunks = {}
    local pos = 1
    while pos <= totalLen do
        local slice = string.sub(payload, pos, pos + CFG.CHUNK_SLICE_LEN - 1)
        table.insert(chunks, slice)
        pos = pos + CFG.CHUNK_SLICE_LEN
    end
    local total = #chunks
    for idx, slice in ipairs(chunks) do
        local pkt = string.format("CH:%s:%d/%d:%s", idTok, idx, total, slice)
        if #pkt <= 255 then
            table.insert(state.outboundQueue, {
                channel = channel,
                target  = target,
                msg     = pkt,
                key     = dedupKey,
            })
        end
    end
end

function Net.SendImmediate(channel, payload, target)
    if not payload or payload == "" then return end
    if not Net.CanSend(channel, target) then return end
    if #payload <= CFG.MAX_PACKET_LEN then
        Net.RawSend(channel, payload, target)
    else
        Net.Enqueue(channel, payload, target)
    end
end

-- ============================================================================
-- Handler Registration & Incoming Reassembly
-- ============================================================================
function Net.RegisterHandler(name, fn)
    if type(name) ~= "string" or type(fn) ~= "function" then return end
    if not state.handlers[name] then
        table.insert(state.handlerOrder, name)
    end
    state.handlers[name] = fn
end

local function NotifyHandlers(fullMessage, channel, sender, strippedSender)
    for _, name in ipairs(state.handlerOrder) do
        local fn = state.handlers[name]
        if fn then
            fn(fullMessage, channel, sender, strippedSender)
        end
    end
end

function Net.DispatchIncoming(prefix, message, channel, sender)
    if prefix ~= ns.ADDON_PREFIX then return end
    if type(message) ~= "string" or message == "" then return end
    if ns.IsSelfSender and ns.IsSelfSender(sender) then return end

    local strippedSender = ns.StripRealm and ns.StripRealm(sender) or (sender or "Unknown")
    if not strippedSender or strippedSender == "" then return end

    if string.sub(message, 1, 3) == "CH:" then
        local idTok, idxStr, totStr, slice = string.match(message, "^CH:([^:]+):(%d+)/(%d+):(.*)$")
        local idx = tonumber(idxStr)
        local tot = tonumber(totStr)
        if not idTok or not idx or not tot or tot < 1 or tot > 32 or idx < 1 or idx > tot then
            return
        end
        local bufKey = tostring(channel) .. ":" .. strippedSender .. ":" .. idTok
        local buf = state.chunkBuffers[bufKey]
        if not buf or buf.total ~= tot then
            buf = {
                total    = tot,
                received = 0,
                parts    = {},
                expires  = GetTime() + CFG.CHUNK_TIMEOUT,
            }
            state.chunkBuffers[bufKey] = buf
        end
        if not buf.parts[idx] then
            buf.parts[idx] = slice
            buf.received = buf.received + 1
        end
        if buf.received >= buf.total then
            state.chunkBuffers[bufKey] = nil
            local fullMsg = table.concat(buf.parts)
            NotifyHandlers(fullMsg, channel, sender, strippedSender)
        end
        return
    end

    NotifyHandlers(message, channel, sender, strippedSender)
end

-- ============================================================================
-- Paced Outbound Scheduler & Chunk Expiry Ticker
-- ============================================================================
local NetFrame = CreateFrame("Frame", "VoidCasinoNetFrame", UIParent)
NetFrame:SetScript("OnUpdate", function(self, elapsed)
    if #state.outboundQueue == 0 and next(state.chunkBuffers) == nil then
        state.sendElapsed = CFG.SEND_INTERVAL
        return
    end

    local now = GetTime()

    state.sendElapsed = state.sendElapsed + elapsed
    if state.sendElapsed >= CFG.SEND_INTERVAL and #state.outboundQueue > 0 then
        state.sendElapsed = 0
        local item = table.remove(state.outboundQueue, 1)
        if item and item.msg then
            Net.RawSend(item.channel, item.msg, item.target)
        end
    elseif #state.outboundQueue == 0 then
        state.sendElapsed = CFG.SEND_INTERVAL
    end

    state.cleanupElapsed = state.cleanupElapsed + elapsed
    if state.cleanupElapsed >= 5.0 then
        state.cleanupElapsed = 0
        for key, buf in pairs(state.chunkBuffers) do
            if now >= buf.expires then
                state.chunkBuffers[key] = nil
            end
        end
    end
end)
