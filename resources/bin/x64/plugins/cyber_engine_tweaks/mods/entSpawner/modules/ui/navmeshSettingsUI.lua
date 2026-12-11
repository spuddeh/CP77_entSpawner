---The Navmesh section of the Settings tab.

local settings = require("modules/utils/core/settings")
local style = require("modules/ui/style")

local navmeshSettingsUI = {}

---Surfaces a floor can be, with the navmesh area id each is written as.
navmeshSettingsUI.surfaceLabels = { "Regular", "Road", "Pavement", "Stairs", "Terrain", "Crouchable", "Drones" }
navmeshSettingsUI.surfaceAreaIds = { 3, 4, 5, 15, 1, 2, 16 }

---Surfaces a new floor can be told to get: 0 is whatever is round it.
navmeshSettingsUI.newSurfaceLabels, navmeshSettingsUI.newSurfaceAreaIds = { "Match" }, { 0 }
for index, label in ipairs(navmeshSettingsUI.surfaceLabels) do
    navmeshSettingsUI.newSurfaceLabels[index + 1] = label
    navmeshSettingsUI.newSurfaceAreaIds[index + 1] = navmeshSettingsUI.surfaceAreaIds[index]
end

---What a link can be, with the navmesh area id each is written as.
navmeshSettingsUI.linkLabels = { "Join", "Door", "Ladder", "Jump", "Elevator" }
navmeshSettingsUI.linkAreaIds = { 3, 10, 11, 12, 14 }

local agentLabels = { "People", "Vehicles" }
local colorByLabels = { "Area", "Layer", "Tile", "Island" }

---What the Settings tab's search matches this section on.
navmeshSettingsUI.searchText = table.concat({
    "Navmesh",
    "Drawing", "New floors are", "Keep a person's width from what is drawn", "New links are", "New links are two-way", "Drone for tests",
    table.concat(navmeshSettingsUI.surfaceLabels, " "), table.concat(navmeshSettingsUI.linkLabels, " "),
    "Loaded navmesh view", "Show loaded navmesh", "Draw flat on the screen", "Agent", "Color by", "Radius", "Height", "Refresh",
    "Fill", "Inner edges", "Labels", "Links", "Outline width in the world", "Outline width when flat", "Fill opacity", "Inner edge opacity", "Label size"
}, " ")

---@param list integer[]
---@param value integer
---@return integer index 0-based
function navmeshSettingsUI.indexOf(list, value)
    for index, entry in ipairs(list) do
        if entry == value then return index - 1 end
    end

    return 0
end

local function checkbox(label, key, tooltip)
    local value, changed = ImGui.Checkbox(label, settings[key])
    if changed then
        settings[key] = value
        settings.save()
    end
    style.tooltip(tooltip)
end

local function slider(label, key, min, max, format, tooltip)
    ImGui.SetNextItemWidth(150 * style.viewSize)
    local value, changed = ImGui.SliderFloat(label, settings[key], min, max, format)
    if changed then
        settings[key] = math.max(min, math.min(value, max))
        settings.save()
    end
    style.tooltip(tooltip)
end

---A combo for a setting that stores the 0-based index.
local function combo(label, key, labels, tooltip)
    ImGui.SetNextItemWidth(150 * style.viewSize)
    local index, changed = ImGui.Combo(label, settings[key], labels, #labels)
    if changed then
        settings[key] = index
        settings.save()
    end
    style.tooltip(tooltip)
end

---A combo for a setting that stores one of `values`.
local function valueCombo(label, key, labels, values, tooltip)
    ImGui.SetNextItemWidth(150 * style.viewSize)
    local index, changed = ImGui.Combo(label, navmeshSettingsUI.indexOf(values, settings[key]), labels, #labels)
    if changed then
        settings[key] = values[index + 1]
        settings.save()
    end
    style.tooltip(tooltip)
end

---Draws the section's rows. The caller owns the tree node round them.
function navmeshSettingsUI.draw()
    style.sectionHeaderStart("Drawing")
    valueCombo("New floors are", "navmeshFloorSurface", navmeshSettingsUI.newSurfaceLabels, navmeshSettingsUI.newSurfaceAreaIds,
        "The surface a floor gets when it is drawn. Match takes it from the navmesh round the floor. NPCs choose their way by it: crowds keep to pavement, and roads cost more to cross.\nChange a drawn floor by selecting it in the Navmesh tab.")
    checkbox("Keep a person's width from what is drawn", "navmeshNewShrink",
        "On: click along the walls, and the floor is pulled in so NPCs do not walk into them.\nOff: the floor is exactly what was clicked.")
    valueCombo("New links are", "navmeshNewLinkArea", navmeshSettingsUI.linkLabels, navmeshSettingsUI.linkAreaIds,
        "What a link stands for when it is drawn. Join is a plain connection between two pieces of navmesh.")
    ImGui.SetNextItemWidth(260 * style.viewSize)
    local record, edited = ImGui.InputTextWithHint("Drone for tests", "Character.", settings.navmeshDroneRecord, 128)
    if edited then
        settings.navmeshDroneRecord = record
        settings.save()
    end
    style.tooltip("The TweakDB record of the drone Test walk sends.")
    checkbox("New links are two-way", "navmeshNewTwoWay", "Off: a link only runs from its first click to its second, as for a drop.")
    style.sectionHeaderEnd()

    ImGui.Dummy(0, 8 * style.viewSize)
    style.sectionHeaderStart("Loaded navmesh view")
    checkbox("Show loaded navmesh", "navmeshShow", "Draw the navmesh the game has loaded round the player. The navmesh editor shows it while it is on, whatever this says.")
    checkbox("Draw flat on the screen", "navmeshDrawFlat",
        "Off: where it can be, the navmesh is drawn in the world by the game, so walls hide it.\nOn: it is always drawn flat over the picture, through walls.")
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
    slider("Outline width in the world", "navmeshWorldLineWidth", 0, 0.03, "%.3f m",
        "Width of the mesh outline when it is drawn in the world. It is a real width, so it looks thicker up close. 0 is a hairline at any distance.")
    slider("Outline width when flat", "navmeshLineWidth", 0.5, 5, "%.1f px", "Width of the mesh outline when it is drawn flat on the screen.")
    slider("Fill opacity", "navmeshFillOpacity", 0.02, 1, "%.2f", "How solid the polygon fill is.")
    slider("Inner edge opacity", "navmeshInnerOpacity", 0.05, 1, "%.2f", "How solid the edges between polygons are.")
    slider("Label size", "navmeshLabelScale", 0.2, 3, "%.1f", "Size of the labels on tiles and links.")
    style.sectionHeaderEnd()
end

return navmeshSettingsUI
