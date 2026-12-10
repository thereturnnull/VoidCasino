-- ============================================================================
-- VoidCasino - PvP/Deathroll.lua
-- Death Roll PvP Mode Placeholder (Full Escrow Ready at Launch)
-- ============================================================================

local ADDON_NAME, ns = ...

local Deathroll = {
    id            = "DEATHROLL",
    label         = "Death Roll",
    tag           = "DRoll",
    isPlaceholder = true,
    rulesSummary  = "Players alternate rolling 1 to current cap until someone rolls 1.",
}

local ui = {
    shell = nil,
}

function Deathroll:Build(parent)
    local shell = ns.PvP:BuildMatchShell(parent, self)
    ui.shell = shell

    local idleBox = ns.CreatePlaceholderView(
        shell.body,
        "DEATH ROLL",
        "|cffd8b4fe1v1 Descending Roll Duel — Coming Soon|r",
        {
            "Alternating /roll 1-to-N countdown until one player hits 1 and loses the pot.",
            "Full credit escrow is enabled in the PvP Engine and unlocks when this mode launches.",
        }
    )
    idleBox:Show()

    return shell.root
end

function Deathroll:OnMatchStart()
    self:Refresh()
end

function Deathroll:OnAction()
end

function Deathroll:OnMatchEnd()
    self:Refresh()
end

function Deathroll:Refresh()
    if ui.shell then
        ui.shell:Refresh()
    end
end

function Deathroll:OnShow()
    self:Refresh()
end

function Deathroll:OnHide()
end

ns.PvP:RegisterMode(Deathroll.id, Deathroll)
