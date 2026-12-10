local style = require("modules/ui/style")
local utils = require("modules/utils/core/utils")
local area = require("modules/classes/spawn/area/area")
local projectedWireframe = require("modules/utils/editor/projectedWireframe")
local colors = require("modules/utils/navmesh/navmeshColors")

-- Surfaces a walkable area can be, with the navmesh area id each one is written as.
local surfaceLabels = { "Regular", "Road", "Pavement", "Stairs", "Terrain" }
local surfaceAreaIds = { 3, 4, 5, 15, 1 }

local kindLabels = { "Walkable", "Cut-out" }

local propertyNames = { "Visualize", "Outline Path", "Kind", "Surface", "Shrink edges" }

-- A navmesh area is a floor, not a volume, so its outline markers stand only this tall.
local OUTLINE_HEIGHT = 0.1

-- How far above the floor its outline is drawn, so it does not sink into the ground it follows.
local OVERLAY_LIFT = 0.05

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
    o.description = "A floor NPCs can walk, or a hole cut out of one. The outline markers are its corners, each at the floor's height there, so a ramp or a flight of stairs is an outline whose markers climb."
    o.previewNote = "Built into navmesh tiles from the Navmesh tab."
    o.icon = IconGlyphs.VectorPolygon

    o.noExport = true
    o.wantsViewportOverlayWhenUnspawned = true
    -- A floor follows the ground: a ramp or a flight of stairs has corners at different heights.
    o.outlineFreeHeight = true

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

---@protected
---@return number
function navmeshArea:getNewOutlineHeight()
    return OUTLINE_HEIGHT
end

---Draws the area in the viewport as what it is: a flat outline from corner to corner in the
---color of its surface, or of a cut-out, with its name at the middle.
---@param screen projectedScreenContext
---@param drawList table
function navmeshArea:drawViewportOverlay(screen, drawList)
    if not self.object or not self.previewed then return end

    local corners = self:getMarkersData()
    if #corners < 3 then return end

    local cutOut = self.kind == navmeshArea.kinds.cutOut
    local rgb = cutOut and colors.get("cutOut") or colors.surface(self:getAreaId())
    local color = colors.pack(rgb)
    local center = { x = 0, y = 0, z = 0 }

    for index, corner in ipairs(corners) do
        local nextCorner = corners[index % #corners + 1]

        projectedWireframe.drawWorldLine(drawList, screen,
            Vector4.new(corner.x, corner.y, corner.z + OVERLAY_LIFT, 1),
            Vector4.new(nextCorner.x, nextCorner.y, nextCorner.z + OVERLAY_LIFT, 1),
            { color = color, thickness = 2 })

        center.x, center.y, center.z = center.x + corner.x / #corners, center.y + corner.y / #corners, center.z + corner.z / #corners
    end

    projectedWireframe.drawWorldMarker(drawList, screen, Vector4.new(center.x, center.y, center.z + OVERLAY_LIFT, 1), {
        color = color,
        labelColor = colors.pack(colors.get("labelText")),
        text = (cutOut and "Cut-out: " or "") .. self.object.name,
        radius = 4 * style.viewSize,
        innerRadius = 1.5 * style.viewSize,
        badgeOffsetY = -14 * style.viewSize,
        fontRatio = 0.8,
        clampToScreen = false
    })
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
