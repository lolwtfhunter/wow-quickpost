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
AHQuickMailDB = AHQuickMailDB or {}             -- account-wide: remembered recipient, keybind-set flag
local db = AHQuickMailDB

AHQuickMailCharDB = AHQuickMailCharDB or {}      -- per-character: which item IDs are flagged to mail
AHQuickMailCharDB.flagged = AHQuickMailCharDB.flagged or {}
local flagged = AHQuickMailCharDB.flagged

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
local function IsFlagged(itemID)
    return itemID and flagged[itemID]
end

local function CountFlagged()
    local n = 0
    for _ in pairs(flagged) do n = n + 1 end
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

-- Tooltip annotation - works regardless of which bag addon is in use, since
-- it hangs off Blizzard's shared GameTooltip rather than any specific bag
-- frame.
local function OnTooltipItem(tooltip)
    local _, link = tooltip:GetItem()
    if not link then return end
    local itemID = GetItemIDFromLink(link)
    if IsFlagged(itemID) then
        tooltip:AddLine("|cffffd200Flagged for Mail|r")
        tooltip:Show()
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
function AHQuickMail_ToggleFlagHoveredKey()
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

    if flagged[itemID] then
        flagged[itemID] = nil
        print(PREFIX .. ("Unflagged %s."):format(link))
    else
        flagged[itemID] = true
        print(PREFIX .. ("Flagged %s - open a mailbox and use Fill Mail to attach it."):format(link))
    end

    ForceContainerRefresh()
    if AHQuickMail_RefreshPanel then AHQuickMail_RefreshPanel() end
end

BINDING_HEADER_AHQUICKMAIL = "AH QuickMail"
BINDING_NAME_AHQUICKMAIL_TOGGLEFLAG = "Toggle Mail Flag on Hovered Item"

local bindLoader = CreateFrame("Frame")
bindLoader:RegisterEvent("PLAYER_LOGIN")
bindLoader:SetScript("OnEvent", function()
    if db.defaultBindSet then return end
    db.defaultBindSet = true
    if not GetBindingKey("AHQUICKMAIL_TOGGLEFLAG") then
        SetBinding("HOME", "AHQUICKMAIL_TOGGLEFLAG")
        SaveBindings(GetCurrentBindingSet())
        print(PREFIX .. "Keybind set: hover any item and press HOME to flag/unflag it for mailing. Change it anytime under Key Bindings > AH QuickMail, or this addon's Options panel.")
    end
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

local function BuildOptionsPanel()
    local panel = CreateFrame("Frame")
    -- Shows as a sub-entry under the "AH QuickPost" addon category (see the
    -- registration block below) rather than its own separate addon in the
    -- Options list - this is purely a UI grouping choice, not a code
    -- dependency: AHQuickMail still never calls into AHQuickPost.lua.
    panel.name = "Mail"

    local title = panel:CreateFontString(nil, "ARTWORK", "GameFontNormalLarge")
    title:SetPoint("TOPLEFT", 16, -16)
    title:SetText("AH QuickMail")

    local subtitle = panel:CreateFontString(nil, "ARTWORK", "GameFontHighlightSmall")
    subtitle:SetPoint("TOPLEFT", title, "BOTTOMLEFT", 0, -8)
    subtitle:SetWidth(520)
    subtitle:SetJustifyH("LEFT")
    subtitle:SetText("Hover any item, anywhere, and press the key below to flag or unflag it for mailing. At a mailbox, open the Send Mail tab and use the Fill Mail panel to attach all flagged items to your default recipient.")

    local keyLabel = panel:CreateFontString(nil, "ARTWORK", "GameFontNormal")
    keyLabel:SetPoint("TOPLEFT", subtitle, "BOTTOMLEFT", 0, -24)
    keyLabel:SetText("Flag key:")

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
    keyHelp:SetText("Works anywhere, not just at a mailbox - flag items as you loot or gather them.")

    -- Default recipient
    local recipientLabel = panel:CreateFontString(nil, "ARTWORK", "GameFontNormal")
    recipientLabel:SetPoint("TOPLEFT", keyHelp, "BOTTOMLEFT", 0, -28)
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
    recipientBox:HookScript("OnEnterPressed", function(self)
        db.recipient = self:GetText()
        self:ClearFocus()
    end)
    recipientBox:HookScript("OnEditFocusLost", function(self)
        db.recipient = self:GetText()
    end)

    local recipientHelp = panel:CreateFontString(nil, "ARTWORK", "GameFontDisableSmall")
    recipientHelp:SetPoint("TOPLEFT", recipientLabel, "BOTTOMLEFT", 0, -4)
    recipientHelp:SetWidth(520)
    recipientHelp:SetJustifyH("LEFT")
    recipientHelp:SetText("Supports the same name autocomplete as the Send Mail recipient box. Auto-filled into that box whenever it's empty - type over it at the mailbox for a one-off recipient without changing this default.")

    local flaggedLabel = panel:CreateFontString(nil, "ARTWORK", "GameFontNormal")
    flaggedLabel:SetPoint("TOPLEFT", recipientHelp, "BOTTOMLEFT", 0, -28)
    flaggedLabel:SetText(("Flagged items: %d"):format(CountFlagged())) -- set now, not just on OnShow, so its height is correct from the first layout pass

    local clearAllButton = CreateFrame("Button", nil, panel, "UIPanelButtonTemplate")
    clearAllButton:SetSize(120, 24)
    clearAllButton:SetPoint("LEFT", flaggedLabel, "RIGHT", 12, 0)
    clearAllButton:SetText("Clear All Flags")
    clearAllButton:SetScript("OnClick", function()
        wipe(flagged)
        ForceContainerRefresh()
        flaggedLabel:SetText(("Flagged items: %d"):format(CountFlagged()))
        if AHQuickMail_RefreshPanel then AHQuickMail_RefreshPanel() end
    end)

    -- Anchored to the label (for correct X), with extra gap to clear the
    -- button beside it, which is taller than the label's own text line.
    local flaggedHelp = panel:CreateFontString(nil, "ARTWORK", "GameFontDisableSmall")
    flaggedHelp:SetPoint("TOPLEFT", flaggedLabel, "BOTTOMLEFT", 0, -10)
    flaggedHelp:SetWidth(520)
    flaggedHelp:SetJustifyH("LEFT")
    flaggedHelp:SetText("Flags are per-character (based on what's in this character's bags) and persist across sessions until you unflag them.")

    panel:SetScript("OnShow", function()
        keyButton:SetText(CaptureKeyLabel(GetBindingKey("AHQUICKMAIL_TOGGLEFLAG")))
        recipientBox:SetText(db.recipient or "")
        flaggedLabel:SetText(("Flagged items: %d"):format(CountFlagged()))
    end)

    if Settings and Settings.RegisterCanvasLayoutSubcategory and AHQuickPost_OptionsCategory then
        -- Nested under AH QuickPost's own category, set up by
        -- AHQuickPost.lua (which loads first per the .toc file order). Only
        -- reads that global for UI placement - no functional coupling.
        local subcategory = Settings.RegisterCanvasLayoutSubcategory(AHQuickPost_OptionsCategory, panel, panel.name)
        subcategory.ID = panel.name
        AHQuickMail_OptionsCategory = subcategory
    elseif Settings and Settings.RegisterCanvasLayoutCategory then
        -- Fallback if AH QuickPost's category wasn't found (e.g. load order
        -- changed) - register our own top-level category rather than
        -- losing the options panel entirely.
        local category = Settings.RegisterCanvasLayoutCategory(panel, panel.name)
        category.ID = panel.name
        Settings.RegisterAddOnCategory(category)
        AHQuickMail_OptionsCategory = category
    elseif InterfaceOptions_AddCategory then
        panel.parent = "AH QuickPost"
        InterfaceOptions_AddCategory(panel)
        AHQuickMail_OptionsPanel = panel
    end

    return panel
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
        wipe(flagged)
        ForceContainerRefresh()
        if AHQuickMail_RefreshPanel then AHQuickMail_RefreshPanel() end
        print(PREFIX .. "Cleared all mail flags.")

    elseif cmd == "flagged" then
        print(PREFIX .. CountFlagged() .. " item(s) flagged for mailing.")
        for itemID in pairs(flagged) do
            print(PREFIX .. "  flagged itemID: " .. tostring(itemID))
        end

    elseif cmd == "debug" then
        print(PREFIX .. "Bags scanned: " .. table.concat(GetBagIndices(), ", "))
        local stacks = FindFlaggedStacks()
        print(PREFIX .. #stacks .. " flagged stack(s) found in bags right now:")
        for _, stack in ipairs(stacks) do
            print(PREFIX .. ("  bag %d slot %d - itemID %s - %s"):format(stack.bag, stack.slot, tostring(stack.itemID), stack.link or "?"))
        end

    elseif cmd == "options" or cmd == "config" then
        AHQuickMail_OpenOptions()

    else
        print(PREFIX .. "Commands: /qm fill | clear | flagged | debug | options")
        print(PREFIX .. "Hover any item and press your flag keybind (default HOME) to flag/unflag it for mailing.")
    end
end
