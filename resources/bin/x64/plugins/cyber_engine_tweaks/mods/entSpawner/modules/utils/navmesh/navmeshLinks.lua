---The game's own links: which is at a place, and taking them out.

local builder = require("modules/utils/navmesh/navmeshBuilder")
local document = require("modules/utils/navmesh/navmeshDocument")

local navmeshLinks = {}

-- How far (metres) from a click a link is found.
local REACH = 1.5
-- Links whose ends are this near each other (metres) join the same two places: the same way round,
-- and the other way round.
local SAME_WAY, WAY_BACK = 0.5, 1.5

-- What a link is called, by its area.
local NAMES = { [10] = "door link", [11] = "ladder", [12] = "jump", [14] = "elevator link", [16] = "drone link" }

---@class navmeshGameLink
---@field id string
---@field area integer
---@field twoWay boolean
---@field from table
---@field to table

---@return navmeshGameLink[] links The nearest first.
local function around(point, radius)
    local list = {}
    for _, line in ipairs(Game.WBNavLinksNear(Vector4.new(point.x, point.y, point.z, 1), radius, 0)) do
        local id, area, twoWay, fx, fy, fz, tx, ty, tz = line:match("^(%d+)|(%d+)|(%d)|([^|]+)|([^|]+)|([^|]+)|([^|]+)|([^|]+)|([^|]+)$")
        if id then
            list[#list + 1] = {
                id = id, area = tonumber(area), twoWay = twoWay == "1",
                from = { x = tonumber(fx), y = tonumber(fy), z = tonumber(fz) }, to = { x = tonumber(tx), y = tonumber(ty), z = tonumber(tz) }
            }
        end
    end
    return list
end

local function apart(a, b)
    return math.sqrt((a.x - b.x) ^ 2 + (a.y - b.y) ^ 2 + (a.z - b.z) ^ 2)
end

---The game's link at a point, and those that join the same two places, such as the way back down a
---ladder.
---@param point table
---@return navmeshGameLink[] links Empty when there is none.
---@return boolean own The link there is one that was drawn.
function navmeshLinks.at(point)
    local drawn = {}
    for _, link in ipairs(document.links) do
        if not link.removed then drawn[builder.linkId(link)] = true end
    end

    local first = around(point, REACH)[1]
    if not first then return {}, false end
    if drawn[first.id] then return {}, true end

    local links = { first }
    local middle = { x = (first.from.x + first.to.x) / 2, y = (first.from.y + first.to.y) / 2, z = (first.from.z + first.to.z) / 2 }
    for _, other in ipairs(around(middle, apart(first.from, first.to) / 2 + WAY_BACK)) do
        local isSame = apart(first.from, other.from) <= SAME_WAY and apart(first.to, other.to) <= SAME_WAY
        local isBack = not first.twoWay and not other.twoWay and apart(first.from, other.to) <= WAY_BACK and apart(first.to, other.from) <= WAY_BACK
        if other.id ~= first.id and other.area == first.area and not drawn[other.id] and (isSame or isBack) then links[#links + 1] = other end
    end
    return links, false
end

---Takes the game's links at a point out.
---@param point table
---@param pair integer What ties them together.
---@return string text What was done.
function navmeshLinks.remove(point, pair)
    local links, own = navmeshLinks.at(point)
    if own then return "You drew that link. Delete it in the Spawned tab." end
    if #links == 0 then return string.format("None of the game's links are within %.1f m of that click. Turn on Links under View to see them.", REACH) end

    for _, found in ipairs(links) do
        local link = document.links[document.addLink(found.from, found.to, found.twoWay, found.area)]
        link.id, link.removed, link.pair = found.id, true, pair
    end
    return string.format("Removed the game's %s%s. Delete it in the Spawned tab to put it back.", NAMES[links[1].area] or "link",
        #links > 1 and string.format(" (%d links)", #links) or "")
end

return navmeshLinks
