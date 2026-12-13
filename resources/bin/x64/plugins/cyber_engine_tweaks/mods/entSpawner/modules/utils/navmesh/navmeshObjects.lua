---Makes what is selected in the Spawned tab something to walk on, or cuts it out of the navmesh.

local editor = require("modules/utils/editor/editor")
local document = require("modules/utils/navmesh/navmeshDocument")
local navmeshData = require("modules/utils/navmesh/navmeshData")
local polygon = require("modules/utils/navmesh/navmeshPolygon")
local solids = require("modules/utils/navmesh/navmeshSolids")
local pick = require("modules/utils/navmesh/navmeshPick")
local builder = require("modules/utils/navmesh/navmeshBuilder")
local settings = require("modules/utils/core/settings")

local navmeshObjects = {}

local MARKER = "area/outlineMarker"

-- What is being made while mesh files load: its kind, the elements and the outlines of areas.
local making = nil

local STAIRS, DRONES, REGULAR = 15, 16, 3
-- Seconds to wait for meshes to load, and the most floors and stairs that are made at once.
local LOAD_SECONDS, MOST = 6, 200

---What became of the last selection, for the Navmesh tab.
navmeshObjects.status = ""

---Called with the shapes made. The editor fills it in.
---@param shapes navmeshShape[]
function navmeshObjects.onMade(shapes) end

---The elements selected, those inside selected groups included, and the outlines that outline
---markers among them make.
---@return table[] elements
---@return table[] areas Each { name, points }.
local function selected()
    local elements, areas, seen = {}, {}, {}

    local function add(element)
        if seen[element.id] then return end
        seen[element.id] = true
        local points = {}
        for _, child in ipairs(element.childs or {}) do
            local spawnable = child.spawnable
            if spawnable and spawnable.modulePath == MARKER and spawnable.position then
                points[#points + 1] = { x = spawnable.position.x, y = spawnable.position.y, z = spawnable.position.z }
            end
        end
        if #points >= 3 then areas[#areas + 1] = { name = element.name, points = points } end
        for _, child in ipairs(element.childs or {}) do add(child) end

        local spawnable = element.spawnable
        if spawnable and spawnable.modulePath ~= MARKER and spawnable.position then elements[#elements + 1] = element end
    end

    for _, entry in ipairs(editor.spawnedUI.selectedPaths) do add(entry.ref) end
    return elements, areas
end

---How many elements are selected in the Spawned tab.
---@return integer
function navmeshObjects.count()
    return #editor.spawnedUI.selectedPaths
end

---Whether something is being made.
---@return boolean
function navmeshObjects.busy()
    return making ~= nil
end

---Makes floors and stairs where what is selected can be walked on, or cut-outs round it.
---@param kind string "floor" or "cut".
function navmeshObjects.make(kind)
    if making then return end
    local elements, areas = selected()
    making = { kind = kind, elements = elements, areas = areas }
    solids.askFor(elements)
    navmeshObjects.status = kind == "floor" and "Looking for places to walk..." or ""
end

---The meshes of some elements as the plugin takes them. Those of one build are read as one thing, so that its stairs meet
---its floors and its walls are in the way.
---@param elements table[]
---@return string[] paths
---@return number[] places
---@return table[] others The elements with no mesh that can be read.
local function meshesOf(elements)
    local paths, places, others = {}, {}, {}
    for _, element in ipairs(elements) do
        local parts = element.spawnable.modulePath ~= "collision/collider" and pick.partsOf(element.spawnable) or {}
        for _, part in ipairs(parts) do
            local place, scale = part.component:GetLocalToWorld(), part.scale
            paths[#paths + 1] = part.mesh
            local at = place:GetTranslation()
            for _, value in ipairs({ at.x, at.y, at.z }) do places[#places + 1] = value end
            for _, axis in ipairs({ { place:GetAxisX(), scale.x }, { place:GetAxisY(), scale.y }, { place:GetAxisZ(), scale.z } }) do
                for _, value in ipairs({ axis[1].x * axis[2], axis[1].y * axis[2], axis[1].z * axis[2] }) do places[#places + 1] = value end
            end
        end
        if #parts == 0 then others[#others + 1] = element end
    end
    return paths, places, others
end

---Reads the plugin's answer.
---@param values number[]
---@param origin number[] The place its numbers are from.
---@return table[] surfaces Each { stairs, area, points, holes, boxes }.
local function surfacesOf(values, origin)
    local at, surfaces = 1, {}
    local function number()
        at = at + 1
        return values[at]
    end
    local function point() return { x = number() + origin[1], y = number() + origin[2], z = number() + origin[3] } end
    local function points()
        local list = {}
        for index = 1, number() do list[index] = point() end
        return list
    end
    local function way() return { x = number(), y = number(), z = number() } end
    while at < #values do
        local surface = { stairs = number() == 1, area = number(), points = points(), holes = {}, boxes = {} }
        for index = 1, number() do surface.holes[index] = points() end
        for index = 1, number() do
            local middle, right, forward = point(), way(), way()
            local half = way()
            local level = math.sqrt(forward.x * forward.x + forward.y * forward.y)
            -- How far the right side is under the level, seen along the way forward.
            local up = { x = right.y * forward.z - right.z * forward.y, y = right.z * forward.x - right.x * forward.z, z = right.x * forward.y - right.y * forward.x }
            surface.boxes[index] = {
                position = middle,
                yaw = math.deg(math.atan2(-forward.x, forward.y)),
                pitch = math.deg(math.atan2(forward.z, level)),
                roll = math.deg(math.atan2(-right.z, up.z)),
                extents = half,
                stairs = number() == 1
            }
        end
        surfaces[#surfaces + 1] = surface
    end
    return surfaces
end

---Asks the plugin for the places to walk on the meshes being made from, a frame at a time.
---@return boolean done
local function find()
    if making.surfaces then return true end
    if not making.paths then
        making.paths, making.places, making.others = meshesOf(making.elements)
        making.giveUpAt = os.clock() + LOAD_SECONDS
    end
    if #making.paths == 0 then
        making.surfaces = {}
        return true
    end

    if not making.number then
        local ok, number = pcall(function() return Game.WBMeshFindSurfaces(making.paths, making.places) end)
        if ok and number and number > 0 then
            making.number = number
        elseif not ok or number ~= 0 or os.clock() > making.giveUpAt then
            -- Without their shapes, the boxes round them have to do.
            making.surfaces, making.others, making.unread = {}, making.elements, true
            return true
        end
        return false
    end
    local values = Game.WBMeshSurfaces(making.number)
    if values[1] == 0 then return false end
    making.surfaces = surfacesOf(values, making.places)
    return true
end

---The outline of an element on the ground, with its corners at the height of its lowest one.
local function footprint(spawnable)
    local outlines, low = {}, math.huge
    for _, shape in ipairs(solids.shapesOf(spawnable)) do
        for _, corner in ipairs(shape) do low = math.min(low, corner.z) end
        local hull = polygon.hull(shape)
        if #hull >= 3 then outlines[#outlines + 1] = hull end
    end
    if #outlines == 0 then return {} end

    for _, outline in ipairs(outlines) do
        for index, point in ipairs(outline) do outline[index] = { x = point.x, y = point.y, z = low } end
    end
    if #outlines > 1 then outlines = polygon.union(outlines) end
    return outlines
end

-- The sides of a box, as four of its eight corners in order round each.
local BOX_SIDES = { { 1, 2, 4, 3 }, { 5, 7, 8, 6 }, { 1, 5, 6, 2 }, { 3, 4, 8, 7 }, { 1, 3, 7, 5 }, { 2, 6, 8, 4 } }

---The top of the box round an element.
local function top(spawnable)
    local box = solids.box(spawnable)
    if not box then return {} end

    local best, bestUp = nil, -math.huge
    for _, side in ipairs(BOX_SIDES) do
        local a, b, c = box[side[1]], box[side[2]], box[side[4]]
        local ux, uy, uz, vx, vy, vz = b.x - a.x, b.y - a.y, b.z - a.z, c.x - a.x, c.y - a.y, c.z - a.z
        local nx, ny, nz = uy * vz - uz * vy, uz * vx - ux * vz, ux * vy - uy * vx
        local up = nz / math.max(1e-9, math.sqrt(nx * nx + ny * ny + nz * nz))
        if up > bestUp + 1e-6 then best, bestUp = side, up end
    end
    local points = {}
    for index, corner in ipairs(best) do points[index] = { x = box[corner].x, y = box[corner].y, z = box[corner].z } end
    return { points }
end

---The height of the navmesh at a point, when it is near the point's own.
local function navmeshNear(point)
    if not builder.available() then return nil end
    local height = Game.WBNavHeights({ point.x, point.y, point.z }, 0)[1]
    return math.abs(height - point.z) <= 1.5 and height or nil
end

---Adds what the plugin found to the Spawned tab, as one group.
---@param asked table
---@param made navmeshShape[]
function navmeshObjects.addSurfaces(asked, made)
    local surfaces = asked.surfaces
    if #surfaces == 0 then
        navmeshObjects.status = asked.unread and "The shape of what is selected could not be read, so the boxes round it were used."
            or (#asked.others > 0 or #asked.areas > 0) and "" or "There is nowhere on it with room for a person to stand."
        return
    end

    local others, names = {}, {}
    for _, element in ipairs(asked.others) do others[element] = true end
    for _, element in ipairs(asked.elements) do
        if not others[element] then names[#names + 1] = element.name end
    end
    local together = { name = (#names > 1 and string.format("%s and %d more", names[1], #names - 1) or names[1]) .. " walkable" }
    local floors, stairs, boxes = 0, 0, 0
    local function addOne(surface)
        local area = settings.navmeshFloorSurface
        if surface.stairs then
            area, stairs = STAIRS, stairs + 1
        else
            floors = floors + 1
            if area == 0 then area = builder.surfaceAround(surface.points) elseif area == DRONES then area = REGULAR end
        end
        local shape = document.shapes[document.addShape("floor", surface.points, area, false)]
        shape.name = surface.stairs and "Stairs " .. stairs or "Floor " .. floors
        shape.together = together
        if surface.stairs then shape.repaint = true else navmeshData.setExisting(shape, settings.navmeshNewExisting) end
        if settings.navmeshStairCollision then
            shape.boxes = surface.boxes
            boxes = boxes + #surface.boxes
        end
        made[#made + 1] = shape
        for hole, points in ipairs(surface.holes) do
            local cut = document.shapes[document.addShape("cut", points, REGULAR, true)]
            cut.name, cut.together = shape.name .. " cut-out " .. hole, together
            made[#made + 1] = cut
        end
    end

    -- With too many, the smallest are left out.
    local sizes, skipped = {}, math.max(0, #surfaces - MOST)
    for index, surface in ipairs(surfaces) do sizes[index] = surface.area end
    table.sort(sizes)
    local least, left = sizes[skipped] or -1, skipped
    for _, surface in ipairs(surfaces) do
        if left > 0 and surface.area <= least then left = left - 1 else addOne(surface) end
    end

    local function count(number, one, many) return number .. " " .. (number == 1 and one or many) end
    local parts = {}
    if floors > 0 then parts[#parts + 1] = count(floors, "floor", "floors") end
    if stairs > 0 then parts[#parts + 1] = count(stairs, "stairs", "stairs") end
    navmeshObjects.status = "Made " .. table.concat(parts, " and ") .. (boxes > 0 and ", with " .. count(boxes, "collision box", "collision boxes") or "") .. "."
        .. (skipped > 0 and string.format(" %d more were left out.", skipped) or "")
end

---Called every frame: finishes what is being made once the mesh files are there.
function navmeshObjects.tick()
    if not making or not solids.ready() then return end
    if making.kind == "floor" and not find() then return end
    local kind, made = making.kind, {}
    local elements, areas, asked = making.elements, making.areas, making
    making = nil

    local function add(name, points)
        -- Less than this is a thing with no size, such as a light.
        if #points < 3 or math.abs(polygon.area(points)) < 0.02 then return end
        local surface = settings.navmeshFloorSurface
        if kind == "cut" then
            -- A cut-out only reaches the navmesh near its own height.
            local middle = polygon.middle(points)
            local height = navmeshNear(middle)
            for _, point in ipairs(points) do point.z = height or point.z end
            surface = 3
        elseif surface == 0 then
            surface = builder.surfaceAround(points)
        end
        local shape = document.shapes[document.addShape(kind, points, surface, kind == "cut")]
        shape.name, shape.gameTile = name, kind == "cut" or nil
        if kind ~= "cut" then navmeshData.setExisting(shape, settings.navmeshNewExisting) end
        made[#made + 1] = shape
    end

    for _, area in ipairs(areas) do add(area.name, area.points) end
    if kind == "floor" then
        -- What has collision only is there to be walked on when nothing else is.
        elements = #asked.surfaces == 0 and asked.others or {}
        navmeshObjects.addSurfaces(asked, made)
    end
    for _, element in ipairs(elements) do
        for _, points in ipairs(kind == "cut" and footprint(element.spawnable) or top(element.spawnable)) do add(element.name, points) end
    end
    navmeshObjects.onMade(made)
end

return navmeshObjects
