---Takes the player, or the detached editor camera, to a piece of navmesh: onto a floor, and beside anything else, facing it.

local editor = require("modules/utils/editor/editor")
local polygon = require("modules/utils/navmesh/navmeshPolygon")

local navmeshLocate = {}

-- The collision a person stands on and against.
local COLLISION_GROUP = "PlayerBlocker"
-- Ground is looked for from this far over a point to this far under it, and a person needs this much room over it, metres.
local OVER, UNDER, ROOM = 1.2, 1.2, 1.8
-- A surface further than this (metres) over a piece of navmesh belongs to something else, such as a table.
local TOO_HIGH = 0.7
-- How far (metres) from a cut-out's outline to stand.
local BESIDE = { 0.7, 1.4 }
-- The least distance between points tried across a floor (metres), and the most points each way.
local LEAST_STEP, ACROSS = 0.25, 20
-- With no ground found, such as where none is loaded yet, a person is put this far (metres) over the point.
local LIFT = 0.3

---The ground to stand on at a point, nil when there is none or no room on it.
---@param x number
---@param y number
---@param z number
---@return Vector4?
local function standing(x, y, z)
    local queries = Game.GetSpatialQueriesSystem()
    local found, hit = queries:SyncRaycastByCollisionGroup(Vector4.new(x, y, z + OVER, 1), Vector4.new(x, y, z - UNDER, 1), COLLISION_GROUP, false, false)
    if not found or hit.position.z > z + TOO_HIGH then return nil end

    local ground = hit.position.z
    if queries:SyncRaycastByCollisionGroup(Vector4.new(x, y, ground + 0.2, 1), Vector4.new(x, y, ground + ROOM, 1), COLLISION_GROUP, false, false) then return nil end
    return Vector4.new(x, y, ground, 1)
end

---How far a point is from the nearest side of an outline, and the height there.
local function fromEdge(points, x, y)
    local best, height = math.huge, points[1].z
    for index, a in ipairs(points) do
        local b = points[index % #points + 1]
        local dx, dy = b.x - a.x, b.y - a.y
        local t = math.max(0, math.min(1, ((x - a.x) * dx + (y - a.y) * dy) / math.max(dx * dx + dy * dy, 1e-9)))
        local distance = math.sqrt((a.x + dx * t - x) ^ 2 + (a.y + dy * t - y) ^ 2)
        if distance < best then best, height = distance, a.z + (b.z - a.z) * t end
    end
    return best, height
end

---Places on a floor, those furthest from its edges first.
local function placesOn(points)
    local x0, x1, y0, y1 = math.huge, -math.huge, math.huge, -math.huge
    for _, point in ipairs(points) do
        x0, x1, y0, y1 = math.min(x0, point.x), math.max(x1, point.x), math.min(y0, point.y), math.max(y1, point.y)
    end
    local step = math.max(LEAST_STEP, math.max(x1 - x0, y1 - y0) / ACROSS)

    local places = {}
    for i = 0, math.floor((x1 - x0) / step) do
        for j = 0, math.floor((y1 - y0) / step) do
            local x, y = x0 + (i + 0.5) * step, y0 + (j + 0.5) * step
            if polygon.contains(points, x, y) then
                local distance, height = fromEdge(points, x, y)
                places[#places + 1] = { x = x, y = y, z = height, order = -distance }
            end
        end
    end
    table.sort(places, function(a, b) return a.order < b.order end)
    return places
end

---Places just outside an outline, those nearest the player first.
local function placesBeside(points)
    local here = GetPlayer():GetWorldPosition()
    local places = {}
    for index, a in ipairs(points) do
        local b = points[index % #points + 1]
        local dx, dy = b.x - a.x, b.y - a.y
        local length = math.max(1e-6, math.sqrt(dx * dx + dy * dy))
        for far, off in ipairs(BESIDE) do
            for _, side in ipairs({ -off, off }) do
                local x, y = (a.x + b.x) / 2 - dy / length * side, (a.y + b.y) / 2 + dx / length * side
                if not polygon.contains(points, x, y) and fromEdge(points, x, y) >= off - 0.01 then
                    -- Right beside it goes before further off.
                    places[#places + 1] = { x = x, y = y, z = (a.z + b.z) / 2, order = (x - here.x) ^ 2 + (y - here.y) ^ 2 + far * 1e6 }
                end
            end
        end
    end
    table.sort(places, function(a, b) return a.order < b.order end)
    return places
end

---Goes to the first of some places one can stand on.
---@param places table[] { x, y, z } each, the best first.
---@param facing table? { x, y } to look at.
---@return boolean went
local function goToFirst(places, facing)
    if not places[1] then return false end

    local target
    for _, place in ipairs(places) do
        target = standing(place.x, place.y, place.z)
        if target then break end
    end
    target = target or Vector4.new(places[1].x, places[1].y, places[1].z + LIFT, 1)

    local rotation = nil
    if facing and (facing.x - target.x) ^ 2 + (facing.y - target.y) ^ 2 > 0.01 then
        rotation = EulerAngles.new(0, 0, math.deg(math.atan2(target.x - facing.x, facing.y - target.y)))
    end
    return editor.teleportToPosition(target, rotation)
end

---Goes to a piece of navmesh.
---@param element navmeshElement
---@return boolean went
function navmeshLocate.goTo(element)
    local points = element:getPoints()
    if #points == 0 then return false end

    local middle = element:getPosition()
    -- The camera looks at what it is sent to, from a little way off.
    if editor.isCameraTeleportTarget() then return editor.teleportToPosition(middle) end

    if element:kind() == "floor" then
        local places = placesOn(points)
        return goToFirst(places[1] and places or { middle })
    elseif element:kind() == "cut" then
        local places = placesBeside(points)
        return goToFirst(places[1] and places or { middle }, middle)
    end
    return goToFirst(points, middle)
end

---Goes to what the check found wrong.
---@param problem navmeshProblem
---@return boolean went
function navmeshLocate.goToProblem(problem)
    local spot = problem.spots[1]
    if spot and editor.isCameraTeleportTarget() then return editor.teleportToPosition(Vector4.new(spot.x, spot.y, spot.z, 1)) end
    if spot then return goToFirst(problem.spots) end
    return problem.element ~= nil and navmeshLocate.goTo(problem.element)
end

return navmeshLocate
