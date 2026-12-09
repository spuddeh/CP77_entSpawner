local style = require("modules/ui/style")
local utils = require("modules/utils/core/utils")
local area = require("modules/classes/spawn/area/area")

-- Surfaces a walkable area can be, with the navmesh area id each one is written as.
local surfaceLabels = { "Regular", "Road", "Pavement", "Stairs", "Terrain" }
local surfaceAreaIds = { 3, 4, 5, 15, 1 }

local kindLabels = { "Walkable", "Cut-out" }

local propertyNames = { "Visualize", "Outline Path", "Kind", "Surface", "Shrink edges" }

---An area of navmesh. Its outline markers are the corners of a floor NPCs can walk, or of a hole
---cut out of one. It places no node of its own: the Navmesh tab turns every navmesh area of a
---project into tiles.
---@class navmeshArea : area
---@field public kind integer 0 = walkable floor, 1 = cut-out.
---@field public surface integer 0-based index into the surface list.
---@field public shrinkEdges boolean Pull the outline in by the agent's radius.
local navmeshArea = setmetatable({}, { __index = area })

---Values of `navmeshArea.kind`.
navmeshArea.kinds = { walkable = 0, cutOut = 1 }

function navmeshArea:new()
    local o = area.new(self)

    o.spawnListType = "files"
    o.dataType = "Navmesh Area"
    o.spawnDataPath = "data/spawnables/navmesh/area/"
    o.modulePath = "navmesh/navmeshArea"
    o.node = "---"
    o.description = "A floor NPCs can walk, or a hole cut out of one. The outline markers are its corners, each at the floor's height."
    o.previewNote = "Built into navmesh tiles from the Navmesh tab."
    o.icon = IconGlyphs.VectorPolygon

    o.noExport = true

    o.kind = navmeshArea.kinds.walkable
    o.surface = 0
    o.shrinkEdges = true

    setmetatable(o, { __index = self })
    return o
end

function navmeshArea:save()
    local data = area.save(self)

    data.kind = self.kind
    data.surface = self.surface
    data.shrinkEdges = self.shrinkEdges

    return data
end

---The navmesh area id this area's polygons are written with.
---@return integer
function navmeshArea:getAreaId()
    return surfaceAreaIds[self.surface + 1] or surfaceAreaIds[1]
end

function navmeshArea:draw()
    if not self.maxPropertyWidth then
        self.maxPropertyWidth = utils.getTextMaxWidth(propertyNames) + 2 * ImGui.GetStyle().ItemSpacing.x + ImGui.GetCursorPosX()
    end

    area.draw(self)

    local changed

    style.mutedText("Kind")
    ImGui.SameLine()
    ImGui.SetCursorPosX(self.maxPropertyWidth)
    self.kind, changed = style.trackedCombo(self.object, "##navmeshKind", self.kind, kindLabels, 110, {
        tooltip = "Walkable: NPCs can walk inside the outline.\nCut-out: removes what lies inside the outline from the walkable areas it overlaps."
    })

    if self.kind == navmeshArea.kinds.walkable then
        style.mutedText("Surface")
        ImGui.SameLine()
        ImGui.SetCursorPosX(self.maxPropertyWidth)
        self.surface, changed = style.trackedCombo(self.object, "##navmeshSurface", self.surface, surfaceLabels, 110, {
            tooltip = "What the floor is. NPCs choose their way by it: crowds keep to pavement, and roads cost more to cross."
        })

        style.mutedText("Shrink edges")
        ImGui.SameLine()
        ImGui.SetCursorPosX(self.maxPropertyWidth)
        self.shrinkEdges, changed = style.trackedCheckbox(self.object, "##navmeshShrinkEdges", self.shrinkEdges)
        style.tooltip("Pull the outline in by the width of a person, so NPCs do not walk into the walls round it.\nTurn off when the outline is already drawn that far from the walls.")
    end
end

return navmeshArea
