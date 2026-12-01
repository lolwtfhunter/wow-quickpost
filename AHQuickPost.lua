-- AH QuickPost: hover an item and press a key to post it to the Auction House
-- immediately. Prices come from Auctionator or Auctioneer when installed,
-- and from this addon's own live Auction House scan otherwise - no other
-- addon is required for AH QuickPost to work.

-- Settings convention (keep this true in every future edit): only ever
-- initialize a field with `db.x = db.x or default`, never `db.x = default`
-- or `AHQuickPostDB = {}` outright, so a saved value is never silently
-- replaced by a reload or an addon update that adds something new.
AHQuickPostDB = AHQuickPostDB or {}
local rootDB = AHQuickPostDB

-- Profiles: named sets of settings (duration/undercut/BoE+reagent
-- overrides) kept account-wide, so a profile's settings are identical and
-- *live* for every character assigned to it - edit one and every
-- character on that profile sees the change immediately, no relog
-- needed. Each character is assigned to exactly one profile at a time
-- (rootDB.charProfile), and that assignment can be set for ANY character
-- name from the Options panel, not only the one currently logged in,
-- since this is account-wide data regardless of which character is
-- online right now.
rootDB.profiles = rootDB.profiles or {}
rootDB.defaultProfile = rootDB.defaultProfile or "Default" -- profile a brand-new (never-assigned) character starts on
rootDB.charProfile = rootDB.charProfile or {}               -- ["Name-Realm"] = profile name
rootDB.knownChars = rootDB.knownChars or {}                 -- ["Name-Realm"] = true, auto-tracked on login, for the Options panel's character list

local function CharKey(name, realm)
    name = name or UnitName("player") or "?"
    realm = realm or GetRealmName() or "?"
    return name .. "-" .. realm
end

local myCharKey = CharKey()
rootDB.knownChars[myCharKey] = true

local activeProfileName = rootDB.charProfile[myCharKey]
if not activeProfileName or not rootDB.profiles[activeProfileName] then
    activeProfileName = rootDB.defaultProfile
    rootDB.charProfile[myCharKey] = activeProfileName
end
rootDB.profiles[activeProfileName] = rootDB.profiles[activeProfileName] or {}
local db = rootDB.profiles[activeProfileName]

-- One-time migration: versions before profiles existed stored these
-- fields directly on rootDB. Fold any into this character's now-active
-- profile once, so nobody's existing configuration resets on update.
if db.duration == nil then db.duration = rootDB.duration end
if db.undercut == nil then db.undercut = rootDB.undercut end
if db.durationBoE == nil then db.durationBoE = rootDB.durationBoE end
if db.durationReagent == nil then db.durationReagent = rootDB.durationReagent end

db.duration = db.duration or 2    -- 1/2/3 => short/medium/long tier; the "medium" tier is 8 hours on this client's Forever flavor (see GetDurationLabels/IsForeverFlavor below) - that's the intended default
db.undercut = db.undercut or 1    -- copper to undercut the last scanned price by
-- db.durationBoE / db.durationReagent: optional per-category overrides for
-- Bind on Equip gear/weapons and crafting reagents, respectively. Left nil
-- (unset) by default, meaning "use db.duration" - see ResolveDuration below.

local function GetActiveProfileName()
    return rootDB.charProfile[myCharKey]
end

local function GetProfileNames()
    local names = {}
    for name in pairs(rootDB.profiles) do
        table.insert(names, name)
    end
    table.sort(names)
    return names
end

-- Switches THIS character to profileName, creating it (with default
-- settings) first if it doesn't exist yet. Reassigns the `db` upvalue
-- directly (not through a wrapper table) so every function below that
-- closes over `db` - pricing, posting, the options panel, slash commands -
-- sees the new profile's settings instantly, with no /reload needed.
local function SwitchProfile(profileName)
    rootDB.profiles[profileName] = rootDB.profiles[profileName] or {}
    rootDB.charProfile[myCharKey] = profileName
    db = rootDB.profiles[profileName]
    db.duration = db.duration or 2
    db.undercut = db.undercut or 1
end

-- Assigns profileName to charKey without requiring that character to be
-- logged in - rootDB is account-wide, so this just writes an entry that
-- character's own login will read later. If charKey happens to be this
-- character, switches immediately instead.
local function AssignProfileToCharacter(charKey, profileName)
    rootDB.profiles[profileName] = rootDB.profiles[profileName] or {}
    if charKey == myCharKey then
        SwitchProfile(profileName)
    else
        rootDB.charProfile[charKey] = profileName
    end
end

-- Deletes a profile, moving any character (including this one) that was
-- assigned to it back onto the default profile. Refuses to delete the
-- last remaining profile - there must always be at least one.
local function DeleteProfile(profileName)
    local names = GetProfileNames()
    if #names <= 1 then
        return false, "can't delete the only profile"
    end
    rootDB.profiles[profileName] = nil
    if rootDB.defaultProfile == profileName then
        for _, n in ipairs(names) do
            if n ~= profileName then
                rootDB.defaultProfile = n
                break
            end
        end
    end
    for charKey, assigned in pairs(rootDB.charProfile) do
        if assigned == profileName then
            rootDB.charProfile[charKey] = rootDB.defaultProfile
        end
    end
    SwitchProfile(GetActiveProfileName()) -- keeps `db` valid whether or not this character was on the deleted profile
    return true
end

-- Renames a profile in place. Doesn't need to touch `db` at all - the
-- settings table itself doesn't move, only the key it's stored under, so
-- any character currently on it (including this one) keeps reading the
-- exact same table under its new name with no further bookkeeping.
local function RenameProfile(oldName, newName)
    if not rootDB.profiles[oldName] then
        return false, "no such profile"
    end
    if not newName or newName == "" then
        return false, "new name can't be empty"
    end
    if newName == oldName then
        return true
    end
    if rootDB.profiles[newName] then
        return false, "a profile named '" .. newName .. "' already exists"
    end
    rootDB.profiles[newName] = rootDB.profiles[oldName]
    rootDB.profiles[oldName] = nil
    if rootDB.defaultProfile == oldName then
        rootDB.defaultProfile = newName
    end
    for charKey, assigned in pairs(rootDB.charProfile) do
        if assigned == oldName then
            rootDB.charProfile[charKey] = newName
        end
    end
    return true
end

local PREFIX = "|cff33ff99AH QuickPost:|r "
local WARN = "|cffffcc00AH QuickPost:|r "
local ERR = "|cffff4444AH QuickPost:|r "

-- ---------------------------------------------------------------------------
-- Bag API shim: old clients expose GetContainerNumSlots/GetContainerItemInfo/
-- PickupContainerItem as globals; unified-client builds moved these onto
-- C_Container with a different GetContainerItemInfo return shape.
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

-- Rather than assuming only bags 0..NUM_BAG_SLOTS exist, probe every index
-- in the known container range and keep only the ones that actually report
-- slots for this character right now - covers the backpack, every equipped
-- bag, the Reagent Bag, and anything else at one of these indices,
-- regardless of name or expansion.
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

local function GetItemIDFromLink(link)
    if not link then return nil end
    if C_Item and C_Item.GetItemInfoInstant then
        return C_Item.GetItemInfoInstant(link)
    end
    return GetItemInfoInstant(link)
end

-- Falls back to deriving itemID from the slot's hyperlink if the container
-- API's own itemID field comes back empty, hedging against this client's
-- container-info compatibility shim not fully populating it.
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

local function GetItemClassID(link)
    if C_Item and C_Item.GetItemInfo then
        return select(12, C_Item.GetItemInfo(link))
    end
    return select(12, GetItemInfo(link))
end

local ITEM_BIND_ON_EQUIP = 2 -- Enum.ItemBind.OnEquip / LE_ITEM_BIND_ON_EQUIP

local function IsBindOnEquip(link)
    local bindType
    if C_Item and C_Item.GetItemInfo then
        bindType = select(14, C_Item.GetItemInfo(link))
    else
        bindType = select(14, GetItemInfo(link))
    end
    return bindType == ITEM_BIND_ON_EQUIP
end

local function IsCraftingReagent(link)
    local isReagent
    if C_Item and C_Item.GetItemInfo then
        isReagent = select(17, C_Item.GetItemInfo(link))
    else
        isReagent = select(17, GetItemInfo(link))
    end
    return isReagent and true or false
end

-- ---------------------------------------------------------------------------
-- Posting API detection. This client runs the modern Auction House UI
-- (AuctionHouseFrame, with Auctionator skinning it to look like the old
-- tabbed window) so C_AuctionHouse.PostItem/PostCommodity is the real path;
-- the old StartAuction/PostAuction globals are kept as a fallback only.
-- ---------------------------------------------------------------------------
local NewAH = C_AuctionHouse and type(C_AuctionHouse.PostItem) == "function" and type(C_AuctionHouse.PostCommodity) == "function"

local OldPostFunc, OldPostFuncName
if type(StartAuction) == "function" then
    OldPostFuncName = "StartAuction"
    OldPostFunc = function(bid, buyout, duration, stackSize, numStacks)
        return StartAuction(bid, buyout, duration, stackSize, numStacks)
    end
elseif type(PostAuction) == "function" then
    OldPostFuncName = "PostAuction"
    OldPostFunc = function(bid, buyout, duration, stackSize, numStacks)
        return PostAuction(bid, buyout, duration, stackSize, numStacks, true)
    end
end

local function IsAHOpen()
    return (AuctionHouseFrame and AuctionHouseFrame:IsShown())
        or (AuctionFrame and AuctionFrame:IsShown())
end

-- ---------------------------------------------------------------------------
-- Timer helper, used only for the live price scan below (posting itself
-- always stays synchronous with a real click/keypress - see PostSingleEntry).
-- ---------------------------------------------------------------------------
local After
do
    local pending = {}
    local ticker = CreateFrame("Frame")
    ticker:Hide()
    ticker:SetScript("OnUpdate", function(self, elapsed)
        for i = #pending, 1, -1 do
            local t = pending[i]
            t.remaining = t.remaining - elapsed
            if t.remaining <= 0 then
                table.remove(pending, i)
                t.func()
            end
        end
        if #pending == 0 then self:Hide() end
    end)
    After = function(delay, func)
        if C_Timer and C_Timer.After then
            C_Timer.After(delay, func)
            return
        end
        table.insert(pending, { remaining = delay, func = func })
        ticker:Show()
    end
end

-- ---------------------------------------------------------------------------
-- Standalone live price scan: queries the Auction House directly for an
-- item's current cheapest listing, so AH QuickPost works with no other
-- pricing addon installed. Scans are inherently async (the server has to
-- answer), so results are cached and kicked off speculatively on hover (see
-- the tooltip hook below); if nothing's cached yet when the post key is
-- pressed, a scan is started and the player is asked to press again
-- shortly rather than failing outright. Mirrors Auctionator's own
-- (working) search calls: C_AuctionHouse.SendSearchQuery/SendSellSearchQuery,
-- read back via GetItemKeyInfo/GetCommoditySearchResultInfo/
-- GetItemSearchResultInfo.
-- ---------------------------------------------------------------------------
local priceCache = {}       -- [itemID] = { price = copper, time = GetTime() }
local pendingScans = {}     -- [itemID] = true while a scan is in flight
local CACHE_LIFETIME = 120  -- seconds

local function CacheScannedPrice(itemID, price)
    if price and price > 0 then
        priceCache[itemID] = { price = price, time = GetTime() }
    end
end

local function GetCachedLivePrice(itemID)
    local entry = priceCache[itemID]
    if entry and (GetTime() - entry.time) < CACHE_LIFETIME then
        return entry.price
    end
    return nil
end

local scanFrame
if NewAH then
    scanFrame = CreateFrame("Frame")
    scanFrame:RegisterEvent("ITEM_SEARCH_RESULTS_UPDATED")
    scanFrame:RegisterEvent("COMMODITY_SEARCH_RESULTS_UPDATED")
    scanFrame:SetScript("OnEvent", function(self, event, arg1)
        if event == "COMMODITY_SEARCH_RESULTS_UPDATED" then
            local itemID = arg1
            if not itemID or not pendingScans[itemID] then return end
            if not C_AuctionHouse.HasFullCommoditySearchResults(itemID) then return end
            pendingScans[itemID] = nil
            local qty = C_AuctionHouse.GetCommoditySearchResultsQuantity(itemID)
            if qty and qty > 0 then
                local result = C_AuctionHouse.GetCommoditySearchResultInfo(itemID, 1)
                if result then
                    CacheScannedPrice(itemID, result.unitPrice)
                end
            end
        elseif event == "ITEM_SEARCH_RESULTS_UPDATED" then
            local itemKey = arg1
            local itemID = itemKey and itemKey.itemID
            if not itemID or not pendingScans[itemID] then return end
            if not C_AuctionHouse.HasFullItemSearchResults(itemKey) then return end
            pendingScans[itemID] = nil
            local qty = C_AuctionHouse.GetItemSearchResultsQuantity(itemKey)
            if qty and qty > 0 then
                local result = C_AuctionHouse.GetItemSearchResultInfo(itemKey, 1)
                if result then
                    local price = (result.buyoutAmount and result.buyoutAmount > 0) and result.buyoutAmount or result.bidAmount
                    CacheScannedPrice(itemID, price)
                end
            end
        end
    end)
end

-- Item key info isn't always cached client-side the first time an item is
-- seen - retry briefly rather than giving up on the very first attempt.
local function StartLiveScan(itemID)
    if not (NewAH and C_AuctionHouse.GetItemKeyInfo) then return end
    if pendingScans[itemID] or GetCachedLivePrice(itemID) then return end

    local itemKey = C_AuctionHouse.MakeItemKey(itemID)
    local attempts = 0

    local function TrySend()
        attempts = attempts + 1
        local ok, info = pcall(C_AuctionHouse.GetItemKeyInfo, itemKey)
        if ok and info then
            pendingScans[itemID] = true
            if info.isCommodity then
                pcall(C_AuctionHouse.SendSearchQuery, itemKey, { { sortOrder = 0, reverseSort = false } }, true)
            else
                local sendFunc = C_AuctionHouse.SendSellSearchQuery or C_AuctionHouse.SendSearchQuery
                pcall(sendFunc, itemKey, { { sortOrder = 4, reverseSort = false } }, true)
            end
        elseif attempts < 10 then
            After(0.2, TrySend)
        end
    end

    TrySend()
end

-- Speculative prefetch: kick off a scan as soon as you hover an item that
-- has no price yet, so it's often already cached by the time you decide to
-- press the post key. No tooltip text is added - this only runs in the
-- background.
local function OnHoverItem(tt)
    if not IsAHOpen() then return end
    local _, link = tt:GetItem()
    if not link then return end
    local itemID = GetItemIDFromLink(link)
    if not itemID then return end
    StartLiveScan(itemID)
end

if TooltipDataProcessor and TooltipDataProcessor.AddTooltipPostCall and Enum and Enum.TooltipDataType then
    TooltipDataProcessor.AddTooltipPostCall(Enum.TooltipDataType.Item, function(tooltip)
        if tooltip == GameTooltip then OnHoverItem(tooltip) end
    end)
elseif GameTooltip.HasScript and GameTooltip:HasScript("OnTooltipSetItem") then
    GameTooltip:HookScript("OnTooltipSetItem", OnHoverItem)
end

-- ---------------------------------------------------------------------------
-- Money formatting: gold/silver/copper text, not raw copper numbers.
-- ---------------------------------------------------------------------------
local function FormatMoney(copper)
    copper = math.max(0, math.floor(copper or 0))
    local gold = math.floor(copper / 10000)
    local silver = math.floor((copper % 10000) / 100)
    local cop = copper % 100
    local parts = {}
    if gold > 0 then table.insert(parts, gold .. "g") end
    if gold > 0 or silver > 0 then table.insert(parts, silver .. "s") end
    table.insert(parts, cop .. "c")
    return table.concat(parts, " ")
end

-- ---------------------------------------------------------------------------
-- Pricing: Auctionator's last-scanned price first, Auctioneer's market value
-- next, this addon's own live AH scan last (see above) - whichever is
-- available returns a single per-unit copper price, which we then undercut.
--
-- Retail/Cata require whole-silver bid/buyout/unit-price values and silently
-- reject odd copper amounts; this client's "Forever" flavor does not
-- (confirmed by Auctionator's own NormalizePrice, which explicitly skips
-- rounding when Auctionator.Constants.IsForever is true) - so only round to
-- silver as a fallback for other flavors.
-- ---------------------------------------------------------------------------
-- Detected the same way Auctionator itself derives Auctionator.Constants.IsForever
-- (Source\Constants\Main.lua: `build >= 16000 and build < 20000`, where build is
-- select(4, GetBuildInfo()), i.e. the TOC interface version) - done directly here
-- instead of reading Auctionator's constant so flavor detection, and anything
-- that depends on it (duration labels, price rounding), still works correctly
-- with neither Auctionator nor Auctioneer installed.
local function IsForeverFlavor()
    local build = select(4, GetBuildInfo())
    return build and build >= 16000 and build < 20000
end

-- The three duration tiers (enum values 1/2/3, unchanged) still map to the
-- same C_AuctionHouse.PostItem/PostCommodity duration parameter on every
-- flavor - but how many real hours each tier actually runs for differs.
-- Confirmed from Auctionator's own Config\Mixins\SellingAllItems.lua, which
-- relabels its duration radio buttons from 12/24/48 Hours to 2/8/24 Hours
-- specifically when Auctionator.Constants.IsForever is true, without
-- changing the underlying values it saves/sends.
local DURATION_LABELS_STANDARD = { "12h", "24h", "48h" }
local DURATION_LABELS_FOREVER = { "2h", "8h", "24h" }
local function GetDurationLabels()
    if IsForeverFlavor() then
        return DURATION_LABELS_FOREVER
    end
    return DURATION_LABELS_STANDARD
end

local function RoundToSilver(copper)
    local c = math.floor(copper / 100) * 100
    if c < 100 then c = 100 end
    return c
end

local function NormalizePrice(copper)
    if IsForeverFlavor() then
        return math.max(1, math.floor(copper))
    end
    return RoundToSilver(copper)
end

local function GetScannedPrice(link, itemID)
    if Auctionator and Auctionator.API and Auctionator.API.v1 and Auctionator.API.v1.GetAuctionPriceByItemLink then
        local ok, price = pcall(Auctionator.API.v1.GetAuctionPriceByItemLink, "AHQuickPost", link)
        if ok and price and price > 0 then
            return price, "Auctionator"
        end
    end
    if AucAdvanced and AucAdvanced.API and AucAdvanced.API.GetMarketValue then
        local ok, midpoint = pcall(AucAdvanced.API.GetMarketValue, link)
        if ok and midpoint and midpoint > 0 then
            return midpoint, "Auctioneer"
        end
    end
    if itemID then
        local cached = GetCachedLivePrice(itemID)
        if cached then
            return cached, "live scan"
        end
    end
    return nil, nil
end

local function UndercutPrice(price)
    local target = price - (db.undercut or 1)
    local normalized = NormalizePrice(target)
    if normalized >= price then
        -- Rounding (on non-Forever flavors) pushed it back up to/above the
        -- original price - step down one more unit so it's still an undercut.
        normalized = IsForeverFlavor() and (normalized - 1) or (normalized - 100)
    end
    local floor = IsForeverFlavor() and 1 or 100
    if normalized < floor then normalized = floor end
    return normalized
end

local function ComputePrice(link, itemID)
    local price, source = GetScannedPrice(link, itemID)
    if not price then
        return nil, nil, "no price data yet for this item"
    end
    return UndercutPrice(price), source
end

-- ---------------------------------------------------------------------------
-- Stack size: mirrors Auctionator's own logic (same config it already uses
-- for its Selling tab) instead of a separate setting to maintain - cap to
-- however many you're actually allowed to post of this item right now, then
-- to Auctionator's configured default quantity for that item class, if any.
-- ---------------------------------------------------------------------------
local function ComputeQuantity(entry)
    local postLimit = entry.count

    if NewAH and C_AuctionHouse.GetAvailablePostCount then
        local loc = ItemLocation:CreateFromBagAndSlot(entry.bag, entry.slot)
        if loc and loc:IsValid() then
            local ok, cap = pcall(C_AuctionHouse.GetAvailablePostCount, loc)
            if ok and type(cap) == "number" and cap > 0 then
                postLimit = math.min(postLimit, cap)
            end
        end
    end

    if Auctionator and Auctionator.Config and Auctionator.Config.Get
        and Auctionator.Config.Options and Auctionator.Config.Options.DEFAULT_QUANTITIES then
        local ok, settings = pcall(Auctionator.Config.Get, Auctionator.Config.Options.DEFAULT_QUANTITIES)
        if ok and settings then
            local classID = GetItemClassID(entry.link)
            local defaultQty = classID and settings[classID]
            if defaultQty and defaultQty > 0 then
                postLimit = math.min(postLimit, defaultQty)
            end
        end
    end

    return math.max(1, postLimit)
end

local function FindBagSlotForItem(itemID)
    for _, bag in ipairs(GetBagIndices()) do
        local slots = GetNumSlots(bag)
        if slots then
            for slot = 1, slots do
                local slotItemID, count, link = GetSlotInfo(bag, slot)
                if slotItemID == itemID and count and count > 0 then
                    return bag, slot, count, link
                end
            end
        end
    end
end

-- PostItem/PostCommodity return a `needsConfirmation` boolean: when true, the
-- auction isn't actually created yet, and ConfirmPostItem/ConfirmPostCommodity
-- must be called with the same arguments to finish it.
local function CallPostFunc(postFunc, confirmFunc, ...)
    local callOk, needsConfirmation = pcall(postFunc, ...)
    if not callOk then
        return false, needsConfirmation
    end
    if needsConfirmation then
        if not confirmFunc then
            return false, "requires confirmation but no confirm function is available"
        end
        local confirmOk, confirmErr = pcall(confirmFunc, ...)
        if not confirmOk then
            return false, confirmErr
        end
    end
    return true, nil
end

-- Bind on Equip gear/weapons and crafting reagents can each have their own
-- duration (e.g. always 24h for BoE gear, always 2h for reagents) instead of
-- the general duration - whichever override applies wins; otherwise falls
-- back to db.duration. BoE is checked first since the two categories are
-- practically mutually exclusive in normal play.
local function ResolveDuration(link)
    if db.durationBoE and IsBindOnEquip(link) then
        return db.durationBoE
    end
    if db.durationReagent and IsCraftingReagent(link) then
        return db.durationReagent
    end
    return db.duration
end

local function PostSingleEntry(entry)
    local unitPrice, source, reason = ComputePrice(entry.link, entry.itemID)
    if not unitPrice then
        return nil, nil, nil, reason
    end

    local quantity = ComputeQuantity(entry)
    local duration = ResolveDuration(entry.link)
    local ok, err, detail

    if NewAH then
        local loc = ItemLocation:CreateFromBagAndSlot(entry.bag, entry.slot)
        if not loc or not loc:IsValid() then
            ok, err = false, "item is no longer in that bag slot"
        else
            local status = C_AuctionHouse.GetItemCommodityStatus(loc)
            if status == Enum.ItemCommodityStatus.Commodity then
                ok, err = CallPostFunc(C_AuctionHouse.PostCommodity, C_AuctionHouse.ConfirmPostCommodity, loc, duration, quantity, unitPrice)
                detail = ("x%d @ %s each (commodity, via %s)"):format(quantity, FormatMoney(unitPrice), source)
            else
                -- Buyout-only (no bid), matching Auctionator's own default -
                -- a bid equal to the buyout may not be accepted.
                ok, err = CallPostFunc(C_AuctionHouse.PostItem, C_AuctionHouse.ConfirmPostItem, loc, duration, quantity, nil, unitPrice)
                detail = ("x%d @ %s buyout (via %s)"):format(quantity, FormatMoney(unitPrice), source)
            end
        end
    else
        ClearCursor()
        PickupSlot(entry.bag, entry.slot)
        ClickAuctionSellItemButton()
        ClearCursor()
        local totalPrice = NormalizePrice(unitPrice * quantity)
        ok, err = pcall(OldPostFunc, totalPrice, totalPrice, duration, quantity, 1)
        detail = ("x%d via %s @ %s total (via %s)"):format(quantity, OldPostFuncName, FormatMoney(totalPrice), source)
    end

    return ok, err, detail, nil
end

-- ---------------------------------------------------------------------------
-- Hover + keybind: hover an item and press the key (default END, or set
-- your own under Key Bindings, or in this addon's Options panel) to post it
-- immediately. Works regardless of which bag/bank/mail addon is showing the
-- item, since they all still use Blizzard's GameTooltip.
-- ---------------------------------------------------------------------------
function AHQuickPost_PostHoveredKey()
    if InCombatLockdown() then
        print(ERR .. "Can't post while in combat.")
        return
    end
    if not IsAHOpen() then
        print(ERR .. "Open the Auction House first.")
        return
    end
    if not (NewAH or OldPostFunc) then
        print(ERR .. "No posting API found on this client - can't post.")
        return
    end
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

    local bag, slot, count, foundLink = FindBagSlotForItem(itemID)
    if not bag then
        print(WARN .. "Couldn't find that item in your bags to post.")
        return
    end

    local entry = { bag = bag, slot = slot, itemID = itemID, count = count, link = foundLink or link }
    local ok, err, detail, skipReason = PostSingleEntry(entry)

    if skipReason then
        if NewAH then
            StartLiveScan(itemID)
            print(WARN .. ("No price data yet for %s - checking the Auction House now, press this key again in a couple of seconds."):format(entry.link))
        else
            print(WARN .. ("Couldn't post %s - %s."):format(entry.link, skipReason))
        end
    elseif ok then
        print(PREFIX .. ("Posted %s %s."):format(entry.link, detail))
    else
        print(ERR .. ("Failed to post %s: %s"):format(entry.link, tostring(err)))
    end
end

-- ---------------------------------------------------------------------------
-- Keybinding entry point (see Bindings.xml). The binding action name,
-- AHQUICKPOST_POST, supports up to two physical keys at once (Blizzard's own
-- key bindings system allows any action to have a primary and a secondary
-- key) - set both in Key Bindings, or in this addon's Options panel.
-- ---------------------------------------------------------------------------
BINDING_HEADER_AHQUICKPOST = "AH QuickPost"
BINDING_NAME_AHQUICKPOST_POST = "Post Hovered Item"

-- Auto-assign a default key the first time this addon ever runs, so it works
-- immediately without a trip to Key Bindings.
local bindLoader = CreateFrame("Frame")
bindLoader:RegisterEvent("PLAYER_LOGIN")
bindLoader:SetScript("OnEvent", function()
    if rootDB.defaultBindSet then return end
    rootDB.defaultBindSet = true
    if not GetBindingKey("AHQUICKPOST_POST") then
        SetBinding("END", "AHQUICKPOST_POST")
        SaveBindings(GetCurrentBindingSet())
        print(PREFIX .. "Keybind set: hover an item at the Auction House and press END to post it. Change it anytime under Key Bindings > AH QuickPost, or this addon's Options panel.")
    end
end)

-- ---------------------------------------------------------------------------
-- Options panel
-- ---------------------------------------------------------------------------
local function CaptureKeyLabel(key)
    return key or "Not Bound"
end

-- Adds a small always-visible gray description line under a control, and an
-- on-hover tooltip with the same text, so what each option does is visible
-- without requiring the player to already know to hover for a tooltip.
local function AddHelpText(panel, anchorTo, text, hoverOwner)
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

-- One primary-or-secondary key capture row: a button showing the currently
-- bound key, a Clear button, and a help line. slotIndex is 1 (primary) or 2
-- (secondary); both map to the same AHQUICKPOST_POST action, since Blizzard
-- bindings support one action having two physical keys.
local function BuildKeyRow(panel, anchorTo, labelText, helpText, slotIndex)
    local label = panel:CreateFontString(nil, "ARTWORK", "GameFontNormal")
    label:SetPoint("TOPLEFT", anchorTo, "BOTTOMLEFT", 0, -28)
    label:SetText(labelText)

    local function CurrentKey()
        local key1, key2 = GetBindingKey("AHQUICKPOST_POST")
        return slotIndex == 1 and key1 or key2
    end

    local keyButton = CreateFrame("Button", nil, panel, "UIPanelButtonTemplate")
    keyButton:SetSize(160, 24)
    keyButton:SetPoint("LEFT", label, "RIGHT", 12, 0)
    keyButton:SetText(CaptureKeyLabel(CurrentKey()))

    local captureFrame = CreateFrame("Frame", nil, panel)
    captureFrame:Hide()
    captureFrame:EnableKeyboard(true)
    captureFrame:EnableMouse(true)
    captureFrame:SetPropagateKeyboardInput(false)

    local function StopCapture()
        captureFrame:Hide()
        keyButton:SetText(CaptureKeyLabel(CurrentKey()))
    end

    local function ApplyKey(key)
        local key1, key2 = GetBindingKey("AHQUICKPOST_POST")
        local otherKey = slotIndex == 1 and key2 or key1
        if key == otherKey then
            print(ERR .. "That key is already bound as your other AH QuickPost key.")
            StopCapture()
            return
        end
        local existing = CurrentKey()
        if existing then
            SetBinding(existing, nil)
        end
        SetBinding(key, "AHQUICKPOST_POST")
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
        local existing = CurrentKey()
        if existing then
            SetBinding(existing, nil)
            SaveBindings(GetCurrentBindingSet())
        end
        StopCapture()
    end)

    local help = AddHelpText(panel, label, helpText, keyButton)
    clearButton:HookScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        GameTooltip:SetText("Unbind this key.", nil, nil, nil, nil, true)
        GameTooltip:Show()
    end)
    clearButton:HookScript("OnLeave", function() GameTooltip:Hide() end)

    local function Refresh()
        keyButton:SetText(CaptureKeyLabel(CurrentKey()))
    end

    return help, Refresh
end

-- A per-category duration override row: "Default" (clears the override, nil)
-- plus the three duration tiers. fieldName is the db key (e.g.
-- "durationBoE") this row reads/writes.
local function BuildDurationOverrideRow(panel, anchorTo, labelText, helpText, fieldName)
    local label = panel:CreateFontString(nil, "ARTWORK", "GameFontNormal")
    label:SetPoint("TOPLEFT", anchorTo, "BOTTOMLEFT", 0, -28)
    label:SetText(labelText)

    local OPTIONS = { "default", 1, 2, 3 }
    local buttons = {}

    local function Refresh()
        local labels = GetDurationLabels()
        local current = db[fieldName]
        for _, entry in ipairs(buttons) do
            if entry.value == "default" then
                entry.button:SetText("Default")
            else
                entry.button:SetText(labels[entry.value])
            end
            local isSelected = (entry.value == "default" and current == nil) or (entry.value == current)
            if isSelected then
                entry.button:LockHighlight()
            else
                entry.button:UnlockHighlight()
            end
        end
    end

    local prevAnchor = label
    for i, optValue in ipairs(OPTIONS) do
        local btn = CreateFrame("Button", nil, panel, "UIPanelButtonTemplate")
        btn:SetSize(optValue == "default" and 70 or 60, 24)
        if i == 1 then
            btn:SetPoint("LEFT", label, "RIGHT", 12, 0)
        else
            btn:SetPoint("LEFT", prevAnchor, "RIGHT", 6, 0)
        end
        btn:SetScript("OnClick", function()
            db[fieldName] = (optValue == "default") and nil or optValue
            Refresh()
        end)
        prevAnchor = btn
        table.insert(buttons, { value = optValue, button = btn })
    end
    Refresh()

    local help = AddHelpText(panel, label, helpText, label)
    return help, Refresh
end

-- Thin horizontal rule used to visually separate panel sections - cheaper
-- and cleaner than more whitespace alone at telling "settings group" apart
-- from "settings group" at a glance.
local function AddSeparator(panel, anchorTo, yOffset)
    local sep = panel:CreateTexture(nil, "ARTWORK")
    sep:SetColorTexture(1, 1, 1, 0.12)
    sep:SetSize(520, 1)
    sep:SetPoint("TOPLEFT", anchorTo, "BOTTOMLEFT", 0, yOffset or -16)
    return sep
end

-- ---------------------------------------------------------------------------
-- Profiles section: a dropdown lists every existing profile and switches
-- this character to whichever one is picked; the row of buttons below it
-- create, rename, or delete profiles, mark one default for brand-new
-- characters, and assign the selected profile to any character by name -
-- including one not currently logged in, since it's all just account-wide
-- data. That's how one profile gets applied to several characters: assign
-- each of their names to it (or switch to it while logged into each one)
-- and they all read the same live settings from then on. Anything needing
-- typed input uses a small popup dialog instead of a permanent text box,
-- to keep the panel itself to one dropdown and one button row.
-- ---------------------------------------------------------------------------
local function BuildProfileSection(panel, anchorTo, notifyChanged)
    local label = panel:CreateFontString(nil, "ARTWORK", "GameFontNormal")
    label:SetPoint("TOPLEFT", anchorTo, "BOTTOMLEFT", 0, -28)
    label:SetText("Profile:")

    local dropdown = CreateFrame("Frame", "AHQuickPostProfileDropdown", panel, "UIDropDownMenuTemplate")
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

    local switchHelp = AddHelpText(panel, newButton,
        "Duration, undercut, and the overrides below belong to the selected profile. Characters sharing a profile share these settings live - change one and every character on it sees the change immediately.",
        nil)

    local charListText = panel:CreateFontString(nil, "ARTWORK", "GameFontDisableSmall")
    charListText:SetPoint("TOPLEFT", switchHelp, "BOTTOMLEFT", 0, -10)
    charListText:SetWidth(520)
    charListText:SetJustifyH("LEFT")

    local Refresh = function()
        local active = GetActiveProfileName()
        UIDropDownMenu_Initialize(dropdown, function()
            for _, name in ipairs(GetProfileNames()) do
                local info = UIDropDownMenu_CreateInfo()
                info.text = name
                info.checked = (name == active)
                info.func = function()
                    SwitchProfile(name)
                    if notifyChanged then notifyChanged() end
                end
                UIDropDownMenu_AddButton(info)
            end
        end)
        UIDropDownMenu_SetText(dropdown, active)
        defaultTag:SetText(active == rootDB.defaultProfile and "|cff33ff99(default)|r" or "")
        if deleteButton.SetEnabled then deleteButton:SetEnabled(#GetProfileNames() > 1) end

        local lines = {}
        local keys = {}
        for k in pairs(rootDB.knownChars) do table.insert(keys, k) end
        table.sort(keys)
        for _, k in ipairs(keys) do
            table.insert(lines, ("  %s - %s"):format(k, rootDB.charProfile[k] or rootDB.defaultProfile))
        end
        charListText:SetText("Known characters:\n" .. (#lines > 0 and table.concat(lines, "\n") or "  (none yet)"))
    end

    -- Popup dialogs for anything needing typed input or confirmation.
    -- Registered here (once, when this panel is first built) rather than
    -- at file scope, purely so they can close over notifyChanged/Refresh
    -- directly instead of needing another forward-declared global.
    -- This client's popup skin (Blizzard_StaticPopup_Game/GameDialog.lua)
    -- exposes the edit box as `self.EditBox` (capitalized) - the older
    -- lowercase `self.editBox` some clients use is nil here, which is what
    -- threw "attempt to index field 'editBox' (a nil value)" before this
    -- fallback was added. Covers both so this still works on either skin.
    local function GetPopupEditBox(self)
        return self.EditBox or self.editBox
    end

    StaticPopupDialogs["AHQUICKPOST_NEW_PROFILE"] = {
        text = "New profile name:",
        button1 = "Create",
        button2 = "Cancel",
        hasEditBox = true,
        maxLetters = 32,
        OnShow = function(self)
            local editBox = GetPopupEditBox(self)
            editBox:SetText("")
            editBox:SetFocus()
        end,
        OnAccept = function(self)
            local name = GetPopupEditBox(self):GetText()
            if name and name ~= "" then
                SwitchProfile(name)
                print(PREFIX .. "Created and switched to profile '" .. name .. "'.")
                if notifyChanged then notifyChanged() end
            end
        end,
        EditBoxOnEnterPressed = function(self) self:GetParent().button1:Click() end,
        EditBoxOnEscapePressed = function(self) self:GetParent():Hide() end,
        timeout = 0, whileDead = true, hideOnEscape = true, preferredIndex = 3,
    }
    StaticPopupDialogs["AHQUICKPOST_RENAME_PROFILE"] = {
        text = "Rename profile '%s' to:",
        button1 = "Rename",
        button2 = "Cancel",
        hasEditBox = true,
        maxLetters = 32,
        OnShow = function(self, data)
            local editBox = GetPopupEditBox(self)
            editBox:SetText(data or "")
            editBox:HighlightText()
            editBox:SetFocus()
        end,
        OnAccept = function(self, data)
            local oldName = data or GetActiveProfileName()
            local newName = GetPopupEditBox(self):GetText()
            local ok, err = RenameProfile(oldName, newName)
            if ok then
                print(PREFIX .. ("Renamed profile '%s' to '%s'."):format(oldName, newName))
                if notifyChanged then notifyChanged() end
            else
                print(ERR .. "Couldn't rename - " .. (err or "unknown error") .. ".")
            end
        end,
        EditBoxOnEnterPressed = function(self) self:GetParent().button1:Click() end,
        EditBoxOnEscapePressed = function(self) self:GetParent():Hide() end,
        timeout = 0, whileDead = true, hideOnEscape = true, preferredIndex = 3,
    }
    StaticPopupDialogs["AHQUICKPOST_DELETE_PROFILE"] = {
        text = "Delete profile '%s'? Any character on it falls back to the default profile.",
        button1 = "Delete",
        button2 = "Cancel",
        OnAccept = function(self, data)
            local name = data or GetActiveProfileName()
            local ok, err = DeleteProfile(name)
            if ok then
                print(PREFIX .. ("Deleted profile '%s'. This character is now on '%s'."):format(name, GetActiveProfileName()))
                if notifyChanged then notifyChanged() end
            else
                print(ERR .. "Couldn't delete this profile - " .. err .. ".")
            end
        end,
        timeout = 0, whileDead = true, hideOnEscape = true, preferredIndex = 3,
    }
    StaticPopupDialogs["AHQUICKPOST_ASSIGN_PROFILE"] = {
        text = "Assign profile '%s' to character (Name or Name-Realm):",
        button1 = "Assign",
        button2 = "Cancel",
        hasEditBox = true,
        maxLetters = 48,
        OnShow = function(self)
            local editBox = GetPopupEditBox(self)
            editBox:SetText("")
            editBox:SetFocus()
        end,
        OnAccept = function(self, data)
            local profileName = data or GetActiveProfileName()
            local typed = GetPopupEditBox(self):GetText()
            if typed and typed ~= "" then
                local name, realm = typed:match("^(.-)-(.+)$")
                local charKey = (name and realm) and CharKey(name, realm) or CharKey(typed, nil)
                AssignProfileToCharacter(charKey, profileName)
                print(PREFIX .. ("Assigned %s to profile '%s'.%s"):format(charKey, profileName,
                    charKey == myCharKey and " Applied immediately." or " Takes effect next time that character logs in."))
                if notifyChanged then notifyChanged() end
            end
        end,
        EditBoxOnEnterPressed = function(self) self:GetParent().button1:Click() end,
        EditBoxOnEscapePressed = function(self) self:GetParent():Hide() end,
        timeout = 0, whileDead = true, hideOnEscape = true, preferredIndex = 3,
    }

    newButton:SetScript("OnClick", function()
        StaticPopup_Show("AHQUICKPOST_NEW_PROFILE")
    end)
    renameButton:SetScript("OnClick", function()
        local name = GetActiveProfileName()
        StaticPopup_Show("AHQUICKPOST_RENAME_PROFILE", name, nil, name)
    end)
    deleteButton:SetScript("OnClick", function()
        local name = GetActiveProfileName()
        StaticPopup_Show("AHQUICKPOST_DELETE_PROFILE", name, nil, name)
    end)
    defaultButton:SetScript("OnClick", function()
        rootDB.defaultProfile = GetActiveProfileName()
        print(PREFIX .. ("'%s' is now the default profile for new characters."):format(GetActiveProfileName()))
        Refresh()
    end)
    assignButton:SetScript("OnClick", function()
        local name = GetActiveProfileName()
        StaticPopup_Show("AHQUICKPOST_ASSIGN_PROFILE", name, nil, name)
    end)

    Refresh()
    return charListText, Refresh
end

local function BuildOptionsPanel()
    local panel = CreateFrame("Frame")
    panel.name = "AH QuickPost"

    local title = panel:CreateFontString(nil, "ARTWORK", "GameFontNormalLarge")
    title:SetPoint("TOPLEFT", 16, -16)
    title:SetText("AH QuickPost")

    local subtitle = panel:CreateFontString(nil, "ARTWORK", "GameFontHighlightSmall")
    subtitle:SetPoint("TOPLEFT", title, "BOTTOMLEFT", 0, -8)
    subtitle:SetWidth(520)
    subtitle:SetJustifyH("LEFT")
    subtitle:SetText("Hover an item at the Auction House and press a key below to post it immediately. Prices come from Auctionator/Auctioneer if installed, or from AH QuickPost's own live Auction House scan otherwise.")

    -- Profiles (forward-declared RefreshAll so the section can trigger a
    -- full panel refresh immediately after a switch/create/delete, not
    -- just the next time the panel is shown)
    local RefreshAll
    local profileListText, RefreshProfiles = BuildProfileSection(panel, subtitle, function()
        if RefreshAll then RefreshAll() end
    end)

    local profileSep = AddSeparator(panel, profileListText)

    -- Primary + secondary keybind rows
    local keyHelp1, RefreshKey1 = BuildKeyRow(panel, profileSep,
        "Primary key:",
        "Hover an item at the Auction House and press this key to post it instantly.",
        1)
    local keyHelp2, RefreshKey2 = BuildKeyRow(panel, keyHelp1,
        "Secondary key (optional):",
        "An extra key bound to the same action as the primary key - handy as a backup, or for a second key you find easier to reach.",
        2)

    local keySep = AddSeparator(panel, keyHelp2)

    -- Duration
    local durationLabel = panel:CreateFontString(nil, "ARTWORK", "GameFontNormal")
    durationLabel:SetPoint("TOPLEFT", keySep, "BOTTOMLEFT", 0, -16)
    durationLabel:SetText("Duration:")

    local durationButtons = {}
    local function RefreshDurationButtons()
        local labels = GetDurationLabels()
        for i, entry in ipairs(durationButtons) do
            entry.button:SetText(labels[i])
            if entry.value == db.duration then
                entry.button:LockHighlight()
            else
                entry.button:UnlockHighlight()
            end
        end
    end
    local prevAnchor = durationLabel
    for i, value in ipairs({ 1, 2, 3 }) do
        local btn = CreateFrame("Button", nil, panel, "UIPanelButtonTemplate")
        btn:SetSize(60, 24)
        if i == 1 then
            btn:SetPoint("LEFT", durationLabel, "RIGHT", 12, 0)
        else
            btn:SetPoint("LEFT", prevAnchor, "RIGHT", 6, 0)
        end
        btn:SetScript("OnClick", function()
            db.duration = value
            RefreshDurationButtons()
        end)
        prevAnchor = btn
        table.insert(durationButtons, { value = value, button = btn })
    end
    RefreshDurationButtons()
    local durationHelp = AddHelpText(panel, durationLabel,
        "How long each auction runs once posted: " .. table.concat(GetDurationLabels(), ", ") .. ".",
        durationLabel)

    -- Per-category duration overrides
    local boeHelp, RefreshBoE = BuildDurationOverrideRow(panel, durationHelp,
        "BoE gear/weapon duration:",
        "Overrides the duration above for Bind on Equip gear and weapons. Default uses the duration above.",
        "durationBoE")
    local reagentHelp, RefreshReagent = BuildDurationOverrideRow(panel, boeHelp,
        "Reagent duration:",
        "Overrides the duration above for crafting reagents. Default uses the duration above.",
        "durationReagent")

    local durationSep = AddSeparator(panel, reagentHelp)

    -- Undercut
    local undercutLabel = panel:CreateFontString(nil, "ARTWORK", "GameFontNormal")
    undercutLabel:SetPoint("TOPLEFT", durationSep, "BOTTOMLEFT", 0, -16)
    undercutLabel:SetText("Undercut by (copper):")

    local undercutBox = CreateFrame("EditBox", nil, panel, "InputBoxTemplate")
    undercutBox:SetSize(60, 24)
    undercutBox:SetPoint("LEFT", undercutLabel, "RIGHT", 16, 0)
    undercutBox:SetAutoFocus(false)
    undercutBox:SetNumeric(true)
    undercutBox:SetNumber(db.undercut)
    undercutBox:SetScript("OnEnterPressed", function(self)
        local n = self:GetNumber()
        if n and n > 0 then
            db.undercut = n
        end
        self:ClearFocus()
    end)
    undercutBox:SetScript("OnEditFocusLost", function(self)
        local n = self:GetNumber()
        if n and n > 0 then
            db.undercut = n
        else
            self:SetNumber(db.undercut)
        end
    end)
    local undercutHelp = AddHelpText(panel, undercutLabel,
        "Your posted price is set to the lowest current price minus this many copper, so your auction lists just below it.",
        undercutLabel)

    local undercutSep = AddSeparator(panel, undercutHelp)

    -- Save Settings: every setting above already saves the instant you set
    -- it (click, Enter, or tabbing away) - this button exists to force-
    -- commit anything still sitting in a text box you haven't tabbed out
    -- of yet, and to give an explicit, visible confirmation that it's all
    -- saved to this character's current profile.
    local saveButton = CreateFrame("Button", nil, panel, "UIPanelButtonTemplate")
    saveButton:SetSize(140, 26)
    saveButton:SetPoint("TOPLEFT", undercutSep, "BOTTOMLEFT", 0, -14)
    saveButton:SetText("Save Settings")
    saveButton:SetScript("OnClick", function()
        local n = undercutBox:GetNumber()
        if n and n > 0 then
            db.undercut = n
        end
        print(PREFIX .. ("Settings saved to profile '%s' (character %s)."):format(GetActiveProfileName(), myCharKey))
    end)
    AddHelpText(panel, saveButton,
        "Everything above already saves as you set it - this just makes sure anything still being typed is committed too, and confirms it in chat.",
        saveButton)

    RefreshAll = function()
        RefreshProfiles()
        RefreshKey1()
        RefreshKey2()
        durationHelp:SetText("How long each auction runs once posted: " .. table.concat(GetDurationLabels(), ", ") .. ".")
        undercutBox:SetNumber(db.undercut)
        RefreshDurationButtons()
        RefreshBoE()
        RefreshReagent()
    end
    panel:SetScript("OnShow", RefreshAll)

    if Settings and Settings.RegisterCanvasLayoutCategory then
        local category = Settings.RegisterCanvasLayoutCategory(panel, panel.name)
        category.ID = panel.name
        Settings.RegisterAddOnCategory(category)
        AHQuickPost_OptionsCategory = category
    elseif InterfaceOptions_AddCategory then
        InterfaceOptions_AddCategory(panel)
        AHQuickPost_OptionsPanel = panel
    end

    return panel
end

local optionsPanel = BuildOptionsPanel()

function AHQuickPost_OpenOptions()
    if Settings and Settings.OpenToCategory and AHQuickPost_OptionsCategory then
        Settings.OpenToCategory(AHQuickPost_OptionsCategory.ID)
    elseif InterfaceOptionsFrame_OpenToCategory and AHQuickPost_OptionsPanel then
        InterfaceOptionsFrame_OpenToCategory(AHQuickPost_OptionsPanel)
        InterfaceOptionsFrame_OpenToCategory(AHQuickPost_OptionsPanel)
    else
        print(ERR .. "Couldn't open the options panel on this client.")
    end
end

-- ---------------------------------------------------------------------------
-- Slash commands
-- ---------------------------------------------------------------------------
SLASH_AHQUICKPOST1 = "/ahqp"
SLASH_AHQUICKPOST2 = "/qp"
SLASH_AHQUICKPOST3 = "/quickpost"
SlashCmdList["AHQUICKPOST"] = function(msg)
    local cmd, rest = msg:match("^(%S*)%s*(.-)$")
    cmd = (cmd or ""):lower()

    if cmd == "post" then
        AHQuickPost_PostHoveredKey()

    elseif cmd == "duration" then
        local n = tonumber(rest)
        if n == 1 or n == 2 or n == 3 then
            db.duration = n
            print(PREFIX .. "Duration set to " .. GetDurationLabels()[n] .. ".")
        else
            print(ERR .. "Usage: /qp duration 1|2|3  (" .. table.concat(GetDurationLabels(), "/") .. ")")
        end

    elseif cmd == "durationboe" or cmd == "durationreagent" then
        local field = (cmd == "durationboe") and "durationBoE" or "durationReagent"
        local label = (cmd == "durationboe") and "BoE gear/weapon duration" or "Reagent duration"
        if rest == "default" or rest == "0" then
            db[field] = nil
            print(PREFIX .. label .. " cleared - using the general duration again.")
        else
            local n = tonumber(rest)
            if n == 1 or n == 2 or n == 3 then
                db[field] = n
                print(PREFIX .. label .. " set to " .. GetDurationLabels()[n] .. ".")
            else
                print(ERR .. "Usage: /qp " .. cmd .. " 1|2|3|default  (" .. table.concat(GetDurationLabels(), "/") .. ")")
            end
        end

    elseif cmd == "undercut" then
        local n = tonumber(rest)
        if n then
            db.undercut = n
            print(PREFIX .. "Will undercut the last scanned price by " .. n .. " copper.")
        else
            print(ERR .. "Usage: /qp undercut <copper>")
        end

    elseif cmd == "profile" then
        local sub, subrest = rest:match("^(%S*)%s*(.-)$")
        sub = (sub or ""):lower()
        if sub == "" or sub == "list" then
            print(PREFIX .. "Current profile: " .. GetActiveProfileName())
            print(PREFIX .. "All profiles: " .. table.concat(GetProfileNames(), ", "))
            print(PREFIX .. "Default for new characters: " .. rootDB.defaultProfile)
            for charKey, profileName in pairs(rootDB.charProfile) do
                print(PREFIX .. ("  %s -> %s"):format(charKey, profileName))
            end
        elseif sub == "switch" or sub == "new" then
            if subrest == "" then
                print(ERR .. "Usage: /qp profile switch <name>")
            else
                SwitchProfile(subrest)
                print(PREFIX .. "Switched to profile '" .. subrest .. "'.")
            end
        elseif sub == "delete" then
            local name = GetActiveProfileName()
            local ok, err = DeleteProfile(name)
            if ok then
                print(PREFIX .. ("Deleted '%s'. This character is now on '%s'."):format(name, GetActiveProfileName()))
            else
                print(ERR .. "Couldn't delete - " .. err .. ".")
            end
        elseif sub == "default" then
            rootDB.defaultProfile = GetActiveProfileName()
            print(PREFIX .. "'" .. GetActiveProfileName() .. "' is now the default for new characters.")
        elseif sub == "assign" then
            local charName, profileName = subrest:match("^(%S+)%s+(%S+)$")
            if not charName then
                print(ERR .. "Usage: /qp profile assign <CharName[-Realm]> <ProfileName>")
            else
                local name, realm = charName:match("^(.-)-(.+)$")
                local charKey = (name and realm) and CharKey(name, realm) or CharKey(charName, nil)
                AssignProfileToCharacter(charKey, profileName)
                print(PREFIX .. ("Assigned %s to profile '%s'.%s"):format(charKey, profileName,
                    charKey == myCharKey and " Applied immediately." or " Takes effect next time that character logs in."))
            end
        else
            print(ERR .. "Usage: /qp profile [list | switch <name> | delete | default | assign <char[-realm]> <profile>]")
        end

    elseif cmd == "options" or cmd == "config" then
        AHQuickPost_OpenOptions()

    else
        print(PREFIX .. "Commands: /qp post | duration <1-3> | durationboe <1-3|default> | durationreagent <1-3|default> | undercut <copper> | profile [...] | options")
        print(PREFIX .. "Hover an item at the Auction House and press your keybind (default END) to post it.")
        print(PREFIX .. "/qp profile lets you create/switch/delete profiles and assign one to any character, even ones not logged in.")
    end
end
