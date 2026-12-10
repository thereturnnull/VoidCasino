-- ============================================================================
-- VoidCasino - Systems/Settings.lua
-- Pop-Out Void Settings Drawer & Persistent User Preferences
-- ============================================================================

local ADDON_NAME, ns = ...
local COLORS = ns.COLORS

local Settings = {}
ns.Settings = Settings

local ui = {
    drawer        = nil,
    notifyToggle  = nil,
    notifyDesc    = nil,
    minimapToggle = nil,
}

-- ============================================================================
-- Persistent Preference Accessors
-- ============================================================================
function Settings.Get(key, defaultVal)
    local db = ns.db
    if not db then return defaultVal end
    if ns.EnsurePvPData then ns.EnsurePvPData(db) end
    local val = db.settings and db.settings[key]
    if val == nil then return defaultVal end
    return val
end

function Settings.Set(key, val)
    local db = ns.db
    if not db then return end
    if ns.EnsurePvPData then ns.EnsurePvPData(db) end
    db.settings[key] = val
end

function Settings.GetPvPNotifyMode()
    local mode = Settings.Get("pvpChallengeNotify", "TOAST")
    if mode ~= "TOAST" and mode ~= "CHAT" then
        return "TOAST"
    end
    return mode
end

function Settings.IsMinimapButtonShown()
    return Settings.Get("showMinimapButton", true) and true or false
end

-- ============================================================================
-- Drawer Visibility Controls
-- ============================================================================
function Settings:IsShown()
    return ui.drawer and ui.drawer:IsShown() and true or false
end

function Settings:Open()
    if not ui.drawer then return end
    if ns.CloseClanDrawer then ns.CloseClanDrawer() end
    self:Refresh()
    ui.drawer:Show()
end

function Settings:Close()
    if ui.drawer then
        ui.drawer:Hide()
    end
end

function Settings:Toggle()
    if self:IsShown() then
        self:Close()
    else
        self:Open()
    end
end

function ns.OpenSettingsDrawer() Settings:Open() end
function ns.CloseSettingsDrawer() Settings:Close() end
function ns.ToggleSettingsDrawer() Settings:Toggle() end

-- ============================================================================
-- Drawer UI Builder & Refresh
-- ============================================================================
function Settings:Refresh()
    local mode = Settings.GetPvPNotifyMode()
    local isToast = (mode == "TOAST")
    if ui.notifyToggle then
        ui.notifyToggle:SetState(isToast)
    end
    if ui.notifyDesc then
        if isToast then
            ui.notifyDesc:SetText("|cffd8b4feActive: Popup Toast|r\n|cff888899Shows a floating Accept/Decline popup with countdown when challenged.|r")
        else
            ui.notifyDesc:SetText("|cfff5c747Active: Chat Message Only|r\n|cff888899Prints a chat alert and lights up the PvP badge without a popup.|r")
        end
    end
    if ui.minimapToggle then
        ui.minimapToggle:SetState(Settings.IsMinimapButtonShown())
    end
end

function Settings:BuildDrawer(parentMainFrame)
    if ui.drawer or not parentMainFrame then return ui.drawer end

    local drawer = CreateFrame("Frame", "VoidCasinoSettingsDrawer", parentMainFrame)
    drawer:SetSize(276, 600)
    drawer:SetPoint("TOPLEFT", parentMainFrame, "TOPRIGHT", 6, 0)
    ns.StyleBox(drawer, COLORS.bgMain, COLORS.border)
    drawer:Hide()
    ui.drawer = drawer

    -- Header
    local header = CreateFrame("Frame", nil, drawer)
    header:SetPoint("TOPLEFT", 1, -1)
    header:SetPoint("TOPRIGHT", -1, -1)
    header:SetHeight(42)
    ns.StyleBox(header, COLORS.bgPanel, COLORS.border)

    local title = header:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    title:SetPoint("TOPLEFT", 12, -8)
    title:SetText("|cffffffffVOID|r |cff9d4eddSETTINGS|r")

    local sub = header:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    sub:SetPoint("BOTTOMLEFT", 12, 6)
    sub:SetText("|cff888899Preferences & Addon Options|r")

    local closeBtn = ns.CreateCustomButton(header, 22, 22, "X", false)
    closeBtn:SetPoint("RIGHT", -8, 0)
    closeBtn:SetScript("OnClick", function() Settings:Close() end)

    -- Panel 1: PvP Challenge Alerts
    local pvpPanel = CreateFrame("Frame", nil, drawer)
    pvpPanel:SetPoint("TOPLEFT", 10, -52)
    pvpPanel:SetPoint("TOPRIGHT", -10, -52)
    pvpPanel:SetHeight(118)
    ns.StyleBox(pvpPanel, COLORS.bgPanel, COLORS.border)

    local pvpTitle = pvpPanel:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    pvpTitle:SetPoint("TOPLEFT", 12, -10)
    pvpTitle:SetText("|cff9d4eddPvP Challenge Notifications|r")

    local toggleRow, sw = ns.CreateToggleSwitch(pvpPanel, "Popup Toast Alerts", function(isOn)
        Settings.Set("pvpChallengeNotify", isOn and "TOAST" or "CHAT")
        Settings:Refresh()
        if ns.PvP and ns.PvP.RefreshUI then
            ns.PvP:RefreshUI()
        end
    end)
    toggleRow:SetPoint("TOPLEFT", 12, -32)
    toggleRow:SetPoint("TOPRIGHT", -12, -32)
    if toggleRow.label then
        toggleRow.label:SetTextColor(unpack(COLORS.textLight))
    end
    ui.notifyToggle = sw

    local desc = pvpPanel:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    desc:SetPoint("TOPLEFT", 12, -66)
    desc:SetPoint("TOPRIGHT", -12, -66)
    desc:SetJustifyH("LEFT")
    desc:SetJustifyV("TOP")
    ui.notifyDesc = desc

    -- Panel 2: Interface & Minimap
    local minimapPanel = CreateFrame("Frame", nil, drawer)
    minimapPanel:SetPoint("TOPLEFT", pvpPanel, "BOTTOMLEFT", 0, -10)
    minimapPanel:SetPoint("TOPRIGHT", pvpPanel, "BOTTOMRIGHT", 0, -10)
    minimapPanel:SetHeight(74)
    ns.StyleBox(minimapPanel, COLORS.bgPanel, COLORS.border)

    local mapTitle = minimapPanel:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    mapTitle:SetPoint("TOPLEFT", 12, -10)
    mapTitle:SetText("|cff9d4eddInterface & Minimap|r")

    local mapRow, mapSw = ns.CreateToggleSwitch(minimapPanel, "Show Minimap Button", function(isOn)
        Settings.Set("showMinimapButton", isOn)
        Settings:Refresh()
        if ns.Minimap and ns.Minimap.Refresh then
            ns.Minimap:Refresh()
        end
    end)
    mapRow:SetPoint("TOPLEFT", 12, -34)
    mapRow:SetPoint("TOPRIGHT", -12, -34)
    if mapRow.label then
        mapRow.label:SetTextColor(unpack(COLORS.textLight))
    end
    ui.minimapToggle = mapSw

    -- Lower Panel: Reserved for Future Settings
    local futurePanel = CreateFrame("Frame", nil, drawer)
    futurePanel:SetPoint("TOPLEFT", minimapPanel, "BOTTOMLEFT", 0, -10)
    futurePanel:SetPoint("BOTTOMRIGHT", -10, 12)
    ns.StyleBox(futurePanel, COLORS.bgPanel, COLORS.border)

    local futureText = futurePanel:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    futureText:SetPoint("CENTER", 0, 10)
    futureText:SetWidth(210)
    futureText:SetJustifyH("CENTER")
    futureText:SetText("|cff555566Additional addon preferences will appear here in future updates.|r")

    local verText = futurePanel:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    verText:SetPoint("BOTTOM", 0, 12)
    verText:SetText("|cff888899VoidCasino v" .. (ns.VERSION or "2.8.1") .. "|r")

    self:Refresh()
    return drawer
end
