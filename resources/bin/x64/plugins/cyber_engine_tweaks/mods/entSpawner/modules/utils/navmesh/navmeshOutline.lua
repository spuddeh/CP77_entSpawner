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

-- Two cells beside each other that differ more than this in height, metres, are on two floors.
local DROP = 0.5

---Height of a region's plane at a grid position.
local function planeZ(region, gi, gj, step)
    local fitted = region.fitted
    if fitted then return fitted.z + fitted.a * (gi - fitted.i) + fitted.b * (gj - fitted.j) end

    local ref = region.ref
    return ref.z - (ref.nx * (gi - ref.i) + ref.ny * (gj - ref.j)) * step / ref.nz
end

---Groups cells into regions that each lie on one plane.
---@return table<integer, integer> label Cell key to region index.
---@return table[] regions
local function segment(cells, step, opts)
    local label, regions = {}, {}
    local order = {}
    for k in pairs(cells) do order[#order + 1] = k end
    table.sort(order)

    for _, start in ipairs(order) do
        if not label[start] then
            local ref = cells[start]
            local region = { ref = ref, count = 0 }
            regions[#regions + 1] = region
            local id = #regions
            local queue, head = { start }, 1
            label[start] = id

            while queue[head] do
                local cell = cells[queue[head]]
                head = head + 1
                region.count = region.count + 1

                for _, side in ipairs(SIDES) do
                    local nk = key(cell.i + side.di, cell.j + side.dj)
                    local other = cells[nk]
                    if other and not label[nk] then
                        local facing = other.nx * ref.nx + other.ny * ref.ny + other.nz * ref.nz
                        if facing >= opts.sameFacing and math.abs(other.z - planeZ(region, other.i, other.j, step)) <= opts.planeTolerance then
                            label[nk] = id
                            queue[#queue + 1] = nk
                        end
                    end
                end
            end
        end
    end

    return label, regions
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
local function removePinches(cells, label)
    local changed = true
    while changed do
        changed = false
        for k, id in pairs(label) do
            local cell = cells[k]
            for _, dj in ipairs({ 1, -1 }) do
                if label[key(cell.i + 1, cell.j + dj)] == id
                    and label[key(cell.i + 1, cell.j)] ~= id
                    and label[key(cell.i, cell.j + dj)] ~= id then
                    label[k] = nil
                    changed = true
                    break
                end
            end
        end
    end
end

---Gives every joined group of cells with one label its own label, and drops groups below
---`minCells`.
---@return table<integer, integer> label
---@return table[] regions
---@return integer dropped
local function relabel(cells, label, regions, minCells)
    local out, outRegions, done, dropped = {}, {}, {}, 0
    local order = {}
    for k in pairs(label) do order[#order + 1] = k end
    table.sort(order)

    for _, start in ipairs(order) do
        if not done[start] then
            local id = label[start]
            local group, head = { start }, 1
            done[start] = true

            while group[head] do
                local cell = cells[group[head]]
                head = head + 1
                for _, side in ipairs(SIDES) do
                    local nk = key(cell.i + side.di, cell.j + side.dj)
                    if label[nk] == id and not done[nk] then
                        done[nk] = true
                        group[#group + 1] = nk
                    end
                end
            end

            if #group >= minCells then
                outRegions[#outRegions + 1] = { ref = regions[id].ref, count = #group }
                for _, k in ipairs(group) do out[k] = #outRegions end
            else
                dropped = dropped + 1
            end
        end
    end

    return out, outRegions, dropped
end

---Gives the cells of groups below `minCells` to the region beside them. A bump in the ground is
---off its neighbours' plane but still ground a person walks, so it joins the floor round it.
local function absorbSmall(cells, label, regions, minCells)
    local parts, partRegions = relabel(cells, label, regions, 1)
    local pending = {}

    for k, part in pairs(parts) do
        if partRegions[part].count < minCells then
            pending[#pending + 1] = k
            label[k] = nil
        end
    end
    table.sort(pending)

    local changed = true
    while changed do
        changed = false
        local left = {}
        for _, k in ipairs(pending) do
            local cell = cells[k]
            local taken = nil
            for _, side in ipairs(SIDES) do
                local nk = key(cell.i + side.di, cell.j + side.dj)
                if not taken and label[nk] and math.abs(cells[nk].z - cell.z) <= DROP then taken = label[nk] end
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
---number. Cells the outside reaches keep no label.
local function labelObstacles(cells, label)
    local minI, maxI, minJ, maxJ = math.huge, -math.huge, math.huge, -math.huge
    for k in pairs(label) do
        local cell = cells[k]
        minI, maxI = math.min(minI, cell.i), math.max(maxI, cell.i)
        minJ, maxJ = math.min(minJ, cell.j), math.max(maxJ, cell.j)
    end
    minI, maxI, minJ, maxJ = minI - 1, maxI + 1, minJ - 1, maxJ + 1

    local function flood(i0, j0, mark, seen)
        local queue, head = { { i0, j0 } }, 1
        seen[key(i0, j0)] = mark
        while queue[head] do
            local i, j = queue[head][1], queue[head][2]
            head = head + 1
            for _, side in ipairs(SIDES) do
                local ni, nj = i + side.di, j + side.dj
                local nk = key(ni, nj)
                if ni >= minI and ni <= maxI and nj >= minJ and nj <= maxJ and not label[nk] and not seen[nk] then
                    seen[nk] = mark
                    queue[#queue + 1] = { ni, nj }
                end
            end
        end
    end

    local seen = {}
    flood(minI, minJ, 0, seen)

    local obstacles = 0
    for i = minI, maxI do
        for j = minJ, maxJ do
            local k = key(i, j)
            if not label[k] and not seen[k] then
                obstacles = obstacles + 1
                flood(i, j, -obstacles, seen)
            end
        end
    end

    local out = {}
    for k, mark in pairs(seen) do
        if mark < 0 then out[k] = { mark = mark, i = math.floor(k / SPAN) - SPAN / 2, j = k % SPAN - SPAN / 2 } end
    end

    return out, obstacles
end

---Walks the outlines of every cell group in `owned`, the group on the left.
---@param owned table<integer, { i: integer, j: integer }> Cells of one label.
---@param labelAt fun(i: integer, j: integer): integer? Label of any cell.
---@param self integer The label being outlined.
---@return table[] loops Each `{ points = { {i, j}, ... }, other = { label of the far side of each edge } }`.
local function trace(owned, labelAt, self)
    local from = {}
    local edges = {}
    local order = {}
    for k in pairs(owned) do order[#order + 1] = k end
    table.sort(order)

    for _, k in ipairs(order) do
        local cell = owned[k]
        for _, side in ipairs(SIDES) do
            local other = labelAt(cell.i + side.di, cell.j + side.dj)
            if other ~= self then
                local edge = {
                    ai = cell.i + side.a[1], aj = cell.j + side.a[2],
                    bi = cell.i + side.b[1], bj = cell.j + side.b[2],
                    other = other or 0
                }
                edges[#edges + 1] = edge
                local ak = key(edge.ai, edge.aj)
                from[ak] = from[ak] or {}
                table.insert(from[ak], edge)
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
    for k in pairs(cells) do label[k] = 1 end
    removePinches(cells, label)
    for k in pairs(label) do owned[k] = cells[k] end

    local loops = trace(owned, function(i, j) return label[key(i, j)] end, 1)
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

---Moves every side of an outline out by a distance, keeping its corners sharp.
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
        -- A needle-sharp corner would reach far out: it stops at twice the distance.
        local dx, dy = at[1] - point[1], at[2] - point[2]
        local length = math.sqrt(dx * dx + dy * dy)
        if length > 2 * distance then at = { point[1] + dx / length * 2 * distance, point[2] + dy / length * 2 * distance } end
        out[index] = at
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

---Makes floors, cut-outs and links from walkable cells.
---@param cells table<integer, { i: integer, j: integer, z: number, nx: number, ny: number, nz: number }> Keyed by `navmeshOutline.key`.
---@param ledges table[] Each `{ a = cellKey, az = height, b = cellKey, bz = height }`: two neighbouring cells with a drop between them. The cells need not be in `cells`. With `to = {x, y, z}` in place of `b` it is a join from cell `a` to that point.
---@param opts navmeshOutlineOptions
---@return navmeshOutlineResult
function navmeshOutline.build(cells, ledges, opts)
    local step = opts.step
    local result = { floors = {}, cuts = {}, links = {}, dropped = 0 }

    local label, regions = segment(cells, step, opts)
    local minCells = math.max(1, math.ceil(opts.minArea / (step * step)))
    absorbSmall(cells, label, regions, minCells)
    removePinches(cells, label)
    label, regions, result.dropped = relabel(cells, label, regions, minCells)
    if #regions == 0 then return result end
    fitPlanes(cells, label, regions)

    local obstacleCells = labelObstacles(cells, label)

    local function labelAt(i, j)
        local k = key(i, j)
        return label[k] or (obstacleCells[k] and obstacleCells[k].mark) or nil
    end

    local function world(point, region)
        return {
            x = opts.originX + (point[1] - 0.5) * step,
            y = opts.originY + (point[2] - 0.5) * step,
            z = planeZ(region, point[1] - 0.5, point[2] - 0.5, step)
        }
    end

    -- Floors: the outer outline of each region. A region inside another is listed first, and the
    -- builder cuts an earlier floor out of a later one, so the outer one needs no hole.
    local byRegion = {}
    for k, id in pairs(label) do
        byRegion[id] = byRegion[id] or {}
        byRegion[id][k] = cells[k]
    end

    local order = {}
    for id in ipairs(regions) do order[#order + 1] = id end
    table.sort(order, function(a, b)
        if regions[a].count ~= regions[b].count then return regions[a].count < regions[b].count end
        return a < b
    end)

    for _, id in ipairs(order) do
        local best, bestArea = nil, 0
        for _, loop in ipairs(trace(byRegion[id], labelAt, id)) do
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

    -- Cut-outs: each group of unwalkable cells that floor surrounds.
    local byObstacle = {}
    for k, cell in pairs(obstacleCells) do
        byObstacle[cell.mark] = byObstacle[cell.mark] or {}
        byObstacle[cell.mark][k] = cell
    end

    local marks = {}
    for mark in pairs(byObstacle) do marks[#marks + 1] = mark end
    table.sort(marks, function(a, b) return a > b end)

    for _, mark in ipairs(marks) do
        for _, loop in ipairs(trace(byObstacle[mark], labelAt, mark)) do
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

    -- Links: where two floors meet at a drop, one link per stretch of the ledge.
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

    return result
end

return navmeshOutline
