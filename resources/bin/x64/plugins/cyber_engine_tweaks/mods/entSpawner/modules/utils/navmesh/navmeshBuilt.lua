---Picks, from the places to walk on what is loaded in World Builder, those a scan suggests: in reach of it, with no navmesh
---yet, and with a way for an NPC to get there.

local polygon = require("modules/utils/navmesh/navmeshPolygon")
local builder = require("modules/utils/navmesh/navmeshBuilder")

local navmeshBuilt = {}

local STAIRS, DRONES = 15, 16
-- Navmesh this near (metres) the height of a surface is on it, and a surface with this share of it covered has its navmesh.
local ON_IT, COVERED = 0.35, 0.7
-- A step up or down an NPC takes, metres.
local CLIMB = 0.45
-- Corners and sides this near each other (metres) meet, on plan and in height.
local MEETS, MEETS_HEIGHT = 0.2, 0.25
-- The ground beside a surface is looked for this far (metres) outside its sides, this often along them.
local BESIDE, ALONG = 0.4, 0.5
-- A raised floor smaller than this (square metres) with no stairs to it is the top of a crate or a seat.
local LEAST_RAISED, RAISED = 2, 0.15
-- The most places looked at on one surface.
local MOST_PLACES = 80

---The plane nearest the corners of a surface.
---@return fun(x: number, y: number): number heightAt
local function planeOf(points)
    local nx, ny, nz, x, y, z = 0, 0, 0, 0, 0, 0
    for index, a in ipairs(points) do
        local b = points[index % #points + 1]
        nx, ny, nz = nx + (a.y - b.y) * (a.z + b.z), ny + (a.z - b.z) * (a.x + b.x), nz + (a.x - b.x) * (a.y + b.y)
        x, y, z = x + a.x / #points, y + a.y / #points, z + a.z / #points
    end
    if math.abs(nz) < 1e-6 then return function() return z end end
    return function(px, py) return z - (nx * (px - x) + ny * (py - y)) / nz end
end

---How far a place is from the nearest side of an outline, on plan.
local function toSides(points, x, y)
    local best = math.huge
    for index, a in ipairs(points) do
        local b = points[index % #points + 1]
        local dx, dy = b.x - a.x, b.y - a.y
        local t = math.max(0, math.min(1, ((x - a.x) * dx + (y - a.y) * dy) / math.max(1e-9, dx * dx + dy * dy)))
        best = math.min(best, math.sqrt((a.x + dx * t - x) ^ 2 + (a.y + dy * t - y) ^ 2))
    end
    return best
end

---Something to walk on that `navmeshBuilt.over` can be asked about.
---@param points table[]
---@param stairs boolean
function navmeshBuilt.sheet(points, stairs)
    local sheet = { points = points, stairs = stairs, heightAt = planeOf(points), x0 = math.huge, x1 = -math.huge, y0 = math.huge, y1 = -math.huge }
    for _, point in ipairs(points) do
        sheet.x0, sheet.x1 = math.min(sheet.x0, point.x), math.max(sheet.x1, point.x)
        sheet.y0, sheet.y1 = math.min(sheet.y0, point.y), math.max(sheet.y1, point.y)
    end
    return sheet
end

---Whether ground is under something to walk on, and not part of the way any more.
---@param sheets table[]
---@param z number Its height.
---@param margin number Metres round stairs that count as under them.
---@return boolean under
---@return number z The height to stand at there: that of the stairs, when it is the foot of them.
function navmeshBuilt.over(sheets, x, y, z, margin)
    local stand = z
    for _, sheet in ipairs(sheets) do
        local reach = sheet.stairs and margin or 0
        if x >= sheet.x0 - reach and x <= sheet.x1 + reach and y >= sheet.y0 - reach and y <= sheet.y1 + reach
            and (polygon.contains(sheet.points, x, y) or reach > 0 and toSides(sheet.points, x, y) <= reach) then
            local up = sheet.heightAt(x, y) - z
            if up > 0.3 and up < 2.1 then return true, z end
            if sheet.stairs and up > 0 and up <= 0.3 then stand = math.max(stand, z + up) end
        end
    end
    return false, stand
end

---Places on a surface, and just outside its sides.
local function placesOf(surface)
    local sheet, inside, beside = surface.sheet, {}, {}
    local step = math.max(0.3, math.sqrt(surface.area / MOST_PLACES))
    for x = sheet.x0 + step / 2, sheet.x1, step do
        for y = sheet.y0 + step / 2, sheet.y1, step do
            if polygon.contains(surface.points, x, y) then inside[#inside + 1] = { x, y, sheet.heightAt(x, y) } end
        end
    end
    for index, a in ipairs(surface.points) do
        local b = surface.points[index % #surface.points + 1]
        local dx, dy, dz = b.x - a.x, b.y - a.y, b.z - a.z
        local length = math.sqrt(dx * dx + dy * dy)
        if length > 0.05 then
            local count = math.max(1, math.min(40, math.floor(length / ALONG)))
            for n = 1, count do
                local t = (n - 0.5) / count
                -- Outlines run counter-clockwise, so outside is on the right.
                beside[#beside + 1] = { a.x + dx * t + dy / length * BESIDE, a.y + dy * t - dx / length * BESIDE, a.z + dz * t,
                    x = a.x + dx * t, y = a.y + dy * t }
            end
        end
    end
    return inside, beside
end

---The navmesh at some places, as its height there or nil.
local function navmeshAt(places, reach)
    if #places == 0 then return {} end
    local asked, out = {}, {}
    for _, place in ipairs(places) do
        for n = 1, 3 do asked[#asked + 1] = place[n] end
    end
    local heights = Game.WBNavHeights(asked, 0)
    for index, place in ipairs(places) do
        local height, area = heights[2 * index - 1], heights[2 * index]
        out[index] = height > -99999 and area ~= DRONES and math.abs(height - place[3]) <= reach and height or false
    end
    return out
end

---Picks the surfaces to suggest, one at a time.
---@param surfaces table[] See `navmeshShapes.surfacesOf`.
---@param place { x: number, y: number, reach: number, groundAt: fun(x: number, y: number): number?, isRejected: fun(item: table): boolean }
---@param out { items: table[], sheets: table[], lost: integer } Filled in: the suggestions, what they and their like are made of, and how many have no way to them.
---@return fun(): boolean step Answers true when all are looked at.
function navmeshBuilt.choose(surfaces, place, out)
    local head, near = 1, {}

    local function look(surface)
        surface.sheet = navmeshBuilt.sheet(surface.points, surface.stairs)
        local sheet = surface.sheet
        local x, y = (sheet.x0 + sheet.x1) / 2, (sheet.y0 + sheet.y1) / 2
        local dx, dy = math.max(sheet.x0 - place.x, 0, place.x - sheet.x1), math.max(sheet.y0 - place.y, 0, place.y - sheet.y1)
        if dx * dx + dy * dy > place.reach * place.reach then return end

        local inside, beside = placesOf(surface)
        local covered = 0
        for _, height in ipairs(navmeshAt(inside, ON_IT)) do covered = covered + (height and 1 or 0) end
        surface.beside = beside
        surface.had = #inside > 0 and covered >= #inside * COVERED
        surface.middle = inside[math.ceil(#inside / 2)] or { x, y, sheet.heightAt(x, y) }
        surface.reached, surface.raised = surface.had, false
        local heights = navmeshAt(beside, CLIMB)
        for index, spot in ipairs(beside) do
            local height = heights[index] or place.groundAt(spot[1], spot[2])
            if height and math.abs(height - spot[3]) <= CLIMB then
                surface.reached = true
                surface.raised = surface.raised or spot[3] - height > RAISED
            end
        end
        near[#near + 1] = surface
    end

    local function meet(a, b)
        local one, two = a.sheet, b.sheet
        if one.x0 > two.x1 + MEETS or two.x0 > one.x1 + MEETS or one.y0 > two.y1 + MEETS or two.y0 > one.y1 + MEETS then return false end
        for _, pair in ipairs({ { a, two }, { b, one } }) do
            for _, spot in ipairs(pair[1].beside) do
                local sheet = pair[2]
                if math.abs(sheet.heightAt(spot.x, spot.y) - spot[3]) <= MEETS_HEIGHT
                    and (polygon.contains(sheet.points, spot.x, spot.y) or toSides(sheet.points, spot.x, spot.y) <= MEETS) then return true end
            end
        end
        return false
    end

    local function finish()
        local meets, queue = {}, {}
        for index, surface in ipairs(near) do
            meets[index] = {}
            -- Nothing but a small raised floor beside the ground is the top of something.
            if surface.reached and not surface.had and not surface.stairs and surface.raised and surface.area < LEAST_RAISED then surface.reached = false end
            if surface.reached then queue[#queue + 1] = index end
        end
        for a = 1, #near do
            for b = a + 1, #near do
                if meet(near[a], near[b]) then
                    meets[a][#meets[a] + 1], meets[b][#meets[b] + 1] = b, a
                end
            end
        end
        local first = 1
        while queue[first] do
            for _, other in ipairs(meets[queue[first]]) do
                if not near[other].reached then
                    near[other].reached = true
                    queue[#queue + 1] = other
                end
            end
            first = first + 1
        end

        local taken = {}
        for index, surface in ipairs(near) do
            if surface.had then
                taken[index] = true
                out.sheets[#out.sheets + 1] = surface.sheet
            elseif not surface.reached then
                taken[index] = true
                if surface.area >= LEAST_RAISED then out.lost = out.lost + 1 end
            end
        end
        for index, surface in ipairs(near) do
            if not taken[index] then
                -- The steps of stairs that turn go together.
                local parts = { surface }
                taken[index] = true
                local at, members = 1, { index }
                while surface.stairs and members[at] do
                    for _, other in ipairs(meets[members[at]]) do
                        if not taken[other] and near[other].stairs then
                            taken[other] = true
                            members[#members + 1], parts[#parts + 1] = other, near[other]
                        end
                    end
                    at = at + 1
                end
                local item = { kind = surface.stairs and "stairs" or "floor", built = true, area = 0, floors = {}, cuts = {}, low = math.huge, high = -math.huge }
                local middle = parts[math.ceil(#parts / 2)].middle
                item.x, item.y, item.z = middle[1], middle[2], middle[3]
                item.distance = math.sqrt((item.x - place.x) ^ 2 + (item.y - place.y) ^ 2)
                for _, part in ipairs(parts) do
                    item.area = item.area + part.area
                    for _, point in ipairs(part.points) do item.low, item.high = math.min(item.low, point.z), math.max(item.high, point.z) end
                    item.floors[#item.floors + 1] = { points = part.points, stairs = part.stairs, boxes = part.boxes, surface = part.stairs and STAIRS or builder.surfaceAround(part.points) }
                    for _, hole in ipairs(part.holes) do item.cuts[#item.cuts + 1] = { points = hole.points, shrink = hole.shrink } end
                end
                if not place.isRejected(item) then
                    out.items[#out.items + 1] = item
                    for _, part in ipairs(parts) do out.sheets[#out.sheets + 1] = part.sheet end
                end
            end
        end
    end

    return function()
        if head > #surfaces then
            finish()
            return true
        end
        look(surfaces[head])
        head = head + 1
        return false
    end
end

return navmeshBuilt
