--!strict
-- Lookups over the item catalogs. Empty until the new Items config exists; the fields stay
-- so existing callers keep resolving.

local Catalog = {}

Catalog.Attractions = {} :: { any }
Catalog.Decor = {} :: { any }
Catalog.Items = {} :: { any }

Catalog.AttractionById = {} :: { [string]: any }
-- id -> 1-based index, used as a deterministic plot slot.
Catalog.AttractionOrder = {} :: { [string]: number }
Catalog.DecorById = {} :: { [string]: any }
Catalog.ItemById = {} :: { [string]: any }

return Catalog
