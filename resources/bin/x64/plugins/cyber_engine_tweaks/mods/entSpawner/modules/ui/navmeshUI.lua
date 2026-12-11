local style = require("modules/ui/style")
local settings = require("modules/utils/core/settings")
local editor = require("modules/utils/editor/editor")
local viewer = require("modules/utils/navmesh/navmeshViewer")
local navmeshDocument = require("modules/utils/navmesh/navmeshDocument")
local navmeshEditor = require("modules/utils/navmesh/navmeshEditor")
local navmeshBuilder = require("modules/utils/navmesh/navmeshBuilder")
local scan = require("modules/utils/navmesh/navmeshScan")
local walkTest = require("modules/utils/navmesh/navmeshWalkTest")
local navmeshSettingsUI = require("modules/ui/navmeshSettingsUI")

---The Navmesh tab: the way into the navmesh editor, and what has been drawn. Options live in the
---Settings tab's Navmesh section.
local navmeshUI = {}

local surfaceLabels, surfaceAreaIds = navmeshSettingsUI.surfaceLabels, navmeshSettingsUI.surfaceAreaIds
local linkLabels, linkAreaIds = navmeshSettingsUI.linkLabels, navmeshSettingsUI.linkAreaIds
local indexOf = navmeshSettingsUI.indexOf

local newName = ""

local STEPS = {
    "Scan: it looks round V and suggests what to add or cut. Accept or reject each one.",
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
    style.tooltip("On: the tools appear below, the loaded navmesh is shown, and clicks in the world draw navmesh while this tab is open.\nOff: everything is back to normal. What was drawn stays.")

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

---Draws a row of toggle buttons that wraps where the window is too narrow for the next one.
---@param buttons table[] Each `{ label, id, on, tooltip }`.
---@return integer? picked The index of the button clicked.
local function toggleRow(buttons)
    local imguiStyle = ImGui.GetStyle()
    local available = ImGui.GetContentRegionAvail()
    local used, picked = 0, nil

    for index, button in ipairs(buttons) do
        local width = ImGui.CalcTextSize(button.label) + imguiStyle.FramePadding.x * 2
        if index > 1 then
            if used + imguiStyle.ItemSpacing.x + width <= available then
                ImGui.SameLine()
                used = used + imguiStyle.ItemSpacing.x
            else
                used = 0
            end
        end
        used = used + width

        local _, clicked = style.toggleButton(button.label .. "##" .. button.id, button.on)
        style.tooltip(button.tooltip)
        if clicked then picked = index end
    end

    return picked
end

local SURFACE_TOOLTIPS = {
    "Ordinary ground, indoors and out.",
    "Where cars drive. Crossing it costs people more.",
    "Where crowds walk.",
    "Steps and ramps between floors.",
    "Open ground, such as dirt and grass.",
    "For vents and crawlspaces: the player's GPS line goes through, people and drones do not.\nJoin both ends to ordinary floor. The line takes it whenever it is the shorter way.",
    "A flat layer in the air for drones to fly along."
}

local REPAINT_TOOLTIP = "On: floor already inside the outline gets this surface too, and keeps its shape.\nOff: only places with no floor are filled in."

---The surface the next floor gets. Read when the outline is finished, so it can be changed midway.
local function drawSurfaces()
    ImGui.Spacing()
    style.mutedText("Surface of new floors")

    local buttons = {}
    for index, label in ipairs(surfaceLabels) do
        buttons[index] = { label = label, id = "navmeshSurface" .. index, on = settings.navmeshNewSurface == surfaceAreaIds[index],
            tooltip = SURFACE_TOOLTIPS[index] .. "\nA floor gets this when its outline is finished." }
    end

    local picked = toggleRow(buttons)
    if picked then
        settings.navmeshNewSurface = surfaceAreaIds[picked]
        settings.save()
    end

    if settings.navmeshNewSurface == navmeshEditor.DRONES then
        ImGui.SetNextItemWidth(150 * style.viewSize)
        local height, changed = ImGui.SliderFloat("Height above the first corner##navmeshDroneHeight", settings.navmeshDroneHeight, 1.5, 30, "%.1f m")
        if changed then
            settings.navmeshDroneHeight = math.max(1.5, math.min(height, 30))
            settings.save()
        end
        style.tooltip("How far up the floor goes. Most of the game's own are 5 to 13 m above the ground.")
    else
        local repaint, toggled = ImGui.Checkbox("Change floor that is already there##navmeshNewRepaint", settings.navmeshNewRepaint)
        if toggled then
            settings.navmeshNewRepaint = repaint
            settings.save()
        end
        style.tooltip(REPAINT_TOOLTIP)
    end
end

---Moves every corner of a shape up or down.
---@param shape table
---@param metres number
local function moveShape(shape, metres)
    for _, point in ipairs(shape.points) do
        point.z = point.z + metres
    end
    navmeshDocument.touch()
end

---What the tool in use has to say about the last click.
---@param tool string
local function drawToolStatus(tool)
    local tools = navmeshEditor.tools

    if (tool == tools.door or tool == tools.ladder or tool == tools.climb or tool == tools.vault) and navmeshEditor.toolStatus ~= "" then
        style.styledTextWrapped(navmeshEditor.toolStatus, style.regularColor)
    elseif tool == tools.walk then
        local picked = toggleRow({
            { label = IconGlyphs.Walk .. " Person", id = "navmeshTestPerson", on = not settings.navmeshTestDrone,
                tooltip = "Send a person, along floors people walk." },
            { label = IconGlyphs.Quadcopter .. " Drone", id = "navmeshTestDrone", on = settings.navmeshTestDrone,
                tooltip = "Send a drone, along Drones floors. Click the ground under where it should start and go." }
        })
        if picked then
            settings.navmeshTestDrone = picked == 2
            settings.save()
            -- The first click was for the other kind of floor.
            navmeshEditor.walkStart = nil
            walkTest.cancel()
        end

        if walkTest.last then
            ImGui.BeginDisabled(walkTest.running)
            if ImGui.Button(IconGlyphs.Replay .. " Replay##navmeshReplay") then
                walkTest.replay()
            end
            ImGui.EndDisabled()
            style.tooltip("Run the last test again, between the same two points. Use it after changing the navmesh to see what the change did.", ImGuiHoveredFlags.AllowWhenDisabled)
        end
        if walkTest.status ~= "" then
            local failed = walkTest.last and not walkTest.running and walkTest.last.outcome ~= "arrived"
            style.styledTextWrapped(walkTest.status, failed and style.warnColor or style.regularColor)
        end
    end
end

-- What each kind of suggestion is called, its icon and what accepting it does.
local SUGGESTIONS = {
    floor = { name = "Missing floor", icon = "VectorPolygon", tooltip = "NPCs could walk here, but there is no navmesh. Accepting adds it." },
    cut = { name = "Blocked", icon = "ContentCut", tooltip = "Something solid stands on the navmesh here, so NPCs walk into it. Accepting cuts the navmesh out round it." },
    door = { name = "Door with no link", icon = "DoorOpen", tooltip = "NPCs cannot get through this door. Accepting adds the link the game gives its own doors." }
}

---What the scan found, and what to do with each.
local function drawScan()
    scan.hovered, scan.showReach = nil, false
    if not navmeshEditor.enabled or scan.status == "" then return end

    style.sectionHeaderStart("SCAN", "What the last scan suggests. Nothing changes until it is accepted.")
    style.styledTextWrapped(scan.status, style.regularColor)

    ImGui.SetNextItemWidth(150 * style.viewSize)
    local reach, changed = ImGui.SliderFloat("Reach##navmeshScanReach", settings.navmeshScanReach, 5, 25, "%.0f m")
    if changed then
        settings.navmeshScanReach = math.max(5, math.min(reach, 25))
        settings.save()
    end
    scan.showReach = ImGui.IsItemActive()
    style.tooltip("How far round V the next scan looks. It sees collision, and the meshes of any project loaded in World Builder whether they have collision or not.")

    ImGui.SetNextItemWidth(150 * style.viewSize)
    local height
    height, changed = ImGui.SliderFloat("Ignore things lower than##navmeshScanMinHeight", settings.navmeshScanMinHeight, 0, 1.2, "%.2f m")
    if changed then
        settings.navmeshScanMinHeight = math.max(0, math.min(height, 1.2))
        settings.save()
    end
    style.tooltip("How tall something has to be to count as blocking the navmesh. NPCs step over or onto what is lower.\nThe game's own navmesh goes over things up to about 0.45 m. Lower this to have NPCs walk round those too.")

    ImGui.BeginDisabled(scan.running)
    if ImGui.Button(IconGlyphs.Refresh .. " Scan again##navmeshScanAgain") then navmeshEditor.setTool(navmeshEditor.tools.scan) end
    ImGui.EndDisabled()
    style.tooltip("Look again from where V stands now.", ImGuiHoveredFlags.AllowWhenDisabled)
    ImGui.SameLine()
    ImGui.BeginDisabled(not scan.canUndo())
    if ImGui.Button(IconGlyphs.Undo .. " Undo##navmeshScanUndo") then scan.undo() end
    ImGui.EndDisabled()
    style.tooltip("Take back the last accept or reject.", ImGuiHoveredFlags.AllowWhenDisabled)
    ImGui.SameLine()
    if ImGui.Button(IconGlyphs.Close .. " Close##navmeshScanClose") then scan.cancel() end
    style.tooltip("Put the list away without accepting or rejecting what is left. The next scan finds it again.")

    if #navmeshDocument.rejected > 0 then
        if ImGui.Button(string.format("%s Suggest %d rejected again##navmeshScanRejected", IconGlyphs.Restore, #navmeshDocument.rejected)) then
            scan.forgetRejected()
        end
        style.tooltip("Forget what was rejected in this navmesh file.")
    end

    local count = #scan.suggestions
    if count == 0 then
        style.sectionHeaderEnd()
        return
    end

    local rows = math.min(count, 8)
    local accepted, rejected
    if ImGui.BeginChild("##navmeshScanList", 0, rows * ImGui.GetFrameHeightWithSpacing() + ImGui.GetStyle().WindowPadding.y * 2, true) then
        for index, item in ipairs(scan.suggestions) do
            local about = SUGGESTIONS[item.kind]
            ImGui.PushID(index)
            if ImGui.Button(IconGlyphs.Check .. "##accept") then accepted = index end
            style.tooltip("Accept.")
            if ImGui.IsItemHovered() then scan.hovered = index end
            ImGui.SameLine()
            if ImGui.Button(IconGlyphs.Close .. "##reject") then rejected = index end
            style.tooltip("Reject. It is not suggested again.")
            if ImGui.IsItemHovered() then scan.hovered = index end
            ImGui.SameLine()
            ImGui.AlignTextToFramePadding()
            local size = item.area > 0 and string.format(", %.1f m2", item.area) or ""
            local was = scan.selected == index
            if ImGui.Selectable(string.format("%d  %s %s%s, %.0f m away", index, IconGlyphs[about.icon], about.name, size, item.distance), was) ~= was then
                scan.selected = index
                navmeshEditor.selected = nil
            end
            if ImGui.IsItemHovered() then scan.hovered = index end
            style.tooltip(about.tooltip)
            ImGui.PopID()
        end
    end
    ImGui.EndChild()

    if accepted then scan.accept(accepted) elseif rejected then scan.reject(rejected) end

    if ImGui.Button(IconGlyphs.CheckAll .. " Accept all##navmeshScan") then scan.acceptAll() end
    style.tooltip("Accept everything on the list.")
    ImGui.SameLine()
    if ImGui.Button(IconGlyphs.CloseBoxMultipleOutline .. " Reject all##navmeshScan") then scan.rejectAll() end
    style.tooltip("Reject everything on the list.")
    style.sectionHeaderEnd()
end

---The tools, and what is shown while drawing.
local function drawTools()
    if not navmeshEditor.enabled then return end

    style.sectionHeaderStart("TOOLS", "Pick a tool, then click in the world.")

    local buttons, hint = {}, ""
    for index, tool in ipairs(navmeshEditor.toolList) do
        local on = navmeshEditor.tool == tool.id
        buttons[index] = { label = IconGlyphs[tool.icon] .. " " .. tool.label, id = "navmeshTool" .. tool.id, on = on, tooltip = tool.hint }
        if on then hint = tool.hint end
    end
    local picked = toggleRow(buttons)
    if picked then
        navmeshEditor.setTool(navmeshEditor.toolList[picked].id)
    end

    if navmeshEditor.tool == navmeshEditor.tools.floor then
        drawSurfaces()
    end

    style.styledTextWrapped(hint, style.mutedColor)
    drawToolStatus(navmeshEditor.tool)

    ImGui.Spacing()
    local view = toggleRow({
        { label = IconGlyphs.CameraControl .. " Free camera", id = "navmeshCamera", on = editor.active,
            tooltip = "On: fly round with World Builder's editor camera.\nOff: draw from first person, where V stands." },
        { label = IconGlyphs.EyeOutline .. " Show navmesh", id = "navmeshShow", on = navmeshEditor.showLoaded,
            tooltip = "Draw the navmesh the game has loaded round you, so the gaps are easy to see. What you drew is always drawn." }
    })
    style.sectionHeaderEnd()

    if view == 1 then
        editor.toggle(not editor.active)
    elseif view == 2 then
        navmeshEditor.showLoaded = not navmeshEditor.showLoaded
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

        if shape.kind ~= "cut" and shape.surface == navmeshEditor.DRONES then
            if ImGui.Button(IconGlyphs.ArrowUp .. " Up##navmeshSelected") then moveShape(shape, 0.5) end
            style.tooltip("Move this floor up half a metre.")
            ImGui.SameLine()
            if ImGui.Button(IconGlyphs.ArrowDown .. " Down##navmeshSelected") then moveShape(shape, -0.5) end
            style.tooltip("Move this floor down half a metre. Below 1 m over the game's own navmesh there is nothing to add.")
        end

        if shape.kind ~= "cut" and shape.surface ~= navmeshEditor.DRONES then
            local repaint, changed = ImGui.Checkbox("Change floor that is already there##navmeshSelected", shape.repaint == true)
            if changed then
                shape.repaint = repaint
                navmeshDocument.touch()
            end
            style.tooltip(REPAINT_TOOLTIP)
        end

        local shrink, toggled = ImGui.Checkbox("Keep a person's width from the outline##navmeshSelected", shape.shrink == true)
        if toggled then
            shape.shrink = shrink
            navmeshDocument.touch()
        end
        style.tooltip("On: a floor is pulled in, and a cut-out pushed out, by the width of a person.\nOff: NPCs can walk right up to the outline. A floor the scan suggested has that width already, so it comes with this off.")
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

---The editor, the open navmesh file and the scan, for other modules and for checks from the console.
navmeshUI.editor = navmeshEditor
navmeshUI.document = navmeshDocument
navmeshUI.scan = scan
navmeshUI.viewer = viewer
navmeshUI.builder = navmeshBuilder
navmeshUI.walk = walkTest
navmeshUI.jumps = require("modules/utils/navmesh/navmeshJumps")

-- A build changes the live mesh, so the viewer reads it again.
navmeshEditor.onBuilt = viewer.refresh

function navmeshUI.draw()
    navmeshEditor.tabShown()
    drawEdit()
    drawTools()
    drawScan()
    drawFile()
    drawList()
    drawLegend()
end

return navmeshUI
