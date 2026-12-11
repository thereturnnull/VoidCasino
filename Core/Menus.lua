-- ============================================================================
-- VoidCasino - Core/Menus.lua
-- Zero-Taint Cascading Menus, Select Dropdowns & Popovers (Pure Texture)
-- ============================================================================

local ADDON_NAME, ns = ...
local COLORS = ns.COLORS

local CFG = {
    MAX_LEVELS       = 3,
    PANEL_PAD_Y      = 6,
    PANEL_PAD_X      = 6,
    ROW_HEIGHT       = 24,
    HEADER_HEIGHT    = 18,
    SEP_HEIGHT       = 7,
    MIN_WIDTH        = 156,
    SUBMENU_DELAY    = 0.18,
    BASE_LEVEL       = 110,
    BACKDROP_LEVEL   = 100,
    POPOVER_LEVEL    = 115,
}

local Menus = {}
ns.Menus = Menus

local state = {
    backdrop      = nil,
    ticker        = nil,
    panels        = {},
    anchor        = nil,
    activePopover  = nil,
    popoverAnchor  = nil,
    previewPopover = nil,
    previewAnchor  = nil,
    closeTimer     = 0,
    closeFromLvl  = nil,
    panelSpecs    = {}, -- [level] = { itemsOrFn, minWidth, parentRow }
}

local function EvalProp(val)
    if type(val) == "function" then
        return val()
    end
    return val
end

local function ResolveItems(itemsOrFn)
    if type(itemsOrFn) == "function" then
        return itemsOrFn() or {}
    end
    return itemsOrFn or {}
end

local function CancelCloseTimer()
    state.closeFromLvl = nil
    state.closeTimer = 0
    if state.ticker then
        state.ticker:Hide()
    end
end

local function EnsureBackdrop()
    if state.backdrop then return state.backdrop end
    local bd = CreateFrame("Button", "VoidCasinoMenuBackdrop", UIParent)
    bd:SetAllPoints(UIParent)
    bd:SetFrameStrata("DIALOG")
    bd:SetFrameLevel(CFG.BACKDROP_LEVEL)
    bd:EnableMouse(true)
    bd:RegisterForClicks("LeftButtonDown", "RightButtonDown")
    bd:SetScript("OnClick", function()
        Menus.CloseAll()
    end)
    bd:Hide()
    state.backdrop = bd
    return bd
end

local function HidePanelsFrom(fromLevel)
    for lvl = fromLevel, CFG.MAX_LEVELS do
        local p = state.panels[lvl]
        if p then
            p:Hide()
            p.hoveredRow = nil
        end
        state.panelSpecs[lvl] = nil
    end
end

local function ScheduleCloseFrom(fromLevel)
    state.closeFromLvl = fromLevel
    state.closeTimer = CFG.SUBMENU_DELAY
    if not state.ticker then
        local t = CreateFrame("Frame", nil, UIParent)
        t:Hide()
        t:SetScript("OnUpdate", function(self, elapsed)
            if not state.closeFromLvl then
                self:Hide()
                return
            end
            state.closeTimer = state.closeTimer - elapsed
            if state.closeTimer <= 0 then
                local lvl = state.closeFromLvl
                state.closeFromLvl = nil
                self:Hide()
                HidePanelsFrom(lvl)
            end
        end)
        state.ticker = t
    end
    state.ticker:Show()
end

function Menus.CloseAll()
    CancelCloseTimer()
    HidePanelsFrom(1)
    local prevPop = state.activePopover
    if prevPop then
        prevPop:Hide()
        state.activePopover = nil
    end
    state.popoverAnchor = nil
    local prevPreview = state.previewPopover
    if prevPreview then
        prevPreview:Hide()
        state.previewPopover = nil
    end
    state.previewAnchor = nil
    state.anchor = nil
    if state.backdrop then
        state.backdrop:Hide()
    end
    if prevPop and prevPop.onClose then
        prevPop:onClose()
    end
    if prevPreview and prevPreview ~= prevPop and prevPreview.onPreviewClose then
        prevPreview:onPreviewClose()
    end
end

function Menus.HasActiveModal()
    return (state.backdrop and state.backdrop:IsShown()) and true or false
end

function Menus.IsPopoverPinned(popoverFrame)
    return (popoverFrame ~= nil and state.activePopover == popoverFrame and popoverFrame:IsShown()) and true or false
end

function Menus.IsOpenFor(anchorFrame)
    if not anchorFrame then return false end
    if state.anchor == anchorFrame and state.panels[1] and state.panels[1]:IsShown() then
        return true
    end
    if state.popoverAnchor == anchorFrame and state.activePopover and state.activePopover:IsShown() then
        return true
    end
    return false
end

local RenderPanel -- forward declaration

local function ApplyRowVisual(row)
    local item = row.item
    if not item or item.type == "header" or item.type == "separator" then return end

    local isDisabled = EvalProp(item.disabled) and true or false
    local isSelected = EvalProp(item.selected) and true or false
    local isChecked  = EvalProp(item.checked) and true or false

    if isDisabled then
        row.bgTex:SetColorTexture(0, 0, 0, 0)
        row.label:SetTextColor(0.42, 0.41, 0.50, 1)
    elseif row.isHovered then
        row.bgTex:SetColorTexture(unpack(COLORS.bgHover))
        row.label:SetTextColor(unpack(COLORS.textLight))
    elseif isSelected then
        row.bgTex:SetColorTexture(0.14, 0.09, 0.23, 0.75)
        row.label:SetTextColor(unpack(COLORS.textLight))
    else
        row.bgTex:SetColorTexture(0, 0, 0, 0)
        row.label:SetTextColor(unpack(COLORS.textLight))
    end

    if isSelected then
        row.accent:Show()
    else
        row.accent:Hide()
    end

    if isChecked then
        row.check:SetText("|cff42d98f*|r")
        row.check:Show()
    else
        row.check:Hide()
    end

    local textVal = EvalProp(item.label) or ""
    row.label:SetText(textVal)

    local rightVal = EvalProp(item.rightText)
    if item.submenu then
        if rightVal and rightVal ~= "" then
            row.right:SetText(tostring(rightVal) .. " |cff9d4edd>|r")
        else
            row.right:SetText("|cff9d4edd>|r")
        end
    elseif rightVal and rightVal ~= "" then
        row.right:SetText(tostring(rightVal))
    else
        row.right:SetText("")
    end
end

local function RefreshAllOpenPanels()
    for lvl = 1, CFG.MAX_LEVELS do
        local p = state.panels[lvl]
        if p and p:IsShown() then
            for _, row in ipairs(p.rows) do
                if row:IsShown() then
                    ApplyRowVisual(row)
                end
            end
        end
    end
end

local function CreateRowWidget(panel)
    local row = CreateFrame("Button", nil, panel)
    row:EnableMouse(true)

    row.bgTex = row:CreateTexture(nil, "BACKGROUND")
    row.bgTex:SetAllPoints()
    row.bgTex:SetColorTexture(0, 0, 0, 0)

    row.accent = row:CreateTexture(nil, "ARTWORK")
    row.accent:SetWidth(2)
    row.accent:SetPoint("TOPLEFT", 1, -2)
    row.accent:SetPoint("BOTTOMLEFT", 1, 2)
    row.accent:SetColorTexture(unpack(COLORS.purpleBright))
    row.accent:Hide()

    row.sepTex = row:CreateTexture(nil, "ARTWORK")
    row.sepTex:SetHeight(1)
    row.sepTex:SetPoint("LEFT", 6, 0)
    row.sepTex:SetPoint("RIGHT", -6, 0)
    row.sepTex:SetColorTexture(unpack(COLORS.divider))
    row.sepTex:Hide()

    row.check = row:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    row.check:SetPoint("LEFT", 7, -1)
    row.check:SetWidth(12)
    row.check:SetJustifyH("CENTER")
    row.check:Hide()

    row.right = row:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    row.right:SetPoint("RIGHT", -8, 0)
    row.right:SetJustifyH("RIGHT")

    row.label = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    row.label:SetPoint("LEFT", 20, 0)
    row.label:SetPoint("RIGHT", row.right, "LEFT", -8, 0)
    row.label:SetJustifyH("LEFT")
    row.label:SetWordWrap(false)

    row.headerText = row:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    row.headerText:SetPoint("LEFT", 8, 0)
    row.headerText:SetPoint("RIGHT", -8, 0)
    row.headerText:SetJustifyH("LEFT")
    row.headerText:SetWordWrap(false)
    row.headerText:SetTextColor(unpack(COLORS.textMuted))
    row.headerText:Hide()

    row:SetScript("OnEnter", function(self)
        local item = self.item
        if not item or item.type == "header" or item.type == "separator" then return end
        CancelCloseTimer()
        if EvalProp(item.disabled) then return end

        self.isHovered = true
        ApplyRowVisual(self)

        local lvl = self.level or 1
        if item.submenu and lvl < CFG.MAX_LEVELS then
            local subItems = ResolveItems(item.submenu)
            if #subItems > 0 then
                RenderPanel(lvl + 1, item.submenu, self, {
                    isSubmenu = true,
                    minWidth  = item.subMinWidth or CFG.MIN_WIDTH,
                })
            else
                HidePanelsFrom(lvl + 1)
            end
        elseif lvl < CFG.MAX_LEVELS then
            local child = state.panels[lvl + 1]
            if child and child:IsShown() then
                ScheduleCloseFrom(lvl + 1)
            end
        end
    end)

    row:SetScript("OnLeave", function(self)
        self.isHovered = false
        ApplyRowVisual(self)
        local lvl = self.level or 1
        local child = state.panels[lvl + 1]
        if child and child:IsShown() and not (child.IsMouseOver and child:IsMouseOver()) then
            ScheduleCloseFrom(lvl + 1)
        end
    end)

    row:SetScript("OnClick", function(self)
        local item = self.item
        if not item or item.type == "header" or item.type == "separator" then return end
        if EvalProp(item.disabled) then return end

        if item.submenu and (self.level or 1) < CFG.MAX_LEVELS then
            CancelCloseTimer()
            local subItems = ResolveItems(item.submenu)
            if #subItems > 0 then
                RenderPanel((self.level or 1) + 1, item.submenu, self, {
                    isSubmenu = true,
                    minWidth  = item.subMinWidth or CFG.MIN_WIDTH,
                })
            end
            return
        end

        if item.keepOpen then
            if item.onClick then item.onClick(item) end
            RefreshAllOpenPanels()
        else
            local cb = item.onClick
            Menus.CloseAll()
            if cb then cb(item) end
        end
    end)

    return row
end

local function EnsurePanel(level)
    if state.panels[level] then return state.panels[level] end
    local p = CreateFrame("Frame", "VoidCasinoMenuLevel" .. level, UIParent)
    p:SetFrameStrata("DIALOG")
    p:SetFrameLevel(CFG.BASE_LEVEL + level * 10)
    p:SetClampedToScreen(true)
    p:EnableMouse(true)
    ns.StyleBox(p, COLORS.bgMenu, COLORS.purpleBright)
    p.rows = {}
    p:SetScript("OnEnter", function()
        CancelCloseTimer()
    end)
    p:SetScript("OnLeave", function()
        if level > 1 then
            local parentSpec = state.panelSpecs[level]
            local parentRow = parentSpec and parentSpec.parentRow
            if parentRow and parentRow.IsMouseOver and parentRow:IsMouseOver() then
                return
            end
            ScheduleCloseFrom(level)
        end
    end)
    p:Hide()
    state.panels[level] = p
    return p
end

RenderPanel = function(level, itemsOrFn, anchorFrame, opts)
    opts = opts or {}
    local items = ResolveItems(itemsOrFn)
    local panel = EnsurePanel(level)
    HidePanelsFrom(level + 1)
    state.panelSpecs[level] = {
        itemsOrFn = itemsOrFn,
        minWidth  = opts.minWidth,
        parentRow = opts.isSubmenu and anchorFrame or nil,
    }

    local measureWidth = opts.minWidth or CFG.MIN_WIDTH
    local yOffset = CFG.PANEL_PAD_Y
    local autoSubRow = nil

    for i, item in ipairs(items) do
        local row = panel.rows[i]
        if not row then
            row = CreateRowWidget(panel)
            panel.rows[i] = row
        end
        row.item = item
        row.level = level
        row.isHovered = false

        row:ClearAllPoints()
        row:SetPoint("TOPLEFT", panel, "TOPLEFT", CFG.PANEL_PAD_X, -yOffset)
        row:SetPoint("TOPRIGHT", panel, "TOPRIGHT", -CFG.PANEL_PAD_X, -yOffset)

        if item.type == "separator" then
            row:SetHeight(CFG.SEP_HEIGHT)
            row:EnableMouse(false)
            row.bgTex:SetColorTexture(0, 0, 0, 0)
            row.accent:Hide()
            row.check:Hide()
            row.label:Hide()
            row.right:Hide()
            row.headerText:Hide()
            row.sepTex:Show()
            yOffset = yOffset + CFG.SEP_HEIGHT
        elseif item.type == "header" then
            row:SetHeight(CFG.HEADER_HEIGHT)
            row:EnableMouse(false)
            row.bgTex:SetColorTexture(0, 0, 0, 0)
            row.accent:Hide()
            row.check:Hide()
            row.label:Hide()
            row.right:Hide()
            row.sepTex:Hide()
            row.headerText:SetText(EvalProp(item.label) or "")
            row.headerText:Show()
            local hw = (row.headerText:GetStringWidth() or 60) + 28
            if hw > measureWidth then measureWidth = hw end
            yOffset = yOffset + CFG.HEADER_HEIGHT
        else
            row:SetHeight(CFG.ROW_HEIGHT)
            row:EnableMouse(true)
            row.sepTex:Hide()
            row.headerText:Hide()
            row.label:Show()
            row.right:Show()
            ApplyRowVisual(row)

            local lw = row.label:GetStringWidth() or 60
            local rw = row.right:GetStringWidth() or 0
            local needed = 36 + lw + (rw > 0 and (rw + 14) or 0) + (CFG.PANEL_PAD_X * 2)
            if needed > measureWidth then measureWidth = needed end

            if opts.autoOpenSubmenu and item.id == opts.autoOpenSubmenu and item.submenu then
                autoSubRow = row
            end
            yOffset = yOffset + CFG.ROW_HEIGHT
        end
        row:Show()
    end

    for i = #items + 1, #panel.rows do
        panel.rows[i]:Hide()
        panel.rows[i].item = nil
    end

    local totalW = math.min(340, math.max(CFG.MIN_WIDTH, math.ceil(measureWidth)))
    local totalH = yOffset + CFG.PANEL_PAD_Y
    panel:SetSize(totalW, totalH)
    panel:ClearAllPoints()

    if opts.isSubmenu and anchorFrame then
        local screenRight = (UIParent and UIParent.GetRight and UIParent:GetRight()) or (GetScreenWidth and GetScreenWidth()) or 1280
        local rowRight = (anchorFrame.GetRight and anchorFrame:GetRight()) or 0
        if (rowRight + totalW + 12) > screenRight then
            panel:SetPoint("TOPRIGHT", anchorFrame, "TOPLEFT", -2, 4)
        else
            panel:SetPoint("TOPLEFT", anchorFrame, "TOPRIGHT", 2, 4)
        end
    elseif anchorFrame then
        if opts.align == "RIGHT" then
            panel:SetPoint("TOPRIGHT", anchorFrame, "BOTTOMRIGHT", 0, -3)
        else
            panel:SetPoint("TOPLEFT", anchorFrame, "BOTTOMLEFT", 0, -3)
        end
    else
        panel:SetPoint("CENTER")
    end

    panel:Show()

    if autoSubRow and level < CFG.MAX_LEVELS then
        local subItems = ResolveItems(autoSubRow.item.submenu)
        if #subItems > 0 then
            RenderPanel(level + 1, autoSubRow.item.submenu, autoSubRow, {
                isSubmenu = true,
                minWidth  = autoSubRow.item.subMinWidth or CFG.MIN_WIDTH,
            })
        end
    end

    return panel
end

function Menus.Open(anchorFrame, itemsOrFn, opts)
    Menus.CloseAll()
    local bd = EnsureBackdrop()
    bd:Show()
    state.anchor = anchorFrame
    RenderPanel(1, itemsOrFn, anchorFrame, opts)
end

function Menus.Toggle(anchorFrame, itemsOrFn, opts)
    if Menus.IsOpenFor(anchorFrame) then
        Menus.CloseAll()
    else
        Menus.Open(anchorFrame, itemsOrFn, opts)
    end
end

function Menus.OpenPopover(popoverFrame, anchorFrame, opts)
    if not popoverFrame then return end
    opts = opts or {}
    Menus.CloseAll()
    state.previewPopover = nil
    state.previewAnchor = nil
    local bd = EnsureBackdrop()
    bd:Show()

    popoverFrame:SetFrameStrata("DIALOG")
    popoverFrame:SetFrameLevel(CFG.POPOVER_LEVEL)
    popoverFrame:SetClampedToScreen(true)
    popoverFrame:ClearAllPoints()
    if anchorFrame then
        if opts.align == "RIGHT" then
            popoverFrame:SetPoint("TOPRIGHT", anchorFrame, "BOTTOMRIGHT", 0, -4)
        else
            popoverFrame:SetPoint("TOPLEFT", anchorFrame, "BOTTOMLEFT", 0, -4)
        end
    else
        popoverFrame:SetPoint("CENTER")
    end
    popoverFrame:Show()

    state.activePopover = popoverFrame
    state.popoverAnchor = anchorFrame
end

function Menus.ClosePreviewPopover(popoverFrame)
    local prev = state.previewPopover
    if prev and (not popoverFrame or prev == popoverFrame) then
        prev:Hide()
        state.previewPopover = nil
        state.previewAnchor = nil
        if prev.onPreviewClose then
            prev:onPreviewClose()
        end
    end
end

function Menus.OpenPreviewPopover(popoverFrame, anchorFrame, opts)
    if not popoverFrame or Menus.HasActiveModal() then return false end
    opts = opts or {}
    if state.previewPopover and state.previewPopover ~= popoverFrame then
        Menus.ClosePreviewPopover(state.previewPopover)
    end

    popoverFrame:SetFrameStrata("DIALOG")
    popoverFrame:SetFrameLevel(CFG.POPOVER_LEVEL)
    popoverFrame:SetClampedToScreen(true)
    popoverFrame:ClearAllPoints()
    if anchorFrame then
        if opts.align == "RIGHT" then
            popoverFrame:SetPoint("TOPRIGHT", anchorFrame, "BOTTOMRIGHT", 0, -4)
        else
            popoverFrame:SetPoint("TOPLEFT", anchorFrame, "BOTTOMLEFT", 0, -4)
        end
    else
        popoverFrame:SetPoint("CENTER")
    end
    popoverFrame:Show()

    state.previewPopover = popoverFrame
    state.previewAnchor = anchorFrame
    return true
end

function Menus.TogglePopover(popoverFrame, anchorFrame, opts)
    if state.activePopover == popoverFrame and popoverFrame:IsShown() then
        Menus.CloseAll()
    else
        Menus.OpenPopover(popoverFrame, anchorFrame, opts)
    end
end

-- ============================================================================
-- Reusable Select Dropdown Widget (Zero BackdropTemplate)
-- ============================================================================
function ns.CreateDropdown(parent, width, height, opts)
    opts = opts or {}
    local dd = CreateFrame("Button", nil, parent)
    dd:SetSize(width or 160, height or 24)
    ns.StyleBox(dd, COLORS.bgInput, COLORS.border)

    dd.options = {}
    dd.value = nil
    dd.placeholder = opts.placeholder or "Select..."
    dd.onChange = opts.onChange
    dd.isEnabled = true

    dd.arrow = dd:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    dd.arrow:SetPoint("RIGHT", -8, 0)
    dd.arrow:SetText("|cff9d4eddv|r")

    dd.valueText = dd:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    dd.valueText:SetPoint("LEFT", 8, 0)
    dd.valueText:SetPoint("RIGHT", dd.arrow, "LEFT", -6, 0)
    dd.valueText:SetJustifyH("LEFT")
    dd.valueText:SetWordWrap(false)
    dd.valueText:SetTextColor(unpack(COLORS.textLight))

    local function FindOption(val)
        for _, opt in ipairs(dd.options) do
            if opt.value == val then return opt end
        end
        return nil
    end

    function dd:Refresh()
        local opt = FindOption(self.value)
        if opt then
            self.valueText:SetText(opt.label or tostring(opt.value))
            self.valueText:SetTextColor(unpack(COLORS.textLight))
        else
            self.valueText:SetText(self.placeholder)
            self.valueText:SetTextColor(unpack(COLORS.textMuted))
        end
    end

    function dd:SetOptions(list)
        self.options = list or {}
        self:Refresh()
    end

    function dd:SetValue(val, silent)
        self.value = val
        self:Refresh()
        if not silent and self.onChange then
            self.onChange(val, FindOption(val))
        end
    end

    function dd:GetValue()
        return self.value
    end

    function dd:SetPlaceholder(text)
        self.placeholder = text or "Select..."
        self:Refresh()
    end

    function dd:SetEnabled(enabled)
        self.isEnabled = enabled and true or false
        ns.SetButtonEnabled(self, self.isEnabled)
        if not self.isEnabled and Menus.IsOpenFor(self) then
            Menus.CloseAll()
        end
    end

    dd:SetScript("OnEnter", function(self)
        if not self.isEnabled then return end
        ns.StyleBox(self, COLORS.bgHover, COLORS.purpleBright)
    end)

    dd:SetScript("OnLeave", function(self)
        ns.StyleBox(self, COLORS.bgInput, COLORS.border)
    end)

    dd:SetScript("OnClick", function(self)
        if not self.isEnabled then return end
        local items = {}
        for _, opt in ipairs(self.options) do
            local captured = opt
            table.insert(items, {
                label     = captured.menuLabel or captured.label or tostring(captured.value),
                rightText = captured.rightText,
                disabled  = captured.disabled,
                selected  = (captured.value == self.value),
                onClick   = function()
                    self:SetValue(captured.value, false)
                end,
            })
        end
        Menus.Toggle(self, items, {
            minWidth = self:GetWidth(),
            align    = opts.align or "LEFT",
        })
    end)

    dd:Refresh()
    return dd
end
