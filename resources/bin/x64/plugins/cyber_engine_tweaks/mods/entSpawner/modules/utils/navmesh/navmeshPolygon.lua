---Puts outlines together and takes them apart. An outline is a list of corners { x, y, z }, seen from
---above and closed from the last corner to the first.

local navmeshPolygon = {}

-- Corners this near (metres) to each other are one, and so is a corner this near a side and that
-- side; and how far to either side of a line it is asked what is there. Where lines nearly meet, one
-- pair can leave an outline open that another closes.
local CLOSENESS = { { 0.001, 0.0015 }, { 0.0002, 0.0005 }, { 0.003, 0.005 } }
-- Pieces and holes smaller than this (square metres) are left out.
local LEAST_AREA = 0.02
-- A corner is dropped from a straight side when it is no further off it than this, on plan and in
-- height, metres.
local STRAIGHT, LEVEL = 0.002, 0.02

---Whether a point is inside an outline.
---@return boolean
function navmeshPolygon.contains(points, x, y)
    local inside = false
    local b = points[#points]
    for _, a in ipairs(points) do
        if (a.y > y) ~= (b.y > y) and x < (b.x - a.x) * (y - a.y) / (b.y - a.y) + a.x then inside = not inside end
        b = a
    end
    return inside
end

---Square metres, less than 0 when the corners run clockwise.
---@return number
function navmeshPolygon.area(points)
    local sum = 0
    for index, a in ipairs(points) do
        local b = points[index % #points + 1]
        sum = sum + (a.x * b.y - b.x * a.y) / 2
    end
    return sum
end

---The middle of an outline's corners.
---@return table point
function navmeshPolygon.middle(points)
    local x, y, z = 0, 0, 0
    for _, point in ipairs(points) do x, y, z = x + point.x / #points, y + point.y / #points, z + point.z / #points end
    return { x = x, y = y, z = z }
end

---The outline round points: the smallest with no dent.
---@return table[] points Counter-clockwise, each { x, y }.
function navmeshPolygon.hull(points)
    local sorted = {}
    for index, point in ipairs(points) do sorted[index] = point end
    table.sort(sorted, function(a, b) return a.x < b.x or (a.x == b.x and a.y < b.y) end)

    local hull = {}
    local function add(point, floor)
        while #hull >= floor + 2 do
            local a, b = hull[#hull - 1], hull[#hull]
            if (b.x - a.x) * (point.y - a.y) - (b.y - a.y) * (point.x - a.x) > 1e-9 then break end
            table.remove(hull)
        end
        hull[#hull + 1] = point
    end
    for index = 1, #sorted do add(sorted[index], 0) end
    local floor = #hull - 1
    for index = #sorted - 1, 1, -1 do add(sorted[index], floor) end
    table.remove(hull)
    return hull
end

---The sides of outlines, as { a, b }.
local function sidesOf(outlines, out)
    for _, points in ipairs(outlines) do
        for index, a in ipairs(points) do out[#out + 1] = { a, points[index % #points + 1] } end
    end
    return out
end

---Corners on a straight side are taken out.
local function straightened(loop)
    local changed = true
    while changed and #loop > 3 do
        changed = false
        for index = 1, #loop do
            local a, p, b = loop[(index - 2) % #loop + 1], loop[index], loop[index % #loop + 1]
            local ex, ey = b.x - a.x, b.y - a.y
            local length = math.sqrt(ex * ex + ey * ey)
            local along = length > 0 and ((p.x - a.x) * ex + (p.y - a.y) * ey) / (length * length) or 0
            if length > 0 and along > 0 and along < 1 and math.abs((p.x - a.x) * ey - (p.y - a.y) * ex) / length <= STRAIGHT
                and math.abs(a.z + (b.z - a.z) * along - p.z) <= LEVEL then
                table.remove(loop, index)
                changed = true
                break
            end
        end
    end
    return loop
end

---The outlines of everywhere that is inside, for lines that everything inside is bounded by.
---@param lines table[] Each { a, b }. A corner's height is that of the first line it is on.
---@param isInside fun(x: number, y: number): boolean
---@return table[] outlines Counter-clockwise.
---@return table[] holes
---@return boolean whole Every outline closed.
local function traceAt(lines, isInside, SAME, PROBE)
    -- Corners, with those on the same spot made one.
    local corners = {}
    local function cornerAt(x, y, z)
        for index, corner in ipairs(corners) do
            if (corner.x - x) ^ 2 + (corner.y - y) ^ 2 <= SAME * SAME then return index end
        end
        corners[#corners + 1] = { x = x, y = y, z = z }
        return #corners
    end
    local ends = {}
    for index, line in ipairs(lines) do
        ends[index] = { cornerAt(line[1].x, line[1].y, line[1].z), cornerAt(line[2].x, line[2].y, line[2].z) }
    end

    -- Where the lines cross.
    for p = 1, #ends do
        for q = p + 1, #ends do
            local a, b, c, d = corners[ends[p][1]], corners[ends[p][2]], corners[ends[q][1]], corners[ends[q][2]]
            local rx, ry, sx, sy = b.x - a.x, b.y - a.y, d.x - c.x, d.y - c.y
            local turn = rx * sy - ry * sx
            if math.abs(turn) > 1e-9 then
                local t = ((c.x - a.x) * sy - (c.y - a.y) * sx) / turn
                local u = ((c.x - a.x) * ry - (c.y - a.y) * rx) / turn
                if t >= 0 and t <= 1 and u >= 0 and u <= 1 then cornerAt(a.x + rx * t, a.y + ry * t, a.z + (b.z - a.z) * t) end
            end
        end
    end

    -- Each line in the pieces between the corners on it.
    local pieces, seen = {}, {}
    for _, line in ipairs(ends) do
        local a, b = corners[line[1]], corners[line[2]]
        local ex, ey = b.x - a.x, b.y - a.y
        local length = math.sqrt(ex * ex + ey * ey)
        if length > SAME then
            local on = {}
            for index, corner in ipairs(corners) do
                local along = ((corner.x - a.x) * ex + (corner.y - a.y) * ey) / length
                local off = math.abs((corner.x - a.x) * ey - (corner.y - a.y) * ex) / length
                if index == line[1] or index == line[2] or (along > 0 and along < length and off <= SAME) then on[#on + 1] = { index, along } end
            end
            table.sort(on, function(p, q) return p[2] < q[2] end)
            for n = 1, #on - 1 do
                local from, to = on[n][1], on[n + 1][1]
                local name = math.min(from, to) .. "|" .. math.max(from, to)
                if from ~= to and not seen[name] then
                    seen[name] = true
                    pieces[#pieces + 1] = { from, to }
                end
            end
        end
    end

    -- The pieces with inside on one hand only, run so that it is on the left.
    local leaving = {}
    for _, piece in ipairs(pieces) do
        local a, b = corners[piece[1]], corners[piece[2]]
        local ex, ey = b.x - a.x, b.y - a.y
        local length = math.sqrt(ex * ex + ey * ey)
        local x, y, nx, ny = (a.x + b.x) / 2, (a.y + b.y) / 2, -ey / length * PROBE, ex / length * PROBE
        local left, right = isInside(x + nx, y + ny), isInside(x - nx, y - ny)
        if left ~= right then
            local from, to = piece[1], piece[2]
            if right then from, to = to, from end
            leaving[from] = leaving[from] or {}
            table.insert(leaving[from], { from = from, to = to })
        end
    end

    local outlines, holes, whole = {}, {}, true
    for start = 1, #corners do
        for _, first in ipairs(leaving[start] or {}) do
            local loop, edge, last = {}, first, nil
            while edge and not edge.used do
                edge.used, last = true, edge
                loop[#loop + 1] = corners[edge.from]
                -- Where several go on from a corner, the sharpest left turn keeps each outline simple.
                local a, b = corners[edge.from], corners[edge.to]
                local best, bestTurn = nil, -math.huge
                for _, candidate in ipairs(leaving[edge.to] or {}) do
                    if not candidate.used then
                        local c = corners[candidate.to]
                        local turn = math.atan2((b.x - a.x) * (c.y - b.y) - (b.y - a.y) * (c.x - b.x), (b.x - a.x) * (c.x - b.x) + (b.y - a.y) * (c.y - b.y))
                        if turn > bestTurn then best, bestTurn = candidate, turn end
                    end
                end
                edge = best
            end
            whole = whole and (last == nil or last.to == first.from)
            if #loop >= 3 then
                local copy = {}
                for index, corner in ipairs(loop) do copy[index] = { x = corner.x, y = corner.y, z = corner.z } end
                loop = straightened(copy)
                local area = navmeshPolygon.area(loop)
                if area >= LEAST_AREA then outlines[#outlines + 1] = loop elseif area <= -LEAST_AREA then holes[#holes + 1] = loop end
            end
        end
    end
    return outlines, holes, whole
end

local function trace(lines, isInside)
    local firstOutlines, firstHoles
    for _, close in ipairs(CLOSENESS) do
        local outlines, holes, whole = traceAt(lines, isInside, close[1], close[2])
        if whole then return outlines, holes end
        firstOutlines, firstHoles = firstOutlines or outlines, firstHoles or holes
    end
    return firstOutlines, firstHoles
end

---The outlines round several outlines together.
---@param list table[] Outlines.
---@return table[] outlines One for each part that touches no other.
---@return table[] holes Places inside them that none covers.
function navmeshPolygon.union(list)
    return trace(sidesOf(list, {}), function(x, y)
        for _, points in ipairs(list) do
            if navmeshPolygon.contains(points, x, y) then return true end
        end
        return false
    end)
end

-- Corners of the round end of a stroke.
local ROUND = 12

---The points of a path that matter: the rest are within a distance of the straight way between them.
local function thinned(points, tolerance, first, last, out)
    local a, b = points[first], points[last]
    local ex, ey = b.x - a.x, b.y - a.y
    local length = math.sqrt(ex * ex + ey * ey)
    local worst, at = tolerance, nil
    for index = first + 1, last - 1 do
        local p = points[index]
        local off = length > 1e-6 and math.abs((p.x - a.x) * ey - (p.y - a.y) * ex) / length or math.sqrt((p.x - a.x) ^ 2 + (p.y - a.y) ^ 2)
        local t = (index - first) / (last - first)
        off = math.max(off, math.abs(p.z - a.z - (b.z - a.z) * t))
        if off > worst then worst, at = off, index end
    end
    if at then
        thinned(points, tolerance, first, at, out)
        thinned(points, tolerance, at, last, out)
    else
        out[#out + 1] = b
    end
    return out
end

---The outlines of what a round brush covers along a path.
---@param path table[] Where its middle went, at least one point.
---@param radius number
---@return table[] outlines
function navmeshPolygon.stroke(path, radius)
    local points = #path > 1 and thinned(path, math.max(0.1, radius * 0.15), 1, #path, { path[1] }) or path

    -- An arc round a point, from one angle to another.
    local function arc(point, from, to, corners, out)
        for step = 0, corners do
            local angle = from + (to - from) * step / corners
            out[#out + 1] = { x = point.x + math.cos(angle) * radius, y = point.y + math.sin(angle) * radius, z = point.z }
        end
        return out
    end

    local pieces = {}
    if #points == 1 then
        local circle = arc(points[1], 0, math.pi * 2, ROUND, {})
        table.remove(circle)
        return { circle }
    end
    for index = 1, #points - 1 do
        local a, b = points[index], points[index + 1]
        local way = math.atan2(b.y - a.y, b.x - a.x)
        local piece = arc(b, way - math.pi / 2, way + math.pi / 2, ROUND / 2, {})
        pieces[#pieces + 1] = arc(a, way + math.pi / 2, way + math.pi * 1.5, ROUND / 2, piece)
    end
    if #pieces == 1 then return pieces end

    local outlines, holes = navmeshPolygon.union(pieces)
    if #outlines > 0 and #holes == 0 then return outlines end

    -- A path that closes on itself leaves a hole, which no outline can have: it is made of two.
    local half = math.ceil(#points / 2)
    local list = {}
    for _, part in ipairs({ { 1, half }, { half, #points } }) do
        local own = {}
        for index = part[1], part[2] do own[#own + 1] = points[index] end
        for _, made in ipairs(#own < #points and navmeshPolygon.stroke(own, radius) or {}) do list[#list + 1] = made end
    end
    return list
end

---An outline cut along the straight line through two points.
---@return table[] pieces The outline alone when the line does not cross it.
function navmeshPolygon.split(points, p, q)
    local dx, dy = q.x - p.x, q.y - p.y
    local length = math.sqrt(dx * dx + dy * dy)
    if length < 0.01 then return { points } end
    dx, dy = dx / length, dy / length

    local far = 0
    for _, point in ipairs(points) do far = math.max(far, math.abs((point.x - p.x) * dx + (point.y - p.y) * dy) + 1) end
    local lines = sidesOf({ points }, {})
    lines[#lines + 1] = { { x = p.x - dx * far, y = p.y - dy * far, z = p.z }, { x = p.x + dx * far, y = p.y + dy * far, z = p.z } }

    local pieces = {}
    for _, hand in ipairs({ 1, -1 }) do
        for _, piece in ipairs(trace(lines, function(x, y)
            return ((x - p.x) * dy - (y - p.y) * dx) * hand > 0 and navmeshPolygon.contains(points, x, y)
        end)) do pieces[#pieces + 1] = piece end
    end
    return #pieces > 1 and pieces or { points }
end

---Turns and sizes points about a spot.
---@param points table[] Changed in place.
---@param from table[] Where each was to begin with.
---@param about table
---@param angle number Radians, counter-clockwise.
---@param size number
function navmeshPolygon.turn(points, from, about, angle, size)
    local c, s = math.cos(angle) * size, math.sin(angle) * size
    for index, start in ipairs(from) do
        local x, y = start.x - about.x, start.y - about.y
        points[index].x, points[index].y = about.x + x * c - y * s, about.y + x * s + y * c
    end
end

return navmeshPolygon
