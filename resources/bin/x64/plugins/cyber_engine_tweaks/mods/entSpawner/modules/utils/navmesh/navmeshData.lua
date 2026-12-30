---Navmesh as it is in saved projects.

local navmeshData = {}

local ELEMENT = "modules/classes/editor/navmeshElement"

---@class navmeshProjectData
---@field shapes navmeshShape[]
---@field links navmeshLinkData[]
---@field names table<table, string>? What problems call each shape and link.

---Whether a shape adds no floor, and only changes the surface of floor already there.
---@param shape table
---@return boolean
function navmeshData.onlyChanges(shape)
    -- A Drones floor is in the air: it never takes floor people walk on.
    return shape.onlyChange == true and shape.repaint == true and shape.kind == "floor" and shape.surface ~= 16
end

---What a floor does with floor already there, and with places that have none. `navmeshData.existingOf` and `setExisting` count from 0.
navmeshData.existingLabels = { "Fill gaps", "Replace and fill", "Replace only" }
navmeshData.existingTooltips = {
    "Places with no floor are filled in and joined to the floor beside them. Floor already there keeps its surface.",
    "Floor already there gets this surface, and places with no floor are filled in.",
    "Floor already there gets this surface. Places with no floor stay empty."
}
navmeshData.REPLACE_ONLY = 2

---@param shape table
---@return integer
function navmeshData.existingOf(shape)
    return not shape.repaint and 0 or shape.onlyChange and navmeshData.REPLACE_ONLY or 1
end

---@param shape table
---@param existing integer
function navmeshData.setExisting(shape, existing)
    shape.repaint, shape.onlyChange = existing > 0, existing == navmeshData.REPLACE_ONLY
end

---The elements a group's list of navmesh stands for. Projects saved by early versions have one.
---@param list table
---@return { name: string?, visible: boolean, navmesh: { shape: navmeshShape?, links: navmeshLinkData[]? } }[]
function navmeshData.elementsOf(list)
    local made, pairs = {}, {}
    local function add(thing, navmesh)
        made[#made + 1] = { name = thing.name, visible = thing.off ~= true, navmesh = navmesh }
        return made[#made]
    end
    for _, shape in ipairs(list.shapes or {}) do add(shape, { shape = shape }) end
    for _, link in ipairs(list.links or {}) do
        local known = link.pair and pairs[link.pair]
        if known then
            table.insert(known.navmesh.links, link)
        else
            known = add(link, { links = { link } })
            if link.pair then pairs[link.pair] = known end
        end
    end
    return made
end

---Collects the navmesh of a saved group that is to be exported.
---@param node table The group as it was saved.
---@param into navmeshProjectData
---@param group string? The name of the group it is in.
function navmeshData.collect(node, into, group)
    if node.exportDisabled == true then return end

    into.names = into.names or {}
    -- Names repeat between groups, so the group is told too.
    local function add(navmesh, name)
        if name and group then name = name .. " in " .. group end
        if navmesh.shape then
            into.shapes[#into.shapes + 1] = navmesh.shape
            into.names[navmesh.shape] = name
        end
        for _, link in ipairs(navmesh.links or {}) do
            into.links[#into.links + 1] = link
            into.names[link] = name
        end
    end

    local own = type(node.navmesh) == "table" and node.navmesh or nil
    if own and node.modulePath == ELEMENT then
        add(own, node.name)
    elseif own then
        for _, made in ipairs(navmeshData.elementsOf(own)) do
            if made.visible then add(made.navmesh, made.name) end
        end
    end
    for _, child in ipairs(node.childs or {}) do navmeshData.collect(child, into, node.name) end
end

return navmeshData
