---Measures the ground round a clicked point with raycasts and fills the parts with no navmesh:
---floors, cut-outs, links at ledges, links onto the navmesh that is already there, and a door
---link across every door it reaches, placed as the game bakes its own. The measuring
---is spread over frames; the result is added to the navmesh file as ordinary shapes the user can
---then edit.

local editor = require("modules/utils/editor/editor")
local document = require("modules/utils/navmesh/navmeshDocument")
local outline = require("modules/utils/navmesh/navmeshOutline")
local settings = require("modules/utils/core/settings")

local navmeshSuggest = {}

---Whether a measurement is under way.
navmeshSuggest.running = false
---One line for the user: progress, the result, or why nothing was made.
navmeshSuggest.status = ""
---What the last measurement found, for checking it: cells, doors seen, doorways worked out, doorways
---the measured ground reached, doorways with no path through.
navmeshSuggest.last = { cells = 0, doors = 0, doorways = 0, reached = 0, unjoined = 0 }

-- Side of a measured cell, metres: the width a person needs from a wall.
local STEP = 0.3
-- The height between two neighbouring cells a person walks over without a link, metres.
local STEP_LIMIT = 0.4
-- Ground steeper than this is not walkable: the up part of its normal, cos(50 degrees).
local MIN_UP = 0.64
-- Heights above the ground at which the way between two cells must be clear, metres.
local CLEAR_HEIGHTS = { 0.7, 1.5 }
-- Room a person needs above the ground, metres.
local HEAD_ROOM = 1.8
-- Seconds of measuring per frame.
local FRAME_BUDGET = 0.006
-- A measurement stops growing at this many cells.
local MAX_CELLS = 30000
-- The collision a person walks on and into.
local COLLISION_GROUP = "PlayerBlocker"
-- How far (metres) a cell may be from navmesh and still count as having it.
local ON_NAVMESH = { 0.1, 0.1, 0.5 }

-- A door link as the game bakes it: this far (metres) either side of the threshold, this radius,
-- navmesh area Door, both ways.
local DOOR_LINK_REACH = 0.2
-- Half the depth (metres) of the strip of floor put in a doorway that has the game's navmesh on both sides.
local DOOR_STRIP = 0.25
local DOOR_LINK_RADIUS = 1
local DOOR_AREA = 10
-- Distances from the threshold (metres) at which the ground either side of a door is looked for,
-- nearest first.
local DOOR_SIDES = { 0.75, 1, 1.25 }
-- Ground further than this (metres) above or below a door's origin is not that door's floor.
local DOOR_GROUND_HEIGHT = 0.4
-- Half the width (metres) of the strip of floor put in a doorway: narrow enough for any door.
local DOOR_STRIP_HALF_WIDTH = 0.25

local SIDES = { { 1, 0 }, { 0, 1 }, { -1, 0 }, { 0, -1 } }

local state = nil

---@return Vector3? position
---@return Vector3? normal
local function cast(x1, y1, z1, x2, y2, z2)
    local hit = editor.interface:RaycastWithASingleGroup(Vector4.new(x1, y1, z1, 1), Vector4.new(x2, y2, z2, 1), COLLISION_GROUP)
    if hit and hit:IsValid() then
        return hit.position, hit.normal
    end
    return nil, nil
end

---Whether the game's navmesh already covers a point.
local function hasNavmesh(x, y, z)
    return Game.GetAINavigationSystem():IsPointOnNavmesh(GetPlayer(), Vector4.new(x, y, z, 1),
        Vector4.new(ON_NAVMESH[1], ON_NAVMESH[2], ON_NAVMESH[3], 1)) == true
end

---Ground a person could stand on at a spot, looked for round a height.
---@return table? ground { x, y, z, nx, ny, nz }
local function groundAt(x, y, z)
    local top = z + 1.2
    local position, normal = cast(x, y, top, x, y, z - 1)
    -- A ray that starts inside something reports a hit where it starts: that spot is in a wall.
    if not position or normal.z < MIN_UP or top - position.z < 0.05 then return nil end
    if math.abs(position.z - z) > DOOR_GROUND_HEIGHT then return nil end

    return { x = x, y = y, z = position.z, nx = normal.x, ny = normal.y, nz = normal.z }
end

---Works a doorway out from a door entity: its middle, the direction through it, and the ground on
---each side. The middle is the entity's origin. The direction through is the one of its two axes
---that has ground to stand on in front and behind; along the other one is the wall.
---@return table? doorway { x, y, z, ax, ay, sides = { ground, ground } }
local function doorway(entity)
    local origin = entity:GetWorldPosition()

    for _, axis in ipairs({ entity:GetWorldForward(), entity:GetWorldRight() }) do
        local length = math.sqrt(axis.x * axis.x + axis.y * axis.y)
        if length > 0.5 then
            local ax, ay = axis.x / length, axis.y / length
            for _, distance in ipairs(DOOR_SIDES) do
                local front = groundAt(origin.x + ax * distance, origin.y + ay * distance, origin.z)
                local back = groundAt(origin.x - ax * distance, origin.y - ay * distance, origin.z)
                if front and back then
                    return { x = origin.x, y = origin.y, z = origin.z, ax = ax, ay = ay, sides = { front, back } }
                end
            end
        end
    end

    return nil
end

---The doors within reach of a point.
local function doorsNear(seed, reach)
    local doors = {}
    local player = GetPlayer()
    local away = player:GetWorldPosition()
    local range = reach + 5 + math.sqrt((away.x - seed.x) ^ 2 + (away.y - seed.y) ^ 2)

    for _, entity in ipairs(player:GetEntitiesAroundObject(range)) do
        if entity:IsA("Door") then
            local position = entity:GetWorldPosition()
            local dx, dy = position.x - seed.x, position.y - seed.y
            if dx * dx + dy * dy <= (reach + 1) ^ 2 and math.abs(position.z - seed.z) <= 6 then
                doors[#doors + 1] = entity
            end
        end
    end

    return doors
end

---Carries the measuring through the doors it reached: a closed door stops the rays, so the ground
---behind it is started from by hand. A door NPCs cannot already path through gets a link.
---@return boolean seeded Whether there is more ground to measure.
local function crossDoors()
    local s = state
    local seeded = false

    navmeshSuggest.last.doors = navmeshSuggest.last.doors + #s.doors
    for _, entity in ipairs(s.doors) do
        local way = doorway(entity)
        if way then
            navmeshSuggest.last.doorways = navmeshSuggest.last.doorways + 1
            local cells, present = {}, 0
            for index, side in ipairs(way.sides) do
                local i, j = math.floor((side.x - s.ox) / STEP + 0.5), math.floor((side.y - s.oy) / STEP + 0.5)
                cells[index] = { i = i, j = j, key = outline.key(i, j) }
                local known = s.cells[cells[index].key]
                if known and math.abs(known.z - side.z) <= STEP_LIMIT then present = present + 1 end
            end

            -- Only a door the measured ground reaches is crossed.
            if present > 0 then
                navmeshSuggest.last.reached = navmeshSuggest.last.reached + 1
                for index, side in ipairs(way.sides) do
                    local cell = cells[index]
                    if not s.cells[cell.key] and cell.i * cell.i + cell.j * cell.j <= s.radiusCells * s.radiusCells then
                        local x, y = s.ox + cell.i * STEP, s.oy + cell.j * STEP
                        local ground = groundAt(x, y, side.z)
                        if ground then
                            s.cells[cell.key] = { i = cell.i, j = cell.j, z = ground.z, nx = ground.nx, ny = ground.ny, nz = ground.nz,
                                covered = s.skipExisting and hasNavmesh(x, y, ground.z) }
                            s.count = s.count + 1
                            s.queue[#s.queue + 1] = cell.key
                            seeded = true
                        end
                    end
                end

                local a, b = way.sides[1], way.sides[2]
                local joined = AINavigationSystem.HasPathFromAtoB(GetPlayer(), Vector4.new(a.x, a.y, a.z, 1), Vector4.new(b.x, b.y, b.z, 1))
                if not joined then
                    navmeshSuggest.last.unjoined = navmeshSuggest.last.unjoined + 1
                    s.doorways[#s.doorways + 1] = way
                end
            end
        end
    end

    s.doors = {}
    return seeded
end

local function edgeKey(a, b)
    if a > b then a, b = b, a end
    return a * 16777216 + b
end

---Measures the four ways out of one cell.
local function expand(k)
    local s = state
    local cell = s.cells[k]
    local ax, ay = s.ox + cell.i * STEP, s.oy + cell.j * STEP

    for _, side in ipairs(SIDES) do
        local ni, nj = cell.i + side[1], cell.j + side[2]
        local nk = outline.key(ni, nj)
        local ek = edgeKey(k, nk)

        if s.edges[ek] == nil and ni * ni + nj * nj <= s.radiusCells * s.radiusCells then
            local bx, by = s.ox + ni * STEP, s.oy + nj * STEP
            local open = true

            for _, height in ipairs(CLEAR_HEIGHTS) do
                if open and cast(ax, ay, cell.z + height, bx, by, cell.z + height) then
                    open = false
                end
            end

            local other = s.cells[nk]
            if open and not other and s.count < MAX_CELLS then
                local position, normal = cast(bx, by, cell.z + HEAD_ROOM - 0.1, bx, by, cell.z - s.maxDrop - 0.3)
                local stands = position ~= nil and normal.z >= MIN_UP
                -- Ground at another height is only a place to stand with room above it.
                if stands and math.abs(position.z - cell.z) > STEP_LIMIT
                    and cast(bx, by, position.z + 0.3, bx, by, position.z + HEAD_ROOM) then
                    stands = false
                end
                if stands then
                    other = { i = ni, j = nj, z = position.z, nx = normal.x, ny = normal.y, nz = normal.z,
                        covered = s.skipExisting and hasNavmesh(bx, by, position.z) }
                    s.cells[nk] = other
                    s.count = s.count + 1
                    s.queue[#s.queue + 1] = nk
                end
            end

            if open and other then
                local drop = math.abs(other.z - cell.z)
                if drop > STEP_LIMIT then
                    open = false
                    if drop <= s.maxDrop then
                        s.ledges[#s.ledges + 1] = { a = k, az = cell.z, b = nk, bz = other.z }
                    end
                end
            else
                open = false
            end

            s.edges[ek] = open
        end
    end
end

---The cells a person's centre can be on that still need navmesh: every way to the eight cells
---round them is open, and the game's navmesh does not cover them. Also the places where such a
---cell sits beside one the navmesh covers.
---@return table kept
---@return table[] joins
---@return integer covered
local function standable(s)
    local kept, joins, covered = {}, {}, 0

    local function open(a, b)
        return s.edges[edgeKey(a, b)] == true
    end

    for k, cell in pairs(s.cells) do
        local ok = true
        for _, side in ipairs(SIDES) do
            ok = ok and open(k, outline.key(cell.i + side[1], cell.j + side[2]))
        end
        for _, di in ipairs({ -1, 1 }) do
            for _, dj in ipairs({ -1, 1 }) do
                local corner = outline.key(cell.i + di, cell.j + dj)
                ok = ok and open(outline.key(cell.i + di, cell.j), corner) and open(outline.key(cell.i, cell.j + dj), corner)
            end
        end

        if ok and cell.covered then
            covered = covered + 1
        elseif ok then
            kept[k] = cell
            for _, side in ipairs(SIDES) do
                local near = s.cells[outline.key(cell.i + side[1], cell.j + side[2])]
                if near and near.covered then
                    -- The far end stands a cell further onto the navmesh when it reaches that far.
                    local far = s.cells[outline.key(cell.i + 2 * side[1], cell.j + 2 * side[2])]
                    local target = (far and far.covered) and far or near
                    joins[#joins + 1] = { a = k, az = cell.z,
                        to = { x = s.ox + target.i * STEP, y = s.oy + target.j * STEP, z = target.z } }
                end
            end
        end
    end

    return kept, joins, covered
end

---Whether one of the floors about to be added comes within a door link's reach of a point.
local function floorNear(floors, point)
    for _, floor in ipairs(floors) do
        local points = floor.points
        local inside = false
        for index, a in ipairs(points) do
            local b = points[index % #points + 1]
            if math.abs((a.z + b.z) / 2 - point.z) <= STEP_LIMIT + 0.5 then
                local ex, ey = b.x - a.x, b.y - a.y
                local length2 = ex * ex + ey * ey
                local t = length2 > 0 and math.max(0, math.min(1, ((point.x - a.x) * ex + (point.y - a.y) * ey) / length2)) or 0
                local dx, dy = point.x - (a.x + ex * t), point.y - (a.y + ey * t)
                if dx * dx + dy * dy <= DOOR_LINK_RADIUS * DOOR_LINK_RADIUS then return true end
                if (a.y > point.y) ~= (b.y > point.y) and point.x < ex * (point.y - a.y) / ey + a.x then
                    inside = not inside
                end
            end
        end
        if inside then return true end
    end

    return false
end

---Adds what joins the two sides of a door. A link lives in the tile of the floor its start stands
---on, and only drawn floor makes a tile. With new floor on either side it is one door link across
---the threshold, as the game bakes it. With the game's navmesh on both sides there is no drawn
---floor to hold a link, so a strip of floor is put in the doorway and linked to each side.
local function addDoor(way, result)
    local a, b = way.sides[1], way.sides[2]
    local function link(from, to)
        result.links[#result.links + 1] = { from = from, to = to, twoWay = true, area = DOOR_AREA, radius = DOOR_LINK_RADIUS }
    end

    if floorNear(result.floors, a) or floorNear(result.floors, b) then
        link({ x = way.x + way.ax * DOOR_LINK_REACH, y = way.y + way.ay * DOOR_LINK_REACH, z = a.z },
            { x = way.x - way.ax * DOOR_LINK_REACH, y = way.y - way.ay * DOOR_LINK_REACH, z = b.z })
        return
    end

    local half = DOOR_STRIP_HALF_WIDTH
    local z = (a.z + b.z) / 2
    local bx, by = -way.ay, way.ax
    local strip = { points = {} }
    for _, corner in ipairs({ { 1, 1 }, { -1, 1 }, { -1, -1 }, { 1, -1 } }) do
        strip.points[#strip.points + 1] = {
            x = way.x + way.ax * DOOR_STRIP * corner[1] + bx * half * corner[2],
            y = way.y + way.ay * DOOR_STRIP * corner[1] + by * half * corner[2],
            z = z
        }
    end
    result.floors[#result.floors + 1] = strip

    local middle = { x = way.x, y = way.y, z = z }
    link(middle, { x = a.x, y = a.y, z = a.z })
    link(middle, { x = b.x, y = b.y, z = b.z })
end

local function finish()
    local s = state
    state = nil
    navmeshSuggest.running = false

    local kept, joins, covered = standable(s)
    navmeshSuggest.last.cells = s.count
    local candidates = {}
    if settings.navmeshFillLinks then
        for _, ledge in ipairs(s.ledges) do candidates[#candidates + 1] = ledge end
        for _, join in ipairs(joins) do candidates[#candidates + 1] = join end
    end

    local result = outline.build(kept, candidates, {
        step = STEP, originX = s.ox, originY = s.oy,
        sameFacing = 0.985, planeTolerance = 0.12,
        minArea = settings.navmeshFillMinArea, simplify = 0.75,
        linkSpacing = 3, twoWayHeight = 1
    })

    if settings.navmeshFillLinks then
        for _, way in ipairs(s.doorways) do addDoor(way, result) end
    end

    if #result.floors == 0 then
        navmeshSuggest.status = covered > 0
            and "This ground already has navmesh, so there was nothing to fill."
            or "Nothing wide enough for a person to walk was found there."
        return
    end

    document.addBatch(result)
    navmeshSuggest.status = string.format("Added %d floors, %d cut-outs and %d links, %d doors joined. Right click removes them.",
        #result.floors, #result.cuts, #result.links, settings.navmeshFillLinks and #s.doorways or 0)
end

---Starts measuring round a point on the ground.
---@param seed table { x, y, z }
function navmeshSuggest.start(seed)
    if not editor.interface then
        navmeshSuggest.status = "The game has not given World Builder its raycasts yet. Walk a step and try again."
        return
    end

    local position, normal = cast(seed.x, seed.y, seed.z + 0.5, seed.x, seed.y, seed.z - 1)
    if not position or normal.z < MIN_UP then
        navmeshSuggest.status = "Click ground a person could stand on."
        return
    end

    local first = outline.key(0, 0)
    state = {
        ox = seed.x, oy = seed.y,
        radiusCells = math.floor(settings.navmeshFillReach / STEP),
        maxDrop = settings.navmeshFillMaxDrop,
        skipExisting = settings.navmeshFillSkipExisting,
        cells = { [first] = { i = 0, j = 0, z = position.z, nx = normal.x, ny = normal.y, nz = normal.z,
            covered = settings.navmeshFillSkipExisting and hasNavmesh(seed.x, seed.y, position.z) } },
        count = 1, edges = {}, ledges = {}, queue = { first }, head = 1,
        doors = doorsNear(seed, settings.navmeshFillReach), doorways = {}
    }
    navmeshSuggest.last = { cells = 0, doors = 0, doorways = 0, reached = 0, unjoined = 0 }
    navmeshSuggest.running = true
    navmeshSuggest.status = "Measuring..."
end

---Stops a measurement and throws it away.
function navmeshSuggest.cancel()
    if state then
        state = nil
        navmeshSuggest.running = false
        navmeshSuggest.status = "Stopped."
    end
end

---Called every frame: measures for a few milliseconds, and adds the result when done.
function navmeshSuggest.tick()
    if not state then return end

    local started = os.clock()
    while state.queue[state.head] and os.clock() - started < FRAME_BUDGET do
        expand(state.queue[state.head])
        state.head = state.head + 1
    end

    -- With the reachable ground measured, the doors it reached are crossed, which can add more.
    if not state.queue[state.head] and #state.doors > 0 then
        crossDoors()
    end

    if state.queue[state.head] then
        navmeshSuggest.status = string.format("Measuring... %.0f square metres so far", state.count * STEP * STEP)
    else
        finish()
    end
end

return navmeshSuggest
