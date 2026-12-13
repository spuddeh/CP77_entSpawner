---Finds the surface under the mouse for the navmesh tools: the real shape of what is loaded in World Builder, and the
---collision of the world.

local editor = require("modules/utils/editor/editor")
local entityBuilder = require("modules/utils/game/entityBuilder")

local navmeshPick = {}

-- Metres. Nothing further away is clicked.
local REACH = 9999
-- Collision this much in front of a mesh is taken for part of it, such as the slope over steps: the mesh is what is seen.
local COVER = 0.1
-- Seconds between looks at which meshes an object shows.
local LOOK_SECONDS = 1

-- What WBMeshCast answers besides a distance.
local MISSED, UNREAD = -1, -2

-- The meshes each object shows: { entity, at, parts = { { component, mesh, scale } } }.
local shown = setmetatable({}, { __mode = "k" })

---Whether the plugin can read meshes.
local function available()
    local ok, answer = pcall(function() return Game.WBMeshCast("0", Vector4.new(0, 0, 0, 0), Vector4.new(0, 0, 1, 0)) end)
    return ok and type(answer) == "number"
end
local canRead = nil

---The meshes an object shows, its arrows and markers left out.
---@return table[]? parts Each { component, mesh, scale }. Nil for something that is not spawned, or that bends its mesh.
function navmeshPick.partsOf(spawnable)
    if spawnable.modulePath == "mesh/bendedMesh" then return nil end
    local entity = spawnable:getEntity()
    if not entity then return nil end

    local id, now = tostring(entity:GetEntityID().hash), os.clock()
    local known = shown[spawnable]
    if known and known.entity == id and now - known.at < LOOK_SECONDS then return known.parts end

    local parts = {}
    for _, component in ipairs(entity:GetComponents()) do
        local ok, use = pcall(entityBuilder.shouldUseMesh, component)
        if ok and use.use then
            -- A mesh with bones has no size of its own.
            local scale = component.visualScale or { x = 1, y = 1, z = 1 }
            -- The number a path stands for, as not every mesh of a mod has its path known.
            parts[#parts + 1] = { component = component, mesh = (tostring(component.mesh.hash):gsub("ULL$", "")), scale = { x = scale.x, y = scale.y, z = scale.z } }
        end
    end
    shown[spawnable] = { entity = id, at = now, parts = parts }
    return parts
end

---How far along a ray a mesh is. The ray is taken into the mesh's own space, so any size and turn comes out right.
---@param part table
---@param origin Vector4
---@param ray Vector4
---@return number metres Less than 0 when it is missed or could not be read.
local function cast(part, origin, ray)
    local scale = part.scale
    if scale.x == 0 or scale.y == 0 or scale.z == 0 then return MISSED end

    local place = part.component:GetLocalToWorld()
    local at, x, y, z = place:GetTranslation(), place:GetAxisX(), place:GetAxisY(), place:GetAxisZ()
    local fx, fy, fz = origin.x - at.x, origin.y - at.y, origin.z - at.z
    return Game.WBMeshCast(part.mesh,
        Vector4.new((fx * x.x + fy * x.y + fz * x.z) / scale.x, (fx * y.x + fy * y.y + fz * y.z) / scale.y, (fx * z.x + fy * z.y + fz * z.z) / scale.z, 0),
        Vector4.new((ray.x * x.x + ray.y * x.y + ray.z * x.z) / scale.x, (ray.x * y.x + ray.y * y.y + ray.z * y.z) / scale.y, (ray.x * z.x + ray.y * z.y + ray.z * z.z) / scale.z, 0))
end

---How far along a ray an object is. One whose meshes cannot all be read is taken as the boxes round them.
---@return number? metres Nil when it is missed.
local function distanceTo(spawnable, origin, ray)
    local parts = navmeshPick.partsOf(spawnable)
    local nearest, unread = nil, parts == nil
    for _, part in ipairs(parts or {}) do
        local ok, metres = pcall(cast, part, origin, ray)
        if not ok or metres == UNREAD then
            unread = true
        elseif metres >= 0 and (not nearest or metres < nearest) then
            nearest = metres
        end
    end
    if unread and not nearest then
        local box = spawnable:calculateIntersection(origin, ray)
        nearest = box.hit and box.distance or nil
    end
    return nearest
end

---What a ray meets first.
---@param origin Vector4
---@param ray Vector4 One metre long.
---@return { x: number, y: number, z: number }? point
---@return element? element What it is on, when that is loaded in World Builder.
function navmeshPick.along(origin, ray)
    local line = { x = origin.x, y = origin.y, z = origin.z, dx = ray.x, dy = ray.y, dz = ray.z }
    local nearest, on = nil, nil
    for _, entry in pairs(editor.spawnedUI.paths) do
        local element = entry.ref
        local spawnable = element.spawnable
        -- A light or an area has no surface, and collision is met by the ray below.
        if spawnable and element.visible and not element.hiddenByParent and spawnable.modulePath
            and (spawnable.modulePath:find("^mesh/") or spawnable.modulePath:find("^entity/") or spawnable.modulePath:find("^physics/"))
            and editor.mayHit(spawnable, line) then
            local metres = distanceTo(spawnable, origin, ray)
            if metres and metres <= REACH and (not nearest or metres < nearest) then nearest, on = metres, element end
        end
    end

    local far = Vector4.new(origin.x + ray.x * REACH, origin.y + ray.y * REACH, origin.z + ray.z * REACH, 1)
    local hit = editor.interface and editor.interface:RaycastWithASingleGroup(origin, far, "PlayerBlocker") or nil
    if hit and hit:IsValid() then
        local position = hit.position
        local metres = math.sqrt((position.x - origin.x) ^ 2 + (position.y - origin.y) ^ 2 + (position.z - origin.z) ^ 2)
        if not nearest or metres + COVER < nearest then
            return { x = position.x, y = position.y, z = position.z }, nil
        end
    end

    if not nearest then return nil, nil end
    return { x = origin.x + ray.x * nearest, y = origin.y + ray.y * nearest, z = origin.z + ray.z * nearest }, on
end

---What is under the mouse.
---@return { x: number, y: number, z: number }? point
---@return element? element
function navmeshPick.cursor()
    if canRead == nil then canRead = available() end
    if not canRead then
        local hit = editor.getCursorSceneHit(nil, true)
        local position = hit and hit.hit and hit.result and hit.result.position
        if not position then return nil, nil end
        return { x = position.x, y = position.y, z = position.z }, hit.isNode and hit.result.element or nil
    end

    local player = GetPlayer()
    if not player then return nil, nil end
    return navmeshPick.along(player:GetFPPCameraComponent():GetLocalToWorld():GetTranslation(), editor.getScreenToWorldRay())
end

return navmeshPick
