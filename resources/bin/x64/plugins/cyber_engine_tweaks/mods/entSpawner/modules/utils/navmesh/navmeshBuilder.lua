---Hands the project's navmesh areas and links to the WorldBuilderNavmesh plugin, which turns them
---into tiles, puts those in the running game's navmesh and keeps them for the next export.

local navmeshBuilder = {}

---@class navmeshBuildResult
---@field ok boolean Every tile went into the live navmesh.
---@field summary string
---@field issues string[] One line per area or link that was left out or changed.

---The outcome of the last build, nil before the first.
---@type navmeshBuildResult?
navmeshBuilder.last = nil

---Whether the plugin is there to build with.
---@return boolean
function navmeshBuilder.available()
    local ok, text = pcall(function() return Game.WBNavStatus() end)
    return ok and type(text) == "string"
end

---Builds tiles from a project's areas and links and swaps them into the live navmesh in place of
---the last build's.
---@param source navmeshSourceData
---@param projectName string Part of every link's id, so two projects' links never share one.
---@return navmeshBuildResult
function navmeshBuilder.build(source, projectName)
    -- The plugin reads areas as one flat list: for each, its corner count, cut-out, surface area
    -- id and shrink edges, then x, y, z for each corner. Links are nine numbers each.
    local areas, areaNames, links, linkNames = {}, {}, {}, {}

    for _, entry in ipairs(source.areas) do
        table.insert(areas, #entry.corners)
        table.insert(areas, entry.cutOut and 1 or 0)
        table.insert(areas, entry.areaId)
        table.insert(areas, entry.shrinkEdges and 1 or 0)
        for _, corner in ipairs(entry.corners) do
            table.insert(areas, corner.x)
            table.insert(areas, corner.y)
            table.insert(areas, corner.z)
        end
        table.insert(areaNames, entry.name)
    end

    for _, entry in ipairs(source.links) do
        for _, value in ipairs({ entry.from.x, entry.from.y, entry.from.z, entry.to.x, entry.to.y, entry.to.z,
            entry.twoWay and 1 or 0, entry.radius, entry.areaId }) do
            table.insert(links, value)
        end
        table.insert(linkNames, entry.name)
    end

    local lines = Game.WBNavBuild(areas, areaNames, links, linkNames, projectName or "")
    local result = { ok = false, summary = lines[1] or "The plugin gave no answer.", issues = {} }
    result.ok = result.summary:sub(1, 2) == "ok"

    for index = 2, #lines do
        table.insert(result.issues, lines[index])
    end
    for _, issue in ipairs(source.issues) do
        table.insert(result.issues, issue)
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
