---Ladder links: where the game puts them on its ladders, and placing them.

local document = require("modules/utils/navmesh/navmeshDocument")

local navmeshLadders = {}

-- A ladder as the game lays one out, in metres. The ladder stands FOOT in front of where the
-- climber starts. The way up ends TOP beyond it; the way down starts TOP_DOWN beyond it and ends
-- FOOT_DOWN in front of it.
local FOOT, TOP, TOP_DOWN, FOOT_DOWN = 0.4, 0.74, 1.2, 0.45
-- The animation's node sits this far under the ground for the way up and over it for the way down.
local NODE_UP, NODE_DOWN = -0.7, 0.3
local AREA = 11
local TAGS = { "Ladder", "CrowdNotAllowed" }
-- A ladder shorter than this (metres) is a step, not a ladder.
local MIN_HEIGHT = 1.5

-- How far in front of a ladder's entity the climbing animation's node is.
local ENTITY_NODE = 0.41
-- A ladder's floor is looked for from this far over its entity to this far under it.
local FOOT_OVER, FOOT_UNDER = 0.6, 1.5
-- The floor at the top is looked for from this far over the last rung to this far under it.
local TOP_OVER, TOP_UNDER = 1.5, 0.4
-- How far (metres) from its foot, on plan, a ladder link is still that ladder's, and how far over or
-- under it: the game starts the link of a ladder that hangs over the floor at its lowest rung.
local SAME_LADDER, SAME_LADDER_HEIGHT = 1, 2

---The ladders within reach of the player. Not the sliding ones: those are pulled up until used.
---@param reach number Metres.
function navmeshLadders.around(reach)
    local found = {}
    for _, entity in ipairs(GetPlayer():GetEntitiesAroundObject(reach)) do
        if entity:IsA("Ladder") then found[#found + 1] = entity end
    end
    return found
end

---@class navmeshLadderLayout
---@field x number Where the climber starts.
---@field y number
---@field z number
---@field bottom table The same point.
---@field top table Where the climber steps off.
---@field landing table The floor at the top the way down starts from.

---Where a ladder's links go, or nil when it has no floor at one of its ends.
---@param floorAt fun(x: number, y: number, high: number, low: number): number? The height of the floor there.
---@return navmeshLadderLayout?
---@return number? height How far over the entity the last rung is, nil when it is no ladder.
function navmeshLadders.layout(entity, floorAt)
    local height
    for _, component in ipairs(entity:GetComponents()) do
        if component:IsA("gameLadderComponent") then height = component.heightOfBottomPart end
    end
    if not height then return nil, nil end

    local origin, forward = entity:GetWorldPosition(), entity:GetWorldForward()
    local function at(distance) return origin.x + forward.x * distance, origin.y + forward.y * distance end

    local x, y = at(ENTITY_NODE + FOOT)
    local z = floorAt(x, y, origin.z + FOOT_OVER, origin.z - FOOT_UNDER)
    local landingX, landingY = at(ENTITY_NODE - TOP_DOWN)
    local topZ = floorAt(landingX, landingY, origin.z + height + TOP_OVER, origin.z + height - TOP_UNDER)
    if not z or not topZ or topZ - z < MIN_HEIGHT then return nil, height end

    local topX, topY = at(ENTITY_NODE - TOP)
    return { x = x, y = y, z = z, bottom = { x = x, y = y, z = z }, top = { x = topX, y = topY, z = topZ },
        landing = { x = landingX, y = landingY, z = topZ } }, height
end

---Whether a ladder already has a link, switched on or off.
---@param layout navmeshLadderLayout
function navmeshLadders.linked(layout)
    for _, line in ipairs(Game.WBNavLinksNear(Vector4.new(layout.x, layout.y, layout.z, 1), SAME_LADDER + SAME_LADDER_HEIGHT, 0)) do
        local area, fx, fy, fz, tx, ty, tz = line:match("^%d+|(%d+)|%d+|([^|]+)|([^|]+)|([^|]+)|([^|]+)|([^|]+)|([^|]+)")
        if tonumber(area) == AREA then
            local x, y, z = tonumber(fx), tonumber(fy), tonumber(fz)
            if tonumber(tz) < z then x, y, z = tonumber(tx), tonumber(ty), tonumber(tz) end
            if (x - layout.x) ^ 2 + (y - layout.y) ^ 2 <= SAME_LADDER ^ 2 and math.abs(z - layout.z) <= SAME_LADDER_HEIGHT then return true end
        end
    end
    return false
end

---Adds a ladder: a link up and a link down.
---@param bottom table Where the climber starts.
---@param top table A point on the floor at the top. Only its height and its direction from `bottom` count.
---@return integer[]? indices The links' indices in the document, nil when no ladder fits there.
---@return string text What was done, or why not.
function navmeshLadders.add(bottom, top)
    local dx, dy = top.x - bottom.x, top.y - bottom.y
    local length = math.sqrt(dx * dx + dy * dy)
    local height = top.z - bottom.z
    if height < MIN_HEIGHT then
        return nil, string.format("The second click is only %.1f m above the first. Click the bottom first, then the floor at the top.", height)
    end
    if length < 0.2 then
        return nil, "The two clicks are straight above each other, so the ladder has no direction. Click the top a step beyond the ladder."
    end

    local fx, fy = dx / length, dy / length
    local yaw = math.deg(math.atan2(-fx, fy))
    -- The ladder itself, on plan.
    local lx, ly = bottom.x + fx * FOOT, bottom.y + fy * FOOT

    local pair = document.nextPair()

    local function add(from, to, smartObject, nodeZ, trajectory)
        local index = document.addLink(from, to, false, AREA, true)
        local link = document.links[index]
        link.radius = 1
        link.polyFlags = 0
        link.tags = TAGS
        link.smartObject = smartObject
        link.linkType = "Ladder"
        link.node = { x = lx, y = ly, z = nodeZ, yaw = yaw }
        link.trajectory = trajectory
        link.pair = pair
        return index
    end

    local up = add({ x = bottom.x, y = bottom.y, z = bottom.z }, { x = lx + fx * TOP, y = ly + fy * TOP, z = top.z },
        "ladder_up", bottom.z + NODE_UP, { 0, 0, 1.1, 0, 0, math.max(1.15, height - 0.9) })
    local down = add({ x = lx + fx * TOP_DOWN, y = ly + fy * TOP_DOWN, z = top.z + 0.05 },
        { x = lx - fx * FOOT_DOWN, y = ly - fy * FOOT_DOWN, z = bottom.z },
        "ladder_down", bottom.z + NODE_DOWN, { 0, 0, math.max(0.1, height - 1.85), 0, 0, 0.1 })

    return { up, down }, string.format("Ladder added: %.1f m high, a link up and a link down. Send an NPC over it with Walk test.%s", height,
        math.abs(length - (FOOT + TOP)) > 0.7
            and string.format(" The game's ladders have their two ends about %.1f m apart on plan; these clicks were %.1f m apart, so the top end was put where the game would put it.", FOOT + TOP, length)
            or "")
end

return navmeshLadders
