---Makes floors and cut-outs from what is selected in the Spawned tab.

local editor = require("modules/utils/editor/editor")
local document = require("modules/utils/navmesh/navmeshDocument")
local navmeshData = require("modules/utils/navmesh/navmeshData")
local polygon = require("modules/utils/navmesh/navmeshPolygon")
local solids = require("modules/utils/navmesh/navmeshSolids")
local builder = require("modules/utils/navmesh/navmeshBuilder")
local settings = require("modules/utils/core/settings")

local navmeshObjects = {}

local MARKER = "area/outlineMarker"

-- What is being made while mesh files load: its kind, the elements and the outlines of areas.
local making = nil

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

---Makes floors on top of what is selected, or cut-outs round it.
---@param kind string "floor" or "cut".
function navmeshObjects.make(kind)
    if making then return end
    local elements, areas = selected()
    making = { kind = kind, elements = elements, areas = areas }
    solids.askFor(elements)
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

---Called every frame: finishes what is being made once the mesh files are there.
function navmeshObjects.tick()
    if not making or not solids.ready() then return end
    local kind, made = making.kind, {}
    local elements, areas = making.elements, making.areas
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
    for _, element in ipairs(elements) do
        for _, points in ipairs(kind == "cut" and footprint(element.spawnable) or top(element.spawnable)) do add(element.name, points) end
    end
    navmeshObjects.onMade(made)
end

return navmeshObjects
