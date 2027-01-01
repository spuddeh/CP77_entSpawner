---The Navmesh section of the Settings tab, and the options the Navmesh tab shows.

local settings = require("modules/utils/core/settings")
local style = require("modules/ui/style")
local worldDraw = require("modules/utils/navmesh/navmeshWorldDraw")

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
    "Navmesh", "Height", "Refresh", "Outline width", "Fill opacity", "Inner edge opacity", "Label size"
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
    style.wrappedTooltip(tooltip)
end

local function slider(label, key, min, max, format, tooltip)
    ImGui.SetNextItemWidth(150 * style.viewSize)
    local value, changed = ImGui.SliderFloat(label, settings[key], min, max, format)
    if changed then
        settings[key] = math.max(min, math.min(value, max))
        settings.save()
    end
    style.wrappedTooltip(tooltip)
end

---A combo for a setting that stores the 0-based index.
local function combo(label, key, labels, tooltip)
    ImGui.SetNextItemWidth(150 * style.viewSize)
    local index, changed = ImGui.Combo(label, settings[key], labels, #labels)
    if changed then
        settings[key] = index
        settings.save()
    end
    style.wrappedTooltip(tooltip)
end

---A combo for a setting that stores one of `values`.
local function valueCombo(label, key, labels, values, tooltip)
    ImGui.SetNextItemWidth(150 * style.viewSize)
    local index, changed = ImGui.Combo(label, navmeshSettingsUI.indexOf(values, settings[key]), labels, #labels)
    if changed then
        settings[key] = values[index + 1]
        settings.save()
    end
    style.wrappedTooltip(tooltip)
end

---Whether what is drawn keeps off its outline.
function navmeshSettingsUI.drawKeepGap()
    checkbox("Keep a person's width from what is drawn", "navmeshKeepGap",
        "On: click along the walls, and the floor is pulled in so NPCs do not walk into them.\nOff: the floor is exactly what was clicked.")
end

---Whether drawn cut-outs are pushed out from their outline.
function navmeshSettingsUI.drawCutKeepGap()
    checkbox("Keep a person's width from cut-outs", "navmeshCutKeepGap",
        "On: a cut-out is pushed out by 0.3 m, so NPCs do not brush against what is in it. It also closes a narrow strip between two cut-outs, which NPCs could walk along.\nOff: NPCs can walk right up to the outline.")
end

---Whether what is made gets collision.
function navmeshSettingsUI.drawStairs()
    checkbox("Add collision", "navmeshStairCollision",
        "Also places Collision Shapes for V and NPCs to walk on: along the steps of stairs, with Stairs ticked, and under floors made with Make walkable or found by Scan on what you built.\nTurn it off for what has collision already.")
end

---What links get when they are drawn.
function navmeshSettingsUI.drawNewLinks()
    valueCombo("Type of new links", "navmeshNewLinkArea", navmeshSettingsUI.linkLabels, navmeshSettingsUI.linkAreaIds,
        "What a link stands for when it is drawn. Join is a plain connection between two pieces of navmesh.")
    checkbox("New links are two-way", "navmeshNewTwoWay", "Off: a link only runs from its first click to its second, as for a drop.")
end

---The drone Test walk sends.
function navmeshSettingsUI.drawDrone()
    ImGui.SetNextItemWidth(260 * style.viewSize)
    local record, edited = ImGui.InputTextWithHint("Drone##navmeshDroneRecord", "Character.", settings.navmeshDroneRecord, 128)
    if edited then
        settings.navmeshDroneRecord = record
        settings.save()
    end
    style.wrappedTooltip("The TweakDB record of the drone that is sent.")
end

---What the colors of the loaded navmesh stand for, by `navmeshColorBy`.
navmeshSettingsUI.colorMeanings = {
    "Each color is a kind of ground. NPCs choose their way by it: crowds keep to pavement, and crossing a road costs them more.",
    "Each color is where the navmesh comes from: the game's own, or added to it.",
    "Each color is one tile. The game keeps its navmesh in squares of 32 m.",
    "Each color is navmesh that is joined up. NPCs can get anywhere within one color, and not from one to another."
}

---What of the loaded navmesh is shown.
function navmeshSettingsUI.drawView()
    combo("Agent", "navmeshAgent", agentLabels, "Which navmesh to read: the one people walk or the one vehicles drive.")
    combo("Color by", "navmeshColorBy", colorByLabels,
        "Area: what the surface is.\nLayer: the game's tiles or added ones.\nTile: one color per tile.\nIsland: one color per joined group.")
    slider("Radius", "navmeshRadius", 5, 100, "%.0f m", "How far round the player the navmesh is drawn.")
    checkbox("Fill", "navmeshFill", "Fill each polygon as well as outlining the mesh.")
    ImGui.SameLine()
    checkbox("Inner edges", "navmeshInnerEdges", "Draw the edges between polygons, not only the mesh outline.")
    ImGui.SameLine()
    checkbox("Labels", "navmeshLabels", "Name each tile and each off-mesh connection in the world.")
    ImGui.SameLine()
    checkbox("Links", "navmeshLinks", "Draw off-mesh connections as arrows. Grey ones are switched off.")
    if worldDraw.available() then
        checkbox("Show through walls", "navmeshDrawFlat", "Off: walls and floors hide the navmesh behind them.\nOn: what is behind them shows faintly.")
    end
end

---Draws the section's rows. The caller owns the tree node round them.
function navmeshSettingsUI.draw()
    if not worldDraw.available() then
        style.styledTextWrapped("The navmesh is drawn over the picture, so it shakes a little as the camera turns.", style.mutedColor)
    end
    slider("Height", "navmeshHeight", 2, 60, "%.0f m", "How far above and below the player the navmesh is drawn.")
    slider("Refresh", "navmeshRefresh", 0.5, 10, "%.1f s", "Seconds between reads of the navmesh while the player stands still.")
    if worldDraw.available() then
        slider("Outline width", "navmeshWorldLineWidth", 0, 0.03, "%.3f m",
            "Width of the mesh outline. It is a real width, so it looks thicker up close. 0 is a hairline at any distance.")
    else
        slider("Outline width", "navmeshLineWidth", 0.5, 5, "%.1f px", "Width of the mesh outline.")
    end
    slider("Fill opacity", "navmeshFillOpacity", 0.02, 1, "%.2f", "How solid the polygon fill is.")
    slider("Inner edge opacity", "navmeshInnerOpacity", 0.05, 1, "%.2f", "How solid the edges between polygons are.")
    slider("Label size", "navmeshLabelScale", 0.2, 3, "%.1f", "Size of the labels on tiles and links.")
end

return navmeshSettingsUI
