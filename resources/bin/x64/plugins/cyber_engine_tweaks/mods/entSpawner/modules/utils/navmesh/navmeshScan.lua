---Looks at the ground round the player and suggests changes to the navmesh: floor where there is
---none, cut-outs where something solid stands on it, and links for doors NPCs cannot get through.
---Nothing is changed until a suggestion is accepted. The measuring is spread over frames.

local document = require("modules/utils/navmesh/navmeshDocument")
local outline = require("modules/utils/navmesh/navmeshOutline")
local doors = require("modules/utils/navmesh/navmeshDoors")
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
---@field floors table[]? Outlines of new floor, each { points }.
---@field cuts table[]? Outlines to cut out, each { points }.
---@field door navmeshDoorLayout?

---Whether a scan is under way.
navmeshScan.running = false
---One line for the user.
navmeshScan.status = ""
---@type navmeshSuggestion[]
navmeshScan.suggestions = {}
---Called when a scan has finished.
---@type function?
navmeshScan.onDone = nil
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
local STRAIGHT = 1.5
-- A cell whose middle is this near (metres) a loaded mesh is blocked by it, on each size of cell.
local SOLID_MARGIN, FINE_MARGIN = 0.15, 0.05
-- New floor reaches this many cells over the navmesh beside it, so that the two join.
local OVERLAP = 2
-- The area of the navmesh that is a layer in the air.
local DRONES = 16

-- The player has to have stood within this far (metres) for this long (seconds): the game takes
-- a moment to load the doors round a new place.
local STILL_DISTANCE, STILL_SECONDS = 0.5, 1
-- A suggestion this close (metres) to a rejected one of its kind is the same one.
local SAME_SPOT = { floor = 3, cut = 1.5, door = 1 }

local SIDES = { { 1, 0 }, { 0, 1 }, { -1, 0 }, { 0, -1 } }
local key = outline.key

local state = nil
-- Where the last scan was made, and for which file.
local centre, fileName = nil, nil
local stillAt, stillSince = nil, 0
-- Whether a scan was asked for and has not started.
local waiting = false
-- What was accepted and rejected, newest last, for undo.
local history = {}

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

local function outlineOptions()
    return { step = STEP, originX = state.ox, originY = state.oy, sameFacing = 0.985, planeTolerance = 0.12,
        minArea = 1, simplify = 0.75, linkSpacing = 3, twoWayHeight = 1 }
end

---The ground that wants floor.
local function floorSuggestions(out)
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

    for _, group in ipairs(groupsOf(wide, false)) do
        local area = #group * STEP * STEP
        if area >= settings.navmeshScanMinArea then
            local cells, edge = {}, {}
            for _, k in ipairs(group) do cells[k], edge[#edge + 1] = s.cells[k], k end
            for _ = 1, OVERLAP do
                local ring = {}
                for _, k in ipairs(edge) do
                    local cell = cells[k]
                    for _, side in ipairs(SIDES) do
                        local nk = key(cell.i + side[1], cell.j + side[2])
                        if standing[nk] and not cells[nk] then
                            cells[nk] = standing[nk]
                            ring[#ring + 1] = nk
                        end
                    end
                end
                edge = ring
            end

            local made = outline.build(cells, {}, outlineOptions())
            local cuts = {}
            for _, cut in ipairs(made.cuts) do
                local x, y, z = 0, 0, 0
                for _, point in ipairs(cut.points) do
                    x, y, z = x + point.x / #cut.points, y + point.y / #cut.points, z + point.z / #cut.points
                end
                -- A hole the navmesh already fills is not a hole.
                if not hasNavmesh(x, y, z) then cuts[#cuts + 1] = cut end
            end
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
                for di = -3, 3 do
                    for dj = -3, 3 do
                        local cell = own[key(fi + di, fj + dj)]
                        if cell and di * di + dj * dj < bestDistance then best, bestDistance = cell.z, di * di + dj * dj end
                    end
                end
                return best
            end

            local cuts = {}
            for _, loop in ipairs(outlinesOf(own, 0)) do
                local points = {}
                -- A cell or two that only touch the rest at a corner are no shape of their own.
                if #loop < MIN_SIDES then loop = {} end
                for index, point in ipairs(outline.fit(loop, STRAIGHT)) do
                    points[index] = { x = s.ox + (point[1] - 0.5) * FINE_STEP, y = s.oy + (point[2] - 0.5) * FINE_STEP, z = heightAt(point[1], point[2]) }
                end
                if #points >= 3 then cuts[#cuts + 1] = { points = points } end
            end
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
        navmeshScan.status = "That was all of them."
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
    if navmeshScan.onDone then navmeshScan.onDone() end
end

---Starts a scan round the player, in place of the last one's suggestions.
function navmeshScan.start()
    if fileName ~= document.name then
        history = {}
        fileName = document.name
    end

    local position = GetPlayer():GetWorldPosition()
    local reach = settings.navmeshScanReach
    centre = { x = position.x, y = position.y, z = position.z }
    waiting = false

    state = { ox = position.x, oy = position.y, oz = position.z, radius = math.floor(reach / STEP),
        stage = 1, cells = {}, edges = {}, queue = {}, head = 1, doors = {}, movers = {},
        seed = 0, nav = {}, navQueue = {}, navHead = 1, topHead = 1, testHead = 1, blocked = {}, minHeight = math.max(settings.navmeshScanMinHeight, LEAST_HEIGHT),
        solidHead = 1, hulls = {}, fine = {}, fineList = {}, fineHead = 1, probeHead = 1, marks = {}, lows = {} }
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

---Asks for one scan. It starts once the player has stood still.
function navmeshScan.request()
    navmeshScan.cancel()
    waiting, stillAt = true, nil
    navmeshScan.status = "Stand still for a second and it starts."
end

---Takes back a request for a scan that has not started.
function navmeshScan.withdraw()
    if waiting then navmeshScan.cancel() end
end

---Stops a scan and forgets its suggestions.
function navmeshScan.cancel()
    state, centre = nil, nil
    waiting = false
    navmeshScan.running = false
    navmeshScan.suggestions = {}
    navmeshScan.selected = nil
    navmeshScan.status = ""
end

-- Sides of the ring that shows how far a scan looks.
local RING_SIDES = 96

---A flat ring at the player's feet: round the scan under way, or round the player.
---@param share number Its size, as a share of how far the scan looks.
---@return table[] points
function navmeshScan.ring(share)
    local middle = state and centre or GetPlayer():GetWorldPosition()
    local radius = settings.navmeshScanReach * share
    local points = {}
    for side = 1, RING_SIDES do
        local angle = 2 * math.pi * side / RING_SIDES
        points[side] = { x = middle.x + radius * math.cos(angle), y = middle.y + radius * math.sin(angle), z = middle.z }
    end

    return points
end

---Whether the player has stood still long enough for a scan to start.
local function still()
    local position = GetPlayer():GetWorldPosition()
    local now = os.clock()
    if not stillAt or (position.x - stillAt.x) ^ 2 + (position.y - stillAt.y) ^ 2 + (position.z - stillAt.z) ^ 2 > STILL_DISTANCE ^ 2 then
        stillAt, stillSince = { x = position.x, y = position.y, z = position.z }, now
    end
    return now - stillSince >= STILL_SECONDS
end

---Called every frame while the editor is on.
---@param canStart boolean Whether a scan asked for may start: the tab that shows it is on screen.
function navmeshScan.tick(canStart)
    if fileName ~= document.name then
        -- A scan on its way is for the file that is open now; what an older one found is not.
        if waiting then navmeshScan.request() else navmeshScan.cancel() end
        history = {}
        fileName = document.name
    end

    if not state then
        if waiting and canStart and still() then navmeshScan.start() end
        return
    end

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
    local added = {}

    local function shape(kind, points, shrink, gameTile)
        local at = document.addShape(kind, points, 3, shrink)
        document.shapes[at].gameTile = gameTile
        added[#added + 1] = document.shapes[at]
    end

    -- A suggested floor's outline is where a person's centre can go, so nothing is shrunk again.
    for _, floor in ipairs(item.floors or {}) do shape("floor", floor.points, false, nil) end
    for _, cut in ipairs(item.cuts or {}) do
        if item.kind == "cut" then shape("cut", cut.points, true, true) else shape("cut", cut.points, false, false) end
    end
    if item.door then
        added[#added + 1] = document.links[doors.add(item.door)]
    end

    history[#history + 1] = { item = item, added = added }
    describe()
end

---Takes a suggestion off the list for good: later scans leave it out.
---@param index integer
function navmeshScan.reject(index)
    if not navmeshScan.suggestions[index] then return end
    local item = take(index)
    local entry = { kind = item.kind, x = item.x, y = item.y, z = item.z }
    document.reject(entry)
    history[#history + 1] = { item = item, rejected = entry }
    describe()
end

function navmeshScan.acceptAll()
    while #navmeshScan.suggestions > 0 do navmeshScan.accept(1) end
end

function navmeshScan.rejectAll()
    while #navmeshScan.suggestions > 0 do navmeshScan.reject(1) end
end

local function removeFrom(list, thing)
    for index, entry in ipairs(list) do
        if entry == thing then
            table.remove(list, index)
            return
        end
    end
end

---Whether there is an accept or a reject to take back.
function navmeshScan.canUndo()
    return #history > 0
end

---Takes back the last accept or reject, and puts the suggestion back on the list.
---@return boolean undone False when there is nothing to take back.
function navmeshScan.undo()
    local last = table.remove(history)
    if not last then return false end

    for _, thing in ipairs(last.added or {}) do
        removeFrom(document.shapes, thing)
        removeFrom(document.links, thing)
    end
    if last.rejected then removeFrom(document.rejected, last.rejected) end
    document.touch()

    table.insert(navmeshScan.suggestions, 1, last.item)
    navmeshScan.selected = 1
    describe()
    return true
end

---Forgets every rejection in the open file, and scans again.
function navmeshScan.forgetRejected()
    document.rejected = {}
    document.touch()
    for index = #history, 1, -1 do
        if history[index].rejected then table.remove(history, index) end
    end
    navmeshScan.start()
end

return navmeshScan
