---The shapes of the static meshes loaded in World Builder. A loaded mesh is only its looks: no
---collision comes with it, so a ray goes straight through. Its file usually names the collision it
---has when the game places it, and that is read from there.

local editor = require("modules/utils/editor/editor")

local navmeshSolids = {}

-- The kinds of element that are a mesh standing still or turning in place.
local MESHES = { ["mesh/mesh"] = true, ["mesh/rotatingMesh"] = true }
-- A mesh whose file has no shape that can be read is taken as the box round it, unless the box is
-- bigger than this (metres) both ways: then it is a building, and mostly air.
local BOX_LIMIT = 4
-- Seconds to wait for the mesh files.
local LOAD_SECONDS = 4
-- Sides of the ring a round shape is taken as.
local ROUND = 12

-- Shapes by mesh file: a list of shapes, each a list of corners in the mesh's own space.
local known = {}
local wanted, giveUpAt = {}, 0

local function boxCorners(min, max)
    local corners = {}
    for _, x in ipairs({ min.x, max.x }) do
        for _, y in ipairs({ min.y, max.y }) do
            for _, z in ipairs({ min.z, max.z }) do corners[#corners + 1] = { x, y, z } end
        end
    end
    return corners
end

---Rings of points round the z axis, each { radius, z }.
local function rings(list)
    local corners = {}
    for _, ring in ipairs(list) do
        for n = 1, ROUND do
            local angle = 2 * math.pi * n / ROUND
            corners[#corners + 1] = { ring[1] * math.cos(angle), ring[1] * math.sin(angle), ring[2] }
        end
    end
    return corners
end

---The corners of one collision shape, nil for a kind whose shape cannot be read.
local function shapeCorners(collider)
    local kind = NameToString(collider:GetClassName())
    if kind == "physicsColliderBox" then
        local h = collider.halfExtents
        return boxCorners({ x = -h.x, y = -h.y, z = -h.z }, { x = h.x, y = h.y, z = h.z })
    elseif kind == "physicsColliderCapsule" then
        local r, half = collider.radius, collider.height / 2
        return rings({ { 0, -half - r }, { r, -half }, { r, half }, { 0, half + r } })
    elseif kind == "physicsColliderSphere" then
        local r = collider.radius
        return rings({ { 0, -r }, { 0.7 * r, -0.7 * r }, { r, 0 }, { 0.7 * r, 0.7 * r }, { 0, r } })
    end
    return nil
end

local function moved(transform, corner)
    local turned = transform.orientation:Transform(Vector4.new(corner[1], corner[2], corner[3], 0))
    return { turned.x + transform.position.x, turned.y + transform.position.y, turned.z + transform.position.z }
end

---Reads a mesh file's shapes.
local function read(resource)
    local shapes, readable = {}, false

    for _, parameter in ipairs(resource.parameters) do
        if parameter:IsA("meshMeshParamPhysics") and parameter.physicsData then
            readable = true
            for _, body in ipairs(parameter.physicsData.bodies) do
                for _, collider in ipairs(body.collisionShapes) do
                    local corners = shapeCorners(collider)
                    if corners then
                        for index, corner in ipairs(corners) do
                            corners[index] = moved(body.localToModel, moved(collider.localToBody, corner))
                        end
                        shapes[#shapes + 1] = corners
                    else
                        readable = false
                    end
                end
            end
        end
    end

    if not readable or #shapes == 0 then
        local box = resource.boundingBox
        shapes = { boxCorners(box.Min, box.Max) }
        shapes.guessed = true
        shapes.size = { box.Max.x - box.Min.x, box.Max.y - box.Min.y }
    end
    return shapes
end

---Asks for the meshes loaded in World Builder near a point.
function navmeshSolids.ask(x, y, reach)
    wanted = {}
    giveUpAt = os.clock() + LOAD_SECONDS

    for _, entry in pairs(editor.spawnedUI.paths) do
        local element = entry.ref
        local spawnable = element and element.spawnable
        local position = spawnable and spawnable.position
        if position and MESHES[spawnable.modulePath] and spawnable.spawned and element.visible ~= false
            and (position.x - x) ^ 2 + (position.y - y) ^ 2 <= (reach + 10) ^ 2 then
            local path = spawnable.spawnData
            local item = { path = path, spawnable = spawnable }
            if not known[path] then
                local ok, token = pcall(function() return Game.GetResourceDepot():LoadResource(path) end)
                item.token = ok and token or nil
            end
            wanted[#wanted + 1] = item
        end
    end
end

---Whether every mesh file asked for is there, or has been waited for long enough.
function navmeshSolids.ready()
    local late = os.clock() > giveUpAt
    for _, item in ipairs(wanted) do
        if not known[item.path] and item.token then
            if item.token:IsLoaded() then
                local ok, shapes = pcall(read, item.token:GetResource())
                known[item.path] = ok and shapes or {}
            elseif not item.token:IsFailed() and not late then
                return false
            end
        end
    end
    return true
end

---The shapes of the meshes asked for, each a list of corners { x, y, z } in the world.
---@return table[]
function navmeshSolids.collect()
    local solids = {}

    for _, item in ipairs(wanted) do
        local spawnable = item.spawnable
        local shapes = known[item.path] or {}
        local scale, position, turn = spawnable.scale, spawnable.position, spawnable.rotation:ToQuat()
        local building = shapes.guessed and shapes.size[1] * scale.x > BOX_LIMIT and shapes.size[2] * scale.y > BOX_LIMIT

        for _, shape in ipairs(building and {} or shapes) do
            local solid = {}
            for index, corner in ipairs(shape) do
                local turned = turn:Transform(Vector4.new(corner[1] * scale.x, corner[2] * scale.y, corner[3] * scale.z, 0))
                solid[index] = { x = turned.x + position.x, y = turned.y + position.y, z = turned.z + position.z }
            end
            solids[#solids + 1] = solid
        end
    end

    wanted = {}
    return solids
end

---The outline, on plan, of the part of a solid between two heights: the hull round it.
---@param solid table[] Corners.
---@return table[]? hull Counter-clockwise { x, y }, nil when there is none.
function navmeshSolids.slice(solid, low, high)
    local points = {}
    for index, a in ipairs(solid) do
        if a.z >= low and a.z <= high then points[#points + 1] = { x = a.x, y = a.y } end
        for other = index + 1, #solid do
            local b = solid[other]
            for _, height in ipairs({ low, high }) do
                if (a.z - height) * (b.z - height) < 0 then
                    local t = (height - a.z) / (b.z - a.z)
                    points[#points + 1] = { x = a.x + (b.x - a.x) * t, y = a.y + (b.y - a.y) * t }
                end
            end
        end
    end
    if #points < 3 then return nil end

    table.sort(points, function(a, b) return a.x < b.x or (a.x == b.x and a.y < b.y) end)
    local hull = {}
    local function add(point, floor)
        while #hull >= floor + 2 do
            local a, b = hull[#hull - 1], hull[#hull]
            if (b.x - a.x) * (point.y - a.y) - (b.y - a.y) * (point.x - a.x) > 1e-9 then break end
            table.remove(hull)
        end
        hull[#hull + 1] = point
    end
    for index = 1, #points do add(points[index], 0) end
    local floor = #hull - 1
    for index = #points - 1, 1, -1 do add(points[index], floor) end
    table.remove(hull)

    return #hull >= 3 and hull or nil
end

---Whether a point is inside a hull, or no more than `margin` outside any of its sides.
function navmeshSolids.inside(hull, x, y, margin)
    for index, a in ipairs(hull) do
        local b = hull[index % #hull + 1]
        local ex, ey = b.x - a.x, b.y - a.y
        if ex * (y - a.y) - ey * (x - a.x) < -margin * math.sqrt(ex * ex + ey * ey) then return false end
    end
    return true
end

return navmeshSolids
