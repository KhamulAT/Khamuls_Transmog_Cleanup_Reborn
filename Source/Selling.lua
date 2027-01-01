local _, addon = ...
local L = LibStub("AceLocale-3.0"):GetLocale("KhamulsTransmogCleanup")

local Selling = {}
addon.Selling = Selling

local SELL_INTERVAL = 0.2

local ticker, queue, queueIndex
local totalCopper, soldCount, hasMore
-- lastSold: the entry most recently handed to UseContainerItem.
-- awaiting: an entry whose sale waits on the trade-timer prompt.
local lastSold, awaiting

function Selling:IsInProgress()
    return ticker ~= nil
end

local function Report()
    if soldCount > 0 then
        addon.Addon:Print(L["SOLD_SUMMARY"]:format(soldCount, GetMoneyString(totalCopper, true)))
        if hasMore then
            addon.Addon:Print(L["SOLD_MORE_REMAINING"])
        end
    end
end

local function Finish()
    if ticker then
        ticker:Cancel()
        ticker = nil
    end
    Report()
    queue = nil
    lastSold, awaiting = nil, nil
    addon.MainFrame:QueueRefresh()
end

local function CountSold(entry)
    totalCopper = totalCopper + entry.copper
    soldCount = soldCount + 1
    entry.counted = true
    if addon.db.global.filters.verbose then
        addon.Addon:Print(L["SOLD_ITEM"]:format(entry.itemLink, GetMoneyString(entry.copper, true)))
    end
end

local function UncountSold(entry)
    if not entry.counted then return end
    totalCopper = totalCopper - entry.copper
    soldCount = soldCount - 1
    entry.counted = nil
end

-- Holds the queue until the trade-timer prompt is settled, then counts the
-- item only if it actually left the bag. Returns true while still waiting.
local function SettleAwaiting()
    if CursorHasItem() then return true end
    local info = C_Container.GetContainerItemInfo(awaiting.bag, awaiting.slot)
    if info and info.itemID == awaiting.itemID then
        -- Locked: the sale is still in flight. Unlocked: the prompt was cancelled.
        if info.isLocked then return true end
    else
        CountSold(awaiting)
    end
    awaiting = nil
    return false
end

local function SellNext()
    if awaiting and SettleAwaiting() then return end

    queueIndex = queueIndex + 1
    local entry = queue and queue[queueIndex]
    if not entry then
        Finish()
        return
    end

    -- Re-validate the slot right before selling: bags can shift. On any
    -- mismatch skip the entry — never re-resolve, never sell a wrong item.
    local info = C_Container.GetContainerItemInfo(entry.bag, entry.slot)
    if info and info.itemID == entry.itemID and not info.isLocked then
        entry.copper = entry.sellPrice * (info.stackCount or entry.count)
        lastSold = entry
        C_Container.UseContainerItem(entry.bag, entry.slot)
        -- The trade-timer prompt may already have claimed this entry.
        if awaiting ~= entry then
            CountSold(entry)
        end
    end
end

-- The client put a still-tradeable item on the cursor instead of selling it
-- and asks for confirmation. Hold the queue until that is settled.
function Selling:OnTradeTimerConfirm(itemLink)
    if not self:IsInProgress() or not lastSold then return end
    -- Only react to our own sale, not one the player started by hand.
    local itemID = itemLink and addon.Compat.GetItemInfoInstant(itemLink)
    if itemID ~= lastSold.itemID then return end

    UncountSold(lastSold)
    awaiting = lastSold
    if addon.db.global.filters.sellTradeable then
        -- Opted in: answer Blizzard's prompt on the player's behalf. The
        -- dialog closes by itself once the cursor is empty.
        SellCursorItem()
    end
end

-- Sells one item on the player's request from its row, past every filter, the
-- ignore flag and the auction threshold. Never while a batch sale runs.
function Selling:SellSingle(item)
    if self:IsInProgress() or not addon.merchantOpen then return end

    -- Same re-validation as the batch: on any mismatch, sell nothing.
    local info = C_Container.GetContainerItemInfo(item.bag, item.slot)
    if not (info and info.itemID == item.itemID and not info.isLocked) then return end

    C_Container.UseContainerItem(item.bag, item.slot)
    -- A still-tradeable item opens Blizzard's confirmation instead of selling,
    -- so only report the sales that happen right away.
    if addon.db.global.filters.verbose and not item.isTradeable then
        local copper = item.sellPrice * (info.stackCount or item.count)
        addon.Addon:Print(L["SOLD_ITEM"]:format(item.itemLink, GetMoneyString(copper, true)))
    end
end

-- items: the current (unfiltered-for-sale) dataset shown in the list.
function Selling:Start(items)
    if self:IsInProgress() then return end
    if not addon.merchantOpen then return end

    queue = addon.Filters.GetSellableItems(items)
    if #queue == 0 then
        queue = nil
        return
    end

    -- Cheapest first: if anything goes wrong, the least value is at risk.
    table.sort(queue, function(a, b)
        return a.sellPrice * a.count < b.sellPrice * b.count
    end)

    hasMore = false
    if addon.db.global.filters.safeguard and #queue > addon.SAFEGUARD_LIMIT then
        hasMore = true
        for i = #queue, addon.SAFEGUARD_LIMIT + 1, -1 do
            queue[i] = nil
        end
    end

    queueIndex = 0
    totalCopper = 0
    soldCount = 0
    ticker = C_Timer.NewTicker(SELL_INTERVAL, SellNext)
    addon.MainFrame:UpdateSellButton()
end

-- Called when the merchant closes; selling without a merchant is impossible.
function Selling:Abort()
    if not self:IsInProgress() then return end
    ticker:Cancel()
    ticker = nil
    Report()
    queue = nil
    lastSold, awaiting = nil, nil
end
