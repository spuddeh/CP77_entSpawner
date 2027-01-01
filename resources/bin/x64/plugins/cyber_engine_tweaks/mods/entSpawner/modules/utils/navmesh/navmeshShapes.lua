---What the plugin finds on the real shapes of what is loaded in World Builder: where to walk, and what is in the way. It is
---worked out over several frames.

local pick = require("modules/utils/navmesh/navmeshPick")

local navmeshShapes = {}

-- What is already there to walk on is this near (metres) a surface that has collision.
local ON_IT = 0.05
-- Collision an NPC or the player stands on.
local COLLISION_GROUPS = { "Static", "Terrain" }

---@class navmeshShapesJob
---@field elements table[]
---@field owners table[] The element of each mesh.
---@field paths string[]
---@field places number[]
---@field number integer?
---@field others table[] Elements with no mesh that can be read.

---Gathers the meshes of some elements. Those of one build are read as one thing, so that its stairs meet its floors and its
---walls are in the way. A collision mesh is often one smooth ramp over the steps of a flight, so it is only read when there
---is nothing else to read.
---@param elements table[]
---@return navmeshShapesJob
function navmeshShapes.gather(elements)
    local job = { elements = elements, owners = {}, paths = {}, places = {}, others = {} }
    local paths, places = job.paths, job.places
    local function partsOf(element, collision)
        local kind = element.spawnable.modulePath
        if kind == "collision/collider" or (kind == "collision/meshCollider") ~= collision then return {} end
        return pick.partsOf(element.spawnable) or {}
    end
    local collision = true
    for _, element in ipairs(elements) do
        if #partsOf(element, false) > 0 then collision = false break end
    end
    for _, element in ipairs(elements) do
        local parts = partsOf(element, collision)
        for _, part in ipairs(parts) do
            local place, scale = part.component:GetLocalToWorld(), part.scale
            paths[#paths + 1], job.owners[#job.owners + 1] = part.mesh, element
            local at = place:GetTranslation()
            for _, value in ipairs({ at.x, at.y, at.z }) do places[#places + 1] = value end
            for _, axis in ipairs({ { place:GetAxisX(), scale.x }, { place:GetAxisY(), scale.y }, { place:GetAxisZ(), scale.z } }) do
                for _, value in ipairs({ axis[1].x * axis[2], axis[1].y * axis[2], axis[1].z * axis[2] }) do places[#places + 1] = value end
            end
        end
        if #parts == 0 and (collision or element.spawnable.modulePath ~= "collision/meshCollider") then job.others[#job.others + 1] = element end
    end
    return job
end

---Starts looking for the places to walk.
---@return boolean started False when there is no mesh, or the plugin cannot read them.
function navmeshShapes.findSurfaces(job)
    if #job.paths == 0 then return false end
    local ok, number = pcall(function() return Game.WBMeshFindSurfaces(job.paths, job.places) end)
    job.number = ok and number or nil
    return job.number ~= nil
end

---Starts looking for which cells the meshes block.
---@param cells number[] x, y and the height of the floor of each, on one grid.
---@param step number Side of a cell, metres.
---@param low number What is lower than this over the floor is nothing.
---@param tall number What is as high as this is in the way.
---@param top number What is all over this is out of the way.
---@return boolean started
function navmeshShapes.findBlocked(job, cells, step, low, tall, top)
    if #job.paths == 0 or #cells == 0 then return false end
    local ok, number = pcall(function() return Game.WBMeshFindBlocked(job.paths, job.places, cells, step, low, tall, top) end)
    job.number = ok and number or nil
    return job.number ~= nil
end

---What was found. Elements that could not be read are added to `job.others`.
---@return number[]? values Nil while it is being worked out.
---@return integer at The one before the first.
function navmeshShapes.answer(job)
    local values = Game.WBMeshAnswer(job.number)
    if values[1] == 0 then return nil, 0 end
    job.number = nil
    if values[1] ~= 1 then return {}, 0 end
    local known = {}
    for index = 1, values[2] do
        local element = job.owners[values[2 + index]]
        if element and not known[element] then
            known[element] = true
            job.others[#job.others + 1] = element
        end
    end
    return values, 2 + values[2]
end

---Reads the plugin's answer.
---@param values number[]
---@param at integer The one before the first.
---@param origin number[] The place its numbers are from.
---@return table[] surfaces Each { stairs, area, points, holes, boxes }.
function navmeshShapes.surfacesOf(values, at, origin)
    local surfaces = {}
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
        for index = 1, number() do
            -- One that keeps a person's width already is not pushed out again when it is built.
            local clear = number() == 1
            surface.holes[index] = { points = points(), shrink = not clear }
        end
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

---Whether a surface has collision to stand on already.
---@param surface table
---@return boolean
function navmeshShapes.hasCollision(surface)
    local queries = Game.GetSpatialQueriesSystem()
    local hits, count = 0, 0
    for _, box in ipairs(surface.boxes) do
        local yaw, pitch = math.rad(box.yaw), math.rad(box.pitch)
        local fx, fy, up = -math.sin(yaw) * math.cos(pitch), math.cos(yaw) * math.cos(pitch), math.sin(pitch)
        local half = box.extents
        for _, along in ipairs({ -0.5, 0, 0.5 }) do
            local x, y = box.position.x + fx * half.y * along, box.position.y + fy * half.y * along
            local z = box.position.z + up * half.y * along + half.z / math.cos(pitch)
            count = count + 1
            for _, group in ipairs(COLLISION_GROUPS) do
                local ok, hit = queries:SyncRaycastByCollisionGroup(Vector4.new(x, y, z + 0.5, 1), Vector4.new(x, y, z - 0.5, 1), group, true, false)
                if ok and math.abs(hit.position.z - z) <= ON_IT then
                    hits = hits + 1
                    break
                end
            end
        end
    end
    return count > 0 and hits * 5 >= count * 4
end

return navmeshShapes
