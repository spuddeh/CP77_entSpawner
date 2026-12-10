---Hands a navmesh document's floors, cut-outs and links to the WorldBuilderNavmesh plugin, which turns them
---into tiles, puts those in the running game's navmesh and keeps them for the next export.

local navmeshBuilder = {}

---@class navmeshBuildResult
---@field ok boolean Every tile went into the live navmesh.
---@field summary string
---@field issues string[] One line per shape or link that was left out or changed.

---The outcome of the last build, nil before the first.
---@type navmeshBuildResult?
navmeshBuilder.last = nil

---Whether the plugin is there to build with.
---@return boolean
function navmeshBuilder.available()
    local ok, text = pcall(function() return Game.WBNavStatus() end)
    return ok and type(text) == "string"
end

---Builds tiles from a navmesh document and swaps them into the live navmesh in place of the last
---build's.
---@param document table The navmeshDocument module, or anything with its `name`, `shapes` and `links`.
---@return navmeshBuildResult
function navmeshBuilder.build(document)
    -- The plugin reads shapes as one flat list: for each, its corner count, cut-out, surface area
    -- id and shrink edges, then x, y, z for each corner. Links are nine numbers each.
    local areas, areaNames, links, linkNames = {}, {}, {}, {}
    local skipped = {}

    for index, shape in ipairs(document.shapes) do
        local name = string.format("%s %d", shape.kind == "cut" and "Cut-out" or "Floor", index)
        if #shape.points < 3 then
            table.insert(skipped, name .. " has fewer than three corners and was left out.")
        else
            table.insert(areas, #shape.points)
            table.insert(areas, shape.kind == "cut" and 1 or 0)
            table.insert(areas, shape.surface or 3)
            table.insert(areas, shape.shrink and 1 or 0)
            for _, point in ipairs(shape.points) do
                table.insert(areas, point.x)
                table.insert(areas, point.y)
                table.insert(areas, point.z)
            end
            table.insert(areaNames, name)
        end
    end

    for index, link in ipairs(document.links) do
        for _, value in ipairs({ link.from.x, link.from.y, link.from.z, link.to.x, link.to.y, link.to.z,
            link.twoWay and 1 or 0, link.radius or 0.5, link.area or 3 }) do
            table.insert(links, value)
        end
        table.insert(linkNames, string.format("Link %d", index))
    end

    local lines = Game.WBNavBuild(areas, areaNames, links, linkNames, document.name or "")
    local result = { ok = false, summary = lines[1] or "The plugin gave no answer.", issues = skipped }
    result.ok = result.summary:sub(1, 2) == "ok"

    for index = 2, #lines do
        table.insert(result.issues, lines[index])
    end

    navmeshBuilder.last = result
    return result
end

---Takes the last build's tiles out of the live navmesh and forgets them.
function navmeshBuilder.clear()
    if navmeshBuilder.available() then
        Game.WBNavRemoveBuilt()
    end
    navmeshBuilder.last = nil
end

---The last build as an export carries it: each tile's bytes as base64. Nil when nothing is built.
---@return table? navmesh `{ tiles = { { agent = 0, bytes = "..." }, ... } }`
function navmeshBuilder.getExportData()
    if not navmeshBuilder.available() then return nil end

    local tiles = {}
    for _, bytes in ipairs(Game.WBNavBuiltTiles()) do
        table.insert(tiles, { agent = 0, bytes = bytes })
    end

    if #tiles == 0 then return nil end

    return { tiles = tiles }
end

return navmeshBuilder
