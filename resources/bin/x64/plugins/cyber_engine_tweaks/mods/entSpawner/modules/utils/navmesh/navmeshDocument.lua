---The navmesh a modder has drawn: floors, cut-outs and links, as plain points in the world.
---It is its own file under `data/navmesh/`, not part of the element tree.

local config = require("modules/utils/core/config")

local navmeshDocument = {}

local FOLDER = "data/navmesh/"

---@class navmeshShape
---@field kind string "floor" or "cut".
---@field surface integer Navmesh area id of a floor: 3 regular, 4 road, 5 pavement, 15 stairs, 1 terrain.
---@field shrink boolean Pull a floor's outline in by the width of a person.
---@field points table[] Corners in order, each { x, y, z } where it was clicked.

---@class navmeshLinkData
---@field from table { x, y, z }
---@field to table { x, y, z }
---@field twoWay boolean
---@field radius number
---@field area integer Navmesh area id of the link: 3 join, 10 door, 11 ladder, 12 jump, 14 elevator.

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
---@return integer index
function navmeshDocument.addLink(from, to, twoWay, area)
    table.insert(navmeshDocument.links, { from = from, to = to, twoWay = twoWay, radius = 0.5, area = area })
    navmeshDocument.touch()
    return #navmeshDocument.links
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
