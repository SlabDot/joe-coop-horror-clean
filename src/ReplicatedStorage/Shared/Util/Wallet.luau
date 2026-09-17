--!strict
--[[
	Wallet — "how much cash does this client have, right now?"
	-------------------------------------------------------------------------------
	One reader for the replicated cash mirror, because four surfaces were about to
	grow four copies of it (the shop, the decor shop, the item shop, the sell
	shop) and the mirror has two traps that each copy would have to know about:

	  1. IT IS NOT THERE ON JOIN. `player.PlayerData.Cash` is a ValueBase created by
	     DataManager's mirror (MIRROR_KEYS) and lands some frames after the player
	     does. A `WaitForChild("PlayerData", 30)` that times out gives up forever —
	     see ClientReady, which exists because of exactly that bug. `Get` reads a
	     missing mirror as 0, which makes everything look unaffordable: the safe way
	     to be wrong, and it corrects itself the moment the value arrives.

	  2. IT CHANGES CONSTANTLY. Tips land every few seconds, so anything bound to
	     `Changed` runs all day. `OnChanged` is a plain hook — callers are expected
	     to be cheap and to no-op when their panel is closed. See ShopCard's
	     `SetAffordable`, which caches its state on the button and writes nothing
	     when a repaint changes nothing.

	Client-only by construction: it reads the LocalPlayer's own mirror. A server
	require finds no LocalPlayer and `Get` answers 0.
--]]

local Players = game:GetService("Players")

local Wallet = {}

local player = Players.LocalPlayer

local function cashValue(): ValueBase?
	if not player then return nil end
	local folder = player:FindFirstChild("PlayerData")
	local value = folder and folder:FindFirstChild("Cash")
	return (value and value:IsA("ValueBase")) and value or nil
end

-- The player's cash. 0 when the mirror has not arrived yet (see trap 1).
function Wallet.Get(): number
	local value = cashValue()
	return value and (tonumber((value :: any).Value) or 0) or 0
end

--[[
	Call `fn(cash)` whenever the balance changes, and once immediately with the
	current value so a caller never has to paint its first state itself.

	Binding is deferred until the mirror exists — the callback simply starts firing
	when it does, so a shop built during the join gap still ends up correct.
]]
function Wallet.OnChanged(fn: (number) -> ())
	local function bind(): boolean
		local value = cashValue()
		if not value then return false end
		;(value :: any):GetPropertyChangedSignal("Value"):Connect(function()
			fn(Wallet.Get())
		end)
		fn(Wallet.Get())
		return true
	end

	if bind() then return end
	task.spawn(function()
		if not player then return end
		local folder = player:WaitForChild("PlayerData", 60)
		if folder then folder:WaitForChild("Cash", 60) end
		if not bind() then
			warn("[Wallet] PlayerData.Cash mirror never arrived; prices stay unpriced")
		end
	end)
end

return Wallet
