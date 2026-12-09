---Gathers the navmesh a project describes: every Navmesh Area and Navmesh Link in the element
---tree, as plain data the tile builder can work from.

local utils = require("modules/utils/core/utils")

local navmeshSource = {}

local AREA_MODULE = "navmesh/navmeshArea"
local LINK_MODULE = "navmesh/navmeshLink"

-- A floor needs three corners.
local MIN_CORNERS = 3

---@class navmeshSourceArea
---@field name string
---@field cutOut boolean
---@field areaId integer Navmesh area id of the surface.
---@field shrinkEdges boolean
---@field corners table[] World positions, { x, y, z }.

---@class navmeshSourceLink
---@field name string
---@field from table World position, { x, y, z }.
---@field to table World position, { x, y, z }.
---@field twoWay boolean
---@field radius number
---@field areaId integer Navmesh area id of the link type.

---@class navmeshSourceData
---@field areas navmeshSourceArea[]
---@field links navmeshSourceLink[]
---@field issues string[] What stops an element from being built, one line each.

---@param element element
---@param out navmeshSourceData
local function visit(element, out)
    local spawnable = element.spawnable

    if utils.isA(element, "spawnableElement") and spawnable then
        if spawnable.modulePath == AREA_MODULE then
            local corners = spawnable:getMarkersData()

            if #corners < MIN_CORNERS then
                table.insert(out.issues, string.format("%s has no outline of at least %d markers.", element.name, MIN_CORNERS))
            else
                table.insert(out.areas, {
                    name = element.name,
                    cutOut = spawnable.kind == 1,
                    areaId = spawnable:getAreaId(),
                    shrinkEdges = spawnable.shrinkEdges == true,
                    corners = corners
                })
            end
        elseif spawnable.modulePath == LINK_MODULE then
            if not spawnable.targetSet then
                table.insert(out.issues, string.format("%s has no end placed.", element.name))
            else
                table.insert(out.links, {
                    name = element.name,
                    from = { x = spawnable.position.x, y = spawnable.position.y, z = spawnable.position.z },
                    to = { x = spawnable.target.x, y = spawnable.target.y, z = spawnable.target.z },
                    twoWay = spawnable.twoWay == true,
                    radius = spawnable.radius,
                    areaId = spawnable:getAreaId()
                })
            end
        end
    end

    for _, child in ipairs(element.childs or {}) do
        visit(child, out)
    end
end

---Collects every navmesh area and link under an element.
---@param root element? Usually the Spawned tab's root.
---@return navmeshSourceData
function navmeshSource.collect(root)
    local out = { areas = {}, links = {}, issues = {} }

    if root then
        visit(root, out)
    end

    return out
end

return navmeshSource
