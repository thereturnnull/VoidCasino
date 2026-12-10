-- ============================================================================
-- VoidCasino - Core/Theme.lua
-- Addon Identity, Shared Palette & Semantic Colors (Zero BackdropTemplate)
-- ============================================================================

local ADDON_NAME, ns = ...

ns.ADDON_NAME  = ADDON_NAME
ns.ADDON_PREFIX = "VOIDCASINO"
ns.VERSION     = "2.12.0"

-- Palette: Deep Obsidian, Dark Slate, Neon Purple & Semantic Accents
ns.COLORS = {
    bgMain       = {0.05, 0.05, 0.07, 0.97},
    bgPanel      = {0.08, 0.08, 0.11, 1.00},
    bgInput      = {0.04, 0.04, 0.06, 1.00},
    bgMenu       = {0.06, 0.06, 0.09, 0.99},
    bgHover      = {0.14, 0.12, 0.22, 1.00},
    border       = {0.16, 0.15, 0.22, 1.00},
    divider      = {0.18, 0.17, 0.25, 0.85},
    purpleBright = {0.62, 0.31, 0.87, 1.00}, -- #9D4EDD
    purpleBtn    = {0.48, 0.17, 0.75, 1.00}, -- #7B2CBF
    purpleHover  = {0.68, 0.39, 0.93, 1.00},
    purpleDim    = {0.24, 0.12, 0.38, 0.65},
    crashRed     = {0.92, 0.24, 0.32, 1.00},
    crashRedDim  = {0.35, 0.09, 0.13, 0.55},
    textLight    = {0.95, 0.95, 0.98, 1.00},
    textMuted    = {0.55, 0.54, 0.65, 1.00},
    winGreen     = {0.26, 0.85, 0.56, 1.00},
    winGreenDim  = {0.09, 0.30, 0.20, 0.60},
    gold         = {0.96, 0.78, 0.28, 1.00},
    goldDim      = {0.34, 0.26, 0.08, 0.55},
}
