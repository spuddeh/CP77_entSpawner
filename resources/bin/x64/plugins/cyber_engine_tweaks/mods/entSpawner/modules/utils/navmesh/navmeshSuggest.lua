---Measures the ground round a clicked point with raycasts and fills the parts with no navmesh:
---floors, cut-outs, links at ledges and links onto the navmesh that is already there. The measuring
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

local function finish()
    local s = state
    state = nil
    navmeshSuggest.running = false

    local kept, joins, covered = standable(s)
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

    if #result.floors == 0 then
        navmeshSuggest.status = covered > 0
            and "This ground already has navmesh, so there was nothing to fill."
            or "Nothing wide enough for a person to walk was found there."
        return
    end

    document.addBatch(result)
    navmeshSuggest.status = string.format("Added %d floors, %d cut-outs and %d links. Right click removes them.",
        #result.floors, #result.cuts, #result.links)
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
        count = 1, edges = {}, ledges = {}, queue = { first }, head = 1
    }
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

    if state.queue[state.head] then
        navmeshSuggest.status = string.format("Measuring... %.0f square metres so far", state.count * STEP * STEP)
    else
        finish()
    end
end

return navmeshSuggest
