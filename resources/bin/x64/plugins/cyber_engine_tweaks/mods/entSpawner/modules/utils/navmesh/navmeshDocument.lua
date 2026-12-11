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
---@field name string? What the user called it.
---@field off boolean? Left out of what is built and exported.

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
---@field name string? What the user called it.
---@field off boolean? Left out of what is built and exported.

---The open document.
navmeshDocument.name = "navmesh"
---@type navmeshShape[]
navmeshDocument.shapes = {}
---@type navmeshLinkData[]
navmeshDocument.links = {}
---Suggestions the user turned down, each { kind, x, y, z }.
---@type table[]
navmeshDocument.rejected = {}
---Counts every change, so readers can tell the document changed without comparing it.
navmeshDocument.revision = 0
---Counts every change, those that build nothing included.
navmeshDocument.changes = 0
---Counts the files opened.
navmeshDocument.opened = 0

local saveAt = nil

-- Seconds a change waits before it is written, so a drag is one write.
local SAVE_DELAY = 0.5

local function path(name)
    return FOLDER .. name .. ".json"
end

---Marks the document changed: readers rebuild, and it is saved shortly.
function navmeshDocument.touch()
    navmeshDocument.revision = navmeshDocument.revision + 1
    navmeshDocument.note()
end

---Marks a change that builds nothing, such as a name: it is only saved.
function navmeshDocument.note()
    navmeshDocument.changes = navmeshDocument.changes + 1
    saveAt = os.clock() + SAVE_DELAY
end

---Writes the document now.
function navmeshDocument.save()
    saveAt = nil
    config.saveFile(path(navmeshDocument.name), {
        version = 1,
        shapes = navmeshDocument.shapes,
        links = navmeshDocument.links,
        rejected = #navmeshDocument.rejected > 0 and navmeshDocument.rejected or nil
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
    navmeshDocument.rejected = {}

    if config.fileExists(path(name)) then
        local data = config.loadFile(path(name))
        navmeshDocument.shapes = type(data.shapes) == "table" and data.shapes or {}
        navmeshDocument.links = type(data.links) == "table" and data.links or {}
        navmeshDocument.rejected = type(data.rejected) == "table" and data.rejected or {}
    end

    navmeshDocument.revision = navmeshDocument.revision + 1
    navmeshDocument.opened = navmeshDocument.opened + 1
end

---@class navmeshItem
---@field object table The shape, or the link: the first one, of links placed together.
---@field parts table[] Everything it is made of.
---@field kind string "floor", "cut", "ladder", "climb", "vault", "door" or "link".
---@field index integer Its place in the file's list of shapes or of links.

---Everything in the file as the user thinks of it: the links of one ladder are one thing.
---@return navmeshItem[]
function navmeshDocument.items()
    local items, pairsSeen = {}, {}
    for index, shape in ipairs(navmeshDocument.shapes) do
        items[#items + 1] = { object = shape, parts = { shape }, kind = shape.kind == "cut" and "cut" or "floor", index = index }
    end
    for index, link in ipairs(navmeshDocument.links) do
        local known = link.pair and pairsSeen[link.pair]
        if known then
            known.parts[#known.parts + 1] = link
        else
            local kind = link.prefab or (link.linkType == "Ladder" and "ladder") or (link.door and "door") or "link"
            local item = { object = link, parts = { link }, kind = kind, index = index }
            items[#items + 1] = item
            if link.pair then pairsSeen[link.pair] = item end
        end
    end
    return items
end

---The item an object is or is part of, nil when it is not in the file.
---@return navmeshItem?
function navmeshDocument.itemOf(object)
    for _, item in ipairs(navmeshDocument.items()) do
        for _, part in ipairs(item.parts) do
            if part == object then return item end
        end
    end
    return nil
end

---Where a shape or link is: the list that holds it and its place there.
function navmeshDocument.find(part)
    for _, list in ipairs({ navmeshDocument.shapes, navmeshDocument.links }) do
        for index, entry in ipairs(list) do
            if entry == part then return list, index end
        end
    end
    return nil, nil
end

---Removes an item. The caller marks the document changed.
---@param item navmeshItem
function navmeshDocument.remove(item)
    for _, part in ipairs(item.parts) do
        local list, index = navmeshDocument.find(part)
        if list then table.remove(list, index) end
    end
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

---Keeps a suggestion from being made again.
---@param entry table { kind, x, y, z }
function navmeshDocument.reject(entry)
    table.insert(navmeshDocument.rejected, entry)
    navmeshDocument.note()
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
