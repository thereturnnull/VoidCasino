-- ============================================================================
-- VoidCasino - Systems/Settings.lua
-- Persistent User Preferences & Nested Preferences Menu Definition
-- ============================================================================

local ADDON_NAME, ns = ...

local Settings = {}
ns.Settings = Settings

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
-- Nested Menu Definition (Used by Hub Menu -> Preferences >)
-- ============================================================================
function Settings:BuildMenuItems()
    return {
        { type = "header", label = "PREFERENCES" },
        {
            label = "PvP Popup Toasts",
            keepOpen = true,
            checked = function()
                return Settings.GetPvPNotifyMode() == "TOAST"
            end,
            rightText = function()
                return (Settings.GetPvPNotifyMode() == "TOAST") and "|cffd8b4feToast|r" or "|cfff5c747Chat|r"
            end,
            onClick = function()
                local nxt = (Settings.GetPvPNotifyMode() == "TOAST") and "CHAT" or "TOAST"
                Settings.Set("pvpChallengeNotify", nxt)
                if ns.PvP and ns.PvP.RefreshUI then
                    ns.PvP:RefreshUI()
                end
            end,
        },
        {
            label = "Show Minimap Button",
            keepOpen = true,
            checked = function()
                return Settings.IsMinimapButtonShown()
            end,
            onClick = function()
                Settings.Set("showMinimapButton", not Settings.IsMinimapButtonShown())
                if ns.Minimap and ns.Minimap.Refresh then
                    ns.Minimap:Refresh()
                end
            end,
        },
        { type = "separator" },
        {
            label = "Sync Guild Data",
            onClick = function()
                if ns.RequestGuildLeaderboardSync then
                    ns.RequestGuildLeaderboardSync(true)
                end
                if ns.RefreshClanDrawer then
                    ns.RefreshClanDrawer()
                end
            end,
        },
        { type = "separator" },
        {
            label = "|cff666677VoidCasino v" .. (ns.VERSION or "2.10.0") .. "|r",
            disabled = true,
        },
    }
end

-- ============================================================================
-- Backward-Compatible Shims (No Separate Side Drawer)
-- ============================================================================
function Settings:IsShown()
    return false
end

function Settings:Open()
    if ns.OpenHubToSettings then
        ns.OpenHubToSettings()
    end
end

function Settings:Close()
    if ns.Menus and ns.Menus.CloseAll then
        ns.Menus.CloseAll()
    end
end

function Settings:Toggle()
    self:Open()
end

function Settings:Refresh()
end

function Settings:BuildDrawer()
    return nil
end

function ns.OpenSettingsDrawer() Settings:Open() end
function ns.CloseSettingsDrawer() Settings:Close() end
function ns.ToggleSettingsDrawer() Settings:Toggle() end
