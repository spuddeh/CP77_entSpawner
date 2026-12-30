---All the navmesh in the Spawned tab, as the Navmesh tab works on it: the shapes and links of every
---`navmeshElement` that is visible. New ones become elements, in the group that is the spawn target.

local config = require("modules/utils/core/config")
local saveState = require("modules/utils/project/saveState")
local history = require("modules/utils/project/history")
local sessionSnapshot = require("modules/utils/pipeline/sessionSnapshot")
local navmeshElement = require("modules/classes/editor/navmeshElement")

local navmeshDocument = {}

-- Suggestions of the scan that were turned down, for every project.
local REJECTED_FILE = "data/navmesh/rejected.json"
-- Seconds between looks at a tree that keeps changing, such as one being loaded.
local LOOK_SECONDS = 0.2

---@class navmeshShape
---@field kind string "floor" or "cut".
---@field surface integer Navmesh area id of a floor: 3 regular, 4 road, 5 pavement, 15 stairs, 1 terrain, 2 crouchable, 16 drones.
---@field shrink boolean Pull a floor's outline in by the width of a person.
---@field repaint boolean? A floor also gives its surface to floor already there.
---@field onlyChange boolean? With `repaint`: it adds no floor, and only gives its surface to floor already there.
---@field points table[] Corners in order, each { x, y, z } where it was clicked.
---@field gameTile boolean? A cut-out that also cuts the game's own navmesh where it overlaps it.
---@field under boolean? A cut-out that only cuts the game's own navmesh, before any floor goes in, so drawn floor in it stays.
---@field boxes navmeshBox[]? Collision to place with a new shape. It is taken off the shape when its element is made.
---@field together table? New shapes with the same one go in one group, called its `name`. It is taken off as well.

---@class navmeshBox
---@field position table { x, y, z }
---@field pitch number
---@field yaw number
---@field roll number?
---@field extents table Half its size: { x, y, z }.
---@field stairs boolean

---@class navmeshLinkData
---@field from table { x, y, z }
---@field to table { x, y, z }
---@field twoWay boolean
---@field radius number
---@field area integer Navmesh area id of the link: 3 join, 10 door, 11 ladder, 12 jump, 14 elevator.
---@field id string? The link's 64-bit id in decimal. A door switches its link on and off by this number; without one the link gets an id from where it is and is always on.
---@field door boolean? Placed by the Door tool.
---@field removed boolean? One of the game's own links, by its `id`, to take out.
---@field tags string[]? The link's tags, as the game writes them beside the tile: who may not take it and what it is.
---@field smartObject string? The animation an NPC plays on the link: a file name under base\gameplay\smart_objects, without its extension.
---@field linkType string? The game's name for the kind of link, such as "Ladder".
---@field trajectory table? Where the animation starts and ends in the node's own space: { sx, sy, sz, ex, ey, ez }.
---@field node table? The place and facing the animation is played from: { x, y, z, yaw }.
---@field polyFlags integer? Flags of the link's stand-in polygon when they differ from its area's usual ones.
---@field prefab string? The tool that placed it: "climb" or "vault".
---@field pair integer? Links placed together, such as a ladder's way up and way down, share this number.
---@field together table? A new link goes in the group of the new shapes with the same one. It is taken off when its element is made.
---@field gameTile boolean? The link goes into the game's own navmesh tile, as the game's links do, not into a tile built from drawn floor.

---@type navmeshShape[]
navmeshDocument.shapes = {}
---@type navmeshLinkData[]
navmeshDocument.links = {}
---The elements, hidden ones included.
---@type navmeshElement[]
navmeshDocument.elements = {}
---Suggestions the user turned down, each { kind, x, y, z }.
---@type table[]
navmeshDocument.rejected = {}
---Counts every change, so readers can tell that something changed without comparing it.
navmeshDocument.revision = 0

-- The element each shape and link is in.
local owners = setmetatable({}, { __mode = "k" })
-- Shapes and links that are not in an element yet.
local fresh = {}
-- The tree and the elements as they were last looked at.
local treeEpoch, looked, lastLook, rejectedRead = -1, "", 0, false

---The element a shape or link is in, nil when it has none yet.
---@return navmeshElement?
function navmeshDocument.elementOf(object)
    return owners[object]
end

---Whether an element is there to be seen and built.
local function isShown(element)
    return element.visible and not element.hiddenByParent
end

---Makes an element.
---@param navmesh { shape: navmeshShape?, links: navmeshLinkData[]? }
---@param name string? What its kind is called when nil.
---@param parent element
---@param index integer? Its place in the parent.
---@return navmeshElement
function navmeshDocument.make(navmesh, name, parent, index)
    local element = navmeshElement:new(saveState.spawnedUI)
    element:setNavmesh(navmesh)
    if not name then
        local kind, count = element:look(), 1
        for _, other in ipairs(navmeshDocument.elements) do
            if other:look() == kind then count = count + 1 end
        end
        name = navmeshElement.kinds[kind].name .. " " .. count
        for _, other in ipairs(parent.childs) do
            if other.name == name then count = count + 1 name = navmeshElement.kinds[kind].name .. " " .. count end
        end
    end
    element.name = name
    element:setParent(parent, index)
    navmeshDocument.elements[#navmeshDocument.elements + 1] = element
    return element
end

---A Collision Shape box as an element.
---@param box navmeshBox
---@param name string
---@param parent element
---@return element
local function makeBox(box, name, parent)
    local collider = require("modules/classes/spawn/collision/collider"):new()
    collider:loadSpawnData({ shape = 0, extents = box.extents, stairs = box.stairs }, Vector4.new(box.position.x, box.position.y, box.position.z, 0),
        EulerAngles.new(box.roll or 0, box.pitch, box.yaw))

    local element = require("modules/classes/editor/spawnableElement"):new(saveState.spawnedUI)
    element:load({ name = name, spawnable = collider:save(), modulePath = "modules/classes/editor/spawnableElement" })
    element:setParent(parent)
    return element
end

---Makes the element of a shape, in a group with its collision when it has some.
---@param groups table<table, element> The groups made so far, by `navmeshShape.together`.
---@return navmeshElement element
---@return element? top What was added to the parent, nil when it went into a group that was there.
local function makeShape(shape, parent, groups)
    local name, boxes, together = shape.name, shape.boxes or {}, shape.together
    shape.name, shape.boxes, shape.together = nil, nil, nil
    if #boxes == 0 and not together then
        local element = navmeshDocument.make({ shape = shape }, name, parent)
        return element, element
    end

    local group, top = together and groups[together], nil
    if not group then
        group = require("modules/classes/editor/positionableGroup"):new(saveState.spawnedUI)
        group:setParent(parent)
        top = group
        if together then groups[together], group.name = group, together.name end
    end
    local element = navmeshDocument.make({ shape = shape }, name, group)
    if not together then group.name = element.name .. " with collision" end
    for index, box in ipairs(boxes) do
        makeBox(box, element.name .. " collision" .. (#boxes > 1 and " " .. index or ""), group)
    end
    return element, top
end

---Selects elements, and nothing else.
---@param elements element[]
function navmeshDocument.selectElements(elements)
    local spawnedUI = saveState.spawnedUI
    spawnedUI.ensureCache()
    spawnedUI.unselectAll()
    for _, element in ipairs(elements) do
        element:setSelected(true)
        element:expandAllParents()
    end
    if #elements > 0 then spawnedUI.scrollToSelected = true end
    spawnedUI.ensureCache()
end

---Puts what is new into elements, as one step to undo.
local function flush()
    if #fresh == 0 then return end
    local list = fresh
    fresh = {}

    sessionSnapshot.consume("drew navmesh")
    local parent = saveState.spawnedUI.spawner.baseUI.spawnUI.getSpawnTargetParent()
    local made, tops, byPair, groups = {}, {}, {}, {}
    for _, object in ipairs(list) do
        if object.points then
            local element, top = makeShape(object, parent, groups)
            made[#made + 1], tops[#tops + 1] = element, top
        else
            local links = object.pair and byPair[object.pair]
            if links then
                links[#links + 1] = object
            else
                links = { object }
                if object.pair then byPair[object.pair] = links end
                made[#made + 1] = links
            end
        end
    end
    -- Links are made into elements once those that go together are.
    for index, links in ipairs(made) do
        if not links.isNavmesh then
            local group = links[1].together and groups[links[1].together]
            for _, link in ipairs(links) do link.together = nil end
            made[index] = navmeshDocument.make({ links = links }, nil, group or parent)
            if not group then tops[#tops + 1] = made[index] end
        end
    end

    history.addAction(history.getInsert(tops))
    navmeshDocument.selectElements(made)
end

---Called every frame: follows the Spawned tab's tree.
function navmeshDocument.sync()
    local spawnedUI = saveState.spawnedUI
    if not spawnedUI or not spawnedUI.spawner then return end

    if not rejectedRead then
        rejectedRead = true
        local list = config.fileExists(REJECTED_FILE) and config.loadFile(REJECTED_FILE) or nil
        navmeshDocument.rejected = type(list) == "table" and list or {}
    end

    flush()

    local now = os.clock()
    if spawnedUI.cacheDirty and now - lastLook >= LOOK_SECONDS then
        lastLook = now
        spawnedUI.ensureCache()
    end
    if spawnedUI.cacheEpoch ~= treeEpoch then
        treeEpoch = spawnedUI.cacheEpoch
        navmeshDocument.elements = {}
        for _, entry in ipairs(spawnedUI.paths) do
            if entry.ref.isNavmesh then table.insert(navmeshDocument.elements, entry.ref) end
        end
    end

    local parts = {}
    for _, element in ipairs(navmeshDocument.elements) do
        if element.parent and isShown(element) then parts[#parts + 1] = element.id .. ":" .. element.revision end
    end
    local seen = table.concat(parts, "|")
    if seen == looked then return end
    looked = seen

    navmeshDocument.shapes, navmeshDocument.links = {}, {}
    for _, element in ipairs(navmeshDocument.elements) do
        if element.parent then
            if element.shape then owners[element.shape] = element end
            for _, link in ipairs(element.links or {}) do owners[link] = element end
            if isShown(element) then
                if element.shape then table.insert(navmeshDocument.shapes, element.shape) end
                for _, link in ipairs(element.links or {}) do table.insert(navmeshDocument.links, link) end
            end
        end
    end
    navmeshDocument.revision = navmeshDocument.revision + 1
end

---What is built, with what each shape is called.
---@return { shapes: navmeshShape[], links: navmeshLinkData[], names: table<table, string> }
function navmeshDocument.live()
    local names = {}
    for _, list in ipairs({ navmeshDocument.shapes, navmeshDocument.links }) do
        for _, object in ipairs(list) do names[object] = owners[object] and owners[object].name or nil end
    end
    return { shapes = navmeshDocument.shapes, links = navmeshDocument.links, names = names }
end

---@class navmeshItem
---@field element navmeshElement
---@field object table The shape, or the first link.
---@field parts table[] The shape, or every link.
---@field kind string One of `navmeshElement.kinds`.

---Every element that is shown.
---@return navmeshItem[]
function navmeshDocument.items()
    local items = {}
    for _, element in ipairs(navmeshDocument.elements) do
        if element.parent and isShown(element) then
            local parts = element.shape and { element.shape } or element.links or {}
            if parts[1] then items[#items + 1] = { element = element, object = parts[1], parts = parts, kind = element:kind() } end
        end
    end
    return items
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

---Gives an element other links than it had, which were just added.
---@param element navmeshElement
---@param links navmeshLinkData[]
function navmeshDocument.replaceLinks(element, links)
    for _, link in ipairs(links) do
        for index = #fresh, 1, -1 do
            if fresh[index] == link then table.remove(fresh, index) end
        end
        owners[link] = element
    end
    element:setNavmesh({ links = links })
end

---@param kind string "floor" or "cut".
---@param points table[]
---@param surface integer
---@param shrink boolean
---@return integer index
function navmeshDocument.addShape(kind, points, surface, shrink)
    local shape = { kind = kind, surface = surface, shrink = shrink, points = points }
    table.insert(navmeshDocument.shapes, shape)
    table.insert(fresh, shape)
    return #navmeshDocument.shapes
end

---@param from table { x, y, z }
---@param to table { x, y, z }
---@param twoWay boolean
---@param area integer
---@param gameTile boolean? Put it in the game's own tile.
---@return integer index
function navmeshDocument.addLink(from, to, twoWay, area, gameTile)
    local link = { from = from, to = to, twoWay = twoWay, radius = 1, area = area, gameTile = gameTile == true }
    table.insert(navmeshDocument.links, link)
    table.insert(fresh, link)
    return #navmeshDocument.links
end

---A number no ladder, climb or vault has yet. It ties the links of one together.
function navmeshDocument.nextPair()
    local pair = 1
    for _, link in ipairs(navmeshDocument.links) do pair = math.max(pair, (link.pair or 0) + 1) end
    return pair
end

---Keeps a suggestion from being made again.
---@param entry table { kind, x, y, z }
function navmeshDocument.reject(entry)
    table.insert(navmeshDocument.rejected, entry)
    config.saveFile(REJECTED_FILE, navmeshDocument.rejected)
end

---Lets every suggestion be made again.
function navmeshDocument.forgetRejected()
    navmeshDocument.rejected = {}
    config.saveFile(REJECTED_FILE, navmeshDocument.rejected)
end

return navmeshDocument
