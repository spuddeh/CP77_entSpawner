local style = require("modules/ui/style")
local settings = require("modules/utils/core/settings")
local editor = require("modules/utils/editor/editor")
local viewer = require("modules/utils/navmesh/navmeshViewer")
local navmeshDocument = require("modules/utils/navmesh/navmeshDocument")
local navmeshEditor = require("modules/utils/navmesh/navmeshEditor")
local navmeshBuilder = require("modules/utils/navmesh/navmeshBuilder")
local scan = require("modules/utils/navmesh/navmeshScan")
local objects = require("modules/utils/navmesh/navmeshObjects")
local check = require("modules/utils/navmesh/navmeshCheck")
local locate = require("modules/utils/navmesh/navmeshLocate")
local navmeshElement = require("modules/classes/editor/navmeshElement")
local colors = require("modules/utils/navmesh/navmeshColors")
local walkTest = require("modules/utils/navmesh/navmeshWalkTest")
local navmeshSettingsUI = require("modules/ui/navmeshSettingsUI")
local navmeshGuideUI = require("modules/ui/navmeshGuideUI")
local navmeshData = require("modules/utils/navmesh/navmeshData")
local history = require("modules/utils/project/history")
local input = require("modules/utils/core/input")
local navmeshLog = require("modules/utils/navmesh/navmeshLog")

-- Gives the editor its names for surfaces.
require("modules/ui/navmeshPropertiesUI")

---The Navmesh tab of Spawn New: the navmesh tools and the scan. What they make is in the Spawned tab,
---and how navmesh looks is set in the Settings tab's Navmesh section.
local navmeshUI = {}

local surfaceLabels, surfaceAreaIds = navmeshSettingsUI.newSurfaceLabels, navmeshSettingsUI.newSurfaceAreaIds

-- What the info button lists: a heading, then what does what.
local SHORTCUTS = {
    { "GENERAL",
        { "Undo", "CTRL + Z", "Undo" },
        { "Redo", "CTRL + Y", "Redo" },
        { "Save all", "CTRL + S", "ContentSaveAllOutline" },
        { "Select all", "CTRL + A" },
        { "Unselect all", "ESC" } },
    { "DRAWING",
        { "Add a corner", "LMB" },
        { "Draw a rectangle", "LMB Drag", "VectorSquare" },
        { "Finish", "ENTER / LMB on the first corner" },
        { "Remove the last corner", "RMB / BACKSPACE" },
        { "Start over", "ESC" },
        { "Snap to corners and edges", "Hold CTRL", "Magnet" },
        { "Place a ladder by hand", "Hold ALT + LMB" } },
    { "EDITING",
        { "Move a corner, a side, or all of it by its middle", "LMB Drag" },
        { "Add a corner on a side", "ALT + LMB" },
        { "Remove a corner", "ALT + LMB" },
        { "Snap a corner to others and to edges", "Hold CTRL", "Magnet" },
        { "Rotate", "R", "RotateRight" },
        { "Rotate in steps of 15 degrees", "R -> Hold CTRL" },
        { "Scale", "S", "Resize" },
        { "Raise or lower a corner, a side, or all of it", "Hold SHIFT or Z + LMB Drag", "ArrowUpDown" },
        { "Keep a drag to one axis", "Hold X or Y + LMB Drag" },
        { "Take back the last change", "CTRL + Z" },
        { "Merge selected into one", "CTRL + M", "VectorUnion" },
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

    local nextState, toggled = style.toggleButton(IconGlyphs.Rotate3d, editor.active)
    if toggled then editor.toggle(nextState) end
    style.wrappedTooltip("Toggle 3D-Editor mode")
    ImGui.SameLine()
    nextState, toggled = style.toggleButton(IconGlyphs.EyeOutline, navmeshEditor.showLoaded or settings.navmeshShow)
    if toggled then
        navmeshEditor.showLoaded = nextState
        -- Left on, it would show the navmesh here all the same.
        if not nextState and settings.navmeshShow then
            settings.navmeshShow = false
            settings.save()
        end
    end
    style.wrappedTooltip("Show the navmesh the game has loaded round you. What you drew is always shown.")

    style.pushButtonNoBG(true)
    ImGui.SameLine()
    ImGui.BeginDisabled(editing)
    if ImGui.Button(IconGlyphs.Undo) then history.requestUndo() end
    style.wrappedTooltip(tostring(history.index) .. " actions left\nCTRL-Z")
    ImGui.SameLine()
    if ImGui.Button(IconGlyphs.Redo) then history.requestRedo() end
    style.wrappedTooltip(tostring(#history.actions - history.index) .. " actions left\nCTRL-Y")
    ImGui.EndDisabled()
    style.pushButtonNoBG(false)
    ImGui.SameLine()
    navmeshGuideUI.drawButton()
    ImGui.SameLine()
    drawShortcuts()

    if not navmeshBuilder.available() then
        style.styledTextWrapped("The WorldBuilderNavmesh plugin is not loaded, so what is drawn is saved but not built. It needs RED4ext and game version 2.5 or 2.51.", style.warnColor)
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
        style.wrappedTooltip(button.tooltip)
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
    style.mutedText("Surface")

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
        style.wrappedTooltip("How far up the floor goes. Most of the game's own are 5 to 13 m above the ground.\nOver ground people walk, keep it 1.5 m up or more: lower than that, a drone flies along the ground instead.")
    else
        ImGui.Spacing()
        style.mutedText("Where there is floor already")
        local choices = {}
        for index, label in ipairs(navmeshData.existingLabels) do
            choices[index] = { label = label, id = "navmeshExisting" .. index, on = settings.navmeshNewExisting == index - 1,
                tooltip = navmeshData.existingTooltips[index] }
        end
        local chosen = toggleRow(choices)
        if chosen then
            settings.navmeshNewExisting = chosen - 1
            settings.save()
        end

        if settings.navmeshNewExisting == navmeshData.REPLACE_ONLY then
            if settings.navmeshFloorSurface == 0 then
                style.styledTextWrapped("Pick a surface above. Match only gives floor the surface most of it has already.", style.warnColor)
            end
        else
            navmeshSettingsUI.drawKeepGap()
        end
    end
end

---What the tool in use has to say about the last click.
---@param tool string
local function drawToolStatus(tool)
    local tools = navmeshEditor.tools

    if (tool == tools.door or tool == tools.ladder or tool == tools.climb or tool == tools.vault or tool == tools.split or tool == tools.stairs or tool == tools.unlink) and navmeshEditor.toolStatus ~= "" then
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
        if settings.navmeshTestDrone then navmeshSettingsUI.drawDrone() end

        if walkTest.last then
            ImGui.BeginDisabled(walkTest.running)
            if ImGui.Button(IconGlyphs.Replay .. " Replay##navmeshReplay") then
                walkTest.replay()
            end
            ImGui.EndDisabled()
            style.wrappedTooltip("Run the last test again, between the same two points. Use it after changing the navmesh to see what the change did.", ImGuiHoveredFlags.AllowWhenDisabled)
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
    stairs = { name = "Stairs", icon = "Stairs", tooltip = "Stairs you built, with no navmesh on them. Accepting adds it." },
    cut = { name = "Blocked", icon = "ContentCut", tooltip = "Something solid stands on the navmesh here, so NPCs walk into it. Accepting cuts the navmesh out round it." },
    building = { name = "Building", icon = "HomeCity", tooltip = "A building stands on navmesh that was made for the ground before it. Accepting takes that navmesh away under all of it and gives each room new floor, with links for its doors. Reject it and scan again to get a change for each wall and gap instead." },
    door = { name = "Door with no link", icon = "DoorOpen", tooltip = "NPCs cannot get through this door. Accepting adds the link the game gives its own doors." },
    ladder = { name = "Ladder with no link", icon = "Ladder", tooltip = "NPCs cannot climb this ladder. Accepting adds the links up and down that the game gives its own ladders." }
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
    style.wrappedTooltip("How far round V the scan looks. It sees collision, and the meshes of any project loaded in World Builder whether they have collision or not.")

    ImGui.SetNextItemWidth(150 * style.viewSize)
    local height
    height, changed = ImGui.SliderFloat("Ignore things lower than##navmeshScanMinHeight", settings.navmeshScanMinHeight, 0, 1.2, "%.2f m")
    if changed then
        settings.navmeshScanMinHeight = math.max(0, math.min(height, 1.2))
        settings.save()
    end
    style.wrappedTooltip("How tall something has to be to count as blocking the navmesh. NPCs step over or onto what is lower.\nThe game's own navmesh goes over things up to about 0.45 m. Lower this to have NPCs walk round those too.\nNew floor always keeps off furniture over 0.25 m.")
    ImGui.EndDisabled()
    ImGui.PushID("scan")
    navmeshSettingsUI.drawStairs()
    ImGui.PopID()

    if not scan.placed then
        style.styledTextWrapped(IconGlyphs.AlertOutline .. " Not started yet. Press Start scan.", 0xFF0000FF)
        if style.successButton(IconGlyphs.Radar .. " Start scan##navmeshScan") then scan.start() end
        style.wrappedTooltip("Scan inside the ring. It stays where it is until Re-scan.")
    elseif scan.running then
        ImGui.BeginDisabled(true)
        ImGui.Button(IconGlyphs.Radar .. " Scanning...##navmeshScan")
        ImGui.EndDisabled()
    else
        if ImGui.Button(IconGlyphs.Refresh .. " Re-scan##navmeshScan") then scan.cancel() end
        style.wrappedTooltip("Drop what is left on the list and bring the ring back to V.")
        style.styledTextWrapped(scan.status, style.mutedColor)
    end

    if #navmeshDocument.rejected > 0 and not scan.placed then
        if ImGui.Button(string.format("%s Forget %d rejected##navmeshScanRejected", IconGlyphs.Restore, #navmeshDocument.rejected)) then
            scan.forgetRejected()
        end
        style.wrappedTooltip("Scans leave out what was rejected. This has them suggest it again.")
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
            style.wrappedTooltip("Accept.")
            if ImGui.IsItemHovered() then scan.hovered = index end
            ImGui.SameLine()
            if ImGui.Button(IconGlyphs.Close .. "##reject") then rejected = index end
            style.wrappedTooltip("Reject. It is not suggested again.")
            if ImGui.IsItemHovered() then scan.hovered = index end
            ImGui.SameLine()
            ImGui.AlignTextToFramePadding()
            local size = item.area > 0 and string.format(", %.1f m2", item.area) or ""
            if item.kind == "building" then
                size = string.format(", %d floor%s, %d door%s", #item.floors, #item.floors == 1 and "" or "s", #item.doors, #item.doors == 1 and "" or "s") .. size
            elseif item.kind == "stairs" then
                size = string.format(", %.1f m high", item.high - item.low)
            elseif item.kind == "ladder" then
                size = string.format(", %.1f m high", item.ladder.top.z - item.ladder.z)
            elseif item.floors then
                size = " (" .. navmeshEditor.surfaceName(item.floors[#item.floors].surface) .. ")" .. size
            end
            local was = scan.selected == index
            local icon, name, tooltip = about.icon, about.name, about.tooltip
            if item.switched then
                local warn = colors.get("switched")
                icon, name = "AlertOutline", "Check first: objects can appear here"
                tooltip = "The game can put objects in this gap, for example during a quest. Its name for them: " .. item.switched .. ".\nThey may be there already. If you fill the gap, NPCs can walk through them.\nFill it only if you know it is safe."
                ImGui.PushStyleColor(ImGuiCol.Text, warn[1] / 255, warn[2] / 255, warn[3] / 255, 1)
            end
            if ImGui.Selectable(string.format("%d  %s %s%s, %.0f m away", index, IconGlyphs[icon], name, size, item.distance), was) ~= was then
                scan.selected = index
            end
            if item.switched then ImGui.PopStyleColor() end
            if ImGui.IsItemHovered() then scan.hovered = index end
            style.wrappedTooltip(tooltip)
            ImGui.PopID()
        end
    end
    ImGui.EndChild()

    if accepted then scan.accept(accepted) elseif rejected then scan.reject(rejected) end

    if ImGui.Button(IconGlyphs.CheckAll .. " Accept all##navmeshScan") then scan.acceptAll() end
    style.wrappedTooltip("Accept everything on the list, also the gaps marked Check first.")
    ImGui.SameLine()
    if ImGui.Button(IconGlyphs.CloseBoxMultipleOutline .. " Reject all##navmeshScan") then scan.rejectAll() end
    style.wrappedTooltip("Reject everything on the list.")
end

---What the Check tool found.
local function drawCheck()
    check.hovered = nil
    if navmeshEditor.tool ~= navmeshEditor.tools.check then return end

    if ImGui.Button(IconGlyphs.Refresh .. " Check again##navmeshCheck") then navmeshEditor.checkAgain() end
    style.wrappedTooltip("It also checks again whenever the navmesh changes.")
    style.styledTextWrapped(check.status, #check.problems > 0 and style.warnColor or style.regularColor)

    for index, problem in ipairs(check.problems) do
        ImGui.PushID(index)
        if problem.element or problem.spots[1] then
            if ImGui.Button(IconGlyphs.RunFast .. "##navmeshCheckGo") then locate.goToProblem(problem) end
            style.wrappedTooltip(editor.isCameraTeleportTarget() and "Take the camera to it." or "Teleport to it.")
            if ImGui.IsItemHovered() then check.hovered = index end
        end
        if problem.element then
            ImGui.SameLine()
            ImGui.AlignTextToFramePadding()
            local label = problem.element.icon .. " " .. problem.element.name
            -- It answers with the row's state, so only a change is a click.
            local was = problem.element.selected == true
            if ImGui.Selectable(label .. "##navmeshCheckRow", was) ~= was then
                navmeshDocument.selectElements({ problem.element })
                editor.spawnedUI.spawner.baseUI.selectTab("spawned")
            end
            style.wrappedTooltip("Show it in the Spawned tab.")
            if ImGui.IsItemHovered() then check.hovered = index end
        end
        style.styledTextWrapped(problem.text, style.mutedColor)
        if ImGui.IsItemHovered() then check.hovered = index end
        ImGui.PopID()
    end
end

---A button that makes navmesh from what is selected in the Spawned tab.
---@param kind string "floor" or "cut".
local function drawFromSelection(kind, label, tooltip)
    local count = objects.count()
    ImGui.BeginDisabled(count == 0 or objects.busy() or scan.running or navmeshEditor.editing ~= nil)
    if ImGui.Button(string.format("%s (%d)##navmeshObjects%s", label, count, kind)) then objects.make(kind) end
    ImGui.EndDisabled()
    style.wrappedTooltip(tooltip .. "\nThe markers of a selected area outline are used as its corners.", ImGuiHoveredFlags.AllowWhenDisabled)
end

---Navmesh and collision for what is selected, all at once.
local function drawWalkable()
    style.sectionHeaderStart("SELECTION", "Select what you built in the Spawned tab: one thing, several or a whole group.")
    drawFromSelection("floor", IconGlyphs.AutoFix .. " Make walkable", "Find every floor and flight of stairs on what is selected in the Spawned tab, and give them navmesh. They go in a new group, where each can be changed or deleted."
        .. "\nSelect stairs together with the floors they lead to, so that they join up."
        .. "\nFor a whole room or building, try Scan first: it also suggests cut-outs, doors and ladders.")
    ImGui.PushID("walkable")
    navmeshSettingsUI.drawStairs()
    ImGui.PopID()
    if objects.status ~= "" then style.styledTextWrapped(objects.status, style.mutedColor) end
    style.sectionHeaderEnd()
end

---An error that stopped the editor, whichever tool is in use.
local function drawError()
    if not navmeshEditor.error then return end
    style.styledTextWrapped(IconGlyphs.AlertOutline .. " The navmesh tools stopped on an error, so what you just did may not have worked. Please send it in with Report a problem. Picking a tool clears this.", style.warnColor)
    style.styledTextWrapped(navmeshEditor.error, style.mutedColor)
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
    elseif navmeshEditor.tool == navmeshEditor.tools.cut then
        navmeshSettingsUI.drawCutKeepGap()
    elseif navmeshEditor.tool == navmeshEditor.tools.stairs then
        navmeshSettingsUI.drawKeepGap()
        navmeshSettingsUI.drawStairs()
    elseif navmeshEditor.tool == navmeshEditor.tools.link then
        navmeshSettingsUI.drawNewLinks()
    end
    if navmeshEditor.tool == navmeshEditor.tools.cut then
        drawFromSelection("cut", IconGlyphs.CubeOutline .. " From selection", "Make a cut-out round each thing selected in the Spawned tab, with a person's width to spare.")
    end
    drawToolStatus(navmeshEditor.tool)
    drawScan()
    drawCheck()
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

---Colors with what each stands for, in rows that wrap.
---@param entries { name: string, rgb: integer[] }[]
---@param id string
local function drawSwatches(entries, id)
    local available, used = ImGui.GetContentRegionAvail(), 0
    local spacing = ImGui.GetStyle().ItemSpacing.x
    for index, entry in ipairs(entries) do
        local width = ImGui.GetFrameHeight() + spacing * 2 + ImGui.CalcTextSize(entry.name)
        if index > 1 and used + width <= available then ImGui.SameLine() else used = 0 end
        used = used + width
        ImGui.PushID(id .. index)
        ImGui.ColorButton("##navmeshLegend", { entry.rgb[1] / 255, entry.rgb[2] / 255, entry.rgb[3] / 255, 1 })
        ImGui.SameLine()
        style.mutedText(entry.name)
        ImGui.PopID()
    end
end

---What is shown of the loaded navmesh, and what the colors stand for.
local function drawView()
    local showsLoaded = navmeshEditor.showLoaded or settings.navmeshShow
    if showsLoaded then
        ImGui.Dummy(0, 8 * style.viewSize)
        style.sectionHeaderStart("VIEW", "What is shown of the navmesh the game has loaded. More is in the Settings tab.")
        navmeshSettingsUI.drawView()
        style.sectionHeaderEnd()
    end

    ImGui.Dummy(0, 8 * style.viewSize)
    style.sectionHeaderStart("LEGEND", "What the colors in the world stand for.")
    style.mutedText("What you drew")
    drawSwatches({
        { name = "Floor", rgb = colors.get("added") },
        { name = "Cut-out, removed link", rgb = colors.get("cutOut") },
        { name = "Link", rgb = colors.get("link") }
    }, "drawn")
    if navmeshEditor.tool == navmeshEditor.tools.scan then
        ImGui.Spacing()
        style.mutedText("What Scan found")
        drawSwatches({
            { name = "Gap you can fill", rgb = colors.get("added") },
            { name = "Check first, striped", rgb = colors.get("switched") }
        }, "scan")
    end
    if showsLoaded and #viewer.legend > 0 then
        ImGui.Spacing()
        style.mutedText("Loaded navmesh")
        style.styledTextWrapped(navmeshSettingsUI.colorMeanings[settings.navmeshColorBy + 1] or "", style.regularColor)
        drawSwatches(viewer.legend, "loaded")
    end
    style.sectionHeaderEnd()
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
navmeshUI.pick = require("modules/utils/navmesh/navmeshPick")
navmeshUI.viewer = viewer
navmeshUI.builder = navmeshBuilder
navmeshUI.walk = walkTest
navmeshUI.history = history
navmeshUI.objects = objects
navmeshUI.check = check
navmeshUI.settings = settings
navmeshUI.jumps = require("modules/utils/navmesh/navmeshJumps")

-- A build changes the live mesh, so the viewer reads it again.
navmeshEditor.onBuilt = viewer.refresh
navmeshLog.install(navmeshUI)

function navmeshUI.draw()
    navmeshEditor.tabShown()
    -- The Spawned tab's keys work here too.
    input.updateContext("spawned")
    editor.spawnedUI.ensureCache()

    navmeshLog.draw()
    drawTop()
    drawError()
    ImGui.Separator()
    ImGui.Spacing()
    drawWalkable()
    drawTools()
    drawIssues()
    drawView()
end

return navmeshUI
