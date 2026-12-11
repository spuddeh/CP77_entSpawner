local style = require("modules/ui/style")
local settings = require("modules/utils/core/settings")
local editor = require("modules/utils/editor/editor")
local viewer = require("modules/utils/navmesh/navmeshViewer")
local navmeshDocument = require("modules/utils/navmesh/navmeshDocument")
local navmeshEditor = require("modules/utils/navmesh/navmeshEditor")
local navmeshBuilder = require("modules/utils/navmesh/navmeshBuilder")
local scan = require("modules/utils/navmesh/navmeshScan")
local objects = require("modules/utils/navmesh/navmeshObjects")
local walkTest = require("modules/utils/navmesh/navmeshWalkTest")
local navmeshSettingsUI = require("modules/ui/navmeshSettingsUI")
local navmeshPropertiesUI = require("modules/ui/navmeshPropertiesUI")
local history = require("modules/utils/project/history")
local input = require("modules/utils/core/input")
local utils = require("modules/utils/core/utils")

---The Navmesh tab: the navmesh tools, the scan, and the Spawned tab's list with only navmesh in it.
---Options live in the Settings tab's Navmesh section.
local navmeshUI = {}

local surfaceLabels, surfaceAreaIds = navmeshSettingsUI.newSurfaceLabels, navmeshSettingsUI.newSurfaceAreaIds

-- What is searched for in the list.
local filter = ""

-- What the info button lists: a heading, then what does what.
local SHORTCUTS = {
    { "GENERAL",
        { "Undo", "CTRL + Z", "Undo" },
        { "Redo", "CTRL + Y", "Redo" },
        { "Save all", "CTRL + S", "ContentSaveAllOutline" },
        { "Select all", "CTRL + A" },
        { "Unselect all", "ESC" } },
    { "LIST",
        { "Open context menu", "RMB" },
        { "Multiselect", "Hold CTRL" },
        { "Range select", "Hold SHIFT" },
        { "Edit", "Pencil button", "Pencil" },
        { "Rename", "Double click", "FormTextbox" },
        { "Move into or out of a group", "LMB Drag" },
        { "Move selected to new group", "CTRL + G", "FolderMultiplePlusOutline" },
        { "Set / unset target group", "CTRL + N", "PlusBoxOutline" },
        { "Merge selected into one", "CTRL + M", "VectorUnion" },
        { "Duplicate selected", "CTRL + D", "ContentDuplicate" },
        { "Toggle selected visibility", "H", "EyeOutline" },
        { "Delete selected", "DEL", "DeleteOutline" } },
    { "DRAWING",
        { "Add a corner", "LMB" },
        { "Draw a rectangle", "LMB Drag", "VectorSquare" },
        { "Finish", "ENTER / LMB on the first corner" },
        { "Remove the last corner", "RMB / BACKSPACE" },
        { "Start over", "ESC" },
        { "Snap to corners and edges", "Hold CTRL", "Magnet" } },
    { "EDITING",
        { "Move a corner, or all of it by its middle", "LMB Drag" },
        { "Pull a new corner out of a side", "LMB Drag" },
        { "Remove a corner", "RMB" },
        { "Snap a corner to others and to edges", "Hold CTRL", "Magnet" },
        { "Rotate", "R", "RotateRight" },
        { "Rotate in steps of 15 degrees", "R -> Hold CTRL" },
        { "Scale", "S", "Resize" },
        { "Raise or lower a Drones floor", "Hold SHIFT + LMB Drag" },
        { "Take back the last change", "CTRL + Z" },
        { "Keep the changes", "ENTER", "CheckBold" },
        { "Undo them all", "ESC", "CloseThick" } },
    { "SCAN",
        { "Pick a suggestion", "LMB on its number" },
        { "Accept it", "ENTER", "Check" },
        { "Reject it", "DEL", "Close" } }
}
-- The headings after this one go in the second column.
local FIRST_COLUMN = 2

---The controls, while the mouse is on the info button.
local function drawShortcuts()
    style.mutedText(IconGlyphs.InformationOutline)
    if not ImGui.IsItemHovered() then return end

    local screenWidth, screenHeight = GetDisplayResolution()
    ImGui.SetNextWindowPos(screenWidth * 0.5, screenHeight * 0.5, ImGuiCond.Always, 0.5, 0.5)
    if ImGui.Begin("##wb-navmesh-shortcuts-wui", ImGuiWindowFlags.NoResize + ImGuiWindowFlags.NoMove + ImGuiWindowFlags.NoTitleBar + ImGuiWindowFlags.AlwaysAutoResize) then
        if ImGui.BeginTable("##navmeshShortcutsTable", 2, ImGuiTableFlags.SizingStretchSame) then
            for index, section in ipairs(SHORTCUTS) do
                if index == 1 or index == FIRST_COLUMN + 1 then
                    ImGui.TableNextColumn()
                else
                    ImGui.Dummy(0, 8 * style.viewSize)
                end
                style.mutedText(section[1])
                ImGui.Separator()
                ImGui.Spacing()
                for row = 2, #section do
                    local entry = section[row]
                    local label = entry[3] and style.resolveActionLabelNoIconOnly(IconGlyphs[entry[3]], entry[1], "navmeshShortcut" .. index .. "_" .. row) or entry[1]
                    ImGui.MenuItem(label, entry[2])
                end
            end
            ImGui.EndTable()
        end
    end
    ImGui.End()
end

---What World Builder's other tabs have at their top.
local function drawTop()
    local editing = navmeshEditor.editing ~= nil
    local spawnedUI = editor.spawnedUI

    ImGui.BeginDisabled(editing)
    spawnedUI.spawner.baseUI.spawnUI.drawTargetGroupSelector()
    ImGui.EndDisabled()

    style.pushButtonNoBG(true)
    ImGui.BeginDisabled(editing or next(spawnedUI.root.childs) == nil)
    if ImGui.Button(IconGlyphs.ContentSaveAllOutline .. "##navmeshSave") then spawnedUI.saveAllRootGroups() end
    ImGui.EndDisabled()
    style.tooltip("Save all root groups")
    style.pushButtonNoBG(false)
    ImGui.SameLine()

    local nextState, toggled = style.toggleButton(IconGlyphs.Rotate3d, editor.active)
    if toggled then editor.toggle(nextState) end
    style.tooltip("Toggle 3D-Editor mode")
    ImGui.SameLine()
    nextState, toggled = style.toggleButton(IconGlyphs.EyeOutline, navmeshEditor.showLoaded)
    if toggled then navmeshEditor.showLoaded = nextState end
    style.tooltip("Show the navmesh the game has loaded round you. What you drew is always shown.")

    style.pushButtonNoBG(true)
    ImGui.SameLine()
    ImGui.BeginDisabled(editing)
    if ImGui.Button(IconGlyphs.Undo) then history.requestUndo() end
    style.tooltip(tostring(history.index) .. " actions left\nCTRL-Z")
    ImGui.SameLine()
    if ImGui.Button(IconGlyphs.Redo) then history.requestRedo() end
    style.tooltip(tostring(#history.actions - history.index) .. " actions left\nCTRL-Y")
    ImGui.EndDisabled()
    style.pushButtonNoBG(false)
    ImGui.SameLine()
    drawShortcuts()

    if not navmeshBuilder.available() then
        style.styledTextWrapped("The WorldBuilderNavmesh plugin is not loaded, so what is drawn is saved but not built. It needs RED4ext and game version 2.5.", style.warnColor)
    end
    if navmeshBuilder.exportInstalled then
        style.styledTextWrapped("The navmesh here already has a World Builder export in it, from an installed mod. Turn that mod off while you work on it, or its changes are built on again.", style.warnColor)
    end
    if viewer.status ~= "" then
        style.styledTextWrapped(viewer.status, style.warnColor)
    end
end

---Draws a row of toggle buttons that wraps---Draws a row of toggle buttons that wraps where the window is too narrow for the next one.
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
    "Whatever most of the navmesh round the floor is.",
    "Ordinary ground, indoors and out.",
    "Where cars drive. Crossing it costs people more.",
    "Where crowds walk.",
    "Steps and ramps between floors.",
    "Open ground, such as dirt and grass.",
    "For vents and crawlspaces: the player's GPS line goes through, people and drones do not.\nJoin both ends to ordinary floor. The line takes it whenever it is the shorter way.",
    "A flat layer in the air for drones to fly along."
}

---The surface the next floor gets. Read when the outline is finished, so it can be changed midway.
local function drawSurfaces()
    ImGui.Spacing()
    style.mutedText("Surface of new floors")

    local buttons = {}
    for index, label in ipairs(surfaceLabels) do
        buttons[index] = { label = label, id = "navmeshSurface" .. index, on = settings.navmeshFloorSurface == surfaceAreaIds[index],
            tooltip = SURFACE_TOOLTIPS[index] .. "\nA floor gets this when its outline is finished." }
    end

    local picked = toggleRow(buttons)
    if picked then
        settings.navmeshFloorSurface = surfaceAreaIds[picked]
        settings.save()
    end

    if settings.navmeshFloorSurface == navmeshEditor.DRONES then
        ImGui.SetNextItemWidth(150 * style.viewSize)
        local height, changed = ImGui.SliderFloat("Height above the first corner##navmeshDroneHeight", settings.navmeshDroneHeight, 0, 30, "%.1f m")
        if changed then
            settings.navmeshDroneHeight = math.max(0, math.min(height, 30))
            settings.save()
        end
        style.tooltip("How far up the floor goes. Most of the game's own are 5 to 13 m above the ground.")
    else
        local repaint, toggled = ImGui.Checkbox("Change floor that is already there##navmeshNewRepaint", settings.navmeshNewRepaint)
        if toggled then
            settings.navmeshNewRepaint = repaint
            settings.save()
        end
        style.tooltip(navmeshPropertiesUI.REPAINT_TOOLTIP)
    end
end

---What the tool in use has to say about the last click.
---@param tool string
local function drawToolStatus(tool)
    local tools = navmeshEditor.tools

    if (tool == tools.door or tool == tools.ladder or tool == tools.climb or tool == tools.vault or tool == tools.split) and navmeshEditor.toolStatus ~= "" then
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
    floor = { name = "Missing floor", icon = "VectorPolygon", tooltip = "NPCs could walk here, but there is no navmesh. Accepting adds it, with the surface in brackets." },
    cut = { name = "Blocked", icon = "ContentCut", tooltip = "Something solid stands on the navmesh here, so NPCs walk into it. Accepting cuts the navmesh out round it." },
    door = { name = "Door with no link", icon = "DoorOpen", tooltip = "NPCs cannot get through this door. Accepting adds the link the game gives its own doors." }
}

---The scan: where it will look, then what it found and what to do with each.
local function drawScan()
    scan.hovered = nil
    if navmeshEditor.tool ~= navmeshEditor.tools.scan then return end

    ImGui.BeginDisabled(scan.placed)
    ImGui.SetNextItemWidth(150 * style.viewSize)
    local reach, changed = ImGui.SliderFloat("Reach##navmeshScanReach", settings.navmeshScanReach, 5, 25, "%.0f m")
    if changed then
        settings.navmeshScanReach = math.max(5, math.min(reach, 25))
        settings.save()
    end
    style.tooltip("How far round V the scan looks. It sees collision, and the meshes of any project loaded in World Builder whether they have collision or not.")

    ImGui.SetNextItemWidth(150 * style.viewSize)
    local height
    height, changed = ImGui.SliderFloat("Ignore things lower than##navmeshScanMinHeight", settings.navmeshScanMinHeight, 0, 1.2, "%.2f m")
    if changed then
        settings.navmeshScanMinHeight = math.max(0, math.min(height, 1.2))
        settings.save()
    end
    style.tooltip("How tall something has to be to count as blocking the navmesh. NPCs step over or onto what is lower.\nThe game's own navmesh goes over things up to about 0.45 m. Lower this to have NPCs walk round those too.")
    ImGui.EndDisabled()

    if not scan.placed then
        if style.successButton(IconGlyphs.Radar .. " Start scan##navmeshScan") then scan.start() end
        style.tooltip("Scan inside the ring. It stays where it is until Re-scan.")
    elseif scan.running then
        ImGui.BeginDisabled(true)
        ImGui.Button(IconGlyphs.Radar .. " Scanning...##navmeshScan")
        ImGui.EndDisabled()
    else
        if ImGui.Button(IconGlyphs.Refresh .. " Re-scan##navmeshScan") then scan.cancel() end
        style.tooltip("Drop what is left on the list and bring the ring back to V.")
        ImGui.SameLine()
        style.mutedText(scan.status)
    end

    if #navmeshDocument.rejected > 0 and not scan.placed then
        if ImGui.Button(string.format("%s Forget %d rejected##navmeshScanRejected", IconGlyphs.Restore, #navmeshDocument.rejected)) then
            scan.forgetRejected()
        end
        style.tooltip("Scans leave out what was rejected. This has them suggest it again.")
    end

    local count = #scan.suggestions
    if count == 0 then return end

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
            if item.floors then size = " (" .. navmeshEditor.surfaceName(item.floors[#item.floors].surface) .. ")" .. size end
            local was = scan.selected == index
            if ImGui.Selectable(string.format("%d  %s %s%s, %.0f m away", index, IconGlyphs[about.icon], about.name, size, item.distance), was) ~= was then
                scan.selected = index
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
end

---The tools, and what the one in use needs.
local function drawTools()
    style.sectionHeaderStart("TOOLS", "Pick a tool, then click in the world. Click it again to put it down.")

    ImGui.BeginDisabled(navmeshEditor.editing ~= nil)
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
    ImGui.EndDisabled()

    if hint ~= "" then style.styledTextWrapped(hint, style.mutedColor) end
    if navmeshEditor.tool == navmeshEditor.tools.floor then
        drawSurfaces()
    end
    if navmeshEditor.tool == navmeshEditor.tools.floor or navmeshEditor.tool == navmeshEditor.tools.cut then
        local count = objects.count()
        local kind = navmeshEditor.tool == navmeshEditor.tools.floor and "floor" or "cut"
        ImGui.BeginDisabled(count == 0 or objects.busy() or scan.running)
        if ImGui.Button(string.format("%s From selection (%d)##navmeshObjects", IconGlyphs.CubeOutline, count)) then objects.make(kind) end
        ImGui.EndDisabled()
        style.tooltip((kind == "floor" and "Make a floor on top of each thing selected in the Spawned tab."
            or "Make a cut-out round each thing selected in the Spawned tab, with a person's width to spare.")
            .. "\nThe markers of a selected area outline are used as its corners.", ImGuiHoveredFlags.AllowWhenDisabled)
    end
    drawToolStatus(navmeshEditor.tool)
    drawScan()
    style.sectionHeaderEnd()
end

---What the last build could not do.
local function drawIssues()
    local last = navmeshBuilder.last
    if not last or (last.ok and #last.issues == 0) then return end

    style.styledTextWrapped(last.summary, last.ok and style.mutedColor or style.warnColor)
    for _, issue in ipairs(last.issues) do
        style.styledTextWrapped(IconGlyphs.AlertOutline .. " " .. issue, style.warnColor)
    end
end

---What the colors of the loaded navmesh stand for, in one wrapping row.
local function drawLegend()
    if not navmeshEditor.showLoaded or #viewer.legend == 0 then return end

    local available, used = ImGui.GetContentRegionAvail(), 0
    local spacing = ImGui.GetStyle().ItemSpacing.x
    for index, row in ipairs(viewer.legend) do
        local width = ImGui.GetFrameHeight() + spacing * 2 + ImGui.CalcTextSize(row.name)
        if index > 1 and used + width <= available then ImGui.SameLine() else used = 0 end
        used = used + width
        ImGui.PushID(index)
        ImGui.ColorButton("##navmeshLegend", { row.rgb[1] / 255, row.rgb[2] / 255, row.rgb[3] / 255, 1 })
        ImGui.SameLine()
        style.mutedText(row.name)
        ImGui.PopID()
    end
end

---Turns the navmesh editor on or off, as opening and leaving the tab does.
---@param state boolean
function navmeshUI.setEditing(state)
    navmeshEditor.setEnabled(state)
end

---The editor, the navmesh and the scan, for other modules and for checks from the console.
navmeshUI.editor = navmeshEditor
navmeshUI.document = navmeshDocument
navmeshUI.scan = scan
navmeshUI.viewer = viewer
navmeshUI.builder = navmeshBuilder
navmeshUI.walk = walkTest
navmeshUI.history = history
navmeshUI.objects = objects
navmeshUI.jumps = require("modules/utils/navmesh/navmeshJumps")

-- A build changes the live mesh, so the viewer reads it again.
navmeshEditor.onBuilt = viewer.refresh

-- The rows of the list, and what they were made from.
local rows, rowsKey = {}, nil

---The rows of the Spawned tab that have to do with navmesh: every root group, so that navmesh can be
---dragged into it, the groups inside that hold navmesh, and the navmesh.
---@return { path: string, ref: element, depth: integer }[]
local function getRows()
    local spawnedUI = editor.spawnedUI
    local now = spawnedUI.cacheEpoch .. "|" .. filter
    if now == rowsKey then return rows end
    rows, rowsKey = {}, now

    local holds = {}
    for _, entry in ipairs(spawnedUI.paths) do
        if entry.ref.isNavmesh then
            local above = entry.ref.parent
            while above and not holds[above.id] do
                holds[above.id] = true
                above = above.parent
            end
            if filter ~= "" and utils.matchSearch(entry.ref.name .. " " .. entry.ref:kind(), filter) then
                rows[#rows + 1] = { path = entry.path, ref = entry.ref, depth = 0 }
            end
        end
    end
    if filter ~= "" then return rows end

    local function add(parent, depth)
        for _, child in ipairs(parent.childs) do
            local isGroup = child.expandable and utils.isA(child, "positionableGroup")
            if child.isNavmesh or (isGroup and (depth == 0 or holds[child.id])) then
                rows[#rows + 1] = { path = child:getPath(), ref = child, depth = depth }
                if isGroup and child.headerOpen then add(child, depth + 1) end
            end
        end
    end
    add(spawnedUI.root, 0)
    return rows
end

-- The least height of the list and the properties under it, before scaling, and the list's share.
local LEAST_HEIGHT, LIST_SHARE = 320, 0.6

---The list, and what can be set on what is selected.
local function drawList()
    local spawnedUI = editor.spawnedUI

    if style.drawSearchClearButton("##navmeshFilterClear", filter ~= "", "Search for element") then
        filter = ""
        style.clearSearchInput("##navmeshFilter", true)
    end
    ImGui.PushItemWidth(200 * style.viewSize)
    filter = style.searchInputTextWithHint("##navmeshFilter", "Search for element...", filter, 100)
    ImGui.PopItemWidth()

    if navmeshEditor.editing then
        style.styledTextWrapped("Drag a corner to move it, a side to pull a new corner out of it, or the middle to move it all. Right click a corner to remove it. Hold CTRL to snap a corner to others and to edges. CTRL-Z takes back the last change. The tick or ENTER keeps them all, the cross or ESC undoes them.", style.regularColor)
    end

    local selected = navmeshEditor.selectedItems()
    if not navmeshEditor.editing and navmeshEditor.canMerge(selected) then
        if ImGui.Button(IconGlyphs.VectorUnion .. " Merge into one##navmeshMerge") then navmeshEditor.merge(selected) end
        style.tooltip("Make one of everything selected. They have to overlap or share a side.\nCTRL-M")
    end

    local _, space = ImGui.GetContentRegionAvail()
    local height = math.max(space, LEAST_HEIGHT * style.viewSize)
    if ImGui.BeginChild("##navmeshListArea", 0, height, false, ImGuiWindowFlags.NoMove) then
        -- A range is picked from the rows that are shown.
        spawnedUI.rangeEntries = getRows()
        spawnedUI.drawHierarchy({ entries = spawnedUI.rangeEntries, childId = "##navmeshHierarchy", tableId = "##navmeshHierarchyTable", childHeight = height * LIST_SHARE })
        spawnedUI.rangeEntries = nil
        spawnedUI.drawProperties()
    end
    ImGui.EndChild()
end

function navmeshUI.draw()
    local spawnedUI = editor.spawnedUI
    navmeshEditor.tabShown()
    -- The list is the Spawned tab's, so its keys work here too.
    input.updateContext("spawned")
    spawnedUI.updateModifierState()
    spawnedUI.ensureCache()

    drawTop()
    ImGui.Separator()
    ImGui.Spacing()
    drawTools()
    drawIssues()
    drawLegend()
    ImGui.Separator()
    ImGui.Spacing()
    spawnedUI.ensureCache()
    spawnedUI.drawDragWindow()
    drawList()
end

return navmeshUI
