local visualized = require("modules/classes/spawn/visualized")
local style = require("modules/ui/style")
local utils = require("modules/utils/core/utils")
local history = require("modules/utils/project/history")
local projectedWireframe = require("modules/utils/editor/projectedWireframe")
local colors = require("modules/utils/navmesh/navmeshColors")

-- What a link is, with the navmesh area id each one is written as.
local typeLabels = { "Join", "Door", "Ladder", "Jump", "Elevator" }
local typeAreaIds = { 3, 10, 11, 12, 14 }

local propertyNames = { "Visualize", "Type", "Two-way", "Radius", "End" }

---A link between two places on the navmesh that no walkable floor joins: a doorway, a ladder, a
---drop. It starts at the element's position and ends at a second point. Every island of navmesh
---needs at least one link, or one shared edge, to the mesh round it. It places no node of its own.
---@class navmeshLink : visualized
---@field public target table World position of the link's end: { x, y, z }.
---@field public targetSet boolean False until the end has been placed.
---@field public twoWay boolean NPCs can walk it in both directions.
---@field public radius number How far from each end an NPC can be to take the link.
---@field public linkType integer 0-based index into the type list.
local navmeshLink = setmetatable({}, { __index = visualized })

function navmeshLink:new()
    local o = visualized.new(self)

    o.spawnListType = "files"
    o.dataType = "Navmesh Link"
    o.spawnDataPath = "data/spawnables/navmesh/link/"
    o.modulePath = "navmesh/navmeshLink"
    o.node = "---"
    o.description = "Joins two places on the navmesh that no floor joins: a doorway, a ladder, a drop. Starts at this element and ends at a point picked in the world."
    o.previewNote = "Built into navmesh tiles from the Navmesh tab."
    o.icon = IconGlyphs.TransitConnectionVariant

    o.previewed = true
    o.previewShape = "sphere"
    o.previewColor = "blue"
    o.wantsViewportOverlayWhenUnspawned = true

    o.noExport = true

    o.target = { x = 0, y = 0, z = 0 }
    o.targetSet = false
    o.twoWay = true
    o.radius = 0.5
    o.linkType = 0
    o.maxPropertyWidth = nil

    setmetatable(o, { __index = self })
    return o
end

function navmeshLink:save()
    local data = visualized.save(self)

    data.target = { x = self.target.x, y = self.target.y, z = self.target.z }
    data.targetSet = self.targetSet
    data.twoWay = self.twoWay
    data.radius = self.radius
    data.linkType = self.linkType

    return data
end

function navmeshLink:loadSpawnData(data, position, rotation)
    visualized.loadSpawnData(self, data, position, rotation)

    -- Copy the end point because load payloads may be reused.
    self.target = { x = self.target.x or 0, y = self.target.y or 0, z = self.target.z or 0 }
end

---The navmesh area id this link is written with.
---@return integer
function navmeshLink:getAreaId()
    return typeAreaIds[self.linkType + 1] or typeAreaIds[1]
end

---@return boolean
function navmeshLink:canEdit()
    return self.object ~= nil and not self.object:isLocked()
end

---@return boolean
function navmeshLink:isPickingEnd()
    local sUI = self.object and self.object.sUI or nil

    return sUI ~= nil
        and type(sUI.isHierarchyPickActive) == "function"
        and sUI.isHierarchyPickActive(self.object) == true
end

---Starts a click in the world that places the link's end.
---@return boolean started
function navmeshLink:beginEndPick()
    local sUI = self.object and self.object.sUI or nil

    if not sUI or type(sUI.beginHierarchyPick) ~= "function" then
        return false
    end

    return sUI.beginHierarchyPick(self.object, function(target)
        if not self:canEdit() then
            return true
        end

        local position = target:getPosition()
        history.addAction(history.getElementChange(self.object))
        self.target = { x = position.x, y = position.y, z = position.z }
        self.targetSet = true

        -- One click places the end.
        return true
    end, {
        -- Accept only the editor's world-position pick.
        canPick = function(target)
            return type(target) == "table" and target.id == nil and type(target.getPosition) == "function"
        end,
        restoreOwnerSelection = false
    })
end

function navmeshLink:cancelEndPick()
    local sUI = self.object and self.object.sUI or nil

    if sUI and type(sUI.cancelHierarchyPick) == "function" then
        sUI.cancelHierarchyPick(self.object)
    end
end

function navmeshLink:draw()
    if not self.maxPropertyWidth then
        self.maxPropertyWidth = utils.getTextMaxWidth(propertyNames) + 4 * ImGui.GetStyle().ItemSpacing.x + ImGui.GetCursorPosX()
    end

    self:drawPreviewCheckbox("Visualize", self.maxPropertyWidth)

    local changed

    style.mutedText("Type")
    ImGui.SameLine()
    ImGui.SetCursorPosX(self.maxPropertyWidth)
    self.linkType, changed = style.trackedCombo(self.object, "##navmeshLinkType", self.linkType, typeLabels, 110, {
        tooltip = "What the link stands for. Join is a plain connection between two pieces of navmesh."
    })

    style.mutedText("Two-way")
    ImGui.SameLine()
    ImGui.SetCursorPosX(self.maxPropertyWidth)
    self.twoWay, changed = style.trackedCheckbox(self.object, "##navmeshLinkTwoWay", self.twoWay)
    style.tooltip("On: NPCs can take the link in both directions.\nOff: only from this element to the end, as for a drop.")

    style.mutedText("Radius")
    ImGui.SameLine()
    ImGui.SetCursorPosX(self.maxPropertyWidth)
    self.radius, changed = style.trackedDragFloat(self.object, "##navmeshLinkRadius", self.radius, 0.01, 0.1, 5, "%.2f m", 80)
    style.tooltip("How close to each end the navmesh has to be for the link to join it.")

    local editable = self:canEdit()
    local picking = self:isPickingEnd()

    if picking and not editable then
        self:cancelEndPick()
        picking = false
    end

    style.mutedText("End")
    ImGui.SameLine()
    ImGui.SetCursorPosX(self.maxPropertyWidth)
    ImGui.BeginDisabled(not editable)
    local nextPicking, pickingChanged = style.toggleButton(IconGlyphs.MapMarkerPlusOutline .. "##navmeshLinkPickEnd", picking)
    ImGui.EndDisabled()

    if pickingChanged then
        if nextPicking then
            self:beginEndPick()
        else
            self:cancelEndPick()
        end
    end

    if not editable then
        style.tooltip("Unlock this link to place its end.", ImGuiHoveredFlags.AllowWhenDisabled)
    elseif picking then
        style.tooltip("Click in the world where the link ends.\nPress Esc or this button again to stop.", ImGuiHoveredFlags.AllowWhenDisabled)
    else
        style.tooltip("Place the link's end by clicking in the world.", ImGuiHoveredFlags.AllowWhenDisabled)
    end

    ImGui.SameLine()
    if self.targetSet then
        style.mutedText(string.format("%.2f, %.2f, %.2f", self.target.x, self.target.y, self.target.z))
    else
        style.mutedText("Not placed")
    end
end

---Draws the link in the viewport: a line to its end, and a marker there.
---@param screen projectedScreenContext
---@param drawList table
function navmeshLink:drawViewportOverlay(screen, drawList)
    if not self.object or not self.previewed or not self.targetSet then return end

    local target = Vector4.new(self.target.x, self.target.y, self.target.z, 1)
    local color = colors.pack(colors.get("link"))

    projectedWireframe.drawWorldLine(drawList, screen, self.position, target, { color = color, thickness = 2 })
    projectedWireframe.drawWorldMarker(drawList, screen, target, {
        color = color,
        labelColor = colors.pack(colors.get("labelText")),
        text = self.twoWay and "two-way" or "one-way",
        radius = 5 * style.viewSize,
        innerRadius = 2 * style.viewSize,
        badgeOffsetY = -14 * style.viewSize,
        fontRatio = 0.8,
        clampToScreen = false
    })
end

function navmeshLink:getProperties()
    return visualized.getProperties(self)
end

return navmeshLink
