---Lays out climbs and vaults the way the game does: finds the ledge or cover between two clicked
---points, and gives the links, animations and nodes the game's own ones have round such a ledge.

local navmeshJumps = {}

local AREA = 12
local CLIMB_TAGS = { "ChildrenNotAllowed", "CrowdNotAllowed", "OffMeshLink", "GPS" }
-- "SearchExloration" is how the game spells it.
local VAULT_TAGS = { "AndroidNotAllowed", "Deactivable", "ChildrenNotAllowed", "SearchExloration", "LMGNotAllowed", "CrowdNotAllowed" }

-- The heights (metres) a climb up or a drop down has an animation for.
navmeshJumps.CLIMB_MIN, navmeshJumps.CLIMB_MAX, navmeshJumps.DROP_MAX = 0.7, 3.4, 6
-- The covers (metres) a vault has an animation for: their height, and how thick they may be.
navmeshJumps.COVER_MIN, navmeshJumps.COVER_MAX, navmeshJumps.COVER_THICK = 0.7, 1.4, 1.3

-- Steps the ground between two clicks is measured in.
local STEP = 0.05
-- What stands between two clicks is turned square to when it is within this of their line (cosine).
local SQUARE = 0.7

local function cast(from, to)
    local ok, hit = Game.GetSpatialQueriesSystem():SyncRaycastByCollisionGroup(
        Vector4.new(from.x, from.y, from.z, 1), Vector4.new(to.x, to.y, to.z, 1), "PlayerBlocker", false, false)
    return ok and hit or nil
end

---The height of what is under a point, between two heights.
local function heightAt(x, y, top, bottom)
    local hit = cast({ x = x, y = y, z = top }, { x = x, y = y, z = bottom })
    return hit and hit.position.z or nil
end

---The direction from one point to another on plan, and how far apart they are.
local function direction(from, to)
    local dx, dy = to.x - from.x, to.y - from.y
    local length = math.sqrt(dx * dx + dy * dy)
    if length < 0.3 then return nil end
    return { x = dx / length, y = dy / length }, length
end

---The direction square to what stands in the way, when a wall is met near head on.
local function squared(from, forward, length, height)
    local hit = cast({ x = from.x, y = from.y, z = from.z + height },
        { x = from.x + forward.x * length, y = from.y + forward.y * length, z = from.z + height })
    if not hit then return forward end

    local nx, ny = -hit.normal.x, -hit.normal.y
    local size = math.sqrt(nx * nx + ny * ny)
    if size < 0.5 then return forward end
    nx, ny = nx / size, ny / size
    if nx * forward.x + ny * forward.y < SQUARE then return forward end
    return { x = nx, y = ny }
end

---A link in the frame of a ledge: `y` metres along `forward` from `origin`, `x` to its right.
local function place(origin, forward, x, y, z)
    return { x = origin.x + forward.x * y + forward.y * x, y = origin.y + forward.y * y - forward.x * x, z = z }
end

local function link(origin, forward, tags, smartObject, from, to, node, trajectory)
    local at = place(origin, forward, 0, node.y, node.z)
    at.yaw = math.deg(math.atan2(-forward.x, forward.y))
    return {
        from = place(origin, forward, from.x or 0, from.y, from.z), to = place(origin, forward, to.x or 0, to.y, to.z),
        area = AREA, tags = tags, smartObject = smartObject, linkType = "Jump", node = at, trajectory = trajectory
    }
end

---The way up a ledge, or nil when it is too high. `edge` is the foot of the wall's face on plan.
local function climbUp(edge, forward, ground, top)
    local height = top - ground
    if height > navmeshJumps.CLIMB_MAX then return nil end

    if height < 1.5 then
        local node = top - 1.1
        return link(edge, forward, CLIMB_TAGS, "climb_110cm_up", { y = -1.04, z = ground }, { x = -0.12, y = 0.27, z = top },
            { y = -0.55, z = node }, { 0, 0, ground - node, 0, 0.52, 1.03 })
    elseif height < 2.45 then
        return link(edge, forward, CLIMB_TAGS, "climb_200cm_up", { y = -1.27, z = ground }, { y = 0.49, z = top },
            { y = -0.97, z = ground + 0.15 }, { 0, 0, 0, 0, 1.09, height - 0.15 })
    end
    local node = top - 3
    return link(edge, forward, CLIMB_TAGS, "climb_300cm_up", { y = -1.66, z = ground }, { y = 0.2, z = top },
        { y = -1.22, z = node }, { 0, 0, ground - node, 0, 1.2, 0.72 })
end

---The way down a ledge, facing out over its edge.
local function climbDown(edge, forward, ground, top)
    local height = top - ground
    local out = { x = -forward.x, y = -forward.y }

    if height < 1.5 then
        return link(edge, out, CLIMB_TAGS, "climb_110cm_down", { y = -0.22, z = top }, { y = 0.91, z = ground },
            { y = 0.14, z = top }, { 0, 0, 0, 0, 0.45, -height })
    elseif height < 2.45 then
        return link(edge, out, CLIMB_TAGS, "climb_200cm_down", { y = -0.58, z = top }, { y = 1.34, z = ground },
            { y = 1.07, z = ground + 0.6 }, { 0, 0, 0, 0, 0.17, -0.6 })
    elseif height < 3.3 then
        return link(edge, out, CLIMB_TAGS, "climb_300cm_down", { y = -0.77, z = top }, { y = 1, z = ground },
            { y = 0.4, z = ground + 0.9 }, { 0, 0, 0, 0, 0.43, -0.9 })
    elseif height < 3.75 then
        return link(edge, out, CLIMB_TAGS, "climb_300cm_down", { y = -0.77, z = top }, { y = 1.3, z = ground },
            { y = 0.4, z = top - 1.82 }, { 0, 0, -0.2, 0, 0.73, 1.82 - height })
    end
    return link(edge, out, CLIMB_TAGS, "climb_400cm_down", { x = -0.24, y = -0.5, z = top }, { y = 1.94, z = ground },
        { y = 0.68, z = top - 2 }, { 0, 0, 0, 0, 0.98, 2 - height })
end

---The links of a climb between the ground and the floor above it.
---@param bottom table { x, y, z }
---@param top table { x, y, z }
---@return table[]? links
---@return string text What was placed, or why nothing was.
function navmeshJumps.climb(bottom, top)
    if top.z < bottom.z then bottom, top = top, bottom end
    local height = top.z - bottom.z
    if height < navmeshJumps.CLIMB_MIN then
        return nil, string.format("The two clicks are only %.1f m apart in height. NPCs step up %.1f m by themselves.", height, 0.6)
    elseif height > navmeshJumps.DROP_MAX then
        return nil, string.format("That is %.1f m high. The game has no animation for more than %d m: use a ladder.", height, navmeshJumps.DROP_MAX)
    end
    local forward, length = direction(bottom, top)
    if not forward then
        return nil, "The two clicks are straight above each other. Click the top a step back from the edge."
    end

    -- The edge is where what is under the line between the clicks comes up to the top.
    local edge
    for along = 0, length, STEP do
        local x, y = bottom.x + forward.x * along, bottom.y + forward.y * along
        local z = heightAt(x, y, top.z + 1, bottom.z - 0.5)
        if z and z > bottom.z + height * 0.75 then
            edge = { x = x, y = y }
            break
        end
    end
    local found = edge ~= nil
    if found then
        forward = squared(bottom, forward, length + 0.5, math.min(0.5, height / 2))
    else
        edge = { x = bottom.x + forward.x * length * 0.6, y = bottom.y + forward.y * length * 0.6 }
    end

    local links = { climbDown(edge, forward, bottom.z, top.z) }
    local up = climbUp(edge, forward, bottom.z, top.z)
    if up then table.insert(links, 1, up) end

    return links, string.format("%s: %.1f m. Send an NPC over it with Test walk.%s",
        up and "Climb added, a way up and a way down" or "Drop added, a way down only, as it is too high to climb", height,
        found and "" or " No edge was found between the clicks, so it was put part of the way along. Check where it sits.")
end

-- The game's vaults by how thick the cover is: where the link starts, its node and its end are,
-- from the middle of the cover, and the animation's path.
local VAULTS = {
    { thick = 0.35, name = "vault_10cm_sprint", from = -1.47, node = -1, to = 1.23, path = { 0, 0, 1.1, 0, 1.69, 1.1 } },
    { thick = 0.6, name = "vault_40cm_sprint", from = -2.2, node = -0.7, to = 2.1, path = { 0, 0, 1.1, 0, 0.58, 1.1 } },
    { thick = navmeshJumps.COVER_THICK, name = "vault_100cm_sprint", from = -1.93, node = -0.95, to = 1.69, path = { 0, 0, 1.2, 0, 1.45, 1.2 } }
}

---The links of a vault over the cover between two points on the ground, one each way.
---@param first table { x, y, z }
---@param second table { x, y, z }
---@return table[]? links
---@return string text What was placed, or why nothing was.
function navmeshJumps.vault(first, second)
    if math.abs(first.z - second.z) > 0.4 then
        return nil, string.format("The two sides are %.1f m apart in height. A vault needs level ground: use Climb.", math.abs(first.z - second.z))
    end
    local forward, length = direction(first, second)
    if not forward then return nil, "The two clicks are in the same place. Click the ground on each side of the cover." end

    local ground = math.max(first.z, second.z)
    local near, far, top
    for along = 0, length, STEP do
        local z = heightAt(first.x + forward.x * along, first.y + forward.y * along, ground + 2, ground - 0.5)
        if z and z > ground + 0.6 then
            near, far, top = near or along, along, math.max(top or z, z)
        end
    end
    if not near then return nil, "There is no cover between the two clicks. Click the ground on each side of it." end

    local height, thick = top - ground, far - near + STEP
    if height < navmeshJumps.COVER_MIN or height > navmeshJumps.COVER_MAX then
        return nil, string.format("That is %.1f m high. The game vaults things about 1.1 m high%s", height, height > navmeshJumps.COVER_MAX and ": use Climb." or ".")
    elseif thick > navmeshJumps.COVER_THICK then
        return nil, string.format("That is %.1f m thick, and the game vaults up to about %.1f m. Use Climb for getting onto it.", thick, navmeshJumps.COVER_THICK)
    end

    local kind
    for _, vault in ipairs(VAULTS) do
        if thick <= vault.thick + 0.001 then
            kind = vault
            break
        end
    end

    local middle = { x = first.x + forward.x * (near + far) / 2, y = first.y + forward.y * (near + far) / 2 }
    forward = squared(first, forward, length, 0.6)
    local links = {}
    for index, way in ipairs({ forward, { x = -forward.x, y = -forward.y } }) do
        local start, finish = first.z, second.z
        if index == 2 then start, finish = finish, start end
        links[index] = link(middle, way, VAULT_TAGS, kind.name, { y = kind.from, z = start }, { y = kind.to, z = finish },
            { y = kind.node, z = start }, kind.path)
    end

    return links, string.format("Vault added, one link each way: %.1f m high and %.1f m thick. Send an NPC over it with Test walk.", height, thick)
end

return navmeshJumps
