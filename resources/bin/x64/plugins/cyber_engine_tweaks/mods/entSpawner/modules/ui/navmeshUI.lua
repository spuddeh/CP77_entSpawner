local settings = require("modules/utils/core/settings")
local style = require("modules/ui/style")
local viewer = require("modules/utils/navmesh/navmeshViewer")
local navmeshDocument = require("modules/utils/navmesh/navmeshDocument")
local navmeshEditor = require("modules/utils/navmesh/navmeshEditor")
local navmeshBuilder = require("modules/utils/navmesh/navmeshBuilder")

---@class navmeshUI
local navmeshUI = {}

-- Surfaces a floor can be, with the navmesh area id each is written as.
local surfaceLabels = { "Regular", "Road", "Pavement", "Stairs", "Terrain" }
local surfaceAreaIds = { 3, 4, 5, 15, 1 }

-- What a link can be, with the navmesh area id each is written as.
local linkLabels = { "Join", "Door", "Ladder", "Jump", "Elevator" }
local linkAreaIds = { 3, 10, 11, 12, 14 }

local tools = {
    { id = navmeshEditor.tools.select, label = IconGlyphs.CursorDefault .. " Select",
      hint = "Click a shape, a corner or a link end. Drag a corner to move it. Delete removes what is selected." },
    { id = navmeshEditor.tools.floor, label = IconGlyphs.VectorPolygon .. " Floor",
      hint = "Click the corners of a floor NPCs can walk. Each corner takes the height of what you click, so a ramp or stairs is just an outline that climbs.\nEnter or a click on the first corner finishes. Backspace removes the last corner. Esc starts over." },
    { id = navmeshEditor.tools.cut, label = IconGlyphs.ContentCut .. " Cut-out",
      hint = "Click the corners of a hole to cut out of the floors it overlaps, round a pillar or a counter.\nEnter or a click on the first corner finishes." },
    { id = navmeshEditor.tools.link, label = IconGlyphs.TransitConnectionVariant .. " Link",
      hint = "Click where a link starts, then where it ends. It joins two places no floor joins: a doorway, a ladder, a drop." }
}

local newName = ""

local agentLabels = { "People", "Vehicles" }
local colorByLabels = { "Area", "Layer", "Tile", "Island" }

---Draws a checkbox bound to a setting, with a tooltip.
---@param label string
---@param key string Field of `settings`.
---@param tooltip string
local function checkbox(label, key, tooltip)
    local value, changed = ImGui.Checkbox(label, settings[key])
    if changed then
        settings[key] = value
        settings.save()
    end
    style.tooltip(tooltip)
end

---Draws a float slider bound to a setting, with a tooltip.
---@param label string
---@param key string Field of `settings`.
---@param min number
---@param max number
---@param format string
---@param tooltip string
local function slider(label, key, min, max, format, tooltip)
    style.setNextItemWidth(160)
    local value, changed = ImGui.SliderFloat(label, settings[key], min, max, format)
    if changed then
        settings[key] = value
        settings.save()
    end
    style.tooltip(tooltip)
end

---Draws a combo bound to a setting that stores the 0-based index, with a tooltip.
---@param label string
---@param key string Field of `settings`.
---@param labels string[]
---@param tooltip string
local function combo(label, key, labels, tooltip)
    style.setNextItemWidth(160)
    local index, changed = ImGui.Combo(label, settings[key], labels, #labels)
    if changed then
        settings[key] = index
        settings.save()
    end
    style.tooltip(tooltip)
end

local function drawViewerSettings()
    style.sectionHeaderStart("VIEWER", "Draws the navmesh the game has loaded round you.")
    checkbox("Show navmesh", "navmeshShow", "Draw the navmesh that is loaded round the player.")
    combo("Agent", "navmeshAgent", agentLabels, "Which navmesh to read: the one people walk or the one vehicles drive.")
    combo("Color by", "navmeshColorBy", colorByLabels,
        "Area: what the surface is.\nLayer: the game's tiles or added ones.\nTile: one color per tile.\nIsland: one color per joined group.")
    slider("Radius", "navmeshRadius", 5, 100, "%.0f m", "How far round the player the navmesh is drawn.")
    slider("Height", "navmeshHeight", 2, 60, "%.0f m", "How far above and below the player the navmesh is drawn.")
    slider("Refresh", "navmeshRefresh", 0.5, 10, "%.1f s", "Seconds between reads of the navmesh while the player stands still.")

    if ImGui.Button(IconGlyphs.Refresh .. " Read now") then
        viewer.refresh()
    end
    style.tooltip("Read the navmesh again now.")
    style.sectionHeaderEnd()

    style.sectionHeaderStart("DISPLAY")
    checkbox("Fill", "navmeshFill", "Fill each polygon as well as outlining the mesh.")
    checkbox("Inner edges", "navmeshInnerEdges", "Draw the edges between polygons, not only the mesh outline.")
    checkbox("Labels", "navmeshLabels", "Name each tile and each off-mesh connection in the world.")
    checkbox("Links", "navmeshLinks", "Draw off-mesh connections as arrows. Grey ones are switched off.")
    slider("Outline width", "navmeshLineWidth", 0.5, 5, "%.1f px", "Width of the mesh outline.")
    slider("Fill opacity", "navmeshFillOpacity", 0.02, 1, "%.2f", "How solid the polygon fill is.")
    slider("Inner edge opacity", "navmeshInnerOpacity", 0.05, 1, "%.2f", "How solid the edges between polygons are.")
    slider("Label size", "navmeshLabelScale", 0.5, 2, "%.1f", "Size of the world labels.")
    style.sectionHeaderEnd()
end

local function drawLoadedMesh()
    style.sectionHeaderStart("LOADED MESH")

    if viewer.status ~= "" then
        style.styledTextWrapped(viewer.status, style.warnColor)
    elseif not settings.navmeshShow then
        style.mutedText("The viewer is off.")
    else
        ImGui.TextWrapped(viewer.summary)
        for index, row in ipairs(viewer.legend) do
            ImGui.PushID(index)
            ImGui.ColorButton("##navmeshLegend", { row.rgb[1] / 255, row.rgb[2] / 255, row.rgb[3] / 255, 1 })
            ImGui.SameLine()
            ImGui.Text(string.format("%s  %d polygons", row.name, row.polys))
            ImGui.PopID()
        end
    end

    style.sectionHeaderEnd()

    if viewer.status == "" and settings.navmeshShow then
        style.sectionHeaderStart("UNDER YOU")
        ImGui.TextWrapped(viewer.probe)
        style.sectionHeaderEnd()
    end
end

---@param list integer[]
---@param value integer
---@return integer index 0-based
local function indexOf(list, value)
    for index, entry in ipairs(list) do
        if entry == value then return index - 1 end
    end

    return 0
end

local function drawEdit()
    style.sectionHeaderStart("EDIT", "Draw navmesh by clicking in the world, from editor mode's free camera.")

    local enabled, changed = style.toggleButton(IconGlyphs.Pencil .. " Edit navmesh", navmeshEditor.enabled)
    if changed then
        navmeshEditor.setEnabled(not navmeshEditor.enabled)
    end
    style.tooltip("Turns editor mode on and gives its viewport to the navmesh tools. Selecting and moving World Builder elements is paused while this is on.")

    if not navmeshBuilder.available() then
        style.styledTextWrapped("The WorldBuilderNavmesh plugin is not loaded, so what you draw is saved but not built. It needs RED4ext and game version 2.5.", style.warnColor)
    end

    if navmeshEditor.enabled then
        for index, tool in ipairs(tools) do
            if index > 1 then ImGui.SameLine() end
            local _, picked = style.toggleButton(tool.label .. "##navmeshTool", navmeshEditor.tool == tool.id)
            if picked then
                navmeshEditor.setTool(tool.id)
            end
            style.tooltip(tool.hint)
        end

        if navmeshEditor.tool == navmeshEditor.tools.floor then
            style.setNextItemWidth(160)
            local index, picked = ImGui.Combo("Surface", indexOf(surfaceAreaIds, navmeshEditor.surface), surfaceLabels, #surfaceLabels)
            if picked then navmeshEditor.surface = surfaceAreaIds[index + 1] end
            style.tooltip("What the floors you draw next are. NPCs choose their way by it: crowds keep to pavement, and roads cost more to cross.")

            local shrink, toggled = ImGui.Checkbox("Shrink edges", navmeshEditor.shrink)
            if toggled then navmeshEditor.shrink = shrink end
            style.tooltip("Pull each floor's outline in by the width of a person, so NPCs do not walk into the walls round it.\nTurn off when you click that far from the walls yourself.")
        elseif navmeshEditor.tool == navmeshEditor.tools.link then
            style.setNextItemWidth(160)
            local index, picked = ImGui.Combo("Type", indexOf(linkAreaIds, navmeshEditor.linkArea), linkLabels, #linkLabels)
            if picked then navmeshEditor.linkArea = linkAreaIds[index + 1] end
            style.tooltip("What the links you draw next stand for. Join is a plain connection between two pieces of navmesh.")

            local twoWay, toggled = ImGui.Checkbox("Two-way", navmeshEditor.twoWay)
            if toggled then navmeshEditor.twoWay = twoWay end
            style.tooltip("On: NPCs can take the link in both directions.\nOff: only from its first click to its second, as for a drop.")
        end

        for _, tool in ipairs(tools) do
            if tool.id == navmeshEditor.tool then
                style.styledTextWrapped(tool.hint, style.mutedColor)
            end
        end
    end

    style.sectionHeaderEnd()
end

local function drawDocument()
    style.sectionHeaderStart("NAVMESH", "What you have drawn. It is saved in its own file and goes out with the next export.")

    style.setNextItemWidth(200)
    if ImGui.BeginCombo("##navmeshDocument", navmeshDocument.name) then
        for _, name in ipairs(navmeshDocument.list()) do
            if ImGui.Selectable(name, name == navmeshDocument.name) and name ~= navmeshDocument.name then
                navmeshDocument.open(name)
                navmeshEditor.selected = nil
            end
        end
        ImGui.EndCombo()
    end
    style.tooltip("The navmesh file that is open.")

    style.setNextItemWidth(140)
    newName = ImGui.InputTextWithHint("##navmeshNewName", "New name...", newName, 64)
    ImGui.SameLine()
    local cleanName = newName:gsub("[^%w_%-]", "_")
    ImGui.BeginDisabled(cleanName == "")
    if ImGui.Button(IconGlyphs.Plus .. " New##navmeshNew") then
        navmeshDocument.open(cleanName)
        navmeshDocument.save()
        navmeshEditor.selected = nil
        newName = ""
    end
    ImGui.EndDisabled()
    style.tooltip("Start an empty navmesh file with this name.", ImGuiHoveredFlags.AllowWhenDisabled)

    local floors, cuts = 0, 0
    for _, shape in ipairs(navmeshDocument.shapes) do
        if shape.kind == "cut" then cuts = cuts + 1 else floors = floors + 1 end
    end
    ImGui.Text(string.format("%d floors, %d cut-outs, %d links", floors, cuts, #navmeshDocument.links))

    ImGui.BeginDisabled(navmeshEditor.selected == nil)
    if ImGui.Button(IconGlyphs.DeleteOutline .. " Delete selected##navmesh") then
        navmeshEditor.deleteSelected()
    end
    ImGui.EndDisabled()
    style.tooltip("Remove the selected corner, shape or link. The Delete key does the same in the viewport.", ImGuiHoveredFlags.AllowWhenDisabled)

    local last = navmeshBuilder.last
    if last then
        style.styledTextWrapped(last.summary, last.ok and style.regularColor or style.warnColor)
        for _, issue in ipairs(last.issues) do
            style.styledTextWrapped(IconGlyphs.AlertOutline .. " " .. issue, style.warnColor)
        end
    end

    style.sectionHeaderEnd()
end

---Turns the navmesh editor on or off, as the tab's button does.
---@param state boolean
function navmeshUI.setEditing(state)
    navmeshEditor.setEnabled(state)
end

---Turns the viewer on or off, as the tab's checkbox does.
---@param state boolean
function navmeshUI.setViewerShown(state)
    settings.navmeshShow = state == true
    settings.save()
end

---The editor and the open navmesh file, for other modules and for checks from the console.
navmeshUI.editor = navmeshEditor
navmeshUI.document = navmeshDocument

-- A build changes the live mesh, so the viewer reads it again.
navmeshEditor.onBuilt = viewer.refresh

function navmeshUI.draw()
    drawEdit()
    drawDocument()
    drawViewerSettings()
    drawLoadedMesh()
end

return navmeshUI
