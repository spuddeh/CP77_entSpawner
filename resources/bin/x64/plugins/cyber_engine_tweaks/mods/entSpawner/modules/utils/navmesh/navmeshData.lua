---Navmesh as it is in saved projects.

local navmeshData = {}

local ELEMENT = "modules/classes/editor/navmeshElement"

---@class navmeshProjectData
---@field shapes navmeshShape[]
---@field links navmeshLinkData[]

---Whether a shape adds no floor, and only changes the surface of floor already there.
---@param shape table
---@return boolean
function navmeshData.onlyChanges(shape)
    -- A Drones floor is in the air: it never takes floor people walk on.
    return shape.onlyChange == true and shape.repaint == true and shape.kind == "floor" and shape.surface ~= 16
end

---What a floor does where there is floor already: it joins up with it, takes its place, or adds nothing and
---only gives it a surface. `navmeshData.existingOf` and `setExisting` count from 0.
navmeshData.existingLabels = { "Merge", "Replace", "Surface only" }
navmeshData.existingTooltips = {
    "Fills in where there is no floor, and joins up with the floor already there, which keeps its own surface.",
    "Everything inside the outline becomes this floor. Floor already there gets its surface.",
    "Adds no floor. Floor already there gets this surface."
}
navmeshData.SURFACE_ONLY = 2

---@param shape table
---@return integer
function navmeshData.existingOf(shape)
    return not shape.repaint and 0 or shape.onlyChange and navmeshData.SURFACE_ONLY or 1
end

---@param shape table
---@param existing integer
function navmeshData.setExisting(shape, existing)
    shape.repaint, shape.onlyChange = existing > 0, existing == navmeshData.SURFACE_ONLY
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
function navmeshData.collect(node, into)
    if node.exportDisabled == true then return end

    local own = type(node.navmesh) == "table" and node.navmesh or nil
    if own and node.modulePath == ELEMENT then
        if own.shape then into.shapes[#into.shapes + 1] = own.shape end
        for _, link in ipairs(own.links or {}) do into.links[#into.links + 1] = link end
    elseif own then
        for _, made in ipairs(navmeshData.elementsOf(own)) do
            if made.visible then
                if made.navmesh.shape then into.shapes[#into.shapes + 1] = made.navmesh.shape end
                for _, link in ipairs(made.navmesh.links or {}) do into.links[#into.links + 1] = link end
            end
        end
    end
    for _, child in ipairs(node.childs or {}) do navmeshData.collect(child, into) end
end

return navmeshData
