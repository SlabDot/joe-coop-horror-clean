local Abbreviate = {}

local suffixes = {
    "", "K", "M", "B", "T", "Qa", "Qi", "Sx", "Sp", "Oc", "No", "Dc",
    "Ud", "Dd", "Td", "Qad", "Qid", "Sxd", "Spd", "Ocd", "Nod", "Vg"
}

function Abbreviate.Format(value: number): string
    if value < 1000 then
        return tostring(math.floor(value))
    end

    local index = math.floor(math.log10(math.abs(value)) / 3)
    index = math.clamp(index, 1, #suffixes - 1)

    local divisor = 10 ^ (index * 3)
    local shortened = value / divisor

    -- Show one decimal if it matters
    if shortened == math.floor(shortened) then
        return string.format("%d%s", shortened, suffixes[index + 1])
    else
        return string.format("%.1f%s", shortened, suffixes[index + 1])
    end
end

return Abbreviate
