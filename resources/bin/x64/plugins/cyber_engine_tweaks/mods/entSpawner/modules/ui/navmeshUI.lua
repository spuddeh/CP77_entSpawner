local style = require("modules/ui/style")
local viewer = require("modules/utils/navmesh/navmeshViewer")
local navmeshDocument = require("modules/utils/navmesh/navmeshDocument")
local navmeshEditor = require("modules/utils/navmesh/navmeshEditor")
local navmeshBuilder = require("modules/utils/navmesh/navmeshBuilder")
local navmeshSuggest = require("modules/utils/navmesh/navmeshSuggest")
local navmeshSettingsUI = require("modules/ui/navmeshSettingsUI")

---The Navmesh tab: the way into the navmesh editor, and what has been drawn. Options live in the
---Settings tab's Navmesh section.
local navmeshUI = {}

local surfaceLabels, surfaceAreaIds = navmeshSettingsUI.surfaceLabels, navmeshSettingsUI.surfaceAreaIds
local linkLabels, linkAreaIds = navmeshSettingsUI.linkLabels, navmeshSettingsUI.linkAreaIds
local indexOf = navmeshSettingsUI.indexOf

local newName = ""

local STEPS = {
    "Door: click a door that NPCs cannot get through. It gets the link the game gives its own doors.",
    "Floor, Cut-out, Link: draw by hand where the game has no navmesh, or where yours should differ.",
    "Test walk: click two points and an NPC walks between them. Right click undoes in every tool."
}

local function drawEdit()
    local label = navmeshEditor.enabled and (IconGlyphs.ExitToApp .. " Exit navmesh editor") or (IconGlyphs.Pencil .. " Edit navmesh")
    local _, changed = style.toggleButton(label .. "##navmeshEdit", navmeshEditor.enabled)
    if changed then
        navmeshEditor.setEnabled(not navmeshEditor.enabled)
    end
    style.tooltip("On: a bar of tools appears at the top of the screen, the loaded navmesh is shown, and clicks in the world draw navmesh.\nOff: everything is back to normal. What was drawn stays.")

    if not navmeshBuilder.available() then
        style.styledTextWrapped("The WorldBuilderNavmesh plugin is not loaded, so what is drawn is saved but not built. It needs RED4ext and game version 2.5.", style.warnColor)
    end
    if viewer.status ~= "" then
        style.styledTextWrapped(viewer.status, style.warnColor)
    end

    if #navmeshDocument.shapes == 0 and #navmeshDocument.links == 0 then
        ImGui.Spacing()
        for index, step in ipairs(STEPS) do
            style.styledTextWrapped(string.format("%d. %s", index, step), style.mutedColor)
        end
    end
end

local function drawFile()
    style.sectionHeaderStart("FILE", "The navmesh file that is open. It is saved as it is drawn, and goes out with the next export.")

    ImGui.SetNextItemWidth(150 * style.viewSize)
    if ImGui.BeginCombo("##navmeshDocument", navmeshDocument.name) then
        for _, name in ipairs(navmeshDocument.list()) do
            if ImGui.Selectable(name, name == navmeshDocument.name) and name ~= navmeshDocument.name then
                navmeshDocument.open(name)
                navmeshEditor.selected = nil
            end
        end
        ImGui.EndCombo()
    end
    style.tooltip("Open another navmesh file.")

    ImGui.SameLine()
    ImGui.SetNextItemWidth(110 * style.viewSize)
    newName = ImGui.InputTextWithHint("##navmeshNewName", "New file...", newName, 64)
    ImGui.SameLine()
    local cleanName = newName:gsub("[^%w_%-]", "_")
    ImGui.BeginDisabled(cleanName == "")
    if ImGui.Button(IconGlyphs.Plus .. "##navmeshNew") then
        navmeshDocument.open(cleanName)
        navmeshDocument.save()
        navmeshEditor.selected = nil
        newName = ""
    end
    ImGui.EndDisabled()
    style.tooltip("Start an empty navmesh file with this name.", ImGuiHoveredFlags.AllowWhenDisabled)

    style.sectionHeaderEnd()
end

---@param index integer
---@param shape table
---@return string
local function shapeLabel(index, shape)
    if shape.kind == "cut" then
        return string.format("%s Cut-out %d%s", IconGlyphs.ContentCut, index, shape.gameTile and "  (cuts the game's navmesh)" or "")
    end

    return string.format("%s Floor %d  (%s)", IconGlyphs.VectorPolygon, index, surfaceLabels[indexOf(surfaceAreaIds, shape.surface) + 1])
end

---The settings of the selected shape or link, edited in place.
local function drawSelected()
    local selected = navmeshEditor.selected
    local shape = selected and selected.shape and navmeshDocument.shapes[selected.shape]
    local link = selected and selected.link and navmeshDocument.links[selected.link]

    if shape then
        if shape.kind ~= "cut" then
            ImGui.SetNextItemWidth(150 * style.viewSize)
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
        style.tooltip("On: a floor is pulled in, and a cut-out pushed out, by the width of a person.\nOff: NPCs can walk right up to the outline. Auto fill measures that width itself, so its shapes come with this off.")
        if shape.kind == "cut" then
            local gameTile
            gameTile, toggled = ImGui.Checkbox("Cut the game's navmesh too##navmeshSelected", shape.gameTile == true)
            if toggled then
                shape.gameTile = gameTile
                navmeshDocument.touch()
            end
            style.tooltip("On: the cut-out takes away the game's own navmesh where it overlaps it, as well as floor you drew.\nOff: it only cuts floor you drew.")
        end
    elseif link then
        local issue = navmeshEditor.linkIssues[selected.link]
        if issue then
            style.styledTextWrapped(IconGlyphs.AlertOutline .. " " .. issue, style.warnColor)
        end
        ImGui.SetNextItemWidth(150 * style.viewSize)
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

        local gameTile
        gameTile, toggled = ImGui.Checkbox("In the game's own navmesh##navmeshSelected", link.gameTile == true)
        if toggled then
            link.gameTile = gameTile
            navmeshDocument.touch()
        end
        style.tooltip("On: the link is added to the game's navmesh where it starts, the way the game's own doors and jumps are. Use it between two places the game already has navmesh.\nOff: the link lives with floor you drew, so one of its ends has to be on that floor.")
    end
end

local function drawList()
    local shapes, links = navmeshDocument.shapes, navmeshDocument.links
    if #shapes == 0 and #links == 0 then return end

    style.sectionHeaderStart("DRAWN", "Everything in the open navmesh file. Click one to select it in the world.")

    local rows = math.min(#shapes + #links, 10)
    if ImGui.BeginChild("##navmeshList", 0, rows * ImGui.GetFrameHeightWithSpacing() + ImGui.GetStyle().WindowPadding.y, true) then
        local selected = navmeshEditor.selected
        for index, shape in ipairs(shapes) do
            ImGui.PushID(index)
            -- Selectable hands back the row's new state, true on every frame it is selected: only a
            -- change is a click. Selecting on "true" would re-select each frame and drop the corner
            -- a drag in the world is holding.
            local was = selected ~= nil and selected.shape == index
            if ImGui.Selectable(shapeLabel(index, shape), was) ~= was then
                navmeshEditor.selected = { shape = index }
            end
            ImGui.PopID()
        end
        for index, link in ipairs(links) do
            ImGui.PushID(#shapes + index)
            local label = string.format("%s Link %d  (%s, %s%s)", IconGlyphs.TransitConnectionVariant, index,
                linkLabels[indexOf(linkAreaIds, link.area) + 1], link.twoWay and "two-way" or "one-way",
                link.gameTile and ", in the game's navmesh" or "")
            local issue = navmeshEditor.linkIssues[index]
            if issue then
                label = IconGlyphs.AlertOutline .. " " .. label
                ImGui.PushStyleColor(ImGuiCol.Text, style.warnColor)
            end
            local was = selected ~= nil and selected.link == index
            if ImGui.Selectable(label, was) ~= was then
                navmeshEditor.selected = { link = index }
            end
            if issue then
                ImGui.PopStyleColor()
                style.tooltip(issue)
            end
            ImGui.PopID()
        end
    end
    ImGui.EndChild()

    if navmeshEditor.selected then
        drawSelected()
        if style.dangerButton(IconGlyphs.DeleteOutline .. " Delete##navmeshDelete") then
            navmeshEditor.deleteSelected()
        end
        style.tooltip("Remove what is selected.")
    end

    local last = navmeshBuilder.last
    if last and last.joined then
        style.styledTextWrapped(last.joined, style.mutedColor)
    end
    if last and (not last.ok or #last.issues > 0) then
        style.styledTextWrapped(last.summary, last.ok and style.mutedColor or style.warnColor)
        for _, issue in ipairs(last.issues) do
            style.styledTextWrapped(IconGlyphs.AlertOutline .. " " .. issue, style.warnColor)
        end
    end

    style.sectionHeaderEnd()
end

---What the colors of the loaded navmesh stand for, while it is shown.
local function drawLegend()
    if #viewer.legend == 0 then return end

    style.sectionHeaderStart("LOADED NAVMESH", "The navmesh the game has loaded round the player. Its options are in Settings, under Navmesh.")
    for index, row in ipairs(viewer.legend) do
        ImGui.PushID(index)
        ImGui.ColorButton("##navmeshLegend", { row.rgb[1] / 255, row.rgb[2] / 255, row.rgb[3] / 255, 1 })
        ImGui.SameLine()
        ImGui.Text(row.name)
        ImGui.PopID()
    end
    style.sectionHeaderEnd()
end

---Turns the navmesh editor on or off, as the tab's button does.
---@param state boolean
function navmeshUI.setEditing(state)
    navmeshEditor.setEnabled(state)
end

---The editor, the open navmesh file and auto fill, for other modules and for checks from the console.
navmeshUI.editor = navmeshEditor
navmeshUI.document = navmeshDocument
navmeshUI.suggest = navmeshSuggest
navmeshUI.viewer = viewer
navmeshUI.builder = navmeshBuilder
navmeshUI.walk = require("modules/utils/navmesh/navmeshWalkTest")

-- A build changes the live mesh, so the viewer reads it again.
navmeshEditor.onBuilt = viewer.refresh

function navmeshUI.draw()
    drawEdit()
    drawFile()
    drawList()
    drawLegend()
end

return navmeshUI
