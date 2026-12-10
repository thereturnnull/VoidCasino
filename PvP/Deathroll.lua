-- ============================================================================
-- VoidCasino - PvP/Deathroll.lua
-- Death Roll PvP Mode Placeholder (Safe Handshake Test Mode Enabled)
-- ============================================================================

local ADDON_NAME, ns = ...
local COLORS = ns.COLORS

local Deathroll = {
    id            = "DEATHROLL",
    label         = "Death Roll",
    tag           = "DRoll",
    isPlaceholder = true,
    rulesSummary  = "Players alternate rolling 1 to current cap until someone rolls 1.",
}

local ui = {
    shell       = nil,
    idleBox     = nil,
    testBox     = nil,
    seedLabel   = nil,
    sampleLabel = nil,
    logText     = nil,
}

local state = {
    pingCount = 0,
    logs      = {},
}

local function AppendLog(line)
    table.insert(state.logs, 1, line)
    while #state.logs > 4 do
        table.remove(state.logs)
    end
    if ui.logText then
        ui.logText:SetText(table.concat(state.logs, "\n"))
    end
end

function Deathroll:Build(parent)
    local shell = ns.PvP:BuildMatchShell(parent, self)
    ui.shell = shell

    local idleBox = ns.CreatePlaceholderView(
        shell.body,
        "DEATH ROLL",
        "|cffd8b4fe1v1 Descending Roll Duel — Coming Soon|r",
        {
            "Alternating /roll 1-to-N countdown until one player hits 1 and loses the pot.",
            "Safe Handshake Test Mode active: challenge a player in the PvP Lobby with 0.00 C.",
        }
    )
    idleBox:Show()
    ui.idleBox = idleBox

    local testBox = CreateFrame("Frame", nil, shell.body)
    testBox:SetAllPoints()
    ns.StyleBox(testBox, COLORS.bgPanel, COLORS.border)
    testBox:Hide()
    ui.testBox = testBox

    local hdr = testBox:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
    hdr:SetPoint("TOP", 0, -20)
    hdr:SetText("|cff9d4eddDEATH ROLL — SAFE HANDSHAKE TEST|r")

    ui.seedLabel = testBox:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    ui.seedLabel:SetPoint("TOP", hdr, "BOTTOM", 0, -10)

    ui.sampleLabel = testBox:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    ui.sampleLabel:SetPoint("TOP", ui.seedLabel, "BOTTOM", 0, -6)

    local pingBtn = ns.CreateCustomButton(testBox, 160, 28, "Send Test Ping", true)
    pingBtn:SetPoint("TOP", ui.sampleLabel, "BOTTOM", 0, -14)
    pingBtn:SetScript("OnClick", function()
        state.pingCount = state.pingCount + 1
        if ns.PvP:SendAction("TEST_PING", tostring(state.pingCount)) then
            AppendLog(string.format("|cffd8b4fe[Sent]|r Test Ping #%d", state.pingCount))
        end
    end)

    ui.logText = testBox:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    ui.logText:SetPoint("TOP", pingBtn, "BOTTOM", 0, -16)
    ui.logText:SetWidth(520)
    ui.logText:SetJustifyH("CENTER")
    ui.logText:SetText("|cff888899Waiting for peer test pings...|r")

    return shell.root
end

function Deathroll:OnMatchStart(match)
    state.pingCount = 0
    state.logs = {}
    AppendLog("|cff42d98f[Verified]|r Commit-Reveal handshake complete (0.00 C Test).")
    self:Refresh()
end

function Deathroll:OnAction(match, actionType, payload)
    AppendLog(string.format("|cfff5c747[Recv from %s]|r %s: %s", match.peerDisplay, tostring(actionType), tostring(payload or "")))
end

function Deathroll:OnMatchEnd()
    self:Refresh()
end

function Deathroll:Refresh()
    if not ui.shell then return end
    ui.shell:Refresh()
    local m = ns.PvP:GetActiveMatch()
    if m and m.modeId == self.id and m.phase == "ACTIVE" then
        ui.idleBox:Hide()
        ui.testBox:Show()
        ui.seedLabel:SetText("Shared Seed Hash: |cff42d98f" .. (m.verifiedHash or "") .. "|r")
        local sampleRoll = m.rng and m.rng:Roll(1000) or 0
        ui.sampleLabel:SetText("|cff888899Deterministic Opening Cap Check (shared RNG):|r |cffffffff" .. tostring(sampleRoll) .. "|r")
    else
        ui.testBox:Hide()
        ui.idleBox:Show()
    end
end

function Deathroll:OnShow()
    self:Refresh()
end

function Deathroll:OnHide()
end

ns.PvP:RegisterMode(Deathroll.id, Deathroll)
