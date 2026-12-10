-- ============================================================================
-- VoidCasino - PvP/Minesweeper.lua
-- Minesweeper Duel PvP Mode Placeholder (Full Escrow Ready at Launch)
-- ============================================================================

local ADDON_NAME, ns = ...

local Minesweeper = {
    id            = "MINESWEEPER",
    label         = "Minesweeper",
    tag           = "Mines",
    isPlaceholder = true,
    rulesSummary  = "Head-to-head minefield duel on a shared commit-reveal seed grid.",
}

local ui = {
    shell = nil,
}

function Minesweeper:Build(parent)
    local shell = ns.PvP:BuildMatchShell(parent, self)
    ui.shell = shell

    local idleBox = ns.CreatePlaceholderView(
        shell.body,
        "MINESWEEPER DUEL",
        "|cffd8b4fe1v1 Shared-Grid Minefield — Coming Soon|r",
        {
            "Clear tiles on an identical commit-reveal minefield; hit a mine or finish slower and lose.",
            "Full credit escrow is enabled in the PvP Engine and unlocks when this mode launches.",
        }
    )
    idleBox:Show()

    return shell.root
end

function Minesweeper:OnMatchStart()
    self:Refresh()
end

function Minesweeper:OnAction()
end

function Minesweeper:OnMatchEnd()
    self:Refresh()
end

function Minesweeper:Refresh()
    if ui.shell then
        ui.shell:Refresh()
    end
end

function Minesweeper:OnShow()
    self:Refresh()
end

function Minesweeper:OnHide()
end

ns.PvP:RegisterMode(Minesweeper.id, Minesweeper)
