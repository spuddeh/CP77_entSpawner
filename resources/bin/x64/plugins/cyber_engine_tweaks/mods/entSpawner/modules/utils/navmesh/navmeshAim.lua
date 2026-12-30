---Finds the ladder or door under the mouse and where its links go, for the Ladder and Door tools.

local editor = require("modules/utils/editor/editor")
local document = require("modules/utils/navmesh/navmeshDocument")
local builder = require("modules/utils/navmesh/navmeshBuilder")
local doors = require("modules/utils/navmesh/navmeshDoors")
local ladders = require("modules/utils/navmesh/navmeshLadders")

local navmeshAim = {}

-- How far away (metres) a ladder or a door is found.
local REACH = 50
-- The ladders and doors around are listed again after this long, and whether one has a link is asked again after this long, seconds.
local LIST_SECONDS, STATE_SECONDS = 0.5, 0.25
-- How far (metres) from the middle of a ladder or a doorway the mouse still counts as on it, and how high a doorway is.
local WIDTH, DOOR_HEIGHT = { ladder = 0.5, door = 0.7 }, 2
-- What is under the mouse hides a ladder or a door that is more than this (metres) behind it.
local COVER = 0.5
-- A door is also meant when what is under the mouse is this near it, metres.
local DOOR_NEAR = 3
-- A drawn link that starts this near (metres) where this one would is the same link.
local SAME_LINK = 0.3
-- How far (metres) a ladder's links look for navmesh.
local LINK_RADIUS = 1

---@class navmeshAimed
---@field kind string "ladder" or "door".
---@field layout navmeshLadderLayout|navmeshDoorLayout|nil Nil for a ladder with no floor at one of its ends.
---@field state string? Why there is nothing to add: "linked", "joined" or "floorless". Nil when a click adds it.
---@field bare string? The end of a ladder with no navmesh by it: "bottom", "top" or "both".

local listed = { kind = nil, at = 0, items = {} }
local state = { item = nil, at = 0 }

local function floorAt(x, y, high, low)
    local ok, hit = Game.GetSpatialQueriesSystem():SyncRaycastByCollisionGroup(Vector4.new(x, y, high, 1), Vector4.new(x, y, low, 1), "PlayerBlocker", false, false)
    return ok and hit and hit.position.z or nil
end

---The ladders or doors around, each with the upright line through its middle.
local function around(kind)
    local now = os.clock()
    if listed.kind == kind and now - listed.at < LIST_SECONDS then return listed.items end

    local items = {}
    if kind == "ladder" then
        for _, entity in ipairs(ladders.around(REACH)) do
            local layout, height = ladders.layout(entity, floorAt)
            local origin = entity:GetWorldPosition()
            if height then
                items[#items + 1] = { layout = layout, x = origin.x, y = origin.y, low = layout and layout.z or origin.z, high = layout and layout.top.z or origin.z + height }
            end
        end
    else
        for _, entity in ipairs(doors.around(REACH)) do
            local layout = doors.layout(entity)
            items[#items + 1] = { layout = layout, x = layout.x, y = layout.y, low = layout.z, high = layout.z + DOOR_HEIGHT }
        end
    end
    listed.kind, listed.at, listed.items = kind, now, items
    state.item = nil
    return items
end

---How far a line passes from an upright one, and how far along it that is.
local function passes(item, origin, ray)
    local dx, dy = item.x - origin.x, item.y - origin.y
    local flat = ray.x * ray.x + ray.y * ray.y
    local along = flat > 1e-6 and (dx * ray.x + dy * ray.y) / flat or 0
    local z = math.max(item.low, math.min(item.high, origin.z + ray.z * along))
    -- Past an end of it, the end is what counts.
    if z ~= origin.z + ray.z * along then along = dx * ray.x + dy * ray.y + (z - origin.z) * ray.z end
    if along <= 0 then return math.huge, 0 end
    local ox, oy, oz = ray.x * along - dx, ray.y * along - dy, origin.z + ray.z * along - z
    return math.sqrt(ox * ox + oy * oy + oz * oz), along
end

---The one the mouse is on, nearest first.
---@param cursor table? What is under the mouse.
local function pick(kind, cursor)
    local items = around(kind)
    local origin, ray = GetPlayer():GetFPPCameraComponent():GetLocalToWorld():GetTranslation(), editor.getScreenToWorldRay()
    local seen = cursor and math.sqrt((cursor.x - origin.x) ^ 2 + (cursor.y - origin.y) ^ 2 + (cursor.z - origin.z) ^ 2) or math.huge

    local best, bestAlong = nil, math.huge
    for _, item in ipairs(items) do
        local off, along = passes(item, origin, ray)
        if off <= WIDTH[kind] and along <= seen + COVER and along < bestAlong then best, bestAlong = item, along end
    end
    if best or kind ~= "door" or not cursor then return best end

    local bestDistance = DOOR_NEAR
    for _, item in ipairs(items) do
        local distance = math.sqrt((item.x - cursor.x) ^ 2 + (item.y - cursor.y) ^ 2 + (item.low - cursor.z) ^ 2)
        if distance < bestDistance then best, bestDistance = item, distance end
    end
    return best
end

---Whether what was drawn has a link there already. One just placed is not in the navmesh yet.
local function isDrawn(start)
    for _, link in ipairs(document.links) do
        local from = link.from
        if not link.removed and (from.x - start.x) ^ 2 + (from.y - start.y) ^ 2 + (from.z - start.z) ^ 2 <= SAME_LINK * SAME_LINK then return true end
    end
    return false
end

---The ladder or door under the mouse.
---@param kind string "ladder" or "door".
---@param cursor table? What is under the mouse.
---@return navmeshAimed?
function navmeshAim.at(kind, cursor)
    local item = pick(kind, cursor)
    if not item then return nil end

    local layout, now = item.layout, os.clock()
    if state.item == item and now - state.at < STATE_SECONDS then return item.aimed end

    local aimed = { kind = kind, layout = layout }
    if not layout then
        aimed.state = "floorless"
    elseif kind == "door" then
        aimed.state = doors.joined(layout) and "joined" or (isDrawn(layout.from) or doors.linked(layout)) and "linked" or nil
    elseif isDrawn(layout.bottom) or ladders.linked(layout) then
        aimed.state = "linked"
    else
        local bottom, top = builder.reaches(layout.bottom, LINK_RADIUS), builder.reaches(layout.landing, LINK_RADIUS)
        aimed.bare = not bottom and not top and "both" or not bottom and "bottom" or not top and "top" or nil
    end
    item.aimed, state.item, state.at = aimed, item, now
    return aimed
end

---Has the next look start afresh, after a link was placed or a tool was picked.
function navmeshAim.forget()
    listed.kind, state.item = nil, nil
end

return navmeshAim
