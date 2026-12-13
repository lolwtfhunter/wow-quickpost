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
rootDB.profiles = rootDB.profiles or {} -- ["profile name"] = { duration, undercut, durationBoE, durationReagent }

-- Which profile is active (the name, the full list, the default, which
-- character is on which) is shared account-wide across AH QuickPost/
-- QuickMail/QuickVendor - see AHQuickShared.lua, loaded first. This file
-- only owns the actual *settings* stored per profile name above; calling
-- AHQuickShared's functions isn't a dependency on QuickMail or QuickVendor
-- specifically; it's the same neutral shared file they also call.
local function EnsureProfile(name)
    rootDB = AHQuickPostDB -- always re-fetch the live global rather than trust a reference grabbed earlier - see AHQuickShared.lua's InitializeOrRepair comment
    rootDB.profiles = rootDB.profiles or {}
    local p = rootDB.profiles[name]
    if not p then
        p = {}
        rootDB.profiles[name] = p
    end
    -- One-time migration: versions before profiles existed stored these
    -- fields directly on rootDB. Fold any into this character's
    -- now-active profile once, so nobody's existing configuration resets
    -- on update.
    if p.duration == nil then p.duration = rootDB.duration end
    if p.undercut == nil then p.undercut = rootDB.undercut end
    if p.durationBoE == nil then p.durationBoE = rootDB.durationBoE end
    if p.durationReagent == nil then p.durationReagent = rootDB.durationReagent end
    p.duration = p.duration or 2    -- 1/2/3 => short/medium/long tier; the "medium" tier is 8 hours on this client's Forever flavor (see GetDurationLabels/IsForeverFlavor below) - that's the intended default
    p.undercut = p.undercut or 1    -- copper to undercut the last scanned price by
    -- p.durationBoE / p.durationReagent: optional per-category overrides
    -- for Bind on Equip gear/weapons and crafting reagents, respectively.
    -- Left nil (unset) by default, meaning "use p.duration" - see
    -- ResolveDuration below.
    p.flagged = p.flagged or {} -- itemIDs flagged to post to the Auction House - see the Flagged for Auction window below
    p.autoShowFlaggedWindow = (p.autoShowFlaggedWindow == nil) and true or p.autoShowFlaggedWindow -- show that window automatically whenever the Auction House opens
    p.baitDetectEnabled = (p.baitDetectEnabled == nil) and true or p.baitDetectEnabled -- opportunistically flag suspiciously underpriced AH listings - see the bait-detection section below
    p.baitWatchlist = p.baitWatchlist or {} -- itemIDs to proactively scan for bait listings even when not flagged/owned - see the Bait Auctions tab
    return p
end

-- One-time migration: before the shared profile system existed, this
-- module tracked its own independent active-profile assignment
-- (rootDB.charProfile, now unused going forward). If the now-shared
-- active profile name doesn't have settings here yet, but this module's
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

-- Reassigns the `db` upvalue directly (not through a wrapper table) so
-- every function below that closes over `db` - pricing, posting, the
-- options panel, slash commands - sees whichever profile is shared-active
-- instantly, with no /reload needed, no matter which of the three
-- features' panels (or slash commands) changed it.
local RefreshPanel -- assigned once BuildOptionsPanel below builds its RefreshAll
AHQuickShared.OnProfileChanged(function(event, a, b)
    rootDB = AHQuickPostDB -- re-fetch before touching rootDB directly below - EnsureProfile does its own re-fetch, but that runs after this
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

-- ---------------------------------------------------------------------------
-- "Bait" listing detection: sometimes an item has one or two auctions priced
-- far below everything else currently listed for it (a mispriced listing, an
-- undercut war gone too far, etc.) - buying those up removes the lowball
-- price and is a real arbitrage opportunity. Detection reuses the exact same
-- search-result rows StartLiveScan already fetches for pricing below - that
-- code only ever read row 1 and discarded the rest; this just also reads a
-- few more rows from the SAME query instead of running a second scan.
--
-- This runs on EVERY commodity/item search-results event, not just ones this
-- addon's own StartLiveScan requested (see the scanFrame handler below) - so
-- it opportunistically catches whatever the player manually searches/browses
-- in the Auction House's own UI too, at zero extra query cost, not just
-- items flagged or in a watchlist.
-- ---------------------------------------------------------------------------
local baitCache = {}      -- [itemID] = { cheapPrice, cheapQty, auctionIDs, normalPrice, normalQty, isCommodity, time }
local BAIT_CACHE_LIFETIME = 120  -- seconds, same as priceCache above
local MAX_DEPTH_ROWS = 15        -- plenty to compare "cheapest tier vs. next tier" without reading the whole book
local BAIT_PRICE_RATIO = 0.6     -- the cheapest tier must be at most 60% of the next tier's price (at least 40% cheaper) to count as suspicious
local BAIT_QUANTITY_RATIO = 0.25 -- ...and the cheapest tier's quantity must be under 25% of the next tier's - "a small amount, notably lower, with more items at the next price" per how this was reported
local BAIT_MIN_SAVINGS = 100     -- 1 silver per-unit floor - ignore trivially small absolute gaps even if the ratio looks dramatic (e.g. 1c vs 3c)

-- Buckets raw search-result rows into price tiers - commodities already come
-- back this way natively (one row per price, with its own quantity);
-- individual item auctions are one auction per row, so those get bucketed by
-- identical price here, collecting each auctionID for the eventual Buy
-- button so it doesn't need to re-query to know what to buy.
local function GetListingTiers(itemID, itemKey, isCommodity)
    local tiers = {}
    if isCommodity then
        local total = C_AuctionHouse.GetCommoditySearchResultsQuantity(itemID) or 0
        for i = 1, math.min(total, MAX_DEPTH_ROWS) do
            local r = C_AuctionHouse.GetCommoditySearchResultInfo(itemID, i)
            if r and r.unitPrice and r.unitPrice > 0 and r.quantity and r.quantity > 0 then
                table.insert(tiers, { price = r.unitPrice, quantity = r.quantity })
            end
        end
    else
        local total = C_AuctionHouse.GetItemSearchResultsQuantity(itemKey) or 0
        local byPrice, order = {}, {}
        for i = 1, math.min(total, MAX_DEPTH_ROWS) do
            local r = C_AuctionHouse.GetItemSearchResultInfo(itemKey, i)
            local price = r and r.buyoutAmount and r.buyoutAmount > 0 and r.buyoutAmount or nil
            if price then
                local tier = byPrice[price]
                if not tier then
                    tier = { price = price, quantity = 0, auctionIDs = {} }
                    byPrice[price] = tier
                    table.insert(order, price)
                end
                tier.quantity = tier.quantity + (r.quantity or 1)
                if r.auctionID then table.insert(tier.auctionIDs, r.auctionID) end
            end
        end
        table.sort(order)
        for _, price in ipairs(order) do table.insert(tiers, byPrice[price]) end
    end
    return tiers
end

-- Returns the detected (cheap, normal) tier pair, or nil if nothing looks
-- suspicious - see the constants above for exactly what that means. The
-- `cheap.price > normal.price` guard isn't just defensive: these rows come
-- from whatever query produced them, which might not even be price-sorted
-- (a passively-observed search from the player or another addon could be
-- sorted by seller, level, time left, anything) - if row 1 isn't actually
-- the cheapest, this just silently detects nothing rather than risking a
-- false positive built on a wrong assumption about row order.
local function DetectBaitTier(tiers)
    if #tiers < 2 then return nil end -- no "next lowest" to compare against at all
    local cheap, normal = tiers[1], tiers[2]
    if cheap.price <= 0 or normal.price <= 0 then return nil end
    if cheap.price > normal.price then return nil end
    if (normal.price - cheap.price) < BAIT_MIN_SAVINGS then return nil end
    if (cheap.price / normal.price) > BAIT_PRICE_RATIO then return nil end
    if cheap.quantity >= normal.quantity then return nil end
    if (cheap.quantity / normal.quantity) > BAIT_QUANTITY_RATIO then return nil end
    return cheap, normal
end

local function UpdateBaitCache(itemID, itemKey, isCommodity)
    local cheap, normal = DetectBaitTier(GetListingTiers(itemID, itemKey, isCommodity))
    if cheap then
        baitCache[itemID] = {
            cheapPrice = cheap.price, cheapQty = cheap.quantity, auctionIDs = cheap.auctionIDs,
            normalPrice = normal.price, normalQty = normal.quantity,
            isCommodity = isCommodity, time = GetTime(),
        }
    else
        baitCache[itemID] = nil
    end
end

-- Exposed read-only the same way GetScannedPrice is below, in case a future
-- module wants to show this without its own copy of the cache lookup.
local function GetBaitInfo(itemID)
    local entry = baitCache[itemID]
    if entry and (GetTime() - entry.time) < BAIT_CACHE_LIFETIME then
        return entry
    end
    return nil
end

-- How many units/listings Buy All would actually buy - a commodity's own
-- quantity, or one per cached individual-auction ID. Shared by every
-- place that needs to show or compute an estimated total cost, so the
-- count used for that estimate can never drift from what Buy All itself
-- would act on.
local function GetBaitQuantity(info)
    if info.isCommodity then return info.cheapQty end
    return info.auctionIDs and #info.auctionIDs or 1
end

local scanFrame
if NewAH then
    scanFrame = CreateFrame("Frame")
    scanFrame:RegisterEvent("ITEM_SEARCH_RESULTS_UPDATED")
    scanFrame:RegisterEvent("COMMODITY_SEARCH_RESULTS_UPDATED")
    scanFrame:SetScript("OnEvent", function(self, event, arg1)
        if event == "COMMODITY_SEARCH_RESULTS_UPDATED" then
            local itemID = arg1
            if not itemID then return end
            if not C_AuctionHouse.HasFullCommoditySearchResults(itemID) then return end
            if db.baitDetectEnabled then UpdateBaitCache(itemID, nil, true) end
            if not pendingScans[itemID] then return end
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
            if not itemID then return end
            if not C_AuctionHouse.HasFullItemSearchResults(itemKey) then return end
            if db.baitDetectEnabled then UpdateBaitCache(itemID, itemKey, false) end
            if not pendingScans[itemID] then return end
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

-- Auto-discovery queue: feeds the background scanner below from an
-- ordinary "browse everything" Auction House search, not just a
-- user-curated watchlist or a search for one specific item - added after
-- a report that a broad browse didn't populate the Bait Auctions tab at
-- all. AUCTION_HOUSE_BROWSE_RESULTS_UPDATED only ever gives a one-row-
-- per-item SUMMARY (cheapest price, total quantity across every listing)
-- for however many distinct items the browse matched - never the
-- per-listing depth DetectBaitTier needs (at least two distinct price
-- tiers to compare). So a browse still can't detect bait directly; what
-- it CAN do is tell us which itemIDs exist on the AH right now, which
-- this queue feeds into the exact same single-scan-at-a-time scanner the
-- watchlist already uses below - a deep per-item scan (and therefore real
-- bait detection) then runs automatically for everything a broad browse
-- turned up, with zero further action needed from the player beyond
-- running that search once.
local browseQueue = {}      -- itemIDs, FIFO order
local browseQueued = {}     -- [itemID] = true, membership check for browseQueue
local MAX_BROWSE_QUEUE = 300 -- defensive cap - a very broad browse can match far more items than are worth queuing at ~1 scan/2s anyway

-- Progress counters for the Flagged window's scan-status bar (see
-- CreateFlaggedWindow below) - "how many itemIDs has this AH visit's auto-
-- discovery queued up so far" vs. "how many of those has the ticker
-- actually gotten to". `browseScanDone` counts an item the moment the
-- ticker dequeues it and calls StartLiveScan - an approximation of "fully
-- scanned", not a confirmed round-trip against the actual search-results
-- event, since tracking the latter would need per-item completion
-- bookkeeping this feature doesn't otherwise need. Both reset to 0 only
-- when a genuinely NEW scan pass starts (AUCTION_HOUSE_SHOW, see
-- StartAutoBrowseQuery below) - NOT on every single browse-results event,
-- since later events during the same AH visit are more of the SAME pass
-- (streaming in more rows as the player scrolls/types), not a new one.
local browseScanTotal = 0
local browseScanDone = 0
-- Forward-declared here (earlier than usual - see the exact forward-
-- declaration lexical-scoping gotcha this project has documented several
-- times already) because EnqueueBrowseResults/the ticker below both run
-- lexically long before CreateFlaggedWindow exists further down this
-- file, where the real body gets assigned. Starts as a safe no-op (not
-- nil) rather than needing an `if RefreshScanStatus then` guard at every
-- call site - scanning can start well before the window itself is ever
-- created (e.g. if auto-show is off and the player hasn't opened it
-- manually yet), so a plain nil would error on the very first call.
local RefreshScanStatus = function() end

local function EnqueueBrowseResults()
    if not C_AuctionHouse.GetBrowseResults then return end
    local ok, results = pcall(C_AuctionHouse.GetBrowseResults)
    if not ok or not results then return end
    for _, result in ipairs(results) do
        local itemID = result.itemKey and result.itemKey.itemID
        if itemID and not browseQueued[itemID] and #browseQueue < MAX_BROWSE_QUEUE then
            browseQueued[itemID] = true
            table.insert(browseQueue, itemID)
            browseScanTotal = browseScanTotal + 1
        end
    end
    RefreshScanStatus()
end

if NewAH then
    local browseWatcher = CreateFrame("Frame")
    browseWatcher:RegisterEvent("AUCTION_HOUSE_BROWSE_RESULTS_UPDATED")
    browseWatcher:SetScript("OnEvent", function()
        if db.baitDetectEnabled then EnqueueBrowseResults() end
    end)
end

-- Fires the broad, no-filter browse query itself as soon as the Auction
-- House opens, rather than waiting for the player to run one manually -
-- per the user's own framing of the ask ("the only action from the user
-- should be to choose to buy them or otherwise"). This is the one piece
-- that makes the whole feature actually need zero manual search: open the
-- AH, and this kicks off a browse covering everything currently listed,
-- which EnqueueBrowseResults above then feeds into the background scanner
-- automatically. Best-effort and silent on failure - `SendBrowseQuery`'s
-- exact filter-table shape is **unverified on this client** (built the
-- same way AH QuickPost's own item/commodity search queries already do,
-- raw numeric `sortOrder` values rather than any `Enum.*` constant, for
-- the same reason - this client's actual enum availability is uncertain);
-- if the Bait Auctions tab stays empty even with bait detection on and no
-- watchlist items, confirm this call actually fires without error
-- (`/dump C_AuctionHouse.SendBrowseQuery` or a print inside the pcall)
-- before assuming EnqueueBrowseResults or the scanner itself is at fault.
local function StartAutoBrowseQuery()
    if not (db.baitDetectEnabled and C_AuctionHouse.SendBrowseQuery) then return end
    -- A fresh AH visit is a fresh scan pass for the progress bar's
    -- purposes, even if the queue from a previous visit this same session
    -- hadn't fully drained - `total` starts from whatever's still
    -- genuinely queued (not 0), so a non-empty leftover queue can't make
    -- `done` outrun `total` the moment the ticker resumes draining it.
    browseScanTotal = #browseQueue
    browseScanDone = 0
    RefreshScanStatus()
    pcall(C_AuctionHouse.SendBrowseQuery, {
        searchString = "",
        minLevel = 0,
        maxLevel = 0,
        filters = {},
        sorts = { { sortOrder = 0, reverseSort = false } },
    })
end

if NewAH then
    local autoBrowseWatcher = CreateFrame("Frame")
    autoBrowseWatcher:RegisterEvent("AUCTION_HOUSE_SHOW")
    autoBrowseWatcher:SetScript("OnEvent", StartAutoBrowseQuery)
end

-- Background scanner for the bait-detection watchlist (stage 2) - round-
-- robins through db.baitWatchlist, one item at a time, while the AH is
-- open, but drains the browse-discovery queue above FIRST each tick
-- (whatever the player just browsed is the most relevant thing to scan
-- right now). Deliberately reuses StartLiveScan as-is rather than a
-- second query-sending path: it already no-ops if a scan for that item is
-- already pending or its price cache is still fresh, and the bait cache
-- shares the exact same 120s lifetime as that price cache (both are
-- populated by the same scanFrame event handler), so "no fresh price yet"
-- and "no fresh bait data yet" go stale together for a watchlist-only
-- item. This is also what makes passive browsing and the watchlist share
-- one scan instead of duplicating queries for an item that's in both.
local watchlistScanPos = 0
local watchlistElapsed = 0
local WATCHLIST_SCAN_INTERVAL = 2.0
local watchlistTicker = CreateFrame("Frame")
watchlistTicker:SetScript("OnUpdate", function(self, elapsed)
    if not (db.baitDetectEnabled and IsAHOpen()) then return end
    watchlistElapsed = watchlistElapsed + elapsed
    if watchlistElapsed < WATCHLIST_SCAN_INTERVAL then return end
    watchlistElapsed = 0

    if #browseQueue > 0 then
        local itemID = table.remove(browseQueue, 1)
        browseQueued[itemID] = nil
        StartLiveScan(itemID)
        browseScanDone = browseScanDone + 1
        RefreshScanStatus()
        return
    end

    local ids = {}
    for itemID in pairs(db.baitWatchlist or {}) do ids[#ids + 1] = itemID end
    if #ids == 0 then return end
    table.sort(ids)
    watchlistScanPos = (watchlistScanPos % #ids) + 1
    StartLiveScan(ids[watchlistScanPos])
end)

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
-- Bait-listing buying (stage 3) - the first time this addon ever spends the
-- player's gold automatically rather than just posting/selling/mailing
-- their own items. Neither C_AuctionHouse.StartCommoditiesPurchase/
-- ConfirmCommoditiesPurchase nor PlaceBid has been used by this addon
-- before; both need real in-game testing before trusting them, same as
-- everything else in this file, more so here.
--
-- Commodities and individual item auctions use genuinely different
-- Blizzard APIs with different shapes, per the user's own answered design
-- question that both should be supported from the start:
-- - Commodities require a two-step purchase: StartCommoditiesPurchase
--   requests a live quote (COMMODITY_PRICE_UPDATED), and only
--   ConfirmCommoditiesPurchase actually spends anything. The confirmation
--   popup here is shown AFTER that quote arrives, with the live
--   server-quoted total - not our own (possibly stale) cached estimate -
--   so what the player sees matches exactly what they're about to pay.
-- - An individual item auction's buyoutAmount is already a known,
--   server-returned value from the scan that detected it as bait, with no
--   separate quote step in Blizzard's API - PlaceBid(auctionID, buyout)
--   both bids and immediately wins at that price. The confirmation popup
--   here uses the cached buyout price directly.
-- Per the user's answered design questions: the Buy button always buys
-- EVERY listing currently flagged as bait for that item (not just one),
-- and ALWAYS shows a confirm-before-spending popup, with no additional
-- spending cap beyond that popup.
-- ---------------------------------------------------------------------------
local RefreshBaitTab -- assigned by the Flagged window section much further down this file (its Bait Auctions tab); forward-declared here, earlier than usual, because the buying code right below needs to call it after a purchase completes
local pendingCommodityPurchase -- { itemID, quantity } while StartCommoditiesPurchase's quote is in flight

-- text is a single already-fully-formatted string (built by the caller),
-- not a template with its own %s slots - StaticPopup_Show only ever
-- forwards two text_arg substitutions, and these messages need more than
-- two dynamic values. Matches the data-passing convention
-- AHQuickShared.lua's own profile-popups already use: data is the 4th
-- positional arg to StaticPopup_Show, read back as OnAccept's 2nd param.
StaticPopupDialogs["AHQUICKPOST_CONFIRM_BAIT_BUY_COMMODITY"] = {
    text = "%s",
    button1 = "Buy",
    button2 = "Cancel",
    OnAccept = function(_, data)
        local ok = pcall(C_AuctionHouse.ConfirmCommoditiesPurchase, data.itemID, data.quantity)
        if not ok then
            print(ERR .. "Failed to confirm the purchase - the quote may have expired, try again.")
        end
    end,
    timeout = 0, whileDead = true, hideOnEscape = true, preferredIndex = 3,
}

StaticPopupDialogs["AHQUICKPOST_CONFIRM_BAIT_BUY_ITEMS"] = {
    text = "%s",
    button1 = "Buy",
    button2 = "Cancel",
    OnAccept = function(_, data)
        local successCount, failCount = 0, 0
        for _, auctionID in ipairs(data.auctionIDs) do
            local ok = pcall(C_AuctionHouse.PlaceBid, auctionID, data.unitPrice)
            if ok then successCount = successCount + 1 else failCount = failCount + 1 end
        end
        print(PREFIX .. ("Bought out %d listing(s)%s of %s."):format(
            successCount, failCount > 0 and (", " .. failCount .. " failed (likely already sold)") or "", data.name))
    end,
    timeout = 0, whileDead = true, hideOnEscape = true, preferredIndex = 3,
}

-- Fired by the scanFrame event handler below once a commodity purchase's
-- live quote arrives - only reacts to the one we're actually waiting on
-- (matched by quantity), so a quote from some unrelated commodity search
-- doesn't pop a confirmation for the wrong item.
local function OnCommodityPriceUpdated(quantity, unitPrice, totalPrice)
    local pending = pendingCommodityPurchase
    if not pending or quantity ~= pending.quantity then return end
    pendingCommodityPurchase = nil
    local name = GetItemInfo(pending.itemID) or ("item " .. pending.itemID)
    local msg = ("Buy %d x %s for a total of %s (%s each)?\n\nThis spends your gold immediately and cannot be undone."):format(
        quantity, name, FormatMoney(totalPrice), FormatMoney(unitPrice))
    StaticPopup_Show("AHQUICKPOST_CONFIRM_BAIT_BUY_COMMODITY", msg, nil, { itemID = pending.itemID, quantity = quantity })
end

-- Buys out every currently-detected bait listing for one item - called
-- from the Bait Auctions tab's per-row Buy button. Re-reads GetBaitInfo
-- fresh rather than trusting whatever the row last displayed, since the
-- tab only refreshes every few seconds and the detection could have
-- already cleared (someone else bought it, or prices moved) by the time
-- the player actually clicks.
local function BuyAllBaitListings(itemID)
    local info = GetBaitInfo(itemID)
    if not info then
        print(ERR .. "That bait listing is no longer there - refreshing the list.")
        if RefreshBaitTab then RefreshBaitTab() end
        return
    end

    if info.isCommodity then
        if not (C_AuctionHouse.StartCommoditiesPurchase and C_AuctionHouse.ConfirmCommoditiesPurchase) then
            print(ERR .. "Buying commodities isn't supported by this client's Auction House API.")
            return
        end
        local request = { itemID = itemID, quantity = info.cheapQty }
        pendingCommodityPurchase = request
        -- Immediate feedback from our own cached price, shown before the
        -- confirmation popup - requesting the live quote isn't always
        -- instant, and the user asked to see an estimated total as soon
        -- as the spending step comes up, not only once the quote lands.
        -- The popup itself still uses the server's own live-quoted total,
        -- not this estimate, once it arrives.
        local name = GetItemInfo(itemID) or ("item " .. itemID)
        print(PREFIX .. ("Requesting a purchase quote for %d x %s (estimated total ~%s)..."):format(
            info.cheapQty, name, FormatMoney(info.cheapPrice * info.cheapQty)))
        local ok = pcall(C_AuctionHouse.StartCommoditiesPurchase, itemID, info.cheapQty)
        if not ok then
            pendingCommodityPurchase = nil
            print(ERR .. "Failed to start the purchase - try again from a fresh Auction House search.")
        else
            -- Defensive timeout - if the quote event never arrives (or
            -- arrives in a shape OnCommodityPriceUpdated doesn't
            -- recognize, since its exact signature is unverified on this
            -- client), this clears the pending state instead of leaving
            -- it stuck forever and silently blocking a later purchase of
            -- the same quantity for a different item.
            After(8, function()
                if pendingCommodityPurchase == request then
                    pendingCommodityPurchase = nil
                    print(ERR .. "The purchase quote never arrived - try again.")
                end
            end)
        end
    else
        if not C_AuctionHouse.PlaceBid then
            print(ERR .. "Buying individual auctions isn't supported by this client's Auction House API.")
            return
        end
        if not (info.auctionIDs and #info.auctionIDs > 0) then
            print(ERR .. "No auction IDs cached for this item - try searching for it again first.")
            return
        end
        local name = GetItemInfo(itemID) or ("item " .. itemID)
        local total = info.cheapPrice * #info.auctionIDs
        local msg = ("Buy %d listing(s) of %s for a total of %s (%s each)?\n\nThis spends your gold immediately and cannot be undone. Another buyer may already have taken one or more of these - any that fail are reported in chat."):format(
            #info.auctionIDs, name, FormatMoney(total), FormatMoney(info.cheapPrice))
        StaticPopup_Show("AHQUICKPOST_CONFIRM_BAIT_BUY_ITEMS", msg, nil, { auctionIDs = info.auctionIDs, unitPrice = info.cheapPrice, name = name })
    end
end

-- A dedicated frame for the commodity-purchase events, rather than adding
-- them to scanFrame above - scanFrame's own OnEvent handler is defined
-- earlier in the file, before OnCommodityPriceUpdated exists yet, which
-- would hit the exact forward-declaration lexical-scoping gotcha this
-- project has documented several times already (see CLAUDE.md). A
-- separate frame, created here after everything it calls already exists,
-- sidesteps that entirely.
if NewAH then
    local purchaseEventFrame = CreateFrame("Frame")
    purchaseEventFrame:RegisterEvent("COMMODITY_PRICE_UPDATED")
    purchaseEventFrame:RegisterEvent("COMMODITY_PURCHASE_SUCCEEDED")
    purchaseEventFrame:RegisterEvent("COMMODITY_PURCHASE_FAILED")
    purchaseEventFrame:SetScript("OnEvent", function(self, event, arg1, arg2, arg3)
        if event == "COMMODITY_PRICE_UPDATED" then
            OnCommodityPriceUpdated(arg1, arg2, arg3)
        elseif event == "COMMODITY_PURCHASE_SUCCEEDED" then
            print(PREFIX .. "Commodity purchase completed.")
            if RefreshBaitTab then RefreshBaitTab() end
        elseif event == "COMMODITY_PURCHASE_FAILED" then
            pendingCommodityPurchase = nil
            print(ERR .. "Commodity purchase failed - the listing may already be gone, or the quote expired.")
        end
    end)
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

-- Exposed read-only for AH QuickSuggest's own vendor-vs-auction price-diff
-- line (this file loads before it per the .toc order) - same lookup used
-- for posting, just without the undercut applied, since a suggestion isn't
-- posting anything.
AHQuickShared.GetMarketPrice = GetScannedPrice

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

-- Best-effort deposit preview (for the row tooltip and the Flagged for
-- Auction window's details panel) - only on clients exposing
-- C_AuctionHouse's query functions (NewAH), which can be asked the
-- deposit cost for an unstaged item with no side effects. The old
-- (pre-retail) posting API has no equivalent non-destructive query - it
-- only knows the deposit once the item is actually staged in the sell
-- slot - and this addon's own classic deposit formula would be a guess
-- a private server could easily have retuned, so this returns nil there
-- rather than risk showing a confidently wrong number.
local function ComputeDepositPreview(entry, quantity, durationOverride)
    if not (NewAH and C_AuctionHouse) then return nil end
    local loc = ItemLocation:CreateFromBagAndSlot(entry.bag, entry.slot)
    if not loc or not loc:IsValid() then return nil end
    local duration = durationOverride or ResolveDuration(entry.link)
    local okStatus, status = pcall(C_AuctionHouse.GetItemCommodityStatus, loc)
    if not okStatus then return nil end
    if status == Enum.ItemCommodityStatus.Commodity and C_AuctionHouse.CalculateCommodityDeposit then
        local ok, deposit = pcall(C_AuctionHouse.CalculateCommodityDeposit, entry.itemID, duration, quantity)
        if ok and type(deposit) == "number" then return deposit end
    elseif C_AuctionHouse.CalculateItemDeposit then
        local ok, deposit = pcall(C_AuctionHouse.CalculateItemDeposit, loc, duration, quantity)
        if ok and type(deposit) == "number" then return deposit end
    end
    return nil
end

-- priceOverride/durationOverride let a caller (the Flagged for Auction
-- window's editable price box/duration button) post with a value the
-- user chose instead of the auto-computed suggestion - nil means "use
-- the normal computation", same as before this existed.
local function PostSingleEntry(entry, priceOverride, durationOverride)
    local unitPrice, source, reason
    if priceOverride and priceOverride > 0 then
        unitPrice, source = priceOverride, "manual"
    else
        unitPrice, source, reason = ComputePrice(entry.link, entry.itemID)
    end
    if not unitPrice then
        return nil, nil, nil, reason
    end

    local quantity = ComputeQuantity(entry)
    local duration = durationOverride or ResolveDuration(entry.link)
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
BINDING_NAME_AHQUICKPOST_TOGGLEFLAG = "Toggle Auction-Only Flag on Hovered Item (granular)"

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
    -- The granular Auction-only flag key is NOT auto-bound here - by
    -- default there's a single combined Mail/Auction flagging hotkey (AH
    -- QuickMail's HOME key). This one only gets a default binding the
    -- first time "Granular Mail/Auction Keybinds" is turned on, below.
end)

local function EnsureAuctionOnlyKeyBound()
    if not GetBindingKey("AHQUICKPOST_TOGGLEFLAG") then
        SetBinding("PAGEUP", "AHQUICKPOST_TOGGLEFLAG")
        SaveBindings(GetCurrentBindingSet())
        print(PREFIX .. "Keybind set: hover any item and press PAGEUP to flag/unflag it for the Auction House ONLY. Change it anytime under Key Bindings > AH QuickPost.")
    end
end

-- ---------------------------------------------------------------------------
-- Flagged for Auction: flag items anywhere (itemID-based, same reasoning as
-- AH QuickMail/QuickVendor - survives inventory shuffling, persists across
-- sessions), then post them all from one streamlined window that opens
-- automatically with the Auction House. Shares the mutual-exclusion system
-- in AHQuickShared.lua with AH QuickMail's "mail" and AH QuickVendor's
-- "vendor" categories, so an item is never flagged in more than one of the
-- three at once.
-- ---------------------------------------------------------------------------
-- Own category only ("auction", the granular Auction-only flag) - used for
-- THIS module's own tooltip box/bag overlay, so an item flagged via the
-- combined Mail/Auction key doesn't get two competing boxes/overlays (AH
-- QuickMail's own tooltip/overlay already covers the combined case).
local function IsAuctionOnlyFlagged(itemID)
    return itemID and db.flagged[itemID] and true or false
end

-- Union of "auction" (this module's own) and "mailauction" (AH QuickMail's
-- combined flag) - what actually belongs in the Flagged for Auction window
-- and its options-panel count/list. Deliberately excludes AH QuickMail's
-- Mail-only category and AH QuickVendor's "vendor" category.
local function IsFlaggedForWindow(itemID)
    return itemID and (db.flagged[itemID] or AHQuickShared.IsItemFlagged("mailauction", itemID)) and true or false
end

local function CountFlagged()
    return AHQuickShared.CountFlagged("auction") + AHQuickShared.CountFlagged("mailauction")
end

-- Best-effort visual overlay on default container item buttons, same
-- pattern as AH QuickMail's gold dot (bottom-right) and AH QuickVendor's
-- red dot (bottom-left) - a third color in the one remaining corner so all
-- three can coexist visibly on the same item slot if something ever makes
-- that ambiguous.
local overlays = setmetatable({}, { __mode = "k" })

local function GetOverlay(button)
    local tex = overlays[button]
    if not tex then
        tex = button:CreateTexture(nil, "OVERLAY")
        tex:SetColorTexture(0.3, 0.8, 1, 1) -- small blue dot, top-left
        tex:SetSize(7, 7)
        tex:SetPoint("TOPLEFT", button, "TOPLEFT", 2, -2)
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
    if IsAuctionOnlyFlagged(itemID) then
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

local RefreshFlaggedWindow -- assigned by the window section below; called whenever a flag changes so the list stays live

AHQuickShared.RegisterFlagCategory("auction", function() return db.flagged end, function(itemID, isFlaggedNow)
    ForceContainerRefresh()
    if RefreshFlaggedWindow then RefreshFlaggedWindow() end
    if RefreshPanel then RefreshPanel() end
end)

-- Granular mode toggling can change which items belong in the window
-- (reading "mailauction" too, once on) and whether the Auction-only key
-- has a default binding yet - see EnsureAuctionOnlyKeyBound above.
AHQuickShared.OnGranularModeChanged(function(isGranular)
    if isGranular then EnsureAuctionOnlyKeyBound() end
    if RefreshFlaggedWindow then RefreshFlaggedWindow() end
    if RefreshPanel then RefreshPanel() end
end)

-- Tooltip annotation - same boxed-line system AH QuickMail's "Flagged for
-- Mail" and AH QuickVendor's "Flagged for Vendor" use, so all three read as
-- one consistent family (and merge into one box with AH QuickSuggest's own
-- line when applicable - see AHQuickShared.lua).
local function OnFlaggedTooltipItem(tooltip)
    local _, link = tooltip:GetItem()
    if not link then return end
    local itemID = GetItemIDFromLink(link)
    if IsAuctionOnlyFlagged(itemID) then
        AHQuickShared.AddBoxedTooltipLine(tooltip, "auction", "Interface\\Icons\\INV_Misc_Gavel_01", "Flagged for Auction House Only")
    end
end

if TooltipDataProcessor and TooltipDataProcessor.AddTooltipPostCall and Enum and Enum.TooltipDataType then
    TooltipDataProcessor.AddTooltipPostCall(Enum.TooltipDataType.Item, function(tooltip)
        if tooltip == GameTooltip then OnFlaggedTooltipItem(tooltip) end
    end)
elseif GameTooltip.HasScript and GameTooltip:HasScript("OnTooltipSetItem") then
    GameTooltip:HookScript("OnTooltipSetItem", OnFlaggedTooltipItem)
end

-- ---------------------------------------------------------------------------
-- Toggle flag keybind (default PAGEUP - works anywhere, not just at the
-- Auction House, since flagging usually happens while out looting/crafting).
-- ---------------------------------------------------------------------------
function AHQuickPost_ToggleFlagHoveredKey()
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

    if IsAuctionOnlyFlagged(itemID) then
        AHQuickShared.SetItemFlag("auction", itemID, false)
        print(PREFIX .. ("Unflagged %s."):format(link))
    else
        AHQuickShared.SetItemFlag("auction", itemID, true)
        print(PREFIX .. ("Flagged %s for the Auction House ONLY (granular) - open the Auction House to post it from the Flagged for Auction window, or hover it and press your post key."):format(link))
    end
end

-- ---------------------------------------------------------------------------
-- The Flagged for Auction window: every flagged item currently sitting in
-- your bags, one row per stack (mirrors AH QuickVendor's own FindFlaggedStacks
-- - itemID-based flagging, but posting itself always acts on one specific
-- bag/slot, same as PostSingleEntry already requires), with the first row
-- auto-selected and a Post button that posts the selection and advances to
-- the next row - streamlined one-key-per-item posting instead of hovering
-- and re-pressing the post key for each one by hand. Opens automatically
-- with the Auction House (toggle in Options), closes with it.
-- ---------------------------------------------------------------------------
local function FindFlaggedStacks()
    local stacks = {}
    for _, bag in ipairs(GetBagIndices()) do
        local numSlots = GetNumSlots(bag)
        if numSlots then
            for slot = 1, numSlots do
                local itemID, count, link = GetSlotInfo(bag, slot)
                if IsFlaggedForWindow(itemID) then
                    table.insert(stacks, { bag = bag, slot = slot, itemID = itemID, count = count, link = link })
                end
            end
        end
    end
    return stacks
end

local flaggedWindow
local currentStacks = {}
local selectedIndex
local selectedBag, selectedSlot -- the physical slot last selected, used to re-find the same stack across a refresh (see RefreshFlaggedWindow)

local function GetSelectedEntry()
    return selectedIndex and currentStacks[selectedIndex]
end

-- Blizzard's MoneyInputFrameTemplate doesn't expose an :Enable()/:Disable()
-- of its own (it's a plain container Frame, not an EditBox) - toggling
-- its actual gold/silver/copper child EditBoxes is what's needed.
-- Enumerated by GetChildren() rather than by guessing the template's
-- internal child names, so this doesn't depend on exactly how Blizzard
-- named them.
local function SetPriceInputEnabled(frame, enabled)
    for _, child in ipairs({ frame:GetChildren() }) do
        if child:GetObjectType() == "EditBox" then
            if enabled then child:Enable() else child:Disable() end
        end
    end
end

-- Shared by RefreshDetailsPanel and RefreshDetailsTotals - the total/
-- deposit/profit-loss math only ever depends on these values, no matter
-- which one just changed (a price edit, a duration click, or a fresh
-- selection). source is nil when called from a user edit (there's no
-- "source" for a manually-typed price).
local function UpdateTotalsDisplay(w, entry, unitPrice, qty, duration, source)
    local deposit = entry and ComputeDepositPreview(entry, qty, duration) or nil
    if unitPrice and unitPrice > 0 then
        local total = unitPrice * qty
        w.totalText:SetText(("Total: %s (x%d%s)"):format(FormatMoney(total), qty, source and (", " .. source) or ""))
        -- Net return for both real outcomes of posting, not the raw
        -- total - the user explicitly asked for the deposit's cost to
        -- come out of the "if sold" figure too (treated as spent the
        -- moment you post, not assumed refunded), so both numbers here
        -- are genuinely what you're left with afterward, not a sticker
        -- price.
        local netIfSold = total - (deposit or 0)
        local soldColor = netIfSold >= 0 and "|cff40ff40" or "|cffff4040"
        local soldSign = netIfSold >= 0 and "+" or "-"
        local profitLine = ("Net if sold: %s%s%s|r"):format(soldColor, soldSign, FormatMoney(math.abs(netIfSold)))
        if deposit then
            profitLine = profitLine .. ("   Net if unsold: |cffff4040-%s|r"):format(FormatMoney(deposit))
        end
        w.profitText:SetText(profitLine)
    else
        w.totalText:SetText("Enter a price to post with.")
        w.profitText:SetText("")
    end
    w.depositText:SetText(deposit and ("Est. deposit: %s"):format(FormatMoney(deposit)) or "")
end

-- Populates the details panel below the list (icon/name, editable price,
-- duration, total, deposit, profit/loss) from the entry's own freshly
-- computed suggestion - always called on selection change, so an edit
-- left in these controls for a PREVIOUSLY selected item never leaks onto
-- a newly selected one. PostSelectedEntry reads straight back out of
-- these same controls, so whatever's showing here is exactly what Post
-- will do.
local function RefreshDetailsPanel(entry)
    if not flaggedWindow then return end
    local w = flaggedWindow
    if not entry then
        w.detailsIcon:SetTexture(nil)
        w.detailsName:SetText("(none selected)")
        MoneyInputFrame_SetCopper(w.priceInputFrame, 0)
        SetPriceInputEnabled(w.priceInputFrame, false)
        w.durationButton:SetText("-")
        w.durationButton:Disable()
        w.totalText:SetText("")
        w.depositText:SetText("")
        w.profitText:SetText("")
        w.baitText:SetText("")
        w.resetButton:Disable()
        w.currentDurationIndex = nil
        return
    end

    SetPriceInputEnabled(w.priceInputFrame, true)
    w.durationButton:Enable()
    w.resetButton:Enable()
    w.detailsIcon:SetTexture(select(10, GetItemInfo(entry.link)) or 134400)
    w.detailsName:SetText(("%s x%d"):format(entry.link, entry.count or 1))

    local unitPrice, source = ComputePrice(entry.link, entry.itemID)
    local qty = ComputeQuantity(entry)
    local duration = ResolveDuration(entry.link)
    w.currentDurationIndex = duration
    w.durationButton:SetText(GetDurationLabels()[duration] or "-")
    MoneyInputFrame_SetCopper(w.priceInputFrame, unitPrice or 0)

    UpdateTotalsDisplay(w, entry, unitPrice, qty, duration, source)

    local bait = GetBaitInfo(entry.itemID)
    if bait then
        local baitQty = GetBaitQuantity(bait)
        w.baitText:SetText(("|cffffd200Bait listings detected:|r x%d at %s each (normal ~%s) - est. total %s to buy out, a real arbitrage opportunity."):format(
            baitQty, FormatMoney(bait.cheapPrice), FormatMoney(bait.normalPrice), FormatMoney(bait.cheapPrice * baitQty)))
    else
        w.baitText:SetText("")
    end
end

-- Recomputes the total/deposit/profit-loss lines from whatever's
-- currently in the price box/duration button, without touching either -
-- used whenever the user edits one of them, so their own edit is never
-- overwritten.
local function RefreshDetailsTotals()
    if not flaggedWindow then return end
    local w = flaggedWindow
    local entry = GetSelectedEntry()
    if not entry then return end
    local unitPrice = MoneyInputFrame_GetCopper(w.priceInputFrame)
    local qty = ComputeQuantity(entry)
    local duration = w.currentDurationIndex or ResolveDuration(entry.link)
    UpdateTotalsDisplay(w, entry, unitPrice, qty, duration, nil)
end

local rowPool = {}
local ROW_HEIGHT = 36
local LIST_WIDTH = 230

local function SelectIndex(index)
    selectedIndex = index
    local entry = GetSelectedEntry()
    selectedBag = entry and entry.bag
    selectedSlot = entry and entry.slot
    for i, row in ipairs(rowPool) do
        if row:IsShown() then
            if i == index then
                row.highlight:Show()
            else
                row.highlight:Hide()
            end
        end
    end
    RefreshDetailsPanel(entry)
    if flaggedWindow then
        if entry then
            flaggedWindow.postButton:Enable()
        else
            flaggedWindow.postButton:Disable()
        end
    end
end

local function GetRow(i)
    local row = rowPool[i]
    if row then return row end

    row = CreateFrame("Button", nil, flaggedWindow.listContent)
    row:SetSize(LIST_WIDTH, ROW_HEIGHT)
    row:RegisterForClicks("LeftButtonUp", "RightButtonUp") -- not from a template, so clicks aren't registered by default

    row.highlight = row:CreateTexture(nil, "BACKGROUND")
    row.highlight:SetAllPoints()
    row.highlight:SetColorTexture(0.3, 0.8, 1, 0.25)
    row.highlight:Hide()

    row.icon = row:CreateTexture(nil, "ARTWORK")
    row.icon:SetSize(28, 28)
    row.icon:SetPoint("LEFT", 2, 0)

    row.text = row:CreateFontString(nil, "ARTWORK", "GameFontHighlightSmall")
    row.text:SetPoint("TOPLEFT", row.icon, "TOPRIGHT", 6, -2)
    row.text:SetPoint("RIGHT", row, "RIGHT", -2, 0)
    row.text:SetJustifyH("LEFT")
    row.text:SetWordWrap(false)

    row.countText = row:CreateFontString(nil, "ARTWORK", "GameFontDisableSmall")
    row.countText:SetPoint("BOTTOMLEFT", row.icon, "BOTTOMRIGHT", 6, 2)
    row.countText:SetJustifyH("LEFT")

    row:SetScript("OnClick", function(self)
        if self.index then SelectIndex(self.index) end
    end)
    row:SetScript("OnEnter", function(self)
        -- Sets the real GameTooltip from this exact bag/slot - not just a
        -- preview, but the genuine hook the existing post-hovered keybind
        -- already reads (GameTooltip:GetItem()). This is what lets that
        -- same keybind post straight from a row in this window, with no
        -- separate code path of its own.
        if self.bag and self.slot then
            GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
            GameTooltip:SetBagItem(self.bag, self.slot)
            -- Pricing preview, appended to the same tooltip - reuses the
            -- exact ComputePrice/ComputeQuantity logic PostSingleEntry
            -- itself posts with, so this is never out of sync with what
            -- pressing Post would actually do.
            local entry = { bag = self.bag, slot = self.slot, itemID = self.itemID, link = self.link, count = self.count }
            local unitPrice, source = ComputePrice(self.link, self.itemID)
            if unitPrice then
                local qty = ComputeQuantity(entry)
                GameTooltip:AddLine(" ")
                GameTooltip:AddLine(("Suggested post price: %s each (%s)"):format(FormatMoney(unitPrice), source), 0.3, 0.9, 1)
                if qty > 1 then
                    GameTooltip:AddLine(("Total if posted: %s (x%d)"):format(FormatMoney(unitPrice * qty), qty), 0.3, 0.9, 1)
                end
                local deposit = ComputeDepositPreview(entry, qty)
                if deposit then
                    GameTooltip:AddLine(("Deposit cost: %s"):format(FormatMoney(deposit)), 1, 0.6, 0.3)
                end
            end
            GameTooltip:Show()
        end
    end)
    row:SetScript("OnLeave", function() GameTooltip:Hide() end)

    rowPool[i] = row
    return row
end

-- Pure UI rebuild from the CURRENT `currentStacks` - no bag scan. Split out
-- from RefreshFlaggedWindow so a successful post can update the list from
-- an optimistic in-memory edit (see PostSelectedEntry) without a live
-- rescan, which lags a frame or more behind the server actually removing
-- the posted item from its bag slot.
local function RebuildRows()
    local prevAnchor = flaggedWindow.listAnchor
    for i, entry in ipairs(currentStacks) do
        local row = GetRow(i)
        row.index = i
        row.bag = entry.bag
        row.slot = entry.slot
        row.itemID = entry.itemID
        row.link = entry.link
        row.count = entry.count
        row.icon:SetTexture(select(10, GetItemInfo(entry.link)) or 134400)
        row.text:SetText(entry.link)
        row.countText:SetText(entry.count and entry.count > 1 and ("x" .. entry.count) or "")
        row:ClearAllPoints()
        row:SetPoint("TOPLEFT", prevAnchor, "BOTTOMLEFT", 0, i == 1 and 0 or -2)
        row:Show()
        prevAnchor = row
    end
    for i = #currentStacks + 1, #rowPool do
        rowPool[i]:Hide()
    end
    flaggedWindow.listContent:SetHeight(math.max(1, #currentStacks * (ROW_HEIGHT + 2)))
    flaggedWindow.countText:SetText(("%d item(s) flagged for Auction"):format(CountFlagged()))
end

-- Re-picks the selection against the (already rebuilt) `currentStacks`:
-- same physical stack if it's still here (partial post - some of the
-- stack remains), otherwise whatever's now at the same list position (the
-- posted stack is gone, so this is effectively "the next item"), otherwise
-- the first row, otherwise nothing. This is what makes posting the
-- selected item automatically advance to the next one.
local function ReselectAfter(prevBag, prevSlot, prevIndex)
    local newIndex
    if prevBag then
        for i, s in ipairs(currentStacks) do
            if s.bag == prevBag and s.slot == prevSlot then
                newIndex = i
                break
            end
        end
    end
    if not newIndex and prevIndex and currentStacks[prevIndex] then
        newIndex = prevIndex
    end
    if not newIndex and #currentStacks > 0 then
        newIndex = 1
    end
    SelectIndex(newIndex)
end

-- Bait Auctions tab (stages 2-3) - a separate, independent row pool/list
-- from the Flagged tab's own (GetRow/RebuildRows above), since the two
-- tabs show entirely different data shapes: live bag stacks you can
-- select and post, vs. a read-only snapshot of whatever baitCache
-- currently holds (fed by the watchlist scanner and passive browsing -
-- see StartLiveScan's callers). Each row's own Buy button calls
-- BuyAllBaitListings (defined far above, near the other purchase code),
-- which re-reads GetBaitInfo fresh rather than trusting this row's
-- possibly-stale display.
local baitRowPool = {}
local BAIT_ROW_HEIGHT = 72

local function GetBaitRow(i)
    local row = baitRowPool[i]
    if row then return row end

    row = CreateFrame("Frame", nil, flaggedWindow.baitListContent)
    row:SetSize(LIST_WIDTH, BAIT_ROW_HEIGHT)

    row.icon = row:CreateTexture(nil, "ARTWORK")
    row.icon:SetSize(28, 28)
    row.icon:SetPoint("TOPLEFT", 2, 0)

    row.text = row:CreateFontString(nil, "ARTWORK", "GameFontHighlightSmall")
    row.text:SetPoint("TOPLEFT", row.icon, "TOPRIGHT", 6, -1)
    row.text:SetPoint("RIGHT", row, "RIGHT", -2, 0)
    row.text:SetJustifyH("LEFT")
    row.text:SetWordWrap(false)

    -- Anchored to grow DOWN from the name (not up from the icon's own
    -- bottom) - the estimated-total text is long enough to sometimes wrap
    -- to two lines, and growing upward from a bottom anchor would push
    -- it back into the icon/name instead of just taking more room below.
    row.priceText = row:CreateFontString(nil, "ARTWORK", "GameFontDisableSmall")
    row.priceText:SetPoint("TOPLEFT", row.text, "BOTTOMLEFT", 0, -2)
    row.priceText:SetPoint("RIGHT", row, "RIGHT", -2, 0)
    row.priceText:SetJustifyH("LEFT")
    row.priceText:SetWordWrap(true)

    row.buyButton = CreateFrame("Button", nil, row, "UIPanelButtonTemplate")
    row.buyButton:SetSize(LIST_WIDTH - 2, 18)
    row.buyButton:SetPoint("TOPLEFT", row.icon, "BOTTOMLEFT", 0, -16)
    row.buyButton:SetText("Buy All (bait)")
    row.buyButton:SetScript("OnClick", function(self) BuyAllBaitListings(self.itemID) end)

    baitRowPool[i] = row
    return row
end

RefreshBaitTab = function()
    if not flaggedWindow then return end

    local entries = {}
    for itemID, info in pairs(baitCache) do
        if (GetTime() - info.time) < BAIT_CACHE_LIFETIME then
            entries[#entries + 1] = { itemID = itemID, info = info }
        end
    end
    -- Most suspicious (biggest discount) first, same spirit as sorting by
    -- "how good an opportunity is this" rather than itemID or discovery
    -- order.
    table.sort(entries, function(a, b)
        return (a.info.cheapPrice / a.info.normalPrice) < (b.info.cheapPrice / b.info.normalPrice)
    end)

    local prevAnchor = flaggedWindow.baitListAnchor
    for i, e in ipairs(entries) do
        local row = GetBaitRow(i)
        row.itemID = e.itemID
        row.buyButton.itemID = e.itemID
        local name, _, _, _, _, _, _, _, _, texture = GetItemInfo(e.itemID)
        local count = GetBaitQuantity(e.info)
        row.icon:SetTexture(texture or 134400)
        row.text:SetText(name or ("item " .. e.itemID))
        row.priceText:SetText(("x%d at %s each (normal ~%s) - est. total %s"):format(
            count, FormatMoney(e.info.cheapPrice), FormatMoney(e.info.normalPrice), FormatMoney(e.info.cheapPrice * count)))
        row:ClearAllPoints()
        row:SetPoint("TOPLEFT", prevAnchor, "BOTTOMLEFT", 0, i == 1 and 0 or -2)
        row:Show()
        prevAnchor = row
    end
    for i = #entries + 1, #baitRowPool do
        baitRowPool[i]:Hide()
    end
    flaggedWindow.baitListContent:SetHeight(math.max(1, #entries * (BAIT_ROW_HEIGHT + 2)))
    if #entries == 0 then
        flaggedWindow.baitEmptyText:Show()
    else
        flaggedWindow.baitEmptyText:Hide()
    end

    -- Visible from the Flagged tab too (this button is never part of
    -- either mode-frames group - see SetMode - so it's always shown),
    -- specifically so a detection that happens while the player's looking
    -- at the OTHER tab is still noticeable without needing to blindly
    -- click over and check.
    if flaggedWindow.baitTabButton then
        flaggedWindow.baitTabButton:SetText(#entries > 0 and ("Bait Auctions (%d)"):format(#entries) or "Bait Auctions")
    end
end

RefreshFlaggedWindow = function()
    if not flaggedWindow then return end
    local prevBag, prevSlot, prevIndex = selectedBag, selectedSlot, selectedIndex
    currentStacks = FindFlaggedStacks()
    RebuildRows()
    ReselectAfter(prevBag, prevSlot, prevIndex)
end

-- Exposed globally so AH QuickMail.lua's "mailauction" category can
-- refresh this window/panel too, without creating a code dependency the
-- other direction (AH QuickMail never calls into AHQuickPost.lua's own
-- locals - just these two guarded entry points, same spirit as
-- AHQuickMail_RefreshPanel being called from AHQuickVendor.lua).
function AHQuickPost_RefreshFlaggedWindow()
    if RefreshFlaggedWindow then RefreshFlaggedWindow() end
end

function AHQuickPost_RefreshPanel()
    if RefreshPanel then RefreshPanel() end
end

-- Waits for a specific bag/slot to actually empty out or shrink (prevCount
-- was its count right after posting) before firing callback - used instead
-- of a fixed delay after a successful post. A fixed delay (v2.37's
-- original fix, 0.3s) assumed the server always removes the item from its
-- bag slot within that window; on a slower/higher-latency connection it
-- doesn't always, and a refresh that runs too early just re-finds the
-- "already posted" stack still sitting there, re-enabling Post Selected
-- for a second click that's now guaranteed to fail once the item really
-- does disappear moments later. Polls on BAG_UPDATE (fires on every bag
-- change, possibly more than once for one real change - cheap enough to
-- just re-check each time) with a generous fallback timeout in case the
-- slot never actually changes for some other reason.
local function WaitForSlotChange(bag, slot, prevCount, callback)
    local function SlotHasChanged()
        local _, count = GetSlotInfo(bag, slot)
        return not count or count < (prevCount or 1)
    end
    if SlotHasChanged() then
        callback()
        return
    end
    local watcher = CreateFrame("Frame")
    local elapsed = 0
    local MAX_WAIT = 8
    local function Finish()
        watcher:UnregisterAllEvents()
        watcher:SetScript("OnUpdate", nil)
        watcher:SetScript("OnEvent", nil)
        callback()
    end
    watcher:RegisterEvent("BAG_UPDATE")
    watcher:SetScript("OnEvent", function()
        if SlotHasChanged() then
            Finish()
        end
    end)
    watcher:SetScript("OnUpdate", function(self, delta)
        elapsed = elapsed + delta
        if elapsed >= MAX_WAIT then
            Finish()
        end
    end)
end

local function PostSelectedEntry()
    if InCombatLockdown() then
        print(ERR .. "Can't post while in combat.")
        return
    end
    if not IsAHOpen() then
        print(ERR .. "Open the Auction House first.")
        return
    end
    local entry = GetSelectedEntry()
    if not entry then
        print(WARN .. "No flagged item selected.")
        return
    end

    -- Reads straight back out of the details panel's own price box/
    -- duration button - whatever's showing there (the auto-computed
    -- suggestion, or the user's own edit) is exactly what gets posted.
    local priceOverride = flaggedWindow and MoneyInputFrame_GetCopper(flaggedWindow.priceInputFrame)
    local durationOverride = flaggedWindow and flaggedWindow.currentDurationIndex
    local ok, err, detail, skipReason = PostSingleEntry(entry, priceOverride, durationOverride)
    if skipReason then
        if NewAH then
            StartLiveScan(entry.itemID)
            print(WARN .. ("No price data yet for %s - checking the Auction House now, press Post again in a couple of seconds."):format(entry.link))
        else
            print(WARN .. ("Couldn't post %s - %s."):format(entry.link, skipReason))
        end
        RefreshFlaggedWindow()
    elseif ok then
        print(PREFIX .. ("Posted %s %s."):format(entry.link, detail))
        -- Waits for the server to actually remove/shrink this exact bag
        -- slot before rescanning - a rescan that runs before that happens
        -- just re-finds the "already posted" stack still sitting there,
        -- re-enabling Post Selected for a second click that's now
        -- guaranteed to fail once the item really does disappear moments
        -- later (see WaitForSlotChange above - this used to be a flat
        -- 0.3s delay, which wasn't always long enough). Also can't just
        -- optimistically remove the entry in-memory instead of waiting:
        -- ComputeQuantity can cap a post below the stack's full count
        -- (Auctionator's per-item-class default quantity setting), so a
        -- successful post doesn't always empty the slot - only a real
        -- rescan knows whether this stack is gone or just smaller now.
        -- The button is disabled meanwhile so that race isn't re-openable
        -- by a quick second click.
        if flaggedWindow then flaggedWindow.postButton:Disable() end
        local _, prevCount = GetSlotInfo(entry.bag, entry.slot)
        WaitForSlotChange(entry.bag, entry.slot, prevCount, function()
            if RefreshFlaggedWindow then RefreshFlaggedWindow() end
        end)
    else
        print(ERR .. ("Failed to post %s: %s"):format(entry.link, tostring(err)))
        RefreshFlaggedWindow()
    end
end

local function CreateFlaggedWindow()
    if flaggedWindow then return flaggedWindow end
    if not (AuctionHouseFrame or AuctionFrame) then return nil end
    local anchorFrame = AuctionHouseFrame or AuctionFrame

    local window = CreateFrame("Frame", "AHQuickPostFlaggedWindow", UIParent, BackdropTemplateMixin and "BackdropTemplate" or nil)
    window:SetSize(280, 650) -- +30 over the old 620 to fit the new scan-status row pushing everything below it down - estimate, bump further if it still looks clipped in-game
    window:SetPoint("TOPLEFT", anchorFrame, "TOPRIGHT", 4, 0)
    window:SetMovable(true)
    window:EnableMouse(true)
    window:RegisterForDrag("LeftButton")
    window:SetScript("OnDragStart", window.StartMoving)
    window:SetScript("OnDragStop", window.StopMovingOrSizing)
    if window.SetBackdrop then
        window:SetBackdrop({
            bgFile = "Interface/Tooltips/UI-Tooltip-Background",
            edgeFile = "Interface/Tooltips/UI-Tooltip-Border",
            edgeSize = 16,
            insets = { left = 4, right = 4, top = 4, bottom = 4 },
        })
        window:SetBackdropColor(0, 0, 0, 0.85)
    end

    local title = window:CreateFontString(nil, "ARTWORK", "GameFontNormal")
    title:SetPoint("TOPLEFT", 14, -12)
    title:SetText("Flagged for Auction")

    local closeButton = CreateFrame("Button", nil, window, "UIPanelCloseButton")
    closeButton:SetPoint("TOPRIGHT", -2, -2)
    closeButton:SetScript("OnClick", function() window:Hide() end)

    -- Tab bar - this window's first-ever tab system. "Flagged" is the
    -- original content (unchanged below); "Bait Auctions" is the new
    -- stage-2 list of every item the bait-detection system has flagged
    -- as suspiciously underpriced, whether or not you've flagged/own it -
    -- the watchlist (scanned in the background, see the Options panel)
    -- and passive browsing (stage 1) both feed this same baitCache.
    local flaggedTabButton = CreateFrame("Button", nil, window, "UIPanelButtonTemplate")
    flaggedTabButton:SetSize(90, 20)
    flaggedTabButton:SetPoint("TOPLEFT", title, "BOTTOMLEFT", 0, -6)
    flaggedTabButton:SetText("Flagged")

    local baitTabButton = CreateFrame("Button", nil, window, "UIPanelButtonTemplate")
    baitTabButton:SetSize(90, 20)
    baitTabButton:SetPoint("LEFT", flaggedTabButton, "RIGHT", 4, 0)
    baitTabButton:SetText("Bait Auctions")
    window.baitTabButton = baitTabButton -- so RefreshBaitTab (below) can show a live count on it, visible even while the Flagged tab is the one active

    -- Scan-status row - visible regardless of which tab is active (not
    -- parented into either flaggedModeFrames/baitModeFrames group below),
    -- since it's reporting on the auto-discovery scan this whole window
    -- kicks off on every AH visit (see StartAutoBrowseQuery), not on
    -- whichever tab's own content happens to be showing right now. Hidden
    -- entirely whenever there's nothing to report (browseScanTotal == 0 -
    -- bait detection off, or no browse results queued yet).
    local scanStatusText = window:CreateFontString(nil, "ARTWORK", "GameFontHighlightSmall")
    scanStatusText:SetPoint("TOPLEFT", flaggedTabButton, "BOTTOMLEFT", 2, -8)
    scanStatusText:SetText("")
    scanStatusText:Hide()
    window.scanStatusText = scanStatusText

    local scanStatusBar = CreateFrame("StatusBar", nil, window)
    scanStatusBar:SetSize(LIST_WIDTH + 36, 10) -- same width as listFrame below
    scanStatusBar:SetPoint("TOPLEFT", scanStatusText, "BOTTOMLEFT", 0, -3)
    scanStatusBar:SetStatusBarTexture("Interface\\TargetingFrame\\UI-StatusBar")
    scanStatusBar:SetStatusBarColor(0.3, 0.6, 1.0, 0.9)
    scanStatusBar:SetMinMaxValues(0, 1)
    scanStatusBar:SetValue(0)
    local scanStatusBarBG = scanStatusBar:CreateTexture(nil, "BACKGROUND")
    scanStatusBarBG:SetAllPoints(true)
    scanStatusBarBG:SetColorTexture(0.1, 0.1, 0.1, 0.6)
    scanStatusBar:Hide()
    window.scanStatusBar = scanStatusBar

    RefreshScanStatus = function()
        if not flaggedWindow then return end
        local total, done = browseScanTotal, browseScanDone
        if total <= 0 then
            scanStatusText:Hide()
            scanStatusBar:Hide()
            return
        end
        scanStatusText:Show()
        scanStatusBar:Show()
        scanStatusBar:SetMinMaxValues(0, total)
        scanStatusBar:SetValue(math.min(done, total))
        if done >= total then
            scanStatusText:SetText(("AH scan complete (%d items checked)"):format(total))
        else
            scanStatusText:SetText(("Scanning AH listings: %d / %d"):format(done, total))
        end
    end

    local countText = window:CreateFontString(nil, "ARTWORK", "GameFontHighlightSmall")
    countText:SetPoint("TOPLEFT", scanStatusBar, "BOTTOMLEFT", 0, -8)
    countText:SetText("0 item(s) flagged for Auction")
    window.countText = countText

    local listFrame = CreateFrame("Frame", nil, window, "BackdropTemplate")
    listFrame:SetPoint("TOPLEFT", countText, "BOTTOMLEFT", -2, -8)
    listFrame:SetSize(LIST_WIDTH + 36, 230)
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
    listContent:SetSize(LIST_WIDTH, 1)
    listScroll:SetScrollChild(listContent)
    window.listContent = listContent

    local listAnchor = CreateFrame("Frame", nil, listContent)
    listAnchor:SetSize(1, 1)
    listAnchor:SetPoint("TOPLEFT", listContent, "TOPLEFT", 0, 0)
    window.listAnchor = listAnchor

    -- Details panel for the currently selected item - always visible (not
    -- hover-only), so the user sees the whole shape of the post - price,
    -- duration, total, deposit - before clicking Post, and can edit the
    -- price or duration right here if the auto-computed suggestion isn't
    -- what they want this time.
    local detailsIcon = window:CreateTexture(nil, "ARTWORK")
    detailsIcon:SetSize(24, 24)
    detailsIcon:SetPoint("TOPLEFT", listFrame, "BOTTOMLEFT", 2, -10)
    window.detailsIcon = detailsIcon

    local detailsName = window:CreateFontString(nil, "ARTWORK", "GameFontHighlightSmall")
    detailsName:SetPoint("TOPLEFT", detailsIcon, "TOPRIGHT", 6, -1)
    detailsName:SetPoint("RIGHT", window, "RIGHT", -14, 0)
    detailsName:SetJustifyH("LEFT")
    detailsName:SetWordWrap(true)
    detailsName:SetText("(none selected)")
    window.detailsName = detailsName

    local priceLabel = window:CreateFontString(nil, "ARTWORK", "GameFontNormalSmall")
    priceLabel:SetPoint("TOPLEFT", detailsIcon, "BOTTOMLEFT", 0, -14)
    priceLabel:SetText("Price each:")

    -- Blizzard's own gold/silver/copper input widget (the same one Trade,
    -- Mail's "Send Money", and Guild Bank withdraw/deposit use) - matches
    -- the user's ask for icons-per-denomination like the bag window's own
    -- money display, rather than a single raw-copper number box. Needs an
    -- explicit global name (not anonymous) so its child edit boxes can be
    -- found; read/written via Blizzard's own MoneyInputFrame_GetCopper/
    -- SetCopper rather than touching those children directly.
    local priceInputFrame = CreateFrame("Frame", "AHQuickPostFlagPriceInput", window, "MoneyInputFrameTemplate")
    priceInputFrame:SetPoint("TOPLEFT", priceLabel, "BOTTOMLEFT", 2, -6)
    window.priceInputFrame = priceInputFrame
    for _, child in ipairs({ priceInputFrame:GetChildren() }) do
        if child:GetObjectType() == "EditBox" then
            child:HookScript("OnTextChanged", function() RefreshDetailsTotals() end)
        end
    end

    local durationLabel = window:CreateFontString(nil, "ARTWORK", "GameFontNormalSmall")
    durationLabel:SetPoint("TOPLEFT", priceInputFrame, "BOTTOMLEFT", -2, -10)
    durationLabel:SetText("Duration:")

    local durationButton = CreateFrame("Button", nil, window, "UIPanelButtonTemplate")
    durationButton:SetSize(60, 20)
    durationButton:SetPoint("LEFT", durationLabel, "RIGHT", 10, 0)
    durationButton:SetText("-")
    window.durationButton = durationButton
    durationButton:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_LEFT")
        GameTooltip:SetText("Click to cycle the auction duration for this post.", nil, nil, nil, nil, true)
        GameTooltip:Show()
    end)
    durationButton:SetScript("OnLeave", function() GameTooltip:Hide() end)
    durationButton:SetScript("OnClick", function()
        local labels = GetDurationLabels()
        local n = #labels
        local cur = window.currentDurationIndex or 1
        cur = (cur % n) + 1
        window.currentDurationIndex = cur
        durationButton:SetText(labels[cur])
        RefreshDetailsTotals()
    end)

    local totalText = window:CreateFontString(nil, "ARTWORK", "GameFontHighlightSmall")
    totalText:SetPoint("TOPLEFT", durationLabel, "BOTTOMLEFT", 2, -10)
    totalText:SetPoint("RIGHT", window, "RIGHT", -14, 0)
    totalText:SetJustifyH("LEFT")
    totalText:SetWordWrap(true)
    totalText:SetText("")
    window.totalText = totalText

    local profitText = window:CreateFontString(nil, "ARTWORK", "GameFontHighlightSmall")
    profitText:SetPoint("TOPLEFT", totalText, "BOTTOMLEFT", 0, -4)
    profitText:SetPoint("RIGHT", window, "RIGHT", -14, 0)
    profitText:SetJustifyH("LEFT")
    profitText:SetWordWrap(true)
    profitText:SetText("")
    window.profitText = profitText

    local depositText = window:CreateFontString(nil, "ARTWORK", "GameFontDisableSmall")
    depositText:SetPoint("TOPLEFT", profitText, "BOTTOMLEFT", 0, -4)
    depositText:SetPoint("RIGHT", window, "RIGHT", -14, 0)
    depositText:SetJustifyH("LEFT")
    depositText:SetText("")
    window.depositText = depositText

    -- Shows up only when this item's own last-known AH listings looked
    -- suspicious (see the bait-detection section above) - blank otherwise,
    -- so it never changes the panel's apparent layout for the common case
    -- of nothing detected.
    local baitText = window:CreateFontString(nil, "ARTWORK", "GameFontHighlightSmall")
    baitText:SetPoint("TOPLEFT", depositText, "BOTTOMLEFT", 0, -6)
    baitText:SetPoint("RIGHT", window, "RIGHT", -14, 0)
    baitText:SetJustifyH("LEFT")
    baitText:SetWordWrap(true)
    baitText:SetText("")
    window.baitText = baitText

    local resetButton = CreateFrame("Button", nil, window, "UIPanelButtonTemplate")
    resetButton:SetSize(140, 20)
    resetButton:SetPoint("TOPLEFT", baitText, "BOTTOMLEFT", 0, -6)
    resetButton:SetText("Reset to Suggested")
    resetButton:SetScript("OnClick", function() RefreshDetailsPanel(GetSelectedEntry()) end)
    window.resetButton = resetButton

    local postButton = CreateFrame("Button", nil, window, "UIPanelButtonTemplate")
    postButton:SetSize(232, 26)
    postButton:SetPoint("TOPLEFT", resetButton, "BOTTOMLEFT", 0, -12)
    postButton:SetText("Post Selected")
    postButton:SetScript("OnClick", PostSelectedEntry)
    window.postButton = postButton

    -- Nothing selected yet at creation time - RefreshDetailsPanel can't be
    -- used here since it checks `flaggedWindow`, which isn't assigned
    -- until this function returns below; just disable directly instead.
    SetPriceInputEnabled(priceInputFrame, false)
    durationButton:Disable()
    resetButton:Disable()

    -- A hover tooltip (like the "?" help icon pattern), not permanent
    -- inline text - the window is sized to fit its controls, not a long
    -- wrapped paragraph below them, and permanent text that doesn't fit
    -- renders past the backdrop's edge with no background of its own,
    -- floating directly over the 3D world behind it.
    local helpIcon = CreateFrame("Button", nil, window)
    helpIcon:SetSize(16, 16)
    helpIcon:SetPoint("RIGHT", closeButton, "LEFT", -6, 0)
    local helpIconText = helpIcon:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    helpIconText:SetAllPoints()
    helpIconText:SetText("|cffffd200(?)|r")
    local helpText = "Click a row to select it, or hover one and press your post keybind (default END) same as from your bags. The panel below shows exactly what posting will do - edit the price or click the duration button to change either before you post. Posting advances the selection to the next flagged item automatically. If the selected item's own listings look suspiciously underpriced elsewhere on the Auction House, a note appears below the deposit line. The Bait Auctions tab above lists every item detected this way, even ones you haven't flagged - add items to the watchlist in Options, or just browse the Auction House normally, to feed it. Its Buy All button buys out every such listing at once, always with a confirmation popup showing the real cost first. /qp bait off turns detection off entirely."
    helpIcon:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_LEFT")
        GameTooltip:SetText(helpText, nil, nil, nil, nil, true)
        GameTooltip:Show()
    end)
    helpIcon:SetScript("OnLeave", function() GameTooltip:Hide() end)

    -- Bait Auctions tab content - occupies the same general area as the
    -- Flagged tab's list + details panel combined, since there's nothing
    -- to select/edit here yet (stage 3 adds a Buy action; for now this is
    -- a read-only view of baitCache). Built as its own scroll frame rather
    -- than reusing listFrame, since the two tabs show unrelated data
    -- shapes - see RefreshBaitTab/GetBaitRow above for why they also have
    -- separate row pools.
    local baitListFrame = CreateFrame("Frame", nil, window, "BackdropTemplate")
    baitListFrame:SetPoint("TOPLEFT", countText, "BOTTOMLEFT", -2, -8)
    baitListFrame:SetSize(LIST_WIDTH + 36, 460)
    baitListFrame:SetBackdrop({
        bgFile = "Interface\\ChatFrame\\ChatFrameBackground",
        edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
        edgeSize = 12,
        insets = { left = 3, right = 3, top = 3, bottom = 3 },
    })
    baitListFrame:SetBackdropColor(0, 0, 0, 0.35)
    baitListFrame:SetBackdropBorderColor(0.5, 0.5, 0.5, 1)
    baitListFrame:Hide()
    window.baitListFrame = baitListFrame

    local baitListScroll = CreateFrame("ScrollFrame", nil, baitListFrame, "UIPanelScrollFrameTemplate")
    baitListScroll:SetPoint("TOPLEFT", baitListFrame, "TOPLEFT", 6, -6)
    baitListScroll:SetPoint("BOTTOMRIGHT", baitListFrame, "BOTTOMRIGHT", -28, 6)

    local baitListContent = CreateFrame("Frame", nil, baitListScroll)
    baitListContent:SetSize(LIST_WIDTH, 1)
    baitListScroll:SetScrollChild(baitListContent)
    window.baitListContent = baitListContent

    local baitListAnchor = CreateFrame("Frame", nil, baitListContent)
    baitListAnchor:SetSize(1, 1)
    baitListAnchor:SetPoint("TOPLEFT", baitListContent, "TOPLEFT", 0, 0)
    window.baitListAnchor = baitListAnchor

    local baitEmptyText = baitListFrame:CreateFontString(nil, "ARTWORK", "GameFontDisableSmall")
    baitEmptyText:SetPoint("TOPLEFT", baitListFrame, "TOPLEFT", 8, -8)
    baitEmptyText:SetPoint("RIGHT", baitListFrame, "RIGHT", -8, 0)
    baitEmptyText:SetJustifyH("LEFT")
    baitEmptyText:SetWordWrap(true)
    baitEmptyText:SetText("Nothing detected yet. Add items to the Bait Auction Watchlist in Options, or just browse/search the Auction House normally - either feeds this list. Buying isn't available yet - this tab only shows what's been detected so far.")
    baitEmptyText:Hide()
    window.baitEmptyText = baitEmptyText

    -- Tab switching - everything in flaggedModeFrames is this window's
    -- original (pre-tab) content, shown/hidden as one group; baitModeFrames
    -- is just the one new frame (its empty-state text is a child of it,
    -- so it doesn't need its own separate toggle).
    window.flaggedModeFrames = {
        countText, listFrame, detailsIcon, detailsName, priceLabel, priceInputFrame,
        durationLabel, durationButton, totalText, profitText, depositText, baitText,
        resetButton, postButton,
    }
    window.baitModeFrames = { baitListFrame }

    local function SetMode(mode)
        window.mode = mode
        local showFlagged = (mode ~= "bait")
        for _, f in ipairs(window.flaggedModeFrames) do
            if showFlagged then f:Show() else f:Hide() end
        end
        for _, f in ipairs(window.baitModeFrames) do
            if showFlagged then f:Hide() else f:Show() end
        end
        if showFlagged then
            flaggedTabButton:Disable()
            baitTabButton:Enable()
        else
            flaggedTabButton:Enable()
            baitTabButton:Disable()
            if RefreshBaitTab then RefreshBaitTab() end
        end
    end
    window.SetMode = SetMode
    flaggedTabButton:SetScript("OnClick", function() SetMode("flagged") end)
    baitTabButton:SetScript("OnClick", function() SetMode("bait") end)
    SetMode("flagged")

    -- Refreshed every few seconds UNCONDITIONALLY, not just while the Bait
    -- Auctions tab happens to be the one showing - per the user's explicit
    -- ask, a newly detected bait item should already be sitting in that
    -- list, ready to review, whenever they switch over, not only starting
    -- to populate at the moment they click the tab. UpdateBaitCache itself
    -- can't call RefreshBaitTab directly (it runs long before this file's
    -- forward-declared RefreshBaitTab local is assigned), so this polls
    -- instead - cheap even while hidden, since it's just texture/text/
    -- anchor updates, nothing that depends on the frame being shown.
    local baitRefreshElapsed = 0
    window:SetScript("OnUpdate", function(self, elapsed)
        baitRefreshElapsed = baitRefreshElapsed + elapsed
        if baitRefreshElapsed < 3 then return end
        baitRefreshElapsed = 0
        RefreshBaitTab()
    end)

    flaggedWindow = window
    return window
end

local function OnAuctionHouseShown()
    if not db.autoShowFlaggedWindow then return end
    local window = CreateFlaggedWindow()
    if window then
        window:Show()
        -- Reset selection on every fresh open - without this, a stack
        -- selected during a PREVIOUS Auction House visit this session
        -- (its bag/slot persisting in these upvalues after the window was
        -- hidden) could still match on re-open and win tier 1 of
        -- RefreshFlaggedWindow's reselect logic below, highlighting
        -- whatever list position that same stack happens to land at this
        -- time instead of the top row the user expects to see first.
        selectedBag, selectedSlot, selectedIndex = nil, nil, nil
        RefreshFlaggedWindow()
    end
end

local function OnAuctionHouseClosed()
    if flaggedWindow then flaggedWindow:Hide() end
end

local ahWindowWatcher = CreateFrame("Frame")
ahWindowWatcher:RegisterEvent("AUCTION_HOUSE_SHOW")
ahWindowWatcher:RegisterEvent("AUCTION_HOUSE_CLOSED")
ahWindowWatcher:SetScript("OnEvent", function(self, event)
    if event == "AUCTION_HOUSE_SHOW" then
        OnAuctionHouseShown()
    elseif event == "AUCTION_HOUSE_CLOSED" then
        OnAuctionHouseClosed()
    end
end)
-- Old-client fallback, same dual-path pattern as IsAHOpen() above.
if AuctionFrame then
    AuctionFrame:HookScript("OnShow", OnAuctionHouseShown)
    AuctionFrame:HookScript("OnHide", OnAuctionHouseClosed)
end

-- Manual show/hide, for when auto-show is off (or just to bring a hidden
-- window back) - only meaningful while the Auction House is actually open,
-- same as the posting itself.
function AHQuickPost_ToggleFlaggedWindow()
    if not IsAHOpen() then
        print(ERR .. "Open the Auction House first.")
        return
    end
    local window = CreateFlaggedWindow()
    if not window then
        print(ERR .. "Couldn't create the Flagged for Auction window on this client.")
        return
    end
    if window:IsShown() then
        window:Hide()
    else
        window:Show()
        selectedBag, selectedSlot, selectedIndex = nil, nil, nil -- see OnAuctionHouseShown's matching reset for why
        RefreshFlaggedWindow()
    end
end

-- ---------------------------------------------------------------------------
-- Options panel
-- ---------------------------------------------------------------------------
local function CaptureKeyLabel(key)
    return key or "Not Bound"
end

-- AddHelpText/AddSeparator are identical generic layout helpers in all
-- three feature files - kept once in AHQuickShared.lua instead, aliased
-- here so the rest of this file's existing call sites don't need to
-- change.
local AddHelpText = AHQuickShared.AddHelpText
local AddSeparator = AHQuickShared.AddSeparator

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

-- AddSeparator and the whole Profiles section (dropdown, buttons, popup
-- dialogs) now live in AHQuickShared.lua as AHQuickShared.BuildProfileSection
-- - shared verbatim by all three feature files instead of duplicated,
-- since the same profile is now selected in all three.

local function BuildOptionsPanel()
    local outerPanel = CreateFrame("Frame")
    outerPanel.name = "AH QuickPost"
    -- Everything below parents to `panel`, which this shadows to mean the
    -- scrollable content frame, not outerPanel itself - see
    -- AHQuickShared.CreateScrollableContent's comment for why.
    local panel, SetContentHeight, bottomBar = AHQuickShared.CreateScrollableContent(outerPanel)

    local title = panel:CreateFontString(nil, "ARTWORK", "GameFontNormalLarge")
    title:SetPoint("TOPLEFT", 16, -16)
    title:SetText("AH QuickPost")

    local subtitle = panel:CreateFontString(nil, "ARTWORK", "GameFontHighlightSmall")
    subtitle:SetPoint("TOPLEFT", title, "BOTTOMLEFT", 0, -8)
    subtitle:SetWidth(520)
    subtitle:SetJustifyH("LEFT")
    subtitle:SetText("Hover an item at the Auction House and press a key below to post it immediately. Prices come from Auctionator/Auctioneer if installed, or from AH QuickPost's own live Auction House scan otherwise. Flag items anywhere with the Mail/Auction Flagging key below, then post them all from the Flagged for Auction window that opens automatically with the Auction House.")

    -- Profiles: shared dropdown/buttons, same profile selectable from AH
    -- QuickMail's and AH QuickVendor's panels too - see AHQuickShared.lua.
    local profileListText, RefreshProfiles = AHQuickShared.BuildProfileSection(panel, subtitle,
        "AHQuickPostProfileDropdown", "AHQUICKPOST", "AH QuickPost",
        "Duration, undercut, and the overrides below belong to it.")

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
    -- Also commit on every keystroke (not just Enter/tab-away/Save): if
    -- the user types a new value and then switches characters (closing
    -- the panel, or a full relog) without ever triggering those events,
    -- nothing had actually been written to db yet, so what got saved -
    -- and what every other character on this profile saw - was silently
    -- the OLD value. Only commits a valid (>0) number, same guard as
    -- above, so a momentarily-empty box while retyping can't zero it out.
    undercutBox:SetScript("OnTextChanged", function(self)
        local n = self:GetNumber()
        if n and n > 0 then
            db.undercut = n
        end
    end)
    local undercutHelp = AddHelpText(panel, undercutLabel,
        "Your posted price is set to the lowest current price minus this many copper, so your auction lists just below it.",
        undercutLabel)

    local undercutSep = AddSeparator(panel, undercutHelp)

    -- Mail/Auction Flagging: every flagging keybind lives in ONE place now
    -- (not split between this panel and AH QuickMail's) - the default
    -- combined key, a granular toggle, and the two more specific keys it
    -- reveals. Rows built with the shared key-capture-row helper
    -- (AHQuickShared.BuildKeyCaptureRow) instead of each hand-rolling its
    -- own capture-frame/Apply/Clear boilerplate a 3rd/4th time.
    -- Fixed, not dynamic: the flagged-items list below lives in its own
    -- fixed-height nested scroll box regardless, so this only ever needs
    -- to be tall enough for the granular keybind rows when they're shown.
    local PANEL_CONTENT_HEIGHT = 1500

    local flagSectionLabel = panel:CreateFontString(nil, "ARTWORK", "GameFontNormalLarge")
    flagSectionLabel:SetPoint("TOPLEFT", undercutSep, "BOTTOMLEFT", 0, -16)
    flagSectionLabel:SetText("Mail/Auction Flagging")

    local combinedKeyLabel, combinedKeyButton, _, RefreshCombinedKey =
        AHQuickShared.BuildKeyCaptureRow(panel, flagSectionLabel, "Mail/Auction flag key (default):", "AHQUICKMAIL_TOGGLEFLAG")
    AHQuickShared.AddHelpIcon(panel, combinedKeyLabel,
        "Works anywhere. Flags the item for BOTH mailing (AH QuickMail's Fill Mail) AND this window - the key most people want.")

    local granularButton = CreateFrame("Button", nil, panel, "UIPanelButtonTemplate")
    granularButton:SetSize(220, 24)
    granularButton:SetPoint("TOPLEFT", combinedKeyLabel, "BOTTOMLEFT", 0, -16)
    local granularHelpIcon = AHQuickShared.AddHelpIcon(panel, granularButton,
        "When on, reveals separate Mail-only and Auction-only keys below, for finer control than the single combined key above.")

    local mailOnlyKeyLabel, mailOnlyKeyButton, mailOnlyKeyClear, RefreshMailOnlyKey =
        AHQuickShared.BuildKeyCaptureRow(panel, granularButton, "Mail-only flag key (granular):", "AHQUICKMAIL_TOGGLEFLAG_MAILONLY")
    local mailOnlyHelpIcon = AHQuickShared.AddHelpIcon(panel, mailOnlyKeyLabel,
        "Flags for mailing only - won't appear in this window.")

    local auctionOnlyKeyLabel, auctionOnlyKeyButton, auctionOnlyKeyClear, RefreshAuctionOnlyKey =
        AHQuickShared.BuildKeyCaptureRow(panel, mailOnlyKeyLabel, "Auction-only flag key (granular):", "AHQUICKPOST_TOGGLEFLAG")
    local auctionOnlyHelpIcon = AHQuickShared.AddHelpIcon(panel, auctionOnlyKeyLabel,
        "Flags for this window only - won't show up for AH QuickMail's Fill Mail.")

    -- Invisible anchor, repositioned (not the granular rows themselves) so
    -- flagKeySep always ends up right after whichever row is currently
    -- last-visible - same technique as AH QuickMail's panel used to use
    -- for this before the section moved here.
    local flagKeySectionEnd = CreateFrame("Frame", nil, panel)
    flagKeySectionEnd:SetSize(1, 1)
    local flagKeySep = AddSeparator(panel, flagKeySectionEnd, 0)

    local function RefreshFlagKeySection()
        local on = AHQuickShared.IsGranularMailAuction()
        RefreshCombinedKey()
        mailOnlyKeyLabel:SetShown(on)
        mailOnlyKeyButton:SetShown(on)
        mailOnlyKeyClear:SetShown(on)
        mailOnlyHelpIcon:SetShown(on)
        auctionOnlyKeyLabel:SetShown(on)
        auctionOnlyKeyButton:SetShown(on)
        auctionOnlyKeyClear:SetShown(on)
        auctionOnlyHelpIcon:SetShown(on)
        if on then
            RefreshMailOnlyKey()
            RefreshAuctionOnlyKey()
        end
        granularButton:SetText(on and "Granular Keybinds: ON" or "Granular Keybinds: OFF")
        flagKeySectionEnd:ClearAllPoints()
        if on then
            flagKeySectionEnd:SetPoint("TOPLEFT", auctionOnlyKeyButton, "BOTTOMLEFT", 0, 0)
        else
            flagKeySectionEnd:SetPoint("TOPLEFT", granularButton, "BOTTOMLEFT", 0, 0)
        end
        SetContentHeight(PANEL_CONTENT_HEIGHT)
    end

    granularButton:SetScript("OnClick", function()
        AHQuickShared.SetGranularMailAuction(not AHQuickShared.IsGranularMailAuction())
        RefreshFlagKeySection()
    end)

    local autoShowButton = CreateFrame("Button", nil, panel, "UIPanelButtonTemplate")
    autoShowButton:SetSize(300, 24)
    autoShowButton:SetPoint("TOPLEFT", flagKeySep, "BOTTOMLEFT", 0, -16)
    local function RefreshAutoShowButton()
        autoShowButton:SetText(db.autoShowFlaggedWindow and "Auto-Show Flagged Window: ON" or "Auto-Show Flagged Window: OFF")
    end
    autoShowButton:SetScript("OnClick", function()
        db.autoShowFlaggedWindow = not db.autoShowFlaggedWindow
        RefreshAutoShowButton()
    end)
    local autoShowHelp = AddHelpText(panel, autoShowButton,
        "When on, the Flagged for Auction window opens automatically every time you open the Auction House. When off, use the button below (or /qp window) to bring it up.",
        autoShowButton)

    local showNowButton = CreateFrame("Button", nil, panel, "UIPanelButtonTemplate")
    showNowButton:SetSize(220, 24)
    showNowButton:SetPoint("TOPLEFT", autoShowHelp, "BOTTOMLEFT", 0, -12)
    showNowButton:SetText("Show Flagged Window Now")
    showNowButton:SetScript("OnClick", function()
        AHQuickPost_ToggleFlaggedWindow()
    end)
    local showNowHelp = AddHelpText(panel, showNowButton,
        "Only works while the Auction House is open - same as pressing the Post button on a row in that window.",
        showNowButton)

    local flaggedLabel = panel:CreateFontString(nil, "ARTWORK", "GameFontNormal")
    flaggedLabel:SetPoint("TOPLEFT", showNowHelp, "BOTTOMLEFT", 0, -16)
    flaggedLabel:SetText(("Items in the Flagged for Auction window (this profile): %d"):format(CountFlagged()))

    local clearAllFlagsButton = CreateFrame("Button", nil, panel, "UIPanelButtonTemplate")
    clearAllFlagsButton:SetSize(150, 24)
    clearAllFlagsButton:SetPoint("LEFT", flaggedLabel, "RIGHT", 12, 0)
    clearAllFlagsButton:SetText("Clear Auction-Only Flags")

    local RefreshFlaggedList -- assigned just below; referenced by the confirm dialog

    StaticPopupDialogs["AHQUICKPOST_CLEAR_FLAGS"] = {
        text = "Clear all %d Auction-ONLY flagged item(s) for profile '%s'? This does not clear AH QuickMail's combined Mail/Auction flags - use its own Clear All Flags for those. Affects every character on that profile.",
        button1 = "Clear",
        button2 = "Cancel",
        OnAccept = function()
            wipe(db.flagged)
            ForceContainerRefresh()
            if RefreshFlaggedWindow then RefreshFlaggedWindow() end
            flaggedLabel:SetText(("Items in the Flagged for Auction window (this profile): %d"):format(CountFlagged()))
            if RefreshFlaggedList then RefreshFlaggedList() end
            print(PREFIX .. "Cleared all Auction-only flags for this profile.")
        end,
        timeout = 0, whileDead = true, hideOnEscape = true, preferredIndex = 3,
    }
    clearAllFlagsButton:SetScript("OnClick", function()
        StaticPopup_Show("AHQUICKPOST_CLEAR_FLAGS", AHQuickShared.CountFlagged("auction"), AHQuickShared.GetActiveProfileName())
    end)

    local flaggedHelp = panel:CreateFontString(nil, "ARTWORK", "GameFontDisableSmall")
    flaggedHelp:SetPoint("TOPLEFT", flaggedLabel, "BOTTOMLEFT", 0, -10)
    flaggedHelp:SetWidth(520)
    flaggedHelp:SetJustifyH("LEFT")
    flaggedHelp:SetText("Includes items flagged via either key (combined or Auction-only). Flags belong to this profile, not any one character - they persist across sessions and reloads/updates until removed.")

    local flaggedListBottom
    flaggedListBottom, RefreshFlaggedList = AHQuickShared.BuildFlaggedItemsSection(panel, flaggedHelp, {
        displayName = "AH QuickPost",
        getFlagged = function() return db.flagged end,
        setFlag = function(itemID, value) AHQuickShared.SetItemFlag("auction", itemID, value) end,
        afterChange = function()
            ForceContainerRefresh()
            if RefreshFlaggedWindow then RefreshFlaggedWindow() end
            flaggedLabel:SetText(("Flagged items (this profile): %d"):format(CountFlagged()))
        end,
    })

    local flaggedSep = AddSeparator(panel, flaggedListBottom)

    -- Bait Auction Watchlist (stage 2) - a separate, unrelated list from
    -- the flagged-for-posting one above. Items here are scanned
    -- round-robin in the background (see watchlistTicker near
    -- StartLiveScan) whenever the Auction House is open, feeding the
    -- "Bait Auctions" tab in the Flagged for Auction window even for
    -- items you've never flagged/don't own. Reuses the same
    -- BuildFlaggedItemsSection component as the list above - it only
    -- ever needed a getFlagged/setFlag pair, never the exclusive-flag
    -- registry, so a plain itemID set works here just as well.
    local baitDetectButton = CreateFrame("Button", nil, panel, "UIPanelButtonTemplate")
    baitDetectButton:SetSize(220, 24)
    baitDetectButton:SetPoint("TOPLEFT", flaggedSep, "BOTTOMLEFT", 0, -16)
    local function RefreshBaitDetectButton()
        baitDetectButton:SetText(db.baitDetectEnabled and "Bait Detection: ON" or "Bait Detection: OFF")
    end
    baitDetectButton:SetScript("OnClick", function()
        db.baitDetectEnabled = not db.baitDetectEnabled
        RefreshBaitDetectButton()
    end)
    local baitDetectHelp = AddHelpText(panel, baitDetectButton,
        "When on, AH QuickPost watches for a small number of listings priced suspiciously far below the rest - a likely mispricing worth buying out. Same as /qp bait on|off.",
        baitDetectButton)

    local baitWatchlistLabel = panel:CreateFontString(nil, "ARTWORK", "GameFontNormal")
    baitWatchlistLabel:SetPoint("TOPLEFT", baitDetectHelp, "BOTTOMLEFT", 0, -16)
    baitWatchlistLabel:SetText("Bait Auction Watchlist")

    local baitWatchlistHelp = panel:CreateFontString(nil, "ARTWORK", "GameFontDisableSmall")
    baitWatchlistHelp:SetPoint("TOPLEFT", baitWatchlistLabel, "BOTTOMLEFT", 0, -6)
    baitWatchlistHelp:SetWidth(520)
    baitWatchlistHelp:SetJustifyH("LEFT")
    baitWatchlistHelp:SetText("Items added here are checked periodically even if you never search for them yourself - see the Bait Auctions tab in the Flagged for Auction window. Unrelated to the flagged-for-posting list above; adding an item here never flags it for posting.")

    local baitWatchlistBottom, RefreshBaitWatchlistList = AHQuickShared.BuildFlaggedItemsSection(panel, baitWatchlistHelp, {
        displayName = "Bait Watchlist",
        getFlagged = function() return db.baitWatchlist end,
        setFlag = function(itemID, value)
            if value then
                db.baitWatchlist[itemID] = true
            else
                db.baitWatchlist[itemID] = nil
            end
        end,
    })

    local baitWatchlistSep = AddSeparator(panel, baitWatchlistBottom)

    -- Save Settings: every setting above already saves the instant you set
    -- it (click, Enter, tabbing away, or now just typing) - this button is
    -- mostly a visible confirmation that it's all saved to this
    -- character's current profile. Parented to bottomBar (fixed to the
    -- bottom of outerPanel, outside the scroll frame), not panel, so it
    -- stays in view instead of scrolling away with the rest of the content.
    local saveButton = CreateFrame("Button", nil, bottomBar, "UIPanelButtonTemplate")
    saveButton:SetSize(140, 26)
    saveButton:SetPoint("BOTTOMRIGHT", bottomBar, "BOTTOMRIGHT", -8, 5)
    saveButton:SetText("Save Settings")
    saveButton:SetScript("OnClick", function()
        local n = undercutBox:GetNumber()
        if n and n > 0 then
            db.undercut = n
        end
        print(PREFIX .. ("Settings saved to profile '%s' (character %s)."):format(AHQuickShared.GetActiveProfileName(), AHQuickShared.myCharKey))
    end)
    -- A hover tooltip, not AddHelpText's permanent label line - saveButton
    -- now lives in bottomBar (fixed, outside the scrollable content), so a
    -- separate always-visible text line anchored to it would render in the
    -- wrong place (behind/outside the scroll frame's visible area).
    saveButton:HookScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        GameTooltip:SetText("Everything above already saves as you set it - this just makes sure anything still being typed is committed too, and confirms it in chat.", nil, nil, nil, nil, true)
        GameTooltip:Show()
    end)
    saveButton:HookScript("OnLeave", function() GameTooltip:Hide() end)

    local function RefreshAll()
        RefreshProfiles()
        RefreshKey1()
        RefreshKey2()
        durationHelp:SetText("How long each auction runs once posted: " .. table.concat(GetDurationLabels(), ", ") .. ".")
        undercutBox:SetNumber(db.undercut)
        RefreshDurationButtons()
        RefreshBoE()
        RefreshReagent()
        RefreshFlagKeySection()
        RefreshAutoShowButton()
        flaggedLabel:SetText(("Items in the Flagged for Auction window (this profile): %d"):format(CountFlagged()))
        RefreshFlaggedList()
        RefreshBaitDetectButton()
        RefreshBaitWatchlistList()
    end
    outerPanel:SetScript("OnShow", RefreshAll)
    RefreshPanel = RefreshAll -- lets AHQuickShared.OnProfileChanged (registered at file top) refresh this panel's own controls too, from any panel/slash command that changed the profile

    RefreshFlagKeySection()
    SetContentHeight(PANEL_CONTENT_HEIGHT)

    if Settings and Settings.RegisterCanvasLayoutCategory then
        local category = Settings.RegisterCanvasLayoutCategory(outerPanel, outerPanel.name)
        category.ID = outerPanel.name
        Settings.RegisterAddOnCategory(category)
        AHQuickPost_OptionsCategory = category
    elseif InterfaceOptions_AddCategory then
        InterfaceOptions_AddCategory(outerPanel)
        AHQuickPost_OptionsPanel = outerPanel
    end

    return outerPanel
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

    elseif cmd == "window" then
        AHQuickPost_ToggleFlaggedWindow()

    elseif cmd == "autowindow" then
        if rest == "on" then
            db.autoShowFlaggedWindow = true
            print(PREFIX .. "Auto-show Flagged for Auction window: ON.")
        elseif rest == "off" then
            db.autoShowFlaggedWindow = false
            print(PREFIX .. "Auto-show Flagged for Auction window: OFF.")
        else
            print(ERR .. "Usage: /qp autowindow on|off")
        end

    elseif cmd == "bait" then
        if rest == "on" then
            db.baitDetectEnabled = true
            print(PREFIX .. "Bait listing detection: ON.")
        elseif rest == "off" then
            db.baitDetectEnabled = false
            print(PREFIX .. "Bait listing detection: OFF.")
        else
            print(ERR .. "Usage: /qp bait on|off")
        end

    elseif cmd == "clearflags" then
        wipe(db.flagged)
        ForceContainerRefresh()
        if RefreshFlaggedWindow then RefreshFlaggedWindow() end
        if RefreshPanel then RefreshPanel() end
        print(PREFIX .. "Cleared all Auction-only flags for profile '" .. AHQuickShared.GetActiveProfileName() .. "'. (Use /qm clear for AH QuickMail's combined Mail/Auction flags.)")

    elseif cmd == "flagged" then
        print(PREFIX .. CountFlagged() .. " item(s) in the Flagged for Auction window (profile '" .. AHQuickShared.GetActiveProfileName() .. "').")
        for itemID in pairs(db.flagged) do
            print(PREFIX .. "  flagged itemID (Auction-only): " .. tostring(itemID))
        end
        for itemID in pairs(AHQuickShared.GetFlaggedTable("mailauction")) do
            print(PREFIX .. "  flagged itemID (combined Mail/Auction): " .. tostring(itemID))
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
                print(ERR .. "Usage: /qp profile switch <name>")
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
                print(ERR .. "Usage: /qp profile assign <CharName[-Realm]> <ProfileName>")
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
            print(ERR .. "Usage: /qp profile [list | switch <name> | delete | default | assign <char[-realm]> <profile> | repair]")
        end

    elseif cmd == "options" or cmd == "config" then
        AHQuickPost_OpenOptions()

    else
        print(PREFIX .. "Commands: /qp post | duration <1-3> | durationboe <1-3|default> | durationreagent <1-3|default> | undercut <copper> | window | autowindow on|off | bait on|off | flagged | clearflags | profile [...] | options")
        print(PREFIX .. "Hover an item at the Auction House and press your keybind (default END) to post it.")
        print(PREFIX .. "Flag items anywhere for this window using AH QuickMail's combined Mail/Auction key (default HOME) - post them all from the Flagged for Auction window. (/qp's own Auction-only key is a granular option - see AH QuickMail's Options panel.)")
        print(PREFIX .. "/qp profile lets you create/switch/delete profiles and assign one to any character, even ones not logged in.")
    end
end
