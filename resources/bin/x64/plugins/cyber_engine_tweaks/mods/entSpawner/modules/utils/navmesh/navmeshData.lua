---The navmesh a project carries: what the Navmesh tab drew for it, as the `navmesh` field of its root
---group. It is saved, loaded and exported with the group.

local navmeshData = {}

---@class navmeshProjectData
---@field shapes navmeshShape[]
---@field links navmeshLinkData[]
---@field groups navmeshGroup[]
---@field rejected table[]

---Adds one navmesh to another group's. What is there twice is added once.
---@param group table The element that gets it.
---@param from navmeshProjectData
function navmeshData.merge(group, from)
    local into = group.navmesh or {}
    for _, field in ipairs({ "shapes", "links", "groups", "rejected" }) do into[field] = into[field] or {} end

    local ids, highest = {}, 0
    for _, other in ipairs(into.groups) do highest = math.max(highest, other.id) end
    for _, other in ipairs(from.groups or {}) do
        highest = highest + 1
        ids[other.id] = highest
    end
    for _, other in ipairs(from.groups or {}) do
        table.insert(into.groups, { id = ids[other.id], name = other.name, parent = other.parent and ids[other.parent], closed = other.closed })
    end

    local function there(list, thing)
        for _, other in ipairs(list) do
            local a, b = thing.points or { thing.from, thing.to }, other.points or { other.from, other.to }
            local same = #a == #b and thing.kind == other.kind and thing.area == other.area
            for index = 1, same and #a or 0 do
                same = same and a[index].x == b[index].x and a[index].y == b[index].y and a[index].z == b[index].z
            end
            if same then return true end
        end
        return false
    end

    -- Links placed together keep a number of their own.
    local pairNumbers, highestPair = {}, 0
    for _, link in ipairs(into.links) do highestPair = math.max(highestPair, link.pair or 0) end
    for _, field in ipairs({ "shapes", "links" }) do
        local known = #into[field]
        local old = {}
        for index = 1, known do old[index] = into[field][index] end
        for _, thing in ipairs(from[field] or {}) do
            if not there(old, thing) then
                thing.group = thing.group and ids[thing.group] or nil
                if thing.pair then
                    if not pairNumbers[thing.pair] then
                        highestPair = highestPair + 1
                        pairNumbers[thing.pair] = highestPair
                    end
                    thing.pair = pairNumbers[thing.pair]
                end
                table.insert(into[field], thing)
            end
        end
    end
    for _, entry in ipairs(from.rejected or {}) do table.insert(into.rejected, entry) end

    group.navmesh = into
    group.navmeshMoves = (group.navmeshMoves or 0) + 1
end

---Moves a group's navmesh along with it.
---@param group table
---@param delta { x: number, y: number, z: number }
function navmeshData.move(group, delta)
    local function shift(point)
        if point and point.x then point.x, point.y, point.z = point.x + delta.x, point.y + delta.y, point.z + delta.z end
    end
    for _, shape in ipairs(group.navmesh.shapes or {}) do
        for _, point in ipairs(shape.points) do shift(point) end
    end
    for _, link in ipairs(group.navmesh.links or {}) do
        shift(link.from)
        shift(link.to)
        shift(link.node)
    end
    for _, entry in ipairs(group.navmesh.rejected or {}) do shift(entry) end
    group.navmeshMoves = (group.navmeshMoves or 0) + 1
end

return navmeshData
