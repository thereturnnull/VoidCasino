-- ============================================================================
-- VoidCasino - Core/UI.lua
-- Shared UI Primitives (Pure Texture Styling, Zero BackdropTemplate Taint)
-- ============================================================================

local ADDON_NAME, ns = ...
local COLORS = ns.COLORS

function ns.StyleBox(frame, bgCol, borderCol)
    if not frame.bgTex then
        frame.bgTex = frame:CreateTexture(nil, "BACKGROUND")
        frame.bgTex:SetAllPoints()
    end
    frame.bgTex:SetColorTexture(bgCol[1], bgCol[2], bgCol[3], bgCol[4] or 1)

    if borderCol then
        if not frame.borders then
            frame.borders = {}
            for i = 1, 4 do
                frame.borders[i] = frame:CreateTexture(nil, "BORDER")
            end
        end
        local b = frame.borders
        b[1]:SetPoint("TOPLEFT", 0, 0); b[1]:SetPoint("TOPRIGHT", 0, 0); b[1]:SetHeight(1)
        b[2]:SetPoint("BOTTOMLEFT", 0, 0); b[2]:SetPoint("BOTTOMRIGHT", 0, 0); b[2]:SetHeight(1)
        b[3]:SetPoint("TOPLEFT", 0, 0); b[3]:SetPoint("BOTTOMLEFT", 0, 0); b[3]:SetWidth(1)
        b[4]:SetPoint("TOPRIGHT", 0, 0); b[4]:SetPoint("BOTTOMRIGHT", 0, 0); b[4]:SetWidth(1)
        for i = 1, 4 do
            b[i]:SetColorTexture(borderCol[1], borderCol[2], borderCol[3], borderCol[4] or 1)
        end
    end
end

function ns.CreateCustomButton(parent, width, height, label, isPrimary)
    local btn = CreateFrame("Button", nil, parent)
    btn:SetSize(width, height)
    local baseCol = isPrimary and COLORS.purpleBtn or COLORS.bgInput
    local brdCol  = isPrimary and COLORS.purpleBright or COLORS.border
    ns.StyleBox(btn, baseCol, brdCol)

    btn.isPrimary = isPrimary
    btn.label = btn:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    btn.label:SetPoint("CENTER")
    btn.label:SetText(label)
    btn.label:SetTextColor(unpack(COLORS.textLight))

    btn:SetScript("OnEnter", function(self)
        if self.IsEnabled and not self:IsEnabled() then return end
        if self.isPrimary then
            self.bgTex:SetColorTexture(unpack(COLORS.purpleHover))
        else
            self.bgTex:SetColorTexture(0.14, 0.13, 0.20, 1)
        end
    end)
    btn:SetScript("OnLeave", function(self)
        if self.isPrimary then
            self.bgTex:SetColorTexture(unpack(self.customCol or COLORS.purpleBtn))
        else
            self.bgTex:SetColorTexture(unpack(self.customCol or COLORS.bgInput))
        end
    end)
    return btn
end

function ns.SetButtonEnabled(btn, enabled)
    if not btn then return end
    if enabled then
        btn:Enable()
        btn:SetAlpha(1.0)
    else
        btn:Disable()
        btn:SetAlpha(0.38)
    end
end

function ns.CreateToggleSwitch(parent, labelText, onToggle)
    local container = CreateFrame("Frame", nil, parent)
    container:SetSize(206, 26)

    local lbl = container:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    lbl:SetPoint("LEFT", 0, 0)
    lbl:SetText(labelText)
    lbl:SetTextColor(unpack(COLORS.textMuted))

    local sw = CreateFrame("Button", nil, container)
    sw:SetSize(40, 20)
    sw:SetPoint("RIGHT", 0, 0)
    ns.StyleBox(sw, COLORS.bgInput, COLORS.border)

    local knob = sw:CreateTexture(nil, "ARTWORK")
    knob:SetSize(14, 14)
    knob:SetPoint("LEFT", 3, 0)
    knob:SetColorTexture(0.45, 0.45, 0.52, 1)

    sw.state = false
    local function UpdateVisual()
        if sw.state then
            sw.bgTex:SetColorTexture(unpack(COLORS.purpleBtn))
            knob:ClearAllPoints()
            knob:SetPoint("RIGHT", -3, 0)
            knob:SetColorTexture(1, 1, 1, 1)
        else
            sw.bgTex:SetColorTexture(unpack(COLORS.bgInput))
            knob:ClearAllPoints()
            knob:SetPoint("LEFT", 3, 0)
            knob:SetColorTexture(0.45, 0.45, 0.52, 1)
        end
    end

    function sw:SetState(newState)
        self.state = newState and true or false
        UpdateVisual()
    end

    function sw:GetState()
        return self.state and true or false
    end

    sw:SetScript("OnClick", function(self)
        self.state = not self.state
        UpdateVisual()
        if onToggle then onToggle(self.state) end
    end)

    container.label = lbl
    return container, sw
end

function ns.CreateEditBox(parent, width, height, defaultText)
    local eb = CreateFrame("EditBox", nil, parent)
    eb:SetSize(width, height)
    eb:SetAutoFocus(false)
    eb:SetFontObject("GameFontHighlightSmall")
    eb:SetTextInsets(6, 6, 0, 0)
    eb:SetTextColor(unpack(COLORS.textLight))
    ns.StyleBox(eb, COLORS.bgInput, COLORS.border)

    if defaultText ~= nil then
        eb:SetText(tostring(defaultText))
    end

    eb:SetScript("OnEscapePressed", function(self) self:ClearFocus() end)
    eb:SetScript("OnEnterPressed", function(self) self:ClearFocus() end)
    return eb
end

function ns.CreatePlaceholderView(parent, titleText, subtitleText, detailLines)
    local f = CreateFrame("Frame", nil, parent)
    f:SetAllPoints()
    ns.StyleBox(f, COLORS.bgPanel, COLORS.border)

    local title = f:CreateFontString(nil, "OVERLAY", "GameFontNormalHuge")
    title:SetPoint("CENTER", 0, 32)
    title:SetText("|cff9d4edd" .. string.upper(titleText or "COMING SOON") .. "|r")

    local sub = f:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    sub:SetPoint("TOP", title, "BOTTOM", 0, -8)
    sub:SetText(subtitleText or "|cff888899Module slot ready — coming soon.|r")

    if type(detailLines) == "table" then
        local anchor = sub
        for idx, line in ipairs(detailLines) do
            local fs = f:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
            fs:SetPoint("TOP", anchor, "BOTTOM", 0, (idx == 1) and -12 or -4)
            fs:SetTextColor(unpack(COLORS.textMuted))
            fs:SetText(line)
            anchor = fs
        end
    end

    f:Hide()
    return f
end
