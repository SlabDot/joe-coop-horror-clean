# Monetization

What is sold, what is deliberately not sold, where ids live, and the checklist before release.
Progression, currency and the earned shop are specified in [PROGRESSION.md](PROGRESSION.md); values live
in [BALANCE.md](BALANCE.md).

## The rule this document exists to enforce

> Nothing sold for Robux may change the outcome of a round.

This is a co-op horror game with one shared antagonist. Every player in the house shares Joe, shares the
round clock, and shares the loss. That has two consequences most Roblox economies do not have:

1. **A pay-to-win purchase is bought against the other three players, not against the game.** If a paid
   perk makes Joe easier to evade, the paying player's round is easier and the non-paying players'
   rounds are *also* easier — which does not sell more copies of the perk, it just deletes the tension
   everyone came for. The product being sold is fear. Selling relief from fear destroys the product.
2. **Difficulty is the pacing.** A paid escape, a paid stun, a paid extra minute or a paid detection
   reduction all shorten the loop that generates the currency, the stats and the reason to queue again.
   The meta loop is the retention, and the match's difficulty is what makes the meta loop pay.

So the line is drawn at effect on the round, not at "is it fair". Convenience that operates **between**
matches is sellable. Anything that operates **inside** the house is not.

## What is sold

| Kind | Examples | Why it is on this side of the line |
|---|---|---|
| Character cosmetics | Premium outfits, masks, backpacks, hats | Visible to teammates in the lobby and the house; changes nothing Joe perceives |
| Cosmetic effects | Escape trails, revive auras, footstep effects, lobby emotes | Triggered on events that already happened |
| Currency packs | Direct purchases of earned currency | Skips grind toward content that is *also* reachable by playing. Everything the earned shop sells stays buyable with earned currency, forever |
| Currency multiplier | A permanent multiplier on end-of-match payouts | Accelerates the meta loop only. It does not touch a single in-house number |
| Class XP multiplier | A permanent multiplier on class XP | Same. Class levels are capped and cap at a modest efficiency gain, so this buys time, not power |
| Starter pack | A one-off currency + cosmetic bundle at a discount | New-player conversion; no unique mechanical content |
| VIP | Chat tag, lobby emote set, a cosmetic set, a small currency multiplier | A bundle of everything already on this list |

## What is explicitly not sold

| Never sold | Why |
|---|---|
| Any reduction to Joe's detection, hearing, FOV, speed or aggression | Directly makes Joe easier to evade. This is the whole prohibition |
| Extra stun, distract or sabotage charges | Converts Robux into control over the antagonist |
| Extra round time, extra revives, extra lives, a second chance after being caught | Buys the loss condition away |
| Starting materials, a starting crafted item, a free craft, faster crafting | Crafting scarcity is the exploration pressure |
| Exclusive classes, or class levels | Every class is earnable with currency. A Robux-only class is a mandatory pick the moment it is good, and a dead SKU the moment it is not |
| A paid boost that is stronger inside a match than outside it | The line is where the effect lands, not what it is called |
| Priority matchmaking, queue skipping, private-house access ahead of others | Splits a small player base and pays to take a slot from someone else |
| Any random-outcome purchase | See *Policy*, below |

Two clarifications the shop UI must honour:

- **Currency packs are not an exception.** They buy progress toward content that cannot itself be
  pay-to-win, because the earned shop only holds classes (capped by the power-ceiling rule in
  [PROGRESSION.md](PROGRESSION.md)) and cosmetics. A currency pack can never produce an in-match
  advantage the earned economy does not already produce.
- **Multipliers apply at payout, not at earn.** `RewardService` computes the honest round payout, then
  applies boosts once at banking. This keeps the boost out of every in-match code path, which is what
  makes the rule auditable rather than aspirational.

## Two shops, one catalogue

The lobby has **one** Shop panel. Premium and earned items sit in the same categories, sorted together,
each row showing the currency it is actually priced in. There is no separate "Robux store" tab hiding
the good items.

| | Earned shop | Premium shop |
|---|---|---|
| Currency | `Currency` | Robux |
| Sells | Classes, the base cosmetic and effect sets | Premium cosmetic and effect sets, currency packs, multipliers, VIP |
| Overlap | — | Currency packs buy the earned shop's currency |
| Exclusivity | Nothing here is Robux-only | Premium cosmetics are Robux-only; **no class ever is** |

The relationship is deliberately one-directional: Robux buys currency, currency never buys Robux
products, and no item requires both. A player who never spends reaches every class and every base
cosmetic; a player who spends gets there sooner and looks different doing it.

## Where things live

| What | File |
|---|---|
| Dev product ids (single source) | `src/ReplicatedStorage/Shared/Config/DevProducts.luau` |
| Gamepasses, currency packs, starter pack | `src/ReplicatedStorage/Shared/Config/PremiumShopConfig.luau` |
| Boost tiers (currency, class XP) | `src/ReplicatedStorage/Shared/Config/BoostConfig.luau` |
| Shop categories and layout | `src/ReplicatedStorage/Shared/Config/Shop.luau` |
| Prompting, ownership, receipts | `Server/Services/MonetizationService.luau` |
| Boost grants | `Server/Services/BoostService.luau` |

Every id is `0` until the products and passes are created under this universe.

## Rules

- **An id of `0` means not configured.** The prompt shows "Coming soon" and receipts ignore it.
  `GameConfig.Monetization.FakePurchases` grants it in Studio. Shipping with placeholders is safe.
- Paste each id in **one** place (`DevProducts`). Other configs reference it and never copy it.
- `ProcessReceipt` must return `NotProcessedYet` if a grant fails, and must be idempotent.
- Every product id maps to exactly one grant. A shared id is granted to whichever entry `pairs()` reaches
  last, which is a bug waiting to happen.
- The client shows the Marketplace price. Set real prices on the Creator Dashboard; the config price is a
  target only.
- A currency grant from a receipt goes through `CurrencyService` like any other, with source `"Robux"`,
  so it lands in `TotalCurrency` and the Currency Earned leaderboard alongside earned currency.

## Gamepass candidates

| Key | Target R$ | Effect |
|---|---|---|
| `VIP` | 499 | Chat tag, VIP cosmetic set, lobby emote set, permanent currency multiplier at the lowest boost tier |
| `CurrencyBoost` | 399 | Permanent multiplier on end-of-match currency payout |
| `XpBoost` | 349 | Permanent multiplier on class XP |
| `CosmeticBundleShadow` | 299 | A themed outfit + matching escape trail |
| `CosmeticBundleStatic` | 299 | A second themed outfit + effect set |
| `EmotePack` | 149 | Lobby emotes only |

Multiplier magnitudes and tier ordering live in `BoostConfig.luau`; ordering must stay ascending, and the
numbers get rows in [BALANCE.md](BALANCE.md).

## Dev product candidates

| Key | Target R$ | Grants |
|---|---|---|
| `CurrencySmall` | 79 | Small currency pack |
| `CurrencyMedium` | 199 | Medium pack, better rate than small |
| `CurrencyLarge` | 449 | Large pack, better rate than medium |
| `CurrencyHuge` | 999 | Largest pack, best rate |
| `StarterPack` | 129 | One-off: a currency grant plus one cosmetic, purchasable once, offered in the first sessions |

Pack rates must climb monotonically — a larger pack always gives strictly more currency per Robux, or the
tiering is a trap rather than a discount.

## Policy compliance — randomness

**The game ships no random-outcome purchases.** No crates, no loot boxes, no spin wheels, no mystery
boxes, no gacha, no random cosmetic rolls, whether bought with Robux or with earned currency.

Roblox's paid random-item policy requires, among other things, that odds be disclosed to the player
before purchase, that the mechanic not target players under the platform's age thresholds, and that
regional rules be honoured. Rather than build that disclosure surface and carry the regional and
age-gating risk for a cosmetic shop, this project takes the simpler position: **everything has a stated
price and a known outcome**. The player sees exactly what they get before they spend.

This applies to earned currency too. Nothing in the earned shop is a roll. If a "mystery" cosmetic is
ever wanted as a design flourish, it must be a *known* item presented with a reveal animation, not an
unknown one resolved at purchase.

Also required:

- Anything described as limited-time must actually be limited-time, and the deadline must be shown.
- Any discount must be against a price that was genuinely charged.

## Release checklist

- [ ] Every product and pass is created under **this universe** (not a personal account or an old universe).
- [ ] No id is `0` for anything visible in the store.
- [ ] Dashboard prices match the targets above.
- [ ] Dashboard names are clean (no stray whitespace or placeholder names).
- [ ] Every product has been test-purchased in Studio and the grant confirmed.
- [ ] No sellable item touches an in-match value. Grep every boost effect key against the Joe, crafting
      and round configs and confirm no overlap.
- [ ] Every class in the shop is purchasable with earned currency.
- [ ] No purchase anywhere has a random outcome.

## Verifying ids

`GetProductInfo` resolves ids from **any** universe and caches aggressively, so it cannot prove that a
product belongs to this universe. Dump the real list instead (Edit mode works):

```lua
local pages = game:GetService("MarketplaceService"):GetDeveloperProductsAsync()
while true do
	for _, p in ipairs(pages:GetCurrentPage()) do
		print(p.ProductId, p.Name, p.PriceInRobux)
	end
	if pages.IsFinished then break end
	pages:AdvanceToNextPageAsync()
end
```
