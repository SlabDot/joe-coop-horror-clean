-- BoostConfig: tiered boost purchases (CashBoost, PeopleBoost). Tiers must be listed in
-- ascending Multiplier order. Price is display only: the real charge is the dev product's
-- dashboard price. DevProductId 0 = no product yet.

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local P = require(ReplicatedStorage.Shared.Config.DevProducts).Pending

local BoostConfig = {}

-- 8x is the cap so the economy can't break.
BoostConfig.CashBoost = {
    { DevProductId = P.CashBoost2x, Multiplier = 2, Price = 9   },
    { DevProductId = P.CashBoost4x, Multiplier = 4, Price = 29  },
    { DevProductId = P.CashBoost6x, Multiplier = 6, Price = 69  },
    { DevProductId = P.CashBoost8x, Multiplier = 8, Price = 129 },
}

BoostConfig.PeopleBoost = {
    { DevProductId = P.PeopleBoost2x, Multiplier = 2, Price = 9   },
    { DevProductId = P.PeopleBoost4x, Multiplier = 4, Price = 29  },
    { DevProductId = P.PeopleBoost6x, Multiplier = 6, Price = 69  },
    { DevProductId = P.PeopleBoost8x, Multiplier = 8, Price = 129 },
}

-- Returns the next purchasable tier for the given boost and current multiplier
-- (the first tier whose Multiplier is strictly greater than current).
-- Returns nil if the player is already at max tier.
function BoostConfig.GetNextTier(boostName, currentMultiplier)
    local list = BoostConfig[boostName]
    if not list then return nil end
    for _, tier in ipairs(list) do
        if tier.Multiplier > currentMultiplier then
            return tier
        end
    end
    return nil
end

-- Lookup the boost name + tier data for a given dev product id.
function BoostConfig.FindByProductId(productId)
    for boostName, list in pairs(BoostConfig) do
        if type(list) == "table" and (boostName == "CashBoost" or boostName == "PeopleBoost") then
            for _, tier in ipairs(list) do
                if tier.DevProductId == productId then
                    return boostName, tier
                end
            end
        end
    end
    return nil, nil
end

return BoostConfig
