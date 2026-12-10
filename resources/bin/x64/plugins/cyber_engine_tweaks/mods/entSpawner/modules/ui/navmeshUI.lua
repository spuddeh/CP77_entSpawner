local settings = require("modules/utils/core/settings")
local style = require("modules/ui/style")
local viewer = require("modules/utils/navmesh/navmeshViewer")
local navmeshDocument = require("modules/utils/navmesh/navmeshDocument")
local navmeshEditor = require("modules/utils/navmesh/navmeshEditor")
local navmeshBuilder = require("modules/utils/navmesh/navmeshBuilder")
local navmeshSuggest = require("modules/utils/navmesh/navmeshSuggest")

---@class navmeshUI
local navmeshUI = {}

-- Surfaces a floor can be, with the navmesh area id each is written as.
local surfaceLabels = { "Regular", "Road", "Pavement", "Stairs", "Terrain" }
local surfaceAreaIds = { 3, 4, 5, 15, 1 }

-- What a link can be, with the navmesh area id each is written as.
local linkLabels = { "Join", "Door", "Ladder", "Jump", "Elevator" }
local linkAreaIds = { 3, 10, 11, 12, 14 }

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
    combo("Agent", "navmeshAgent", agentLabels, "Which navmesh to read: the one people walk or the one vehicles drive.")
    combo("Color by", "navmeshColorBy", colorByLabels,
        "Area: what the surface is.\nLayer: the game's tiles or added ones.\nTile: one color per tile.\nIsland: one color per joined group.")
    slider("Radius", "navmeshRadius", 5, 100, "%.0f m", "How far round the player the navmesh is drawn.")
    slider("Height", "navmeshHeight", 2, 60, "%.0f m", "How far above and below the player the navmesh is drawn.")
    slider("Refresh", "navmeshRefresh", 0.5, 10, "%.1f s", "Seconds between reads of the navmesh while the player stands still.")
    checkbox("Fill", "navmeshFill", "Fill each polygon as well as outlining the mesh.")
    checkbox("Inner edges", "navmeshInnerEdges", "Draw the edges between polygons, not only the mesh outline.")
    checkbox("Labels", "navmeshLabels", "Name each tile and each off-mesh connection in the world.")
    checkbox("Links", "navmeshLinks", "Draw off-mesh connections as arrows. Grey ones are switched off.")
    slider("Outline width", "navmeshLineWidth", 0.5, 5, "%.1f px", "Width of the mesh outline.")
    slider("Fill opacity", "navmeshFillOpacity", 0.02, 1, "%.2f", "How solid the polygon fill is.")
    slider("Inner edge opacity", "navmeshInnerOpacity", 0.05, 1, "%.2f", "How solid the edges between polygons are.")
    slider("Label size", "navmeshLabelScale", 0.5, 2, "%.1f", "Size of the world labels.")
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
    style.sectionHeaderStart("NAVMESH EDITOR", "Draw navmesh by clicking in the world, from first person or the free camera.")

    local _, changed = style.toggleButton(
        navmeshEditor.enabled and (IconGlyphs.ExitToApp .. " Exit navmesh editor") or (IconGlyphs.Pencil .. " Edit navmesh"), navmeshEditor.enabled)
    if changed then
        navmeshEditor.setEnabled(not navmeshEditor.enabled)
    end
    style.tooltip("On: a bar of tools appears at the top of the screen, and clicks in the world draw navmesh instead of selecting World Builder elements.\nOff: everything is back to normal. What you drew stays.")

    ImGui.SameLine()
    checkbox("Show loaded navmesh", "navmeshShow", "Draw the navmesh the game has loaded round you, yours included.")

    if not navmeshBuilder.available() then
        style.styledTextWrapped("The WorldBuilderNavmesh plugin is not loaded, so what you draw is saved but not built. It needs RED4ext and game version 2.5.", style.warnColor)
    end

    style.sectionHeaderEnd()
end

---@param index integer
---@param shape table
---@return string
local function shapeLabel(index, shape)
    if shape.kind == "cut" then
        return string.format("%s Cut-out %d  (%d corners)", IconGlyphs.ContentCut, index, #shape.points)
    end

    return string.format("%s Floor %d  (%s, %d corners)", IconGlyphs.VectorPolygon, index,
        surfaceLabels[indexOf(surfaceAreaIds, shape.surface) + 1], #shape.points)
end

---The settings of the selected shape or link, edited in place.
local function drawSelected()
    local selected = navmeshEditor.selected
    local shape = selected and selected.shape and navmeshDocument.shapes[selected.shape]
    local link = selected and selected.link and navmeshDocument.links[selected.link]

    if shape then
        if shape.kind ~= "cut" then
            style.setNextItemWidth(160)
            local index, picked = ImGui.Combo("Surface##navmeshSelected", indexOf(surfaceAreaIds, shape.surface), surfaceLabels, #surfaceLabels)
            if picked then
                shape.surface = surfaceAreaIds[index + 1]
                navmeshDocument.touch()
            end
            style.tooltip("What this floor is. NPCs choose their way by it: crowds keep to pavement, and roads cost more to cross.")
        end

        local shrink, toggled = ImGui.Checkbox("Keep a person's width from the outline##navmeshSelected", shape.shrink == true)
        if toggled then
            shape.shrink = shrink
            navmeshDocument.touch()
        end
        style.tooltip("On: a floor is pulled in, and a cut-out pushed out, by the width of a person, so NPCs do not walk into what the outline follows.\nOff: NPCs can walk right up to the outline. Suggested shapes come with this off because they are measured that way.")
    elseif link then
        style.setNextItemWidth(160)
        local index, picked = ImGui.Combo("Type##navmeshSelected", indexOf(linkAreaIds, link.area), linkLabels, #linkLabels)
        if picked then
            link.area = linkAreaIds[index + 1]
            navmeshDocument.touch()
        end
        style.tooltip("What the link stands for. Join is a plain connection between two pieces of navmesh.")

        local twoWay, toggled = ImGui.Checkbox("Two-way##navmeshSelected", link.twoWay == true)
        if toggled then
            link.twoWay = twoWay
            navmeshDocument.touch()
        end
        style.tooltip("On: NPCs can take the link in both directions.\nOff: only from its first end to its second, as for a drop.")
    end
end

local function drawList()
    style.sectionHeaderStart("SHAPES", "Everything in the open navmesh file. Click one to select it in the world.")

    local shapes, links = navmeshDocument.shapes, navmeshDocument.links
    if #shapes == 0 and #links == 0 then
        style.mutedText("Nothing drawn yet. Turn the editor on and click the ground.")
    else
        local rows = math.min(#shapes + #links, 8)
        if ImGui.BeginChild("##navmeshList", 0, rows * ImGui.GetFrameHeightWithSpacing() + ImGui.GetStyle().WindowPadding.y, true) then
            local selected = navmeshEditor.selected
            for index, shape in ipairs(shapes) do
                ImGui.PushID(index)
                if ImGui.Selectable(shapeLabel(index, shape), selected ~= nil and selected.shape == index) then
                    navmeshEditor.selected = { shape = index }
                end
                ImGui.PopID()
            end
            for index, link in ipairs(links) do
                ImGui.PushID(#shapes + index)
                local label = string.format("%s Link %d  (%s, %s)", IconGlyphs.TransitConnectionVariant, index,
                    linkLabels[indexOf(linkAreaIds, link.area) + 1], link.twoWay and "two-way" or "one-way")
                if ImGui.Selectable(label, selected ~= nil and selected.link == index) then
                    navmeshEditor.selected = { link = index }
                end
                ImGui.PopID()
            end
        end
        ImGui.EndChild()

        ImGui.BeginDisabled(navmeshEditor.selected == nil)
        if ImGui.Button(IconGlyphs.DeleteOutline .. " Delete##navmeshDelete") then
            navmeshEditor.deleteSelected()
        end
        ImGui.EndDisabled()
        style.tooltip("Remove what is selected. The Delete key does the same with the Select tool.", ImGuiHoveredFlags.AllowWhenDisabled)

        drawSelected()
    end

    local last = navmeshBuilder.last
    if last then
        style.styledTextWrapped(last.summary, last.ok and style.mutedColor or style.warnColor)
        for _, issue in ipairs(last.issues) do
            style.styledTextWrapped(IconGlyphs.AlertOutline .. " " .. issue, style.warnColor)
        end
    end

    style.sectionHeaderEnd()
end

local function drawDrawingSettings()
    style.setNextItemWidth(160)
    local index, picked = ImGui.Combo("New floors are", indexOf(surfaceAreaIds, navmeshEditor.surface), surfaceLabels, #surfaceLabels)
    if picked then navmeshEditor.surface = surfaceAreaIds[index + 1] end
    style.tooltip("The surface the floors you draw next get. Change one afterwards by selecting it.")

    local shrink, toggled = ImGui.Checkbox("Keep a person's width from what I draw", navmeshEditor.shrink)
    if toggled then navmeshEditor.shrink = shrink end
    style.tooltip("On: click along the walls, and the floor is pulled in so NPCs do not walk into them.\nOff: the floor is exactly what you click.")

    style.setNextItemWidth(160)
    index, picked = ImGui.Combo("New links are", indexOf(linkAreaIds, navmeshEditor.linkArea), linkLabels, #linkLabels)
    if picked then navmeshEditor.linkArea = linkAreaIds[index + 1] end
    style.tooltip("What the links you draw next stand for.")

    local twoWay
    twoWay, toggled = ImGui.Checkbox("New links are two-way", navmeshEditor.twoWay)
    if toggled then navmeshEditor.twoWay = twoWay end
    style.tooltip("Off: a link only runs from its first click to its second, as for a drop.")
end

local function drawSuggestSettings()
    local options = navmeshSuggest.options
    local changed

    style.setNextItemWidth(160)
    options.radius, changed = ImGui.SliderFloat("Reach", options.radius, 3, 25, "%.0f m")
    style.tooltip("How far from your click the ground is measured. Further takes longer.")

    local links
    links, changed = ImGui.Checkbox("Link ledges", options.links)
    if changed then options.links = links end
    style.tooltip("Where two measured floors meet at a drop, add a jump link: both ways up to 1 m, down only above that.")

    style.setNextItemWidth(160)
    options.maxDrop, changed = ImGui.SliderFloat("Highest ledge", options.maxDrop, 0.5, 6, "%.1f m")
    style.tooltip("Ledges higher than this get no link, and the ground below them is not measured.")

    style.setNextItemWidth(160)
    options.minArea, changed = ImGui.SliderFloat("Smallest patch", options.minArea, 0.5, 10, "%.1f m2")
    style.tooltip("Measured patches of floor smaller than this are left out.")
end

local function drawFileSettings()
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
    style.tooltip("The navmesh file that is open. It is saved as you draw.")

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
end

local settingsSections = {
    { label = "Drawing", draw = drawDrawingSettings },
    { label = "Suggest", draw = drawSuggestSettings },
    { label = "File", draw = drawFileSettings },
    { label = "Loaded navmesh view", draw = drawViewerSettings }
}

local function drawSettings()
    if ImGui.TreeNodeEx(IconGlyphs.CogOutline .. " Settings##navmeshSettings", ImGuiTreeNodeFlags.SpanFullWidth) then
        for _, section in ipairs(settingsSections) do
            if ImGui.TreeNodeEx(section.label .. "##navmeshSettings", ImGuiTreeNodeFlags.SpanFullWidth) then
                section.draw()
                ImGui.TreePop()
            end
        end
        ImGui.TreePop()
    end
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
navmeshUI.suggest = navmeshSuggest

-- A build changes the live mesh, so the viewer reads it again.
navmeshEditor.onBuilt = viewer.refresh

function navmeshUI.draw()
    drawEdit()
    drawList()
    drawSettings()
    drawLoadedMesh()
end

return navmeshUI
