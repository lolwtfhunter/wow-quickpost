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
-- three modules' own logic - separate SavedVariables, its own single
-- keybind (to ignore/un-ignore an item's suggestions, nothing else),
-- bundled in the same addon folder only. It does read AHQuickShared's
-- flag-category registry (read-only, to avoid suggesting something already
-- flagged) and AH QuickVendor's binding action name (read-only, just to
-- show the right key in its own suggestion text) - neither is a dependency
-- on that file's logic.
--
-- Ignoring: some items are fine to keep without ever wanting a vendor/
-- auction nudge about them (a trinket you're holding onto, a mount item,
-- whatever) but aren't worth permanently excluding either - the user may
-- want the suggestion back later (new spec, changed their mind, etc.), so
-- this is a plain per-item toggle (`db.ignored`), not a one-way dismiss.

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
    p.ignored = p.ignored or {} -- [itemID] = true; see header comment above - reversible, not a permanent dismiss
    p.unsoldReturns = p.unsoldReturns or {} -- [itemID] = count of recent unsold-auction mail returns seen for it (see the mailbox-detection section below)
    return p
end

local db = EnsureProfile(AHQuickShared.GetActiveProfileName())

-- See AHQuickPost.lua's matching listener for why `db` is reassigned
-- directly rather than through a wrapper.
local RefreshPanel -- assigned once BuildOptionsPanel below builds its RefreshAll
local RefreshIgnoredList -- assigned once BuildOptionsPanel below builds the Ignored Items list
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
local WARN = "|cffffcc00AH QuickSuggest:|r "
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
    INVTYPE_RELIC = { "RangedSlot" }, -- hybrid classes (Paladin/Druid/Shaman/DK) use this same slot number for Librams/Idols/Totems/Sigils instead of a ranged weapon - see RANGED_WEAPON_LOCS below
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

-- The "RangedSlot" inventory slot number is shared by two completely
-- unrelated item families: actual ranged weapons (bows/guns/wands/thrown)
-- for classes that use it that way, and Relics (Librams/Idols/Totems/
-- Sigils) for hybrid classes (Paladin/Druid/Shaman/DK) that use the same
-- slot number for those instead. A class whose ranged slot holds a Relic
-- can never equip an actual ranged weapon there at all, no matter its
-- stats - comparing a wand's score against that Relic's (usually much
-- lower) score would wrongly read as a huge upgrade and suppress the
-- suggestion entirely. See the check in IsNotUsefulUpgrade below.
local RANGED_WEAPON_LOCS = { INVTYPE_RANGED = true, INVTYPE_RANGEDRIGHT = true, INVTYPE_THROWN = true }

local function GetEquipLocOf(link)
    local _, _, _, _, _, _, _, _, equipLoc = GetItemInfo(link)
    return equipLoc
end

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
-- there isn't enough information to have an opinion. For a multi-slot
-- category (rings/trinkets/1h weapons), an empty slot contributes no
-- baseline of its own - it compares against whichever OTHER slot is
-- filled instead, rather than assuming "any empty slot means useful". Only
-- when EVERY relevant slot is empty does it fall back to "useful, nothing
-- to compare against" - filling a true gap is always worth it, but a
-- genuinely bad item shouldn't get a free pass just because the other slot
-- happens to be open too.
-- ---------------------------------------------------------------------------
local UPGRADE_MARGIN = 0.92 -- must score below 92% of the equipped item to count as "not useful" - a deliberate margin so near-equal sidegrades are left for you to judge, not flagged as junk

-- `debugOut`, if given, is a plain table this function fills in with every
-- intermediate value it computed along the way (slot list, per-slot scores,
-- focus/armor type, final threshold) - used only by the `/qs debug` slash
-- command below so a reported "no suggestion" case can be checked against
-- real numbers instead of guessed at from a screenshot. Never affects the
-- actual decision; every normal caller passes nothing.
local function IsNotUsefulUpgrade(link, equipLoc, itemClassID, itemSubClassID, itemMinLevel, debugOut)
    local slotIDs = GetCandidateSlotIDs(equipLoc)
    if debugOut then debugOut.slotIDs = slotIDs end
    if not slotIDs then return false end -- unsupported slot type - no opinion

    if itemMinLevel and itemMinLevel > 0 and UnitLevel("player") < itemMinLevel then
        if debugOut then debugOut.reason = "below this item's own level requirement" end
        return true -- can't equip this at your current level, regardless of its stats - never useful right now
    end

    if RANGED_WEAPON_LOCS[equipLoc] then
        local occupantLink = GetInventoryItemLink("player", slotIDs[1])
        if occupantLink and GetEquipLocOf(occupantLink) == "INVTYPE_RELIC" then
            if debugOut then debugOut.reason = "this class's ranged slot is a Relic slot" end
            return true -- this class's ranged slot is a Relic slot - a ranged weapon here is never usable, regardless of score
        end
    elseif equipLoc == "INVTYPE_RELIC" then
        local occupantLink = GetInventoryItemLink("player", slotIDs[1])
        if occupantLink and RANGED_WEAPON_LOCS[GetEquipLocOf(occupantLink)] then
            if debugOut then debugOut.reason = "this class's ranged slot holds a real weapon, not a Relic" end
            return true -- mirror image of the check above - this class's ranged slot holds a real ranged weapon, not a Relic slot, so a Relic here is never usable, regardless of score
        end
    end

    if itemClassID == ARMOR_CLASS_ID and REAL_ARMOR_SUBCLASSES[itemSubClassID] then
        local _, currentArmorType = GetMyGearProfile()
        if currentArmorType and currentArmorType ~= itemSubClassID then
            if debugOut then debugOut.reason = "armor material you don't actually wear"; debugOut.myArmorType = currentArmorType end
            return true -- a material type you don't actually wear - never useful, regardless of level/stats
        end
    end

    local focus = GetMyGearProfile()
    local equippedScore
    local slotDetails = debugOut and {}
    for _, slotID in ipairs(slotIDs) do
        local equippedLink = GetInventoryItemLink("player", slotID)
        if equippedLink then
            local score = ComputeItemScore(equippedLink, focus)
            if not equippedScore or score < equippedScore then
                equippedScore = score -- compare against the worse of the FILLED slots, since that's the one you'd actually replace - an empty slot just contributes no baseline of its own, rather than forcing an immediate "useful" the moment any one slot happens to be open
            end
            if slotDetails then table.insert(slotDetails, { link = equippedLink, score = score }) end
        elseif slotDetails then
            table.insert(slotDetails, { empty = true })
        end
    end
    if debugOut then
        debugOut.focus = focus
        debugOut.slotDetails = slotDetails
        debugOut.equippedScore = equippedScore
    end
    -- Every relevant slot is empty (no baseline from any of them) - nothing
    -- to compare against, so this one genuinely is always worth filling.
    if not equippedScore then
        if debugOut then debugOut.reason = "every candidate slot is empty" end
        return false
    end

    local myScore = ComputeItemScore(link, focus)
    if debugOut then
        debugOut.myScore = myScore
        debugOut.threshold = equippedScore * UPGRADE_MARGIN
    end
    return myScore < (equippedScore * UPGRADE_MARGIN)
end

-- ---------------------------------------------------------------------------
-- The suggestion line(s). v2.13-2.15 tried a detached bordered frame
-- anchored below GameTooltip instead of a plain AddLine, to avoid getting
-- lost under other addons' tooltip text. That frame relied on GameTooltip's
-- own OnHide firing to know when to hide itself again - but addons that do
-- an async price lookup (Auctionator/SimpleAuction/AucAdv, visible in the
-- user's own screenshots as "Market Price"/"Histogram Price"/etc., added
-- *after* the tooltip is first shown) can trigger their own extra Hide/Show
-- cycle on GameTooltip once their data arrives. That hides our frame via
-- the OnHide hook, and it never comes back, because our own hook only
-- fires on the tooltip's initial SetItem, not on that later re-show. A
-- plain AddLine doesn't have this problem: it's baked into the tooltip's
-- real line content at the same time Blizzard's own text is, so it
-- survives any later Show() cycle the same way AH QuickMail's/QuickVendor's
-- own "Flagged for..." lines already reliably do.
--
-- v2.17: uses AHQuickShared.AddBoxedTooltipLine - still a real AddLine
-- under the hood (same reliability as above), but the line itself is
-- enlarged and given a colored background block so it actually stands out
-- the way the user asked (pointing at Forever Leveling BiS as the bar to
-- match), not just a small colored line among everyone else's tooltip
-- text. Same preset system AH QuickMail's/QuickVendor's own flagged lines
-- use, so all three read as one consistent, bold family.
-- ---------------------------------------------------------------------------
-- Gold/silver/copper text for an already-non-negative amount - mirrors
-- AHQuickPost.lua's own FormatMoney (not shared; see this project's
-- convention of a small per-file copy over a cross-file dependency for
-- utilities this tiny).
local function FormatMoneyAbs(copper)
    copper = math.floor((copper or 0) + 0.5)
    local gold = math.floor(copper / 10000)
    local silver = math.floor((copper % 10000) / 100)
    local cop = copper % 100
    local parts = {}
    if gold > 0 then table.insert(parts, gold .. "g") end
    if gold > 0 or silver > 0 then table.insert(parts, silver .. "s") end
    table.insert(parts, cop .. "c")
    return table.concat(parts, " ")
end

-- The Auction House takes a minimum deposit even to list a single
-- low-value stack - a flat 1 silver floor below which auctioning
-- something away can't actually beat vendoring it, no matter what the
-- raw AH price says, since vendoring is instant and free. Used both to
-- decide which suggestion to show (a tie, or anything the deposit would
-- eat into, favors the vendor - the user asked for both of these
-- explicitly) and to color the diff row consistently with that same
-- decision.
local AH_MIN_DEPOSIT = 100 -- 1 silver, in copper

-- Resolves, for a non-soulbound item, whether Auction House genuinely
-- beats the vendor once that minimum deposit is accounted for, and
-- builds the "vs. Vendor:" diff row to go with whichever suggestion ends
-- up shown. Per-unit AH price is whichever of Auctionator/Auctioneer/this
-- addon's own live scan AH QuickPost already has data for (see
-- AHQuickPost.lua's GetScannedPrice, exposed read-only as
-- AHQuickShared.GetMarketPrice).
--
-- Returns (preferVendor, diff). `diff` is nil when there's no AH price
-- data to compare against at all - the vendor suggestion (if any) then
-- just falls back to its own plain value row, same as a soulbound item.
-- `preferVendor` is false whenever there's no AH data to judge by - with
-- nothing to compare, there's nothing to actually prefer the vendor FOR,
-- so this keeps the old price-blind "always suggest Auction House"
-- fallback for that case.
local function EvaluateSuggestion(link, itemID, vendorPrice)
    if not AHQuickShared.GetMarketPrice then return false, nil end
    local ahPrice = AHQuickShared.GetMarketPrice(link, itemID)
    if not ahPrice or ahPrice <= 0 then return false, nil end
    local aheadOfVendor = ahPrice - vendorPrice
    local auctionWins = aheadOfVendor > AH_MIN_DEPOSIT
    local sign = aheadOfVendor >= 0 and "+" or "-"
    return not auctionWins, {
        label = "vs. Vendor:",
        text = sign .. FormatMoneyAbs(math.abs(aheadOfVendor)),
        isGood = auctionWins,
    }
end

-- ---------------------------------------------------------------------------
-- "Didn't sell last time" detection: when a posted auction expires without
-- selling, Blizzard mails the item back to its original owner. A
-- successful sale never does this - the item goes to the buyer, not back
-- to you - so "mail from the Auction House, with an item attached and no
-- money" is a reliable signal this specific mail is a returned-unsold
-- item, not sale proceeds, an old-style outbid refund, or an unrelated
-- player-to-player gift that happens to include an item.
--
-- Recorded per itemID, not per item instance - ordinary (non-unique)
-- items have no stable per-instance identity this addon can read, so this
-- is "at least N recent unsold returns of this itemID", not "this exact
-- stack specifically". Purely informational either way: nothing here
-- blocks re-auctioning or vendoring the item - the existing ignore key
-- (INSERT by default) dismisses this note the same as any other
-- suggestion, once the player's seen it and decided what to do.
-- ---------------------------------------------------------------------------
local AUCTION_HOUSE_MAIL_SENDERS = {
    ["Auction House"] = true, -- this project's client is English-locale only so far - add other localized sender names here if this addon is ever used on a different one
}

-- Session-only de-dup (never persisted, never cleared) - its only job is
-- to stop the SAME still-sitting piece of mail from being counted again
-- on every later MAIL_INBOX_UPDATE while it's still unread/untaken, not to
-- track mail across logins. The mailbox index is part of the key
-- deliberately: as long as this exact mail stays at this exact index
-- (true until it's taken or deleted), re-scans see the same key and skip;
-- once it's gone, a different, later piece of mail landing at that same
-- index with coincidentally identical sender/subject/itemID/count would
-- be the only way to under-count - astronomically unlikely, and a safe
-- failure direction for a purely informational suggestion anyway.
local seenUnsoldMail = {}

-- Dedup for the diagnostic print below only - separate from
-- seenUnsoldMail since this tracks "have we already told the player about
-- THIS unrecognized sender/subject", not "have we already counted this
-- mail as a return".
local seenUnknownItemMail = {}

local function CheckMailboxForUnsoldReturns()
    if not (GetInboxNumItems and GetInboxHeaderInfo and GetInboxItem) then return end
    local numItems = GetInboxNumItems()
    for i = 1, numItems do
        local _, _, sender, subject, money, CODAmount, _, itemCount = GetInboxHeaderInfo(i)
        -- "Item attached, no money" is the exact shape an unsold auction
        -- return takes - checked independent of the sender match below,
        -- so a sender this addon doesn't recognize can still be reported
        -- (see the diagnostic branch) instead of just silently missed,
        -- which is exactly the gap a user report traced back to: this
        -- client's real Auction House mail sender turned out not to be
        -- the assumed "Auction House" string.
        local looksLikeItemOnlyMail = itemCount and itemCount > 0
            and (not money or money == 0) and (not CODAmount or CODAmount == 0)
        if looksLikeItemOnlyMail and sender and AUCTION_HOUSE_MAIL_SENDERS[sender] then
            for a = 1, (ATTACHMENTS_MAX_RECEIVE or 16) do
                local _, itemID, _, count = GetInboxItem(i, a)
                if itemID then
                    local key = ("%d|%s|%s|%d|%d"):format(i, sender, subject or "", itemID, count or 1)
                    if not seenUnsoldMail[key] then
                        seenUnsoldMail[key] = true
                        db.unsoldReturns[itemID] = (db.unsoldReturns[itemID] or 0) + (count or 1)
                    end
                end
            end
        elseif looksLikeItemOnlyMail and sender and not AUCTION_HOUSE_MAIL_SENDERS[sender] then
            -- Printed once per distinct sender/subject (not once per scan,
            -- which would spam every MAIL_INBOX_UPDATE while the mail sits
            -- unread) so the real sender name this server actually uses
            -- shows up in chat without the player needing to run /dump
            -- themselves. A real false positive here (an ordinary player
            -- gift that happens to carry no money) is possible but
            -- unlikely - "item attached, no money" is already a fairly
            -- specific shape.
            local diagKey = ("unknown|%d|%s|%s"):format(i, sender, subject or "")
            if not seenUnknownItemMail[diagKey] then
                seenUnknownItemMail[diagKey] = true
                print(PREFIX .. ("Saw mail with an item and no money attached from '%s' (subject: '%s') - not recognized as an Auction House return. If this WAS an unsold auction coming back, tell me so '%s' can be added to the recognized sender list."):format(sender, subject or "", sender))
            end
        end
    end
end

local mailWatcher = CreateFrame("Frame")
mailWatcher:RegisterEvent("MAIL_SHOW")
mailWatcher:RegisterEvent("MAIL_INBOX_UPDATE")
mailWatcher:SetScript("OnEvent", CheckMailboxForUnsoldReturns)

-- Suggestions always use the "auction" preset's blue, whether they're
-- suggesting to vendor or to auction - the user asked for this explicitly:
-- a vendor SUGGESTION in the same orange as AH QuickVendor's actual
-- "Flagged for Vendor" row made the two look like the same kind of thing
-- at a glance. Blue now means "this is a suggestion" regardless of which
-- action it's suggesting; the icon (coin vs. gavel) still shows which
-- action that is.
local SUGGESTION_PRESET = "auction"

-- Independent of the upgrade/sell-value suggestion below - this is a
-- separate fact about the item ("this itemID recently failed to sell"),
-- not a replacement for either suggestion, so it's checked and shown on
-- its own rather than nested inside the gear/non-gear decision tree.
-- Reuses the "vendor" preset (orange) since the whole point is nudging
-- toward considering a vendor sale instead of relisting blindly.
local function AddUnsoldReturnLine(tooltip, itemID, sellPrice)
    local count = db.unsoldReturns[itemID]
    if not count or count <= 0 then return end
    local dim = AHQuickShared.HasOpenBoxThisPass(tooltip)
    local value = (sellPrice and sellPrice > 0) and { label = "Vendor Price:", text = FormatMoneyAbs(sellPrice) } or nil
    local label = count > 1 and ("Didn't sell last time (x%d) - consider vendoring"):format(count)
        or "Didn't sell last time - consider vendoring"
    AHQuickShared.AddBoxedTooltipLine(tooltip, "vendor", "Interface\\Icons\\INV_Letter_15", label, value, dim)
end

-- `isKeeper`, optional: true when the item IS a useful upgrade (gear path
-- only - non-gear has no "upgrade" concept, so it's always falsy there).
-- Per the user's explicit ask, a genuinely good item still gets a value
-- line (neutral "Worth keeping" wording, no action key hint, since
-- there's nothing being suggested) rather than the box staying completely
-- silent the way it used to whenever an item was a keeper. The value
-- itself is computed exactly the same way either way - this only changes
-- the wording/framing, never the underlying price data.
local function AddSuggestionLine(tooltip, isSoulbound, key, link, itemID, sellPrice, isKeeper)
    -- A soulbound item with no vendor value either can't be vendored (no
    -- price) or auctioned (soulbound) - genuinely nothing to show either
    -- way, keeper or not. Centralized here (not duplicated at each
    -- OnTooltipItem call site) so it guards both the gear and non-gear
    -- paths the same way.
    if isSoulbound and not (sellPrice and sellPrice > 0) then return end

    -- Read BEFORE adding our own entry - whether a "Flagged for..." box
    -- already opened this pass (see Shared.HasOpenBoxThisPass) tells us to
    -- dim our own row rather than compete with it for visual weight, per
    -- the user's ask to keep the suggestion present but visibly secondary
    -- once the item's already flagged for mail/vendor.
    local dim = AHQuickShared.HasOpenBoxThisPass(tooltip)

    if isSoulbound then
        -- No Auction House alternative to compare against for a soulbound
        -- item, so no diff - but still worth showing the vendor price
        -- itself (neutral color, not a green/red comparison) rather than
        -- leaving the box with no value at all.
        local value = (sellPrice and sellPrice > 0) and
            { label = "Vendor Price:", text = FormatMoneyAbs(sellPrice) } or nil
        local text = isKeeper and "Worth keeping"
            or ("Suggestion: Vendor it%s"):format(key and (" (" .. key .. ")") or "")
        AHQuickShared.AddBoxedTooltipLine(tooltip, SUGGESTION_PRESET, "Interface\\Icons\\INV_Misc_Coin_02", text, value, dim)
        return
    end

    local preferVendor, diff = EvaluateSuggestion(link, itemID, sellPrice)
    -- No live Auction House data to compare against? Still worth showing
    -- SOME number rather than leaving the value row blank - fall back to
    -- the vendor price alone, same as the soulbound branch above already
    -- does. Previously this case showed no value at all - that was about
    -- the vs.-Vendor comparison specifically still being unavailable, not
    -- about omitting the vendor price too.
    if not diff and sellPrice and sellPrice > 0 then
        diff = { label = "Vendor Price:", text = FormatMoneyAbs(sellPrice) }
    end

    if isKeeper then
        AHQuickShared.AddBoxedTooltipLine(tooltip, SUGGESTION_PRESET, "Interface\\Icons\\INV_Misc_Coin_02", "Worth keeping", diff, dim)
    elseif preferVendor then
        AHQuickShared.AddBoxedTooltipLine(tooltip, SUGGESTION_PRESET, "Interface\\Icons\\INV_Misc_Coin_02",
            ("Suggestion: Vendor it%s"):format(key and (" (" .. key .. ")") or ""), diff, dim)
    else
        AHQuickShared.AddBoxedTooltipLine(tooltip, SUGGESTION_PRESET, "Interface\\Icons\\INV_Misc_Gavel_01", "Suggestion: Auction House", diff, dim)
    end
end

-- Forward-declared - OnTooltipItem (next) calls this before its real body
-- is assigned further below. Same forward-declare-then-assign pattern this
-- project already uses elsewhere for this exact lexical-scoping gotcha: a
-- `local function` defined later in the file isn't visible to a closure
-- written earlier, even though it only runs later.
local RetryOnItemInfoReceived

-- ---------------------------------------------------------------------------
-- Tooltip hook. Deliberately separate from (and appended after) AH
-- QuickMail/QuickVendor's own "Flagged for..." tooltip lines - each file
-- hooks GameTooltip independently, same as those two already do.
-- ---------------------------------------------------------------------------
local function OnTooltipItem(tooltip)
    if not db.enabled then return end
    local _, link = tooltip:GetItem()
    if not link then return end
    local itemID = GetItemIDFromLink(link)
    if not itemID then return end

    -- Flagged items used to be skipped entirely here (nothing to suggest,
    -- the thinking went, once you'd already decided). But AH QuickVendor's
    -- grey-item auto-flag rule (v2.32) meant most grey junk silently never
    -- got a suggestion box at all, while anything explicitly flagged
    -- showed its "Flagged for..." box with no suggestion alongside it -
    -- inconsistent, and the user asked for the suggestion to keep showing
    -- either way. AHQuickShared.AddBoxedTooltipLine now merges this
    -- module's box into AH QuickMail's/QuickVendor's own box for the same
    -- item (same tooltip-refresh pass) rather than drawing a second,
    -- competing one, so showing both is no longer redundant screen space.

    -- User asked to stop seeing suggestions for this specific item (the
    -- toggle-ignore key, or the Ignored Items list in Options) - reversible,
    -- not a permanent exclusion, see header comment.
    if db.ignored[itemID] then return end

    local bag, slot = FindOwnedBagSlot(itemID)
    if not bag then return end -- not in your own bags - no opinion (vendor stock, AH listing, someone else's gear, etc.)

    local name, _, _, _, itemMinLevel, _, _, _, equipLoc, _, sellPrice, itemClassID, itemSubClassID, bindType = GetItemInfo(link)
    if not name then
        -- Item data isn't cached yet (common for something you haven't
        -- inspected before this session) - GetItemInfo returns nothing
        -- until the server responds, and nothing re-runs this postcall
        -- just because that arrives a moment later unless something asks
        -- it to. Retry once the data actually lands, instead of silently
        -- never showing a suggestion for whatever happened to be
        -- uncached the first time it was hovered.
        RetryOnItemInfoReceived(itemID)
        return
    end

    -- Checked regardless of which branch below applies, or whether either
    -- fires at all - "this itemID recently failed to sell" is true or not
    -- independent of whether it's currently a useful upgrade or has resale
    -- value, so it's not nested inside either suggestion path.
    AddUnsoldReturnLine(tooltip, itemID, sellPrice)

    local key = GetBindingKey("AHQUICKVENDOR_TOGGLEFLAG")
    local slotIDs = equipLoc and equipLoc ~= "" and GetCandidateSlotIDs(equipLoc)

    if slotIDs then
        -- Real equippable gear - compare it against what's equipped. Used
        -- to just `return` (show nothing) when it WAS a useful upgrade -
        -- now shows a neutral "Worth keeping" value line instead, per the
        -- user's ask to always see vendor/auction value, not just on
        -- items worth selling.
        local notUseful = IsNotUsefulUpgrade(link, equipLoc, itemClassID, itemSubClassID, itemMinLevel)
        AddSuggestionLine(tooltip, IsBagItemBound(bag, slot, bindType), key, link, itemID, sellPrice, not notUseful)
    else
        -- Non-gear (trade goods, consumables, junk, tabards, bags, etc.) -
        -- there's no "upgrade" concept here, just a nudge to flag it one way
        -- or the other if it's actually sellable. Already excluded above:
        -- anything already flagged for mail/vendor. Excluded here: quest
        -- items, and anything with no value by EITHER route - vendor or
        -- Auction House. "No known merchants" items (sellPrice 0, like
        -- crafting-bundle crates and some BoP-adjacent world drops) used to
        -- be skipped entirely here even when Auctionator/Auctioneer showed
        -- real AH market data for them - vendoring isn't the only way an
        -- item can be worth flagging.
        if itemClassID == QUEST_ITEM_CLASS_ID then return end
        local hasVendorValue = sellPrice and sellPrice > 0
        local marketPrice = AHQuickShared.GetMarketPrice and AHQuickShared.GetMarketPrice(link, itemID)
        local hasMarketValue = marketPrice and marketPrice > 0
        if not hasVendorValue and not hasMarketValue then return end
        AddSuggestionLine(tooltip, IsBagItemBound(bag, slot, bindType), key, link, itemID, sellPrice)
    end
end

-- Real body, assigned now that OnTooltipItem exists above for it to call
-- back into. One reusable watcher frame - re-registering/reassigning its
-- handler on each call is fine, since only whichever item is CURRENTLY
-- under the cursor when the data lands actually matters (the GameTooltip/
-- link check below discards a stale callback for an item the player has
-- since moved on from).
local itemInfoWatcher
RetryOnItemInfoReceived = function(itemID)
    if not itemInfoWatcher then
        itemInfoWatcher = CreateFrame("Frame")
    end
    itemInfoWatcher:RegisterEvent("GET_ITEM_INFO_RECEIVED")
    itemInfoWatcher:SetScript("OnEvent", function(self, event, receivedID, success)
        if receivedID ~= itemID then return end
        self:UnregisterEvent("GET_ITEM_INFO_RECEIVED")
        if success and GameTooltip:IsShown() then
            local _, curLink = GameTooltip:GetItem()
            if curLink and GetItemIDFromLink(curLink) == itemID then
                OnTooltipItem(GameTooltip)
            end
        end
    end)
end

if TooltipDataProcessor and TooltipDataProcessor.AddTooltipPostCall and Enum and Enum.TooltipDataType then
    TooltipDataProcessor.AddTooltipPostCall(Enum.TooltipDataType.Item, function(tooltip)
        if tooltip == GameTooltip then OnTooltipItem(tooltip) end
    end)
elseif GameTooltip.HasScript and GameTooltip:HasScript("OnTooltipSetItem") then
    GameTooltip:HookScript("OnTooltipSetItem", OnTooltipItem)
end

-- ---------------------------------------------------------------------------
-- Toggle-ignore keybind (default INSERT - works anywhere, same pattern as
-- AH QuickMail's/QuickVendor's own toggle-flag keys). Reversible: pressing
-- it again on an already-ignored item un-ignores it.
-- ---------------------------------------------------------------------------
function AHQuickSuggest_ToggleIgnoreHoveredKey()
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

    if db.ignored[itemID] then
        db.ignored[itemID] = nil
        print(PREFIX .. ("No longer ignoring suggestions for %s."):format(link))
    else
        db.ignored[itemID] = true
        print(PREFIX .. ("Ignoring suggestions for %s - press this key again (or remove it from the Ignored Items list in Options) to see suggestions for it again."):format(link))
    end
    if RefreshIgnoredList then RefreshIgnoredList() end
end

BINDING_HEADER_AHQUICKSUGGEST = "AH QuickSuggest"
BINDING_NAME_AHQUICKSUGGEST_TOGGLEIGNORE = "Ignore/Un-ignore Suggestions for Hovered Item"

local suggestBindLoader = CreateFrame("Frame")
suggestBindLoader:RegisterEvent("PLAYER_LOGIN")
suggestBindLoader:SetScript("OnEvent", function()
    if rootDB.defaultBindSet then return end
    rootDB.defaultBindSet = true
    if not GetBindingKey("AHQUICKSUGGEST_TOGGLEIGNORE") then
        SetBinding("INSERT", "AHQUICKSUGGEST_TOGGLEIGNORE")
        SaveBindings(GetCurrentBindingSet())
        print(PREFIX .. "Keybind set: hover any item and press INSERT to ignore/un-ignore suggestions for it. Change it anytime under Key Bindings > AH QuickSuggest, or this addon's Options panel.")
    end
end)

-- ---------------------------------------------------------------------------
-- Options panel (registered as its own sub-entry under AH QuickPost's
-- category, same pattern as AH QuickMail's/AH QuickVendor's).
-- ---------------------------------------------------------------------------
local AddHelpText = AHQuickShared.AddHelpText
local AddSeparator = AHQuickShared.AddSeparator

local function CaptureKeyLabel(key)
    return key or "Not Bound"
end

local function CountIgnored()
    local n = 0
    for _ in pairs(db.ignored) do n = n + 1 end
    return n
end

local function CountUnsoldReturns()
    local n = 0
    for _ in pairs(db.unsoldReturns) do n = n + 1 end
    return n
end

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
    subtitle:SetText("Adds a bold, boxed tooltip line to items in your own bags - 'Vendor it' or 'Auction House' when it's not worth keeping, 'Worth keeping' (value shown for reference, no action) when it is - styled the same as AH QuickMail's/QuickVendor's own flagged lines. For equippable gear, whether it's a useful upgrade over what you already have equipped decides which of those two shows (a heuristic - item level and stats compared to your current gear - not a guarantee). For everything else (trade goods, consumables, junk, etc.), there's no upgrade concept, so it always shows a sell suggestion for anything sellable that isn't flagged yet. Always worth a second look before selling something valuable. An Auction House value also shows how it compares to the vendor price (+/- gold) whenever Auctionator, Auctioneer, or AH QuickPost's own live price scan already has data for that item - falls back to just the vendor price alone when that data isn't available yet. Separately, if a posted auction expires unsold and Blizzard mails the item back to you, its tooltip gets a 'Didn't sell last time' note once you take it from the mailbox - purely a nudge to consider vendoring it, never a restriction on auctioning it again. Don't want a line (or that note) on a specific item? Hover it and press the ignore key below - reversible any time.")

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

    -- Ignore key: same capture-UI pattern as AH QuickMail's/QuickVendor's
    -- own flag-key controls.
    local keyLabel = panel:CreateFontString(nil, "ARTWORK", "GameFontNormal")
    keyLabel:SetPoint("TOPLEFT", toggleSep, "BOTTOMLEFT", 0, -16)
    keyLabel:SetText("Ignore key:")

    local keyButton = CreateFrame("Button", nil, panel, "UIPanelButtonTemplate")
    keyButton:SetSize(160, 24)
    keyButton:SetPoint("LEFT", keyLabel, "RIGHT", 12, 0)
    keyButton:SetText(CaptureKeyLabel(GetBindingKey("AHQUICKSUGGEST_TOGGLEIGNORE")))

    local captureFrame = CreateFrame("Frame", nil, panel)
    captureFrame:Hide()
    captureFrame:EnableKeyboard(true)
    captureFrame:EnableMouse(true)
    captureFrame:SetPropagateKeyboardInput(false)

    local function StopCapture()
        captureFrame:Hide()
        keyButton:SetText(CaptureKeyLabel(GetBindingKey("AHQUICKSUGGEST_TOGGLEIGNORE")))
    end

    local function ApplyKey(key)
        local existing = GetBindingKey("AHQUICKSUGGEST_TOGGLEIGNORE")
        if existing then
            SetBinding(existing, nil)
        end
        SetBinding(key, "AHQUICKSUGGEST_TOGGLEIGNORE")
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

    local clearKeyButton = CreateFrame("Button", nil, panel, "UIPanelButtonTemplate")
    clearKeyButton:SetSize(70, 24)
    clearKeyButton:SetPoint("LEFT", keyButton, "RIGHT", 8, 0)
    clearKeyButton:SetText("Clear")
    clearKeyButton:SetScript("OnClick", function()
        local existing = GetBindingKey("AHQUICKSUGGEST_TOGGLEIGNORE")
        if existing then
            SetBinding(existing, nil)
            SaveBindings(GetCurrentBindingSet())
        end
        StopCapture()
    end)

    local keyHelp = AddHelpText(panel, keyLabel,
        "Hover any item, anywhere, and press this key to ignore or un-ignore suggestions for it specifically - reversible any time, here or with the same key.",
        keyButton)

    local keySep = AddSeparator(panel, keyHelp)

    local ignoredLabel = panel:CreateFontString(nil, "ARTWORK", "GameFontNormal")
    ignoredLabel:SetPoint("TOPLEFT", keySep, "BOTTOMLEFT", 0, -16)
    ignoredLabel:SetText(("Ignored items (this profile): %d"):format(CountIgnored()))

    local clearAllButton = CreateFrame("Button", nil, panel, "UIPanelButtonTemplate")
    clearAllButton:SetSize(140, 24)
    clearAllButton:SetPoint("LEFT", ignoredLabel, "RIGHT", 12, 0)
    clearAllButton:SetText("Clear All Ignores")

    -- The ignored list itself now lives in its own fixed-height nested
    -- scroll box (see AHQuickShared.BuildFlaggedItemsSection), so this no
    -- longer needs to grow with the ignored count like it used to.
    local CONTENT_HEIGHT = 520
    local function UpdateContentHeight()
        SetContentHeight(CONTENT_HEIGHT)
    end

    StaticPopupDialogs["AHQUICKSUGGEST_CLEAR_IGNORES"] = {
        text = "Clear all %d ignored item(s) for profile '%s'? Suggestions can show again for all of them.",
        button1 = "Clear",
        button2 = "Cancel",
        OnAccept = function()
            wipe(db.ignored)
            ignoredLabel:SetText(("Ignored items (this profile): %d"):format(CountIgnored()))
            if RefreshIgnoredList then RefreshIgnoredList() end
            UpdateContentHeight()
            print(PREFIX .. "Cleared all ignored items for this profile.")
        end,
        timeout = 0, whileDead = true, hideOnEscape = true, preferredIndex = 3,
    }
    clearAllButton:SetScript("OnClick", function()
        StaticPopup_Show("AHQUICKSUGGEST_CLEAR_IGNORES", CountIgnored(), AHQuickShared.GetActiveProfileName())
    end)

    local ignoredHelp = panel:CreateFontString(nil, "ARTWORK", "GameFontDisableSmall")
    ignoredHelp:SetPoint("TOPLEFT", ignoredLabel, "BOTTOMLEFT", 0, -10)
    ignoredHelp:SetWidth(520)
    ignoredHelp:SetJustifyH("LEFT")
    ignoredHelp:SetText("Ignoring belongs to this profile, not any one character. Remove an item here (or press the ignore key on it again) to see suggestions for it once more.")

    local ignoredListBottom
    ignoredListBottom, RefreshIgnoredList = AHQuickShared.BuildFlaggedItemsSection(panel, ignoredHelp, {
        displayName = "AH QuickSuggest",
        getFlagged = function() return db.ignored end,
        setFlag = function(itemID, value)
            if value then db.ignored[itemID] = true else db.ignored[itemID] = nil end
        end,
        afterChange = function()
            ignoredLabel:SetText(("Ignored items (this profile): %d"):format(CountIgnored()))
            UpdateContentHeight()
        end,
    })

    local unsoldSep = AddSeparator(panel, ignoredListBottom)

    local unsoldLabel = panel:CreateFontString(nil, "ARTWORK", "GameFontNormal")
    unsoldLabel:SetPoint("TOPLEFT", unsoldSep, "BOTTOMLEFT", 0, -16)
    local function RefreshUnsoldLabel()
        unsoldLabel:SetText(("Items with a recent unsold-auction return (this profile): %d"):format(CountUnsoldReturns()))
    end
    RefreshUnsoldLabel()

    local clearUnsoldButton = CreateFrame("Button", nil, panel, "UIPanelButtonTemplate")
    clearUnsoldButton:SetSize(140, 24)
    clearUnsoldButton:SetPoint("LEFT", unsoldLabel, "RIGHT", 12, 0)
    clearUnsoldButton:SetText("Clear Tracking")

    StaticPopupDialogs["AHQUICKSUGGEST_CLEAR_UNSOLD"] = {
        text = "Clear unsold-auction-return tracking for all %d item(s) in profile '%s'? The 'Didn't sell last time' tooltip note won't show for any of them until a new one is detected.",
        button1 = "Clear",
        button2 = "Cancel",
        OnAccept = function()
            wipe(db.unsoldReturns)
            RefreshUnsoldLabel()
            print(PREFIX .. "Cleared unsold-auction-return tracking for this profile.")
        end,
        timeout = 0, whileDead = true, hideOnEscape = true, preferredIndex = 3,
    }
    clearUnsoldButton:SetScript("OnClick", function()
        StaticPopup_Show("AHQUICKSUGGEST_CLEAR_UNSOLD", CountUnsoldReturns(), AHQuickShared.GetActiveProfileName())
    end)

    local unsoldHelp = AddHelpText(panel, unsoldLabel,
        "When a posted auction expires unsold, Blizzard mails the item back to you - once you take it from the mailbox, its tooltip gets a 'Didn't sell last time' note (orange, same box style as a Flagged/Suggestion line) so you can consider vendoring it instead. Purely informational - you can still auction it again any time. Dismiss the note for a specific item the same way as any other suggestion: hover it and press the ignore key above.",
        unsoldLabel)

    local saveButton = CreateFrame("Button", nil, bottomBar, "UIPanelButtonTemplate")
    saveButton:SetSize(140, 26)
    saveButton:SetPoint("BOTTOMRIGHT", bottomBar, "BOTTOMRIGHT", -8, 5)
    saveButton:SetText("Save Settings")
    saveButton:SetScript("OnClick", function()
        print(PREFIX .. ("Settings saved to profile '%s' (character %s)."):format(AHQuickShared.GetActiveProfileName(), AHQuickShared.myCharKey))
    end)
    saveButton:HookScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        GameTooltip:SetText("The toggle and ignore list above already save as you set them - this just confirms it in chat.", nil, nil, nil, nil, true)
        GameTooltip:Show()
    end)
    saveButton:HookScript("OnLeave", function() GameTooltip:Hide() end)

    local function RefreshAll()
        RefreshProfiles()
        RefreshToggleButton()
        keyButton:SetText(CaptureKeyLabel(GetBindingKey("AHQUICKSUGGEST_TOGGLEIGNORE")))
        ignoredLabel:SetText(("Ignored items (this profile): %d"):format(CountIgnored()))
        RefreshIgnoredList()
        RefreshUnsoldLabel()
        UpdateContentHeight()
    end
    outerPanel:SetScript("OnShow", RefreshAll)
    RefreshPanel = RefreshAll -- lets AHQuickShared.OnProfileChanged (registered at file top) refresh this panel's own controls too, from any panel/slash command that changed the profile

    UpdateContentHeight()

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
-- `/qs debug` - prints exactly why the hovered item did or didn't get a
-- suggestion, using the real IsNotUsefulUpgrade/EvaluateSuggestion logic
-- (via IsNotUsefulUpgrade's optional debugOut table) rather than a second,
-- separately-maintained copy of the decision - added after two separate
-- "still not seeing a suggestion" reports that turned out to need exact
-- numbers (what's actually equipped in each slot, what each side scored) to
-- diagnose, rather than guessing from a tooltip screenshot each time.
-- ---------------------------------------------------------------------------
local function PrintItemDebug()
    if not (GameTooltip and GameTooltip:IsShown()) then
        print(WARN .. "Hover an item first, then type /qs debug.")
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
    local name, _, _, _, itemMinLevel, _, _, _, equipLoc, _, sellPrice, itemClassID, itemSubClassID, bindType = GetItemInfo(link)
    if not name then
        print(WARN .. "Item data isn't cached yet - hover it again in a moment and retry.")
        return
    end

    print(PREFIX .. ("Debug: %s (id %d)"):format(name, itemID))
    local bag, slot = FindOwnedBagSlot(itemID)
    print(("  In your bags: %s | ignored: %s | equipLoc: %s | min level: %d | sell price: %s"):format(
        bag and "yes" or "no (no opinion without this)", tostring(db.ignored[itemID] or false),
        (equipLoc and equipLoc ~= "") and equipLoc or "(none)", itemMinLevel or 0, FormatMoneyAbs(sellPrice or 0)))
    if bag then
        print(("  Bound to you right now: %s"):format(tostring(IsBagItemBound(bag, slot, bindType))))
    end
    if AHQuickShared.IsItemFlagged then
        print(("  Flagged - mail: %s | vendor: %s | auction: %s | combined: %s"):format(
            tostring(AHQuickShared.IsItemFlagged("mail", itemID)), tostring(AHQuickShared.IsItemFlagged("vendor", itemID)),
            tostring(AHQuickShared.IsItemFlagged("auction", itemID)), tostring(AHQuickShared.IsItemFlagged("mailauction", itemID))))
    end
    print(("  Unsold-auction-return count: %d"):format(db.unsoldReturns[itemID] or 0))

    local debugOut = {}
    local notUseful = IsNotUsefulUpgrade(link, equipLoc, itemClassID, itemSubClassID, itemMinLevel, debugOut)

    if not debugOut.slotIDs then
        print("  Not an equip-comparable slot type - the non-gear suggestion path applies instead (sell/market value only).")
        local marketPrice = AHQuickShared.GetMarketPrice and AHQuickShared.GetMarketPrice(link, itemID)
        print(("  Quest item: %s | vendor value: %s | market value: %s"):format(
            tostring(itemClassID == QUEST_ITEM_CLASS_ID), tostring(sellPrice and sellPrice > 0),
            tostring(marketPrice and marketPrice > 0)))
        return
    end

    print(("  My stat focus: %s | my armor type: %s"):format(tostring(debugOut.focus), tostring(debugOut.myArmorType)))
    if debugOut.slotDetails then
        for i, entry in ipairs(debugOut.slotDetails) do
            if entry.empty then
                print(("  Candidate slot %d: empty"):format(i))
            else
                print(("  Candidate slot %d: %s (score %.1f)"):format(i, entry.link, entry.score))
            end
        end
    end
    if debugOut.myScore then
        print(("  This item's score: %.1f | comparison baseline: %.1f | must score below: %.1f (margin %.0f%%)"):format(
            debugOut.myScore, debugOut.equippedScore or 0, debugOut.threshold or 0, UPGRADE_MARGIN * 100))
    end
    print(("  Verdict: %s%s"):format(
        notUseful and "NOT a useful upgrade - 'Suggestion: Vendor it/Auction House' should show"
            or "IS a useful upgrade - 'Worth keeping' (value info only, no action) should show",
        debugOut.reason and (" (" .. debugOut.reason .. ")") or ""))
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

    elseif cmd == "debug" then
        PrintItemDebug()

    else
        print(PREFIX .. "Commands: /qs on | off | options | debug")
        print(PREFIX .. "Hover gear in your own bags - a short suggestion line appears on its tooltip if it isn't a useful upgrade over what you have equipped.")
        print(PREFIX .. "An item mailed back from an expired, unsold auction also gets a 'Didn't sell last time' note once taken from the mailbox - a nudge to consider vendoring it, not a restriction on auctioning it again.")
        print(PREFIX .. ("Press %s on a hovered item to ignore/un-ignore suggestions for it specifically."):format(GetBindingKey("AHQUICKSUGGEST_TOGGLEIGNORE") or "(unbound - set one in Options)"))
    end
end
