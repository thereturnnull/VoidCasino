-- ============================================================================
-- VoidCasino - Systems/Minimap.lua
-- 360-Degree Draggable Minimap Button & Addon Compartment Dropdown Integration
-- ============================================================================

local ADDON_NAME, ns = ...

local CFG = {
    DEFAULT_ANGLE = 220,
    RIM_OFFSET    = 6,
    SUIT_TEXTURE  = "Interface\\AddOns\\VoidCasino\\Assets\\Suits",
    SPADE_COORDS  = { 0.005, 0.495, 0.005, 0.495 },
}

local MinimapMod = {}
ns.Minimap = MinimapMod

local state = {
    initialized   = false,
    dragging      = false,
    pvpCount      = 0,
    minimapHooked = false,
}

local ui = {
    button = nil,
    badge  = nil,
}

-- ============================================================================
-- Shared Tooltip Builder (Minimap Button & Addon Compartment)
-- ============================================================================
local function PopulateTooltip(anchorFrame, anchorPoint)
    if not GameTooltip then return end
    GameTooltip:SetOwner(anchorFrame or UIParent, anchorPoint or "ANCHOR_LEFT")
    GameTooltip:ClearLines()
    GameTooltip:AddDoubleLine("|cff9d4eddVoid|r|cffffffffCasino|r", "|cff888899v" .. (ns.VERSION or "2.10.0") .. "|r")

    if ns.db then
        local credits = ns.FormatCredits and ns.FormatCredits(ns.db.credits) or string.format("%.2f", ns.db.credits or 0)
        GameTooltip:AddDoubleLine("|cff888899Credits:|r", "|cffb57edcC|r |cffffffff" .. credits .. "|r")
    end

    local pending = (ns.PvP and ns.PvP.GetIncomingCount and ns.PvP:GetIncomingCount()) or state.pvpCount or 0
    if pending > 0 then
        GameTooltip:AddDoubleLine("|cfff5c747PvP Invites:|r", "|cfff5c747" .. tostring(pending) .. " waiting|r")
    end

    GameTooltip:AddLine(" ")
    GameTooltip:AddLine("|cffd8b4feLeft-Click:|r Toggle VoidCasino Hub", 1, 1, 1)
    GameTooltip:AddLine("|cffd8b4feRight-Click:|r Open Settings", 1, 1, 1)
    if anchorFrame == ui.button then
        GameTooltip:AddLine("|cffd8b4feDrag:|r Move around Minimap", 1, 1, 1)
    end
    GameTooltip:Show()
end

-- ============================================================================
-- Global Addon Compartment Callbacks (Registered via VoidCasino.toc)
-- ============================================================================
function VoidCasino_OnAddonCompartmentClick(_, buttonArg)
    local btn = (type(buttonArg) == "table" and buttonArg.buttonName) or buttonArg
    if btn == "RightButton" then
        if ns.OpenHubToSettings then ns.OpenHubToSettings() end
    else
        if ns.ToggleHub then ns.ToggleHub() end
    end
end

function VoidCasino_OnAddonCompartmentEnter(arg1, arg2)
    local anchor = (type(arg2) == "table" and arg2.GetObjectType and arg2)
        or (type(arg1) == "table" and arg1.GetObjectType and arg1)
        or AddonCompartmentFrame
        or UIParent
    PopulateTooltip(anchor, "ANCHOR_LEFT")
end

function VoidCasino_OnAddonCompartmentLeave()
    if GameTooltip then
        GameTooltip:Hide()
    end
end

-- ============================================================================
-- 360-Degree Draggable Minimap Button
-- ============================================================================
local function UpdateButtonPosition(angleDeg)
    if not ui.button or not Minimap then return end
    local angle = tonumber(angleDeg) or CFG.DEFAULT_ANGLE
    local rad = math.rad(angle)
    local w = Minimap:GetWidth()
    if not w or w <= 0 then w = 140 end
    local mScale = (Minimap.GetEffectiveScale and Minimap:GetEffectiveScale()) or 1
    local bScale = (ui.button.GetEffectiveScale and ui.button:GetEffectiveScale()) or 1
    if bScale <= 0 then bScale = 1 end
    local radius = ((w * 0.5) * (mScale / bScale)) + CFG.RIM_OFFSET
    ui.button:ClearAllPoints()
    ui.button:SetPoint("CENTER", Minimap, "CENTER", math.cos(rad) * radius, math.sin(rad) * radius)
end

local function BuildMinimapButton()
    if ui.button or not Minimap then return ui.button end

    -- Parent to UIParent so minimap button collectors scanning Minimap:GetChildren()
    -- cannot hijack/hide this button while VoidCasino manages its own toggle.
    local btn = CreateFrame("Button", "VoidCasinoMinimapButton", UIParent)
    btn:SetSize(32, 32)
    btn:EnableMouse(true)
    btn:SetFrameStrata("MEDIUM")
    if btn.SetFixedFrameStrata then
        btn:SetFixedFrameStrata(true)
    end
    btn:SetFrameLevel(20)
    if btn.SetFixedFrameLevel then
        btn:SetFixedFrameLevel(true)
    end
    btn:SetClampedToScreen(true)
    btn:RegisterForClicks("LeftButtonUp", "RightButtonUp")
    btn:RegisterForDrag("LeftButton")

    local bg = btn:CreateTexture(nil, "BACKGROUND")
    bg:SetTexture("Interface\\Minimap\\UI-Minimap-Background")
    bg:SetSize(24, 24)
    bg:SetPoint("CENTER", 0, 0)
    bg:SetVertexColor(0.06, 0.05, 0.10, 0.95)
    btn.bg = bg

    local icon = btn:CreateTexture(nil, "ARTWORK")
    icon:SetTexture(CFG.SUIT_TEXTURE)
    icon:SetTexCoord(CFG.SPADE_COORDS[1], CFG.SPADE_COORDS[2], CFG.SPADE_COORDS[3], CFG.SPADE_COORDS[4])
    icon:SetSize(18, 18)
    icon:SetPoint("CENTER", 0, 0)
    btn.icon = icon

    local border = btn:CreateTexture(nil, "OVERLAY")
    border:SetTexture("Interface\\Minimap\\MiniMap-TrackingBorder")
    border:SetSize(54, 54)
    border:SetPoint("TOPLEFT", 0, 0)
    btn.border = border

    btn:SetHighlightTexture("Interface\\Minimap\\UI-Minimap-ZoomButton-Highlight", "ADD")

    local badge = btn:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    badge:SetPoint("TOPRIGHT", -3, -3)
    badge:SetText("|cfff5c747!|r")
    badge:Hide()
    ui.badge = badge

    btn:SetScript("OnDragStart", function(self)
        state.dragging = true
        self:LockHighlight()
        if GameTooltip then GameTooltip:Hide() end
        self:SetScript("OnUpdate", function()
            local mx, my = Minimap:GetCenter()
            local cx, cy = GetCursorPosition()
            local mScale = (Minimap.GetEffectiveScale and Minimap:GetEffectiveScale()) or 1
            if not mx or not my or not cx or not cy or mScale <= 0 then return end
            cx, cy = cx / mScale, cy / mScale
            local atanFn = math.atan2 or math.atan
            local angle = math.deg(atanFn(cy - my, cx - mx))
            if angle < 0 then angle = angle + 360 end
            UpdateButtonPosition(angle)
            if ns.Settings and ns.Settings.Set then
                ns.Settings.Set("minimapAngle", angle)
            end
        end)
    end)

    btn:SetScript("OnDragStop", function(self)
        state.dragging = false
        self:UnlockHighlight()
        self:SetScript("OnUpdate", nil)
    end)

    btn:SetScript("OnHide", function(self)
        state.dragging = false
        self:UnlockHighlight()
        self:SetScript("OnUpdate", nil)
    end)

    btn:SetScript("OnClick", function(self, mouseBtn)
        if state.dragging then return end
        if mouseBtn == "RightButton" then
            if ns.OpenHubToSettings then ns.OpenHubToSettings() end
        else
            if ns.ToggleHub then ns.ToggleHub() end
        end
    end)

    btn:SetScript("OnEnter", function(self)
        if state.dragging then return end
        PopulateTooltip(self, "ANCHOR_LEFT")
    end)

    btn:SetScript("OnLeave", function()
        if GameTooltip then GameTooltip:Hide() end
    end)

    if not state.minimapHooked and Minimap.HookScript then
        state.minimapHooked = true
        Minimap:HookScript("OnShow", function() MinimapMod:Refresh() end)
        Minimap:HookScript("OnHide", function() MinimapMod:Refresh() end)
        Minimap:HookScript("OnSizeChanged", function() MinimapMod:Refresh() end)
    end

    ui.button = btn
    return btn
end

-- ============================================================================
-- Public API
-- ============================================================================
function MinimapMod:SetPvPBadge(count)
    state.pvpCount = tonumber(count) or 0
    if not ui.badge then return end
    if state.pvpCount > 0 then
        ui.badge:Show()
    else
        ui.badge:Hide()
    end
end

function MinimapMod:Refresh()
    if not ui.button then
        BuildMinimapButton()
    end
    if not ui.button then return end
    local showBtn = true
    local angle = CFG.DEFAULT_ANGLE
    if ns.Settings then
        if ns.Settings.IsMinimapButtonShown then
            showBtn = ns.Settings.IsMinimapButtonShown()
        end
        if ns.Settings.Get then
            angle = tonumber(ns.Settings.Get("minimapAngle", CFG.DEFAULT_ANGLE)) or CFG.DEFAULT_ANGLE
        end
    end
    UpdateButtonPosition(angle)
    if showBtn and Minimap and Minimap:IsShown() then
        ui.button:Show()
    else
        ui.button:Hide()
    end
    self:SetPvPBadge(state.pvpCount)
end

function MinimapMod:Init()
    if state.initialized then return end
    state.initialized = true
    BuildMinimapButton()
    self:Refresh()
end
