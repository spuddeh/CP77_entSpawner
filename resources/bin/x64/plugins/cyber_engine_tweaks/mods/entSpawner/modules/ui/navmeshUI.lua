local settings = require("modules/utils/core/settings")
local style = require("modules/ui/style")
local viewer = require("modules/utils/navmesh/navmeshViewer")
local navmeshSource = require("modules/utils/navmesh/navmeshSource")
local navmeshBuilder = require("modules/utils/navmesh/navmeshBuilder")
local spawnedUI = require("modules/ui/spawnedUI")

---@class navmeshUI
local navmeshUI = {}

-- Seconds between walks of the element tree for navmesh areas and links.
local SOURCE_INTERVAL = 1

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

---@type navmeshSourceData?
local source = nil
local sourceAt = -1e9

---What the project's navmesh areas and links add up to.
local function drawProject()
    local now = os.clock()
    if not source or now - sourceAt >= SOURCE_INTERVAL then
        source = navmeshSource.collect(spawnedUI.root)
        sourceAt = now
    end

    style.sectionHeaderStart("PROJECT", "Navmesh Area and Navmesh Link elements in the Spawned tab. Add them from Spawn New > AI.")

    local walkable, cutOuts = 0, 0
    for _, entry in ipairs(source.areas) do
        if entry.cutOut then cutOuts = cutOuts + 1 else walkable = walkable + 1 end
    end

    if walkable + cutOuts + #source.links + #source.issues == 0 then
        style.mutedText("No navmesh areas or links yet.")
    else
        ImGui.Text(string.format("%d walkable, %d cut-out, %d links", walkable, cutOuts, #source.links))
        for _, issue in ipairs(source.issues) do
            style.styledTextWrapped(IconGlyphs.AlertOutline .. " " .. issue, style.warnColor)
        end
    end

    local canBuild = navmeshBuilder.available() and #source.areas > 0

    ImGui.BeginDisabled(not canBuild)
    if ImGui.Button(IconGlyphs.Hammer .. " Build") then
        navmeshUI.build()
        viewer.refresh()
    end
    ImGui.EndDisabled()
    if not navmeshBuilder.available() then
        style.tooltip("The WorldBuilderNavmesh plugin is not loaded. It needs RED4ext and game version 2.5.", ImGuiHoveredFlags.AllowWhenDisabled)
    elseif #source.areas == 0 then
        style.tooltip("Add a Navmesh Area with an outline first.", ImGuiHoveredFlags.AllowWhenDisabled)
    else
        style.tooltip("Turn the project's navmesh areas and links into navmesh, put it in the game now, and keep it for the next export.\nNPCs can use it straight away.")
    end

    ImGui.SameLine()
    ImGui.BeginDisabled(navmeshBuilder.last == nil)
    if ImGui.Button(IconGlyphs.DeleteOutline .. " Remove") then
        navmeshBuilder.clear()
        viewer.refresh()
    end
    ImGui.EndDisabled()
    style.tooltip("Take the built navmesh out of the game. The next export then carries none.", ImGuiHoveredFlags.AllowWhenDisabled)

    local last = navmeshBuilder.last
    if last then
        style.styledTextWrapped(last.summary, last.ok and style.regularColor or style.warnColor)
        for _, issue in ipairs(last.issues) do
            style.styledTextWrapped(IconGlyphs.AlertOutline .. " " .. issue, style.warnColor)
        end
    end

    style.sectionHeaderEnd()
end

---The navmesh areas and links of the project, read from the element tree now.
---@return navmeshSourceData
function navmeshUI.collectSource()
    return navmeshSource.collect(spawnedUI.root)
end

---Builds the project's navmesh now, as the tab's Build button does.
---@return navmeshBuildResult
function navmeshUI.build()
    local exportUI = require("modules/ui/exportUI")

    source = navmeshSource.collect(spawnedUI.root)
    sourceAt = os.clock()

    return navmeshBuilder.build(source, exportUI.projectName or "")
end

---Turns the viewer on or off, as the tab's checkbox does.
---@param state boolean
function navmeshUI.setViewerShown(state)
    settings.navmeshShow = state == true
    settings.save()
end

function navmeshUI.draw()
    drawProject()
    drawViewerSettings()
    drawLoadedMesh()
end

return navmeshUI
