---Looks at the ground round the player and suggests changes to the navmesh: floor where there is
---none, cut-outs where something solid stands on it, and links for doors NPCs cannot get through.
---Nothing is changed until a suggestion is accepted. The measuring is spread over frames.

local document = require("modules/utils/navmesh/navmeshDocument")
local outline = require("modules/utils/navmesh/navmeshOutline")
local doors = require("modules/utils/navmesh/navmeshDoors")
local builder = require("modules/utils/navmesh/navmeshBuilder")
local solids = require("modules/utils/navmesh/navmeshSolids")
local settings = require("modules/utils/core/settings")

local navmeshScan = {}

---@class navmeshSuggestion
---@field kind string "floor", "cut" or "door".
---@field x number Its middle.
---@field y number
---@field z number
---@field area number Square metres, 0 for a door.
---@field distance number Metres from where the scan was made.
---@field floors table[]? Outlines of new floor, each { points, surface }.
---@field cuts table[]? Outlines to cut out, each { points }.
---@field door navmeshDoorLayout?

---Whether a scan is under way.
navmeshScan.running = false
---One line for the user.
navmeshScan.status = ""
---@type navmeshSuggestion[]
navmeshScan.suggestions = {}
---Whether a scan was started and its place is fixed. Before that its ring follows the player.
navmeshScan.placed = false
---Index of the suggestion picked, nil for none.
---@type integer?
navmeshScan.selected = nil
---Index of the suggestion whose row the mouse is on, nil for none. Set by the tab on each frame.
---@type integer?
navmeshScan.hovered = nil

-- Side of a measured cell, metres: the width a person needs from a wall.
local STEP = 0.3
-- The height between two neighbouring cells a person walks over, metres.
local STEP_LIMIT = 0.4
-- Ground steeper than this is not walkable: the up part of its normal, cos(50 degrees).
local MIN_UP = 0.64
-- Heights above the ground at which the way between two cells must be clear, metres.
local CLEAR_HEIGHTS = { 0.7, 1.5 }
-- Room a person needs above the ground, metres.
local HEAD_ROOM = 1.8
-- Seconds of measuring per frame.
local FRAME_BUDGET = 0.006
-- The collision a person walks on and into.
local COLLISION_GROUP = "PlayerBlocker"
-- How far (metres) a cell may be from navmesh and still count as having it.
local ON_NAVMESH = { 0.1, 0.1, 0.5 }
-- How far (metres) from a vehicle or a person a thing that can move counts as part of it.
local MOVER_REACH = { vehicle = 4, person = 1 }

-- What is looked at over navmesh, in metres above the floor: anything from the lowest height that
-- counts up to NAV_TOP over the navmesh, and what stands between two cells at these heights too.
local NAV_TOP, NAV_HEIGHTS = 1.5, { 0.85, 1.2 }
-- Navmesh lies up to this far (metres) above the floor under it.
local NAV_LIFT = 0.4
-- The low parts of a thing count with it from this height (metres) up, when some of it is as high
-- as what counts and no more than this many fine cells from navmesh.
local LOW_PART, TALL_REACH = 0.14, 2
-- They reach no further than this many fine cells from it, and only when this many fine cells of
-- it are there to bring them: past that it is the ground that rises.
local LOW_REACH, TALL_CELLS = 4, 6
-- Lower than this (metres) there is no telling a thing from the floor.
local LEAST_HEIGHT = 0.05
-- Two neighbouring cells of one navmesh differ in height by less than this, metres.
local NAV_STEP = 0.5
-- What stands on the navmesh is measured again on cells this many times finer, for its outline,
-- this many cells round each blocked one.
local FINE = 3
local FINE_STEP, FINE_REACH = STEP / FINE, 2
-- How far (in fine cells) past the navmesh's edge a thing is followed.
local NAV_EDGE = 3
-- Less navmesh than this (square metres) under a thing is not worth a cut-out.
local MIN_CUT = 0.15
-- A hole this big (square metres) in what is cut out is a place to stand, and is left.
local MIN_HOLE = 1
-- Fewer sides of fine cells than this are no outline.
local MIN_SIDES = 14
-- How far (in fine cells) a measured step may be off the straight side it belongs to.
local FLOOR_STRAIGHT, CUT_STRAIGHT = 1.2, 1.5
-- A cell whose middle is this near (metres) a loaded mesh is blocked by it, on each size of cell.
local SOLID_MARGIN, FINE_MARGIN = 0.15, 0.05
-- Missing floor with navmesh all round it is a hole, not a gap the game leaves along a wall: it is
-- suggested from this size (square metres).
local MIN_HOLE_FILL = 0.7
-- New floor reaches this many fine cells over the navmesh beside it, so that the two join.
local FLOOR_OVERLAP = 2
-- What is cut out is this many fine cells wider than what stands there: the width of a person.
local CUT_GAP = 3
-- The area of the navmesh that is a layer in the air.
local DRONES = 16

-- A suggestion this close (metres) to a rejected one of its kind is the same one.
local SAME_SPOT = { floor = 3, cut = 1.5, door = 1 }

local SIDES = { { 1, 0 }, { 0, 1 }, { -1, 0 }, { 0, -1 } }
local key = outline.key

local state = nil
-- Where the last scan was made, and for which file.
local centre, fileName = nil, nil
-- Which scan this is, so that an undo does not bring back another's suggestions.
local scanId = 0

---The first thing solid between two points. What can move and is at a vehicle or a person is not
---part of the place.
local function cast(x1, y1, z1, x2, y2, z2)
    local queries = Game.GetSpatialQueriesSystem()
    local from, to = Vector4.new(x1, y1, z1, 1), Vector4.new(x2, y2, z2, 1)
    local ok, hit = queries:SyncRaycastByCollisionGroup(from, to, COLLISION_GROUP, false, false)
    if not ok then return nil, nil end

    for _, mover in ipairs(state.movers) do
        local dx, dy = hit.position.x - mover.x, hit.position.y - mover.y
        if dx * dx + dy * dy <= mover.reach * mover.reach and math.abs(hit.position.z - mover.z) < 4 then
            ok, hit = queries:SyncRaycastByCollisionGroup(from, to, COLLISION_GROUP, true, false)
            break
        end
    end
    if not ok then return nil, nil end
    return hit.position, hit.normal
end

---The vehicles and people near the player.
local function moversAround(reach)
    local movers = {}
    for _, entity in ipairs(GetPlayer():GetEntitiesAroundObject(reach)) do
        local kind = entity:IsA("vehicleBaseObject") and "vehicle" or entity:IsA("gamePuppet") and "person" or nil
        if kind then
            local position = entity:GetWorldPosition()
            movers[#movers + 1] = { x = position.x, y = position.y, z = position.z, reach = MOVER_REACH[kind] }
        end
    end
    return movers
end

---Whether navmesh covers a point.
local function hasNavmesh(x, y, z, reach)
    return Game.GetAINavigationSystem():IsPointOnNavmesh(GetPlayer(), Vector4.new(x, y, z, 1),
        Vector4.new(reach or ON_NAVMESH[1], reach or ON_NAVMESH[2], ON_NAVMESH[3], 1)) == true
end

---The height of the navmesh at a point, nil when there is none near its height.
local function navmeshHeight(x, y, z, within)
    local area, height = Game.WBNavProbe(Vector4.new(x, y, z, 1), 0):match("  area (%d+)  .*  height (%-?[%d%.]+)")
    height = tonumber(height)
    if not height or tonumber(area) == DRONES or math.abs(height - z) > within then return nil end
    return height
end

---Ground a person could stand on at a spot, looked for round a height.
local function groundAt(x, y, z)
    local position, normal = cast(x, y, z + 1.2, x, y, z - 1)
    if not position or normal.z < MIN_UP then return nil end
    return position, normal
end

local function addCell(i, j, position, normal)
    local s = state
    local k = key(i, j)
    s.cells[k] = { i = i, j = j, z = position.z, nx = normal.x, ny = normal.y, nz = normal.z,
        covered = hasNavmesh(s.ox + i * STEP, s.oy + j * STEP, position.z) }
    s.queue[#s.queue + 1] = k
end

local function edgeKey(a, b)
    if a > b then a, b = b, a end
    return a * 16777216 + b
end

---Measures the four ways out of one cell of walkable ground.
local function expand(k)
    local s = state
    local cell = s.cells[k]
    local ax, ay = s.ox + cell.i * STEP, s.oy + cell.j * STEP

    for _, side in ipairs(SIDES) do
        local ni, nj = cell.i + side[1], cell.j + side[2]
        local nk = key(ni, nj)
        local ek = edgeKey(k, nk)

        if s.edges[ek] == nil and ni * ni + nj * nj <= s.radius * s.radius then
            local bx, by = s.ox + ni * STEP, s.oy + nj * STEP
            local open = true

            for _, height in ipairs(CLEAR_HEIGHTS) do
                if open and cast(ax, ay, cell.z + height, bx, by, cell.z + height) then
                    open = false
                end
            end

            if open and not s.cells[nk] then
                local position, normal = cast(bx, by, cell.z + HEAD_ROOM - 0.1, bx, by, cell.z - 1)
                local stands = position ~= nil and normal.z >= MIN_UP
                -- Ground at another height is only a place to stand with room above it.
                if stands and math.abs(position.z - cell.z) > STEP_LIMIT
                    and cast(bx, by, position.z + 0.3, bx, by, position.z + HEAD_ROOM) then
                    stands = false
                end
                if stands then addCell(ni, nj, position, normal) end
            end

            local other = s.cells[nk]
            s.edges[ek] = open and other ~= nil and math.abs(other.z - cell.z) <= STEP_LIMIT
        end
    end
end

---The cell a point is in, and the cell's key.
local function cellAt(point)
    local i, j = math.floor((point.x - state.ox) / STEP + 0.5), math.floor((point.y - state.oy) / STEP + 0.5)
    return i, j, key(i, j)
end

---Carries the measuring through the doors it reached: a closed door stops the rays, so the ground
---behind it is started from by hand.
---@return boolean more Whether there is more ground to measure.
local function crossDoors()
    local s = state
    local more = false

    for _, door in ipairs(s.doors) do
        local sides = { door.front, door.back }
        for index, side in ipairs(sides) do
            local _, _, here = cellAt(side)
            local far = sides[3 - index]
            local i, j, there = cellAt(far)
            if s.cells[here] and not s.cells[there] and i * i + j * j <= s.radius * s.radius then
                local position, normal = groundAt(s.ox + i * STEP, s.oy + j * STEP, far.z)
                if position then
                    addCell(i, j, position, normal)
                    more = true
                end
            end
        end
    end

    return more
end

---Reads the navmesh at one cell, and goes on to the cells round it.
local function readNavmesh(i, j, z, within)
    local s = state
    local k = key(i, j)
    if s.nav[k] or i * i + j * j > s.radius * s.radius then return end

    local height = navmeshHeight(s.ox + i * STEP, s.oy + j * STEP, z, within)
    if height then
        s.nav[k] = { i = i, j = j, z = height, nx = 0, ny = 0, nz = 1 }
        s.navQueue[#s.navQueue + 1] = s.nav[k]
    end
end

---Finds what is under, or standing on, one cell of navmesh.
local function readTop(cell)
    local x, y = state.ox + cell.i * STEP, state.oy + cell.j * STEP
    local hit = cast(x, y, cell.z + NAV_TOP, x, y, cell.z - NAV_LIFT - 0.2)
    cell.top = hit and hit.z - cell.z or nil
end

---The heights over a cell at which the way to the next is checked.
local function wayHeights(cell)
    local low = cell.low + state.minHeight + 0.03
    return { low, math.max(low, cell.low + NAV_HEIGHTS[1]), math.max(low, cell.low + NAV_HEIGHTS[2]) }
end

---Marks a cell of navmesh that something solid stands on, or that something stands between it
---and the next.
local function testNavmesh(cell)
    local s = state
    local x, y = s.ox + cell.i * STEP, s.oy + cell.j * STEP

    if cell.top and cell.top > cell.low + s.minHeight then
        s.blocked[key(cell.i, cell.j)] = cell
    end
    for n = 1, 2 do
        local other = s.nav[key(cell.i + SIDES[n][1], cell.j + SIDES[n][2])]
        if other and math.abs(other.z - cell.z) <= NAV_STEP then
            local ox, oy = s.ox + other.i * STEP, s.oy + other.j * STEP
            for _, height in ipairs(wayHeights(cell)) do
                -- A ray is stopped by what it enters, so each way marks the cell past the hit.
                if cast(x, y, cell.z + height, ox, oy, other.z + height) then
                    s.blocked[key(other.i, other.j)] = other
                elseif cast(ox, oy, other.z + height, x, y, cell.z + height) then
                    s.blocked[key(cell.i, cell.j)] = cell
                end
            end
        end
    end
end

---How far the floor is below the navmesh at a cell: the lowest found close by, so that what
---stands on the floor is not taken for it.
local function findFloor(cell)
    cell.low = 0
    for di = -2, 2 do
        for dj = -2, 2 do
            local near = state.nav[key(cell.i + di, cell.j + dj)]
            if near and near.top then cell.low = math.min(cell.low, near.top) end
        end
    end
    cell.low = math.max(cell.low, -NAV_LIFT)
end

---Marks the navmesh a mesh loaded in World Builder stands on.
local function testSolid(solid)
    local s = state
    local x0, x1, y0, y1, z0, z1 = math.huge, -math.huge, math.huge, -math.huge, math.huge, -math.huge
    for _, corner in ipairs(solid) do
        x0, x1 = math.min(x0, corner.x), math.max(x1, corner.x)
        y0, y1 = math.min(y0, corner.y), math.max(y1, corner.y)
        z0, z1 = math.min(z0, corner.z), math.max(z1, corner.z)
    end

    -- The navmesh it stands over, and between which heights.
    local under, low, high = {}, math.huge, -math.huge
    local i0, i1 = math.floor((x0 - s.ox) / STEP), math.ceil((x1 - s.ox) / STEP)
    local j0, j1 = math.floor((y0 - s.oy) / STEP), math.ceil((y1 - s.oy) / STEP)
    for i = math.max(i0, -s.radius), math.min(i1, s.radius) do
        for j = math.max(j0, -s.radius), math.min(j1, s.radius) do
            local cell = s.nav[key(i, j)]
            if cell and z1 > cell.z + cell.low + s.lowPart and z0 < cell.z + NAV_TOP then
                under[#under + 1] = cell
                low, high = math.min(low, cell.z + cell.low), math.max(high, cell.z)
            end
        end
    end
    if #under == 0 then return end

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

---Lists the fine cells round everything that is blocked.
local function listFine()
    local s = state
    local coarse = {}
    for _, cell in pairs(s.blocked) do
        for di = -FINE_REACH, FINE_REACH do
            for dj = -FINE_REACH, FINE_REACH do
                local i, j = cell.i + di, cell.j + dj
                local k = key(i, j)
                coarse[k] = s.nav[k] or coarse[k] or { i = i, j = j, z = cell.z, low = cell.low }
            end
        end
    end

    for _, cell in pairs(coarse) do
        for a = -1, 1 do
            for b = -1, 1 do
                s.fineList[#s.fineList + 1] = { i = FINE * cell.i + a, j = FINE * cell.j + b, z = cell.z, low = cell.low }
            end
        end
    end
end

---Keeps the fine cells that have navmesh or are just outside it: what stands further off than
---that is nothing to the navmesh. Its edge runs straight where the navmesh's does.
local function trimFine()
    local s = state
    local list = s.fineList
    local near = {}
    for _, cell in ipairs(list) do
        if cell.nav then
            for di = -NAV_EDGE, NAV_EDGE do
                for dj = -NAV_EDGE, NAV_EDGE do
                    if di * di + dj * dj <= NAV_EDGE * NAV_EDGE + 1 then near[key(cell.i + di, cell.j + dj)] = true end
                end
            end
        end
    end

    s.fineList = {}
    for _, cell in ipairs(list) do
        local k = key(cell.i, cell.j)
        if near[k] then
            s.fine[k] = cell
            s.fineList[#s.fineList + 1] = cell
        end
    end

    for _, item in ipairs(s.hulls) do
        for i = math.floor((item.x0 - s.ox) / FINE_STEP), math.ceil((item.x1 - s.ox) / FINE_STEP) do
            for j = math.floor((item.y0 - s.oy) / FINE_STEP), math.ceil((item.y1 - s.oy) / FINE_STEP) do
                local k = key(i, j)
                local x, y = s.ox + i * FINE_STEP, s.oy + j * FINE_STEP
                if s.fine[k] and item.hull and solids.inside(item.hull, x, y, FINE_MARGIN) then
                    s.marks[k] = s.fine[k]
                elseif s.fine[k] and solids.inside(item.all, x, y, FINE_MARGIN) then
                    s.lows[k] = s.fine[k]
                end
            end
        end
    end
end

---Marks a fine cell something solid stands in, and both cells something stands between.
local function testFine(cell)
    local s = state
    local x, y = s.ox + cell.i * FINE_STEP, s.oy + cell.j * FINE_STEP
    local k = key(cell.i, cell.j)

    if not s.marks[k] then
        local hit = cast(x, y, cell.z + NAV_TOP, x, y, cell.z + cell.low + s.lowPart)
        if hit then (hit.z > cell.z + cell.low + s.minHeight and s.marks or s.lows)[k] = cell end
    end
    for n = 1, 2 do
        local ok = key(cell.i + SIDES[n][1], cell.j + SIDES[n][2])
        local other = s.fine[ok]
        if other and math.abs(other.z - cell.z) <= NAV_STEP and not (s.marks[k] and s.marks[ok]) then
            local ox, oy = s.ox + other.i * FINE_STEP, s.oy + other.j * FINE_STEP
            for _, height in ipairs(wayHeights(cell)) do
                if cast(x, y, cell.z + height, ox, oy, other.z + height) or cast(ox, oy, other.z + height, x, y, cell.z + height) then
                    s.marks[k], s.marks[ok] = cell, other
                    break
                end
            end
        end
    end
end

---Splits cells into groups that touch.
---@param diagonal boolean Cells that only touch at a corner count.
---@return table[] groups Each a list of keys.
local function groupsOf(cells, diagonal)
    local seen, groups, order = {}, {}, {}
    for k in pairs(cells) do order[#order + 1] = k end
    table.sort(order)

    for _, first in ipairs(order) do
        if not seen[first] then
            local group = { first }
            seen[first] = true
            local head = 1
            while group[head] do
                local cell = cells[group[head]]
                head = head + 1
                for di = -1, 1 do
                    for dj = -1, 1 do
                        local k = key(cell.i + di, cell.j + dj)
                        if (diagonal or di == 0 or dj == 0) and cells[k] and not seen[k] then
                            seen[k] = true
                            group[#group + 1] = k
                        end
                    end
                end
            end
            groups[#groups + 1] = group
        end
    end

    return groups
end

---Adds the low parts joined to what is blocked, such as the pallet under a stack of crates.
local function addLowParts()
    local s = state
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

-- Defined with what uses their work, below.
local findFloors, testFloor

-- The steps of a scan, each called over and over until it answers true.
local STAGES = {
    -- The ground that can be walked to.
    function(s)
        if not s.queue[s.head] then return not crossDoors() end
        expand(s.queue[s.head])
        s.head = s.head + 1
        return false
    end,
    -- The navmesh on that ground and at the player's height.
    function(s)
        local n = s.seed
        local width = 2 * s.radius + 1
        if n >= width * width then return true end
        s.seed = n + 1
        local i, j = n % width - s.radius, math.floor(n / width) - s.radius
        local cell = s.cells[key(i, j)]
        readNavmesh(i, j, cell and cell.z or s.oz, 1.5)
        return false
    end,
    -- And on from there, over ramps and stairs.
    function(s)
        local cell = s.navQueue[s.navHead]
        if not cell then return true end
        s.navHead = s.navHead + 1
        for _, side in ipairs(SIDES) do readNavmesh(cell.i + side[1], cell.j + side[2], cell.z, NAV_STEP) end
        return false
    end,
    -- The floor under it.
    function(s)
        local cell = s.navQueue[s.topHead]
        if not cell then
            for _, read in ipairs(s.navQueue) do findFloor(read) end
            return true
        end
        s.topHead = s.topHead + 1
        readTop(cell)
        return false
    end,
    -- What stands on it.
    function(s)
        local cell = s.navQueue[s.testHead]
        if not cell then return true end
        s.testHead = s.testHead + 1
        testNavmesh(cell)
        return false
    end,
    -- And what is loaded in World Builder with no collision of its own.
    function(s)
        if not s.solids then
            if not solids.ready() then return false end
            s.solids = solids.collect()
        end
        local solid = s.solids[s.solidHead]
        if not solid then
            listFine()
            return true
        end
        s.solidHead = s.solidHead + 1
        testSolid(solid)
        return false
    end,
    -- The navmesh round all of that, on finer cells.
    function(s)
        local cell = s.fineList[s.probeHead]
        if not cell then
            trimFine()
            return true
        end
        s.probeHead = s.probeHead + 1
        local height = navmeshHeight(s.ox + cell.i * FINE_STEP, s.oy + cell.j * FINE_STEP, cell.z, NAV_STEP)
        if height then cell.z, cell.nav = height, true end
        return false
    end,
    -- What stands on it, for the outline.
    function(s)
        local cell = s.fineList[s.fineHead]
        if not cell then
            addLowParts()
            return true
        end
        s.fineHead = s.fineHead + 1
        testFine(cell)
        return false
    end,
    -- The ground that wants floor, on finer cells.
    function(s)
        if not s.floorGroups then
            s.floorGroups, s.floorCells, s.floorList, s.floorSolid = {}, {}, {}, {}
            findFloors()
        end
        local cell = s.floorList[s.floorHead]
        if not cell then return true end
        s.floorHead = s.floorHead + 1
        testFloor(cell)
        return false
    end
}

---The cell of a group nearest its middle, as a point.
local function middleOf(cells, group, step)
    local x, y = 0, 0
    for _, k in ipairs(group) do x, y = x + cells[k].i / #group, y + cells[k].j / #group end
    local best, bestDistance = nil, math.huge
    for _, k in ipairs(group) do
        local distance = (cells[k].i - x) ^ 2 + (cells[k].j - y) ^ 2
        if distance < bestDistance then best, bestDistance = cells[k], distance end
    end
    step = step or STEP
    return { x = state.ox + best.i * step, y = state.oy + best.j * step, z = best.z }
end

local function suggestion(kind, middle, fields)
    fields.kind, fields.x, fields.y, fields.z = kind, middle.x, middle.y, middle.z
    fields.area = fields.area or 0
    fields.distance = math.sqrt((middle.x - state.ox) ^ 2 + (middle.y - state.oy) ^ 2)
    return fields
end

local function outlineOptions(simplify)
    return { step = FINE_STEP, originX = state.ox, originY = state.oy, sameFacing = 0.985, planeTolerance = 0.12,
        minArea = 0.5, simplify = simplify, linkSpacing = 3, twoWayHeight = 1 }
end

---Finds the ground that wants floor, and lists the fine cells there and round it.
function findFloors()
    local s = state

    local function open(a, b) return s.edges[edgeKey(a, b)] == true end

    -- A person's centre can be where every way to the eight cells round it is open.
    local standing, new = {}, {}
    for k, cell in pairs(s.cells) do
        local ok = true
        for _, side in ipairs(SIDES) do
            ok = ok and open(k, key(cell.i + side[1], cell.j + side[2]))
        end
        for _, di in ipairs({ -1, 1 }) do
            for _, dj in ipairs({ -1, 1 }) do
                local corner = key(cell.i + di, cell.j + dj)
                ok = ok and open(key(cell.i + di, cell.j), corner) and open(key(cell.i, cell.j + dj), corner)
            end
        end
        if ok then
            standing[k] = cell
            if not cell.covered then new[k] = cell end
        end
    end

    -- A strip under three cells wide is the gap the game leaves along its walls, not missing floor.
    local wide = {}
    for _, cell in pairs(new) do
        local core = true
        for di = -1, 1 do
            for dj = -1, 1 do core = core and new[key(cell.i + di, cell.j + dj)] ~= nil end
        end
        if core then
            for di = -1, 1 do
                for dj = -1, 1 do
                    local k = key(cell.i + di, cell.j + dj)
                    wide[k] = new[k]
                end
            end
        end
    end

    -- The places missing navmesh that have it all round: nothing solid is beside any of their cells.
    local bare, hole = {}, {}
    for k, cell in pairs(s.cells) do
        if not cell.covered then bare[k] = cell end
    end
    for _, group in ipairs(groupsOf(bare, false)) do
        local enclosed = true
        for _, k in ipairs(group) do enclosed = enclosed and standing[k] ~= nil end
        if enclosed then
            for _, k in ipairs(group) do hole[k] = true end
        end
    end

    for _, group in ipairs(groupsOf(wide, false)) do
        local area = #group * STEP * STEP
        if area >= (hole[group[1]] and MIN_HOLE_FILL or settings.navmeshScanMinArea) then
            -- The group and the ground beside it, read again on fine cells.
            local near, fine = {}, {}
            for _, k in ipairs(group) do
                local cell = s.cells[k]
                for di = -3, 3 do
                    for dj = -3, 3 do
                        local nk = key(cell.i + di, cell.j + dj)
                        near[nk] = s.cells[nk]
                    end
                end
            end
            for _, cell in pairs(near) do
                for a = -1, 1 do
                    for b = -1, 1 do
                        local dx, dy = a * FINE_STEP, b * FINE_STEP
                        local one = { i = FINE * cell.i + a, j = FINE * cell.j + b, nx = cell.nx, ny = cell.ny, nz = cell.nz,
                            z = cell.z - (cell.nx * dx + cell.ny * dy) / cell.nz }
                        local k = key(one.i, one.j)
                        fine[k] = one
                        if not s.floorCells[k] then
                            s.floorCells[k] = one
                            s.floorList[#s.floorList + 1] = one
                        end
                    end
                end
            end
            s.floorGroups[#s.floorGroups + 1] = { group = group, area = area, fine = fine }
        end
    end
end

---Reads one fine cell of ground that may get floor: whether navmesh is there, and what stands in
---it or between it and the next.
function testFloor(cell)
    local s = state
    local x, y = s.ox + cell.i * FINE_STEP, s.oy + cell.j * FINE_STEP
    local k = key(cell.i, cell.j)
    cell.bare = navmeshHeight(x, y, cell.z, NAV_STEP) == nil

    if cast(x, y, cell.z + HEAD_ROOM - 0.1, x, y, cell.z + s.minHeight) then s.floorSolid[k] = true end
    for n = 1, 2 do
        local ox, oy = x + SIDES[n][1] * FINE_STEP, y + SIDES[n][2] * FINE_STEP
        local ok = key(cell.i + SIDES[n][1], cell.j + SIDES[n][2])
        for _, height in ipairs({ s.minHeight + 0.03, math.max(s.minHeight + 0.03, NAV_HEIGHTS[1]), math.max(s.minHeight + 0.03, NAV_HEIGHTS[2]) }) do
            local z = cell.z + height
            if cast(x, y, z, ox, oy, z) or cast(ox, oy, z, x, y, z) then
                s.floorSolid[k], s.floorSolid[ok] = true, true
                break
            end
        end
    end
end

---Takes off what is only a cell or two wide and leads nowhere.
local function withoutSpurs(cells)
    local core, out = {}, {}
    for k, cell in pairs(cells) do
        local whole = true
        for _, side in ipairs(SIDES) do whole = whole and cells[key(cell.i + side[1], cell.j + side[2])] ~= nil end
        if whole then core[k] = cell end
    end
    for k, cell in pairs(core) do
        out[k] = cell
        for _, side in ipairs(SIDES) do
            local nk = key(cell.i + side[1], cell.j + side[2])
            out[nk] = cells[nk]
        end
    end
    return out
end

---The ground that wants floor.
local function floorSuggestions(out)
    local s = state

    -- A person's centre keeps their width from everything solid.
    local tight = {}
    for k in pairs(s.floorSolid) do
        local i, j = outline.cell(k)
        for di = -CUT_GAP, CUT_GAP do
            for dj = -CUT_GAP, CUT_GAP do
                if di * di + dj * dj <= CUT_GAP * CUT_GAP + 1 then tight[key(i + di, j + dj)] = true end
            end
        end
    end

    for _, floor in ipairs(s.floorGroups) do
        local group, area, fine = floor.group, floor.area, floor.fine
        -- Where navmesh is missing, and a little over the edge of what is there.
        local reach, cells = {}, {}
        for k, one in pairs(fine) do
            if one.bare and not tight[k] then
                for di = -FLOOR_OVERLAP, FLOOR_OVERLAP do
                    for dj = -FLOOR_OVERLAP, FLOOR_OVERLAP do
                        local nk = key(one.i + di, one.j + dj)
                        if di * di + dj * dj <= FLOOR_OVERLAP * FLOOR_OVERLAP and not tight[nk] then reach[nk] = fine[nk] end
                    end
                end
            end
        end
        -- Only what joins the ground this is about: not a strip behind a chair.
        for _, part in ipairs(groupsOf(reach, false)) do
            local of = {}
            for _, k in ipairs(part) do of[k] = reach[k] end
            local touches = false
            for _, k in ipairs(group) do
                touches = touches or of[key(FINE * s.cells[k].i, FINE * s.cells[k].j)] ~= nil
            end
            if touches then
                for k, one in pairs(of) do cells[k] = one end
            end
        end

        cells = withoutSpurs(cells)
        if next(cells) then
            local made = outline.build(cells, {}, outlineOptions(FLOOR_STRAIGHT))
            local cuts = {}
            for _, cut in ipairs(made.cuts) do
                local x, y, z = 0, 0, 0
                for _, point in ipairs(cut.points) do
                    x, y, z = x + point.x / #cut.points, y + point.y / #cut.points, z + point.z / #cut.points
                end
                -- A hole the navmesh already fills is not a hole.
                if not hasNavmesh(x, y, z) then cuts[#cuts + 1] = cut end
            end
            for _, floor in ipairs(made.floors) do floor.surface = builder.surfaceAround(floor.points) end
            if #made.floors > 0 then
                out[#out + 1] = suggestion("floor", middleOf(s.cells, group), { area = area, floors = made.floors, cuts = cuts })
            end
        end
    end
end

---Fills the gaps one fine cell wide between blocked cells.
local function closed(cells)
    local grown = {}
    for _, cell in pairs(cells) do
        for di = -1, 1 do
            for dj = -1, 1 do
                local k = key(cell.i + di, cell.j + dj)
                grown[k] = grown[k] or cells[k] or { i = cell.i + di, j = cell.j + dj, z = cell.z }
            end
        end
    end

    local out = {}
    for k, cell in pairs(grown) do
        local inside = true
        for di = -1, 1 do
            for dj = -1, 1 do inside = inside and grown[key(cell.i + di, cell.j + dj)] ~= nil end
        end
        if cells[k] or inside then out[k] = cell end
    end
    return out
end

---Widens blocked cells by the width of a person, so that nobody walks with half of them inside.
local function widened(cells)
    local out = {}
    for k, cell in pairs(cells) do out[k] = cell end
    for _, cell in pairs(cells) do
        for di = -CUT_GAP, CUT_GAP do
            for dj = -CUT_GAP, CUT_GAP do
                if di * di + dj * dj <= CUT_GAP * CUT_GAP + 1 then
                    local k = key(cell.i + di, cell.j + dj)
                    out[k] = out[k] or { i = cell.i + di, j = cell.j + dj, z = cell.z }
                end
            end
        end
    end
    return out
end

---The outlines of a group of fine cells, as grid corners. A cut-out cannot have a hole, so a group
---round a place to stand, such as the walls of a room, is cut in two across it.
local function outlinesOf(cells, depth)
    local outer = {}
    for _, loop in ipairs(outline.loops(cells)) do
        if loop.area > 0 then
            outer[#outer + 1] = loop.points
        elseif -loop.area * FINE_STEP * FINE_STEP >= MIN_HOLE and depth < 8 then
            local middle = 0
            for _, point in ipairs(loop.points) do middle = middle + point[1] / #loop.points end
            local low, high = {}, {}
            for k, cell in pairs(cells) do
                if cell.i < middle then low[k] = cell else high[k] = cell end
            end
            local both = outlinesOf(low, depth + 1)
            for _, points in ipairs(outlinesOf(high, depth + 1)) do both[#both + 1] = points end
            return both
        end
    end
    return outer
end

---The navmesh that something solid stands on.
local function cutSuggestions(out)
    local s = state
    local cells = closed(s.marks)

    for _, group in ipairs(groupsOf(cells, true)) do
        local own, onNavmesh = {}, {}
        for _, k in ipairs(group) do
            local cell = cells[k]
            own[k] = cell
            if cell.nav then onNavmesh[#onNavmesh + 1] = k end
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

            local cuts = {}
            local function add(outlined)
                local points = {}
                for index, point in ipairs(outlined) do
                    points[index] = { x = s.ox + (point[1] - 0.5) * FINE_STEP, y = s.oy + (point[2] - 0.5) * FINE_STEP, z = heightAt(point[1], point[2]) }
                end
                if #points >= 3 then cuts[#cuts + 1] = { points = points } end
            end

            -- A person's width is put round the outline. Where that would fold it over itself, it is
            -- put round the cells and outlined after.
            local grown = {}
            for _, loop in ipairs(outlinesOf(own, 0)) do
                -- A cell or two that only touch the rest at a corner are no shape of their own.
                if grown and #loop >= MIN_SIDES then
                    local wider = outline.grow(outline.fit(loop, CUT_STRAIGHT), CUT_GAP)
                    if wider then grown[#grown + 1] = wider else grown = nil end
                end
            end
            if not grown then
                grown = {}
                for _, loop in ipairs(outlinesOf(widened(own), 0)) do grown[#grown + 1] = outline.fit(loop, CUT_STRAIGHT) end
            end
            for _, outlined in ipairs(grown) do add(outlined) end
            if #cuts > 0 then
                out[#out + 1] = suggestion("cut", middleOf(cells, onNavmesh, FINE_STEP), { area = area, cuts = cuts })
            end
        end
    end
end

---The doors with floor on both sides and no way through.
local function doorSuggestions(out)
    local s = state

    ---Whether there is floor by a point, the game's or some that is being suggested.
    local function floorBy(point)
        if hasNavmesh(point.x, point.y, point.z, 1) then return true end
        for _, other in ipairs(out) do
            for _, floor in ipairs(other.floors or {}) do
                for index, a in ipairs(floor.points) do
                    local b = floor.points[index % #floor.points + 1]
                    local ex, ey = b.x - a.x, b.y - a.y
                    local t = math.max(0, math.min(1, ((point.x - a.x) * ex + (point.y - a.y) * ey) / math.max(1e-6, ex * ex + ey * ey)))
                    local dx, dy = point.x - a.x - ex * t, point.y - a.y - ey * t
                    if dx * dx + dy * dy <= 1 and math.abs(a.z + (b.z - a.z) * t - point.z) <= 1 then return true end
                end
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
        if not twice and not doors.joined(door) and not doors.linked(door) and floorBy(door.front) and floorBy(door.back) then
            out[#out + 1] = suggestion("door", door, { door = door })
        end
    end
end

local function isRejected(item)
    for _, entry in ipairs(document.rejected) do
        if entry.kind == item.kind and (entry.x - item.x) ^ 2 + (entry.y - item.y) ^ 2 + (entry.z - item.z) ^ 2
            <= SAME_SPOT[item.kind] ^ 2 then
            return true
        end
    end
    return false
end

---@param fresh boolean? Straight after a scan.
local function describe(fresh)
    local count = #navmeshScan.suggestions
    if count == 0 and not fresh then
        navmeshScan.status = "Nothing left on the list."
    elseif count == 0 then
        navmeshScan.status = string.format("Nothing to suggest within %.0f m of you.", settings.navmeshScanReach)
    else
        navmeshScan.status = string.format("%d suggestion%s within %.0f m of you.", count, count == 1 and "" or "s", settings.navmeshScanReach)
    end
end

local function finish()
    local found = {}
    floorSuggestions(found)
    cutSuggestions(found)
    doorSuggestions(found)

    local kept = {}
    for _, item in ipairs(found) do
        if not isRejected(item) then kept[#kept + 1] = item end
    end
    table.sort(kept, function(a, b) return a.distance < b.distance end)

    state = nil
    navmeshScan.running = false
    navmeshScan.suggestions = kept
    navmeshScan.selected = nil
    describe(true)
end

---Starts a scan round the player, in place of the last one's suggestions.
function navmeshScan.start()
    fileName = document.name

    local position = GetPlayer():GetWorldPosition()
    local reach = settings.navmeshScanReach
    centre = { x = position.x, y = position.y, z = position.z }
    scanId = scanId + 1
    navmeshScan.placed = true

    state = { ox = position.x, oy = position.y, oz = position.z, radius = math.floor(reach / STEP),
        stage = 1, cells = {}, edges = {}, queue = {}, head = 1, doors = {}, movers = {},
        seed = 0, nav = {}, navQueue = {}, navHead = 1, topHead = 1, testHead = 1, blocked = {}, minHeight = math.max(settings.navmeshScanMinHeight, LEAST_HEIGHT),
        solidHead = 1, hulls = {}, fine = {}, fineList = {}, fineHead = 1, probeHead = 1, floorHead = 1, marks = {}, lows = {} }
    state.lowPart = math.min(LOW_PART, state.minHeight)
    solids.ask(position.x, position.y, reach)
    state.movers = moversAround(reach + 10)
    for _, entity in ipairs(doors.around(reach + 2)) do
        local door = doors.layout(entity)
        if (door.x - position.x) ^ 2 + (door.y - position.y) ^ 2 <= reach * reach and math.abs(door.z - position.z) <= 4 then
            state.doors[#state.doors + 1] = door
        end
    end

    local ground, normal = groundAt(position.x, position.y, position.z)
    if ground then addCell(0, 0, ground, normal) end

    navmeshScan.running = true
    navmeshScan.suggestions = {}
    navmeshScan.selected = nil
    navmeshScan.status = "Looking round you..."
end

---Stops a scan and forgets its suggestions.
function navmeshScan.cancel()
    state, centre = nil, nil
    navmeshScan.placed = false
    navmeshScan.running = false
    navmeshScan.suggestions = {}
    navmeshScan.selected = nil
    navmeshScan.status = ""
end

-- Sides of the ring that shows how far a scan looks.
local RING_SIDES = 96

---A flat ring at the player's feet: round the scan, or round the player until there is one.
---@param share number Its size, as a share of how far the scan looks.
---@return table[] points
function navmeshScan.ring(share)
    local middle = navmeshScan.placed and centre or GetPlayer():GetWorldPosition()
    local radius = settings.navmeshScanReach * share
    local points = {}
    for side = 1, RING_SIDES do
        local angle = 2 * math.pi * side / RING_SIDES
        points[side] = { x = middle.x + radius * math.cos(angle), y = middle.y + radius * math.sin(angle), z = middle.z }
    end

    return points
end

---Called every frame in the world.
function navmeshScan.tick()
    if fileName ~= document.name then
        navmeshScan.cancel()
        fileName = document.name
    end
    if not state then return end

    local started = os.clock()
    while os.clock() - started < FRAME_BUDGET do
        if STAGES[state.stage](state) then
            state.stage = state.stage + 1
            if not STAGES[state.stage] then
                finish()
                return
            end
        end
    end
end

---Takes a suggestion off the list. The one after it is picked, so a list can be gone through.
local function take(index)
    local item = table.remove(navmeshScan.suggestions, index)
    navmeshScan.selected = #navmeshScan.suggestions > 0 and math.min(index, #navmeshScan.suggestions) or nil
    return item
end

---Puts a suggestion into the open file.
---@param index integer
function navmeshScan.accept(index)
    if not navmeshScan.suggestions[index] then return end
    local item = take(index)

    local function shape(kind, points, shrink, gameTile, surface)
        local at = document.addShape(kind, points, surface or 3, shrink)
        document.shapes[at].gameTile = gameTile
    end

    -- A suggestion's outline has a person's width in it already.
    for _, floor in ipairs(item.floors or {}) do shape("floor", floor.points, false, nil, floor.surface) end
    for _, cut in ipairs(item.cuts or {}) do
        if item.kind == "cut" then shape("cut", cut.points, false, true) else shape("cut", cut.points, false, false) end
    end
    if item.door then doors.add(item.door) end
    describe()
end

---Takes a suggestion off the list for good: later scans leave it out.
---@param index integer
function navmeshScan.reject(index)
    if not navmeshScan.suggestions[index] then return end
    local item = take(index)
    document.reject({ kind = item.kind, x = item.x, y = item.y, z = item.z })
    describe()
end

function navmeshScan.acceptAll()
    while #navmeshScan.suggestions > 0 do navmeshScan.accept(1) end
end

function navmeshScan.rejectAll()
    while #navmeshScan.suggestions > 0 do navmeshScan.reject(1) end
end

---What an undo needs to put the suggestions back.
function navmeshScan.capture()
    local list = {}
    for index, item in ipairs(navmeshScan.suggestions) do list[index] = item end
    return { id = scanId, list = list }
end

---Puts captured suggestions back, when they are this scan's.
function navmeshScan.restore(captured)
    if captured.id ~= scanId or not navmeshScan.placed or navmeshScan.running then return end
    navmeshScan.suggestions = {}
    for index, item in ipairs(captured.list) do navmeshScan.suggestions[index] = item end
    navmeshScan.selected = nil
    describe()
end

---Forgets every rejection in the open file: the next scan suggests them again.
function navmeshScan.forgetRejected()
    document.rejected = {}
    document.note()
end

return navmeshScan
