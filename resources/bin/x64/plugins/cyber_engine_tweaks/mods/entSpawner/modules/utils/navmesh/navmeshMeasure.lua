---Measures the ground round a place for a navmesh scan: where floor is missing, what stands on the
---navmesh, the doors and the ladders. The work is done a little at a time.
---
---Cells are on a grid fixed to the world, so a place measures the same wherever the scan is made from.

local document = require("modules/utils/navmesh/navmeshDocument")
local navmeshData = require("modules/utils/navmesh/navmeshData")
local polygon = require("modules/utils/navmesh/navmeshPolygon")
local outline = require("modules/utils/navmesh/navmeshOutline")
local doors = require("modules/utils/navmesh/navmeshDoors")
local ladders = require("modules/utils/navmesh/navmeshLadders")
local builder = require("modules/utils/navmesh/navmeshBuilder")
local solids = require("modules/utils/navmesh/navmeshSolids")
local shapes = require("modules/utils/navmesh/navmeshShapes")
local built = require("modules/utils/navmesh/navmeshBuilt")
local editor = require("modules/utils/editor/editor")

local navmeshMeasure = {}

-- Side of a cell, metres: the width a person needs from a wall.
local STEP = 0.3
-- Outlines are measured on cells this many times finer, this many cells round what they are of.
local FINE = 3
local FINE_STEP, FINE_REACH = STEP / FINE, 2

-- The height between two neighbouring cells a person walks over, metres.
local STEP_LIMIT = 0.4
-- Ground steeper than this is not walkable: the up part of its normal, cos(50 degrees).
local MIN_UP = 0.64
-- Heights above the ground at which the way between two cells must be clear, metres.
local CLEAR_HEIGHTS = { 0.7, 1.5 }
-- Room a person needs above the ground, metres.
local HEAD_ROOM = 1.8
-- How much further (metres) than the scan ladders are looked for: their entity is at the foot, which can be far below.
local LADDER_LOOK = 20
-- The collision a person walks on and into.
local COLLISION_GROUP = "PlayerBlocker"
-- The collision that stands in the way: the same, and loose things such as carts and bins.
local OBSTACLE_GROUP = "VehicleBlocker"
-- What only vehicles have. People are in neither of the two above.
local VEHICLE_GROUP = "Vehicle"
-- What is hit this near (metres) a vehicle's middle can be the vehicle.
local VEHICLE_REACH = 8
-- Vehicles drive on while the ground is measured, so where they are is looked up again this often, seconds.
local MOVERS_AGAIN = 0.25

-- What stands on the navmesh is looked for up to this far over it, and at this height over the
-- floor besides the lowest that counts, metres.
local NAV_TOP, NAV_HEIGHT = 1.5, 1.2
-- Navmesh lies up to this far (metres) above the floor under it.
local NAV_LIFT = 0.8
-- Two neighbouring cells of one navmesh differ in height by less than this, metres.
local NAV_STEP = 0.5
-- Ground has navmesh when some is no further than this below it and above it, metres: the game's
-- goes straight over dips in the ground. Anything solid in between would have hidden the ground.
local COVERED, COVERED_ABOVE = 0.5, 1.2
-- The area of the navmesh that is a layer in the air, and of the low places only the player fits in.
-- What is over or on those is no obstacle.
local DRONES, CROUCHABLE, STAIRS = 16, 2, 15
-- The surface new floor in a building gets: regular.
local INDOORS = 3

-- Floor built over navmesh, such as a house on open ground, is floor and no obstacle up to COVERED above it. It is told from a
-- thing that stands there by its size (square metres), and by neighbouring cells that differ less than this in height, metres.
local RAISED_AREA, RAISED_STEP = 5, 0.06
-- Ground that rises evenly, such as stairs or a hillside: at least and at most this steep, and no cell further than this
-- (metres) off the slope. A seat with a back over it is steeper than the most.
local SLOPE_LEAST, SLOPE_MOST, SLOPE_OFF = 0.2, 1.1, 0.15

-- Floor further above the floor a ray is over than this (metres) is another floor.
local SAME_FLOOR = 0.3

-- A building whose navmesh is to be replaced: one piece of ground under roofs up to ROOF (metres) over it. BUILDING_AREA of it is
-- open floor, which a container has none of. BUILDING_WALLS of the navmesh there is under walls (square metres), and at least
-- BUILDING_SHARE of it: the game's own navmesh goes round the walls of its buildings. A wall is as high as WALL (metres).
-- BUILDING_NAVMESH of the ground there has navmesh: what stands where the game had a thing of its own is the game's.
local ROOF, BUILDING_AREA, BUILDING_WALLS, BUILDING_SHARE, WALL, BUILDING_NAVMESH = 6, 8, 1.5, 0.05, 2.2, 0.7
-- A thing low enough to be ignored gets no floor of its own when it is smaller than THING_AREA (square metres), nothing beside it is
-- higher, and floor lies along at least THING_OPEN of its sides. A step of stairs has the next one beside it.
-- One that is more than EDGE over the floor round it, such as a bed with the shelf behind it, is a thing up to EDGE_AREA.
local THING_AREA, THING_OPEN, EDGE_AREA = 6, 0.4, 10
-- The least a step of a stair takes up, in fine cells. What is smaller leads nowhere.
local TREAD = 15
-- Two fine cells beside each other are on one surface when they differ less than this in height, metres.
local ONE_SURFACE = 0.1
-- How many fine cells each way a plane is laid through, and how far off in height (metres) is past an edge.
local SMOOTH, EDGE = 4, 0.25
-- New floor in a building that is smaller than this (square metres) is left out.
local MIN_ROOM = 1.5
-- How far (in cells) ground is taken on into places that have neither navmesh nor ground, such as the inside of walls.
local INTO_WALLS = 4

-- A ray along a row of cells goes on while the floor rises or falls less than this from its start
-- (metres), for at most this many cells. After a hit it goes on from this far past it.
local SWEEP_RISE, SWEEP_CELLS, SWEEP_SKIP = 0.1, 80, 0.04
-- The rays for this many cells are listed in one go.
local SWEEP_PART = 3000
-- What a ray hits is taken to be this far (metres) past the hit.
local INTO = 0.03
-- What is thicker than this (metres) is not taken for one solid thing.
local THICKEST = 3

-- What is no higher than this (metres) over the navmesh can be the floor itself. The low parts of a thing count with it from
-- EDGE up, when some of it is as high as what counts and no more than this many fine cells from navmesh.
local LOW_PART, TALL_REACH = 0.14, 2
-- They reach no further than this many fine cells from it, and only when this many fine cells of
-- it are there to bring them: past that it is the ground that rises.
local LOW_REACH, TALL_CELLS = 4, 3
-- Lower than this (metres) there is no telling a thing from the floor.
local LEAST_HEIGHT = 0.05

-- How far (in fine cells) past the navmesh's edge a thing is followed.
local NAV_EDGE = 3
-- Less navmesh than this (square metres) under a thing is not worth a cut-out.
local MIN_CUT = 0.25
-- A hole this big (square metres) in what is cut out is a place to stand, and is left.
local MIN_HOLE = 1
-- Fewer sides of fine cells than this are no outline.
local MIN_SIDES = 14
-- How far (in fine cells) a measured step may be off the straight side it belongs to.
local FLOOR_STRAIGHT, CUT_STRAIGHT = 1.5, 1.5
-- The same for the outline of a building, in cells.
local UNDER_STRAIGHT = 1.2
-- A person keeps this many fine cells from what is solid.
local PERSON = 3
-- A cell whose middle is this near (metres) a loaded mesh is blocked by it, on each size of cell.
local SOLID_MARGIN, FINE_MARGIN = 0.15, 0.05

-- Navmesh is missing where there is none this many fine cells from anything solid: the game leaves
-- a little less than that along its walls.
local MISSING = 6
-- From there floor is put as far as this many fine cells towards what is solid.
local MISSING_REACH = 5
-- The least of both, square metres. A hole with navmesh all round it is taken from MIN_HOLE_FLOOR on.
local MIN_MISSING, MIN_FLOOR, MIN_HOLE_FLOOR = 0.2, 1.5, 0.3
-- New floor reaches this many fine cells over the navmesh beside it. What is on the navmesh is left
-- out when it is built, and more than its outline can be off by leaves no slit between the two.
local FLOOR_OVERLAP = 2
-- Ground further than this (metres) under water is no place to stand.
local WADE = 0.05
-- It is taken this many fine cells on in one go.
local RINGS = 8
-- Takes off what of new floor is narrower than this many fine cells each way.
local SPUR = 2

local SIDES = { { 1, 0 }, { 0, 1 }, { -1, 0 }, { 0, -1 } }
local key = outline.key

-- What to add to a cell's key for the cells beside it: across its sides, and all round it.
local SIDE_KEYS, ROUND_KEYS = {}, {}
for di = -1, 1 do
    for dj = -1, 1 do
        local offset = key(di, dj) - key(0, 0)
        if di == 0 or dj == 0 then SIDE_KEYS[#SIDE_KEYS + 1] = offset end
        ROUND_KEYS[#ROUND_KEYS + 1] = offset
    end
end
-- Cells put in groups in one go.
local GROUP_PART = 6000
-- The same for every cell within so many cells, by how many.
local DISC_KEYS = {}

---@param reach integer
---@return integer[]
local function discKeys(reach)
    local offsets = DISC_KEYS[reach]
    if not offsets then
        offsets = {}
        for di = -reach, reach do
            for dj = -reach, reach do
                if di * di + dj * dj <= reach * reach + 1 then offsets[#offsets + 1] = key(di, dj) - key(0, 0) end
            end
        end
        DISC_KEYS[reach] = offsets
    end
    return offsets
end

-- The cells looked at round one for that: as keys, and how far off each is.
local SMOOTH_KEYS, SMOOTH_I, SMOOTH_J = {}, {}, {}
for di = -SMOOTH, SMOOTH, 2 do
    for dj = -SMOOTH, SMOOTH, 2 do
        local index = #SMOOTH_KEYS + 1
        SMOOTH_KEYS[index], SMOOTH_I[index], SMOOTH_J[index] = key(di, dj) - key(0, 0), di, dj
    end
end

local s = nil

---Whether a suggestion was turned down before. The scan fills it in.
---@param item navmeshSuggestion
---@return boolean
function navmeshMeasure.isRejected(item) return false end

---Seconds each step of the last scan took, and the rays it cast.
navmeshMeasure.timing = {}
---What the last scan measured of each roofed place with walls on navmesh, for checks from the console.
navmeshMeasure.roofs = {}
---Set to keep what the next scan measured in `navmeshMeasure.state`, for checks from the console.
navmeshMeasure.keepState = false
---Set to have a scan take the ground as if there was no navmesh, to compare what it makes with the game's own: `truth` on
---each cell is the height of that.
navmeshMeasure.ignoreNavmesh = false

---The first thing solid between two points. What can move and is at a vehicle or a person is not
---part of the place.
---@return Vector4? position
---@return table? hit What the ray met, with its `normal`.
---@param group string? What to look for, what a person walks on and into when left out.
local function cast(x1, y1, z1, x2, y2, z2, group)
    group = group or COLLISION_GROUP
    local from, to, queries, raycast = s.rayFrom, s.rayTo, s.queries, s.raycast
    from.x, from.y, from.z = x1, y1, z1
    to.x, to.y, to.z = x2, y2, z2
    s.rays = s.rays + 1
    local ok, hit = raycast(queries, from, to, group, false, false)
    if not ok then return nil, nil end

    local position = hit.position
    for _, mover in ipairs(s.movers) do
        local dx, dy = position.x - mover.x, position.y - mover.y
        if dx * dx + dy * dy <= VEHICLE_REACH * VEHICLE_REACH and math.abs(position.z - mover.z) < 4 then
            s.rays = s.rays + 1
            local isVehicle, vehicle = raycast(queries, from, to, VEHICLE_GROUP, false, false)
            local at = isVehicle and vehicle.position
            if at and math.abs(at.x - position.x) + math.abs(at.y - position.y) + math.abs(at.z - position.z) < 0.1 then
                s.rays = s.rays + 1
                ok, hit = raycast(queries, from, to, group, true, false)
                if not ok then return nil, nil end
                position = hit.position
            end
            break
        end
    end
    return position, hit
end

---The vehicles near the player.
local function moversAround(reach)
    local movers = {}
    for _, entity in ipairs(GetPlayer():GetEntitiesAroundObject(reach)) do
        if entity:IsA("vehicleBaseObject") then
            local position = entity:GetWorldPosition()
            movers[#movers + 1] = { x = position.x, y = position.y, z = position.z }
        end
    end
    return movers
end

---The navmesh's height at each of a list of cells, as `height` on each that has some within
---`within` metres of the height `at` gives it, or up to `above` metres over it.
local function readHeights(cells, step, within, at, above)
    if #cells == 0 then return end
    local points = {}
    for index, cell in ipairs(cells) do
        points[3 * index - 2], points[3 * index - 1], points[3 * index] = s.ox + cell.i * step, s.oy + cell.j * step, at(cell)
    end
    local heights = Game.WBNavHeights(points, 0)
    for index, cell in ipairs(cells) do
        local height, area = heights[2 * index - 1], heights[2 * index]
        local off = height - at(cell)
        local near = height > -99999 and area ~= DRONES and off >= -within and off <= (above or within)
        if navmeshMeasure.ignoreNavmesh then cell.truth, near = near and height or nil, false end
        cell.height, cell.crouch = near and height or nil, near and area == CROUCHABLE or nil
    end
end

---The cells of a map, as a list.
---@param map table<integer, table>
---@return table[]
local function listOf(map)
    local list = {}
    for _, cell in pairs(map) do list[#list + 1] = cell end
    return list
end

---A step that takes a list bit by bit.
---@param list table[]
---@param count integer How many at once.
---@param run fun(part: table[])
local function inParts(list, count, run)
    local at = 1
    return function()
        if at > #list then return true end
        local part = {}
        for index = at, math.min(at + count - 1, #list) do part[#part + 1] = list[index] end
        at = at + count
        run(part)
        return at > #list
    end
end

---Rays along every row of some cells, both ways. One long ray finds what hundreds of short ones
---would, and where it is to the millimetre.
---@param map table<integer, table> Cells, each with its floor's height as `base`.
---@param step number
---@param heights number[] Above the floor.
---@param onHit fun(x: number, y: number, dx: integer, dy: integer, row: integer, base: number) What was hit, the way the ray went, its row and the height of its floor.
---@param group string? What to look for, what stands in the way when left out.
---@return fun(): boolean step Answers true when every ray is cast.
local function sweep(map, step, heights, onHit, group)
    local runs = {}
    ---Lists the rays along the rows some cells are the start of.
    ---@param starts table[]
    ---@param axis integer
    local function listRuns(starts, axis)
        local di, dj = axis == 1 and 1 or 0, axis == 1 and 0 or 1
        local onward = key(di, dj) - key(0, 0)
        for _, start in ipairs(starts) do
            local at = key(start.i, start.j)
            if not map[at - onward] then
                local first = start
                while first do
                    local last, count = first, 1
                    at = at + onward
                    local following = map[at]
                    while following and count < SWEEP_CELLS and math.abs(following.base - first.base) <= SWEEP_RISE do
                        last, count = following, count + 1
                        at = at + onward
                        following = map[at]
                    end
                    runs[#runs + 1] = { di = di, dj = dj, row = axis == 1 and first.j or first.i, base = (first.base + last.base) / 2,
                        x1 = s.ox + (first.i - di / 2) * step, y1 = s.oy + (first.j - dj / 2) * step,
                        x2 = s.ox + (last.i + di / 2) * step, y2 = s.oy + (last.j + dj / 2) * step }
                    first = following
                end
            end
        end
    end

    local cells = listOf(map)
    local listing = inParts(cells, SWEEP_PART, function(part)
        listRuns(part, 1)
        listRuns(part, 2)
    end)
    local at = 1
    return function()
        if listing then
            if listing() then listing = nil end
            return false
        end
        local run = runs[at]
        if not run then return true end
        at = at + 1
        for index, height in ipairs(heights) do
            local z = run.base + height
            local met = false
            -- A ray that met nothing on its way there has nothing to meet on its way back.
            for way = 1, -1, -2 do
                if way == -1 and not met then break end
                local dx, dy = run.di * way, run.dj * way
                local x, y = way == 1 and run.x1 or run.x2, way == 1 and run.y1 or run.y2
                local ex, ey = way == 1 and run.x2 or run.x1, way == 1 and run.y2 or run.y1
                while (ex - x) * dx + (ey - y) * dy > 0.001 do
                    local hit = cast(x, y, z, ex, ey, z, group or OBSTACLE_GROUP)
                    if not hit then break end
                    met = true
                    onHit(hit.x, hit.y, dx, dy, run.row, run.base, index, way)
                    -- A ray that starts in something stops where it starts.
                    x = math.max(hit.x * dx, x * dx) * dx + SWEEP_SKIP * dx
                    y = math.max(hit.y * dy, y * dy) * dy + SWEEP_SKIP * dy
                    if dx == 0 then x = run.x1 else y = run.y1 end
                end
            end
        end
        return at > #runs
    end
end

---The fine or coarse cell a point is in, as its key.
local function cellKey(x, y, step)
    return key(math.floor((x - s.ox) / step + 0.5), math.floor((y - s.oy) / step + 0.5))
end

---What a sweep marks: the cell just past each hit, when it is one of `map`. From beside stairs a ray hits their side, and the
---floor there is the top of them, with nothing on it.
local function marker(map, step, marks)
    return function(x, y, dx, dy, _, base)
        local k = cellKey(x + dx * INTO, y + dy * INTO, step)
        if map[k] and map[k].base - base <= SAME_FLOOR then marks[k] = map[k] end
    end
end

---Marks what rays go into, and all of it between where they go in and where the ones coming back do: nothing is hit from the
---inside.
---@return function onHit For `sweep`.
local function fillSolid()
    local ins, runRow, runBase, runIndex, runAxis = {}, nil, nil, nil, nil
    return function(x, y, dx, dy, row, base, index, way)
        local axis = dx ~= 0
        if row ~= runRow or base ~= runBase or index ~= runIndex or axis ~= runAxis then
            ins, runRow, runBase, runIndex, runAxis = {}, row, base, index, axis
        end
        s.solid[cellKey(x + dx * INTO, y + dy * INTO, FINE_STEP)] = true
        local at = axis and x or y
        if way == 1 then
            ins[#ins + 1] = at
            return
        end
        local from
        for _, into in ipairs(ins) do
            if into <= at and (not from or into > from) then from = into end
        end
        if not from or at - from > THICKEST then return end
        for along = from + INTO, at - INTO, FINE_STEP do
            s.solid[cellKey(axis and along or x, axis and y or along, FINE_STEP)] = true
        end
    end
end

---The heights over the floor at which something counts.
local function wayHeights()
    local low = s.minHeight + 0.03
    return { low, math.max(low, NAV_HEIGHT) }
end

-- Ground -------------------------------------------------------------------------------------------

---Ground a person could stand on at a cell, looked for round a height.
local function groundAt(i, j, z, below)
    local x, y = s.ox + i * STEP, s.oy + j * STEP
    local position, hit = cast(x, y, z + HEAD_ROOM - 0.1, x, y, z - below)
    if not position then return nil end
    local normal = hit.normal
    if normal.z < MIN_UP then return nil end
    return { i = i, j = j, z = position.z, base = position.z, nx = normal.x, ny = normal.y, nz = normal.z }
end

local function inside(i, j)
    local x, y = s.ox + i * STEP - s.x, s.oy + j * STEP - s.y
    return x * x + y * y <= s.reach * s.reach
end

local function edgeKey(a, b)
    if a > b then a, b = b, a end
    return a * 16777216 + b
end

---The ground there is, walls or not: they are looked for after.
local function floodGround()
    local cell = s.groundQueue[s.groundHead]
    if not cell then return true end
    s.groundHead = s.groundHead + 1

    for _, side in ipairs(SIDES) do
        local i, j = cell.i + side[1], cell.j + side[2]
        local k = key(i, j)
        if not s.ground[k] and inside(i, j) then
            local there = groundAt(i, j, cell.z, 1)
            if there and math.abs(there.z - cell.z) <= STEP_LIMIT then
                s.ground[k] = there
                s.groundQueue[#s.groundQueue + 1] = there
            end
        end
    end
    return false
end

---Whether a person can walk from a cell to the one beside it.
local function linked(a, b)
    local one, two = s.ground[a], s.ground[b]
    return one ~= nil and two ~= nil and math.abs(one.z - two.z) <= STEP_LIMIT and not s.walls[edgeKey(a, b)]
end

---The part of the ground that can be walked to, doors included.
local function reachGround()
    local queue, head = { s.startKey }, 1
    s.cells = { [s.startKey] = s.ground[s.startKey] }

    while true do
        while queue[head] do
            local k = queue[head]
            local cell = s.ground[k]
            head = head + 1
            for _, side in ipairs(SIDES) do
                local nk = key(cell.i + side[1], cell.j + side[2])
                if not s.cells[nk] and linked(k, nk) then
                    s.cells[nk] = s.ground[nk]
                    queue[#queue + 1] = nk
                end
            end
        end

        -- A closed door is a wall like any other: what is behind one that was reached goes on from there.
        local more = false
        for _, door in ipairs(s.doors) do
            for _, sides in ipairs({ { door.front, door.back }, { door.back, door.front } }) do
                local here, there = cellKey(sides[1].x, sides[1].y, STEP), cellKey(sides[2].x, sides[2].y, STEP)
                if s.cells[here] and s.ground[there] and not s.cells[there] then
                    s.cells[there] = s.ground[there]
                    queue[#queue + 1] = there
                    more = true
                end
            end
        end
        if not more then return end
    end
end

-- Navmesh ------------------------------------------------------------------------------------------

---Lists the cells to read the navmesh at: every one, at the ground's height or the player's.
local function listNavmesh()
    local list = {}
    local span = math.ceil(s.reach / STEP) + 1
    local ci, cj = math.floor((s.x - s.ox) / STEP + 0.5), math.floor((s.y - s.oy) / STEP + 0.5)
    for i = ci - span, ci + span do
        for j = cj - span, cj + span do
            if inside(i, j) then
                local ground = s.ground[key(i, j)]
                list[#list + 1] = { i = i, j = j, z = ground and ground.z or s.z }
            end
        end
    end
    return list
end

local function keepNavmesh(cells)
    if navmeshMeasure.keepState then
        s.asked = s.asked or {}
        for _, cell in ipairs(cells) do s.asked[#s.asked + 1] = cell end
    end
    for _, cell in ipairs(cells) do
        if cell.height then
            s.nav[key(cell.i, cell.j)] = { i = cell.i, j = cell.j, z = cell.height, crouch = cell.crouch, nx = 0, ny = 0, nz = 1 }
            s.navList[#s.navList + 1] = s.nav[key(cell.i, cell.j)]
        end
    end
end

---The navmesh goes on over ramps and stairs, past the heights it was looked for at.
local function growNavmesh()
    local list, asked = {}, {}
    for index = s.grownFrom, #s.navList do
        local cell = s.navList[index]
        for _, side in ipairs(SIDES) do
            local i, j = cell.i + side[1], cell.j + side[2]
            local k = key(i, j)
            if not s.nav[k] and not asked[k] and inside(i, j) then
                asked[k] = true
                list[#list + 1] = { i = i, j = j, z = cell.z }
            end
        end
    end
    s.grownFrom = #s.navList + 1
    readHeights(list, STEP, NAV_STEP, function(cell) return cell.z end)
    keepNavmesh(list)
    return s.grownFrom > #s.navList
end

---What is under, or standing on, each cell of navmesh.
local function readTop(cell)
    local x, y = s.ox + cell.i * STEP, s.oy + cell.j * STEP
    local hit = cast(x, y, cell.z + NAV_TOP, x, y, cell.z - NAV_LIFT - 0.2)
    cell.top = hit and hit.z - cell.z or nil
end

---Whether the navmesh at a cell is a floor that was drawn. It lies on what it was drawn on, and the ground beside something
---raised is no part of that.
local function isDrawn(cell)
    local x, y = s.ox + cell.i * STEP, s.oy + cell.j * STEP
    for _, floor in ipairs(s.drawn) do
        if cell.z > floor.low - SAME_FLOOR and cell.z < floor.high + SAME_FLOOR and polygon.contains(floor.points, x, y) then return true end
    end
    return false
end

---The floors that were drawn, and between which heights each lies.
local function listDrawn()
    local list = {}
    for _, shape in ipairs(document.shapes) do
        if shape.kind == "floor" and not shape.off and not navmeshData.onlyChanges(shape) then
            local low, high = math.huge, -math.huge
            for _, point in ipairs(shape.points) do low, high = math.min(low, point.z), math.max(high, point.z) end
            list[#list + 1] = { points = shape.points, low = low, high = high, stairs = shape.surface == STAIRS }
        end
    end
    return list
end

---Finds the large level floors under the navmesh, and those that were built a little over it: `raised` on each of their cells
---is how far over it they are. Beside a step, each side has its own.
local function findRaised()
    local function isOver(cell)
        return cell and cell.top and cell.top <= COVERED and not cell.crouch
    end

    local seen = {}
    for _, first in ipairs(s.navList) do
        if isOver(first) and not seen[first] then
            local sheet, head = { first }, 1
            seen[first] = true
            while sheet[head] do
                local cell = sheet[head]
                head = head + 1
                for _, side in ipairs(SIDES) do
                    local near = s.nav[key(cell.i + side[1], cell.j + side[2])]
                    if isOver(near) and not seen[near] and math.abs(near.z + near.top - cell.z - cell.top) <= RAISED_STEP then
                        seen[near] = true
                        sheet[#sheet + 1] = near
                    end
                end
            end
            if #sheet * STEP * STEP >= RAISED_AREA then
                for _, cell in ipairs(sheet) do cell.raised = cell.top > LEAST_HEIGHT and cell.top or math.min(cell.top, 0) end
            end
        end
    end
end

---Finds the ground that rises evenly round each cell: `slope` is its height there and how much it rises a cell each way.
---@param cells table[]
local function findSlopes(cells)
    for _, cell in ipairs(cells) do
        cell.slope = nil
        if cell.top and not cell.raised then
            local round, n = {}, 0
            local si, sj, sz, sii, sjj, sij, siz, sjz = 0, 0, 0, 0, 0, 0, 0, 0
            for di = -1, 1 do
                for dj = -1, 1 do
                    local near = s.nav[key(cell.i + di, cell.j + dj)]
                    local z = near and near.top and near.z + near.top - cell.z
                    if z and math.abs(z - cell.top) <= 2 * SLOPE_MOST * STEP then
                        n = n + 1
                        round[n] = { di, dj, z }
                        si, sj, sz = si + di, sj + dj, sz + z
                        sii, sjj, sij, siz, sjz = sii + di * di, sjj + dj * dj, sij + di * dj, siz + di * z, sjz + dj * z
                    end
                end
            end
            local ii, jj, ij = sii - si * si / n, sjj - sj * sj / n, sij - si * sj / n
            local iz, jz, det = siz - si * sz / n, sjz - sj * sz / n, ii * jj - ij * ij
            if n >= 6 and det > 0.5 then
                local a, b = (iz * jj - jz * ij) / det, (jz * ii - iz * ij) / det
                local z = (sz - a * si - b * sj) / n
                local steep, isEven = math.sqrt(a * a + b * b) / STEP, true
                for _, near in ipairs(round) do isEven = isEven and math.abs(z + a * near[1] + b * near[2] - near[3]) <= SLOPE_OFF end
                if isEven and steep >= SLOPE_LEAST and steep <= SLOPE_MOST then cell.slope = { cell.z + z, a, b } end
            end
        end
    end
end

---How far the floor is from the navmesh at each cell: that of the nearest large floor or slope, or the lowest found close by, so
---that what stands on the floor is not taken for it. Then what stands on it. Where the floor round a cell is level, `floor` is its
---height: the navmesh over a level floor can have a hump in it. A floor further off is another storey's, and on stairs a cell
---that shows its own ground does not go by the floor at their foot.
---@param cells table[]
local function findFloors(cells)
    for _, cell in ipairs(cells) do
        local low, isSlope = cell.raised, false
        cell.floor = nil
        if not low then
            local nearest = math.huge
            for di = -2, 2 do
                for dj = -2, 2 do
                    local near = s.nav[key(cell.i + di, cell.j + dj)]
                    local distance = di * di + dj * dj
                    if near and near.raised and (distance < nearest or distance == nearest and near.z + near.raised < cell.z + low) then
                        local off = near.z + near.raised - cell.z
                        local isOwn = cell.top and cell.top <= 0 and math.abs(cell.top - off) > EDGE
                        if off >= -NAV_LIFT and off <= LOW_PART and not isOwn then low, nearest, isSlope = off, distance, false end
                    elseif near and near.slope and distance < nearest then
                        local off = near.slope[1] - near.slope[2] * di - near.slope[3] * dj - cell.z
                        if off >= -NAV_LIFT and off <= EDGE then low, nearest, isSlope = off, distance, true end
                    end
                end
            end
        end
        if low then
            cell.floor = not isSlope and cell.z + low or nil
        else
            local lowest, highest = math.huge, -math.huge
            for di = -2, 2 do
                for dj = -2, 2 do
                    local near = s.nav[key(cell.i + di, cell.j + dj)]
                    local level = near and near.top and near.top <= LOW_PART and math.abs(near.z - cell.z) <= NAV_LIFT and math.min(near.top, 0)
                    if level then
                        low = math.min(low or level, level)
                        lowest, highest = math.min(lowest, near.z + near.top), math.max(highest, near.z + near.top)
                    end
                end
            end
            if low and highest - lowest <= RAISED_STEP then cell.floor, low = lowest, lowest - cell.z end
            -- The navmesh can be further over the ground beside a cell than at it, and no floor is under all the ground there is.
            if low then low = math.max(low, math.min(lowest - cell.z, 0)) end
        end
        cell.low = math.max(low or 0, -NAV_LIFT)
        if isDrawn(cell) then cell.low, cell.floor = 0, nil end
        cell.base = cell.z + cell.low
        if cell.top and not cell.crouch and cell.top > cell.low + s.minHeight then s.blocked[key(cell.i, cell.j)] = cell end
    end
end

-- Loaded meshes ------------------------------------------------------------------------------------

-- What World Builder loads that is part of the place: people and vehicles are not.
local KINDS = { "^mesh/", "^physics/", "^entity/entityTemplate$", "^entity/device$" }
-- Ground this near (metres) the sides of stairs is under them.
local STAIR_SIDES = 0.35

---What is loaded in World Builder within reach, the nearest first.
local function loadedElements()
    local list = {}
    for _, entry in pairs(editor.spawnedUI.paths) do
        local element = entry.ref
        local spawnable = element and element.spawnable
        local fits = false
        for _, kind in ipairs(KINDS) do fits = fits or (spawnable ~= nil and spawnable.modulePath ~= nil and spawnable.modulePath:find(kind) ~= nil) end
        if fits and spawnable.spawned and element.visible ~= false and not element.hiddenByParent then
            local x0, x1, y0, y1 = spawnable.position.x, spawnable.position.x, spawnable.position.y, spawnable.position.y
            for _, corner in ipairs(solids.box(spawnable) or {}) do
                x0, x1, y0, y1 = math.min(x0, corner.x), math.max(x1, corner.x), math.min(y0, corner.y), math.max(y1, corner.y)
            end
            local dx, dy = math.max(x0 - s.x, 0, s.x - x1), math.max(y0 - s.y, 0, s.y - y1)
            local distance = dx * dx + dy * dy
            if distance <= (s.reach + 1) ^ 2 then list[#list + 1] = { element = element, distance = distance } end
        end
    end
    table.sort(list, function(a, b) return a.distance < b.distance end)
    for index, item in ipairs(list) do list[index] = item.element end
    return list
end

---Waits for the plugin, then goes on with what it found.
---@param run fun(values: number[], at: integer)
local function answered(run)
    return function()
        local values, at = shapes.answer(s.job)
        if not values then return false end
        run(values, at)
        return true
    end
end

---The places to walk on what is loaded that have no navmesh yet.
local function findBuilt()
    for _, floor in ipairs(s.drawn) do s.sheets[#s.sheets + 1] = built.sheet(floor.points, floor.stairs) end
    s.job = shapes.gather(s.elements)
    if not shapes.findSurfaces(s.job) then return nil end

    local choose = nil
    local place = { x = s.x, y = s.y, reach = s.reach, isRejected = navmeshMeasure.isRejected, groundAt = function(x, y)
        local ground = s.ground[cellKey(x, y, STEP)]
        return ground and ground.z
    end }
    local wait = answered(function(values, at) choose = built.choose(shapes.surfacesOf(values, at, s.job.places), place, s.built) end)
    return function()
        if not choose then
            wait()
            return false
        end
        return choose()
    end
end

---Finds which cells what is loaded stands on. Ground under new stairs and floors is left out.
---@param list table[] Cells.
---@param step number
---@param top number
---@param baseOf fun(cell: table): number
---@param onHit fun(cell: table, tall: boolean)
local function meshCells(list, step, top, baseOf, onHit)
    if #s.job.paths == 0 then return nil end
    local asked, cells = {}, {}
    for _, cell in ipairs(list) do
        local x, y, base = s.ox + cell.i * step, s.oy + cell.j * step, baseOf(cell)
        local under, stand = built.over(s.sheets, x, y, base, STAIR_SIDES)
        if not under then
            asked[#asked + 1] = cell
            cells[#cells + 1], cells[#cells + 2], cells[#cells + 3] = x, y, stand
        end
    end
    if not shapes.findBlocked(s.job, cells, step, s.lowPart, s.minHeight, top) then return nil end
    return answered(function(values, at)
        for index, cell in ipairs(asked) do
            local found = values[at + index]
            if found and found > 0 then onHit(cell, found == 2) end
        end
    end)
end

---Takes off what rays found on ground that is under something to walk on.
local function withoutUnder(cells, map, step)
    for k in pairs(cells) do
        local cell = map[k]
        if cell and built.over(s.sheets, s.ox + cell.i * step, s.oy + cell.j * step, cell.base, STAIR_SIDES) then cells[k] = nil end
    end
end

---Marks the navmesh a mesh loaded in World Builder stands on, and keeps its outline for the rest.
local function testSolid(solid)
    local x0, x1, y0, y1, z0, z1 = math.huge, -math.huge, math.huge, -math.huge, math.huge, -math.huge
    for _, corner in ipairs(solid) do
        x0, x1 = math.min(x0, corner.x), math.max(x1, corner.x)
        y0, y1 = math.min(y0, corner.y), math.max(y1, corner.y)
        z0, z1 = math.min(z0, corner.z), math.max(z1, corner.z)
    end

    -- The floor it stands over, and between which heights.
    local under, low, high = {}, math.huge, -math.huge
    for i = math.floor((x0 - s.ox) / STEP), math.ceil((x1 - s.ox) / STEP) do
        for j = math.floor((y0 - s.oy) / STEP), math.ceil((y1 - s.oy) / STEP) do
            local nav, ground = s.nav[key(i, j)], s.cells[key(i, j)]
            local base = nav and nav.base or ground and ground.z
            if base and z1 > base + s.lowPart and z0 < base + NAV_TOP then
                if nav and not nav.crouch then under[#under + 1] = nav end
                low, high = math.min(low, base), math.max(high, base)
            end
        end
    end
    if high < low then return end

    local all = solids.slice(solid, low + s.lowPart, high + NAV_TOP)
    if not all then return end
    local hull = solids.slice(solid, low + s.minHeight, high + NAV_TOP)
    s.hulls[#s.hulls + 1] = { hull = hull, all = all, x0 = x0, x1 = x1, y0 = y0, y1 = y1 }
    for _, cell in ipairs(hull and under or {}) do
        if solids.inside(hull, s.ox + cell.i * STEP, s.oy + cell.j * STEP, SOLID_MARGIN) then
            s.blocked[key(cell.i, cell.j)] = cell
        end
    end
end

---Runs over the fine cells each loaded mesh is on.
---@param run fun(k: integer, tall: boolean)
local function hullCells(run)
    for _, item in ipairs(s.hulls) do
        for i = math.floor((item.x0 - s.ox) / FINE_STEP), math.ceil((item.x1 - s.ox) / FINE_STEP) do
            for j = math.floor((item.y0 - s.oy) / FINE_STEP), math.ceil((item.y1 - s.oy) / FINE_STEP) do
                local x, y = s.ox + i * FINE_STEP, s.oy + j * FINE_STEP
                if item.hull and solids.inside(item.hull, x, y, FINE_MARGIN) then
                    run(key(i, j), true)
                elseif solids.inside(item.all, x, y, FINE_MARGIN) then
                    run(key(i, j), false)
                end
            end
        end
    end
end

---Splits cells into groups that touch, some cells at a time.
---@param cells table<integer, table>
---@param diagonal boolean
---@param rise number?
---@return fun(): boolean step Answers true when they are all in one.
---@return table[] groups Each a list of keys.
---@return table<integer, integer> groupOf The group each cell is in.
local function groupsInParts(cells, diagonal, rise)
    local seen, groups = {}, {}
    local offsets = diagonal and ROUND_KEYS or SIDE_KEYS
    local count = #offsets
    local order, at, group, head, tail

    return function()
        if not order then
            order, at = outline.inOrder(cells), 1
            return order[1] == nil
        end
        for _ = 1, GROUP_PART do
            if group and head <= tail then
                local from = group[head]
                local z = cells[from].z
                head = head + 1
                for index = 1, count do
                    local k = from + offsets[index]
                    if not seen[k] then
                        local cell = cells[k]
                        if cell and (not rise or math.abs(cell.z - z) <= rise) then
                            seen[k] = #groups
                            tail = tail + 1
                            group[tail] = k
                        end
                    end
                end
            else
                local first = order[at]
                if not first then return true end
                at = at + 1
                if not seen[first] then
                    group, head, tail = { first }, 1, 1
                    groups[#groups + 1] = group
                    seen[first] = #groups
                end
            end
        end
        return false
    end, groups, seen
end

---Splits cells into groups that touch.
---@param diagonal boolean Cells that only touch at a corner count.
---@param rise number? Cells that differ more than this in height, metres, do not touch.
---@return table[] groups Each a list of keys.
local function groupsOf(cells, diagonal, rise)
    local step, groups = groupsInParts(cells, diagonal, rise)
    while not step() do end
    return groups
end

-- Buildings ----------------------------------------------------------------------------------------

---Lists every cell in reach that is on or beside ground or navmesh, with the height of its floor.
local function listIndoors()
    local list, all = {}, {}
    local function add(i, j, z)
        local k = key(i, j)
        if not all[k] and inside(i, j) then
            all[k] = { i = i, j = j, z = z }
            list[#list + 1] = all[k]
        end
    end
    for _, cell in pairs(s.nav) do add(cell.i, cell.j, cell.base) end
    for _, cell in pairs(s.ground) do add(cell.i, cell.j, cell.z) end
    local from = 1
    for _ = 1, INTO_WALLS do
        local last = #list
        for index = from, last do
            local cell = list[index]
            for _, side in ipairs(SIDES) do add(cell.i + side[1], cell.j + side[2], cell.z) end
        end
        from = last + 1
    end
    return list
end

---Notes whether a cell is under a roof, and whether it is a wall on navmesh.
local function testIndoors(cell)
    local x, y = s.ox + cell.i * STEP, s.oy + cell.j * STEP
    if not cast(x, y, cell.z + s.minHeight, x, y, cell.z + ROOF) then return end
    local k = key(cell.i, cell.j)
    local nav = s.nav[k]
    cell.wall = nav ~= nil and not nav.crouch and s.blocked[k] ~= nil and cast(x, y, cell.z + WALL, x, y, cell.z + WALL - 0.2) ~= nil
    s.roofed[k] = cell
end

---The outlines of a group of fine cells, as grid corners. A cut-out cannot have a hole, so a group
---round a place to stand, such as the walls of a room, is cut in two across it.
---@param step number? Side of a cell, metres: a fine one's when left out.
local function outlinesOf(cells, depth, step)
    local outer = {}
    local square = (step or FINE_STEP) ^ 2
    for _, loop in ipairs(outline.loops(cells)) do
        if loop.area > 0 then
            outer[#outer + 1] = loop.points
        elseif -loop.area * square >= MIN_HOLE and depth < 8 then
            local middle = 0
            for _, point in ipairs(loop.points) do middle = middle + point[1] / #loop.points end
            local low, high = {}, {}
            for k, cell in pairs(cells) do
                if cell.i < middle then low[k] = cell else high[k] = cell end
            end
            local both = outlinesOf(low, depth + 1, step)
            for _, points in ipairs(outlinesOf(high, depth + 1, step)) do both[#both + 1] = points end
            return both
        end
    end
    return outer
end

---The outline of the navmesh under a building, its sides laid straight.
---@param cells table<integer, table>
---@param z number The height where there is no navmesh by a corner.
---@return table[] pieces Each { points, under }.
local function underOf(cells, z)
    local under = {}
    for _, loop in ipairs(outlinesOf(cells, 0, STEP)) do
        local points = {}
        for index, point in ipairs(outline.fit(loop, UNDER_STRAIGHT)) do
            local best, bestDistance = z, math.huge
            local ci, cj = math.floor(point[1]), math.floor(point[2])
            for di = -4, 4 do
                for dj = -4, 4 do
                    local nav = s.nav[key(ci + di, cj + dj)]
                    if nav and di * di + dj * dj < bestDistance then best, bestDistance = nav.z, di * di + dj * dj end
                end
            end
            points[index] = { x = s.ox + (point[1] - 0.5) * STEP, y = s.oy + (point[2] - 0.5) * STEP, z = best }
        end
        if #points >= 3 then under[#under + 1] = { points = points, under = true } end
    end
    return under
end

---Finds the buildings whose navmesh is to be replaced: each cell of one in `s.region`, and what is known of each in `s.buildings`.
local function findBuildings()
    -- The cells along the edge of a building are in `s.rim`: which part of them is in it, its outline tells.
    s.region, s.rim, s.buildings, navmeshMeasure.clipped, navmeshMeasure.roofs = {}, {}, {}, false, {}
    local edge = (s.reach - 2 * STEP) ^ 2

    for _, group in ipairs(groupsOf(s.roofed, true)) do
        local walls, clipped = 0, false
        for _, k in ipairs(group) do
            local cell = s.roofed[k]
            if cell.wall then walls = walls + 1 end
            clipped = clipped or (s.ox + cell.i * STEP - s.x) ^ 2 + (s.oy + cell.j * STEP - s.y) ^ 2 > edge
        end
        local onNav, open = 0, 0
        for _, k in ipairs(group) do
            onNav = onNav + (s.nav[k] and 1 or 0)
            open = open + (s.ground[k] and not s.blocked[k] and 1 or 0)
        end
        local isBuilding = open * STEP * STEP >= BUILDING_AREA and walls >= BUILDING_SHARE * onNav and walls * STEP * STEP >= BUILDING_WALLS
            and onNav >= BUILDING_NAVMESH * #group
        if walls > 0 then
            local middle = s.roofed[group[1]]
            table.insert(navmeshMeasure.roofs, { x = s.ox + middle.i * STEP, y = s.oy + middle.j * STEP, area = #group * STEP * STEP, navmesh = onNav * STEP * STEP,
                walls = walls * STEP * STEP, open = open * STEP * STEP, clipped = clipped, isBuilding = isBuilding })
        end
        if isBuilding then
            if clipped then
                -- Half a building is no building: it gets the changes anything else does.
                navmeshMeasure.clipped = true
            else
                -- A cell more all round, so that nobody walks with half of them in its outside walls.
                local cells, under = {}, 0
                for _, k in ipairs(group) do
                    local cell = s.roofed[k]
                    for di = -1, 1 do
                        for dj = -1, 1 do
                            local nk = key(cell.i + di, cell.j + dj)
                            cells[nk] = cells[nk] or s.roofed[nk] or { i = cell.i + di, j = cell.j + dj, z = cell.z }
                        end
                    end
                    if s.nav[k] then under = under + 1 end
                end
                local x, y, z = 0, 0, 0
                for _, k in ipairs(group) do
                    local cell = s.roofed[k]
                    x, y, z = x + cell.i / #group, y + cell.j / #group, z + cell.z / #group
                end
                local building = { cells = cells, x = s.ox + x * STEP, y = s.oy + y * STEP, z = z, area = under * STEP * STEP, floors = {}, cuts = {}, doors = {} }
                if not navmeshMeasure.isRejected({ kind = "building", x = building.x, y = building.y, z = building.z }) then
                    building.under = underOf(cells, z)
                    s.buildings[#s.buildings + 1] = building
                    for k in pairs(cells) do s.region[k] = s.region[k] or building end
                    for _, cell in pairs(cells) do
                        local isEdge = false
                        for _, side in ipairs(SIDES) do isEdge = isEdge or not cells[key(cell.i + side[1], cell.j + side[2])] end
                        for di = isEdge and -2 or 0, isEdge and 2 or -1 do
                            for dj = -2, 2 do s.rim[key(cell.i + di, cell.j + dj)] = building end
                        end
                    end
                end
            end
        end
    end
    for k in pairs(s.region) do s.blocked[k] = nil end
end

---The building a fine cell is in, nil for none.
local function buildingOf(i, j)
    local k = key(math.floor((i + 1) / FINE), math.floor((j + 1) / FINE))
    local building = s.rim[k]
    if not building then return s.region[k] end

    for _, piece in ipairs(building.under) do
        if polygon.contains(piece.points, s.ox + i * FINE_STEP, s.oy + j * FINE_STEP) then return building end
    end
    return nil
end

-- What stands on the navmesh, closer ---------------------------------------------------------------

---Lists the fine cells round everything that is blocked.
local function listFine()
    local coarse = {}
    for _, cell in pairs(s.blocked) do
        for di = -FINE_REACH, FINE_REACH do
            for dj = -FINE_REACH, FINE_REACH do
                local i, j = cell.i + di, cell.j + dj
                local k = key(i, j)
                coarse[k] = s.nav[k] or coarse[k] or { i = i, j = j, z = cell.z, low = cell.low, floor = cell.floor }
            end
        end
    end

    local list = {}
    for _, cell in pairs(coarse) do
        for a = -1, 1 do
            for b = -1, 1 do
                list[#list + 1] = { i = FINE * cell.i + a, j = FINE * cell.j + b, z = cell.z, low = cell.low, floor = cell.floor }
            end
        end
    end
    return list
end

---Keeps the fine cells that have navmesh or are just outside it: what stands further off than
---that is nothing to the navmesh. Its edge runs straight where the navmesh's does.
local function nearNavmesh(cells)
    for _, cell in ipairs(cells) do
        if cell.height then
            cell.z, cell.nav = cell.height, not cell.crouch
            for di = -NAV_EDGE, NAV_EDGE do
                for dj = -NAV_EDGE, NAV_EDGE do
                    if di * di + dj * dj <= NAV_EDGE * NAV_EDGE + 1 then s.near[key(cell.i + di, cell.j + dj)] = true end
                end
            end
        end
    end
end

local function trimFine()
    local near = s.near

    local kept = {}
    for _, cell in ipairs(s.fineList) do
        local k = key(cell.i, cell.j)
        if near[k] and not s.fine[k] then
            cell.base = cell.floor or cell.z + cell.low
            s.fine[k] = cell
            kept[#kept + 1] = cell
        end
    end
    s.fineList = kept

    hullCells(function(k, tall)
        if s.fine[k] and not s.fine[k].crouch then (tall and s.marks or s.lows)[k] = s.fine[k] end
    end)
end

local function testFine(cell)
    local x, y = s.ox + cell.i * FINE_STEP, s.oy + cell.j * FINE_STEP
    local k = key(cell.i, cell.j)
    if s.marks[k] or cell.crouch then return end
    local hit = cast(x, y, cell.z + NAV_TOP, x, y, cell.base + s.lowPart, OBSTACLE_GROUP)
    if hit then (hit.z > cell.base + s.minHeight and s.marks or s.lows)[k] = cell end
end

---Whether navmesh at a height is the ground's at another.
local function covers(height, z)
    return height >= z - COVERED and height <= z + COVERED_ABOVE
end

---Adds the low parts joined to what is blocked, such as the pallet under a stack of crates.
local function addLowParts()
    local tall = {}
    for k, cell in pairs(s.marks) do
        for di = -TALL_REACH, TALL_REACH do
            for dj = -TALL_REACH, TALL_REACH do
                local other = s.fine[key(cell.i + di, cell.j + dj)]
                -- A wall the game's navmesh already keeps clear of brings nothing with it.
                if other and other.nav then tall[k] = cell end
            end
        end
    end

    for _, group in ipairs(groupsOf(tall, true)) do
        local edge = #group >= TALL_CELLS and group or {}
        for _ = 1, LOW_REACH do
            local ring = {}
            for _, k in ipairs(edge) do
                local cell = s.fine[k]
                for _, side in ipairs(SIDES) do
                    local nk = key(cell.i + side[1], cell.j + side[2])
                    if s.lows[nk] and not s.marks[nk] then
                        s.marks[nk] = s.lows[nk]
                        ring[#ring + 1] = nk
                    end
                end
            end
            edge = ring
        end
    end
end

-- Missing floor, closer ----------------------------------------------------------------------------

---The cut-outs in the open file, each with the box round it.
local function drawnCuts()
    local cuts = {}
    for _, shape in ipairs(document.shapes) do
        if shape.kind == "cut" and not shape.off and not shape.under then
            local cut = { points = shape.points, x0 = math.huge, x1 = -math.huge, y0 = math.huge, y1 = -math.huge, z = 0 }
            for _, point in ipairs(shape.points) do
                cut.x0, cut.x1 = math.min(cut.x0, point.x), math.max(cut.x1, point.x)
                cut.y0, cut.y1 = math.min(cut.y0, point.y), math.max(cut.y1, point.y)
                cut.z = cut.z + point.z / #shape.points
            end
            cuts[#cuts + 1] = cut
        end
    end
    return cuts
end

---Whether a point is in one of some cut-outs.
local function inCut(cuts, x, y, z)
    for _, cut in ipairs(cuts) do
        if x >= cut.x0 and x <= cut.x1 and y >= cut.y0 and y <= cut.y1 and math.abs(z - cut.z) <= 2 then
            local inside, b = false, cut.points[#cut.points]
            for _, a in ipairs(cut.points) do
                if (a.y > y) ~= (b.y > y) and x < (b.x - a.x) * (y - a.y) / (b.y - a.y) + a.x then inside = not inside end
                b = a
            end
            if inside then return true end
        end
    end
    return false
end

local function underWater(cell)
    local x, y = s.ox + cell.i * STEP, s.oy + cell.j * STEP
    s.rays = s.rays + 1
    return (s.queries:SyncRaycastByCollisionGroup(Vector4.new(x, y, cell.z + 4, 1), Vector4.new(x, y, cell.z + WADE, 1), "Water", false, false)) == true
end

---Notes the cells where there is ground a person could stand on and no navmesh, and those round them.
---@param cells table[]
local function nearMissing(cells)
    local near = s.nearFloor
    for _, cell in ipairs(cells) do
        local k = key(cell.i, cell.j)
        local nav = s.nav[k]
        if not nav or s.region[k] or s.rim[k] or not covers(nav.z, cell.z) then
            local clear = not underWater(cell)
            for _, side in ipairs(SIDES) do
                clear = clear and linked(k, key(cell.i + side[1], cell.j + side[2]))
            end
            if clear then
                for di = -FINE_REACH, FINE_REACH do
                    for dj = -FINE_REACH, FINE_REACH do
                        local nk = key(cell.i + di, cell.j + dj)
                        -- A cell that is partly solid counts as ground too: its fine cells tell which part.
                        near[nk] = s.cells[nk] or near[nk] or { i = cell.i + di, j = cell.j + dj, nx = cell.nx, ny = cell.ny, nz = cell.nz,
                            z = cell.z - (cell.nx * di + cell.ny * dj) * STEP / cell.nz }
                    end
                end
            end
        end
    end
end

---Lists the fine cells of those.
---@param cells table[]
local function listFloor(cells)
    for _, cell in ipairs(cells) do
        for a = -1, 1 do
            for b = -1, 1 do
                local i, j = FINE * cell.i + a, FINE * cell.j + b
                local z = cell.z - (cell.nx * a + cell.ny * b) * FINE_STEP / cell.nz
                if not inCut(s.drawnCuts, s.ox + i * FINE_STEP, s.oy + j * FINE_STEP, z) then
                    local fine = { i = i, j = j, nx = cell.nx, ny = cell.ny, nz = cell.nz, z = z, base = z }
                    s.floorList[#s.floorList + 1], s.floor[key(i, j)] = fine, fine
                end
            end
        end
    end
end

---The cells over a drop, without the ones at its edge. A gap in the floor of up to two cells is no drop.
local function wideDrops()
    local drops, floor = {}, s.floor
    for _, cell in ipairs(s.floorList) do
        if cell.void then
            local k, all = key(cell.i, cell.j), true
            for _, offset in ipairs(SIDE_KEYS) do
                local near = floor[k + offset]
                all = all and near ~= nil and near.void
            end
            if all then drops[k] = cell end
        end
    end
    return drops
end

local function testFloor(cell)
    local x, y = s.ox + cell.i * FINE_STEP, s.oy + cell.j * FINE_STEP
    local hit, ray = cast(x, y, cell.z + HEAD_ROOM - 0.1, x, y, cell.z - STEP_LIMIT)
    -- Over a drop, or inside something with no way in, there is no ground.
    cell.void = hit == nil
    if not hit then return end
    if hit.z > cell.z + s.minHeight then
        s.solid[key(cell.i, cell.j)] = true
        cell.topped = true
        return
    end
    -- What can be moved, such as a stool, is only in the way of this one.
    local thing = cast(x, y, cell.z + HEAD_ROOM - 0.1, x, y, hit.z + EDGE, OBSTACLE_GROUP)
    if thing then
        s.solid[key(cell.i, cell.j)] = true
        cell.topped = true
        return
    end
    local normal = ray.normal
    if normal.z >= MIN_UP then
        -- Its height is from a cell three times its size, which can be on the other side of an edge.
        cell.z, cell.nx, cell.ny, cell.nz = hit.z, normal.x, normal.y, normal.z
    end
end

---Lays a plane through the floor round each cell, as `sz` and `sx`, `sy`: steps of stairs come out as one slope and rough
---ground as even. What is further off in height than EDGE is past an edge, and is left out.
---@param cells table[]
local function smoothFloor(cells)
    local floor, solid = s.floor, s.solid
    local count = #SMOOTH_KEYS
    for _, cell in ipairs(cells) do
        local k, z0 = key(cell.i, cell.j), cell.z
        if not cell.void and not solid[k] then
            local n, sx, sy, sz, sxx, syy, sxy, sxz, syz = 0, 0, 0, 0, 0, 0, 0, 0, 0
            for index = 1, count do
                local nk = k + SMOOTH_KEYS[index]
                local near = floor[nk]
                if near and not near.void and not solid[nk] then
                    local z = near.z - z0
                    if z <= EDGE and z >= -EDGE then
                        local di, dj = SMOOTH_I[index], SMOOTH_J[index]
                        n, sx, sy, sz = n + 1, sx + di, sy + dj, sz + z
                        sxx, syy, sxy, sxz, syz = sxx + di * di, syy + dj * dj, sxy + di * dj, sxz + di * z, syz + dj * z
                    end
                end
            end
            if n >= 6 then
                local xx, yy, xy = sxx - sx * sx / n, syy - sy * sy / n, sxy - sx * sy / n
                local xz, yz, det = sxz - sx * sz / n, syz - sy * sz / n, xx * yy - xy * xy
                if det > 1 then
                    local a, b = (xz * yy - yz * xy) / det, (yz * xx - xz * xy) / det
                    cell.sz, cell.sx, cell.sy = z0 + (sz - a * sx - b * sy) / n, a / FINE_STEP, b / FINE_STEP
                end
            end
        end
    end
end

---Puts those planes in place of what was measured.
local function useSmooth()
    for _, cell in ipairs(s.floorList) do
        if navmeshMeasure.keepState then cell.raw = { cell.z, cell.nx, cell.ny, cell.nz } end
        if cell.sz then
            local length = math.sqrt(1 + cell.sx * cell.sx + cell.sy * cell.sy)
            cell.z, cell.nx, cell.ny, cell.nz = cell.sz, -cell.sx / length, -cell.sy / length, 1 / length
        end
    end
end

---Sorts the floor into surfaces, some cells at a time: `surface` on each cell.
---@return fun(): boolean step
local function findSurfaces()
    s.surfaces = {}
    local at, surface, head = 1, nil, 1
    return function()
        for _ = 1, 1500 do
            if surface and surface.cells[head] then
                local cell = surface.cells[head]
                head = head + 1
                local from = key(cell.i, cell.j)
                for index = 1, 5 do
                    local k = from + SIDE_KEYS[index]
                    local near = s.floor[k]
                    if near and not near.surface and not near.void and not s.solid[k] and math.abs(near.z - cell.z) <= ONE_SURFACE then
                        near.surface = surface
                        surface.cells[#surface.cells + 1] = near
                    end
                end
            else
                local first = s.floorList[at]
                if not first then return true end
                at = at + 1
                if not first.surface and not first.void and not s.solid[key(first.i, first.j)] then
                    surface, head = { cells = { first } }, 1
                    first.surface = surface
                    s.surfaces[#s.surfaces + 1] = surface
                end
            end
        end
        return false
    end
end

---Makes what rises out of the floor with no edge solid, such as a heap, when it is small and higher than an edge. Each cell is
---measured from the navmesh nearest to it. What more floor or navmesh further up joins on to is a ramp, and stays.
local function findHeaps()
    local surfaceAt = 0
    ---@param surface { cells: table[] }
    local function level(surface)
        local queue = {}
        for _, cell in ipairs(surface.cells) do
            cell.ground = cell.height and math.abs(cell.height - cell.z) <= LOW_PART + EDGE and cell.z or nil
            if cell.ground then queue[#queue + 1] = cell end
        end
        local head = 1
        while queue[head] do
            local cell = queue[head]
            head = head + 1
            for _, side in ipairs(SIDES) do
                local near = s.floor[key(cell.i + side[1], cell.j + side[2])]
                if near and near.surface == surface and not near.ground then
                    near.ground = cell.ground
                    queue[#queue + 1] = near
                end
            end
        end

        local seen, taken = {}, false
        for _, first in ipairs(surface.cells) do
            if first.ground and first.z - first.ground > EDGE and not seen[first] then
                local heap, isRamp = { first }, false
                seen[first] = true
                local index = 1
                while heap[index] do
                    local cell = heap[index]
                    index = index + 1
                    local x, y = s.ox + cell.i * FINE_STEP - s.x, s.oy + cell.j * FINE_STEP - s.y
                    local isLast = x * x + y * y > (s.reach - 0.5) ^ 2
                    for _, side in ipairs(SIDES) do
                        local near = s.floor[key(cell.i + side[1], cell.j + side[2])]
                        if near and near.surface == surface and near.ground and near.z - near.ground > EDGE then
                            if not seen[near] then
                                seen[near] = true
                                heap[#heap + 1] = near
                            end
                        elseif near and near.surface == surface then
                            isRamp = isRamp or near.ground ~= nil and near.ground - cell.ground > EDGE
                        elseif near and near.surface then
                            isRamp = isRamp or #near.surface.cells >= TREAD and near.z > cell.z and near.z - cell.z <= STEP_LIMIT
                        elseif not near then
                            -- What goes on out of reach is not known to be small.
                            isRamp = isRamp or isLast and not s.solid[key(cell.i + side[1], cell.j + side[2])]
                        end
                    end
                end
                if not isRamp and #heap * FINE_STEP * FINE_STEP < EDGE_AREA then
                    taken = true
                    for _, cell in ipairs(heap) do s.solid[key(cell.i, cell.j)], cell.surface = true, nil end
                end
            end
        end
        if taken then
            local kept = {}
            for _, cell in ipairs(surface.cells) do
                if cell.surface then kept[#kept + 1] = cell end
            end
            surface.cells = kept
        end
    end
    return function()
        local count = 0
        while count < 1500 do
            surfaceAt = surfaceAt + 1
            local surface = s.surfaces[surfaceAt]
            if not surface then return true end
            count = count + #surface.cells
            level(surface)
        end
        return false
    end
end

---Sorts out the small things that stand on the floor. One that is an edge over it, such as a bed or a stool, is solid, and so is
---one that is too high somewhere, however gently its top slopes. The floor goes straight through what is lower, such as a mat.
---The highest go first, so that a pillow is part of the bed by the time the bed is looked at.
local function levelThings()
    local small = {}
    for _, surface in ipairs(s.surfaces) do
        if #surface.cells * FINE_STEP * FINE_STEP < EDGE_AREA then
            local sum = 0
            for _, cell in ipairs(surface.cells) do sum = sum + cell.z end
            surface.z = sum / #surface.cells
            small[#small + 1] = surface
        end
    end
    table.sort(small, function(a, b) return a.z > b.z end)

    for _, surface in ipairs(small) do
        local sides, lower, higher, beside = 0, 0, false, {}
        local edges, rise = 0, 0
        for _, cell in ipairs(surface.cells) do
            for _, side in ipairs(SIDES) do
                local near = s.floor[key(cell.i + side[1], cell.j + side[2])]
                local other = near and near.surface
                if other ~= surface then
                    sides = sides + 1
                    if other and near.z > cell.z then
                        higher = higher or #other.cells >= TREAD
                    elseif other then
                        edges, rise = edges + 1, rise + cell.z - near.z
                    end
                    if other and near.z <= cell.z and cell.z - near.z <= s.minHeight then
                        lower = lower + 1
                        local known = beside[other] or { count = 0, z = 0 }
                        beside[other] = known
                        known.count, known.z = known.count + 1, known.z + near.z
                    end
                end
            end
        end

        local solid = false
        if not higher and edges > 0 then
            local top = -math.huge
            for _, cell in ipairs(surface.cells) do top = math.max(top, cell.z) end
            local low = math.huge
            for other in pairs(beside) do low = math.min(low, beside[other].z / beside[other].count) end
            local isLarge = #surface.cells * FINE_STEP * FINE_STEP >= THING_AREA
            solid = top - low > s.minHeight and not isLarge or rise / edges > EDGE
        end

        if solid then
            for _, cell in ipairs(surface.cells) do s.solid[key(cell.i, cell.j)], cell.surface = true, nil end
        elseif not higher and sides > 0 and lower / sides >= THING_OPEN and #surface.cells * FINE_STEP * FINE_STEP < THING_AREA then
            local into, most = nil, nil
            for other, known in pairs(beside) do
                if not most or known.count > most.count then into, most = other, known end
            end
            for _, cell in ipairs(surface.cells) do
                cell.z, cell.nx, cell.ny, cell.nz, cell.surface = most.z / most.count, 0, 0, 1, into
                into.cells[#into.cells + 1] = cell
            end
        end
    end
end

-- Suggestions --------------------------------------------------------------------------------------

---The cell of a group nearest its middle, as a point.
local function middleOf(cells, group)
    local x, y = 0, 0
    for _, k in ipairs(group) do x, y = x + cells[k].i / #group, y + cells[k].j / #group end
    local best, bestDistance = nil, math.huge
    for _, k in ipairs(group) do
        local distance = (cells[k].i - x) ^ 2 + (cells[k].j - y) ^ 2
        if distance < bestDistance then best, bestDistance = cells[k], distance end
    end
    return { x = s.ox + best.i * FINE_STEP, y = s.oy + best.j * FINE_STEP, z = best.z }
end

local function suggestion(kind, middle, fields)
    fields.kind, fields.x, fields.y, fields.z = kind, middle.x, middle.y, middle.z
    fields.area = fields.area or 0
    fields.distance = math.sqrt((middle.x - s.x) ^ 2 + (middle.y - s.y) ^ 2)
    return fields
end

---Every cell within so many of some cells.
local function within(cells, reach)
    local out, offsets = {}, discKeys(reach)
    local count = #offsets
    for k in pairs(cells) do
        out[k] = true
        -- What is round a cell with cells on all sides is round those too.
        if not (cells[k - 1] and cells[k + 1] and cells[k + SIDE_KEYS[1]] and cells[k + SIDE_KEYS[5]]) then
            for index = 1, count do out[k + offsets[index]] = true end
        end
    end
    return out
end

-- What has to be there round a cell for it to be no spur.
local SPUR_KEYS = {}
for di = -SPUR, SPUR do
    for dj = -SPUR, SPUR do
        if di * di + dj * dj <= SPUR * SPUR then SPUR_KEYS[#SPUR_KEYS + 1] = key(di, dj) - key(0, 0) end
    end
end

---Takes off what is narrow and leads nowhere, such as the space between two legs of a chair.
local function withoutSpurs(cells)
    local core, out = {}, {}
    for k, cell in pairs(cells) do
        local whole = true
        for index = 1, #SPUR_KEYS do
            if not cells[k + SPUR_KEYS[index]] then whole = false break end
        end
        if whole then core[k] = cell end
    end
    for k in pairs(within(core, SPUR)) do out[k] = cells[k] end
    return out
end

---Whether a place that wants floor has navmesh along all its sides, so that it is a hole in it.
---@param group integer[]
local function enclosed(group)
    for _, k in ipairs(group) do
        for index = 1, #SIDE_KEYS do
            local near = s.floor[k + SIDE_KEYS[index]]
            if not near or not near.height and not s.bare[k + SIDE_KEYS[index]] then return false end
        end
    end
    return true
end

---The ground that wants floor, a step at a time.
---@param tight table<integer, boolean> The cells a person's width from what is solid.
---@param walled table<integer, boolean> Those the game leaves along its walls.
---@return fun(): boolean step Answers true when all of it is looked at.
local function floorSuggestions(out, tight, walled)
    local bare = s.bare
    local groups, groupOf, at, stage = s.missingGroups, s.missingGroupOf, 0, nil

    ---Looks at one place that wants floor, a stage at a time.
    ---@param start integer[]
    ---@return fun(): fun()? first Each stage gives the next, the last nothing.
    local function look(start)
        local cells, edge, reach = {}, {}, MISSING_REACH
        local group, building, area, outlineStep = {}, nil, 0, nil

        local function finish(made)
            local floors, cuts = {}, {}
            for _, floor in ipairs(made.floors) do
                floors[#floors + 1] = { points = floor.points, surface = building and INDOORS or builder.surfaceAround(floor.points) }
            end
            for _, cut in ipairs(made.cuts) do
                local x, y, count = 0, 0, #cut.points
                for _, point in ipairs(cut.points) do x, y = x + point.x / count, y + point.y / count end
                -- A hole the navmesh already fills is not a hole.
                local cell = s.floor[cellKey(x, y, FINE_STEP)]
                if not (cell and cell.height) then cuts[#cuts + 1] = cut end
            end
            if #floors > 0 and building then
                for _, floor in ipairs(floors) do building.floors[#building.floors + 1] = floor end
                for _, cut in ipairs(cuts) do building.cuts[#building.cuts + 1] = cut end
            elseif #floors > 0 then
                out[#out + 1] = suggestion("floor", middleOf(s.floor, group), { area = area, floors = floors, cuts = cuts })
            end
        end

        local function lay()
            local made = outlineStep()
            if not made then return lay end
            finish(made)
            return nil
        end

        local function weigh()
            local indoors = 0
            for _, k in ipairs(outline.inOrder(cells)) do
                local cell = cells[k]
                if not cell.height then
                    group[#group + 1] = k
                    local inside = buildingOf(cell.i, cell.j)
                    if inside then indoors, building = indoors + 1, inside end
                end
            end
            if 2 * indoors < #group then building = nil end
            area = #group * FINE_STEP * FINE_STEP
            local isHole = not building and area < MIN_FLOOR and area >= MIN_HOLE_FLOOR and enclosed(group)
            if not isHole and area < (building and MIN_ROOM or MIN_FLOOR) then return nil end

            outlineStep = outline.start(cells, {}, { step = FINE_STEP, originX = s.ox, originY = s.oy, sameFacing = 0.9, planeTolerance = 0.3,
                minArea = building and MIN_ROOM or isHole and MIN_HOLE_FLOOR or 0.8, simplify = FLOOR_STRAIGHT, fit = true, linkSpacing = 3, twoWayHeight = 1 })
            return lay
        end

        local function trim()
            cells = withoutSpurs(cells)
            return weigh
        end

        local function overlap()
            for k in pairs(within(cells, FLOOR_OVERLAP)) do
                local cell = s.floor[k]
                if cell and cell.height and not tight[k] then cells[k] = cells[k] or cell end
            end
            return trim
        end

        -- From what is missing, out to what is solid or to the navmesh.
        local function spread()
            for _ = 1, RINGS do
                if not edge[1] then return overlap end
                local ring = {}
                local met = {}
                reach = reach - 1
                for _, k in ipairs(edge) do
                    local z = cells[k].z
                    for index = 1, 5 do
                        local nk = k + SIDE_KEYS[index]
                        local near = bare[nk]
                        -- All of a building's floor is new, so there it goes on through every doorway a person fits in.
                        if near and not cells[nk] and math.abs(near.z - z) <= STEP_LIMIT and (reach >= 0 or buildingOf(near.i, near.j)) then
                            cells[nk] = near
                            ring[#ring + 1] = nk
                            local other = groupOf[nk]
                            if other and not s.taken[other] then
                                s.taken[other] = true
                                met[#met + 1] = other
                            end
                        end
                    end
                end
                -- Another missing part met on the way is part of this one, all of it.
                for _, other in ipairs(met) do
                    reach = MISSING_REACH
                    for _, k in ipairs(groups[other]) do
                        if not cells[k] then
                            cells[k] = bare[k]
                            ring[#ring + 1] = k
                        end
                    end
                end
                edge = ring
            end
            return spread
        end

        return function()
            for index, k in ipairs(start) do cells[k], edge[index] = bare[k], k end
            return spread
        end
    end

    return function()
        while not stage do
            at = at + 1
            local start = groups[at]
            if not start then return true end
            if #start * FINE_STEP * FINE_STEP >= MIN_MISSING and not s.taken[at] then
                s.taken[at] = true
                stage = look(start)
            end
        end
        stage = stage()
        return false
    end
end

---Fills the gaps one fine cell wide between blocked cells.
local function closed(cells)
    local grown = {}
    for _, cell in pairs(cells) do
        for di = -1, 1 do
            for dj = -1, 1 do
                local k = key(cell.i + di, cell.j + dj)
                grown[k] = grown[k] or cells[k] or s.fine[k] or { i = cell.i + di, j = cell.j + dj, z = cell.z }
            end
        end
    end

    local out = {}
    for k, cell in pairs(grown) do
        local whole = true
        for di = -1, 1 do
            for dj = -1, 1 do whole = whole and grown[key(cell.i + di, cell.j + dj)] ~= nil end
        end
        if cells[k] or whole then out[k] = cell end
    end
    return out
end

---The navmesh that something solid stands on.
local function cutSuggestion(out, cells, group)
    local own, onNavmesh = {}, {}
    for _, k in ipairs(group) do
        own[k] = cells[k]
        if cells[k].nav then onNavmesh[#onNavmesh + 1] = k end
    end

    local area = #onNavmesh * FINE_STEP * FINE_STEP
    if area >= MIN_CUT then
        local function heightAt(gi, gj)
            local best, bestDistance = cells[group[1]].z, math.huge
            local fi, fj = math.floor(gi), math.floor(gj)
            for di = -6, 6 do
                for dj = -6, 6 do
                    local cell = own[key(fi + di, fj + dj)]
                    if cell and di * di + dj * dj < bestDistance then best, bestDistance = cell.z, di * di + dj * dj end
                end
            end
            return best
        end

        -- A person's width is put round the outline, so that nobody walks with half of them
        -- inside. Where that would fold it over itself, it is put round the cells instead.
        local grown = {}
        for _, loop in ipairs(outlinesOf(own, 0)) do
            -- A cell or two that only touch the rest at a corner are no shape of their own.
            if grown and #loop >= MIN_SIDES then
                local wider = outline.grow(outline.fit(loop, CUT_STRAIGHT), PERSON)
                if wider then grown[#grown + 1] = wider else grown = nil end
            end
        end
        if not grown then
            grown = {}
            local wide = {}
            for k in pairs(within(own, PERSON)) do
                local i, j = outline.cell(k)
                wide[k] = own[k] or { i = i, j = j, z = cells[group[1]].z }
            end
            for _, loop in ipairs(outlinesOf(wide, 0)) do grown[#grown + 1] = outline.fit(loop, CUT_STRAIGHT) end
        end

        local cuts = {}
        for _, outlined in ipairs(grown) do
            local points = {}
            for index, point in ipairs(outlined) do
                points[index] = { x = s.ox + (point[1] - 0.5) * FINE_STEP, y = s.oy + (point[2] - 0.5) * FINE_STEP, z = heightAt(point[1], point[2]) }
            end
            if #points >= 3 then cuts[#cuts + 1] = { points = points } end
        end
        if #cuts > 0 then
            out[#out + 1] = suggestion("cut", middleOf(cells, onNavmesh), { area = area, cuts = cuts })
        end
    end
end

---The doors with floor on both sides and no way through, and the ladders with floor at both ends and no link.
local function doorSuggestions(out)
    local everything = {}
    for _, list in ipairs({ out, s.buildings }) do
        for _, item in ipairs(list) do everything[#everything + 1] = item end
    end

    ---Whether there is floor by a point, the game's or some that is being suggested.
    local function floorBy(point)
        if Game.GetAINavigationSystem():IsPointOnNavmesh(GetPlayer(), Vector4.new(point.x, point.y, point.z, 1), Vector4.new(1, 1, 0.5, 1)) == true then
            return true
        end
        for _, other in ipairs(everything) do
            for _, floor in ipairs(other.floors or {}) do
                for index, a in ipairs(floor.points) do
                    local b = floor.points[index % #floor.points + 1]
                    local ex, ey = b.x - a.x, b.y - a.y
                    local t = math.max(0, math.min(1, ((point.x - a.x) * ex + (point.y - a.y) * ey) / math.max(1e-6, ex * ex + ey * ey)))
                    local dx, dy = point.x - a.x - ex * t, point.y - a.y - ey * t
                    if dx * dx + dy * dy <= 1 and math.abs(a.z + (b.z - a.z) * t - point.z) <= 0.5 then return true end
                end
            end
        end
        return false
    end

    ---Whether a cut-out that is being suggested closes the doorway. The navmesh that joins its two sides now is then gone.
    local function cutShut(door)
        for _, other in ipairs(out) do
            for _, cut in ipairs(other.kind == "cut" and other.cuts or {}) do
                if math.abs(cut.points[1].z - door.z) <= HEAD_ROOM and polygon.contains(cut.points, door.x, door.y) then return true end
            end
        end
        return false
    end

    for _, door in ipairs(s.doors) do
        -- A door of an installed mod whose project is loaded too is there twice.
        local twice = false
        for _, other in ipairs(out) do
            twice = twice or (other.door and (other.x - door.x) ^ 2 + (other.y - door.y) ^ 2 + (other.z - door.z) ^ 2 < 0.25)
        end
        local building = s.region[cellKey(door.x, door.y, STEP)]
        for _, other in ipairs(building and building.doors or {}) do
            twice = twice or (other.x - door.x) ^ 2 + (other.y - door.y) ^ 2 + (other.z - door.z) ^ 2 < 0.25
        end
        if building then
            if not twice and floorBy(door.front) and floorBy(door.back) then building.doors[#building.doors + 1] = door end
        elseif not twice and (cutShut(door) or not doors.joined(door)) and not doors.linked(door) and floorBy(door.front) and floorBy(door.back) then
            out[#out + 1] = suggestion("door", door, { door = door })
        end
    end

    for _, ladder in ipairs(s.ladders) do
        local twice = false
        for _, other in ipairs(out) do
            twice = twice or (other.ladder and (other.x - ladder.x) ^ 2 + (other.y - ladder.y) ^ 2 + (other.z - ladder.z) ^ 2 < 0.25)
        end
        if not twice and not ladders.linked(ladder) and floorBy(ladder.bottom) and floorBy(ladder.landing) then
            out[#out + 1] = suggestion("ladder", ladder, { ladder = ladder })
        end
    end
end

---The buildings, each with all that replaces the navmesh under it.
local function buildingSuggestions(out)
    for _, building in ipairs(s.buildings) do
        local cuts = {}
        for _, piece in ipairs(building.under) do cuts[#cuts + 1] = piece end
        for _, cut in ipairs(building.cuts) do cuts[#cuts + 1] = cut end
        if #building.floors > 0 then
            out[#out + 1] = suggestion("building", building, { area = building.area, floors = building.floors, cuts = cuts, doors = building.doors })
        end
    end
end

-- Steps --------------------------------------------------------------------------------------------

---The steps, in order. Each is called once to begin, and gives what is then called over and over
---until it answers true, or nothing when it is done at once.
local STEPS = {
    { "ground", function() return floodGround end },
    { "walls", function()
        return sweep(s.ground, STEP, CLEAR_HEIGHTS, function(x, y, dx, dy, row)
            -- The two cells the wall is between.
            local at = dx ~= 0 and math.floor((x - s.ox) / STEP) or math.floor((y - s.oy) / STEP)
            local a, b
            if dx ~= 0 then a, b = key(at, row), key(at + 1, row) else a, b = key(row, at), key(row, at + 1) end
            s.walls[edgeKey(a, b)] = true
        end)
    end },
    { "reach", function() reachGround() end },
    { "navmesh", function()
        return inParts(listNavmesh(), 400, function(part)
            readHeights(part, STEP, 1.5, function(cell) return cell.z end)
            keepNavmesh(part)
        end)
    end },
    { "ramps", function() return growNavmesh end },
    { "tops", function() return inParts(s.navList, 20, function(part) for _, cell in ipairs(part) do readTop(cell) end end) end },
    { "raised floors", function() findRaised() end },
    { "slopes", function() return inParts(s.navList, 400, findSlopes) end },
    { "floors", function()
        s.drawn = listDrawn()
        return inParts(s.navList, 400, findFloors)
    end },
    { "blocked", function() return sweep(s.nav, STEP, wayHeights(), marker(s.nav, STEP, s.blocked)) end },
    { "built", findBuilt },
    { "mesh cells", function()
        return meshCells(s.navList, STEP, NAV_TOP, function(cell) return cell.base end, function(cell, tall)
            if tall and not cell.crouch then s.blocked[key(cell.i, cell.j)] = cell end
        end)
    end },
    { "meshes", function()
        -- Those whose shape could not be read are taken as their collision, or the box round them.
        solids.askFor(s.job.others)
        return function()
            if not s.solids then
                if not solids.ready() then return false end
                s.solids, s.solidHead = solids.collect(), 1
            end
            local solid = s.solids[s.solidHead]
            if not solid then return true end
            s.solidHead = s.solidHead + 1
            testSolid(solid)
            return false
        end
    end },
    { "roofs", function()
        s.roofed, s.roofList = {}, listIndoors()
        return inParts(s.roofList, 20, function(part) for _, cell in ipairs(part) do testIndoors(cell) end end)
    end },
    { "buildings", function() findBuildings() end },
    { "cut list", function() s.fineList = listFine() end },
    { "cut cells", function()
        return inParts(s.fineList, 400, function(part) readHeights(part, FINE_STEP, NAV_STEP, function(cell) return cell.z end) end)
    end },
    { "cut trim", function()
        s.near = {}
        return inParts(s.fineList, 500, nearNavmesh)
    end },
    { "cut kept", function()
        withoutUnder(s.blocked, s.nav, STEP)
        trimFine()
    end },
    { "cut meshes", function()
        return meshCells(s.fineList, FINE_STEP, NAV_TOP, function(cell) return cell.base end, function(cell, tall)
            if not cell.crouch then (tall and s.marks or s.lows)[key(cell.i, cell.j)] = cell end
        end)
    end },
    { "cut rays", function() return sweep(s.fine, FINE_STEP, wayHeights(), marker(s.fine, FINE_STEP, s.marks)) end },
    { "cut tops", function() return inParts(s.fineList, 20, function(part) for _, cell in ipairs(part) do testFine(cell) end end) end },
    { "cut low parts", function()
        withoutUnder(s.marks, s.fine, FINE_STEP)
        withoutUnder(s.lows, s.fine, FINE_STEP)
        addLowParts()
        for k, cell in pairs(s.marks) do
            if buildingOf(cell.i, cell.j) then s.marks[k] = nil end
        end
    end },
    { "floor missing", function()
        s.nearFloor = {}
        return inParts(listOf(s.cells), 100, nearMissing)
    end },
    { "floor list", function()
        -- What is cut out already was meant to be.
        s.floorList, s.drawnCuts = {}, drawnCuts()
        return inParts(listOf(s.nearFloor), 200, listFloor)
    end },
    { "floor hulls", function()
        hullCells(function(k, tall)
            if tall then s.solid[k] = true end
        end)
    end },
    { "floor cells", function()
        return inParts(s.floorList, 400, function(part)
            readHeights(part, FINE_STEP, COVERED, function(cell) return cell.z end, COVERED_ABOVE)
            -- The navmesh under a building is as good as gone.
            for _, cell in ipairs(part) do
                if buildingOf(cell.i, cell.j) then cell.height = nil end
            end
        end)
    end },
    { "floor meshes", function()
        return meshCells(s.floorList, FINE_STEP, HEAD_ROOM, function(cell) return cell.z end, function(cell, tall)
            if tall then s.solid[key(cell.i, cell.j)] = true end
        end)
    end },
    { "floor rays", function()
        s.by = {}
        return sweep(s.floor, FINE_STEP, wayHeights(), function(x, y, dx, dy, _, _, index, way)
            local k = cellKey(x + dx * INTO, y + dy * INTO, FINE_STEP)
            s.solid[k] = true
            if navmeshMeasure.keepState then
                local bit = 2 ^ ((index - 1) * 2 + (way == 1 and 0 or 1))
                local was = s.by[k] or 0
                if math.floor(was / bit) % 2 == 0 then s.by[k] = was + bit end
            end
        end)
    end },
    -- Some walls and tall things are in this group alone, and a ray down from head height starts inside them.
    { "floor walls round", function()
        return sweep(s.floor, FINE_STEP, wayHeights(), fillSolid(), COLLISION_GROUP)
    end },
    { "floor tops", function() return inParts(s.floorList, 20, function(part) for _, cell in ipairs(part) do testFloor(cell) end end) end },
    { "floor smooth", function() return inParts(s.floorList, 300, smoothFloor) end },
    { "floor smoothed", function() useSmooth() end },
    { "floor surfaces", findSurfaces },
    { "floor heaps", findHeaps },
    { "floor things", function() levelThings() end },
    -- A person keeps their width from everything solid, and the game a little more.
    { "floor edges", function() s.tight = within(s.solid, PERSON) end },
    { "floor drops", function()
        for k in pairs(within(wideDrops(), PERSON + 1)) do s.tight[k] = true end
    end },
    { "floor walls", function() s.walled = within(s.solid, MISSING) end },
    { "floor bare", function()
        s.bare, s.missing = {}, {}
        return inParts(s.floorList, 3000, function(part)
            for _, cell in ipairs(part) do
                local k = key(cell.i, cell.j)
                if not cell.height and not cell.void and not s.tight[k] then
                    s.bare[k] = cell
                    if not s.walled[k] then s.missing[k] = cell end
                end
            end
        end)
    end },
    { "floor groups", function()
        local step
        step, s.missingGroups, s.missingGroupOf = groupsInParts(s.missing, false, STEP_LIMIT)
        return step
    end },
    { "floor outlines", function() return floorSuggestions(s.out, s.tight, s.walled) end },
    { "cut closed", function() s.closed = closed(s.marks) end },
    { "cut groups", function()
        local step
        step, s.groups = groupsInParts(s.closed, true)
        return step
    end },
    { "cut outlines", function() return inParts(s.groups, 1, function(part) cutSuggestion(s.out, s.closed, part[1]) end) end },
    { "doors", function() doorSuggestions(s.out) end },
    { "replace", function() buildingSuggestions(s.out) end },
    { "both", function()
        -- What rays found on the collision of something loaded is suggested from its shape already.
        for index = #s.out, 1, -1 do
            local item = s.out[index]
            if item.kind == "floor" then
                for _, sheet in ipairs(s.sheets) do
                    if polygon.contains(sheet.points, item.x, item.y) and math.abs(sheet.heightAt(item.x, item.y) - item.z) <= SAME_FLOOR then
                        table.remove(s.out, index)
                        break
                    end
                end
            end
        end
        for _, item in ipairs(s.built.items) do s.out[#s.out + 1] = item end
        navmeshMeasure.lost = s.built.lost
    end }
}

---Starts measuring.
---@param position { x: number, y: number, z: number }
---@param reach number Metres.
---@param minHeight number What is lower than this does not block, metres.
function navmeshMeasure.start(position, reach, minHeight)
    s = { x = position.x, y = position.y, z = position.z, reach = reach,
        ox = math.floor(position.x / STEP) * STEP, oy = math.floor(position.y / STEP) * STEP,
        queries = Game.GetSpatialQueriesSystem(), movers = {}, rays = 0, at = 0, step = nil,
        ground = {}, groundQueue = {}, groundHead = 1, walls = {}, cells = {}, doors = {}, ladders = {},
        nav = {}, navList = {}, grownFrom = 1, blocked = {}, hulls = {}, fine = {}, fineList = {}, marks = {}, lows = {},
        floor = {}, floorList = {}, solid = {}, taken = {}, out = {}, sheets = {} }
    s.raycast, s.rayFrom, s.rayTo = s.queries.SyncRaycastByCollisionGroup, Vector4.new(0, 0, 0, 1), Vector4.new(0, 0, 0, 1)
    s.built = { items = {}, sheets = s.sheets, lost = 0 }
    s.elements = loadedElements()
    s.minHeight = math.max(minHeight, LEAST_HEIGHT)
    s.lowPart = math.min(EDGE, s.minHeight)
    navmeshMeasure.timing = {}

    s.movers, s.moversAt = moversAround(reach + 10), os.clock()
    for _, entity in ipairs(doors.around(reach + 2)) do
        local door = doors.layout(entity)
        if (door.x - position.x) ^ 2 + (door.y - position.y) ^ 2 <= reach * reach and math.abs(door.z - position.z) <= 4 then
            s.doors[#s.doors + 1] = door
        end
    end
    -- A ladder counts when the player is on the level of its foot, its top or anything between.
    for _, entity in ipairs(ladders.around(reach + LADDER_LOOK)) do
        local ladder = ladders.layout(entity, function(x, y, high, low)
            local hit = cast(x, y, high, x, y, low)
            return hit and hit.z
        end)
        if ladder and (ladder.x - position.x) ^ 2 + (ladder.y - position.y) ^ 2 <= reach * reach
            and position.z >= ladder.z - 4 and position.z <= ladder.top.z + 4 then
            s.ladders[#s.ladders + 1] = ladder
        end
    end

    local i, j = math.floor((position.x - s.ox) / STEP + 0.5), math.floor((position.y - s.oy) / STEP + 0.5)
    s.startKey = key(i, j)
    local ground = groundAt(i, j, position.z, 1.5)
    if ground then
        s.ground[s.startKey] = ground
        s.groundQueue[1] = ground
    else
        s.ground[s.startKey] = { i = i, j = j, z = position.z, base = position.z, nx = 0, ny = 0, nz = 1 }
        s.groundQueue[1] = s.ground[s.startKey]
    end
end

---Stops measuring.
function navmeshMeasure.stop()
    s = nil
end

---Measures for a while.
---@param seconds number
---@return navmeshSuggestion[]? suggestions What was found, once it is all done.
function navmeshMeasure.run(seconds)
    local started = os.clock()
    if started - s.moversAt > MOVERS_AGAIN then s.movers, s.moversAt = moversAround(s.reach + 10), started end
    while true do
        if not s.step then
            s.at = s.at + 1
            if not STEPS[s.at] then
                local out = s.out
                navmeshMeasure.timing.rays = s.rays
                navmeshMeasure.state = navmeshMeasure.keepState and s or nil
                s = nil
                return out
            end
        end
        local name = STEPS[s.at][1]
        local began = os.clock()
        if not s.step then
            s.step = STEPS[s.at][2]() or false
        elseif s.step() then
            s.step = false
        end
        local took = os.clock() - began
        navmeshMeasure.timing[name] = (navmeshMeasure.timing[name] or 0) + took
        if took > (navmeshMeasure.timing.longest or 0) then navmeshMeasure.timing.longest, navmeshMeasure.longestStep = took, name end
        if s.step == false then s.step = nil end
        if os.clock() - started >= seconds then return nil end
    end
end

return navmeshMeasure
