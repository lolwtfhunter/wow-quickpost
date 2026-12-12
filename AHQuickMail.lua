-- AH QuickMail: flag items anywhere (out gathering, in a dungeon, etc.), then
-- at any mailbox, quickly attach all flagged items to outgoing mail and send
-- them to a remembered recipient - handy for shipping loot/reagents to a
-- bank or auction alt. Deliberately has no code dependency on AH QuickPost's
-- posting feature (and vice versa) - separate SavedVariables, separate
-- keybind, separate everything, bundled in the same addon folder only.

-- Settings convention (keep this true in every future edit): only ever
-- initialize a field with `db.x = db.x or default`, never `db.x = default`
-- or `AHQuickMailDB = {}`/`AHQuickMailCharDB = {}` outright, so a saved
-- value is never silently replaced by a reload or an addon update.
AHQuickMailDB = AHQuickMailDB or {}             -- account-wide: profiles, keybind-set flag
local rootDB = AHQuickMailDB
rootDB.profiles = rootDB.profiles or {} -- ["profile name"] = { recipient, flagged }

-- Legacy per-character flag storage, from before flags moved to living
-- per-profile below (so every character on a profile shares the exact
-- same flagged list, the same as its recipient) - read once during
-- migration in EnsureProfile, then never touched again. Left declared
-- (not removed from the .toc) only to avoid an unnecessary extra relog;
-- AHQuickMailCharDB.flagged is no longer where flags actually live.
AHQuickMailCharDB = AHQuickMailCharDB or {}
AHQuickMailCharDB.flagged = AHQuickMailCharDB.flagged or {}

-- Which profile is active (the name, the full list, the default, which
-- character is on which) is shared account-wide across AH QuickPost/
-- QuickMail/QuickVendor - see AHQuickShared.lua, loaded first. This file
-- only owns the actual *setting* (the default recipient) and the flagged-
-- item list stored per profile name above; calling AHQuickShared's
-- functions isn't a dependency on QuickPost or QuickVendor specifically -
-- it's the same neutral shared file they also call.
local function EnsureProfile(name)
    rootDB = AHQuickMailDB -- always re-fetch the live global rather than trust a reference grabbed earlier - see AHQuickShared.lua's InitializeOrRepair comment
    rootDB.profiles = rootDB.profiles or {}
    local p = rootDB.profiles[name]
    if not p then
        p = {}
        rootDB.profiles[name] = p
    end
    -- One-time migration: versions before profiles existed stored the
    -- recipient directly on rootDB. Fold it into this character's
    -- now-active profile once, so nobody's saved recipient resets.
    if p.recipient == nil then p.recipient = rootDB.recipient end
    if p.flagged == nil then
        -- One-time migration: flags used to live per-character
        -- (AHQuickMailCharDB.flagged, keyed by item ID). Seed this
        -- profile's flagged list from this character's own legacy set
        -- the first time ANY character brings this profile name here,
        -- so nothing already flagged is lost - this never re-seeds once
        -- a profile already has a (possibly empty) flagged list of its
        -- own, even across reloads/updates, matching the explicit "never
        -- auto-wipe" requirement.
        p.flagged = AHQuickMailCharDB.flagged
    end
    p.flaggedCombined = p.flaggedCombined or {}
    -- One-time migration (v2.37): before this version, "mail" was the only
    -- flag category this module's own key wrote to - there was no
    -- Mail-only/combined distinction yet, so whatever was flagged here
    -- meant what "mailauction" (the new combined category) means now. Move
    -- it over once per profile, so items already flagged before this
    -- update don't silently stop showing in AH QuickPost's Flagged for
    -- Auction window just because the category they live in was redefined
    -- out from under them.
    if not p.migratedCombinedFlagV237 then
        p.migratedCombinedFlagV237 = true
        for itemID in pairs(p.flagged) do
            p.flaggedCombined[itemID] = true
            p.flagged[itemID] = nil
        end
    end
    return p
end

-- One-time migration: before the shared profile system existed, this
-- module tracked its own independent active-profile assignment
-- (rootDB.charProfile, now unused going forward). If the now-shared
-- active profile name doesn't have a recipient here yet, but this
-- module's own previous assignment did, carry that content over once,
-- rather than silently starting blank just because the shared system
-- picked a name this module hadn't used before.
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
    rootDB = AHQuickMailDB -- re-fetch before touching rootDB directly below - EnsureProfile does its own re-fetch, but that runs after this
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

local PREFIX = "|cff33ff99AH QuickMail:|r "
local WARN = "|cffffcc00AH QuickMail:|r "
local ERR = "|cffff4444AH QuickMail:|r "

-- ---------------------------------------------------------------------------
-- Bag API shim (own copy, not shared with AHQuickPost.lua on purpose).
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

-- The container API's own itemID field is used first, but falls back to
-- deriving itemID from the slot's hyperlink if that field comes back empty -
-- hedges against this client's container-info compatibility shim not fully
-- populating itemID, which would otherwise make every bag scan come up
-- empty even though the item (and its flag) are both still there.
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

local function PickupSlot(bag, slot)
    if C_Container and C_Container.PickupContainerItem then
        C_Container.PickupContainerItem(bag, slot)
    else
        PickupContainerItem(bag, slot)
    end
end

-- Rather than guessing which bag indices exist (named constants like
-- REAGENTBAG_CONTAINER may not exist on every client flavor, and a fixed
-- NUM_BAG_SLOTS range misses the Reagent Bag and any other non-standard
-- bag type), probe every index in the known container range and keep only
-- the ones that actually report slots for this character right now. Covers
-- the backpack, every equipped bag, the Reagent Bag, and anything else
-- that shows up at one of these indices, regardless of name or expansion.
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
-- Flagging: itemID-based (not bag/slot-based), so a flag survives inventory
-- shuffling, bank deposits, and picking up more of the same item later -
-- "mail all my Linen Cloth" stays true across sessions until you toggle it
-- off again with the same key.
-- ---------------------------------------------------------------------------
-- Three ways an item can relate to mailing: flagged Mail-only (granular,
-- "mail" category, this table), flagged for the combined Mail/Auction flag
-- (the default single hotkey, "mailauction" category, below), or flagged
-- Auction-only (AH QuickPost's own "auction" category - never shows here).
-- IsFlagged is the union AH QuickMail itself cares about: anything this
-- module's own mailbox/overlay/tooltip code should treat as "mail this".
local function IsMailOnlyFlagged(itemID)
    return itemID and db.flagged[itemID] and true or false
end

local function IsCombinedFlagged(itemID)
    return itemID and db.flaggedCombined[itemID] and true or false
end

local function IsFlagged(itemID)
    return itemID and (db.flagged[itemID] or db.flaggedCombined[itemID]) and true or false
end

local function CountFlagged()
    local n = 0
    for _ in pairs(db.flagged) do n = n + 1 end
    for _ in pairs(db.flaggedCombined) do n = n + 1 end
    return n
end

-- Best-effort visual overlay on default container item buttons (and any bag
-- addon that still reuses Blizzard's container button frames/mixins). The
-- tooltip line below is the guaranteed-to-work indicator regardless of bag
-- UI - there's no universal "an item icon was drawn" event this can hook
-- for a fully custom bag addon, so this overlay is a nice-to-have on top of
-- the tooltip line, not a replacement for it.
local overlays = setmetatable({}, { __mode = "k" })

local function GetOverlay(button)
    local tex = overlays[button]
    if not tex then
        tex = button:CreateTexture(nil, "OVERLAY")
        tex:SetColorTexture(1, 0.82, 0, 1) -- small gold dot, not a full icon
        tex:SetSize(7, 7)
        tex:SetPoint("BOTTOMRIGHT", button, "BOTTOMRIGHT", -2, 2)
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
-- Many bag addons reposition/reskin Blizzard's container buttons without
-- replacing their update logic, so this mixin method (added when Blizzard
-- moved bag buttons to an OOP model) often still fires even under a
-- heavily-customized bag UI.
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
-- flagging an item here clears it from AH QuickVendor's flags, and vice
-- versa, so an item is never flagged in both at once - whichever flag was
-- set most recently wins. This is the one deliberate point of contact
-- between AH QuickMail and AH QuickVendor, both going through this
-- neutral shared file rather than calling into each other directly. Uses
-- an accessor (not `db.flagged` captured once) since which table that is
-- changes whenever the profile switches.
AHQuickShared.RegisterFlagCategory("mail", function() return db.flagged end, function(itemID, isFlaggedNow)
    ForceContainerRefresh()
    if AHQuickMail_RefreshPanel then AHQuickMail_RefreshPanel() end
    if RefreshPanel then RefreshPanel() end
end)

-- The combined Mail/Auction category - the default single flagging key
-- (see AHQuickMail_ToggleFlagHoveredKey below). Stored here (not in AH
-- QuickPost.lua) since this is the module with the long-standing default
-- keybind, but read cross-file by AH QuickPost's Flagged for Auction
-- window via AHQuickShared.IsItemFlagged("mailauction", ...)/GetFlaggedTable.
AHQuickShared.RegisterFlagCategory("mailauction", function() return db.flaggedCombined end, function(itemID, isFlaggedNow)
    ForceContainerRefresh()
    if AHQuickMail_RefreshPanel then AHQuickMail_RefreshPanel() end
    if RefreshPanel then RefreshPanel() end
    if AHQuickPost_RefreshFlaggedWindow then AHQuickPost_RefreshFlaggedWindow() end
end)

-- Tooltip annotation - works regardless of which bag addon is in use, since
-- it hangs off Blizzard's shared GameTooltip rather than any specific bag
-- frame. Uses AHQuickShared.AddBoxedTooltipLine so this reads consistently
-- with (and stands out as much as) AH QuickVendor's own "Flagged for
-- Vendor" line and AH QuickSuggest's suggestion lines.
local function OnTooltipItem(tooltip)
    local _, link = tooltip:GetItem()
    if not link then return end
    local itemID = GetItemIDFromLink(link)
    if IsCombinedFlagged(itemID) then
        AHQuickShared.AddBoxedTooltipLine(tooltip, "mail", "Interface\\Icons\\INV_Letter_15", "Flagged for Mail/Auction")
    elseif IsMailOnlyFlagged(itemID) then
        AHQuickShared.AddBoxedTooltipLine(tooltip, "mail", "Interface\\Icons\\INV_Letter_15", "Flagged for Mail Only")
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
-- Toggle flag keybind (default HOME - works anywhere, not just at a
-- mailbox, since flagging usually happens while out gathering).
-- ---------------------------------------------------------------------------
-- Shared boilerplate for both toggle keys below: resolve the hovered
-- item, or bail out with a chat warning.
local function GetHoveredItem()
    if not (GameTooltip and GameTooltip:IsShown()) then
        print(WARN .. "Hover an item first, then press this key.")
        return nil
    end
    local _, link = GameTooltip:GetItem()
    if not link then
        print(WARN .. "No item under your cursor.")
        return nil
    end
    local itemID = GetItemIDFromLink(link)
    if not itemID then
        print(ERR .. "Couldn't identify that item.")
        return nil
    end
    return itemID, link
end

-- Default/primary key (HOME) - flags for the COMBINED Mail/Auction
-- category by default, so the same flag feeds both AH QuickMail's mailbox
-- flow and AH QuickPost's Flagged for Auction window. Enabling "Granular
-- Mail/Auction Keybinds" (this module's Options panel) doesn't change
-- what THIS key does - it only reveals two additional, more specific keys.
function AHQuickMail_ToggleFlagHoveredKey()
    local itemID, link = GetHoveredItem()
    if not itemID then return end

    if IsCombinedFlagged(itemID) then
        AHQuickShared.SetItemFlag("mailauction", itemID, false)
        print(PREFIX .. ("Unflagged %s."):format(link))
    else
        AHQuickShared.SetItemFlag("mailauction", itemID, true)
        print(PREFIX .. ("Flagged %s for Mail/Auction - mail it from a mailbox with Fill Mail, or post it directly from AH QuickPost's Flagged for Auction window."):format(link))
    end
end

-- Granular-only key: flags Mail-ONLY, which does NOT show up in AH
-- QuickPost's Flagged for Auction window (unlike the combined flag above).
function AHQuickMail_ToggleMailOnlyFlagHoveredKey()
    local itemID, link = GetHoveredItem()
    if not itemID then return end

    if IsMailOnlyFlagged(itemID) then
        AHQuickShared.SetItemFlag("mail", itemID, false)
        print(PREFIX .. ("Unflagged %s."):format(link))
    else
        AHQuickShared.SetItemFlag("mail", itemID, true)
        print(PREFIX .. ("Flagged %s for Mail only - open a mailbox and use Fill Mail to attach it. Won't show in AH QuickPost's Flagged for Auction window."):format(link))
    end
end

BINDING_HEADER_AHQUICKMAIL = "AH QuickMail"
BINDING_NAME_AHQUICKMAIL_TOGGLEFLAG = "Toggle Mail/Auction Flag on Hovered Item (combined, default)"
BINDING_NAME_AHQUICKMAIL_TOGGLEFLAG_MAILONLY = "Toggle Mail-Only Flag on Hovered Item (granular)"

local bindLoader = CreateFrame("Frame")
bindLoader:RegisterEvent("PLAYER_LOGIN")
bindLoader:SetScript("OnEvent", function()
    if rootDB.defaultBindSet then return end
    rootDB.defaultBindSet = true
    if not GetBindingKey("AHQUICKMAIL_TOGGLEFLAG") then
        SetBinding("HOME", "AHQUICKMAIL_TOGGLEFLAG")
        SaveBindings(GetCurrentBindingSet())
        print(PREFIX .. "Keybind set: hover any item and press HOME to flag/unflag it for Mail/Auction. Change it anytime under Key Bindings > AH QuickMail, or this addon's Options panel.")
    end
end)

-- The granular Mail-only key isn't auto-bound at login - it only gets a
-- default binding the first time "Granular Mail/Auction Keybinds" is
-- turned on (see the options panel below), so by default there's exactly
-- one flagging hotkey, not three.
local function EnsureMailOnlyKeyBound()
    if not GetBindingKey("AHQUICKMAIL_TOGGLEFLAG_MAILONLY") then
        SetBinding("PAGEDOWN", "AHQUICKMAIL_TOGGLEFLAG_MAILONLY")
        SaveBindings(GetCurrentBindingSet())
        print(PREFIX .. "Keybind set: hover any item and press PAGEDOWN to flag/unflag it for Mail only. Change it anytime under Key Bindings > AH QuickMail.")
    end
end

AHQuickShared.OnGranularModeChanged(function(isGranular)
    if isGranular then EnsureMailOnlyKeyBound() end
    if RefreshPanel then RefreshPanel() end
    if AHQuickPost_RefreshPanel then AHQuickPost_RefreshPanel() end
end)

-- ---------------------------------------------------------------------------
-- Mailbox integration: auto-fill the default recipient (set in Options), and a "Fill Mail"
-- button that attaches flagged items (one stack per slot) starting at the
-- first empty attachment slot, stopping at the client's attachment limit.
-- Matches the lesson learned the hard way with AH posting - this all runs
-- synchronously inside the button's own OnClick, never deferred through a
-- timer, since attaching mail items is a protected action tied to a real
-- click just like posting auctions is.
-- ---------------------------------------------------------------------------
local function GetMaxAttachSlots()
    return tonumber(ATTACHMENTS_MAX_SEND) or 8
end

-- Fills the recipient box from the saved default whenever it's empty -
-- called both when the Send Mail tab opens and from Fill Mail itself, since
-- Blizzard clears the recipient box after a successful send but doesn't
-- re-fire MAIL_SHOW/OnShow for the next message to the same person.
local function AutoFillRecipient()
    if SendMailNameEditBox and db.recipient and db.recipient ~= "" and (SendMailNameEditBox:GetText() or "") == "" then
        SendMailNameEditBox:SetText(db.recipient)
    end
end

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

function AHQuickMail_FillAttachments()
    if InCombatLockdown() then
        print(ERR .. "Can't modify mail attachments while in combat.")
        return
    end
    if not (SendMailFrame and SendMailFrame:IsShown()) then
        print(ERR .. "Open the Send Mail tab at a mailbox first.")
        return
    end
    if not (GetSendMailItem and ClickSendMailItemButton) then
        print(ERR .. "This client doesn't expose the mail attachment API this needs.")
        return
    end

    AutoFillRecipient()
    local recipient = SendMailNameEditBox and SendMailNameEditBox:GetText()
    if not recipient or recipient == "" then
        print(WARN .. "Enter a recipient name first, or set a default one under this addon's Options.")
        return
    end

    local stacks = FindFlaggedStacks()
    if #stacks == 0 then
        print(WARN .. "No flagged items found in your bags.")
        return
    end

    local maxSlots = GetMaxAttachSlots()
    local slot = 1
    while slot <= maxSlots do
        local ok, name = pcall(GetSendMailItem, slot)
        if not (ok and name) then break end
        slot = slot + 1
    end

    local attached = 0
    for _, stack in ipairs(stacks) do
        if slot > maxSlots then break end
        ClearCursor()
        PickupSlot(stack.bag, stack.slot)
        if CursorHasItem() then
            ClickSendMailItemButton(slot)
            attached = attached + 1
            slot = slot + 1
        else
            ClearCursor()
        end
    end

    local remaining = #stacks - attached
    if remaining > 0 then
        print(PREFIX .. ("Attached %d item(s) - %d more don't fit in this message. Send this one, open a new message to %s, and press Fill Mail again."):format(attached, remaining, recipient))
    else
        print(PREFIX .. ("Attached %d item(s) to mail for %s."):format(attached, recipient))
    end
end

local mailPanel

local function CreateMailPanel()
    if mailPanel then return mailPanel end
    if not SendMailFrame then return nil end

    local panel = CreateFrame("Frame", "AHQuickMailPanel", SendMailFrame, BackdropTemplateMixin and "BackdropTemplate" or nil)
    panel:SetSize(180, 100)
    panel:SetPoint("TOPLEFT", SendMailFrame, "TOPRIGHT", 4, 0)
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
    title:SetText("AH QuickMail")

    local countText = panel:CreateFontString(nil, "ARTWORK", "GameFontHighlightSmall")
    countText:SetPoint("TOPLEFT", title, "BOTTOMLEFT", 0, -10)
    countText:SetWidth(156)
    countText:SetJustifyH("LEFT")
    panel.countText = countText

    local fillButton = CreateFrame("Button", nil, panel, "UIPanelButtonTemplate")
    fillButton:SetSize(156, 24)
    fillButton:SetPoint("TOPLEFT", countText, "BOTTOMLEFT", 0, -12)
    fillButton:SetText("Fill Mail")
    fillButton:SetScript("OnClick", function()
        AHQuickMail_FillAttachments()
        AHQuickMail_RefreshPanel()
    end)

    mailPanel = panel
    return panel
end

function AHQuickMail_RefreshPanel()
    local panel = mailPanel
    if not panel then return end
    panel.countText:SetText(("Flagged items: %d"):format(CountFlagged()))
end

local function OnSendMailShown()
    local panel = CreateMailPanel()
    if panel then
        panel:Show()
        AHQuickMail_RefreshPanel()
    end
    AutoFillRecipient()
end

local mailWatcher = CreateFrame("Frame")
mailWatcher:RegisterEvent("MAIL_SHOW")
mailWatcher:RegisterEvent("MAIL_CLOSED")
mailWatcher:SetScript("OnEvent", function(self, event)
    if event == "MAIL_SHOW" then
        OnSendMailShown()
    elseif event == "MAIL_CLOSED" then
        if mailPanel then mailPanel:Hide() end
    end
end)

if SendMailFrame then
    SendMailFrame:HookScript("OnShow", OnSendMailShown)
end

-- ---------------------------------------------------------------------------
-- Options panel (registered as its own Settings category, same pattern as
-- AH QuickPost's, but entirely separate code/state).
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
    -- dependency: AHQuickMail still never calls into AHQuickPost.lua.
    outerPanel.name = "Mail"
    -- Everything below parents to `panel`, which this shadows to mean the
    -- scrollable content frame, not outerPanel itself - see
    -- AHQuickShared.CreateScrollableContent's comment for why.
    local panel, SetContentHeight, bottomBar = AHQuickShared.CreateScrollableContent(outerPanel)
    -- Forward-declared: assigned (not `local function`) further down, but
    -- RefreshGranularSection above that point needs to call it too, when
    -- the granular rows show/hide.
    local UpdateContentHeight

    local title = panel:CreateFontString(nil, "ARTWORK", "GameFontNormalLarge")
    title:SetPoint("TOPLEFT", 16, -16)
    title:SetText("AH QuickMail")

    local subtitle = panel:CreateFontString(nil, "ARTWORK", "GameFontHighlightSmall")
    subtitle:SetPoint("TOPLEFT", title, "BOTTOMLEFT", 0, -8)
    subtitle:SetWidth(520)
    subtitle:SetJustifyH("LEFT")
    subtitle:SetText("Hover any item, anywhere, and press the key below to flag or unflag it for Mail/Auction. At a mailbox, open the Send Mail tab and use the Fill Mail panel to attach all flagged items to your default recipient; at the Auction House, flagged items also show up in AH QuickPost's Flagged for Auction window.")

    -- Profiles: shared dropdown/buttons, same profile selectable from AH
    -- QuickPost's and AH QuickVendor's panels too - see AHQuickShared.lua.
    local profileListText, RefreshProfiles = AHQuickShared.BuildProfileSection(panel, subtitle,
        "AHQuickMailProfileDropdown", "AHQUICKMAIL", "AH QuickMail",
        "The default recipient below belongs to it.")

    local profileSep = AddSeparator(panel, profileListText)

    local keyLabel = panel:CreateFontString(nil, "ARTWORK", "GameFontNormal")
    keyLabel:SetPoint("TOPLEFT", profileSep, "BOTTOMLEFT", 0, -16)
    keyLabel:SetText("Mail/Auction flag key (default):")

    local keyButton = CreateFrame("Button", nil, panel, "UIPanelButtonTemplate")
    keyButton:SetSize(160, 24)
    keyButton:SetPoint("LEFT", keyLabel, "RIGHT", 12, 0)
    keyButton:SetText(CaptureKeyLabel(GetBindingKey("AHQUICKMAIL_TOGGLEFLAG")))

    local captureFrame = CreateFrame("Frame", nil, panel)
    captureFrame:Hide()
    captureFrame:EnableKeyboard(true)
    captureFrame:EnableMouse(true)
    captureFrame:SetPropagateKeyboardInput(false)

    local function StopCapture()
        captureFrame:Hide()
        keyButton:SetText(CaptureKeyLabel(GetBindingKey("AHQUICKMAIL_TOGGLEFLAG")))
    end

    local function ApplyKey(key)
        local existing = GetBindingKey("AHQUICKMAIL_TOGGLEFLAG")
        if existing then
            SetBinding(existing, nil)
        end
        SetBinding(key, "AHQUICKMAIL_TOGGLEFLAG")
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
        local existing = GetBindingKey("AHQUICKMAIL_TOGGLEFLAG")
        if existing then
            SetBinding(existing, nil)
            SaveBindings(GetCurrentBindingSet())
        end
        StopCapture()
    end)

    local keyHelp = panel:CreateFontString(nil, "ARTWORK", "GameFontDisableSmall")
    keyHelp:SetPoint("TOPLEFT", keyLabel, "BOTTOMLEFT", 0, -4)
    keyHelp:SetWidth(520)
    keyHelp:SetJustifyH("LEFT")
    keyHelp:SetText("Works anywhere, not just at a mailbox. Flags the item for BOTH mailing (Fill Mail below) AND AH QuickPost's Flagged for Auction window - this is the key most people want.")

    -- Granular mode: off by default (a single combined flagging key).
    -- Turning it on reveals a separate Mail-only key below (an Auction-only
    -- key lives in AH QuickPost's own panel, since that's the module that
    -- owns it) - the combined key above keeps working exactly the same
    -- either way.
    local granularButton = CreateFrame("Button", nil, panel, "UIPanelButtonTemplate")
    granularButton:SetSize(220, 24)
    granularButton:SetPoint("TOPLEFT", keyHelp, "BOTTOMLEFT", 0, -12)

    local granularHelp = panel:CreateFontString(nil, "ARTWORK", "GameFontDisableSmall")
    granularHelp:SetPoint("TOPLEFT", granularButton, "BOTTOMLEFT", 0, -4)
    granularHelp:SetWidth(520)
    granularHelp:SetJustifyH("LEFT")
    granularHelp:SetText("When on, lets you bind separate keys for Mail-only and Auction-only flags, for finer control than the single combined key above.")

    local mailOnlyKeyLabel = panel:CreateFontString(nil, "ARTWORK", "GameFontNormal")
    mailOnlyKeyLabel:SetPoint("TOPLEFT", granularHelp, "BOTTOMLEFT", 0, -16)
    mailOnlyKeyLabel:SetText("Mail-only flag key (granular):")

    local mailOnlyKeyButton = CreateFrame("Button", nil, panel, "UIPanelButtonTemplate")
    mailOnlyKeyButton:SetSize(160, 24)
    mailOnlyKeyButton:SetPoint("LEFT", mailOnlyKeyLabel, "RIGHT", 12, 0)
    mailOnlyKeyButton:SetText(CaptureKeyLabel(GetBindingKey("AHQUICKMAIL_TOGGLEFLAG_MAILONLY")))

    local mailOnlyCaptureFrame = CreateFrame("Frame", nil, panel)
    mailOnlyCaptureFrame:Hide()
    mailOnlyCaptureFrame:EnableKeyboard(true)
    mailOnlyCaptureFrame:EnableMouse(true)
    mailOnlyCaptureFrame:SetPropagateKeyboardInput(false)

    local function StopMailOnlyCapture()
        mailOnlyCaptureFrame:Hide()
        mailOnlyKeyButton:SetText(CaptureKeyLabel(GetBindingKey("AHQUICKMAIL_TOGGLEFLAG_MAILONLY")))
    end

    local function ApplyMailOnlyKey(key)
        local existing = GetBindingKey("AHQUICKMAIL_TOGGLEFLAG_MAILONLY")
        if existing then
            SetBinding(existing, nil)
        end
        SetBinding(key, "AHQUICKMAIL_TOGGLEFLAG_MAILONLY")
        SaveBindings(GetCurrentBindingSet())
        StopMailOnlyCapture()
    end

    mailOnlyKeyButton:SetScript("OnClick", function()
        mailOnlyKeyButton:SetText("Press a key...")
        mailOnlyCaptureFrame:Show()
    end)

    mailOnlyCaptureFrame:SetScript("OnKeyDown", function(self, key)
        if key == "ESCAPE" then
            StopMailOnlyCapture()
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
        ApplyMailOnlyKey(prefix .. key)
    end)

    mailOnlyCaptureFrame:SetScript("OnMouseDown", function(self, button)
        local prefix = ""
        if IsControlKeyDown() then prefix = prefix .. "CTRL-" end
        if IsAltKeyDown() then prefix = prefix .. "ALT-" end
        if IsShiftKeyDown() then prefix = prefix .. "SHIFT-" end
        ApplyMailOnlyKey(prefix .. button)
    end)

    local mailOnlyClearButton = CreateFrame("Button", nil, panel, "UIPanelButtonTemplate")
    mailOnlyClearButton:SetSize(70, 24)
    mailOnlyClearButton:SetPoint("LEFT", mailOnlyKeyButton, "RIGHT", 8, 0)
    mailOnlyClearButton:SetText("Clear")
    mailOnlyClearButton:SetScript("OnClick", function()
        local existing = GetBindingKey("AHQUICKMAIL_TOGGLEFLAG_MAILONLY")
        if existing then
            SetBinding(existing, nil)
            SaveBindings(GetCurrentBindingSet())
        end
        StopMailOnlyCapture()
    end)

    local mailOnlyKeyHelp = panel:CreateFontString(nil, "ARTWORK", "GameFontDisableSmall")
    mailOnlyKeyHelp:SetPoint("TOPLEFT", mailOnlyKeyLabel, "BOTTOMLEFT", 0, -4)
    mailOnlyKeyHelp:SetWidth(520)
    mailOnlyKeyHelp:SetJustifyH("LEFT")
    mailOnlyKeyHelp:SetText("Flags for mailing only - won't appear in AH QuickPost's Flagged for Auction window. The matching Auction-only key lives in AH QuickPost's own Options panel.")

    -- Invisible anchor, repositioned (not the granular rows' own anchors)
    -- so keySep always ends up right after whichever of keyHelp/granular-
    -- Help/mailOnlyKeyHelp is currently the last visible row, without the
    -- granular rows needing to know about keySep themselves.
    local keySectionEnd = CreateFrame("Frame", nil, panel)
    keySectionEnd:SetSize(1, 1)

    local keySep = AddSeparator(panel, keySectionEnd, 0)

    local function RefreshGranularSection()
        local on = AHQuickShared.IsGranularMailAuction()
        mailOnlyKeyLabel:SetShown(on)
        mailOnlyKeyButton:SetShown(on)
        mailOnlyClearButton:SetShown(on)
        mailOnlyKeyHelp:SetShown(on)
        if on then
            mailOnlyKeyButton:SetText(CaptureKeyLabel(GetBindingKey("AHQUICKMAIL_TOGGLEFLAG_MAILONLY")))
        end
        granularButton:SetText(on and "Granular Keybinds: ON" or "Granular Keybinds: OFF")
        keySectionEnd:ClearAllPoints()
        if on then
            keySectionEnd:SetPoint("TOPLEFT", mailOnlyKeyHelp, "BOTTOMLEFT", 0, 0)
        else
            keySectionEnd:SetPoint("TOPLEFT", granularHelp, "BOTTOMLEFT", 0, 0)
        end
        if UpdateContentHeight then UpdateContentHeight() end
    end

    granularButton:SetScript("OnClick", function()
        AHQuickShared.SetGranularMailAuction(not AHQuickShared.IsGranularMailAuction())
        RefreshGranularSection()
    end)

    -- Default recipient
    local recipientLabel = panel:CreateFontString(nil, "ARTWORK", "GameFontNormal")
    recipientLabel:SetPoint("TOPLEFT", keySep, "BOTTOMLEFT", 0, -16)
    recipientLabel:SetText("Default recipient:")

    -- Same name autocomplete/validation as Blizzard's own Send Mail
    -- recipient box, via the shared AutoCompleteEditBoxTemplate - wrapped in
    -- pcall since that template may not exist on every client flavor, in
    -- which case this just falls back to a plain text box.
    local recipientBox
    local okTemplate = pcall(function()
        recipientBox = CreateFrame("EditBox", nil, panel, "InputBoxTemplate, AutoCompleteEditBoxTemplate")
    end)
    if not okTemplate or not recipientBox then
        recipientBox = CreateFrame("EditBox", nil, panel, "InputBoxTemplate")
    end
    recipientBox:SetSize(160, 24)
    recipientBox:SetPoint("LEFT", recipientLabel, "RIGHT", 16, 0)
    recipientBox:SetAutoFocus(false)
    recipientBox:SetText(db.recipient or "")
    if recipientBox.SetAutoCompleteSource and GetAutoCompleteResults then
        pcall(recipientBox.SetAutoCompleteSource, recipientBox, GetAutoCompleteResults, {
            include = { "friend", "guild", "account characters" },
        })
    end
    -- HookScript, not SetScript: AutoCompleteEditBoxTemplate may define its
    -- own OnEnterPressed/OnEditFocusLost (e.g. to commit a clicked
    -- suggestion) - SetScript would silently replace that handler instead
    -- of running alongside it, which could leave a selection uncommitted
    -- and explain the default recipient not sticking after a reload.
    -- Guarded against committing blank, same as the Save button below and
    -- as undercutBox's own n>0 guard in AHQuickPost.lua: without this, any
    -- momentary empty text here - a stray focus-loss, AutoCompleteEditBox-
    -- Template's own internal SetText("") calls, anything - silently wipes
    -- a previously-set recipient for every character sharing this profile.
    -- This was the actual cause of the recipient (and only the recipient -
    -- undercutBox was already guarded) resetting to blank after saving.
    recipientBox:HookScript("OnEnterPressed", function(self)
        local text = self:GetText()
        if text ~= "" then
            db.recipient = text
        end
        self:ClearFocus()
    end)
    recipientBox:HookScript("OnEditFocusLost", function(self)
        local text = self:GetText()
        if text ~= "" then
            db.recipient = text
        end
    end)
    -- Also commit on every keystroke (not just Enter/tab-away/Save): if
    -- the user types a new recipient and then switches characters
    -- (closing the panel, or a full relog) without ever triggering those
    -- events, nothing had actually been written to db yet, so what got
    -- saved - and what every other character on this profile saw - was
    -- silently the OLD recipient.
    recipientBox:HookScript("OnTextChanged", function(self)
        local text = self:GetText()
        if text ~= "" then
            db.recipient = text
        end
    end)

    local recipientHelp = panel:CreateFontString(nil, "ARTWORK", "GameFontDisableSmall")
    recipientHelp:SetPoint("TOPLEFT", recipientLabel, "BOTTOMLEFT", 0, -4)
    recipientHelp:SetWidth(520)
    recipientHelp:SetJustifyH("LEFT")
    recipientHelp:SetText("Supports the same name autocomplete as the Send Mail recipient box. Auto-filled into that box whenever it's empty - type over it at the mailbox for a one-off recipient without changing this default.")

    local recipientSep = AddSeparator(panel, recipientHelp)

    local flaggedLabel = panel:CreateFontString(nil, "ARTWORK", "GameFontNormal")
    flaggedLabel:SetPoint("TOPLEFT", recipientSep, "BOTTOMLEFT", 0, -16)
    flaggedLabel:SetText(("Flagged items (this profile): %d"):format(CountFlagged())) -- set now, not just on OnShow, so its height is correct from the first layout pass

    local clearAllButton = CreateFrame("Button", nil, panel, "UIPanelButtonTemplate")
    clearAllButton:SetSize(120, 24)
    clearAllButton:SetPoint("LEFT", flaggedLabel, "RIGHT", 12, 0)
    clearAllButton:SetText("Clear All Flags")

    local RefreshFlaggedList -- assigned just below; referenced by the confirm dialog

    StaticPopupDialogs["AHQUICKMAIL_CLEAR_FLAGS"] = {
        text = "Clear all %d flagged mail item(s) for profile '%s'? This affects every character on that profile.",
        button1 = "Clear",
        button2 = "Cancel",
        OnAccept = function()
            wipe(db.flagged)
            wipe(db.flaggedCombined)
            ForceContainerRefresh()
            flaggedLabel:SetText(("Flagged items (this profile): %d"):format(CountFlagged()))
            if AHQuickMail_RefreshPanel then AHQuickMail_RefreshPanel() end
            if RefreshFlaggedList then RefreshFlaggedList() end
            print(PREFIX .. "Cleared all mail flags (mail-only and combined) for this profile.")
        end,
        timeout = 0, whileDead = true, hideOnEscape = true, preferredIndex = 3,
    }
    clearAllButton:SetScript("OnClick", function()
        StaticPopup_Show("AHQUICKMAIL_CLEAR_FLAGS", CountFlagged(), AHQuickShared.GetActiveProfileName())
    end)

    -- Anchored to the label (for correct X), with extra gap to clear the
    -- button beside it, which is taller than the label's own text line.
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
    local CONTENT_HEIGHT = 620 -- tall enough for the granular keybind rows too, when shown
    UpdateContentHeight = function()
        SetContentHeight(CONTENT_HEIGHT)
    end

    local flaggedListBottom
    flaggedListBottom, RefreshFlaggedList = AHQuickShared.BuildFlaggedItemsSection(panel, flaggedHelp, {
        displayName = "AH QuickMail",
        getFlagged = function() return db.flagged end,
        setFlag = function(itemID, value) AHQuickShared.SetItemFlag("mail", itemID, value) end,
        afterChange = function()
            ForceContainerRefresh()
            flaggedLabel:SetText(("Flagged items (this profile): %d"):format(CountFlagged()))
            if AHQuickMail_RefreshPanel then AHQuickMail_RefreshPanel() end
            UpdateContentHeight()
        end,
    })

    -- Save Settings: the recipient already saves the instant you type,
    -- press Enter, or tab away - this button is mostly a visible
    -- confirmation that it's saved to this character's current profile.
    -- Parented to bottomBar (fixed to the bottom of outerPanel, outside
    -- the scroll frame), not panel, so it stays in view instead of
    -- scrolling away below a long flagged-items list.
    local saveButton = CreateFrame("Button", nil, bottomBar, "UIPanelButtonTemplate")
    saveButton:SetSize(140, 26)
    saveButton:SetPoint("BOTTOMRIGHT", bottomBar, "BOTTOMRIGHT", -8, 5)
    saveButton:SetText("Save Settings")
    saveButton:SetScript("OnClick", function()
        local text = recipientBox:GetText()
        if text and text ~= "" then
            db.recipient = text
        end
        print(PREFIX .. ("Settings saved to profile '%s' (character %s)."):format(AHQuickShared.GetActiveProfileName(), AHQuickShared.myCharKey))
    end)
    -- A hover tooltip, not AddHelpText's permanent label line - see
    -- AHQuickPost.lua's matching saveButton for why.
    saveButton:HookScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        GameTooltip:SetText("Everything above already saves as you set it - this just makes sure anything still being typed is committed too, and confirms it in chat.", nil, nil, nil, nil, true)
        GameTooltip:Show()
    end)
    saveButton:HookScript("OnLeave", function() GameTooltip:Hide() end)

    local function RefreshAll()
        RefreshProfiles()
        keyButton:SetText(CaptureKeyLabel(GetBindingKey("AHQUICKMAIL_TOGGLEFLAG")))
        RefreshGranularSection()
        recipientBox:SetText(db.recipient or "")
        flaggedLabel:SetText(("Flagged items (this profile): %d"):format(CountFlagged()))
        RefreshFlaggedList()
        UpdateContentHeight()
    end
    outerPanel:SetScript("OnShow", RefreshAll)
    RefreshPanel = RefreshAll -- lets AHQuickShared.OnProfileChanged (registered at file top) refresh this panel's own controls too, from any panel/slash command that changed the profile
    RefreshGranularSection()
    UpdateContentHeight()

    if Settings and Settings.RegisterCanvasLayoutSubcategory and AHQuickPost_OptionsCategory then
        -- Nested under AH QuickPost's own category, set up by
        -- AHQuickPost.lua (which loads first per the .toc file order). Only
        -- reads that global for UI placement - no functional coupling.
        local subcategory = Settings.RegisterCanvasLayoutSubcategory(AHQuickPost_OptionsCategory, outerPanel, outerPanel.name)
        subcategory.ID = outerPanel.name
        AHQuickMail_OptionsCategory = subcategory
    elseif Settings and Settings.RegisterCanvasLayoutCategory then
        -- Fallback if AH QuickPost's category wasn't found (e.g. load order
        -- changed) - register our own top-level category rather than
        -- losing the options panel entirely.
        local category = Settings.RegisterCanvasLayoutCategory(outerPanel, outerPanel.name)
        category.ID = outerPanel.name
        Settings.RegisterAddOnCategory(category)
        AHQuickMail_OptionsCategory = category
    elseif InterfaceOptions_AddCategory then
        outerPanel.parent = "AH QuickPost"
        InterfaceOptions_AddCategory(outerPanel)
        AHQuickMail_OptionsPanel = outerPanel
    end

    return outerPanel
end

BuildOptionsPanel()

function AHQuickMail_OpenOptions()
    if Settings and Settings.OpenToCategory and AHQuickMail_OptionsCategory then
        Settings.OpenToCategory(AHQuickMail_OptionsCategory.ID)
    elseif InterfaceOptionsFrame_OpenToCategory and AHQuickMail_OptionsPanel then
        InterfaceOptionsFrame_OpenToCategory(AHQuickMail_OptionsPanel)
        InterfaceOptionsFrame_OpenToCategory(AHQuickMail_OptionsPanel)
    else
        print(ERR .. "Couldn't open the options panel on this client.")
    end
end

-- ---------------------------------------------------------------------------
-- Slash commands
-- ---------------------------------------------------------------------------
SLASH_AHQUICKMAIL1 = "/ahqm"
SLASH_AHQUICKMAIL2 = "/qm"
SlashCmdList["AHQUICKMAIL"] = function(msg)
    local cmd = (msg or ""):match("^(%S*)"):lower()

    if cmd == "fill" then
        AHQuickMail_FillAttachments()

    elseif cmd == "clear" then
        wipe(db.flagged)
        wipe(db.flaggedCombined)
        ForceContainerRefresh()
        if AHQuickMail_RefreshPanel then AHQuickMail_RefreshPanel() end
        print(PREFIX .. "Cleared all mail flags (mail-only and combined) for profile '" .. AHQuickShared.GetActiveProfileName() .. "'.")

    elseif cmd == "flagged" then
        print(PREFIX .. CountFlagged() .. " item(s) flagged for mailing (profile '" .. AHQuickShared.GetActiveProfileName() .. "').")
        for itemID in pairs(db.flagged) do
            print(PREFIX .. "  flagged itemID (mail-only): " .. tostring(itemID))
        end
        for itemID in pairs(db.flaggedCombined) do
            print(PREFIX .. "  flagged itemID (combined Mail/Auction): " .. tostring(itemID))
        end

    elseif cmd == "granular" then
        local sub = (msg or ""):match("^%S*%s*(%S*)"):lower()
        if sub == "on" then
            AHQuickShared.SetGranularMailAuction(true)
            print(PREFIX .. "Granular Mail/Auction keybinds enabled.")
        elseif sub == "off" then
            AHQuickShared.SetGranularMailAuction(false)
            print(PREFIX .. "Granular Mail/Auction keybinds disabled.")
        else
            print(PREFIX .. "Granular Mail/Auction keybinds: " .. (AHQuickShared.IsGranularMailAuction() and "ON" or "OFF") .. " (/qm granular on|off to change)")
        end

    elseif cmd == "debug" then
        print(PREFIX .. "Bags scanned: " .. table.concat(GetBagIndices(), ", "))
        local stacks = FindFlaggedStacks()
        print(PREFIX .. #stacks .. " flagged stack(s) found in bags right now:")
        for _, stack in ipairs(stacks) do
            print(PREFIX .. ("  bag %d slot %d - itemID %s - %s"):format(stack.bag, stack.slot, tostring(stack.itemID), stack.link or "?"))
        end

    elseif cmd == "profile" then
        local rest = (msg or ""):match("^%S*%s*(.-)$") or ""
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
                print(ERR .. "Usage: /qm profile switch <name>")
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
                print(ERR .. "Usage: /qm profile assign <CharName[-Realm]> <ProfileName>")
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
            print(ERR .. "Usage: /qm profile [list | switch <name> | delete | default | assign <char[-realm]> <profile> | repair]")
        end

    elseif cmd == "options" or cmd == "config" then
        AHQuickMail_OpenOptions()

    else
        print(PREFIX .. "Commands: /qm fill | clear | flagged | granular [on|off] | debug | profile [...] | options")
        print(PREFIX .. "Hover any item and press your flag keybind (default HOME) to flag it for Mail/Auction - mail it here, or post it from AH QuickPost's Flagged for Auction window. /qm granular on reveals separate Mail-only/Auction-only keys.")
        print(PREFIX .. "/qm profile lets you create/switch/delete profiles and assign one to any character, even ones not logged in.")
    end
end
