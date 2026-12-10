-- ============================================================================
-- VoidCasino - PvP/HighCard.lua
-- High Card PvP Mode Placeholder (Full Escrow Ready at Launch)
-- ============================================================================

local ADDON_NAME, ns = ...

local HighCard = {
    id            = "HIGHCARD",
    label         = "High Card",
    tag           = "HCard",
    isPlaceholder = true,
    rulesSummary  = "Head-to-head Ace-high card draw using shared deck & war tiebreaker.",
}

local ui = {
    shell = nil,
}

function HighCard:Build(parent)
    local shell = ns.PvP:BuildMatchShell(parent, self)
    ui.shell = shell

    local idleBox = ns.CreatePlaceholderView(
        shell.body,
        "HIGH CARD",
        "|cffd8b4fe1v1 Ace-High Showdown — Coming Soon|r",
        {
            "Both players draw from a verified shared shoe powered by Core/Cards.lua; ties trigger War.",
            "Full credit escrow is enabled in the PvP Engine and unlocks when this mode launches.",
        }
    )
    idleBox:Show()

    return shell.root
end

function HighCard:OnMatchStart()
    self:Refresh()
end

function HighCard:OnAction()
end

function HighCard:OnMatchEnd()
    self:Refresh()
end

function HighCard:Refresh()
    if ui.shell then
        ui.shell:Refresh()
    end
end

function HighCard:OnShow()
    self:Refresh()
end

function HighCard:OnHide()
end

ns.PvP:RegisterMode(HighCard.id, HighCard)
