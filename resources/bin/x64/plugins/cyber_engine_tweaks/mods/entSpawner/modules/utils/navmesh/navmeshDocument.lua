---The navmesh a modder has drawn: floors, cut-outs and links, as plain points in the world.
---It is its own file under `data/navmesh/`, not part of the element tree.

local config = require("modules/utils/core/config")

local navmeshDocument = {}

local FOLDER = "data/navmesh/"

---@class navmeshShape
---@field kind string "floor" or "cut".
---@field surface integer Navmesh area id of a floor: 3 regular, 4 road, 5 pavement, 15 stairs, 1 terrain, 2 crouchable, 16 drones.
---@field shrink boolean Pull a floor's outline in by the width of a person.
---@field repaint boolean? A floor also gives its surface to floor already there.
---@field points table[] Corners in order, each { x, y, z } where it was clicked.
---@field gameTile boolean? A cut-out that also cuts the game's own navmesh where it overlaps it.
---@field batch integer? Set on shapes a suggestion added, the same number for all of one suggestion.

---@class navmeshLinkData
---@field from table { x, y, z }
---@field to table { x, y, z }
---@field twoWay boolean
---@field radius number
---@field area integer Navmesh area id of the link: 3 join, 10 door, 11 ladder, 12 jump, 14 elevator.
---@field id string? The link's 64-bit id in decimal. A door switches its link on and off by this number; without one the link gets an id from where it is and is always on.
---@field door boolean? Placed by the Door tool.
---@field tags string[]? The link's tags, as the game writes them beside the tile: who may not take it and what it is.
---@field smartObject string? The animation an NPC plays on the link: a file name under base\gameplay\smart_objects, without its extension.
---@field linkType string? The game's name for the kind of link, such as "Ladder".
---@field trajectory table? Where the animation starts and ends in the node's own space: { sx, sy, sz, ex, ey, ez }.
---@field node table? The place and facing the animation is played from: { x, y, z, yaw }.
---@field polyFlags integer? Flags of the link's stand-in polygon when they differ from its area's usual ones.
---@field prefab string? The tool that placed it: "climb" or "vault".
---@field pair integer? Links placed together, such as a ladder's way up and way down, share this number.
---@field gameTile boolean? The link goes into the game's own navmesh tile, as the game's links do, not into a tile built from drawn floor.

---The open document.
navmeshDocument.name = "navmesh"
---@type navmeshShape[]
navmeshDocument.shapes = {}
---@type navmeshLinkData[]
navmeshDocument.links = {}
---Counts every change, so readers can tell the document changed without comparing it.
navmeshDocument.revision = 0

local saveAt = nil

-- Seconds a change waits before it is written, so a drag is one write.
local SAVE_DELAY = 0.5

local function path(name)
    return FOLDER .. name .. ".json"
end

---Marks the document changed: readers rebuild, and it is saved shortly.
function navmeshDocument.touch()
    navmeshDocument.revision = navmeshDocument.revision + 1
    saveAt = os.clock() + SAVE_DELAY
end

---Writes the document now.
function navmeshDocument.save()
    saveAt = nil
    config.saveFile(path(navmeshDocument.name), {
        version = 1,
        shapes = navmeshDocument.shapes,
        links = navmeshDocument.links
    })
end

---Called every frame: writes a changed document once it has settled.
function navmeshDocument.tick()
    if saveAt and os.clock() >= saveAt then
        navmeshDocument.save()
    end
end

---Opens a document by name, empty when it has no file yet.
---@param name string
function navmeshDocument.open(name)
    if saveAt then
        navmeshDocument.save()
    end

    navmeshDocument.name = name
    navmeshDocument.shapes = {}
    navmeshDocument.links = {}

    if config.fileExists(path(name)) then
        local data = config.loadFile(path(name))
        navmeshDocument.shapes = type(data.shapes) == "table" and data.shapes or {}
        navmeshDocument.links = type(data.links) == "table" and data.links or {}
    end

    navmeshDocument.revision = navmeshDocument.revision + 1
end

---Names of the documents that have a file.
---@return string[]
function navmeshDocument.list()
    local names = {}

    for _, file in pairs(dir(FOLDER)) do
        local name = type(file.name) == "string" and file.name:match("^(.+)%.json$")
        if name then
            table.insert(names, name)
        end
    end

    table.sort(names)
    return names
end

---@param kind string "floor" or "cut".
---@param points table[]
---@param surface integer
---@param shrink boolean
---@return integer index
function navmeshDocument.addShape(kind, points, surface, shrink)
    table.insert(navmeshDocument.shapes, { kind = kind, surface = surface, shrink = shrink, points = points })
    navmeshDocument.touch()
    return #navmeshDocument.shapes
end

---@param from table { x, y, z }
---@param to table { x, y, z }
---@param twoWay boolean
---@param area integer
---@param gameTile boolean? Put it in the game's own tile.
---@return integer index
function navmeshDocument.addLink(from, to, twoWay, area, gameTile)
    table.insert(navmeshDocument.links, { from = from, to = to, twoWay = twoWay, radius = 1, area = area, gameTile = gameTile == true })
    navmeshDocument.touch()
    return #navmeshDocument.links
end

---Adds a set of proposed floors, cut-outs and links as one batch, so it can be removed as one.
---@param proposal { floors: table[], cuts: table[], links: table[] } Each floor and cut has `points`; each link `from`, `to`, `twoWay` and `area`.
function navmeshDocument.addBatch(proposal)
    local batch = 1
    for _, shape in ipairs(navmeshDocument.shapes) do batch = math.max(batch, (shape.batch or 0) + 1) end
    for _, link in ipairs(navmeshDocument.links) do batch = math.max(batch, (link.batch or 0) + 1) end

    -- The outlines are where a person's centre can go, so nothing is shrunk again.
    for _, floor in ipairs(proposal.floors) do
        table.insert(navmeshDocument.shapes, { kind = "floor", surface = 3, shrink = false, points = floor.points, batch = batch })
    end
    for _, cut in ipairs(proposal.cuts) do
        table.insert(navmeshDocument.shapes, { kind = "cut", surface = 3, shrink = false, points = cut.points, batch = batch })
    end
    for _, link in ipairs(proposal.links) do
        table.insert(navmeshDocument.links, { from = link.from, to = link.to, twoWay = link.twoWay, radius = link.radius or 0.5, area = link.area or 12, batch = batch })
    end

    navmeshDocument.touch()
end

---Removes the batch added last.
---@return boolean removed False when the file holds no batch.
function navmeshDocument.removeLastBatch()
    local last = 0
    for _, shape in ipairs(navmeshDocument.shapes) do last = math.max(last, shape.batch or 0) end
    for _, link in ipairs(navmeshDocument.links) do last = math.max(last, link.batch or 0) end
    if last == 0 then return false end

    for _, list in ipairs({ navmeshDocument.shapes, navmeshDocument.links }) do
        for index = #list, 1, -1 do
            if list[index].batch == last then table.remove(list, index) end
        end
    end

    navmeshDocument.touch()
    return true
end

---@param index integer
function navmeshDocument.removeShape(index)
    table.remove(navmeshDocument.shapes, index)
    navmeshDocument.touch()
end

---@param index integer
function navmeshDocument.removeLink(index)
    table.remove(navmeshDocument.links, index)
    navmeshDocument.touch()
end

return navmeshDocument
