---What the Navmesh tab works on: the navmesh of one loaded project. It lives in the project's root
---group (see `navmeshData`), so it is saved, loaded and unloaded with everything else in it.

local config = require("modules/utils/core/config")
local saveState = require("modules/utils/project/saveState")
local navmeshData = require("modules/utils/navmesh/navmeshData")
local navmeshDocument = {}

-- Navmesh files from before projects carried it.
local FOLDER = "data/navmesh/"
-- The game's tiles are kept in that folder too, under this.
local TILE_PREFIX = "tile_"

---@class navmeshShape
---@field kind string "floor" or "cut".
---@field surface integer Navmesh area id of a floor: 3 regular, 4 road, 5 pavement, 15 stairs, 1 terrain, 2 crouchable, 16 drones.
---@field shrink boolean Pull a floor's outline in by the width of a person.
---@field repaint boolean? A floor also gives its surface to floor already there.
---@field points table[] Corners in order, each { x, y, z } where it was clicked.
---@field gameTile boolean? A cut-out that also cuts the game's own navmesh where it overlaps it.
---@field name string? What the user called it.
---@field off boolean? Left out of what is built and exported.
---@field group integer? Id of the group it is listed in, none at the top.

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
---@field group integer? Id of the group it is listed in, none at the top.

---@class navmeshGroup
---@field id integer
---@field name string
---@field parent integer? Id of the group it is in, none at the top.
---@field closed boolean? Its rows are folded away.

---The project being worked on: the root group of its tree, nil when none is loaded.
---@type positionableGroup?
navmeshDocument.root = nil
---@type navmeshShape[]
navmeshDocument.shapes = {}
---@type navmeshLinkData[]
navmeshDocument.links = {}
---What the list is sorted into, for the user's own order: it changes nothing that is built.
---@type navmeshGroup[]
navmeshDocument.groups = {}
---Suggestions the user turned down, each { kind, x, y, z }.
---@type table[]
navmeshDocument.rejected = {}
---Counts every change, so readers can tell the document changed without comparing it.
navmeshDocument.revision = 0
---Counts every change, those that build nothing included.
navmeshDocument.changes = 0
---Counts the times it became another project's, or was replaced under the editor.
navmeshDocument.opened = 0

-- The table the lists above are in, and whether the project has it yet: one with nothing in it has none.
local data, stored = nil, false
-- How often the project's navmesh was moved, when it was last looked at.
local moves = 0
-- What was loaded when it was last looked at.
local loaded = ""

---The projects loaded.
---@return positionableGroup[]
function navmeshDocument.projects()
    local list = {}
    local spawnedUI = saveState.spawnedUI
    for _, child in ipairs(spawnedUI and spawnedUI.root and spawnedUI.root.childs or {}) do
        if saveState.isSavableRootGroup(child) then list[#list + 1] = child end
    end
    return list
end

local function bind(root)
    navmeshDocument.root = root
    data = root and root.navmesh or {}
    stored = root ~= nil and root.navmesh ~= nil
    moves = root and root.navmeshMoves or 0
    for _, field in ipairs({ "shapes", "links", "groups", "rejected" }) do
        if type(data[field]) ~= "table" then data[field] = {} end
        navmeshDocument[field] = data[field]
    end
    navmeshDocument.revision = navmeshDocument.revision + 1
    navmeshDocument.opened = navmeshDocument.opened + 1
end

---Works on another project's navmesh.
---@param root positionableGroup?
function navmeshDocument.select(root)
    if root ~= navmeshDocument.root then bind(root) end
end

---Called every frame: follows the projects as they are loaded, unloaded, moved and undone.
function navmeshDocument.sync()
    local projects = navmeshDocument.projects()
    local present, known = false, {}
    for _, root in ipairs(projects) do
        present = present or root == navmeshDocument.root
        if root.navmesh and root.visible ~= false then
            known[#known + 1] = tostring(root.id) .. tostring(root.navmesh) .. (root.navmeshMoves or 0)
        end
    end

    if not present then
        local first = projects[1]
        for _, root in ipairs(projects) do
            if root.navmesh then
                first = root
                break
            end
        end
        if first or navmeshDocument.root then bind(first) end
    elseif (stored and navmeshDocument.root.navmesh ~= data) or (not stored and navmeshDocument.root.navmesh ~= nil)
        or (navmeshDocument.root.navmeshMoves or 0) ~= moves then
        bind(navmeshDocument.root)
    end

    local now = table.concat(known, "|")
    if now ~= loaded then
        loaded = now
        navmeshDocument.revision = navmeshDocument.revision + 1
    end
end

---Everything that is loaded and not hidden, as one navmesh to build.
---@return { shapes: navmeshShape[], links: navmeshLinkData[] }
function navmeshDocument.live()
    local all = { shapes = {}, links = {} }
    local function add(from)
        for _, shape in ipairs(from.shapes or {}) do all.shapes[#all.shapes + 1] = shape end
        for _, link in ipairs(from.links or {}) do all.links[#all.links + 1] = link end
    end

    local here = navmeshDocument.root
    if here and here.visible ~= false then add(navmeshDocument) end
    for _, root in ipairs(navmeshDocument.projects()) do
        if root ~= here and root.navmesh and root.visible ~= false then add(root.navmesh) end
    end
    return all
end

---Writes the lists into the project, which then has something to save.
local function store()
    local root = navmeshDocument.root
    if not root then return end

    data.shapes, data.links, data.groups, data.rejected = navmeshDocument.shapes, navmeshDocument.links, navmeshDocument.groups, navmeshDocument.rejected
    stored = #data.shapes + #data.links + #data.groups + #data.rejected > 0
    root.navmesh = stored and data or nil
    saveState.markDirty(root)
end

---Marks the navmesh changed: it is built again.
function navmeshDocument.touch()
    navmeshDocument.revision = navmeshDocument.revision + 1
    navmeshDocument.note()
end

---Marks a change that builds nothing, such as a name.
function navmeshDocument.note()
    navmeshDocument.changes = navmeshDocument.changes + 1
    store()
end

---Marks a change that is no step of its own to undo, such as a group folded away.
function navmeshDocument.keep()
    store()
end

---Names of the navmesh files from before projects carried their navmesh.
---@return string[]
function navmeshDocument.files()
    local names = {}
    for _, file in pairs(dir(FOLDER)) do
        local name = type(file.name) == "string" and file.name:match("^(.+)%.json$")
        if name and name:sub(1, #TILE_PREFIX) ~= TILE_PREFIX then names[#names + 1] = name end
    end
    table.sort(names)
    return names
end

---Adds one of those files to the project. The file stays.
---@param name string
function navmeshDocument.addFile(name)
    local root = navmeshDocument.root
    local from = config.loadFile(FOLDER .. name .. ".json")
    if not root or type(from) ~= "table" then return end

    store()
    navmeshData.merge(root, from)
    data, stored = root.navmesh, true
    moves = root.navmeshMoves or 0
    navmeshDocument.shapes, navmeshDocument.links = data.shapes, data.links
    navmeshDocument.groups, navmeshDocument.rejected = data.groups, data.rejected
    navmeshDocument.touch()
end

---@class navmeshItem
---@field object table The shape, or the link: the first one, of links placed together.
---@field parts table[] Everything it is made of.
---@field kind string "floor", "cut", "ladder", "climb", "vault", "door" or "link".
---@field index integer Its place in the file's list of shapes or of links.
---@field number integer Its place among the items of its kind.

-- The order kinds are listed in.
local KIND_ORDER = { floor = 1, cut = 2, door = 3, ladder = 4, climb = 5, vault = 6, link = 7 }

---Everything in the file as the user thinks of it, sorted by kind: the links of one ladder are one
---thing.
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

    table.sort(items, function(a, b)
        if a.kind ~= b.kind then return KIND_ORDER[a.kind] < KIND_ORDER[b.kind] end
        return a.index < b.index
    end)
    for index, item in ipairs(items) do
        local before = items[index - 1]
        item.number = before and before.kind == item.kind and before.number + 1 or 1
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

---@param id integer?
---@return navmeshGroup?
function navmeshDocument.group(id)
    for _, group in ipairs(navmeshDocument.groups) do
        if group.id == id then return group end
    end
    return nil
end

---Adds a group. The caller marks the document changed.
---@param name string
---@param parent integer? The group it goes in.
---@return navmeshGroup
function navmeshDocument.addGroup(name, parent)
    local id = 1
    for _, group in ipairs(navmeshDocument.groups) do id = math.max(id, group.id + 1) end
    local group = { id = id, name = name, parent = parent }
    table.insert(navmeshDocument.groups, group)
    return group
end

---Whether a group is another or somewhere inside it.
---@param id integer?
---@param outer integer
---@return boolean
function navmeshDocument.isWithin(id, outer)
    local group = navmeshDocument.group(id)
    for _ = 0, #navmeshDocument.groups do
        if not group then return false end
        if group.id == outer then return true end
        group = navmeshDocument.group(group.parent)
    end
    return false
end

---The items in a group and in the groups inside it.
---@param id integer
---@return navmeshItem[]
function navmeshDocument.itemsIn(id)
    local items = {}
    for _, item in ipairs(navmeshDocument.items()) do
        if navmeshDocument.isWithin(item.object.group, id) then items[#items + 1] = item end
    end
    return items
end

---Puts items in a group, or at the top. The caller marks the document changed.
---@param items navmeshItem[]
---@param id integer?
function navmeshDocument.setGroup(items, id)
    for _, item in ipairs(items) do
        for _, part in ipairs(item.parts) do part.group = id end
    end
end

---Removes a group, and the groups inside it. What was in them goes where the group was. The caller
---marks the document changed.
---@param group navmeshGroup
function navmeshDocument.removeGroup(group)
    navmeshDocument.setGroup(navmeshDocument.itemsIn(group.id), group.parent)
    local kept = {}
    for _, other in ipairs(navmeshDocument.groups) do
        if not navmeshDocument.isWithin(other.id, group.id) then kept[#kept + 1] = other end
    end
    navmeshDocument.groups = kept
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
