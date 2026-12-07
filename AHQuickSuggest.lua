-- AH QuickSuggest: a lightweight, tooltip-only heads-up that an item sitting
-- in your own bags probably isn't worth keeping - soulbound junk that should
-- go to a vendor, or sellable junk that's worth more at the Auction House
-- than at a vendor. Two independent suggestion paths, both gated on "not
-- already flagged for mail/vendor":
--   - Equippable gear: compared against what you have equipped (item level
--     + stat-weighted heuristic) - only suggested if it's not a useful
--     upgrade.
--   - Everything else (trade goods, consumables, junk, tabards, etc.): no
--     "upgrade" concept applies, so any sellable item not already flagged
--     gets the nudge, quest items excluded.
-- Purely informational: it never flags or sells anything itself - you still
-- use AH QuickMail/QuickVendor's own flag keys (or AH QuickPost's post key)
-- to actually act on it. Deliberately has no code dependency on the other
-- three modules' own logic - separate SavedVariables, no keybind of its
-- own, bundled in the same addon folder only. It does read AHQuickShared's
-- flag-category registry (read-only, to avoid suggesting something already
-- flagged) and AH QuickVendor's binding action name (read-only, just to
-- show the right key in its own suggestion text) - neither is a dependency
-- on that file's logic.

-- Settings convention (keep this true in every future edit): only ever
-- initialize a field with `db.x = db.x or default`, never `db.x = default`
-- or `AHQuickSuggestDB = {}` outright, so a saved value is never silently
-- replaced by a reload or an addon update that adds something new.
AHQuickSuggestDB = AHQuickSuggestDB or {}
local rootDB = AHQuickSuggestDB
rootDB.profiles = rootDB.profiles or {} -- ["profile name"] = { enabled }

local function EnsureProfile(name)
    rootDB = AHQuickSuggestDB -- always re-fetch the live global rather than trust a reference grabbed earlier - see AHQuickShared.lua's InitializeOrRepair comment
    rootDB.profiles = rootDB.profiles or {}
    local p = rootDB.profiles[name]
    if not p then
        p = {}
        rootDB.profiles[name] = p
    end
    if p.enabled == nil then p.enabled = true end
    return p
end

local db = EnsureProfile(AHQuickShared.GetActiveProfileName())

-- See AHQuickPost.lua's matching listener for why `db` is reassigned
-- directly rather than through a wrapper.
local RefreshPanel -- assigned once BuildOptionsPanel below builds its RefreshAll
AHQuickShared.OnProfileChanged(function(event, a, b)
    rootDB = AHQuickSuggestDB -- re-fetch before touching rootDB directly below - EnsureProfile does its own re-fetch, but that runs after this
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

local PREFIX = "|cff33ff99AH QuickSuggest:|r "
local ERR = "|cffff4444AH QuickSuggest:|r "

-- ---------------------------------------------------------------------------
-- Bag API shim (own copy, not shared with the other three files on purpose).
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

local function GetSlotItemID(bag, slot)
    if C_Container and C_Container.GetContainerItemInfo then
        local info = C_Container.GetContainerItemInfo(bag, slot)
        if not info then return nil end
        return info.itemID or GetItemIDFromLink(info.hyperlink)
    end
    local _, _, _, _, _, _, link, _, _, itemID = GetContainerItemInfo(bag, slot)
    return itemID or GetItemIDFromLink(link)
end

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

-- Only ever looks in YOUR OWN bags - deliberately the one and only context
-- this module acts in. A vendor's stock, an Auction House listing, another
-- player's inspected gear, a trade window - none of those are yours to
-- vendor or auction, so a suggestion there would be confusing at best, and
-- this also gives a real bag/slot for the precise per-instance bind check
-- below (GetItemInfo's own bind field only describes the item's binding
-- *rule*, not whether this specific one has actually bound yet). Returns
-- the first matching slot - bind state is the same no matter which stack of
-- an itemID you're looking at.
local function FindOwnedBagSlot(itemID)
    for _, bag in ipairs(GetBagIndices()) do
        local slots = GetNumSlots(bag)
        if slots then
            for slot = 1, slots do
                if GetSlotItemID(bag, slot) == itemID then
                    return bag, slot
                end
            end
        end
    end
end

local function IsBagItemBound(bag, slot, bindType)
    if ItemLocation and C_Item and C_Item.IsBound then
        local ok, loc = pcall(ItemLocation.CreateFromBagAndSlot, ItemLocation, bag, slot)
        if ok and loc and loc:IsValid() then
            local ok2, bound = pcall(C_Item.IsBound, loc)
            if ok2 then return bound end
        end
    end
    -- Fallback for a client without C_Item.IsBound: only catches Bind-on-
    -- Pickup (bindType 1). A Bind-on-Equip item already bound by a past
    -- equip-then-unequip would be missed (GetItemInfo's bindType describes
    -- the item's binding *rule*, not this instance's actual state) - rare
    -- in practice, and strictly better than not checking at all.
    return bindType == 1
end

-- ---------------------------------------------------------------------------
-- Equip slot resolution: maps an item's itemEquipLoc to the real inventory
-- slot(s) it could occupy, resolved through Blizzard's own named-slot API
-- (GetInventorySlotInfo) rather than hardcoded numeric slot IDs, so this
-- degrades gracefully (just skips that equip loc) on any client flavor
-- missing a given slot (e.g. no separate ranged slot) instead of guessing
-- wrong. Anything not listed here (bags, tabards, shirts, quivers) is out
-- of scope on purpose - there's no "upgrade" comparison that makes sense
-- for them.
-- ---------------------------------------------------------------------------
local EQUIP_LOC_SLOT_NAMES = {
    INVTYPE_HEAD = { "HeadSlot" },
    INVTYPE_NECK = { "NeckSlot" },
    INVTYPE_SHOULDER = { "ShoulderSlot" },
    INVTYPE_CHEST = { "ChestSlot" },
    INVTYPE_ROBE = { "ChestSlot" },
    INVTYPE_WAIST = { "WaistSlot" },
    INVTYPE_LEGS = { "LegsSlot" },
    INVTYPE_FEET = { "FeetSlot" },
    INVTYPE_WRIST = { "WristSlot" },
    INVTYPE_HAND = { "HandsSlot" },
    INVTYPE_FINGER = { "Finger0Slot", "Finger1Slot" },
    INVTYPE_TRINKET = { "Trinket0Slot", "Trinket1Slot" },
    INVTYPE_CLOAK = { "BackSlot" },
    INVTYPE_WEAPON = { "MainHandSlot", "SecondaryHandSlot" },
    INVTYPE_SHIELD = { "SecondaryHandSlot" },
    INVTYPE_WEAPONOFFHAND = { "SecondaryHandSlot" },
    INVTYPE_HOLDABLE = { "SecondaryHandSlot" },
    INVTYPE_2HWEAPON = { "MainHandSlot" },
    INVTYPE_WEAPONMAINHAND = { "MainHandSlot" },
    INVTYPE_RANGED = { "RangedSlot" },
    INVTYPE_RANGEDRIGHT = { "RangedSlot" },
    INVTYPE_THROWN = { "RangedSlot" },
}

local function GetCandidateSlotIDs(equipLoc)
    local names = EQUIP_LOC_SLOT_NAMES[equipLoc]
    if not names then return nil end
    local ids = {}
    for _, slotName in ipairs(names) do
        local id = GetInventorySlotInfo(slotName)
        if id then table.insert(ids, id) end
    end
    return #ids > 0 and ids or nil
end

-- ---------------------------------------------------------------------------
-- Scoring: item level already bakes in most of an item's power, but two
-- items of the same level can still favor very different stats - so this
-- blends in a stat score too, weighted toward whichever of Intellect vs.
-- Strength/Agility your OWN current gear already favors (see
-- GetMyGearProfile below). Deliberately doesn't use any class or spec API:
-- those aren't reliably available on every client flavor (this one
-- included - GetSpecialization-style APIs are MoP+, and this is a custom
-- "Forever" flavor of uncertain provenance - see CLAUDE.md), and "what
-- you're already wearing" is a more universal signal anyway, hybrid
-- classes (Paladin/Druid/Shaman/DK) included - it reads their actual
-- chosen role straight off their gear instead of guessing from class alone.
-- ---------------------------------------------------------------------------
local PRIMARY_INT_KEYS = { "ITEM_MOD_INTELLECT_SHORT" }
local PRIMARY_PHYS_KEYS = { "ITEM_MOD_STRENGTH_SHORT", "ITEM_MOD_AGILITY_SHORT" }
local SECONDARY_KEYS = {
    "ITEM_MOD_CRIT_RATING_SHORT", "ITEM_MOD_HASTE_RATING_SHORT",
    "ITEM_MOD_MASTERY_RATING_SHORT", "ITEM_MOD_VERSATILITY",
    "ITEM_MOD_CR_VERSATILITY_SHORT", "ITEM_MOD_RESILIENCE_RATING_SHORT",
    "ITEM_MOD_SPIRIT_SHORT", "ITEM_MOD_SPELL_POWER_SHORT", "ITEM_MOD_ATTACK_POWER_SHORT",
}
local STAMINA_KEYS = { "ITEM_MOD_STAMINA_SHORT" }
local ARMOR_KEYS = { "ITEM_MOD_ARMOR_SHORT" }

local function SumKeys(stats, keys)
    local total = 0
    for _, key in ipairs(keys) do
        total = total + (stats[key] or 0)
    end
    return total
end

local function GetItemLevel(link)
    if C_Item and C_Item.GetDetailedItemLevelInfo then
        local ok, effective = pcall(C_Item.GetDetailedItemLevelInfo, link)
        if ok and effective and effective > 0 then return effective end
    end
    local _, _, _, ilvl = GetItemInfo(link)
    return ilvl or 0
end

-- focus: "int", "phys", or nil (not enough equipped gear to tell yet - stat
-- weighting is skipped for both items being compared, so the comparison
-- falls back to item level plus the armor-type check alone, which is
-- exactly the simpler of the two heuristic depths this feature can run at;
-- it degrades to that automatically whenever there isn't enough data for
-- the fuller one, rather than needing a separate code path).
local function ComputeItemScore(link, focus)
    local score = GetItemLevel(link)
    local ok, stats = pcall(GetItemStats, link)
    if ok and stats then
        if focus == "int" then
            score = score + SumKeys(stats, PRIMARY_INT_KEYS) * 2
        elseif focus == "phys" then
            score = score + SumKeys(stats, PRIMARY_PHYS_KEYS) * 2
        end
        score = score + SumKeys(stats, SECONDARY_KEYS) * 1
        score = score + SumKeys(stats, STAMINA_KEYS) * 0.5
        score = score + SumKeys(stats, ARMOR_KEYS) * 0.05
    end
    return score
end

-- The 8 "set" armor slots only, for inferring worn armor type - rings/
-- trinkets/cloak/weapons are often a different (or no) armor subclass even
-- on a correctly-geared character, so including them would make the
-- inference noisier, not more accurate.
local ARMOR_TYPE_SLOT_NAMES = {
    "HeadSlot", "ShoulderSlot", "ChestSlot", "WristSlot", "HandsSlot", "WaistSlot", "LegsSlot", "FeetSlot",
}
-- Every slot that can carry a primary stat, for inferring stat focus.
local STAT_FOCUS_SLOT_NAMES = {
    "HeadSlot", "NeckSlot", "ShoulderSlot", "BackSlot", "ChestSlot", "WristSlot",
    "HandsSlot", "WaistSlot", "LegsSlot", "FeetSlot", "Finger0Slot", "Finger1Slot",
    "Trinket0Slot", "MainHandSlot", "SecondaryHandSlot", "RangedSlot",
}

local ARMOR_CLASS_ID = (Enum and Enum.ItemClass and Enum.ItemClass.Armor) or 4
local REAL_ARMOR_SUBCLASSES = {
    [(Enum and Enum.ItemArmorSubclass and Enum.ItemArmorSubclass.Cloth) or 1] = true,
    [(Enum and Enum.ItemArmorSubclass and Enum.ItemArmorSubclass.Leather) or 2] = true,
    [(Enum and Enum.ItemArmorSubclass and Enum.ItemArmorSubclass.Mail) or 3] = true,
    [(Enum and Enum.ItemArmorSubclass and Enum.ItemArmorSubclass.Plate) or 4] = true,
}
-- Quest items are excluded from the non-gear suggestion below even though a
-- few have a nonzero sell price - it's never appropriate to nudge someone
-- toward vendoring/auctioning something they might still need for a quest.
local QUEST_ITEM_CLASS_ID = (Enum and Enum.ItemClass and Enum.ItemClass.Questitem) or 12

local myFocus, myArmorType
local myGearCacheValid = false

local function RecomputeMyGearProfile()
    local intTotal, physTotal = 0, 0
    for _, slotName in ipairs(STAT_FOCUS_SLOT_NAMES) do
        local slotID = GetInventorySlotInfo(slotName)
        local link = slotID and GetInventoryItemLink("player", slotID)
        if link then
            local ok, stats = pcall(GetItemStats, link)
            if ok and stats then
                intTotal = intTotal + SumKeys(stats, PRIMARY_INT_KEYS)
                physTotal = physTotal + SumKeys(stats, PRIMARY_PHYS_KEYS)
            end
        end
    end
    myFocus = (intTotal == 0 and physTotal == 0) and nil or (intTotal >= physTotal and "int" or "phys")

    local counts, bestType, bestCount = {}, nil, nil
    for _, slotName in ipairs(ARMOR_TYPE_SLOT_NAMES) do
        local slotID = GetInventorySlotInfo(slotName)
        local link = slotID and GetInventoryItemLink("player", slotID)
        if link then
            local _, _, _, _, _, _, _, _, _, _, _, classID, subclassID = GetItemInfo(link)
            if classID == ARMOR_CLASS_ID and REAL_ARMOR_SUBCLASSES[subclassID] then
                counts[subclassID] = (counts[subclassID] or 0) + 1
            end
        end
    end
    for subclassID, count in pairs(counts) do
        if not bestCount or count > bestCount then
            bestType, bestCount = subclassID, count
        end
    end
    myArmorType = bestType
    myGearCacheValid = true
end

-- Returns (focus, armorType), recomputing only when your equipped gear has
-- actually changed since the last call.
local function GetMyGearProfile()
    if not myGearCacheValid then
        RecomputeMyGearProfile()
    end
    return myFocus, myArmorType
end

local equipWatcher = CreateFrame("Frame")
equipWatcher:RegisterEvent("PLAYER_EQUIPMENT_CHANGED")
equipWatcher:RegisterEvent("PLAYER_ENTERING_WORLD")
equipWatcher:SetScript("OnEvent", function()
    myGearCacheValid = false
end)

-- ---------------------------------------------------------------------------
-- The actual upgrade check. Returns true if link is NOT a useful upgrade
-- over whatever's currently equipped in its slot(s) - false if it is, or if
-- there isn't enough information to have an opinion. An empty candidate
-- slot always counts as "yes, useful" - filling an empty slot is virtually
-- always worth it, no comparison needed.
-- ---------------------------------------------------------------------------
local UPGRADE_MARGIN = 0.92 -- must score below 92% of the equipped item to count as "not useful" - a deliberate margin so near-equal sidegrades are left for you to judge, not flagged as junk

local function IsNotUsefulUpgrade(link, equipLoc, itemClassID, itemSubClassID)
    local slotIDs = GetCandidateSlotIDs(equipLoc)
    if not slotIDs then return false end -- unsupported slot type - no opinion

    if itemClassID == ARMOR_CLASS_ID and REAL_ARMOR_SUBCLASSES[itemSubClassID] then
        local _, currentArmorType = GetMyGearProfile()
        if currentArmorType and currentArmorType ~= itemSubClassID then
            return true -- a material type you don't actually wear - never useful, regardless of level/stats
        end
    end

    local focus = GetMyGearProfile()
    local equippedScore
    for _, slotID in ipairs(slotIDs) do
        local equippedLink = GetInventoryItemLink("player", slotID)
        if not equippedLink then
            return false -- an empty relevant slot - always worth filling
        end
        local score = ComputeItemScore(equippedLink, focus)
        if not equippedScore or score < equippedScore then
            equippedScore = score -- compare against the worse of the filled slots, since that's the one you'd actually replace
        end
    end
    if not equippedScore then return false end

    return ComputeItemScore(link, focus) < (equippedScore * UPGRADE_MARGIN)
end

-- ---------------------------------------------------------------------------
-- The suggestion callout: a small bordered card anchored to the live bottom
-- edge of GameTooltip, rather than just another plain colored tooltip line.
-- A plain AddLine got lost once other tooltip addons (price scanners, BiS
-- scorers, disenchant/vendor-value lines, etc.) piled on a lot of their own
-- text above it - anchoring to the tooltip's actual bottom edge instead of a
-- fixed line position means this card always ends up as the very last,
-- clearly separated thing on the tooltip, no matter how much anyone else
-- adds above it. Visually inspired by how addons like Forever Leveling BiS
-- attach their own bordered box below the tooltip, but this is an
-- independent implementation - its own frame, own backdrop, own sizing, no
-- shared code.
-- ---------------------------------------------------------------------------
local suggestFrame = CreateFrame("Frame", "AHQuickSuggestCallout", GameTooltip, BackdropTemplateMixin and "BackdropTemplate" or nil)
suggestFrame:SetFrameStrata("TOOLTIP")
suggestFrame:SetFrameLevel(GameTooltip:GetFrameLevel() + 10)
if suggestFrame.SetBackdrop then
    suggestFrame:SetBackdrop({
        bgFile = "Interface\\Buttons\\WHITE8x8",
        edgeFile = "Interface\\Buttons\\WHITE8x8",
        edgeSize = 1,
    })
end
suggestFrame:Hide()

local calloutIcon = suggestFrame:CreateTexture(nil, "ARTWORK")
calloutIcon:SetSize(18, 18)
calloutIcon:SetPoint("TOPLEFT", suggestFrame, "TOPLEFT", 7, -6)

-- A small, faded addon icon in the opposite corner - not another label to
-- read, just a quiet mark so it's clear at a glance which addon this card
-- came from (several addons attach similar boxes to tooltips).
local brandIcon = suggestFrame:CreateTexture(nil, "ARTWORK")
brandIcon:SetSize(12, 12)
brandIcon:SetPoint("TOPRIGHT", suggestFrame, "TOPRIGHT", -6, -6)
brandIcon:SetTexture("Interface\\Icons\\INV_Misc_PocketWatch_01")
brandIcon:SetAlpha(0.55)

local calloutText = suggestFrame:CreateFontString(nil, "ARTWORK", "GameFontNormalSmall")
calloutText:SetPoint("TOPLEFT", calloutIcon, "TOPRIGHT", 6, -1)
calloutText:SetPoint("RIGHT", brandIcon, "LEFT", -6, 0)
calloutText:SetJustifyH("LEFT")
calloutText:SetWordWrap(true)

local function HideSuggestCallout()
    suggestFrame:Hide()
end

-- Text is deliberately terse - just the action, nothing about why (no
-- "not an upgrade"/"not flagged yet" explanations) per the user's request
-- to keep this brief.
local function ShowSuggestCallout(tooltip, isSoulbound, key)
    suggestFrame:ClearAllPoints()
    suggestFrame:SetPoint("TOPLEFT", tooltip, "BOTTOMLEFT", 0, -3)
    suggestFrame:SetPoint("TOPRIGHT", tooltip, "BOTTOMRIGHT", 0, -3)

    if isSoulbound then
        calloutIcon:SetTexture("Interface\\Icons\\INV_Misc_Coin_02")
        calloutText:SetText(("|cffffd199Vendor it%s|r"):format(key and (" (" .. key .. ")") or ""))
        if suggestFrame.SetBackdropColor then
            suggestFrame:SetBackdropColor(0.3, 0.16, 0.02, 0.92)
            suggestFrame:SetBackdropBorderColor(1, 0.6, 0.15, 1)
        end
    else
        calloutIcon:SetTexture("Interface\\Icons\\INV_Misc_Gavel_01")
        calloutText:SetText("|cffbfe6ffAuction House|r")
        if suggestFrame.SetBackdropColor then
            suggestFrame:SetBackdropColor(0.03, 0.16, 0.3, 0.92)
            suggestFrame:SetBackdropBorderColor(0.3, 0.65, 1, 1)
        end
    end

    suggestFrame:SetHeight(math.max(26, calloutText:GetStringHeight() + 12))
    suggestFrame:Show()
end

GameTooltip:HookScript("OnHide", HideSuggestCallout)

-- ---------------------------------------------------------------------------
-- Tooltip hook. Deliberately separate from (and appended after) AH
-- QuickMail/QuickVendor's own "Flagged for..." tooltip lines - each file
-- hooks GameTooltip independently, same as those two already do.
-- ---------------------------------------------------------------------------
local function OnTooltipItem(tooltip)
    HideSuggestCallout() -- default to hidden; every early return below leaves it that way

    if not db.enabled then return end
    local _, link = tooltip:GetItem()
    if not link then return end
    local itemID = GetItemIDFromLink(link)
    if not itemID then return end

    -- Already decided one way or the other - nothing to suggest.
    if AHQuickShared.IsItemFlagged("mail", itemID) or AHQuickShared.IsItemFlagged("vendor", itemID) then
        return
    end

    local bag, slot = FindOwnedBagSlot(itemID)
    if not bag then return end -- not in your own bags - no opinion (vendor stock, AH listing, someone else's gear, etc.)

    local name, _, _, _, _, _, _, _, equipLoc, _, sellPrice, itemClassID, itemSubClassID, bindType = GetItemInfo(link)
    if not name then return end

    local key = GetBindingKey("AHQUICKVENDOR_TOGGLEFLAG")
    local slotIDs = equipLoc and equipLoc ~= "" and GetCandidateSlotIDs(equipLoc)

    if slotIDs then
        -- Real equippable gear - compare it against what's equipped.
        if not IsNotUsefulUpgrade(link, equipLoc, itemClassID, itemSubClassID) then return end
        ShowSuggestCallout(tooltip, IsBagItemBound(bag, slot, bindType), key)
    else
        -- Non-gear (trade goods, consumables, junk, tabards, bags, etc.) -
        -- there's no "upgrade" concept here, just a nudge to flag it one way
        -- or the other if it's actually sellable. Already excluded above:
        -- anything already flagged for mail/vendor. Excluded here: quest
        -- items, and anything with no sell value at all (nothing to gain by
        -- flagging it either way).
        if itemClassID == QUEST_ITEM_CLASS_ID then return end
        if not sellPrice or sellPrice <= 0 then return end
        ShowSuggestCallout(tooltip, IsBagItemBound(bag, slot, bindType), key)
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
-- Options panel (registered as its own sub-entry under AH QuickPost's
-- category, same pattern as AH QuickMail's/AH QuickVendor's).
-- ---------------------------------------------------------------------------
local AddHelpText = AHQuickShared.AddHelpText
local AddSeparator = AHQuickShared.AddSeparator

local function BuildOptionsPanel()
    local outerPanel = CreateFrame("Frame")
    outerPanel.name = "Suggestions"
    local panel, SetContentHeight, bottomBar = AHQuickShared.CreateScrollableContent(outerPanel)

    local title = panel:CreateFontString(nil, "ARTWORK", "GameFontNormalLarge")
    title:SetPoint("TOPLEFT", 16, -16)
    title:SetText("AH QuickSuggest")

    local subtitle = panel:CreateFontString(nil, "ARTWORK", "GameFontHighlightSmall")
    subtitle:SetPoint("TOPLEFT", title, "BOTTOMLEFT", 0, -8)
    subtitle:SetWidth(520)
    subtitle:SetJustifyH("LEFT")
    subtitle:SetText("Adds a quiet, bordered card below the tooltip of items in your own bags that aren't already flagged for mail or vendor - a brief 'Vendor it' or 'Auction House' note, with a small faded icon marking it as AH QuickPost's own. For equippable gear, this only fires if it's not a useful upgrade over what you already have equipped (a heuristic - item level and stats compared to your current gear - not a guarantee). For everything else (trade goods, consumables, junk, etc.), it fires on anything sellable that isn't flagged yet. Always worth a second look before selling something valuable.")

    local profileListText, RefreshProfiles = AHQuickShared.BuildProfileSection(panel, subtitle,
        "AHQuickSuggestProfileDropdown", "AHQUICKSUGGEST", "AH QuickSuggest",
        "The on/off toggle below belongs to it.")

    local profileSep = AddSeparator(panel, profileListText)

    local toggleButton = CreateFrame("Button", nil, panel, "UIPanelButtonTemplate")
    toggleButton:SetSize(260, 24)
    toggleButton:SetPoint("TOPLEFT", profileSep, "BOTTOMLEFT", 0, -16)
    local function RefreshToggleButton()
        toggleButton:SetText(db.enabled and "Tooltip Suggestions: ON" or "Tooltip Suggestions: OFF")
    end
    toggleButton:SetScript("OnClick", function()
        db.enabled = not db.enabled
        RefreshToggleButton()
    end)
    RefreshToggleButton()

    local toggleHelp = AddHelpText(panel, toggleButton,
        "When on, hovering gear in your bags that isn't an upgrade adds a short suggestion line to its tooltip. Only ever looks at items in your own bags - never a vendor's stock, an Auction House listing, or anyone else's gear.",
        toggleButton)

    local toggleSep = AddSeparator(panel, toggleHelp)

    local saveButton = CreateFrame("Button", nil, bottomBar, "UIPanelButtonTemplate")
    saveButton:SetSize(140, 26)
    saveButton:SetPoint("BOTTOMRIGHT", bottomBar, "BOTTOMRIGHT", -8, 5)
    saveButton:SetText("Save Settings")
    saveButton:SetScript("OnClick", function()
        print(PREFIX .. ("Settings saved to profile '%s' (character %s)."):format(AHQuickShared.GetActiveProfileName(), AHQuickShared.myCharKey))
    end)
    saveButton:HookScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        GameTooltip:SetText("The toggle above already saves as you set it - this just confirms it in chat.", nil, nil, nil, nil, true)
        GameTooltip:Show()
    end)
    saveButton:HookScript("OnLeave", function() GameTooltip:Hide() end)

    local function RefreshAll()
        RefreshProfiles()
        RefreshToggleButton()
    end
    outerPanel:SetScript("OnShow", RefreshAll)
    RefreshPanel = RefreshAll -- lets AHQuickShared.OnProfileChanged (registered at file top) refresh this panel's own controls too, from any panel/slash command that changed the profile

    SetContentHeight(420)

    if Settings and Settings.RegisterCanvasLayoutSubcategory and AHQuickPost_OptionsCategory then
        local subcategory = Settings.RegisterCanvasLayoutSubcategory(AHQuickPost_OptionsCategory, outerPanel, outerPanel.name)
        subcategory.ID = outerPanel.name
        AHQuickSuggest_OptionsCategory = subcategory
    elseif Settings and Settings.RegisterCanvasLayoutCategory then
        local category = Settings.RegisterCanvasLayoutCategory(outerPanel, outerPanel.name)
        category.ID = outerPanel.name
        Settings.RegisterAddOnCategory(category)
        AHQuickSuggest_OptionsCategory = category
    elseif InterfaceOptions_AddCategory then
        outerPanel.parent = "AH QuickPost"
        InterfaceOptions_AddCategory(outerPanel)
        AHQuickSuggest_OptionsPanel = outerPanel
    end

    return outerPanel
end

BuildOptionsPanel()

function AHQuickSuggest_OpenOptions()
    if Settings and Settings.OpenToCategory and AHQuickSuggest_OptionsCategory then
        Settings.OpenToCategory(AHQuickSuggest_OptionsCategory.ID)
    elseif InterfaceOptionsFrame_OpenToCategory and AHQuickSuggest_OptionsPanel then
        InterfaceOptionsFrame_OpenToCategory(AHQuickSuggest_OptionsPanel)
        InterfaceOptionsFrame_OpenToCategory(AHQuickSuggest_OptionsPanel)
    else
        print(ERR .. "Couldn't open the options panel on this client.")
    end
end

-- ---------------------------------------------------------------------------
-- Slash commands
-- ---------------------------------------------------------------------------
SLASH_AHQUICKSUGGEST1 = "/ahqs"
SLASH_AHQUICKSUGGEST2 = "/qs"
SlashCmdList["AHQUICKSUGGEST"] = function(msg)
    local cmd = (msg or ""):match("^(%S*)"):lower()

    if cmd == "on" or cmd == "off" then
        db.enabled = (cmd == "on")
        print(PREFIX .. "Tooltip suggestions turned " .. cmd .. ".")

    elseif cmd == "options" or cmd == "config" then
        AHQuickSuggest_OpenOptions()

    else
        print(PREFIX .. "Commands: /qs on | off | options")
        print(PREFIX .. "Hover gear in your own bags - a short suggestion line appears on its tooltip if it isn't a useful upgrade over what you have equipped.")
    end
end
