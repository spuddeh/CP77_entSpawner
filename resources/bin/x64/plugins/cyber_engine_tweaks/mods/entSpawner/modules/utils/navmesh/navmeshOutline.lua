---Turns a grid of measured walkable cells into floors, cut-outs and links. No game calls, so it
---runs anywhere Lua does.
---
---Cell (i, j) is a square of side `step` centred on (originX + i * step, originY + j * step).
---Grid corner (i, j) is that cell's low corner.

local navmeshOutline = {}

-- Grid indices stay within +-2047 of the origin.
local SPAN = 4096

---@param i integer
---@param j integer
---@return integer
local function key(i, j)
    return (i + SPAN / 2) * SPAN + (j + SPAN / 2)
end

navmeshOutline.key = key

---The cell a key is of.
---@return integer i
---@return integer j
function navmeshOutline.cell(k)
    return math.floor(k / SPAN) - SPAN / 2, k % SPAN - SPAN / 2
end

-- Neighbours across the four sides, counter-clockwise from the low-y side, with the grid corners
-- the shared side runs between when the cell is on its left.
local SIDES = {
    { di = 0, dj = -1, a = { 0, 0 }, b = { 1, 0 } },
    { di = 1, dj = 0, a = { 1, 0 }, b = { 1, 1 } },
    { di = 0, dj = 1, a = { 1, 1 }, b = { 0, 1 } },
    { di = -1, dj = 0, a = { 0, 1 }, b = { 0, 0 } }
}

-- What to add to a cell's key for the cells beside it, in the order of SIDES.
local BESIDE = { -1, SPAN, 1, -SPAN }

-- Two cells beside each other that differ more than this in height, metres, are on two floors.
local DROP = 0.5

---Height of a region's plane at a grid position.
local function planeZ(region, gi, gj, step)
    local fitted = region.fitted
    if fitted then return fitted.z + fitted.a * (gi - fitted.i) + fitted.b * (gj - fitted.j) end

    local ref = region.ref
    return ref.z - (ref.nx * (gi - ref.i) + ref.ny * (gj - ref.j)) * step / ref.nz
end

---The keys of some cells, lowest first.
---@param cells table<integer, { i: integer, j: integer }>
---@return integer[]
local function inOrder(cells)
    local minI, maxI, minJ, maxJ, count = math.huge, -math.huge, math.huge, -math.huge, 0
    for _, cell in pairs(cells) do
        local i, j = cell.i, cell.j
        if i < minI then minI = i end
        if i > maxI then maxI = i end
        if j < minJ then minJ = j end
        if j > maxJ then maxJ = j end
        count = count + 1
    end

    local order, n = {}, 0
    if count == 0 then return order end
    -- Looking at every place there could be one is faster than sorting, unless they are few and far between.
    if (maxI - minI + 1) * (maxJ - minJ + 1) > 12 * count then
        for k in pairs(cells) do
            n = n + 1
            order[n] = k
        end
        table.sort(order)
        return order
    end
    for i = minI, maxI do
        local first = key(i, minJ)
        for k = first, first + maxJ - minJ do
            if cells[k] then
                n = n + 1
                order[n] = k
            end
        end
    end
    return order
end

navmeshOutline.inOrder = inOrder

-- Cells looked at in one go.
local PART = 12000

---Groups cells into regions that each lie on one plane, some cells at a time.
---@return fun(): boolean step Answers whether there is more to do.
---@return table<integer, integer> label Cell key to region index.
---@return table[] regions
local function segment(cells, order, step, opts)
    local label, regions = {}, {}
    local facingLeast, tolerance = opts.sameFacing, opts.planeTolerance
    local at, count = 1, #order
    local queue, head, tail, id = {}, 1, 0, 0
    local nx, ny, nz, si, sj, regionI, regionJ, regionZ

    return function()
        for _ = 1, PART do
            if head <= tail then
                local k = queue[head]
                head = head + 1
                for side = 1, 4 do
                    local nk = k + BESIDE[side]
                    if not label[nk] then
                        local other = cells[nk]
                        if other and other.nx * nx + other.ny * ny + other.nz * nz >= facingLeast
                            and math.abs(other.z - regionZ + si * (other.i - regionI) + sj * (other.j - regionJ)) <= tolerance then
                            label[nk] = id
                            tail = tail + 1
                            queue[tail] = nk
                        end
                    end
                end
            else
                if id > 0 then regions[id].count = tail end
                while at <= count and label[order[at]] do at = at + 1 end
                local start = order[at]
                if not start then return false end

                local ref = cells[start]
                nx, ny, nz = ref.nx, ref.ny, ref.nz
                si, sj = nx * step / nz, ny * step / nz
                regionI, regionJ, regionZ = ref.i, ref.j, ref.z
                id = id + 1
                regions[id] = { ref = ref, count = 0 }
                queue[1], head, tail = start, 1, 1
                label[start] = id
            end
        end
        return true
    end, label, regions
end

---Lays the plane of each region through all of its cells, in place of the one its first cell gave.
local function fitPlanes(cells, label, regions)
    local sums = {}
    for k, id in pairs(label) do
        local cell, s = cells[k], sums[id] or { n = 0, i = 0, j = 0, z = 0, ii = 0, jj = 0, ij = 0, iz = 0, jz = 0 }
        sums[id] = s
        s.n, s.i, s.j, s.z = s.n + 1, s.i + cell.i, s.j + cell.j, s.z + cell.z
        s.ii, s.jj, s.ij = s.ii + cell.i * cell.i, s.jj + cell.j * cell.j, s.ij + cell.i * cell.j
        s.iz, s.jz = s.iz + cell.i * cell.z, s.jz + cell.j * cell.z
    end
    for id, s in pairs(sums) do
        local i, j, z = s.i / s.n, s.j / s.n, s.z / s.n
        local ii, jj, ij = s.ii / s.n - i * i, s.jj / s.n - j * j, s.ij / s.n - i * j
        local iz, jz, det = s.iz / s.n - i * z, s.jz / s.n - j * z, ii * jj - ij * ij
        -- Too thin a strip has no slope across it to go by.
        if det > 1 then
            regions[id].fitted = { i = i, j = j, z = z, a = (iz * jj - jz * ij) / det, b = (jz * ii - iz * ij) / det }
        end
    end
end

---Removes cells until no region touches itself only corner to corner, which would make its
---outline cross itself.
local function removePinches(order, label)
    local looked = order
    while looked[1] do
        local again = {}
        for _, k in ipairs(looked) do
            local id = label[k]
            if id then
                local up = k + SPAN
                if label[up] ~= id and ((label[up + 1] == id and label[k + 1] ~= id) or (label[up - 1] == id and label[k - 1] ~= id)) then
                    label[k] = nil
                    -- Only cells that had this one beside them can be pinched by its going.
                    again[#again + 1], again[#again + 2], again[#again + 3] = k - SPAN, k - 1, k + 1
                    again[#again + 1], again[#again + 2] = k - SPAN - 1, k - SPAN + 1
                end
            end
        end
        looked = again
    end
end

---Gives every joined group of cells with one label its own label, and drops groups below
---`minCells`.
---@return table<integer, integer> label
---@return table[] regions
---@return integer dropped
local function relabel(order, label, regions, minCells)
    local out, outRegions, done, dropped = {}, {}, {}, 0

    for _, start in ipairs(order) do
        local id = label[start]
        if id and not done[start] then
            local group, head, tail = { start }, 1, 1
            done[start] = true

            while head <= tail do
                local k = group[head]
                head = head + 1
                for side = 1, 4 do
                    local nk = k + BESIDE[side]
                    if label[nk] == id and not done[nk] then
                        done[nk] = true
                        tail = tail + 1
                        group[tail] = nk
                    end
                end
            end

            if tail >= minCells then
                local made = #outRegions + 1
                outRegions[made] = { ref = regions[id].ref, count = tail }
                for index = 1, tail do out[group[index]] = made end
            else
                dropped = dropped + 1
            end
        end
    end

    return out, outRegions, dropped
end

---Gives the cells of groups below `minCells` to the region beside them. A bump in the ground is
---off its neighbours' plane but still ground a person walks, so it joins the floor round it.
local function absorbSmall(cells, order, label, regions, minCells)
    local parts, partRegions = relabel(order, label, regions, 1)
    local pending = {}

    for _, k in ipairs(order) do
        local part = parts[k]
        if part and partRegions[part].count < minCells then
            pending[#pending + 1] = k
            label[k] = nil
        end
    end

    local changed = true
    while changed do
        changed = false
        local left = {}
        for _, k in ipairs(pending) do
            local z = cells[k].z
            local taken = nil
            for side = 1, 4 do
                local nk = k + BESIDE[side]
                if not taken and label[nk] and math.abs(cells[nk].z - z) <= DROP then taken = label[nk] end
            end
            if taken then
                label[k] = taken
                changed = true
            else
                left[#left + 1] = k
            end
        end
        pending = left
    end
end

---Labels the unwalkable cells that floor surrounds, each joined group with its own negative
---number, some cells at a time. Cells the outside reaches keep no label.
---@return fun(): boolean step Answers whether there is more to do.
---@return table<integer, table> obstacleCells
local function labelObstacles(cells, order, label)
    local minI, maxI, minJ, maxJ = math.huge, -math.huge, math.huge, -math.huge
    for _, k in ipairs(order) do
        if label[k] then
            local cell = cells[k]
            minI, maxI = math.min(minI, cell.i), math.max(maxI, cell.i)
            minJ, maxJ = math.min(minJ, cell.j), math.max(maxJ, cell.j)
        end
    end

    -- A ring that is taken already, so that nothing goes past it.
    local seen = {}
    for i = minI - 2, maxI + 2 do seen[key(i, minJ - 2)], seen[key(i, maxJ + 2)] = 0, 0 end
    for j = minJ - 2, maxJ + 2 do seen[key(minI - 2, j)], seen[key(maxI + 2, j)] = 0, 0 end

    local out, obstacles = {}, 0
    local first = key(minI - 1, minJ - 1)
    local queue, head, tail, mark = { first }, 1, 1, 0
    local i, j = minI, minJ
    seen[first] = 0

    -- From outside first, then from each cell that did not reach.
    return function()
        for _ = 1, PART do
            if head <= tail then
                local k = queue[head]
                head = head + 1
                if mark < 0 then out[k] = { mark = mark, i = math.floor(k / SPAN) - SPAN / 2, j = k % SPAN - SPAN / 2 } end
                for side = 1, 4 do
                    local nk = k + BESIDE[side]
                    if not seen[nk] and not label[nk] then
                        seen[nk] = mark
                        tail = tail + 1
                        queue[tail] = nk
                    end
                end
            elseif i > maxI then
                return false
            else
                local k = key(i, j)
                if not label[k] and not seen[k] then
                    obstacles = obstacles + 1
                    mark = -obstacles
                    queue[1], head, tail = k, 1, 1
                    seen[k] = mark
                end
                j = j + 1
                if j > maxJ then i, j = i + 1, minJ end
            end
        end
        return true
    end, out
end

---Walks the outlines of a group of cells, the group on the left.
---@param owned integer[] The keys of its cells, in order.
---@param cells table<integer, { i: integer, j: integer }>
---@param labelOf fun(k: integer): integer? Label of any cell.
---@param self integer The label being outlined.
---@return table[] loops Each `{ points = { {i, j}, ... }, other = { label of the far side of each edge } }`.
local function trace(owned, cells, labelOf, self)
    local from = {}
    local edges = {}

    for _, k in ipairs(owned) do
        for index = 1, 4 do
            local other = labelOf(k + BESIDE[index])
            if other ~= self then
                local cell, side = cells[k], SIDES[index]
                local edge = {
                    ai = cell.i + side.a[1], aj = cell.j + side.a[2],
                    bi = cell.i + side.b[1], bj = cell.j + side.b[2],
                    other = other or 0
                }
                edges[#edges + 1] = edge
                local ak = key(edge.ai, edge.aj)
                local there = from[ak]
                if there then there[#there + 1] = edge else from[ak] = { edge } end
            end
        end
    end

    local loops = {}
    for _, first in ipairs(edges) do
        if not first.used then
            local loop = { points = {}, other = {} }
            local edge = first
            while edge and not edge.used do
                edge.used = true
                loop.points[#loop.points + 1] = { edge.ai, edge.aj }
                loop.other[#loop.other + 1] = edge.other

                -- Where two edges leave a corner, the sharpest left turn keeps each outline simple.
                local best, bestTurn = nil, -math.huge
                for _, candidate in ipairs(from[key(edge.bi, edge.bj)] or {}) do
                    if not candidate.used then
                        local turn = (edge.bi - edge.ai) * (candidate.bj - candidate.aj) - (edge.bj - edge.aj) * (candidate.bi - candidate.ai)
                        if turn > bestTurn then best, bestTurn = candidate, turn end
                    end
                end
                edge = best
            end
            loops[#loops + 1] = loop
        end
    end

    return loops
end

local function loopArea(points)
    local area = 0
    for index, a in ipairs(points) do
        local b = points[index % #points + 1]
        area = area + a[1] * b[2] - b[1] * a[2]
    end
    return area / 2
end

local function pointKey(point)
    return key(point[1], point[2])
end

---Keeps the points of an open run that the straight lines between the kept ones would miss by
---more than `tolerance`.
local function simplifyRun(points, tolerance)
    local keep = { [1] = true, [#points] = true }
    local stack = { { 1, #points } }

    while #stack > 0 do
        local span = table.remove(stack)
        local a, b = points[span[1]], points[span[2]]
        local dx, dy = b[1] - a[1], b[2] - a[2]
        local length = math.sqrt(dx * dx + dy * dy)
        local worst, worstDistance = nil, tolerance

        for index = span[1] + 1, span[2] - 1 do
            local p = points[index]
            local distance
            if length == 0 then
                distance = math.sqrt((p[1] - a[1]) ^ 2 + (p[2] - a[2]) ^ 2)
            else
                distance = math.abs(dx * (p[2] - a[2]) - dy * (p[1] - a[1])) / length
            end
            if distance > worstDistance then worst, worstDistance = index, distance end
        end

        if worst then
            keep[worst] = true
            stack[#stack + 1] = { span[1], worst }
            stack[#stack + 1] = { worst, span[2] }
        end
    end

    local out = {}
    for index, point in ipairs(points) do
        if keep[index] then out[#out + 1] = point end
    end
    return out
end

local function reversed(points)
    local out = {}
    for index = #points, 1, -1 do out[#out + 1] = points[index] end
    return out
end

---Simplifies a run that starts and ends on the same point.
local function simplifyRing(points, tolerance)
    -- points[1] == points[#points]. The two sides of a border walk it in opposite directions, so
    -- the direction is fixed before simplifying and both get the same corners.
    local flip = #points > 3 and pointKey(points[2]) > pointKey(points[#points - 1])
    if flip then points = reversed(points) end

    local far, farDistance = 1, -1
    for index = 2, #points - 1 do
        local distance = (points[index][1] - points[1][1]) ^ 2 + (points[index][2] - points[1][2]) ^ 2
        if distance > farDistance then far, farDistance = index, distance end
    end

    local firstHalf, secondHalf = {}, {}
    for index = 1, far do firstHalf[#firstHalf + 1] = points[index] end
    for index = far, #points do secondHalf[#secondHalf + 1] = points[index] end

    local out = simplifyRun(firstHalf, tolerance)
    local tail = simplifyRun(secondHalf, tolerance)
    for index = 2, #tail do out[#out + 1] = tail[index] end

    return flip and reversed(out) or out
end

---Simplifies a run between two different points, the same whichever end it is walked from.
local function simplifyChain(points, tolerance)
    if pointKey(points[1]) == pointKey(points[#points]) then
        return simplifyRing(points, tolerance)
    end
    if pointKey(points[1]) > pointKey(points[#points]) then
        return reversed(simplifyRun(reversed(points), tolerance))
    end
    return simplifyRun(points, tolerance)
end

---Simplifies a closed outline. Corners where the neighbour across the edge changes stay, so two
---regions that share a border keep exactly the same corners along it.
---@return table[] points Grid corners, closed implicitly.
local function simplifyLoop(loop, tolerance)
    local n = #loop.points
    local fixed = {}
    for index = 1, n do
        local before = loop.other[(index - 2) % n + 1]
        if before ~= loop.other[index] then fixed[#fixed + 1] = index end
    end

    if #fixed == 0 then
        -- Nothing pins the outline: start from its lowest corner so every walk of it agrees.
        local start = 1
        for index = 2, n do
            if pointKey(loop.points[index]) < pointKey(loop.points[start]) then start = index end
        end
        fixed = { start }
    end

    local out = {}
    for f, startIndex in ipairs(fixed) do
        local endIndex = fixed[f % #fixed + 1]
        local chain = {}
        local index = startIndex
        repeat
            chain[#chain + 1] = loop.points[index]
            index = index % n + 1
        until index == endIndex
        chain[#chain + 1] = loop.points[endIndex]

        local simple = simplifyChain(chain, tolerance)
        for p = 1, #simple - 1 do out[#out + 1] = simple[p] end
    end

    return out
end

---The outlines of a group of cells, as grid corners. Cells that only meet at a corner are dropped.
---@param cells table<integer, { i: integer, j: integer }>
---@return table[] loops Each `{ points = { {i, j}, ... }, area = cells }`: the area of a hole is negative.
function navmeshOutline.loops(cells)
    local label, owned = {}, {}
    local order = inOrder(cells)
    for _, k in ipairs(order) do label[k] = 1 end
    removePinches(order, label)
    for _, k in ipairs(order) do
        if label[k] then owned[#owned + 1] = k end
    end

    local loops = trace(owned, cells, function(k) return label[k] end, 1)
    for _, loop in ipairs(loops) do loop.area = loopArea(loop.points) end
    return loops
end

---The first two sides of a closed outline that cross, by their first corners. Nil when none do.
local function crossing(points)
    local function side(a, b, c) return (b[1] - a[1]) * (c[2] - a[2]) - (b[2] - a[2]) * (c[1] - a[1]) end

    local n = #points
    for p = 1, n do
        local a, b = points[p], points[p % n + 1]
        for q = p + 2, n do
            if not (p == 1 and q == n) then
                local c, d = points[q], points[q % n + 1]
                if side(a, b, c) * side(a, b, d) <= 0 and side(c, d, a) * side(c, d, b) <= 0 then return p, q end
            end
        end
    end
    return nil
end

---Turns a stepped outline into straight sides at whatever angle they run. The corners are found
---first, then a line is laid along the steps of each side, and the sides meet where the lines do.
---@param points table[] Grid corners, one step apart, closed implicitly.
---@param tolerance number How far (in cells) a step may be off its side.
---@return table[] points
function navmeshOutline.fit(points, tolerance)
    local n = #points
    if n < 4 then return points end

    -- The point furthest from the middle is sure to be a corner.
    local mx, my = 0, 0
    for _, point in ipairs(points) do mx, my = mx + point[1] / n, my + point[2] / n end
    local start, best = 1, -1
    for index, point in ipairs(points) do
        local distance = (point[1] - mx) ^ 2 + (point[2] - my) ^ 2
        if distance > best then start, best = index, distance end
    end

    local ring, at = {}, {}
    for index = 0, n - 1 do
        local point = points[(start - 1 + index) % n + 1]
        ring[#ring + 1] = point
        at[point] = index + 1
    end
    ring[n + 1] = ring[1]

    local corners = simplifyRing(ring, tolerance)
    table.remove(corners)
    local count = #corners
    if count < 3 then return points end

    -- A line along each side: a point on it and its direction.
    local lines = {}
    for c, corner in ipairs(corners) do
        local first = at[corner]
        local last = c < count and at[corners[c + 1]] or n + 1
        local a, b = ring[first], ring[last]
        local line = { (a[1] + b[1]) / 2, (a[2] + b[2]) / 2, b[1] - a[1], b[2] - a[2] }
        local steps = last - first
        if steps >= 4 then
            local sx, sy = 0, 0
            for s = first, last - 1 do
                sx = sx + (ring[s][1] + ring[s + 1][1]) / 2 / steps
                sy = sy + (ring[s][2] + ring[s + 1][2]) / 2 / steps
            end
            local xx, xy, yy = 0, 0, 0
            for s = first, last - 1 do
                local dx = (ring[s][1] + ring[s + 1][1]) / 2 - sx
                local dy = (ring[s][2] + ring[s + 1][2]) / 2 - sy
                xx, xy, yy = xx + dx * dx, xy + dx * dy, yy + dy * dy
            end
            local angle = math.atan2(2 * xy, xx - yy) / 2
            line = { sx, sy, math.cos(angle), math.sin(angle) }
        end
        local length = math.sqrt(line[3] ^ 2 + line[4] ^ 2)
        line[3], line[4] = line[3] / length, line[4] / length
        lines[c] = line
    end

    local out = {}
    for c, corner in ipairs(corners) do
        local p, q = lines[(c - 2) % count + 1], lines[c]
        local turn = p[3] * q[4] - p[4] * q[3]
        local point = corner
        if math.abs(turn) > 0.26 then
            local t = ((q[1] - p[1]) * q[4] - (q[2] - p[2]) * q[3]) / turn
            local meet = { p[1] + p[3] * t, p[2] + p[4] * t }
            if (meet[1] - corner[1]) ^ 2 + (meet[2] - corner[2]) ^ 2 <= (3 * tolerance) ^ 2 then point = meet end
        end
        out[c] = point
    end

    -- Where sides came to cross, the corners they run between go back to where they were.
    for _ = 1, count do
        local p, q = crossing(out)
        if not p then break end
        for _, c in ipairs({ p, p % count + 1, q, q % count + 1 }) do out[c] = corners[c] end
    end

    -- Sides too short to be anything but a measuring step are dropped.
    local shut = {}
    for c = 1, count do shut[c] = out[c] end
    shut[count + 1] = out[1]
    local neat = simplifyRing(shut, tolerance / 2)
    table.remove(neat)

    for _, candidate in ipairs({ neat, out }) do
        local before, after = math.abs(loopArea(points)), math.abs(loopArea(candidate))
        if #candidate >= 3 and after >= 0.6 * before and after <= 1.5 * before and not crossing(candidate) then return candidate end
    end
    return corners
end

-- A corner that would reach further out than this many times the distance is cut off square.
local SHARPEST = 1.5

---Moves every side of an outline out by a distance. Corners stay sharp, but for spikes.
---@param points table[] Counter-clockwise.
---@param distance number In cells.
---@return table[]? points Nil when that would fold the outline over itself.
function navmeshOutline.grow(points, distance)
    local count = #points
    local sides = {}
    for index, a in ipairs(points) do
        local b = points[index % count + 1]
        local dx, dy = b[1] - a[1], b[2] - a[2]
        local length = math.sqrt(dx * dx + dy * dy)
        if length < 1e-6 then return nil end
        dx, dy = dx / length, dy / length
        sides[index] = { a[1] + dy * distance, a[2] - dx * distance, dx, dy }
    end

    local out = {}
    for index, point in ipairs(points) do
        local p, q = sides[(index - 2) % count + 1], sides[index]
        local turn = p[3] * q[4] - p[4] * q[3]
        local at
        if math.abs(turn) > 0.1 then
            local t = ((q[1] - p[1]) * q[4] - (q[2] - p[2]) * q[3]) / turn
            at = { p[1] + p[3] * t, p[2] + p[4] * t }
        else
            at = { q[1], q[2] }
        end
        local dx, dy = at[1] - point[1], at[2] - point[2]
        local length = math.sqrt(dx * dx + dy * dy)
        if length > SHARPEST * distance and turn > 0 then
            -- Cut at the distance from the corner itself, so that it is still kept clear all round.
            local back = (length - distance) / math.sqrt(1 - (distance / length) ^ 2)
            out[#out + 1] = { at[1] - p[3] * back, at[2] - p[4] * back }
            at = { at[1] + q[3] * back, at[2] + q[4] * back }
        elseif length > 2 * distance then
            at = { point[1] + dx / length * 2 * distance, point[2] + dy / length * 2 * distance }
        end
        out[#out + 1] = at
    end

    if loopArea(out) <= loopArea(points) or crossing(out) then return nil end
    return out
end

---@class navmeshOutlineOptions
---@field step number Side of a cell, metres.
---@field originX number
---@field originY number
---@field sameFacing number Cells whose normals have at least this dot product can share a plane.
---@field planeTolerance number A cell this far (metres) off a region's plane is not part of it.
---@field minArea number Regions smaller than this (square metres) are left out.
---@field simplify number How far (in cells) an outline may move to lose its stair steps.
---@field fit boolean? Lay straight sides along the outlines of floors with no other floor beside them.
---@field linkSpacing number One link per this many metres of ledge.
---@field twoWayHeight number A ledge up to this high (metres) gets a link both ways.

---@class navmeshOutlineResult
---@field floors table[] Each `{ points = { {x, y, z}, ... } }`, smallest first.
---@field cuts table[] Each `{ points = ... }`.
---@field links table[] Each `{ from = {x, y, z}, to = {x, y, z}, twoWay = boolean, area = integer }`. A ledge link is a jump (12) from the higher end; a join (3) runs from the new floor to navmesh that is already there.
---@field dropped integer Patches left out for being too small.

---Where two floors meet at a drop: one link per stretch of the ledge.
local function addLinks(result, cells, label, ledges, opts)
    local step = opts.step

    local function nearestKept(k, z)
        local i, j = math.floor(k / SPAN) - SPAN / 2, k % SPAN - SPAN / 2
        local best, bestDistance = nil, math.huge
        for di = -3, 3 do
            for dj = -3, 3 do
                local nk = key(i + di, j + dj)
                -- Only cells on the same level as the ledge cell stand in for it.
                if label[nk] and math.abs(cells[nk].z - z) <= 0.5 and di * di + dj * dj < bestDistance then
                    best, bestDistance = nk, di * di + dj * dj
                end
            end
        end
        return best
    end

    local function centre(k)
        local cell = cells[k]
        return { x = opts.originX + cell.i * step, y = opts.originY + cell.j * step, z = cell.z }
    end

    -- Candidates grouped by the two things they connect, each with both ends as world points.
    local groups = {}
    local function add(name, candidate)
        groups[name] = groups[name] or {}
        table.insert(groups[name], candidate)
    end

    for _, ledge in ipairs(ledges) do
        if ledge.to then
            -- A join: one end is a measured cell, the other a point on navmesh that is already there.
            local a = nearestKept(ledge.a, ledge.az)
            if a then
                add(label[a] .. ">existing", { order = a, from = centre(a), to = ledge.to, twoWay = true, area = 3 })
            end
        else
            local a, b = nearestKept(ledge.a, ledge.az), nearestKept(ledge.b, ledge.bz)
            if a and b and label[a] ~= label[b] then
                if cells[a].z < cells[b].z then a, b = b, a end
                add(label[a] .. ">" .. label[b], {
                    order = a, from = centre(a), to = centre(b),
                    twoWay = cells[a].z - cells[b].z <= opts.twoWayHeight, area = 12
                })
            end
        end
    end

    local names = {}
    for name in pairs(groups) do names[#names + 1] = name end
    table.sort(names)

    -- One link per stretch: a candidate is taken when no taken one of its group is within the spacing.
    for _, name in ipairs(names) do
        local group = groups[name]
        table.sort(group, function(p, q) return p.order < q.order end)

        local taken = {}
        for _, candidate in ipairs(group) do
            local free = true
            for _, other in ipairs(taken) do
                local dx, dy = candidate.from.x - other.from.x, candidate.from.y - other.from.y
                if dx * dx + dy * dy < opts.linkSpacing * opts.linkSpacing then
                    free = false
                    break
                end
            end
            if free then
                taken[#taken + 1] = candidate
                result.links[#result.links + 1] = { from = candidate.from, to = candidate.to, twoWay = candidate.twoWay, area = candidate.area }
            end
        end
    end
end

---Makes floors, cut-outs and links from walkable cells, a stage at a time.
---@param cells table<integer, { i: integer, j: integer, z: number, nx: number, ny: number, nz: number }> Keyed by `navmeshOutline.key`.
---@param ledges table[] Each `{ a = cellKey, az = height, b = cellKey, bz = height }`: two neighbouring cells with a drop between them. The cells need not be in `cells`. With `to = {x, y, z}` in place of `b` it is a join from cell `a` to that point.
---@param opts navmeshOutlineOptions
---@return fun(): navmeshOutlineResult? step Gives the result once it is done.
function navmeshOutline.start(cells, ledges, opts)
    local step = opts.step
    local result = { floors = {}, cuts = {}, links = {}, dropped = 0 }
    local minCells = math.max(1, math.ceil(opts.minArea / (step * step)))
    local order, label, regions, obstacleCells
    -- A stage that answers true is not done. `more` is what goes on with it.
    local stages, at, more = {}, 1, nil

    local function labelOf(k)
        local id = label[k]
        if id then return id end
        local obstacle = obstacleCells[k]
        return obstacle and obstacle.mark or nil
    end

    local function world(point, region)
        return {
            x = opts.originX + (point[1] - 0.5) * step,
            y = opts.originY + (point[2] - 0.5) * step,
            z = planeZ(region, point[1] - 0.5, point[2] - 0.5, step)
        }
    end

    local function makeFloor(id, owned)
        local best, bestArea = nil, 0
        for _, loop in ipairs(trace(owned, cells, labelOf, id)) do
            local area = loopArea(loop.points)
            if area > bestArea then best, bestArea = loop, area end
        end

        -- An outline with no other floor beside it can have its sides laid straight.
        local alone = opts.fit == true and best ~= nil
        for _, other in ipairs(alone and best.other or {}) do alone = alone and not (other > 0) end
        local points = alone and navmeshOutline.fit(best.points, opts.simplify) or best and simplifyLoop(best, opts.simplify) or {}
        if #points >= 3 and loopArea(points) * step * step >= opts.minArea / 2 then
            local floor = { points = {} }
            for _, point in ipairs(points) do floor.points[#floor.points + 1] = world(point, regions[id]) end
            result.floors[#result.floors + 1] = floor
        else
            result.dropped = result.dropped + 1
        end
    end

    local function makeCut(mark, owned)
        for _, loop in ipairs(trace(owned, obstacleCells, labelOf, mark)) do
            if loopArea(loop.points) > 0 then
                -- The cut-out sits at the height of the floor round it.
                local beside = nil
                for _, other in ipairs(loop.other) do
                    if other > 0 then beside = regions[other] break end
                end
                local points = simplifyLoop(loop, opts.simplify)
                if beside and #points >= 3 and loopArea(points) > 0 then
                    local cut = { points = {} }
                    for _, point in ipairs(points) do cut.points[#cut.points + 1] = world(point, beside) end
                    result.cuts[#result.cuts + 1] = cut
                end
            end
        end
    end

    stages[1] = function() order = inOrder(cells) end
    stages[2] = function()
        if not more then more, label, regions = segment(cells, order, step, opts) end
        return more()
    end
    stages[3] = function() absorbSmall(cells, order, label, regions, minCells) end
    stages[4] = function() removePinches(order, label) end
    stages[5] = function() label, regions, result.dropped = relabel(order, label, regions, minCells) end
    stages[6] = function() fitPlanes(cells, label, regions) end
    stages[7] = function()
        if #regions == 0 then return false end
        if not more then more, obstacleCells = labelObstacles(cells, order, label) end
        return more()
    end
    stages[8] = function()
        if #regions == 0 then return end

        -- Floors: the outer outline of each region. A region inside another is listed first, and the
        -- builder cuts an earlier floor out of a later one, so the outer one needs no hole.
        local byRegion = {}
        for id in ipairs(regions) do byRegion[id] = {} end
        for _, k in ipairs(order) do
            local id = label[k]
            if id then
                local owned = byRegion[id]
                owned[#owned + 1] = k
            end
        end
        local ids = {}
        for id in ipairs(regions) do ids[#ids + 1] = id end
        table.sort(ids, function(a, b)
            if regions[a].count ~= regions[b].count then return regions[a].count < regions[b].count end
            return a < b
        end)
        for _, id in ipairs(ids) do stages[#stages + 1] = function() makeFloor(id, byRegion[id]) end end

        -- Cut-outs: each group of unwalkable cells that floor surrounds.
        local byObstacle, most = {}, 0
        for _, k in ipairs(inOrder(obstacleCells)) do
            local mark = -obstacleCells[k].mark
            byObstacle[mark] = byObstacle[mark] or {}
            local owned = byObstacle[mark]
            owned[#owned + 1] = k
            most = math.max(most, mark)
        end
        for mark = 1, most do
            if byObstacle[mark] then stages[#stages + 1] = function() makeCut(-mark, byObstacle[mark]) end end
        end
        if #ledges > 0 then stages[#stages + 1] = function() addLinks(result, cells, label, ledges, opts) end end
    end

    return function()
        if stages[at]() then return nil end
        at, more = at + 1, nil
        return at > #stages and at > 8 and result or nil
    end
end

---The same in one go.
---@param cells table<integer, { i: integer, j: integer, z: number, nx: number, ny: number, nz: number }>
---@param ledges table[]
---@param opts navmeshOutlineOptions
---@return navmeshOutlineResult
function navmeshOutline.build(cells, ledges, opts)
    local step = navmeshOutline.start(cells, ledges, opts)
    while true do
        local result = step()
        if result then return result end
    end
end

return navmeshOutline
