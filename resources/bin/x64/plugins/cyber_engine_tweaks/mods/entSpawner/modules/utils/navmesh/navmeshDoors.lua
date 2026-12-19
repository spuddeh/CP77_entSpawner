---Door links: where the game puts one on each kind of door, and placing one.

local config = require("modules/utils/core/config")
local editor = require("modules/utils/editor/editor")
local document = require("modules/utils/navmesh/navmeshDocument")
local builder = require("modules/utils/navmesh/navmeshBuilder")

local navmeshDoors = {}

-- Where each kind of door's link sits, from the game's own doors: keyed by the door template's
-- hash, { right, forward, up, length, name } in the door's axes and metres.
local doorTable = nil
-- How far (metres) each side of a door a path is asked for, to see whether it is already joined.
local PROBE = 1.2
-- The game's door link: this long when the door's kind is not known, this radius, area Door.
local LENGTH, RADIUS, AREA = 0.4, 1, 10
-- How far (metres) from where a door's link goes another door link is still that door's.
local SAME_DOOR = 1

local function kinds()
    if not doorTable then
        doorTable = config.loadFile("data/static/navmesh_doors.json")
    end
    return doorTable
end

---The doors within reach of the player.
---@param reach number Metres.
function navmeshDoors.around(reach)
    local found = {}
    for _, entity in ipairs(GetPlayer():GetEntitiesAroundObject(reach)) do
        if entity:IsA("Door") then found[#found + 1] = entity end
    end
    return found
end

---The door nearest a point, or nil when there is none within `reach` of it.
function navmeshDoors.near(point, reach)
    local best, bestDistance = nil, reach
    for _, entity in ipairs(navmeshDoors.around(80)) do
        local position = entity:GetWorldPosition()
        local distance = math.sqrt((position.x - point.x) ^ 2 + (position.y - point.y) ^ 2 + (position.z - point.z) ^ 2)
        if distance < bestDistance then best, bestDistance = entity, distance end
    end
    return best
end

---@class navmeshDoorLayout
---@field x number The middle of the doorway.
---@field y number
---@field z number
---@field from table The link's two ends.
---@field to table
---@field front table A step out of the doorway on each side.
---@field back table
---@field origin table Where the door entity is.
---@field kind string? The name of the door's kind, nil when it is not one the game's doors taught.

---Where a door's link goes.
---@return navmeshDoorLayout
function navmeshDoors.layout(entity)
    local origin, forward, right = entity:GetWorldPosition(), entity:GetWorldForward(), entity:GetWorldRight()
    local template = entity:GetTemplatePath()
    local hash = tostring(template.resource and template.resource.hash or template.hash):gsub("ULL$", "")
    local kind = kinds()[hash]
    local offRight, offForward, offUp, length = 0, 0, 0, LENGTH
    if kind then offRight, offForward, offUp, length = kind[1], kind[2], kind[3], kind[4] end

    local x = origin.x + right.x * offRight + forward.x * offForward
    local y = origin.y + right.y * offRight + forward.y * offForward
    local z = origin.z + offUp

    local function along(distance)
        return { x = x + forward.x * distance, y = y + forward.y * distance, z = z }
    end

    return {
        x = x, y = y, z = z, from = along(length / 2), to = along(-length / 2), front = along(PROBE), back = along(-PROBE),
        origin = { x = origin.x, y = origin.y, z = origin.z }, kind = kind and kind[5] or nil
    }
end

---Whether NPCs can already walk through a door.
---@param layout navmeshDoorLayout
function navmeshDoors.joined(layout)
    local front, back = layout.front, layout.back
    return AINavigationSystem.HasPathFromAtoB(GetPlayer(), Vector4.new(front.x, front.y, front.z, 1), Vector4.new(back.x, back.y, back.z, 1)) == true
end

---Whether a door already has a link, switched on or off. The link of a door beside it does not go through this one.
---@param layout navmeshDoorLayout
function navmeshDoors.linked(layout)
    local ax, ay = layout.front.x - layout.x, layout.front.y - layout.y
    local function side(x, y) return (x - layout.x) * ax + (y - layout.y) * ay end

    for _, line in ipairs(Game.WBNavLinksNear(Vector4.new(layout.x, layout.y, layout.z, 1), SAME_DOOR, 0)) do
        local _, area, _, fx, fy, _, tx, ty = line:match("^(%d+)|(%d+)|(%d+)|([^|]+)|([^|]+)|([^|]+)|([^|]+)|([^|]+)|")
        if tonumber(area) == AREA and side(tonumber(fx), tonumber(fy)) * side(tonumber(tx), tonumber(ty)) < 0 then return true end
    end
    return false
end

---The NodeRef of the World Builder element that stands where a door entity is, "" when the door
---is not one of World Builder's or has none.
local function nodeRefAt(origin)
    for _, entry in pairs(editor.spawnedUI.paths) do
        local spawnable = entry.ref and entry.ref.spawnable
        local position = spawnable and spawnable.position
        if position and type(spawnable.nodeRef) == "string" and spawnable.nodeRef ~= ""
            and math.abs(position.x - origin.x) < 0.1 and math.abs(position.y - origin.y) < 0.1 and math.abs(position.z - origin.z) < 0.1 then
            return spawnable.nodeRef
        end
    end
    return ""
end

---The id a door looks its link up by. The door's entity names the link `~/../offMeshConnection`:
---the door's own NodeRef with its last part replaced. The id is that path's hash.
---@param nodeRef string The door's NodeRef.
---@return string id Decimal.
local function linkId(nodeRef)
    local parent = nodeRef:match("^(.*)/[^/]*$") or nodeRef
    return (tostring(FNV1a64(parent .. "/offMeshConnection")):gsub("ULL$", ""))
end

---Adds a door's link.
---@param layout navmeshDoorLayout
---@return integer index The link's index in the document.
---@return string text What was done.
function navmeshDoors.add(layout)
    local function copy(point) return { x = point.x, y = point.y, z = point.z } end

    local index = document.addLink(copy(layout.from), copy(layout.to), true, AREA,
        not (builder.onDrawnFloor(layout.front) or builder.onDrawnFloor(layout.back)))
    local link = document.links[index]
    link.radius = RADIUS
    link.door = true

    local notes = { layout.kind and string.format("Door link added (%s).", layout.kind)
        or "Door link added at the door's origin. This kind of door is not one the tool knows, so check the link sits in the doorway." }

    -- The door only switches its link when the link carries the id the door looks for.
    local nodeRef = nodeRefAt(layout.origin)
    if nodeRef == "" then
        table.insert(notes, "This door has no NodeRef in World Builder, so the link stays on when the door is locked. Give the door a NodeRef and place the link again to tie them together.")
    else
        link.id = linkId(nodeRef)
        local shared = false
        for other, existing in ipairs(document.links) do
            shared = shared or (other ~= index and not existing.removed and existing.id == link.id)
        end
        table.insert(notes, shared
            and "Another door's link has the same id, because the two doors' NodeRefs share everything but the last part. Each would switch both links: put each door under its own name in its NodeRef."
            or "The link is tied to this door: locking the door closes it.")
    end

    return index, table.concat(notes, " ")
end

return navmeshDoors
