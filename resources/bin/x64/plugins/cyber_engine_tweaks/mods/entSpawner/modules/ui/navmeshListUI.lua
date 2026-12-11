---The Navmesh tab's list of what is in the open file, in the manner of the Spawned tab's.

local style = require("modules/ui/style")
local colors = require("modules/utils/navmesh/navmeshColors")
local document = require("modules/utils/navmesh/navmeshDocument")
local navmeshEditor = require("modules/utils/navmesh/navmeshEditor")
local editor = require("modules/utils/editor/editor")
local options = require("modules/ui/navmeshSettingsUI")

local navmeshListUI = {}

navmeshListUI.REPAINT_TOOLTIP = "On: floor already inside the outline gets this surface too, and keeps its shape.\nOff: only places with no floor are filled in."

local KINDS = {
    floor = { name = "Floor", icon = "VectorPolygon" },
    cut = { name = "Cut-out", icon = "ContentCut" },
    ladder = { name = "Ladder", icon = "Ladder" },
    climb = { name = "Climb", icon = "StairsUp" },
    vault = { name = "Vault", icon = "DebugStepOver" },
    door = { name = "Door link", icon = "DoorOpen" },
    link = { name = "Link", icon = "TransitConnectionVariant" }
}

-- Rows the list shows when the window is too short for more.
local LEAST_ROWS = 6
-- The columns of buttons at the end of a row.
local SLOTS = 6

local filter = ""
-- The object whose name is being typed, the text, and whether its field still has to take the keys.
local renaming, newName, takeFocus = nil, "", false
-- The last row clicked: where a range starts.
local anchor = nil

---@param area integer
---@return string
local function surfaceName(area)
    return options.surfaceLabels[options.indexOf(options.surfaceAreaIds, area) + 1]
end
navmeshEditor.surfaceName = surfaceName

---@param item navmeshItem
---@return string
local function nameOf(item)
    return item.object.name or string.format("%s %d", KINDS[item.kind].name, item.index)
end

---What a row says after its name.
local function noteOf(item)
    local object = item.object
    if item.kind == "floor" then return surfaceName(object.surface) end
    if item.kind == "link" then return options.linkLabels[options.indexOf(options.linkAreaIds, object.area) + 1] end
    return nil
end

---What is wrong with an item's links.
local function issueOf(item)
    for _, part in ipairs(item.parts) do
        local list, index = document.find(part)
        if list == document.links and navmeshEditor.linkIssues[index] then return navmeshEditor.linkIssues[index] end
    end
    return nil
end

local function beginRename(item)
    if navmeshEditor.editing then return end
    renaming, newName, takeFocus = item.object, nameOf(item), true
end

---@return number
local function buttonWidth()
    return ImGui.CalcTextSize(IconGlyphs.Pencil) + 6 * style.viewSize
end

---One of a row's buttons. A toggle that is off is muted.
---@param spec { icon: string, id: string, tooltip: string, muted: boolean?, color: number[]? }
---@return boolean clicked
local function rowButton(spec)
    if spec.color then
        ImGui.PushStyleColor(ImGuiCol.Text, spec.color[1], spec.color[2], spec.color[3], 1)
    elseif spec.muted then
        ImGui.PushStyleColor(ImGuiCol.Text, style.mutedColor)
    end
    ImGui.SetNextItemAllowOverlap()
    local clicked = ImGui.Button(spec.icon .. "##" .. spec.id, buttonWidth(), 0)
    if spec.color or spec.muted then ImGui.PopStyleColor() end
    style.tooltip(spec.tooltip)
    return clicked
end

---A button that switches a field of an object.
local function toggle(object, field, icon, tooltip)
    return { icon = icon, id = field, muted = object[field] ~= true, tooltip = tooltip, run = function()
        object[field] = not (object[field] == true)
        document.touch()
    end }
end

local function raise(object, metres)
    for _, point in ipairs(object.points) do point.z = point.z + metres end
    document.touch()
end

---The buttons for what can be set on an item, for the first columns: false leaves a column empty.
local function settingsOf(item)
    local object = item.object

    local width = toggle(object, "shrink", IconGlyphs.ArrowCollapseHorizontal,
        "Keep a person's width from the outline\nOn: a floor is pulled in, and a cut-out pushed out, by the width of a person.\nOff: NPCs can walk right up to the outline.")

    if item.kind == "floor" then
        local rgb = colors.surface(object.surface)
        local surface = { icon = IconGlyphs.Palette, id = "surface", color = { rgb[1] / 255, rgb[2] / 255, rgb[3] / 255 },
            tooltip = "Surface: " .. surfaceName(object.surface) .. "\nClick to change it.", popup = { options.surfaceLabels, options.surfaceAreaIds, "surface" } }
        if object.surface == navmeshEditor.DRONES then
            return { surface,
                { icon = IconGlyphs.ArrowUp, id = "up", tooltip = "Move up half a metre", run = function() raise(object, 0.5) end },
                { icon = IconGlyphs.ArrowDown, id = "down", tooltip = "Move down half a metre", run = function() raise(object, -0.5) end } }
        end
        return { surface, toggle(object, "repaint", IconGlyphs.FormatPaint, "Change floor that is already there\n" .. navmeshListUI.REPAINT_TOOLTIP), width }
    elseif item.kind == "cut" then
        return { false, toggle(object, "gameTile", IconGlyphs.Layers,
            "Cut the game's navmesh\nOn: it takes away the game's own navmesh, as well as floor you drew.\nOff: it only cuts floor you drew."), width }
    elseif item.kind == "link" or item.kind == "door" then
        return {
            item.kind == "link" and { icon = IconGlyphs.TagOutline, id = "type", tooltip = "Type: " .. noteOf(item) .. "\nClick to change it.",
                popup = { options.linkLabels, options.linkAreaIds, "area" } } or false,
            toggle(object, "twoWay", IconGlyphs.SwapHorizontal, "Both ways\nOn: NPCs can take it in both directions.\nOff: only from its first end to its second, as for a drop."),
            toggle(object, "gameTile", IconGlyphs.Layers,
                "In the game's navmesh\nOn: it joins two places the game already has navmesh.\nOff: it lives with floor you drew, so one of its ends has to be on that floor.")
        }
    end
    return {}
end

local function drawButtons(item)
    local editing = navmeshEditor.editing
    local isEditing = editing ~= nil and editing.object == item.object
    local buttons = settingsOf(item)

    if isEditing then
        buttons[4] = { icon = IconGlyphs.CheckBold, id = "accept", color = { 0.3, 0.9, 0.4 }, tooltip = "Keep the changes\nENTER", run = navmeshEditor.acceptEdit }
        buttons[5] = { icon = IconGlyphs.CloseThick, id = "cancel", color = { 1, 0.35, 0.35 }, tooltip = "Put it back as it was\nESC", run = navmeshEditor.cancelEdit }
    else
        local off = item.object.off == true
        buttons[4] = { icon = IconGlyphs.Pencil, id = "edit", tooltip = "Edit", run = function() navmeshEditor.beginEdit(item) end }
        buttons[5] = { icon = off and IconGlyphs.EyeOffOutline or IconGlyphs.EyeOutline, id = "eye", muted = off,
            tooltip = off and "Show: build it again" or "Hide: leave it out of what is built and exported", run = function() navmeshEditor.toggleHidden({ item }) end }
        buttons[6] = { icon = IconGlyphs.DeleteOutline, id = "delete", tooltip = "Delete", run = function() navmeshEditor.delete({ item }) end }
    end

    -- While one thing is edited, the others cannot be touched.
    local run = nil
    ImGui.BeginDisabled(editing ~= nil and not isEditing)
    for slot = 1, SLOTS do
        local button = buttons[slot]
        if slot > 1 then ImGui.SameLine() end
        if not button then
            ImGui.Dummy(buttonWidth(), 1)
        elseif rowButton(button) then
            if button.popup then ImGui.OpenPopup("##" .. button.id) else run = button.run end
        end
        if button and button.popup and ImGui.BeginPopup("##" .. button.id) then
            local labels, values, field = button.popup[1], button.popup[2], button.popup[3]
            for index, label in ipairs(labels) do
                if ImGui.MenuItem(label, "", item.object[field] == values[index]) then
                    item.object[field] = values[index]
                    document.touch()
                end
            end
            ImGui.EndPopup()
        end
    end
    ImGui.EndDisabled()
    return run
end

---A click on a row: alone it selects, with CTRL it adds, with SHIFT it goes up to there.
local function clickRow(items, row)
    local object = items[row].object
    if ImGui.IsKeyDown(ImGuiKey.LeftShift) or ImGui.IsKeyDown(ImGuiKey.RightShift) then
        local from = row
        for index, item in ipairs(items) do
            if item.object == anchor then from = index end
        end
        navmeshEditor.selection = {}
        for index = math.min(from, row), math.max(from, row) do table.insert(navmeshEditor.selection, items[index].object) end
        return
    end
    navmeshEditor.select(object, ImGui.IsKeyDown(ImGuiKey.LeftCtrl) or ImGui.IsKeyDown(ImGuiKey.RightCtrl))
    anchor = object
end

local function drawContextMenu(item)
    local run = nil
    local x, y = ImGui.GetMousePos()
    ImGui.SetNextWindowPos(x + 10 * style.viewSize, y + 10 * style.viewSize, ImGuiCond.Appearing)
    if ImGui.BeginPopupContextItem("##navmeshRowMenu", ImGuiPopupFlags.MouseButtonRight) then
        -- It is about everything selected when the row is, else about the row.
        local items = navmeshEditor.isSelected(item.object) and navmeshEditor.selectedItems() or { item }
        style.mutedText(#items > 1 and #items .. " items" or nameOf(item))
        ImGui.Separator()

        ImGui.BeginDisabled(navmeshEditor.editing ~= nil)
        if #items == 1 then
            if ImGui.MenuItem(style.resolveActionLabelNoIconOnly(IconGlyphs.Pencil, "Edit")) then run = function() navmeshEditor.beginEdit(item) end end
            if ImGui.MenuItem(style.resolveActionLabelNoIconOnly(IconGlyphs.FormTextbox, "Rename"), "Double click") then run = function() beginRename(item) end end
        end
        if ImGui.MenuItem(style.resolveActionLabelNoIconOnly(IconGlyphs.ContentDuplicate, "Duplicate"), "CTRL-D") then run = function() navmeshEditor.duplicate(items) end end
        local off = items[1] and items[1].object.off
        if ImGui.MenuItem(style.resolveActionLabelNoIconOnly(off and IconGlyphs.EyeOutline or IconGlyphs.EyeOffOutline, off and "Show" or "Hide"), "H") then
            run = function() navmeshEditor.toggleHidden(items) end
        end
        if ImGui.MenuItem(style.resolveActionLabelNoIconOnly(IconGlyphs.DeleteOutline, "Delete"), "DEL") then run = function() navmeshEditor.delete(items) end end
        ImGui.EndDisabled()
        ImGui.EndPopup()
    end
    return run
end

---@return function? run What a button asked for, to be done when no row is being drawn.
local function drawRow(items, row, rowHeight, cellPadding)
    local item = items[row]
    local object = item.object
    local run, done = nil, nil

    ImGui.TableNextRow(ImGuiTableRowFlags.None, rowHeight)
    local isEditing = navmeshEditor.editing ~= nil and navmeshEditor.editing.object == object
    if isEditing then
        ImGui.TableSetBgColor(ImGuiTableBgTarget.RowBg0, 0.16, 0.45, 0.16, 0.6)
    elseif row % 2 == 0 then
        ImGui.TableSetBgColor(ImGuiTableBgTarget.RowBg0, 0.2, 0.2, 0.2, 0.3)
    else
        ImGui.TableSetBgColor(ImGuiTableBgTarget.RowBg0, 0.3, 0.3, 0.3, 0.3)
    end
    ImGui.TableNextColumn()

    local left = ImGui.GetCursorPosX()
    local selected = navmeshEditor.isSelected(object)
    ImGui.PushStyleVar(ImGuiStyleVar.ItemSpacing, 15, cellPadding * 2 + style.viewSize)
    ImGui.Selectable("##navmeshRow", selected, ImGuiSelectableFlags.SpanAllColumns + ImGuiSelectableFlags.AllowOverlap)
    local hovered = ImGui.IsItemHovered()
    if hovered then navmeshEditor.hoveredRow = object end
    if ImGui.IsItemClicked(ImGuiMouseButton.Left) and not navmeshEditor.editing then clickRow(items, row) end
    if selected and navmeshEditor.scrollToSelected then
        ImGui.SetScrollHereY(0.5)
        navmeshEditor.scrollToSelected = false
    end
    run = drawContextMenu(item)
    ImGui.PopStyleVar()

    ImGui.SameLine()
    local paddingX, paddingY = ImGui.GetStyle().FramePadding.x, ImGui.GetStyle().FramePadding.y
    ImGui.PushStyleColor(ImGuiCol.Button, 0)
    ImGui.PushStyleColor(ImGuiCol.ButtonHovered, 1, 1, 1, 0.2)
    ImGui.PushStyleVar(ImGuiStyleVar.FramePadding, 0, 0)
    ImGui.PushStyleVar(ImGuiStyleVar.ButtonTextAlign, 0.5, 0.5)
    ImGui.SetCursorPosY(ImGui.GetCursorPosY() + style.viewSize)

    local issue = issueOf(item)
    local muted = object.off == true
    if muted then
        ImGui.PushStyleColor(ImGuiCol.Text, style.mutedColor)
    elseif issue then
        ImGui.PushStyleColor(ImGuiCol.Text, style.warnColor)
    end

    ImGui.SetCursorPosX(left + 4 * style.viewSize)
    ImGui.AlignTextToFramePadding()
    ImGui.Text(issue and IconGlyphs.AlertOutline or IconGlyphs[KINDS[item.kind].icon])
    if issue then style.tooltip(issue) end
    ImGui.SameLine()

    local spacing = ImGui.GetStyle().ItemSpacing.x
    local buttonsX = ImGui.GetWindowWidth() - SLOTS * buttonWidth() - (SLOTS - 1) * spacing - 8 * style.viewSize
        - (ImGui.GetScrollMaxY() > 0 and ImGui.GetStyle().ScrollbarSize or 0)
    local nameX = left + 29 * style.viewSize
    ImGui.SetCursorPosX(nameX)
    local textY = ImGui.GetCursorPosY()

    if renaming == object then
        ImGui.SetCursorPosX(nameX - paddingX)
        ImGui.SetCursorPosY(textY - paddingY)
        ImGui.SetNextItemWidth(math.max(40, buttonsX - nameX))
        ImGui.PushStyleVar(ImGuiStyleVar.FramePadding, paddingX, paddingY)
        if takeFocus then
            ImGui.SetKeyboardFocusHere()
            takeFocus = false
        end
        ImGui.SetNextItemAllowOverlap()
        newName = ImGui.InputText("##navmeshRename", newName, 100)
        done = ImGui.IsItemDeactivated()
        ImGui.PopStyleVar()
        ImGui.SetCursorPosY(textY)
    else
        local fitted, clipped = editor.spawnedUI.fitTextWithEllipsis(nameOf(item), math.max(20, buttonsX - nameX - spacing))
        ImGui.SetNextItemAllowOverlap()
        ImGui.AlignTextToFramePadding()
        ImGui.Text(fitted)
        if clipped then style.tooltip(nameOf(item)) end
        local note = noteOf(item)
        local width = ImGui.CalcTextSize(fitted)
        if note and not clipped and nameX + width + spacing + ImGui.CalcTextSize(note) < buttonsX - spacing then
            ImGui.SameLine()
            style.mutedText(note)
        end
    end
    if muted or issue then ImGui.PopStyleColor() end

    if hovered and not navmeshEditor.editing and ImGui.IsMouseDoubleClicked(ImGuiMouseButton.Left) then beginRename(item) end

    ImGui.SameLine()
    ImGui.SetCursorPosX(buttonsX)
    run = drawButtons(item) or run

    ImGui.PopStyleVar(2)
    ImGui.PopStyleColor(2)

    if done then
        local typed = newName:match("^%s*(.-)%s*$")
        if typed ~= "" and typed ~= nameOf(item) then
            object.name = typed
            document.note()
        end
        renaming = nil
    end
    return run
end

---Draws the list, down to the bottom of the window.
function navmeshListUI.draw()
    navmeshEditor.hoveredRow = nil
    if style.drawSearchClearButton("##navmeshFilterClear", filter ~= "", "Search for element") then
        filter = ""
        style.clearSearchInput("##navmeshFilter", true)
    end
    ImGui.PushItemWidth(200 * style.viewSize)
    filter = style.searchInputTextWithHint("##navmeshFilter", "Search for element...", filter, 100)
    ImGui.PopItemWidth()

    local all, items = document.items(), {}
    for _, item in ipairs(all) do
        local text = (nameOf(item) .. " " .. KINDS[item.kind].name .. " " .. (noteOf(item) or "")):lower()
        if filter == "" or text:find(filter:lower(), 1, true) then items[#items + 1] = item end
    end

    if navmeshEditor.editing then
        style.styledTextWrapped("Drag a corner to move it, a side to pull a new corner out of it, or the middle to move it all. Right click a corner to remove it. CTRL-Z takes back the last change. The tick or ENTER keeps them all, the cross or ESC undoes them.", style.regularColor)
    elseif #all == 0 then
        style.mutedText("Nothing here yet. Pick a tool above.")
    end

    local cellPadding = 3 * style.viewSize
    local rowHeight = ImGui.GetFrameHeight() + (cellPadding - style.viewSize) * 2
    local _, space = ImGui.GetContentRegionAvail()
    local height = math.max(space, LEAST_ROWS * rowHeight)

    local run = nil
    ImGui.PushStyleVar(ImGuiStyleVar.CellPadding, 7.5 * style.viewSize, cellPadding)
    ImGui.PushStyleVar(ImGuiStyleVar.ScrollbarSize, 12 * style.viewSize)
    if ImGui.BeginChild("##navmeshHierarchy", 0, height, false, ImGuiWindowFlags.NoMove) then
        if ImGui.BeginTable("##navmeshHierarchyTable", 1) then
            for row = 1, #items do
                ImGui.PushID(row)
                run = drawRow(items, row, rowHeight, cellPadding) or run
                ImGui.PopID()
            end
            for row = #items + 1, math.floor(height / rowHeight) do
                ImGui.TableNextRow(ImGuiTableRowFlags.None, rowHeight)
                local shade = row % 2 == 0 and 0.2 or 0.3
                ImGui.TableSetBgColor(ImGuiTableBgTarget.RowBg0, shade, shade, shade, 0.3)
                ImGui.TableNextColumn()
            end
            ImGui.EndTable()
        end
    end
    ImGui.EndChild()
    ImGui.PopStyleVar(2)
    navmeshEditor.scrollToSelected = false

    if run then run() end
end

return navmeshListUI
