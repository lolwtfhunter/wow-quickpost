-- AH Shared: small neutral infrastructure shared by AH QuickPost, AH
-- QuickMail, and AH QuickVendor so all three can share one profile
-- *identity* - the same named profile ("Main", say), selectable and
-- renameable from any of their three Options panels, with one shared
-- "which profile is this character on" pointer - without any of the
-- three depending on each other's feature code. This file has no
-- posting/mail/vendor logic of its own, only profile bookkeeping and the
-- generic options-panel UI building blocks that used to be duplicated
-- identically in all three. Must load before AHQuickPost.lua/
-- AHQuickMail.lua/AHQuickVendor.lua (see the .toc file order) since they
-- call into AHQuickShared at their own top level.

AHQuickProfilesDB = AHQuickProfilesDB or {}
local db -- set (and re-settable) by InitializeOrRepair below

AHQuickShared = AHQuickShared or {}
local Shared = AHQuickShared

local function NonEmpty(value, fallback)
    if value and value ~= "" then return value end
    return fallback
end

-- GetRealmName() has proven unreliable on this server - "" at some points
-- in the load sequence, possibly something else at others - and the key
-- must stay realm-aware regardless (characters on different realms can
-- share a name). So resolving THIS character's own realm doesn't call
-- GetRealmName() blind each time: once it has ever returned a real
-- value for this exact character, that value is cached (keyed by
-- UnitGUID("player"), the one identifier WoW guarantees is both stable
-- and realm-specific) and reused whenever GetRealmName() has a bad
-- moment later, instead of silently computing a different key and
-- losing track of this character's profile. An explicit realm (e.g.
-- typed by the user for "Assign to Character", for a character that
-- isn't the one currently logged in) always bypasses this and is used
-- exactly as given.
local function ResolveMyRealmName()
    local guid = UnitGUID("player")
    local raw = GetRealmName()
    if raw and raw ~= "" then
        if guid then
            AHQuickProfilesDB.realmByGUID = AHQuickProfilesDB.realmByGUID or {}
            AHQuickProfilesDB.realmByGUID[guid] = raw
        end
        return raw
    end
    if guid and AHQuickProfilesDB.realmByGUID and AHQuickProfilesDB.realmByGUID[guid] then
        return AHQuickProfilesDB.realmByGUID[guid]
    end
    return "?"
end

-- With no name given, resolves THIS character's own key (realm via the
-- GUID-cached fallback above). With an explicit name (typed input, e.g.
-- "Assign to Character"), realm is used exactly as given/omitted - no
-- GUID trickery for a character that isn't the one currently logged in.
function Shared.CharKey(name, realm)
    local isSelf = not name
    name = NonEmpty(name, NonEmpty(UnitName("player"), "?"))
    realm = isSelf and ResolveMyRealmName() or NonEmpty(realm, "?")
    return name .. "-" .. realm
end

-- One-time migration from before this shared file existed, when each of
-- the three feature files tracked its own independent profile registry
-- and per-character assignment: fold every profile name any of them
-- already had into the shared registry, so an old profile isn't orphaned
-- just because it was never used through this shared system.
local function CollectLegacyNames(legacyDB)
    if legacyDB and legacyDB.profiles then
        for name in pairs(legacyDB.profiles) do
            db.profileNames[name] = true
        end
    end
end

-- Sets up (or re-derives) this character's active profile and the shared
-- registry from whatever is currently available. Always re-fetches the
-- live `AHQuickProfilesDB` global rather than trusting a reference
-- grabbed earlier, and is otherwise idempotent/safe to call more than
-- once - this client has shown that data available at a file's very
-- first top-level execution (during a cold full login) isn't always the
-- same as what's available moments later, so this gets called again,
-- later, at PLAYER_ENTERING_WORLD below, specifically to correct for
-- that if the first pass guessed wrong.
local function InitializeOrRepair()
    db = AHQuickProfilesDB
    db.profileNames = db.profileNames or {}
    db.profileNames["Default"] = true
    db.charProfile = db.charProfile or {}
    db.defaultProfile = db.defaultProfile or "Default"
    db.knownChars = db.knownChars or {}

    local playerName = NonEmpty(UnitName("player"), "?")
    Shared.myCharKey = Shared.CharKey()
    db.knownChars[Shared.myCharKey] = true

    -- One-time migration for the two specific malformed key formats this
    -- addon's own earlier versions produced when GetRealmName() came back
    -- empty ("Name-" with nothing after the dash, then "Name-?" once a
    -- fallback was added) - NOT a wildcard sweep of "Name-<anything>",
    -- since this account may genuinely have two different characters
    -- sharing this name on different realms, and merging those would be
    -- a real data-loss bug, not a fix.
    for _, oldKey in ipairs({ playerName .. "-", playerName .. "-?" }) do
        if oldKey ~= Shared.myCharKey then
            if db.charProfile[oldKey] and not db.charProfile[Shared.myCharKey] then
                db.charProfile[Shared.myCharKey] = db.charProfile[oldKey]
            end
            db.charProfile[oldKey] = nil
            db.knownChars[oldKey] = nil
        end
    end

    CollectLegacyNames(AHQuickPostDB)
    CollectLegacyNames(AHQuickMailDB)
    CollectLegacyNames(AHQuickVendorDB)

    if not db.charProfile[Shared.myCharKey] then
        local legacy = (AHQuickPostDB and AHQuickPostDB.charProfile and AHQuickPostDB.charProfile[Shared.myCharKey])
            or (AHQuickMailDB and AHQuickMailDB.charProfile and AHQuickMailDB.charProfile[Shared.myCharKey])
            or (AHQuickVendorDB and AHQuickVendorDB.charProfile and AHQuickVendorDB.charProfile[Shared.myCharKey])
        db.charProfile[Shared.myCharKey] = legacy or db.defaultProfile
        db.profileNames[db.charProfile[Shared.myCharKey]] = true
    end
    if not db.profileNames[db.charProfile[Shared.myCharKey]] then
        db.charProfile[Shared.myCharKey] = db.defaultProfile
    end
end

InitializeOrRepair()

function Shared.GetActiveProfileName()
    return db.charProfile[Shared.myCharKey]
end

function Shared.GetProfileNames()
    local names = {}
    for name in pairs(db.profileNames) do
        table.insert(names, name)
    end
    table.sort(names)
    return names
end

function Shared.GetDefaultProfile()
    return db.defaultProfile
end

function Shared.GetKnownChars()
    return db.knownChars
end

function Shared.GetCharProfile()
    return db.charProfile
end

-- Listeners: each feature module (and its own Profiles section) registers
-- a callback here instead of the three of them calling into each other -
-- fired as (event, a, b) with event one of "switch"/"rename"/"delete"/
-- "assign". pcall-wrapped so one listener erroring doesn't stop the rest
-- from running (and doesn't break whichever action triggered it).
local listeners = {}
function Shared.OnProfileChanged(fn)
    table.insert(listeners, fn)
end
local function Notify(event, a, b)
    for _, fn in ipairs(listeners) do
        pcall(fn, event, a, b)
    end
end

function Shared.SwitchProfile(name)
    db.profileNames[name] = true
    db.charProfile[Shared.myCharKey] = name
    Notify("switch", name)
end

-- Fully re-derives the active profile (re-running InitializeOrRepair,
-- which re-fetches the live AHQuickProfilesDB global and redoes both
-- migrations) and prints exactly what this character's profile
-- bookkeeping looks like afterward, then re-triggers a "switch" to
-- whatever that turns out to be - which every feature file's
-- OnProfileChanged listener responds to by re-running its own
-- EnsureProfile (idempotent - just fills in anything missing, never
-- destroys existing settings/flags) and refreshing its panel. Exposed as
-- `/qp`/`/qm`/`/qv profile repair` as a manual recovery lever - also run
-- once automatically at PLAYER_ENTERING_WORLD below, since this client
-- has shown that data available at this file's very first execution
-- (during a cold full login) isn't always the same as what's available
-- moments later, and this pass is always safe to repeat.
function Shared.RepairProfiles()
    InitializeOrRepair()
    local active = Shared.GetActiveProfileName()
    print(("|cff33ff99AH Addon:|r Character key: %s"):format(Shared.myCharKey))
    print(("|cff33ff99AH Addon:|r Active profile: %s (default: %s)"):format(tostring(active), tostring(db.defaultProfile)))
    print(("|cff33ff99AH Addon:|r All profiles: %s"):format(table.concat(Shared.GetProfileNames(), ", ")))
    Shared.SwitchProfile(active)
    print("|cff33ff99AH Addon:|r Re-applied this profile's settings and flags for AH QuickPost, QuickMail, and QuickVendor.")
end

-- Automatic, silent version of the above, at PLAYER_ENTERING_WORLD - a
-- later and more-guaranteed-everything-is-actually-available point than
-- this file's own first execution, and later than PLAYER_LOGIN too.
-- Unlike the old version of this safety net (which only reinforced
-- whatever was already active - not enough, since a bad first guess
-- would just get reinforced), this fully redoes both migrations and
-- corrects the active profile if they now resolve differently. Fires
-- only once per login (PLAYER_ENTERING_WORLD also fires on every zone
-- change) since re-deriving more than once per session isn't useful.
local repairFrame = CreateFrame("Frame")
repairFrame:RegisterEvent("PLAYER_ENTERING_WORLD")
repairFrame:SetScript("OnEvent", function(self)
    InitializeOrRepair()
    Shared.SwitchProfile(Shared.GetActiveProfileName())
    self:UnregisterEvent("PLAYER_ENTERING_WORLD")
end)

function Shared.RenameProfile(oldName, newName)
    if not db.profileNames[oldName] then
        return false, "no such profile"
    end
    if not newName or newName == "" then
        return false, "new name can't be empty"
    end
    if newName == oldName then
        return true
    end
    if db.profileNames[newName] then
        return false, "a profile named '" .. newName .. "' already exists"
    end
    db.profileNames[newName] = true
    db.profileNames[oldName] = nil
    if db.defaultProfile == oldName then
        db.defaultProfile = newName
    end
    for charKey, assigned in pairs(db.charProfile) do
        if assigned == oldName then
            db.charProfile[charKey] = newName
        end
    end
    Notify("rename", oldName, newName)
    return true
end

-- Refuses to delete the last remaining profile - there must always be at
-- least one for new/unassigned characters to land on.
function Shared.DeleteProfile(name)
    local names = Shared.GetProfileNames()
    if #names <= 1 then
        return false, "can't delete the only profile"
    end
    db.profileNames[name] = nil
    if db.defaultProfile == name then
        for _, n in ipairs(names) do
            if n ~= name then
                db.defaultProfile = n
                break
            end
        end
    end
    for charKey, assigned in pairs(db.charProfile) do
        if assigned == name then
            db.charProfile[charKey] = db.defaultProfile
        end
    end
    Notify("delete", name)
    return true
end

function Shared.SetDefaultProfile(name)
    db.defaultProfile = name
end

-- Assigns profileName to charKey without requiring that character to be
-- logged in - this whole DB is account-wide, so this just writes an entry
-- that character's own login will read later. If charKey happens to be
-- this character, switches immediately instead.
function Shared.AssignProfileToCharacter(charKey, profileName)
    db.profileNames[profileName] = true
    if charKey == Shared.myCharKey then
        Shared.SwitchProfile(profileName)
    else
        db.charProfile[charKey] = profileName
        Notify("assign", charKey, profileName)
    end
end

-- ---------------------------------------------------------------------------
-- Generic options-panel UI helpers - identical in all three modules
-- before this file existed, kept here once instead of copy-pasted three
-- times (which is exactly how the same editBox-casing bug had to be fixed
-- in three places recently).
-- ---------------------------------------------------------------------------

-- Adds a small always-visible gray description line under a control, and
-- an on-hover tooltip with the same text, so what each option does is
-- visible without requiring the player to already know to hover for a
-- tooltip.
function Shared.AddHelpText(panel, anchorTo, text, hoverOwner)
    local help = panel:CreateFontString(nil, "ARTWORK", "GameFontDisableSmall")
    help:SetPoint("TOPLEFT", anchorTo, "BOTTOMLEFT", 0, -4)
    help:SetWidth(520)
    help:SetJustifyH("LEFT")
    help:SetText(text)

    if hoverOwner then
        hoverOwner:HookScript("OnEnter", function(self)
            GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
            GameTooltip:SetText(text, nil, nil, nil, nil, true)
            GameTooltip:Show()
        end)
        hoverOwner:HookScript("OnLeave", function()
            GameTooltip:Hide()
        end)
    end

    return help
end

-- A small "(?)" icon beside a label/control, hover-only tooltip, no
-- always-visible text line - unlike AddHelpText above, which was the
-- right call when this addon had one or two options per panel, but at
-- panel-fuls of options turned into the "wall of text" the settings
-- redesign (v2.37) specifically asked to cut down on. New rows should
-- reach for this one; existing AddHelpText rows aren't being retrofitted
-- wholesale, just as new sections get built with this instead.
function Shared.AddHelpIcon(panel, anchorTo, text)
    local icon = CreateFrame("Button", nil, panel)
    icon:SetSize(16, 16)
    icon:SetPoint("LEFT", anchorTo, "RIGHT", 6, 0)
    local iconText = icon:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    iconText:SetAllPoints()
    iconText:SetText("|cffffd200(?)|r")
    icon:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        GameTooltip:SetText(text, nil, nil, nil, nil, true)
        GameTooltip:Show()
    end)
    icon:SetScript("OnLeave", function() GameTooltip:Hide() end)
    return icon
end

-- Thin horizontal rule used to visually separate panel sections - cheaper
-- and cleaner than more whitespace alone at telling "settings group"
-- apart from "settings group" at a glance.
function Shared.AddSeparator(panel, anchorTo, yOffset)
    local sep = panel:CreateTexture(nil, "ARTWORK")
    sep:SetColorTexture(1, 1, 1, 0.12)
    sep:SetSize(520, 1)
    sep:SetPoint("TOPLEFT", anchorTo, "BOTTOMLEFT", 0, yOffset or -16)
    return sep
end

-- This client's popup skin (Blizzard_StaticPopup_Game/GameDialog.lua)
-- exposes the edit box as `self.EditBox` (capitalized); other clients use
-- lowercase `self.editBox`. Covers both - see CLAUDE.md for the error this
-- fixed.
function Shared.GetPopupEditBox(self)
    return self.EditBox or self.editBox
end

-- ---------------------------------------------------------------------------
-- Profiles section: a dropdown lists every profile shared across all
-- three features and switches this character to whichever one is picked;
-- the row of buttons below it create, rename, or delete profiles, mark
-- one default, and assign the selected profile to any character by name -
-- including one not currently logged in, since it's all just account-wide
-- data. That's how one profile ends up applied to several characters,
-- and to AH QuickPost/QuickMail/QuickVendor alike for the same character:
-- they all read/write this same shared registry and assignment.
--
-- dropdownName and popupPrefix must each be unique per caller (one of the
-- three feature files) even though the underlying action is shared, since
-- dropdown frame names and StaticPopupDialogs keys are both global.
-- displayName is used only in this section's own chat prefix (e.g.
-- "AH QuickPost"); settingsDescription is one sentence describing what
-- this module's own settings (not covered here) belong to the profile.
-- ---------------------------------------------------------------------------

-- Wraps a Settings-category panel's content in a real scroll frame, the
-- same pattern other addons on this client use (e.g. Attune, which shows
-- a proper scrollbar) - this client's Options window does NOT auto-scroll
-- a canvas category's content the way retail's newer Settings system
-- does elsewhere, so a panel taller than the visible window (ours, once
-- the Flagged Items list has more than a few entries) just overflows past
-- the window and over the rest of the screen instead of scrolling.
--
-- Call this once near the top of BuildOptionsPanel, right after creating
-- the outer frame, then parent every control to the returned `content`
-- frame instead of the outer one - everything already does, by
-- convention, since the existing code just calls the local variable
-- `panel`; the usual pattern is to rename the outer frame to
-- `outerPanel` and let `local panel = Shared.CreateScrollableContent(outerPanel)`
-- shadow it, so the rest of the function needs no other changes. Only the
-- final Settings/InterfaceOptions registration block (and the function's
-- `return`) needs to use `outerPanel` instead.
--
-- Returns `content` (parent new controls to this) and `SetContentHeight`
-- (call with the content's current total height - a plain Frame doesn't
-- auto-size to its children, so this must be kept up to date, at least
-- generously, whenever content that can grow - like the Flagged Items
-- list - changes).
-- Reserves a fixed-height strip at the bottom of outerPanel (outside the
-- scroll frame entirely, not just visually overlaid on it) for controls
-- that should stay put regardless of how long the scrollable content
-- gets - e.g. each panel's "Save Settings" button, which used to live
-- inside the scrollable content itself and so could end up scrolled out
-- of view below a long flagged-items list.
local BOTTOM_BAR_HEIGHT = 36
function Shared.CreateScrollableContent(outerPanel)
    local bottomBar = CreateFrame("Frame", nil, outerPanel)
    bottomBar:SetPoint("BOTTOMLEFT", outerPanel, "BOTTOMLEFT", 0, 0)
    bottomBar:SetPoint("BOTTOMRIGHT", outerPanel, "BOTTOMRIGHT", 0, 0)
    bottomBar:SetHeight(BOTTOM_BAR_HEIGHT)

    local scrollFrame = CreateFrame("ScrollFrame", nil, outerPanel, "UIPanelScrollFrameTemplate")
    scrollFrame:SetPoint("TOPLEFT", outerPanel, "TOPLEFT", 0, -4)
    scrollFrame:SetPoint("BOTTOMRIGHT", outerPanel, "BOTTOMRIGHT", -28, BOTTOM_BAR_HEIGHT)

    local content = CreateFrame("Frame", nil, scrollFrame)
    content:SetWidth(560)
    content:SetHeight(1)
    scrollFrame:SetScrollChild(content)

    local function SetContentHeight(height)
        content:SetHeight(math.max(height, 1))
    end

    return content, SetContentHeight, bottomBar
end

function Shared.BuildProfileSection(panel, anchorTo, dropdownName, popupPrefix, displayName, settingsDescription)
    local PREFIX = ("|cff33ff99%s:|r "):format(displayName)
    local ERR = ("|cffff4444%s:|r "):format(displayName)

    local label = panel:CreateFontString(nil, "ARTWORK", "GameFontNormal")
    label:SetPoint("TOPLEFT", anchorTo, "BOTTOMLEFT", 0, -28)
    label:SetText("Profile:")

    local dropdown = CreateFrame("Frame", dropdownName, panel, "UIDropDownMenuTemplate")
    dropdown:SetPoint("LEFT", label, "RIGHT", 2, -2)
    UIDropDownMenu_SetWidth(dropdown, 160)

    local defaultTag = panel:CreateFontString(nil, "ARTWORK", "GameFontDisableSmall")
    defaultTag:SetPoint("LEFT", dropdown, "RIGHT", -6, 2)

    local newButton = CreateFrame("Button", nil, panel, "UIPanelButtonTemplate")
    newButton:SetSize(64, 22)
    newButton:SetText("New...")
    newButton:SetPoint("TOPLEFT", label, "BOTTOMLEFT", 0, -12)

    local renameButton = CreateFrame("Button", nil, panel, "UIPanelButtonTemplate")
    renameButton:SetSize(80, 22)
    renameButton:SetText("Rename...")
    renameButton:SetPoint("LEFT", newButton, "RIGHT", 6, 0)

    local deleteButton = CreateFrame("Button", nil, panel, "UIPanelButtonTemplate")
    deleteButton:SetSize(64, 22)
    deleteButton:SetText("Delete")
    deleteButton:SetPoint("LEFT", renameButton, "RIGHT", 6, 0)

    local defaultButton = CreateFrame("Button", nil, panel, "UIPanelButtonTemplate")
    defaultButton:SetSize(100, 22)
    defaultButton:SetText("Make Default")
    defaultButton:SetPoint("LEFT", deleteButton, "RIGHT", 6, 0)

    local assignButton = CreateFrame("Button", nil, panel, "UIPanelButtonTemplate")
    assignButton:SetSize(150, 22)
    assignButton:SetText("Assign to Character...")
    assignButton:SetPoint("LEFT", defaultButton, "RIGHT", 6, 0)

    local switchHelp = Shared.AddHelpText(panel, newButton,
        ("Shared across AH QuickPost, AH QuickMail, and AH QuickVendor - the same profile is selected in all three. %s"):format(settingsDescription),
        nil)

    local charListText = panel:CreateFontString(nil, "ARTWORK", "GameFontDisableSmall")
    charListText:SetPoint("TOPLEFT", switchHelp, "BOTTOMLEFT", 0, -10)
    charListText:SetWidth(520)
    charListText:SetJustifyH("LEFT")

    local function Refresh()
        local active = Shared.GetActiveProfileName()
        UIDropDownMenu_Initialize(dropdown, function()
            for _, name in ipairs(Shared.GetProfileNames()) do
                local info = UIDropDownMenu_CreateInfo()
                info.text = name
                info.checked = (name == active)
                info.func = function()
                    Shared.SwitchProfile(name)
                end
                UIDropDownMenu_AddButton(info)
            end
        end)
        UIDropDownMenu_SetText(dropdown, active)
        defaultTag:SetText(active == Shared.GetDefaultProfile() and "|cff33ff99(default)|r" or "")
        if deleteButton.SetEnabled then deleteButton:SetEnabled(#Shared.GetProfileNames() > 1) end

        local lines = {}
        local keys = {}
        for k in pairs(Shared.GetKnownChars()) do table.insert(keys, k) end
        table.sort(keys)
        local charProfile = Shared.GetCharProfile()
        for _, k in ipairs(keys) do
            table.insert(lines, ("  %s - %s"):format(k, charProfile[k] or Shared.GetDefaultProfile()))
        end
        charListText:SetText("Known characters:\n" .. (#lines > 0 and table.concat(lines, "\n") or "  (none yet)"))
    end

    StaticPopupDialogs[popupPrefix .. "_NEW_PROFILE"] = {
        text = "New profile name:",
        button1 = "Create",
        button2 = "Cancel",
        hasEditBox = true,
        maxLetters = 32,
        OnShow = function(self)
            local editBox = Shared.GetPopupEditBox(self)
            editBox:SetText("")
            editBox:SetFocus()
        end,
        OnAccept = function(self)
            local name = Shared.GetPopupEditBox(self):GetText()
            if name and name ~= "" then
                Shared.SwitchProfile(name)
                print(PREFIX .. "Created and switched to profile '" .. name .. "'.")
            end
        end,
        EditBoxOnEnterPressed = function(self) self:GetParent().button1:Click() end,
        EditBoxOnEscapePressed = function(self) self:GetParent():Hide() end,
        timeout = 0, whileDead = true, hideOnEscape = true, preferredIndex = 3,
    }
    StaticPopupDialogs[popupPrefix .. "_RENAME_PROFILE"] = {
        text = "Rename profile '%s' to:",
        button1 = "Rename",
        button2 = "Cancel",
        hasEditBox = true,
        maxLetters = 32,
        OnShow = function(self, data)
            local editBox = Shared.GetPopupEditBox(self)
            editBox:SetText(data or "")
            editBox:HighlightText()
            editBox:SetFocus()
        end,
        OnAccept = function(self, data)
            local oldName = data or Shared.GetActiveProfileName()
            local newName = Shared.GetPopupEditBox(self):GetText()
            local ok, err = Shared.RenameProfile(oldName, newName)
            if ok then
                print(PREFIX .. ("Renamed profile '%s' to '%s'."):format(oldName, newName))
            else
                print(ERR .. "Couldn't rename - " .. (err or "unknown error") .. ".")
            end
        end,
        EditBoxOnEnterPressed = function(self) self:GetParent().button1:Click() end,
        EditBoxOnEscapePressed = function(self) self:GetParent():Hide() end,
        timeout = 0, whileDead = true, hideOnEscape = true, preferredIndex = 3,
    }
    StaticPopupDialogs[popupPrefix .. "_DELETE_PROFILE"] = {
        text = "Delete profile '%s'? Any character on it falls back to the default profile, and its settings AND flagged items are discarded - this removes it for AH QuickPost, QuickMail, and QuickVendor alike.",
        button1 = "Delete",
        button2 = "Cancel",
        OnAccept = function(self, data)
            local name = data or Shared.GetActiveProfileName()
            local ok, err = Shared.DeleteProfile(name)
            if ok then
                print(PREFIX .. ("Deleted profile '%s'. This character is now on '%s'."):format(name, Shared.GetActiveProfileName()))
            else
                print(ERR .. "Couldn't delete this profile - " .. err .. ".")
            end
        end,
        timeout = 0, whileDead = true, hideOnEscape = true, preferredIndex = 3,
    }
    StaticPopupDialogs[popupPrefix .. "_ASSIGN_PROFILE"] = {
        text = "Assign profile '%s' to character (Name or Name-Realm):",
        button1 = "Assign",
        button2 = "Cancel",
        hasEditBox = true,
        maxLetters = 48,
        OnShow = function(self)
            local editBox = Shared.GetPopupEditBox(self)
            editBox:SetText("")
            editBox:SetFocus()
        end,
        OnAccept = function(self, data)
            local profileName = data or Shared.GetActiveProfileName()
            local typed = Shared.GetPopupEditBox(self):GetText()
            if typed and typed ~= "" then
                local name, realm = typed:match("^(.-)-(.+)$")
                local charKey = (name and realm) and Shared.CharKey(name, realm) or Shared.CharKey(typed, nil)
                Shared.AssignProfileToCharacter(charKey, profileName)
                print(PREFIX .. ("Assigned %s to profile '%s'.%s"):format(charKey, profileName,
                    charKey == Shared.myCharKey and " Applied immediately." or " Takes effect next time that character logs in."))
            end
        end,
        EditBoxOnEnterPressed = function(self) self:GetParent().button1:Click() end,
        EditBoxOnEscapePressed = function(self) self:GetParent():Hide() end,
        timeout = 0, whileDead = true, hideOnEscape = true, preferredIndex = 3,
    }

    newButton:SetScript("OnClick", function()
        StaticPopup_Show(popupPrefix .. "_NEW_PROFILE")
    end)
    renameButton:SetScript("OnClick", function()
        local name = Shared.GetActiveProfileName()
        StaticPopup_Show(popupPrefix .. "_RENAME_PROFILE", name, nil, name)
    end)
    deleteButton:SetScript("OnClick", function()
        local name = Shared.GetActiveProfileName()
        StaticPopup_Show(popupPrefix .. "_DELETE_PROFILE", name, nil, name)
    end)
    defaultButton:SetScript("OnClick", function()
        Shared.SetDefaultProfile(Shared.GetActiveProfileName())
        print(PREFIX .. ("'%s' is now the default profile for new characters."):format(Shared.GetActiveProfileName()))
        Refresh()
    end)
    assignButton:SetScript("OnClick", function()
        local name = Shared.GetActiveProfileName()
        StaticPopup_Show(popupPrefix .. "_ASSIGN_PROFILE", name, nil, name)
    end)

    -- Keeps this panel's dropdown/known-chars list in sync regardless of
    -- which module's panel (or slash command) actually changed the
    -- profile - including this one.
    Shared.OnProfileChanged(function() Refresh() end)

    Refresh()
    return charListText, Refresh
end

-- ---------------------------------------------------------------------------
-- Flag coordination: an item can be flagged for mail or for vendoring, but
-- never both at once - whichever flag was set most recently wins, clearing
-- the other automatically. Each feature registers an *accessor function*
-- for its own currently-active profile's flagged-items table (not the
-- table itself - which table that is changes whenever the profile
-- switches) plus a callback to refresh its own UI when a flag changes,
-- including when this steals a flag the OTHER feature just had. This is
-- the one deliberate point of contact between AH QuickMail and AH
-- QuickVendor, and only because the user explicitly asked for this
-- exclusivity - neither calls into the other's file directly, both go
-- through this neutral one.
-- ---------------------------------------------------------------------------
local flagCategories = {}

function Shared.RegisterFlagCategory(name, getFlaggedFn, onChanged)
    flagCategories[name] = { getFlagged = getFlaggedFn, onChanged = onChanged }
end

function Shared.IsItemFlagged(name, itemID)
    local entry = flagCategories[name]
    if not entry or not itemID then return false end
    return entry.getFlagged()[itemID] and true or false
end

-- Sets (or clears) itemID's flag under category `name`. Setting it clears
-- the item from every OTHER registered category first, so it's never
-- flagged in two categories at once and the most recent flagging action
-- always wins.
function Shared.SetItemFlag(name, itemID, value)
    local entry = flagCategories[name]
    if not entry or not itemID then return end
    if value then
        for otherName, otherEntry in pairs(flagCategories) do
            if otherName ~= name then
                local otherFlagged = otherEntry.getFlagged()
                if otherFlagged[itemID] then
                    otherFlagged[itemID] = nil
                    if otherEntry.onChanged then pcall(otherEntry.onChanged, itemID, false) end
                end
            end
        end
        entry.getFlagged()[itemID] = true
    else
        entry.getFlagged()[itemID] = nil
    end
    if entry.onChanged then pcall(entry.onChanged, itemID, value and true or false) end
end

-- Generic read access to a registered category's table/count, for modules
-- that need to look at (not set) another module's flagged items - e.g. AH
-- QuickPost's Flagged for Auction window, which needs to show items
-- flagged under the combined "mailauction" category too, not just its own
-- "auction" one.
function Shared.GetFlaggedTable(name)
    local entry = flagCategories[name]
    return entry and entry.getFlagged() or {}
end

function Shared.CountFlagged(name)
    local n = 0
    for _ in pairs(Shared.GetFlaggedTable(name)) do n = n + 1 end
    return n
end

-- ---------------------------------------------------------------------------
-- Granular Mail/Auction keybinds: by default there's a single combined
-- "Mail/Auction" flag/keybind (category "mailauction", owned by AH
-- QuickMail since it already has the long-standing default key) that both
-- AH QuickMail's mailbox flow and AH QuickPost's Flagged for Auction window
-- read from. Turning this on reveals two separate keybinds/categories
-- ("mail" and "auction") for users who want to flag something for ONLY
-- mailing or ONLY direct AH posting. This is account-wide (not per-profile)
-- since it's a UI/workflow preference, not item data.
-- ---------------------------------------------------------------------------
local granularListeners = {}

function Shared.IsGranularMailAuction()
    return AHQuickProfilesDB.granularMailAuction and true or false
end

function Shared.OnGranularModeChanged(fn)
    table.insert(granularListeners, fn)
end

function Shared.SetGranularMailAuction(value)
    value = value and true or false
    AHQuickProfilesDB.granularMailAuction = value
    for _, fn in ipairs(granularListeners) do pcall(fn, value) end
end

-- ---------------------------------------------------------------------------
-- Account-wide MRU text history for a free-text field (currently just AH
-- QuickMail's recipient box) - newest first, de-duplicated, capped. Account-
-- wide rather than per-profile since "people I've mailed before" is useful
-- regardless of which profile is active.
-- ---------------------------------------------------------------------------
local MAX_TEXT_HISTORY = 12

function Shared.RecordTextHistory(historyKey, value)
    if not value or value == "" then return end
    db.textHistory = db.textHistory or {}
    local list = db.textHistory[historyKey]
    if not list then
        list = {}
        db.textHistory[historyKey] = list
    end
    for i = #list, 1, -1 do
        if list[i] == value then table.remove(list, i) end
    end
    table.insert(list, 1, value)
    while #list > MAX_TEXT_HISTORY do table.remove(list) end
end

function Shared.GetTextHistory(historyKey)
    db.textHistory = db.textHistory or {}
    return db.textHistory[historyKey] or {}
end

-- Every character name this account has ever logged in with this addon
-- installed, derived from the existing per-character profile-assignment
-- registry (db.charProfile, keyed "Name-Realm") - there's no Blizzard API
-- for "list every character on this account", so this is the closest
-- available approximation, and only ever as complete as which characters
-- have actually logged in with the addon present.
function Shared.GetKnownAccountCharacterNames()
    local seen, names = {}, {}
    for charKey in pairs(db.charProfile or {}) do
        local name = charKey:match("^(.-)%-")
        if name and name ~= "" and not seen[name] then
            seen[name] = true
            table.insert(names, name)
        end
    end
    table.sort(names)
    return names
end

-- ---------------------------------------------------------------------------
-- A small suggestion dropdown beside a text EditBox - history entries (via
-- RecordTextHistory above) plus any extra static suggestions (e.g. known
-- account character names), clicking one calls onSelect(value). A plain
-- floating button list, not UIDropDownMenuTemplate - that widget is sized
-- and fonted for a wide standalone dropdown, not a compact suggestion
-- popup beside an existing narrow EditBox.
-- ---------------------------------------------------------------------------
function Shared.BuildSuggestionDropdown(parent, anchorTo, getSuggestions, onSelect)
    local toggleButton = CreateFrame("Button", nil, parent, "UIPanelButtonTemplate")
    toggleButton:SetSize(24, 24)
    toggleButton:SetPoint("LEFT", anchorTo, "RIGHT", 4, 0)
    toggleButton:SetText("v")

    local listFrame = CreateFrame("Frame", nil, parent, BackdropTemplateMixin and "BackdropTemplate" or nil)
    listFrame:SetPoint("TOPLEFT", toggleButton, "BOTTOMLEFT", 0, -2)
    listFrame:SetWidth(180)
    listFrame:SetFrameStrata("TOOLTIP")
    listFrame:Hide()
    if listFrame.SetBackdrop then
        listFrame:SetBackdrop({
            bgFile = "Interface/Tooltips/UI-Tooltip-Background",
            edgeFile = "Interface/Tooltips/UI-Tooltip-Border",
            edgeSize = 12,
            insets = { left = 3, right = 3, top = 3, bottom = 3 },
        })
        listFrame:SetBackdropColor(0, 0, 0, 0.95)
    end

    local rowPool = {}
    local ROW_H = 18

    local function Rebuild()
        local names = getSuggestions()
        for i, name in ipairs(names) do
            local row = rowPool[i]
            if not row then
                row = CreateFrame("Button", nil, listFrame)
                row:SetSize(172, ROW_H)
                row.text = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
                row.text:SetAllPoints()
                row.text:SetJustifyH("LEFT")
                row:SetScript("OnEnter", function(self) self.text:SetTextColor(1, 0.82, 0) end)
                row:SetScript("OnLeave", function(self) self.text:SetTextColor(1, 1, 1) end)
                rowPool[i] = row
            end
            row:ClearAllPoints()
            row:SetPoint("TOPLEFT", 4, -4 - (i - 1) * ROW_H)
            row.text:SetText(name)
            row:SetScript("OnClick", function()
                onSelect(name)
                listFrame:Hide()
            end)
            row:Show()
        end
        for i = #names + 1, #rowPool do
            rowPool[i]:Hide()
        end
        listFrame:SetHeight(8 + math.max(1, #names) * ROW_H)
    end

    toggleButton:SetScript("OnClick", function()
        if listFrame:IsShown() then
            listFrame:Hide()
        else
            Rebuild()
            listFrame:Show()
        end
    end)

    return toggleButton, listFrame
end

-- ---------------------------------------------------------------------------
-- A single key-capture row (label + current-key button + Clear), the same
-- capture-frame/OnKeyDown/OnMouseDown pattern every Options panel in this
-- addon already built its own copy of. Factored out once a 3rd near-
-- identical copy was about to be added (AH QuickPost's Mail/Auction
-- flagging section, v2.37) - existing rows elsewhere aren't retrofitted to
-- use this, only new ones.
-- Returns labelFS, button, clearButton, Refresh (re-reads the live bound
-- key, e.g. after Key Bindings is used directly instead of this button).
-- ---------------------------------------------------------------------------
function Shared.BuildKeyCaptureRow(panel, anchorTo, labelText, bindingName)
    local label = panel:CreateFontString(nil, "ARTWORK", "GameFontNormal")
    label:SetPoint("TOPLEFT", anchorTo, "BOTTOMLEFT", 0, -16)
    label:SetText(labelText)

    local button = CreateFrame("Button", nil, panel, "UIPanelButtonTemplate")
    button:SetSize(160, 24)
    button:SetPoint("LEFT", label, "RIGHT", 12, 0)

    local captureFrame = CreateFrame("Frame", nil, panel)
    captureFrame:Hide()
    captureFrame:EnableKeyboard(true)
    captureFrame:EnableMouse(true)
    captureFrame:SetPropagateKeyboardInput(false)

    local function Refresh()
        button:SetText(GetBindingKey(bindingName) or "Not Bound")
    end

    local function StopCapture()
        captureFrame:Hide()
        Refresh()
    end

    local function ApplyKey(key)
        local existing = GetBindingKey(bindingName)
        if existing then
            SetBinding(existing, nil)
        end
        SetBinding(key, bindingName)
        SaveBindings(GetCurrentBindingSet())
        StopCapture()
    end

    button:SetScript("OnClick", function()
        button:SetText("Press a key...")
        captureFrame:Show()
    end)

    captureFrame:SetScript("OnKeyDown", function(self, key)
        if key == "ESCAPE" then
            StopCapture()
            return
        end
        if key == "LSHIFT" or key == "RSHIFT" or key == "LCTRL" or key == "RCTRL"
            or key == "LALT" or key == "RALT" or key == "UNKNOWN" then
            return
        end
        local prefix = ""
        if IsControlKeyDown() then prefix = prefix .. "CTRL-" end
        if IsAltKeyDown() then prefix = prefix .. "ALT-" end
        if IsShiftKeyDown() then prefix = prefix .. "SHIFT-" end
        ApplyKey(prefix .. key)
    end)

    captureFrame:SetScript("OnMouseDown", function(self, mouseButton)
        local prefix = ""
        if IsControlKeyDown() then prefix = prefix .. "CTRL-" end
        if IsAltKeyDown() then prefix = prefix .. "ALT-" end
        if IsShiftKeyDown() then prefix = prefix .. "SHIFT-" end
        ApplyKey(prefix .. mouseButton)
    end)

    local clearButton = CreateFrame("Button", nil, panel, "UIPanelButtonTemplate")
    clearButton:SetSize(70, 24)
    clearButton:SetPoint("LEFT", button, "RIGHT", 8, 0)
    clearButton:SetText("Clear")
    clearButton:SetScript("OnClick", function()
        local existing = GetBindingKey(bindingName)
        if existing then
            SetBinding(existing, nil)
            SaveBindings(GetCurrentBindingSet())
        end
        StopCapture()
    end)

    Refresh()
    return label, button, clearButton, Refresh
end

-- ---------------------------------------------------------------------------
-- A bold, boxed tooltip line, shared by every module that appends its own
-- status/suggestion line to an item's tooltip (AH QuickMail's "Flagged for
-- Mail", AH QuickVendor's "Flagged for Vendor", AH QuickSuggest's "Vendor
-- it"/"Auction House"). The user asked for these to stand out much more
-- strongly, pointing at how the Forever Leveling BiS addon highlights its
-- own tooltip additions with a shaded block and bold text - this is an
-- independent implementation of that same idea (own color presets, own
-- sizing math), not its code.
--
-- Technique: add the line as real tooltip content (`AddLine`, same as
-- always - this is still the one technique confirmed to survive other
-- addons' async tooltip updates, see the v2.13-2.16 writeup in CLAUDE.md
-- for why a detached frame wasn't reliable here), then enlarge and color
-- that specific line's FontString (`GameTooltipHeaderText`, the same big
-- bold font Blizzard uses for the item's own name) and drop a colored
-- background texture behind it, sized and positioned from that
-- FontString's own on-screen rect (`_G[tooltip:GetName().."TextLeft"..idx]`)
-- - not a separate frame anchored outside the tooltip, so there's nothing
-- for another addon's own tooltip attachment to collide with.
--
-- The background/border textures are cached on the tooltip itself
-- (`tooltip.AHQuickBoxXxx`) and reused across calls - safe whether one
-- module wants a box or several do for the same item (e.g. AH QuickVendor
-- flagged it AND AH QuickSuggest has its own vendor/auction suggestion -
-- v2.33+ merges these into one box instead of two competing ones, see
-- AppendBoxedTooltipLine below). These are plain textures parented directly
-- to GameTooltip, not something Blizzard's own `ClearLines()` knows to
-- hide - a custom texture persists (and, since it's anchored live to a
-- reused `GameTooltipTextLeftN` FontString, visually follows that
-- FontString's new position) across unrelated tooltips unless something
-- explicitly hides it.
--
-- v2.19-2.24 hid the box reactively, hooked to GameTooltip's
-- `OnTooltipCleared` (the event Blizzard fires on every `ClearLines()`
-- call, i.e. every time the tooltip is about to show new content of any
-- kind) - correct in principle, but some addons' live price scanners
-- fire that same event near-continuously while the player keeps hovering
-- one unchanged item, which made the box visibly flicker (reported by the
-- user). v2.25 replaced this with a slow, fixed-rate poll instead - see
-- `hidePoller` further down - decoupled entirely from how often the
-- tooltip happens to rebuild underneath it.
--
-- v2.27: the actual line content is added synchronously again (see the
-- `OnShow` hook below) rather than a frame later - see that hook's own
-- comment for why deferring the content itself (not just its final
-- sizing) was the real source of the flicker, and why a stale/blank box
-- could show up afterward too.
-- ---------------------------------------------------------------------------
local BOX_PRESETS = {
    mail    = { r = 1.00, g = 0.82, b = 0.10 },
    vendor  = { r = 1.00, g = 0.50, b = 0.15 },
    auction = { r = 0.55, g = 0.80, b = 1.00 },
}
local BOX_PANEL_R, BOX_PANEL_G, BOX_PANEL_B, BOX_PANEL_A = 0.13, 0.13, 0.15, 0.92

-- A fixed "AH QuickPost" title line sits above the actual message inside
-- every box, same brand color regardless of preset - the point is to make
-- it unmistakable whose box this is at a glance, since other tooltip
-- addons (Auctionator's own green "Suggestion: ..." line, Forever Leveling
-- BiS's own box right below ours) can otherwise look confusingly similar.
local BRAND_HEADER = "|TInterface\\Icons\\INV_Misc_PocketWatch_01:10:10:0:0|t AH QuickPost"
local BRAND_R, BRAND_G, BRAND_B = 0.2, 1.0, 0.6

-- `diff`, when given, is `{ label = "vs. Vendor:", text = "+2g 15s 40c",
-- isGood = true/false/nil }` - an extra right-aligned value row (gold/
-- silver/copper) under the action line. `isGood` picks the value's color:
-- true = green (a real vendor-vs-auction comparison, auction wins), false
-- = red (vendor wins), nil = neutral white/grey (just a plain value, no
-- comparison being made - e.g. a vendor suggestion's own sell price, where
-- there's no Auction House alternative to compare it against). Real
-- two-column tooltip rows (`AddDoubleLine`) rather than hand-positioned
-- textures, since that's the native way to get a right-aligned value next
-- to a left-aligned label in a GameTooltip.
-- `diff.isGood`'s value color - factored out since both a fresh box
-- (RenderBoxedTooltipLine) and a row appended into an already-open one
-- (AppendBoxedTooltipLine, see below) need it identically.
local function DiffValueColor(diff)
    if diff.isGood == nil then
        return 0.9, 0.9, 0.9
    elseif diff.isGood then
        return 0.3, 1.0, 0.3
    else
        return 1.0, 0.45, 0.35
    end
end

-- A fixed, modest font size (not the full-size GameTooltipHeaderText used
-- in v2.17/2.18) - the user asked for the text/icons to be smaller and
-- more subtle, and a long key hint (e.g. "(CTRL-CAPSLOCK)") at the bigger
-- size was also a big driver of the box crowding/overlapping neighboring
-- tooltip lines. `preset` colors this specific row - when multiple
-- entries share one box (see AppendBoxedTooltipLine), each row keeps its
-- own preset's color even though the box's border follows only the first.
--
-- `dim`, when true, fades this one row's text (not the icon, not the
-- box/border, not any other row) via alpha rather than recoloring it -
-- used by AH QuickSuggest to still show its suggestion when an item is
-- already flagged for mail/vendor (see Shared.HasOpenBoxThisPass below),
-- just visibly secondary to whichever "Flagged for..." row already
-- answered the question.
local DIM_ALPHA = 0.55

local function StyleActionLine(actionFS, preset, dim)
    if not actionFS then return end
    actionFS:SetFont("Fonts\\FRIZQT__.TTF", 11, "OUTLINE")
    actionFS:SetTextColor(preset.r, preset.g, preset.b, dim and DIM_ALPHA or 1)
end

local function StyleDiffLine(diffLeftFS, diffRightFS, vr, vg, vb, dim)
    local alpha = dim and DIM_ALPHA or 1
    if diffLeftFS then
        diffLeftFS:SetFont("Fonts\\FRIZQT__.TTF", 10)
        diffLeftFS:SetTextColor(0.8, 0.8, 0.8, alpha)
    end
    if diffRightFS then
        diffRightFS:SetFont("Fonts\\FRIZQT__.TTF", 10, "OUTLINE")
        diffRightFS:SetTextColor(vr, vg, vb, alpha)
    end
end

-- Measures and (re)positions the single shared background/border for the
-- box anchored at `headerFS` - called once by RenderBoxedTooltipLine when
-- starting a fresh box, and again by AppendBoxedTooltipLine every time a
-- later entry extends the same box downward within the same pass, so the
-- box always currently covers exactly its own content, no more, no less.
local function UpdateBoxFrame(tooltip, headerFS)
    local borderPreset = tooltip.AHQuickBoxPreset
    if not (headerFS and borderPreset) then return end

    -- Measured as "how far down from our own first line's top is the
    -- tooltip's OWN current bottom edge", not a before/after delta around
    -- the `tooltip:Show()` the caller already did (tried in v2.29,
    -- reverted in v2.30 - see CLAUDE.md). At the moment of that `:Show()`
    -- call, our own lines (now possibly spanning several entries merged
    -- into one box - see AppendBoxedTooltipLine) are always the last thing
    -- in the tooltip so far (nothing later in the postcall chain has run
    -- yet) - so the tooltip's current bottom edge already IS the bottom of
    -- our own content, with no dependency on whether some earlier
    -- postcall's lines had already been flushed into a measurable height
    -- by an earlier `:Show()` call or not, and no second `:Show()` call
    -- needed to find out.
    local tooltipTop = tooltip:GetTop() or 0
    local tooltipHeight = tooltip:GetHeight() or 0
    local headerTop = headerFS:GetTop() or tooltipTop
    local height = math.max(headerTop - (tooltipTop - tooltipHeight), 10) + 6

    local bg = tooltip.AHQuickBoxBG
    if not bg then
        bg = tooltip:CreateTexture(nil, "BACKGROUND")
        tooltip.AHQuickBoxBG = bg
    end
    -- A neutral, slightly-lighter-than-the-tooltip panel color, the
    -- same for every preset - a flat tint of the preset color here
    -- read as a muddy smear (reported by the user with a screenshot)
    -- rather than a clean card. The preset color instead goes on a
    -- thin border below, which is what actually reads as "boxed".
    bg:SetColorTexture(BOX_PANEL_R, BOX_PANEL_G, BOX_PANEL_B, BOX_PANEL_A)
    bg:ClearAllPoints()
    bg:SetPoint("TOPLEFT", headerFS, "TOPLEFT", -6, 3)
    -- Right edge anchored directly to the tooltip's OWN right edge, not a
    -- fixed pixel width computed once at this moment - a width captured
    -- here can't react if a LATER addon's own postcall (something
    -- appending after ours, e.g. a BiS/upgrade scorer's own separate box)
    -- widens the tooltip further still. That's exactly what left a
    -- right-aligned diff value (AddDoubleLine's own right column, which
    -- IS always live-anchored to the tooltip's real edge by Blizzard's
    -- own template) sitting visibly outside our border in a user-reported
    -- screenshot: our background had already been sized from a narrower
    -- tooltip width, and nothing re-touches it afterward by design (see
    -- the v2.24-2.31 flicker history below `AddBoxedTooltipLine`). A
    -- two-point anchor instead of SetSize is maintained by the UI
    -- engine's own layout pass every frame, for free - it stays correct
    -- no matter how much wider the tooltip ends up getting after we've
    -- already rendered, with no new timer, no extra Show() call, nothing
    -- that could reintroduce that flicker.
    bg:SetPoint("TOPRIGHT", tooltip, "TOPRIGHT", -8, 0)
    bg:SetHeight(height)
    bg:Show()

    local function Edge(key, point1, point2, w, h)
        local edge = tooltip[key]
        if not edge then
            edge = tooltip:CreateTexture(nil, "BORDER")
            tooltip[key] = edge
        end
        edge:SetColorTexture(borderPreset.r, borderPreset.g, borderPreset.b, 0.9)
        edge:ClearAllPoints()
        edge:SetPoint(point1, bg, point1, 0, 0)
        edge:SetPoint(point2, bg, point2, 0, 0)
        if w then edge:SetWidth(w) end
        if h then edge:SetHeight(h) end
        edge:Show()
    end
    Edge("AHQuickBoxEdgeTop", "TOPLEFT", "TOPRIGHT", nil, 1)
    Edge("AHQuickBoxEdgeBottom", "BOTTOMLEFT", "BOTTOMRIGHT", nil, 1)
    Edge("AHQuickBoxEdgeLeft", "TOPLEFT", "BOTTOMLEFT", 1, nil)
    Edge("AHQuickBoxEdgeRight", "TOPRIGHT", "BOTTOMRIGHT", 1, nil)
end

local function RenderBoxedTooltipLine(tooltip, preset, icon, text, diff, dim)
    tooltip:AddLine(" ")
    local headerIdx = tooltip:NumLines() + 1
    tooltip:AddLine(BRAND_HEADER, BRAND_R, BRAND_G, BRAND_B)
    local actionIdx = tooltip:NumLines() + 1
    tooltip:AddLine(("|T%s:12:12:0:0|t %s"):format(icon, text))

    local diffIdx, vr, vg, vb
    if diff and diff.label and diff.text then
        diffIdx = tooltip:NumLines() + 1
        vr, vg, vb = DiffValueColor(diff)
        tooltip:AddDoubleLine(diff.label, diff.text, 0.8, 0.8, 0.8, vr, vg, vb)
    end

    local headerFS = _G[tooltip:GetName() .. "TextLeft" .. headerIdx]
    local actionFS = _G[tooltip:GetName() .. "TextLeft" .. actionIdx]
    local diffLeftFS = diffIdx and _G[tooltip:GetName() .. "TextLeft" .. diffIdx]
    local diffRightFS = diffIdx and _G[tooltip:GetName() .. "TextRight" .. diffIdx]
    if headerFS then headerFS:SetFont("Fonts\\FRIZQT__.TTF", 10) end
    StyleActionLine(actionFS, preset, dim)
    StyleDiffLine(diffLeftFS, diffRightFS, vr, vg, vb, dim)

    tooltip:Show() -- finalize layout (width/height) now that the font is set

    tooltip.AHQuickBoxHeaderFS = headerFS -- read by AppendBoxedTooltipLine if another module adds to this same box later this pass
    tooltip.AHQuickBoxPreset = preset -- the box's border color, fixed to whichever entry opened it
    UpdateBoxFrame(tooltip, headerFS)
end

-- Adds a second (or later) entry's rows into a box another module already
-- opened THIS SAME tooltip-refresh pass (see Shared.AddBoxedTooltipLine's
-- pass tracking) - no new spacer/header/branding line, just this entry's
-- own action (+ optional diff) row appended right where the box's content
-- currently ends, then the shared box frame is re-measured to cover the
-- new, taller content. This is what lets e.g. AH QuickVendor's "Flagged
-- for Vendor" and AH QuickSuggest's "Suggestion: ..." show in one box
-- instead of two competing ones when both apply to the same item.
local function AppendBoxedTooltipLine(tooltip, preset, icon, text, diff, dim)
    local actionIdx = tooltip:NumLines() + 1
    tooltip:AddLine(("|T%s:12:12:0:0|t %s"):format(icon, text))

    local diffIdx, vr, vg, vb
    if diff and diff.label and diff.text then
        diffIdx = tooltip:NumLines() + 1
        vr, vg, vb = DiffValueColor(diff)
        tooltip:AddDoubleLine(diff.label, diff.text, 0.8, 0.8, 0.8, vr, vg, vb)
    end

    local actionFS = _G[tooltip:GetName() .. "TextLeft" .. actionIdx]
    local diffLeftFS = diffIdx and _G[tooltip:GetName() .. "TextLeft" .. diffIdx]
    local diffRightFS = diffIdx and _G[tooltip:GetName() .. "TextRight" .. diffIdx]
    StyleActionLine(actionFS, preset, dim)
    StyleDiffLine(diffLeftFS, diffRightFS, vr, vg, vb, dim)

    tooltip:Show() -- finalize layout again now that this row's font is set

    UpdateBoxFrame(tooltip, tooltip.AHQuickBoxHeaderFS)
end

-- A box rendered while running in the *middle* of other addons' own
-- same-frame tooltip postcalls can't know the tooltip's real final width -
-- other addons (Auctionator, recipe/profession info, etc.) can still
-- append more lines, sometimes wider, after this one runs (reported by the
-- user with a screenshot of a box that didn't reach the tooltip's full
-- width). v2.24-2.26 fixed this by deferring the *entire* render - content
-- included - one frame via `C_Timer.After(0, ...)`, which does guarantee
-- running after every other addon's same-frame postcall, but it also means
-- our own lines are simply ABSENT for that one frame on every single
-- rebuild - Blizzard's `ClearLines()` wipes them immediately, synchronously,
-- and nothing re-adds them until a frame later. For an item whose tooltip
-- gets rebuilt near-continuously (a live price scanner refreshing while the
-- player keeps hovering), that is a one-frame gap recurring every single
-- cycle - which reads as the flicker the user reported. v2.25's
-- generation-counter handshake and v2.26's idempotent-show both still
-- deferred the content itself, so neither actually removed that gap - and
-- v2.26's "skip re-rendering if content is unchanged" optimization made it
-- worse in a different way: once skipped, our box's background/border
-- stayed anchored to a tooltip FontString that a *later* rebuild could
-- repurpose for completely different (or blank) text, since we never
-- re-added our own lines to reclaim it (reported by the user as the box
-- going persistently blank, not just flickering).
--
-- v2.27 attempted fix: add the content synchronously, but still get
-- "runs last" via GameTooltip's `OnShow` hook instead of a next-frame
-- defer, on the theory that Blizzard's Set*Item functions call
-- `tooltip:Show()` only after every other addon's postcall content is
-- already in. **Wrong** - reported by the user as the box disappearing
-- entirely. `OnShow` only fires on the hidden-to-shown transition, not on
-- a same-item content refresh while the tooltip is already visible (which
-- is exactly the repeated case a live price scanner causes) - so after
-- the first refresh cycle wiped our lines via `ClearLines()`, nothing
-- ever fired again to re-add them.
--
-- v2.27 (actual) fix: add the content synchronously in the postcall
-- itself, every single call - never deferred, so it's never absent for a
-- frame regardless of whether anything else re-fires afterward. This
-- gives up strictly guaranteed last-place/full-final-width positioning -
-- some other addon's postcall could in principle still run after ours and
-- append wider content - but that's a minor, rare cosmetic gap, not a
-- flicker or a blank box.
--
-- v2.30 briefly corrected that rare width gap with a `C_Timer.After(0,
-- ...)` next-frame touch-up, but the user reported the flicker was now
-- tied to tooltip WIDTH specifically - present on wide tooltips (more
-- addons' content, so the tooltip's width hadn't always finished settling
-- between rebuilds), absent on narrow ones. That touch-up was the one
-- remaining piece of deferred/next-frame logic left touching anything
-- visual, and removing it is what finally stopped it: the box's width is
-- now purely whatever `tooltip:GetWidth()` already is at the moment of our
-- own synchronous render, full stop - no later correction pass to ever
-- visibly nudge it again.
--
-- v2.33: the above all still holds for Shared.AddBoxedTooltipLine itself,
-- just below - it's still one synchronous render (or append) per call,
-- nothing deferred. What's new is that a call can now join an
-- already-open box instead of always drawing its own - see
-- AppendBoxedTooltipLine above and the pass-tracking hook immediately
-- below it.

-- Resets the "a box has already been started this pass" marker on every
-- `ClearLines()` - which Blizzard calls at the very start of EVERY
-- tooltip rebuild (same item re-shown or not), strictly before any
-- postcall runs. This is what tells "another module calling
-- AddBoxedTooltipLine later in THIS SAME rebuild" (append into the box
-- already open) apart from "a LATER, separate rebuild of the same item"
-- (must start fresh, or entries would pile up forever on every refresh a
-- live price scanner triggers). Only touches a boolean field, no visuals,
-- so unlike the old OnTooltipCleared-driven hide logic (removed in v2.25
-- for causing flicker - see the big comment above), there's nothing here
-- for a same-item rebuild to visibly flicker.
GameTooltip:HookScript("OnTooltipCleared", function(tooltip)
    tooltip.AHQuickBoxPassActive = nil
end)

-- True if some other module already opened a box on this tooltip THIS SAME
-- refresh pass (see the pass-tracking hook above) - read-only, meant for a
-- module (AH QuickSuggest) that wants to know, before adding its OWN entry,
-- whether it's about to join an existing box rather than open a fresh one,
-- so it can style its own row as secondary (`dim`, below) instead of
-- stealing visual weight from whichever flag got there first.
function Shared.HasOpenBoxThisPass(tooltip)
    return tooltip.AHQuickBoxPassActive == true
end

-- `dim`, optional: fades just this entry's own text (see StyleActionLine/
-- StyleDiffLine above) - does not affect the header, border, or any other
-- entry already in the box.
function Shared.AddBoxedTooltipLine(tooltip, presetName, icon, text, diff, dim)
    local preset = BOX_PRESETS[presetName]
    if not preset then return end

    local _, link = tooltip:GetItem()
    tooltip.AHQuickBoxLink = link -- read by hidePoller below

    if tooltip.AHQuickBoxPassActive and tooltip.AHQuickBoxHeaderFS then
        AppendBoxedTooltipLine(tooltip, preset, icon, text, diff, dim)
    else
        tooltip.AHQuickBoxPassActive = true
        RenderBoxedTooltipLine(tooltip, preset, icon, text, diff, dim)
    end
end

-- Polls a few times a second (not once per tooltip rebuild, see above) -
-- hides the box once the tooltip's current item no longer matches the one
-- the visible box belongs to, or the tooltip's gone entirely.
local HIDE_POLL_INTERVAL = 0.15
local hidePoller = CreateFrame("Frame")
local hidePollElapsed = 0
hidePoller:SetScript("OnUpdate", function(self, elapsed)
    hidePollElapsed = hidePollElapsed + elapsed
    if hidePollElapsed < HIDE_POLL_INTERVAL then return end
    hidePollElapsed = 0

    local tooltip = GameTooltip
    if not tooltip.AHQuickBoxLink then return end -- no box currently owned/shown, nothing to check

    local stillValid = tooltip:IsShown()
    if stillValid then
        local _, currentLink = tooltip:GetItem()
        stillValid = currentLink == tooltip.AHQuickBoxLink
    end
    if stillValid then return end

    tooltip.AHQuickBoxLink = nil
    tooltip.AHQuickBoxHeaderFS = nil
    tooltip.AHQuickBoxPreset = nil
    if tooltip.AHQuickBoxBG then tooltip.AHQuickBoxBG:Hide() end
    if tooltip.AHQuickBoxEdgeTop then tooltip.AHQuickBoxEdgeTop:Hide() end
    if tooltip.AHQuickBoxEdgeBottom then tooltip.AHQuickBoxEdgeBottom:Hide() end
    if tooltip.AHQuickBoxEdgeLeft then tooltip.AHQuickBoxEdgeLeft:Hide() end
    if tooltip.AHQuickBoxEdgeRight then tooltip.AHQuickBoxEdgeRight:Hide() end
end)

-- ---------------------------------------------------------------------------
-- Flagged Items list: a clean list of every currently flagged item (icon +
-- quality-colored link, not just a bare item ID), each with a Remove
-- button, plus a box to add one by shift-clicking it in (like any chat
-- edit box), pasting its link, or typing its item ID. Relies on the
-- Options panel's own outer scroll (from the Settings canvas category)
-- rather than its own scroll frame, so it just grows with the list.
-- ---------------------------------------------------------------------------
local insertableEditBoxes = {}
local chatEditInsertLinkHooked = false

-- Lets a plain custom EditBox receive shift-clicked item links the same
-- way a chat edit box does. Blizzard's own shift-click handler only ever
-- inserts into ChatEdit_GetActiveWindow()'s box, so without this hook a
-- custom box never receives anything no matter how it's focused. Falls
-- through to the original behavior for every other case.
local function EnsureChatEditInsertLinkHook()
    if chatEditInsertLinkHooked then return end
    chatEditInsertLinkHooked = true
    local orig = ChatEdit_InsertLink
    ChatEdit_InsertLink = function(text)
        for _, box in ipairs(insertableEditBoxes) do
            if box:IsVisible() and box:HasFocus() then
                box:Insert(text)
                return true
            end
        end
        return orig(text)
    end
end

local function GetItemDisplay(itemID)
    if C_Item and C_Item.GetItemInfo then
        return C_Item.GetItemInfo(itemID)
    end
    return GetItemInfo(itemID)
end

-- Accepts a shift-clicked/pasted item link, a plain item link string, or a
-- typed item ID - whatever GetItemInfoInstant can resolve.
function Shared.GetItemIDFromInput(text)
    if not text or text == "" then return nil end
    local value = tonumber(text) or text
    if C_Item and C_Item.GetItemInfoInstant then
        return C_Item.GetItemInfoInstant(value)
    end
    return GetItemInfoInstant(value)
end

-- opts: { displayName, getFlagged (fn() -> table), setFlag (fn(itemID,
-- value)), afterChange (fn, optional) }. Returns (bottomAnchor, Refresh)
-- like BuildProfileSection - bottomAnchor is a persistent frame whose
-- position is kept up to date as the list grows/shrinks, so content
-- anchored below it (created once, at panel-build time) follows it
-- automatically on every refresh.
function Shared.BuildFlaggedItemsSection(panel, anchorTo, opts)
    local PREFIX = ("|cff33ff99%s:|r "):format(opts.displayName)
    local ERR = ("|cffff4444%s:|r "):format(opts.displayName)

    local label = panel:CreateFontString(nil, "ARTWORK", "GameFontNormal")
    label:SetPoint("TOPLEFT", anchorTo, "BOTTOMLEFT", 0, -28)
    label:SetText("Flagged items (this profile):")

    local addBox = CreateFrame("EditBox", nil, panel, "InputBoxTemplate")
    addBox:SetSize(220, 24)
    addBox:SetAutoFocus(false)
    addBox:SetPoint("TOPLEFT", label, "BOTTOMLEFT", 0, -12)
    EnsureChatEditInsertLinkHook()
    table.insert(insertableEditBoxes, addBox)

    local addButton = CreateFrame("Button", nil, panel, "UIPanelButtonTemplate")
    addButton:SetSize(70, 24)
    addButton:SetText("Add")
    addButton:SetPoint("LEFT", addBox, "RIGHT", 8, 0)

    local addHelp = Shared.AddHelpText(panel, addBox,
        "Shift-click an item (or paste its link) into this box, or type its item ID, then click Add. Removing an item here only un-flags it - it doesn't destroy or move the item itself.",
        nil)

    -- Nested, fixed-height scroll box for the list itself - without this, a
    -- long flagged/ignored list made the whole Options panel one
    -- continuously growing scroll list (reported by the user with a
    -- screenshot showing 68 flagged items stretching the Mail panel well
    -- past the screen). A small fixed box with its own scrollbar keeps
    -- everything below it (Save Settings, etc.) at a constant position no
    -- matter how long the list gets.
    local LIST_BOX_HEIGHT = 180
    local LIST_CONTENT_WIDTH = 480
    local LIST_ROW_STRIDE = 24

    local listFrame = CreateFrame("Frame", nil, panel, "BackdropTemplate")
    listFrame:SetPoint("TOPLEFT", addHelp, "BOTTOMLEFT", 0, -10)
    listFrame:SetSize(LIST_CONTENT_WIDTH + 38, LIST_BOX_HEIGHT)
    listFrame:SetBackdrop({
        bgFile = "Interface\\ChatFrame\\ChatFrameBackground",
        edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
        edgeSize = 12,
        insets = { left = 3, right = 3, top = 3, bottom = 3 },
    })
    listFrame:SetBackdropColor(0, 0, 0, 0.35)
    listFrame:SetBackdropBorderColor(0.5, 0.5, 0.5, 1)

    local listScroll = CreateFrame("ScrollFrame", nil, listFrame, "UIPanelScrollFrameTemplate")
    listScroll:SetPoint("TOPLEFT", listFrame, "TOPLEFT", 6, -6)
    listScroll:SetPoint("BOTTOMRIGHT", listFrame, "BOTTOMRIGHT", -28, 6)

    local listContent = CreateFrame("Frame", nil, listScroll)
    listContent:SetSize(LIST_CONTENT_WIDTH, 1)
    listScroll:SetScrollChild(listContent)

    local listAnchor = CreateFrame("Frame", nil, listContent)
    listAnchor:SetSize(1, 1)
    listAnchor:SetPoint("TOPLEFT", listContent, "TOPLEFT", 0, 0)

    local emptyText = listContent:CreateFontString(nil, "ARTWORK", "GameFontDisableSmall")
    emptyText:SetPoint("TOPLEFT", listAnchor, "BOTTOMLEFT", 0, 0)
    emptyText:SetText("  (none flagged)")

    -- Fixed position (the box above it never changes size) - callers no
    -- longer need to recompute their own panel height as the list grows.
    local footerAnchor = CreateFrame("Frame", nil, panel)
    footerAnchor:SetSize(1, 1)
    footerAnchor:SetPoint("TOPLEFT", listFrame, "BOTTOMLEFT", 0, -12)

    local rows = {}
    local pendingItemIDs = {}
    local Refresh

    local itemInfoWatcher = CreateFrame("Frame")
    itemInfoWatcher:RegisterEvent("GET_ITEM_INFO_RECEIVED")
    itemInfoWatcher:SetScript("OnEvent", function(self, event, itemID)
        if pendingItemIDs[itemID] then
            pendingItemIDs[itemID] = nil
            if Refresh then Refresh() end
        end
    end)

    local function GetRow(i)
        local row = rows[i]
        if row then return row end
        row = {}
        row.frame = CreateFrame("Frame", nil, listContent)
        row.frame:SetSize(LIST_CONTENT_WIDTH, 20)
        row.icon = row.frame:CreateTexture(nil, "ARTWORK")
        row.icon:SetSize(16, 16)
        row.icon:SetPoint("LEFT", row.frame, "LEFT", 0, 0)
        row.removeButton = CreateFrame("Button", nil, row.frame, "UIPanelButtonTemplate")
        row.removeButton:SetSize(22, 20)
        row.removeButton:SetText("x")
        row.removeButton:SetPoint("RIGHT", row.frame, "RIGHT", 0, 0)
        row.text = row.frame:CreateFontString(nil, "ARTWORK", "GameFontHighlightSmall")
        row.text:SetPoint("LEFT", row.icon, "RIGHT", 6, 0)
        row.text:SetPoint("RIGHT", row.removeButton, "LEFT", -6, 0)
        row.text:SetJustifyH("LEFT")
        row.frame:EnableMouse(true)
        row.frame:SetScript("OnEnter", function(self)
            if row.link then
                GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
                GameTooltip:SetHyperlink(row.link)
                GameTooltip:Show()
            end
        end)
        row.frame:SetScript("OnLeave", function() GameTooltip:Hide() end)
        rows[i] = row
        return row
    end

    Refresh = function()
        local flagged = opts.getFlagged()
        local itemIDs = {}
        for itemID in pairs(flagged) do table.insert(itemIDs, itemID) end
        table.sort(itemIDs)

        local prevAnchor = listAnchor
        for i, itemID in ipairs(itemIDs) do
            local row = GetRow(i)
            row.frame:ClearAllPoints()
            row.frame:SetPoint("TOPLEFT", prevAnchor, "BOTTOMLEFT", 0, -4)
            row.frame:Show()

            local name, link, _, _, _, _, _, _, _, icon = GetItemDisplay(itemID)
            row.link = link
            if name then
                row.icon:SetTexture(icon)
                row.text:SetText(link)
            else
                row.icon:SetTexture(134400) -- INV_Misc_QuestionMark
                row.text:SetText(("Item #%d (loading...)"):format(itemID))
                pendingItemIDs[itemID] = true
            end

            row.removeButton:SetScript("OnClick", function()
                opts.setFlag(itemID, false)
                if opts.afterChange then opts.afterChange() end
                Refresh()
            end)

            prevAnchor = row.frame
        end

        for i = #itemIDs + 1, #rows do
            rows[i].frame:Hide()
        end

        -- listContent's own height (the nested scrollframe's scroll child,
        -- not the outer panel) - footerAnchor below the fixed-size listFrame
        -- never needs to move as this changes.
        if #itemIDs == 0 then
            emptyText:Show()
            listContent:SetHeight(30)
        else
            emptyText:Hide()
            listContent:SetHeight(4 + (#itemIDs * LIST_ROW_STRIDE) + 4)
        end
    end

    local function AddFromBox()
        local text = addBox:GetText()
        local itemID = Shared.GetItemIDFromInput(text)
        if not itemID then
            print(ERR .. "Couldn't identify that item - shift-click it into this box, paste its link, or type its item ID.")
            return
        end
        opts.setFlag(itemID, true)
        addBox:SetText("")
        addBox:ClearFocus()
        if opts.afterChange then opts.afterChange() end
        Refresh()
    end
    addButton:SetScript("OnClick", AddFromBox)
    addBox:HookScript("OnEnterPressed", AddFromBox)

    Refresh()
    return footerAnchor, Refresh
end
