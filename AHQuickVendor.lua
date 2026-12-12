-- AH QuickVendor: flag items anywhere (soulbound junk you can't mail, or
-- anything else you've decided isn't worth selling/mailing) and sell them to
-- a vendor in one click - either automatically the moment a vendor window
-- opens, or with a manual button/command if you'd rather trigger it
-- yourself. Deliberately has no code dependency on AH QuickPost or AH
-- QuickMail (and vice versa) - separate SavedVariables, separate keybind,
-- separate everything, bundled in the same addon folder only.

-- Settings convention (keep this true in every future edit): only ever
-- initialize a field with `db.x = db.x or default`, never `db.x = default`
-- or `AHQuickVendorDB = {}`/`AHQuickVendorCharDB = {}` outright, so a saved
-- value is never silently replaced by a reload or an addon update.
AHQuickVendorDB = AHQuickVendorDB or {}         -- account-wide: profiles, keybind-set flag
local rootDB = AHQuickVendorDB
rootDB.profiles = rootDB.profiles or {} -- ["profile name"] = { autoSell, flagged }

-- Legacy per-character flag storage, from before flags moved to living
-- per-profile below (so every character on a profile shares the exact
-- same flagged list, the same as its auto-sell setting) - read once
-- during migration in EnsureProfile, then never touched again. Left
-- declared (not removed from the .toc) only to avoid an unnecessary extra
-- relog; AHQuickVendorCharDB.flagged is no longer where flags live.
AHQuickVendorCharDB = AHQuickVendorCharDB or {}
AHQuickVendorCharDB.flagged = AHQuickVendorCharDB.flagged or {}

-- Which profile is active (the name, the full list, the default, which
-- character is on which) is shared account-wide across AH QuickPost/
-- QuickMail/QuickVendor - see AHQuickShared.lua, loaded first. This file
-- only owns the actual *setting* (auto-sell on vendor open) and the
-- flagged-item list stored per profile name above; calling AHQuickShared's
-- functions isn't a dependency on QuickPost or QuickMail specifically -
-- it's the same neutral shared file they also call.
local function EnsureProfile(name)
    rootDB = AHQuickVendorDB -- always re-fetch the live global rather than trust a reference grabbed earlier - see AHQuickShared.lua's InitializeOrRepair comment
    rootDB.profiles = rootDB.profiles or {}
    local p = rootDB.profiles[name]
    if not p then
        p = {}
        rootDB.profiles[name] = p
    end
    p.autoSell = (p.autoSell == nil) and true or p.autoSell -- sell flagged items the instant a vendor window opens, by default
    p.autoFlagGrey = (p.autoFlagGrey == nil) and true or p.autoFlagGrey -- treat Poor-quality (grey) items as flagged-for-vendor by default
    p.greyExcluded = p.greyExcluded or {} -- itemIDs explicitly opted OUT of the autoFlagGrey rule above
    if p.flagged == nil then
        -- One-time migration: flags used to live per-character
        -- (AHQuickVendorCharDB.flagged, keyed by item ID). Seed this
        -- profile's flagged list from this character's own legacy set
        -- the first time ANY character brings this profile name here, so
        -- nothing already flagged is lost - this never re-seeds once a
        -- profile already has a (possibly empty) flagged list of its own,
        -- even across reloads/updates, matching the explicit "never
        -- auto-wipe" requirement.
        p.flagged = AHQuickVendorCharDB.flagged
    end
    return p
end

-- One-time migration: before the shared profile system existed, this
-- module tracked its own independent active-profile assignment
-- (rootDB.charProfile, now unused going forward). If the now-shared
-- active profile name doesn't have a setting here yet, but this module's
-- own previous assignment did, carry that content over once, rather than
-- silently starting blank just because the shared system picked a name
-- this module hadn't used before.
do
    local sharedActive = AHQuickShared.GetActiveProfileName()
    local legacyActive = rootDB.charProfile and rootDB.charProfile[AHQuickShared.myCharKey]
    if legacyActive and legacyActive ~= sharedActive and rootDB.profiles[legacyActive] and not rootDB.profiles[sharedActive] then
        rootDB.profiles[sharedActive] = rootDB.profiles[legacyActive]
    end
end

local db = EnsureProfile(AHQuickShared.GetActiveProfileName())

-- See AHQuickPost.lua's matching listener for why `db` is reassigned
-- directly rather than through a wrapper.
local RefreshPanel -- assigned once BuildOptionsPanel below builds its RefreshAll
AHQuickShared.OnProfileChanged(function(event, a, b)
    rootDB = AHQuickVendorDB -- re-fetch before touching rootDB directly below - EnsureProfile does its own re-fetch, but that runs after this
    rootDB.profiles = rootDB.profiles or {}
    if event == "rename" then
        local oldName, newName = a, b
        if rootDB.profiles[oldName] and not rootDB.profiles[newName] then
            rootDB.profiles[newName] = rootDB.profiles[oldName]
            rootDB.profiles[oldName] = nil
        end
    elseif event == "delete" then
        rootDB.profiles[a] = nil
    end
    db = EnsureProfile(AHQuickShared.GetActiveProfileName())
    if RefreshPanel then RefreshPanel() end
end)

local PREFIX = "|cff33ff99AH QuickVendor:|r "
local WARN = "|cffffcc00AH QuickVendor:|r "
local ERR = "|cffff4444AH QuickVendor:|r "

-- ---------------------------------------------------------------------------
-- Bag API shim (own copy, not shared with the other two files on purpose).
-- ---------------------------------------------------------------------------
local function GetNumSlots(bag)
    local ok, result
    if C_Container and C_Container.GetContainerNumSlots then
        ok, result = pcall(C_Container.GetContainerNumSlots, bag)
    else
        ok, result = pcall(GetContainerNumSlots, bag)
    end
    return ok and result or nil
end

local function GetItemIDFromLink(link)
    if not link then return nil end
    if C_Item and C_Item.GetItemInfoInstant then
        return C_Item.GetItemInfoInstant(link)
    end
    return GetItemInfoInstant(link)
end

local function GetSlotInfo(bag, slot)
    if C_Container and C_Container.GetContainerItemInfo then
        local info = C_Container.GetContainerItemInfo(bag, slot)
        if not info then return nil end
        local itemID = info.itemID or GetItemIDFromLink(info.hyperlink)
        return itemID, info.stackCount, info.hyperlink
    end
    local _, count, _, _, _, _, link, _, _, itemID = GetContainerItemInfo(bag, slot)
    itemID = itemID or GetItemIDFromLink(link)
    if not itemID then return nil end
    return itemID, count, link
end

local function UseSlot(bag, slot)
    if C_Container and C_Container.UseContainerItem then
        C_Container.UseContainerItem(bag, slot)
    else
        UseContainerItem(bag, slot)
    end
end

-- Probe every index in the known container range rather than assuming a
-- fixed bag count - covers the backpack, every equipped bag, the Reagent
-- Bag, and anything else, regardless of name or expansion.
local function GetBagIndices()
    local bags = {}
    for i = 0, 12 do
        local numSlots = GetNumSlots(i)
        if numSlots and numSlots > 0 then
            table.insert(bags, i)
        end
    end
    return bags
end

-- ---------------------------------------------------------------------------
-- Flagging: itemID-based (not bag/slot-based), same reasoning as AH
-- QuickMail - a flag survives inventory shuffling and covers anything you
-- pick up later too, and persists across sessions until you unflag it.
-- ---------------------------------------------------------------------------
-- Poor-quality ("grey") items are virtually flagged for vendor without
-- needing an entry in db.flagged for every single one - GetItemInfo works
-- off a bare itemID (no link needed), same as the other GetItemInfo call
-- sites across this addon family. Quality 0 is Enum.ItemQuality.Poor.
local function IsGreyQuality(itemID)
    if not itemID then return false end
    local _, _, quality = GetItemInfo(itemID)
    return quality == 0
end

local function IsGreyExcluded(itemID)
    return itemID and db.greyExcluded[itemID] and true or false
end

-- True if itemID currently counts as flagged to vendor, whether that's an
-- explicit flag (db.flagged) or the automatic grey-quality rule - the
-- grey rule defers to an explicit mail-only, Auction-only, OR combined
-- Mail/Auction flag (never auto-vendor something the user mailed or
-- flagged for the Auction House instead) and to a per-item exclusion the
-- user set via AHQuickVendor_ToggleFlagHoveredKey.
local function IsFlagged(itemID)
    if not itemID then return false end
    if db.flagged[itemID] then return true end
    if not db.autoFlagGrey then return false end
    if db.greyExcluded[itemID] then return false end
    if AHQuickShared.IsItemFlagged("mail", itemID) then return false end
    if AHQuickShared.IsItemFlagged("auction", itemID) then return false end
    if AHQuickShared.IsItemFlagged("mailauction", itemID) then return false end
    return IsGreyQuality(itemID)
end

local function CountFlagged()
    local n = 0
    for _ in pairs(db.flagged) do n = n + 1 end
    return n
end

local function CountGreyExcluded()
    local n = 0
    for _ in pairs(db.greyExcluded) do n = n + 1 end
    return n
end

-- Best-effort visual overlay on default container item buttons (and any bag
-- addon that still reuses Blizzard's container button frames/mixins) - a
-- red dot, bottom-LEFT corner, so it's visually distinct from (and can
-- coexist on screen with) AH QuickMail's gold dot in the bottom-RIGHT
-- corner if an item somehow ends up flagged for both. The tooltip line
-- below is the guaranteed-to-work indicator regardless of bag UI - there's
-- no universal "an item icon was drawn" event this can hook for a fully
-- custom bag addon, so this overlay is a nice-to-have on top of the
-- tooltip line, not a replacement for it.
local overlays = setmetatable({}, { __mode = "k" })

local function GetOverlay(button)
    local tex = overlays[button]
    if not tex then
        tex = button:CreateTexture(nil, "OVERLAY")
        tex:SetColorTexture(1, 0.2, 0.2, 1) -- small red dot, not a full icon
        tex:SetSize(7, 7)
        tex:SetPoint("BOTTOMLEFT", button, "BOTTOMLEFT", 2, 2)
        overlays[button] = tex
    end
    return tex
end

local function UpdateButtonOverlay(button)
    if not (button and button.GetParent) then return end
    local ok, bag = pcall(function() return button:GetParent() and button:GetParent():GetID() end)
    local slot = button:GetID()
    if not (ok and bag and slot) then return end
    local itemID = GetSlotInfo(bag, slot)
    local tex = GetOverlay(button)
    if IsFlagged(itemID) then
        tex:Show()
    else
        tex:Hide()
    end
end

if ContainerFrameItemButton_OnUpdate then
    hooksecurefunc("ContainerFrameItemButton_OnUpdate", UpdateButtonOverlay)
end
if ContainerFrameItemButtonMixin and ContainerFrameItemButtonMixin.Update then
    pcall(hooksecurefunc, ContainerFrameItemButtonMixin, "Update", UpdateButtonOverlay)
end

local function ForceContainerRefresh()
    if not ContainerFrame_Update then return end
    for i = 1, 13 do
        local frame = _G["ContainerFrame" .. i]
        if frame and frame:IsShown() then
            pcall(ContainerFrame_Update, frame)
        end
    end
end

-- Registers this module's (currently active profile's) flagged-item table
-- with the shared mutual-exclusion system (see AHQuickShared.lua):
-- flagging an item here clears it from AH QuickMail's flags, and vice
-- versa, so an item is never flagged in both at once - whichever flag was
-- set most recently wins. This is the one deliberate point of contact
-- between AH QuickMail and AH QuickVendor, both going through this
-- neutral shared file rather than calling into each other directly. Uses
-- an accessor (not `db.flagged` captured once) since which table that is
-- changes whenever the profile switches.
AHQuickShared.RegisterFlagCategory("vendor", function() return db.flagged end, function(itemID, isFlaggedNow)
    ForceContainerRefresh()
    if AHQuickVendor_RefreshPanel then AHQuickVendor_RefreshPanel() end
    if RefreshPanel then RefreshPanel() end
end)

-- Tooltip annotation - works regardless of which bag addon is in use, since
-- it hangs off Blizzard's shared GameTooltip rather than any specific bag
-- frame. Uses AHQuickShared.AddBoxedTooltipLine's "vendor" preset - same
-- one AH QuickSuggest's own "Vendor it" suggestion uses, so both read as
-- the same action regardless of which module triggered it.
local function OnTooltipItem(tooltip)
    local _, link = tooltip:GetItem()
    if not link then return end
    local itemID = GetItemIDFromLink(link)
    if IsFlagged(itemID) then
        AHQuickShared.AddBoxedTooltipLine(tooltip, "vendor", "Interface\\Icons\\INV_Misc_Coin_02", "Flagged for Vendor")
    end
end

if TooltipDataProcessor and TooltipDataProcessor.AddTooltipPostCall and Enum and Enum.TooltipDataType then
    TooltipDataProcessor.AddTooltipPostCall(Enum.TooltipDataType.Item, function(tooltip)
        if tooltip == GameTooltip then OnTooltipItem(tooltip) end
    end)
elseif GameTooltip.HasScript and GameTooltip:HasScript("OnTooltipSetItem") then
    GameTooltip:HookScript("OnTooltipSetItem", OnTooltipItem)
end

-- ---------------------------------------------------------------------------
-- Toggle flag keybind (default DELETE - works anywhere, not just at a
-- vendor, since flagging usually happens while out looting).
-- ---------------------------------------------------------------------------
function AHQuickVendor_ToggleFlagHoveredKey()
    if not (GameTooltip and GameTooltip:IsShown()) then
        print(WARN .. "Hover an item first, then press this key.")
        return
    end
    local _, link = GameTooltip:GetItem()
    if not link then
        print(WARN .. "No item under your cursor.")
        return
    end
    local itemID = GetItemIDFromLink(link)
    if not itemID then
        print(ERR .. "Couldn't identify that item.")
        return
    end

    if db.flagged[itemID] then
        -- Explicitly flagged - unflag it entirely, same as always.
        AHQuickShared.SetItemFlag("vendor", itemID, false)
        print(PREFIX .. ("Unflagged %s."):format(link))
        return
    end

    -- Grey items are auto-flagged by quality (see IsFlagged) unless
    -- something else already claims them (mailed or auctioned instead) -
    -- toggle the per-item exclusion rather than the explicit flag so the
    -- item stays governed by the grey rule going forward, just opted out
    -- of it.
    if db.autoFlagGrey and IsGreyQuality(itemID)
        and not AHQuickShared.IsItemFlagged("mail", itemID)
        and not AHQuickShared.IsItemFlagged("auction", itemID)
        and not AHQuickShared.IsItemFlagged("mailauction", itemID) then
        if db.greyExcluded[itemID] then
            db.greyExcluded[itemID] = nil
            ForceContainerRefresh()
            print(PREFIX .. ("%s will auto-sell again (grey item)."):format(link))
        else
            db.greyExcluded[itemID] = true
            ForceContainerRefresh()
            print(PREFIX .. ("%s excluded from auto-vendor, even though it's grey quality."):format(link))
        end
        return
    end

    AHQuickShared.SetItemFlag("vendor", itemID, true)
    print(PREFIX .. ("Flagged %s to vendor - sells automatically next time you open a vendor (or use Sell Flagged)."):format(link))
end

BINDING_HEADER_AHQUICKVENDOR = "AH QuickVendor"
BINDING_NAME_AHQUICKVENDOR_TOGGLEFLAG = "Toggle Vendor Flag on Hovered Item"

local bindLoader = CreateFrame("Frame")
bindLoader:RegisterEvent("PLAYER_LOGIN")
bindLoader:SetScript("OnEvent", function()
    if rootDB.defaultBindSet then return end
    rootDB.defaultBindSet = true
    if not GetBindingKey("AHQUICKVENDOR_TOGGLEFLAG") then
        SetBinding("DELETE", "AHQUICKVENDOR_TOGGLEFLAG")
        SaveBindings(GetCurrentBindingSet())
        print(PREFIX .. "Keybind set: hover any item and press DELETE to flag/unflag it for vendoring. Change it anytime under Key Bindings > AH QuickVendor, or this addon's Options panel.")
    end
end)

-- ---------------------------------------------------------------------------
-- Vendor integration: sell every flagged item the moment the vendor window
-- opens (if enabled - see the profile's autoSell setting), and a manual
-- "Sell Flagged Items" button/command for whenever auto-sell is off or
-- didn't catch everything (e.g. you flagged something new while the vendor
-- window was already open).
-- ---------------------------------------------------------------------------
local function FindFlaggedStacks()
    local stacks = {}
    for _, bag in ipairs(GetBagIndices()) do
        local numSlots = GetNumSlots(bag)
        if numSlots then
            for slot = 1, numSlots do
                local itemID, count, link = GetSlotInfo(bag, slot)
                if IsFlagged(itemID) then
                    table.insert(stacks, { bag = bag, slot = slot, itemID = itemID, link = link })
                end
            end
        end
    end
    return stacks
end

function AHQuickVendor_SellFlagged()
    if InCombatLockdown() then
        print(ERR .. "Can't sell items while in combat.")
        return
    end
    if not (MerchantFrame and MerchantFrame:IsShown()) then
        print(ERR .. "Open a vendor first.")
        return
    end

    local stacks = FindFlaggedStacks()
    if #stacks == 0 then
        print(WARN .. "No flagged items found in your bags.")
        return
    end

    local sold = 0
    for _, stack in ipairs(stacks) do
        local ok = pcall(UseSlot, stack.bag, stack.slot)
        if ok then sold = sold + 1 end
    end

    print(PREFIX .. ("Sold %d flagged item(s)."):format(sold))
    if AHQuickVendor_RefreshPanel then AHQuickVendor_RefreshPanel() end
end

local vendorPanel

local function CreateVendorPanel()
    if vendorPanel then return vendorPanel end
    if not MerchantFrame then return nil end

    local panel = CreateFrame("Frame", "AHQuickVendorPanel", MerchantFrame, BackdropTemplateMixin and "BackdropTemplate" or nil)
    panel:SetSize(180, 100)
    panel:SetPoint("TOPLEFT", MerchantFrame, "TOPRIGHT", 4, 0)
    if panel.SetBackdrop then
        panel:SetBackdrop({
            bgFile = "Interface/Tooltips/UI-Tooltip-Background",
            edgeFile = "Interface/Tooltips/UI-Tooltip-Border",
            edgeSize = 16,
            insets = { left = 4, right = 4, top = 4, bottom = 4 },
        })
        panel:SetBackdropColor(0, 0, 0, 0.8)
    end

    local title = panel:CreateFontString(nil, "ARTWORK", "GameFontNormal")
    title:SetPoint("TOPLEFT", 12, -12)
    title:SetText("AH QuickVendor")

    local countText = panel:CreateFontString(nil, "ARTWORK", "GameFontHighlightSmall")
    countText:SetPoint("TOPLEFT", title, "BOTTOMLEFT", 0, -10)
    countText:SetWidth(156)
    countText:SetJustifyH("LEFT")
    panel.countText = countText

    local sellButton = CreateFrame("Button", nil, panel, "UIPanelButtonTemplate")
    sellButton:SetSize(156, 24)
    sellButton:SetPoint("TOPLEFT", countText, "BOTTOMLEFT", 0, -12)
    sellButton:SetText("Sell Flagged Items")
    sellButton:SetScript("OnClick", function()
        AHQuickVendor_SellFlagged()
    end)

    vendorPanel = panel
    return panel
end

function AHQuickVendor_RefreshPanel()
    local panel = vendorPanel
    if not panel then return end
    panel.countText:SetText(("Flagged items: %d"):format(CountFlagged()))
end

local function OnMerchantShown()
    local panel = CreateVendorPanel()
    if panel then
        panel:Show()
        AHQuickVendor_RefreshPanel()
    end
    if db.autoSell then
        AHQuickVendor_SellFlagged()
    end
end

local merchantWatcher = CreateFrame("Frame")
merchantWatcher:RegisterEvent("MERCHANT_SHOW")
merchantWatcher:RegisterEvent("MERCHANT_CLOSED")
merchantWatcher:SetScript("OnEvent", function(self, event)
    if event == "MERCHANT_SHOW" then
        OnMerchantShown()
    elseif event == "MERCHANT_CLOSED" then
        if vendorPanel then vendorPanel:Hide() end
    end
end)

if MerchantFrame then
    MerchantFrame:HookScript("OnShow", OnMerchantShown)
end

-- ---------------------------------------------------------------------------
-- Options panel (registered as its own Settings sub-category under AH
-- QuickPost, same pattern as AH QuickMail's, but entirely separate
-- code/state).
-- ---------------------------------------------------------------------------
local function CaptureKeyLabel(key)
    return key or "Not Bound"
end

-- AddHelpText/AddSeparator are generic layout helpers, and the whole
-- Profiles section (dropdown, buttons, popup dialogs) is now shared code
-- in AHQuickShared.lua as AHQuickShared.BuildProfileSection, since the
-- same profile is selected in all three feature panels. Aliased here so
-- the rest of this file's existing AddHelpText/AddSeparator call sites
-- don't need to change.
local AddHelpText = AHQuickShared.AddHelpText
local AddSeparator = AHQuickShared.AddSeparator

local function BuildOptionsPanel()
    local outerPanel = CreateFrame("Frame")
    -- Shows as a sub-entry under the "AH QuickPost" addon category (see the
    -- registration block below) rather than its own separate addon in the
    -- Options list - this is purely a UI grouping choice, not a code
    -- dependency: AHQuickVendor still never calls into the other two files.
    outerPanel.name = "Vendor"
    -- Everything below parents to `panel`, which this shadows to mean the
    -- scrollable content frame, not outerPanel itself - see
    -- AHQuickShared.CreateScrollableContent's comment for why.
    local panel, SetContentHeight, bottomBar = AHQuickShared.CreateScrollableContent(outerPanel)

    local title = panel:CreateFontString(nil, "ARTWORK", "GameFontNormalLarge")
    title:SetPoint("TOPLEFT", 16, -16)
    title:SetText("AH QuickVendor")

    local subtitle = panel:CreateFontString(nil, "ARTWORK", "GameFontHighlightSmall")
    subtitle:SetPoint("TOPLEFT", title, "BOTTOMLEFT", 0, -8)
    subtitle:SetWidth(520)
    subtitle:SetJustifyH("LEFT")
    subtitle:SetText("Hover any item, anywhere, and press the key below to flag or unflag it to sell to a vendor - handy for soulbound junk you can't mail, or anything else not worth auctioning. Flagged items sell automatically when you open a vendor (unless you turn that off below), or anytime via Sell Flagged Items. Grey (Poor-quality) items are flagged for vendor automatically - press the same key on one to exempt it instead.")

    -- Profiles: shared dropdown/buttons, same profile selectable from AH
    -- QuickPost's and AH QuickMail's panels too - see AHQuickShared.lua.
    local profileListText, RefreshProfiles = AHQuickShared.BuildProfileSection(panel, subtitle,
        "AHQuickVendorProfileDropdown", "AHQUICKVENDOR", "AH QuickVendor",
        "The auto-sell setting below belongs to it.")

    local profileSep = AddSeparator(panel, profileListText)

    local keyLabel = panel:CreateFontString(nil, "ARTWORK", "GameFontNormal")
    keyLabel:SetPoint("TOPLEFT", profileSep, "BOTTOMLEFT", 0, -16)
    keyLabel:SetText("Flag key:")

    local keyButton = CreateFrame("Button", nil, panel, "UIPanelButtonTemplate")
    keyButton:SetSize(160, 24)
    keyButton:SetPoint("LEFT", keyLabel, "RIGHT", 12, 0)
    keyButton:SetText(CaptureKeyLabel(GetBindingKey("AHQUICKVENDOR_TOGGLEFLAG")))

    local captureFrame = CreateFrame("Frame", nil, panel)
    captureFrame:Hide()
    captureFrame:EnableKeyboard(true)
    captureFrame:EnableMouse(true)
    captureFrame:SetPropagateKeyboardInput(false)

    local function StopCapture()
        captureFrame:Hide()
        keyButton:SetText(CaptureKeyLabel(GetBindingKey("AHQUICKVENDOR_TOGGLEFLAG")))
    end

    local function ApplyKey(key)
        local existing = GetBindingKey("AHQUICKVENDOR_TOGGLEFLAG")
        if existing then
            SetBinding(existing, nil)
        end
        SetBinding(key, "AHQUICKVENDOR_TOGGLEFLAG")
        SaveBindings(GetCurrentBindingSet())
        StopCapture()
    end

    keyButton:SetScript("OnClick", function()
        keyButton:SetText("Press a key...")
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

    captureFrame:SetScript("OnMouseDown", function(self, button)
        local prefix = ""
        if IsControlKeyDown() then prefix = prefix .. "CTRL-" end
        if IsAltKeyDown() then prefix = prefix .. "ALT-" end
        if IsShiftKeyDown() then prefix = prefix .. "SHIFT-" end
        ApplyKey(prefix .. button)
    end)

    local clearButton = CreateFrame("Button", nil, panel, "UIPanelButtonTemplate")
    clearButton:SetSize(70, 24)
    clearButton:SetPoint("LEFT", keyButton, "RIGHT", 8, 0)
    clearButton:SetText("Clear")
    clearButton:SetScript("OnClick", function()
        local existing = GetBindingKey("AHQUICKVENDOR_TOGGLEFLAG")
        if existing then
            SetBinding(existing, nil)
            SaveBindings(GetCurrentBindingSet())
        end
        StopCapture()
    end)

    local keyHelp = AddHelpText(panel, keyLabel,
        "Works anywhere, not just at a vendor - flag items as you loot them.",
        keyButton)

    local keySep = AddSeparator(panel, keyHelp)

    -- Auto-sell toggle
    local autoSellButton = CreateFrame("Button", nil, panel, "UIPanelButtonTemplate")
    autoSellButton:SetSize(260, 24)
    autoSellButton:SetPoint("TOPLEFT", keySep, "BOTTOMLEFT", 0, -16)
    local function RefreshAutoSellButton()
        autoSellButton:SetText(db.autoSell and "Auto-Sell on Vendor Open: ON" or "Auto-Sell on Vendor Open: OFF")
    end
    autoSellButton:SetScript("OnClick", function()
        db.autoSell = not db.autoSell
        RefreshAutoSellButton()
    end)
    local autoSellHelp = AddHelpText(panel, autoSellButton,
        "When on, flagged items sell the instant you open any vendor. When off, use the Sell Flagged Items button/command at a vendor instead.",
        autoSellButton)

    local autoSellSep = AddSeparator(panel, autoSellHelp)

    -- Auto-flag-grey toggle
    local autoGreyButton = CreateFrame("Button", nil, panel, "UIPanelButtonTemplate")
    autoGreyButton:SetSize(260, 24)
    autoGreyButton:SetPoint("TOPLEFT", autoSellSep, "BOTTOMLEFT", 0, -16)
    local function RefreshAutoGreyButton()
        autoGreyButton:SetText(db.autoFlagGrey and "Auto-Flag Grey Items: ON" or "Auto-Flag Grey Items: OFF")
    end
    autoGreyButton:SetScript("OnClick", function()
        db.autoFlagGrey = not db.autoFlagGrey
        RefreshAutoGreyButton()
        ForceContainerRefresh()
        if AHQuickVendor_RefreshPanel then AHQuickVendor_RefreshPanel() end
    end)
    local autoGreyHelp = AddHelpText(panel, autoGreyButton,
        "When on, every Poor-quality (grey) item counts as flagged for vendor automatically - no need to flag each one by hand. Press your flag key on a specific grey item to exempt just that one (see the exclusion list below).",
        autoGreyButton)

    local autoGreySep = AddSeparator(panel, autoGreyHelp)

    local flaggedLabel = panel:CreateFontString(nil, "ARTWORK", "GameFontNormal")
    flaggedLabel:SetPoint("TOPLEFT", autoGreySep, "BOTTOMLEFT", 0, -16)
    flaggedLabel:SetText(("Flagged items (this profile): %d"):format(CountFlagged()))

    local clearAllButton = CreateFrame("Button", nil, panel, "UIPanelButtonTemplate")
    clearAllButton:SetSize(120, 24)
    clearAllButton:SetPoint("LEFT", flaggedLabel, "RIGHT", 12, 0)
    clearAllButton:SetText("Clear All Flags")

    local RefreshFlaggedList -- assigned just below; referenced by the confirm dialog

    StaticPopupDialogs["AHQUICKVENDOR_CLEAR_FLAGS"] = {
        text = "Clear all %d flagged vendor item(s) for profile '%s'? This affects every character on that profile.",
        button1 = "Clear",
        button2 = "Cancel",
        OnAccept = function()
            wipe(db.flagged)
            ForceContainerRefresh()
            flaggedLabel:SetText(("Flagged items (this profile): %d"):format(CountFlagged()))
            if AHQuickVendor_RefreshPanel then AHQuickVendor_RefreshPanel() end
            if RefreshFlaggedList then RefreshFlaggedList() end
            print(PREFIX .. "Cleared all vendor flags for this profile.")
        end,
        timeout = 0, whileDead = true, hideOnEscape = true, preferredIndex = 3,
    }
    clearAllButton:SetScript("OnClick", function()
        StaticPopup_Show("AHQUICKVENDOR_CLEAR_FLAGS", CountFlagged(), AHQuickShared.GetActiveProfileName())
    end)

    local flaggedHelp = panel:CreateFontString(nil, "ARTWORK", "GameFontDisableSmall")
    flaggedHelp:SetPoint("TOPLEFT", flaggedLabel, "BOTTOMLEFT", 0, -10)
    flaggedHelp:SetWidth(520)
    flaggedHelp:SetJustifyH("LEFT")
    flaggedHelp:SetText("Flags belong to this profile, not any one character - every character on it shares the exact same flagged list, which persists across sessions and reloads/updates until you (or Clear All Flags) remove something.")

    -- A plain Frame doesn't auto-size to its children, so the scrollable
    -- content's height has to be kept up to date by hand - but the flagged
    -- list itself now lives in its own fixed-height nested scroll box (see
    -- AHQuickShared.BuildFlaggedItemsSection), so this no longer needs to
    -- grow with the flagged count like it used to.
    local CONTENT_HEIGHT = 760
    local function UpdateContentHeight()
        SetContentHeight(CONTENT_HEIGHT)
    end

    local flaggedListBottom
    flaggedListBottom, RefreshFlaggedList = AHQuickShared.BuildFlaggedItemsSection(panel, flaggedHelp, {
        displayName = "AH QuickVendor",
        getFlagged = function() return db.flagged end,
        setFlag = function(itemID, value) AHQuickShared.SetItemFlag("vendor", itemID, value) end,
        afterChange = function()
            ForceContainerRefresh()
            flaggedLabel:SetText(("Flagged items (this profile): %d"):format(CountFlagged()))
            if AHQuickVendor_RefreshPanel then AHQuickVendor_RefreshPanel() end
            UpdateContentHeight()
        end,
    })

    -- Grey-item exclusion list: itemIDs explicitly opted out of the
    -- autoFlagGrey rule above - separate from (and anchored below) the
    -- explicit flagged list, same shared nested-scroll-box component.
    local greyExcludedLabel = panel:CreateFontString(nil, "ARTWORK", "GameFontNormal")
    greyExcludedLabel:SetPoint("TOPLEFT", flaggedListBottom, "BOTTOMLEFT", 0, -16)
    greyExcludedLabel:SetText(("Grey items exempted from auto-vendor (this profile): %d"):format(CountGreyExcluded()))

    local clearGreyExcludedButton = CreateFrame("Button", nil, panel, "UIPanelButtonTemplate")
    clearGreyExcludedButton:SetSize(150, 24)
    clearGreyExcludedButton:SetPoint("LEFT", greyExcludedLabel, "RIGHT", 12, 0)
    clearGreyExcludedButton:SetText("Clear All Exemptions")

    local RefreshGreyExcludedList -- assigned just below; referenced by the confirm dialog

    StaticPopupDialogs["AHQUICKVENDOR_CLEAR_GREY_EXCLUDED"] = {
        text = "Clear all %d grey-item exemption(s) for profile '%s'? Every grey item will auto-vendor again.",
        button1 = "Clear",
        button2 = "Cancel",
        OnAccept = function()
            wipe(db.greyExcluded)
            ForceContainerRefresh()
            greyExcludedLabel:SetText(("Grey items exempted from auto-vendor (this profile): %d"):format(CountGreyExcluded()))
            if AHQuickVendor_RefreshPanel then AHQuickVendor_RefreshPanel() end
            if RefreshGreyExcludedList then RefreshGreyExcludedList() end
            print(PREFIX .. "Cleared all grey-item exemptions for this profile.")
        end,
        timeout = 0, whileDead = true, hideOnEscape = true, preferredIndex = 3,
    }
    clearGreyExcludedButton:SetScript("OnClick", function()
        StaticPopup_Show("AHQUICKVENDOR_CLEAR_GREY_EXCLUDED", CountGreyExcluded(), AHQuickShared.GetActiveProfileName())
    end)

    local greyExcludedHelp = panel:CreateFontString(nil, "ARTWORK", "GameFontDisableSmall")
    greyExcludedHelp:SetPoint("TOPLEFT", greyExcludedLabel, "BOTTOMLEFT", 0, -10)
    greyExcludedHelp:SetWidth(520)
    greyExcludedHelp:SetJustifyH("LEFT")
    greyExcludedHelp:SetText("Items here stay grey quality but won't auto-sell or show as flagged - press your flag key on one again (or remove it here) to let the auto-vendor rule cover it once more.")

    local greyExcludedListBottom
    greyExcludedListBottom, RefreshGreyExcludedList = AHQuickShared.BuildFlaggedItemsSection(panel, greyExcludedHelp, {
        displayName = "AH QuickVendor",
        getFlagged = function() return db.greyExcluded end,
        setFlag = function(itemID, value)
            if value then db.greyExcluded[itemID] = true else db.greyExcluded[itemID] = nil end
        end,
        afterChange = function()
            ForceContainerRefresh()
            greyExcludedLabel:SetText(("Grey items exempted from auto-vendor (this profile): %d"):format(CountGreyExcluded()))
            if AHQuickVendor_RefreshPanel then AHQuickVendor_RefreshPanel() end
            UpdateContentHeight()
        end,
    })

    -- Save Settings: the auto-sell toggle already saves the instant you
    -- click it - this button exists for the same explicit, visible
    -- confirmation the other two panels have. Parented to bottomBar
    -- (fixed to the bottom of outerPanel, outside the scroll frame), not
    -- panel, so it stays in view instead of scrolling away below a long
    -- flagged-items list.
    local saveButton = CreateFrame("Button", nil, bottomBar, "UIPanelButtonTemplate")
    saveButton:SetSize(140, 26)
    saveButton:SetPoint("BOTTOMRIGHT", bottomBar, "BOTTOMRIGHT", -8, 5)
    saveButton:SetText("Save Settings")
    saveButton:SetScript("OnClick", function()
        print(PREFIX .. ("Settings saved to profile '%s' (character %s)."):format(AHQuickShared.GetActiveProfileName(), AHQuickShared.myCharKey))
    end)
    -- A hover tooltip, not AddHelpText's permanent label line - see
    -- AHQuickPost.lua's matching saveButton for why.
    saveButton:HookScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        GameTooltip:SetText("Everything above already saves as you set it - this just confirms it in chat.", nil, nil, nil, nil, true)
        GameTooltip:Show()
    end)
    saveButton:HookScript("OnLeave", function() GameTooltip:Hide() end)

    local function RefreshAll()
        RefreshProfiles()
        keyButton:SetText(CaptureKeyLabel(GetBindingKey("AHQUICKVENDOR_TOGGLEFLAG")))
        RefreshAutoSellButton()
        RefreshAutoGreyButton()
        flaggedLabel:SetText(("Flagged items (this profile): %d"):format(CountFlagged()))
        RefreshFlaggedList()
        greyExcludedLabel:SetText(("Grey items exempted from auto-vendor (this profile): %d"):format(CountGreyExcluded()))
        RefreshGreyExcludedList()
        UpdateContentHeight()
    end
    outerPanel:SetScript("OnShow", RefreshAll)
    RefreshPanel = RefreshAll -- lets AHQuickShared.OnProfileChanged (registered at file top) refresh this panel's own controls too, from any panel/slash command that changed the profile
    UpdateContentHeight()

    if Settings and Settings.RegisterCanvasLayoutSubcategory and AHQuickPost_OptionsCategory then
        -- Nested under AH QuickPost's own category, set up by
        -- AHQuickPost.lua (which loads first per the .toc file order). Only
        -- reads that global for UI placement - no functional coupling.
        local subcategory = Settings.RegisterCanvasLayoutSubcategory(AHQuickPost_OptionsCategory, outerPanel, outerPanel.name)
        subcategory.ID = outerPanel.name
        AHQuickVendor_OptionsCategory = subcategory
    elseif Settings and Settings.RegisterCanvasLayoutCategory then
        -- Fallback if AH QuickPost's category wasn't found (e.g. load order
        -- changed) - register our own top-level category rather than
        -- losing the options panel entirely.
        local category = Settings.RegisterCanvasLayoutCategory(outerPanel, outerPanel.name)
        category.ID = outerPanel.name
        Settings.RegisterAddOnCategory(category)
        AHQuickVendor_OptionsCategory = category
    elseif InterfaceOptions_AddCategory then
        outerPanel.parent = "AH QuickPost"
        InterfaceOptions_AddCategory(outerPanel)
        AHQuickVendor_OptionsPanel = outerPanel
    end

    return outerPanel
end

BuildOptionsPanel()

function AHQuickVendor_OpenOptions()
    if Settings and Settings.OpenToCategory and AHQuickVendor_OptionsCategory then
        Settings.OpenToCategory(AHQuickVendor_OptionsCategory.ID)
    elseif InterfaceOptionsFrame_OpenToCategory and AHQuickVendor_OptionsPanel then
        InterfaceOptionsFrame_OpenToCategory(AHQuickVendor_OptionsPanel)
        InterfaceOptionsFrame_OpenToCategory(AHQuickVendor_OptionsPanel)
    else
        print(ERR .. "Couldn't open the options panel on this client.")
    end
end

-- ---------------------------------------------------------------------------
-- Slash commands
-- ---------------------------------------------------------------------------
SLASH_AHQUICKVENDOR1 = "/ahqv"
SLASH_AHQUICKVENDOR2 = "/qv"
SlashCmdList["AHQUICKVENDOR"] = function(msg)
    local cmd, rest = msg:match("^(%S*)%s*(.-)$")
    cmd = (cmd or ""):lower()

    if cmd == "sell" then
        AHQuickVendor_SellFlagged()

    elseif cmd == "clear" then
        wipe(db.flagged)
        ForceContainerRefresh()
        if AHQuickVendor_RefreshPanel then AHQuickVendor_RefreshPanel() end
        print(PREFIX .. "Cleared all vendor flags for profile '" .. AHQuickShared.GetActiveProfileName() .. "'.")

    elseif cmd == "cleargrey" then
        wipe(db.greyExcluded)
        ForceContainerRefresh()
        if AHQuickVendor_RefreshPanel then AHQuickVendor_RefreshPanel() end
        print(PREFIX .. "Cleared all grey-item exemptions for profile '" .. AHQuickShared.GetActiveProfileName() .. "'.")

    elseif cmd == "flagged" then
        print(PREFIX .. CountFlagged() .. " item(s) explicitly flagged to vendor (profile '" .. AHQuickShared.GetActiveProfileName() .. "').")
        for itemID in pairs(db.flagged) do
            print(PREFIX .. "  flagged itemID: " .. tostring(itemID))
        end
        print(PREFIX .. (db.autoFlagGrey and "Grey items auto-vendor too (ON)." or "Grey items do NOT auto-vendor (OFF)."))
        print(PREFIX .. CountGreyExcluded() .. " grey item(s) exempted from that rule.")

    elseif cmd == "debug" then
        print(PREFIX .. "Bags scanned: " .. table.concat(GetBagIndices(), ", "))
        local stacks = FindFlaggedStacks()
        print(PREFIX .. #stacks .. " flagged stack(s) found in bags right now:")
        for _, stack in ipairs(stacks) do
            print(PREFIX .. ("  bag %d slot %d - itemID %s - %s"):format(stack.bag, stack.slot, tostring(stack.itemID), stack.link or "?"))
        end

    elseif cmd == "autosell" then
        if rest == "on" then
            db.autoSell = true
            print(PREFIX .. "Auto-sell on vendor open: ON.")
        elseif rest == "off" then
            db.autoSell = false
            print(PREFIX .. "Auto-sell on vendor open: OFF.")
        else
            print(ERR .. "Usage: /qv autosell on|off")
        end

    elseif cmd == "autogrey" then
        if rest == "on" then
            db.autoFlagGrey = true
            ForceContainerRefresh()
            if AHQuickVendor_RefreshPanel then AHQuickVendor_RefreshPanel() end
            print(PREFIX .. "Auto-flag grey items: ON.")
        elseif rest == "off" then
            db.autoFlagGrey = false
            ForceContainerRefresh()
            if AHQuickVendor_RefreshPanel then AHQuickVendor_RefreshPanel() end
            print(PREFIX .. "Auto-flag grey items: OFF.")
        else
            print(ERR .. "Usage: /qv autogrey on|off")
        end

    elseif cmd == "profile" then
        local sub, subrest = rest:match("^(%S*)%s*(.-)$")
        sub = (sub or ""):lower()
        if sub == "" or sub == "list" then
            print(PREFIX .. "Current profile: " .. AHQuickShared.GetActiveProfileName() .. " (shared across AH QuickPost/QuickMail/QuickVendor)")
            print(PREFIX .. "All profiles: " .. table.concat(AHQuickShared.GetProfileNames(), ", "))
            print(PREFIX .. "Default for new characters: " .. AHQuickShared.GetDefaultProfile())
            for charKey, profileName in pairs(AHQuickShared.GetCharProfile()) do
                print(PREFIX .. ("  %s -> %s"):format(charKey, profileName))
            end
        elseif sub == "switch" or sub == "new" then
            if subrest == "" then
                print(ERR .. "Usage: /qv profile switch <name>")
            else
                AHQuickShared.SwitchProfile(subrest)
                print(PREFIX .. "Switched to profile '" .. subrest .. "'.")
            end
        elseif sub == "delete" then
            local name = AHQuickShared.GetActiveProfileName()
            local ok, err = AHQuickShared.DeleteProfile(name)
            if ok then
                print(PREFIX .. ("Deleted '%s'. This character is now on '%s'."):format(name, AHQuickShared.GetActiveProfileName()))
            else
                print(ERR .. "Couldn't delete - " .. err .. ".")
            end
        elseif sub == "default" then
            AHQuickShared.SetDefaultProfile(AHQuickShared.GetActiveProfileName())
            print(PREFIX .. "'" .. AHQuickShared.GetActiveProfileName() .. "' is now the default for new characters.")
        elseif sub == "assign" then
            local charName, profileName = subrest:match("^(%S+)%s+(%S+)$")
            if not charName then
                print(ERR .. "Usage: /qv profile assign <CharName[-Realm]> <ProfileName>")
            else
                local name, realm = charName:match("^(.-)-(.+)$")
                local charKey = (name and realm) and AHQuickShared.CharKey(name, realm) or AHQuickShared.CharKey(charName, nil)
                AHQuickShared.AssignProfileToCharacter(charKey, profileName)
                print(PREFIX .. ("Assigned %s to profile '%s'.%s"):format(charKey, profileName,
                    charKey == AHQuickShared.myCharKey and " Applied immediately." or " Takes effect next time that character logs in."))
            end
        elseif sub == "repair" then
            AHQuickShared.RepairProfiles()
        else
            print(ERR .. "Usage: /qv profile [list | switch <name> | delete | default | assign <char[-realm]> <profile> | repair]")
        end

    elseif cmd == "options" or cmd == "config" then
        AHQuickVendor_OpenOptions()

    else
        print(PREFIX .. "Commands: /qv sell | clear | cleargrey | flagged | debug | autosell on|off | autogrey on|off | profile [...] | options")
        print(PREFIX .. "Hover any item and press your flag keybind (default DELETE) to flag/unflag it to vendor.")
        print(PREFIX .. "Grey items auto-vendor by default (autogrey) - press the same keybind on one to exempt it instead.")
        print(PREFIX .. "/qv profile lets you create/switch/delete profiles and assign one to any character, even ones not logged in.")
    end
end
