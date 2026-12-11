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
-- What a row is indented for each group it is in, before scaling.
local INDENT = 17

-- The object or group whose name is being typed, the text, and whether its field still has to take the keys.
local renaming, newName, takeFocus = nil, "", false
-- The last row clicked: where a range starts.
local anchor = nil
-- What is dragged: a group, or everything selected. Where it would land: a group's id, 0 for the top.
local dragged, landing = nil, nil
-- The same on the last frame, for a row to know before it is drawn.
local landed = nil
-- A selected row that was pressed: it alone is selected once the mouse is let go without dragging.
local pressed = nil

---@param area integer
---@return string
local function surfaceName(area)
    return options.surfaceLabels[options.indexOf(options.surfaceAreaIds, area) + 1]
end
navmeshEditor.surfaceName = surfaceName

---@param item navmeshItem
---@return string
local function nameOf(item)
    return item.object.name or string.format("%s %d", KINDS[item.kind].name, item.number)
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

---@param thing table An item's object, or a group.
---@param name string
local function beginRename(thing, name)
    if navmeshEditor.editing then return end
    renaming, newName, takeFocus = thing, name, true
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

---A press on a row: alone it selects, with CTRL it adds, with SHIFT it goes up to there.
local function clickRow(rows, row)
    local object = rows[row].item.object
    if ImGui.IsKeyDown(ImGuiKey.LeftShift) or ImGui.IsKeyDown(ImGuiKey.RightShift) then
        local from = row
        for index, other in ipairs(rows) do
            if other.item and other.item.object == anchor then from = index end
        end
        navmeshEditor.selection = {}
        for index = math.min(from, row), math.max(from, row) do
            if rows[index].item then table.insert(navmeshEditor.selection, rows[index].item.object) end
        end
        return
    end

    local ctrl = ImGui.IsKeyDown(ImGuiKey.LeftCtrl) or ImGui.IsKeyDown(ImGuiKey.RightCtrl)
    anchor = object
    if not ctrl and navmeshEditor.isSelected(object) and #navmeshEditor.selection > 1 then
        -- It may be the start of dragging all of them.
        pressed = object
    else
        navmeshEditor.select(object, ctrl)
    end
end

---Selects everything in a group, or adds it to what is selected.
local function clickGroup(group)
    if not (ImGui.IsKeyDown(ImGuiKey.LeftCtrl) or ImGui.IsKeyDown(ImGuiKey.RightCtrl)) then navmeshEditor.selection = {} end
    for _, item in ipairs(document.itemsIn(group.id)) do
        if not navmeshEditor.isSelected(item.object) then table.insert(navmeshEditor.selection, item.object) end
    end
end

---Moves what is dragged into a group, 0 for the top.
local function drop(id)
    local target = id ~= 0 and id or nil
    if dragged.group then
        local group = dragged.group
        if target and document.isWithin(target, group.id) or group.parent == target then return end
        group.parent = target
    else
        local items, differ = navmeshEditor.selectedItems(), false
        for _, item in ipairs(items) do differ = differ or item.object.group ~= target end
        if not differ then return end
        document.setGroup(items, target)
    end
    local into = document.group(target)
    if into then into.closed = nil end
    document.note()
end

---Starts dragging the row last drawn, or makes it where what is dragged lands.
---@param row table
---@param hovered boolean
local function dragRow(row, hovered)
    if navmeshEditor.editing or filter ~= "" then return end
    if dragged then
        local x0, y0 = ImGui.GetItemRectMin()
        local x1, y1 = ImGui.GetItemRectMax()
        local x, y = ImGui.GetMousePos()
        if x >= x0 and x < x1 and y >= y0 and y < y1 then
            landing = row.group and row.group.id or row.item.object.group or 0
        end
    elseif hovered and ImGui.IsMouseDragging(ImGuiMouseButton.Left, style.draggingThreshold) then
        pressed = nil
        if row.item and not navmeshEditor.isSelected(row.item.object) then navmeshEditor.select(row.item.object) end
        dragged = { group = row.group, text = row.group and row.group.name or #navmeshEditor.selection > 1 and #navmeshEditor.selection .. " items" or nameOf(row.item) }
    end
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
            if ImGui.MenuItem(style.resolveActionLabelNoIconOnly(IconGlyphs.FormTextbox, "Rename"), "Double click") then run = function() beginRename(item.object, nameOf(item)) end end
        end
        if navmeshEditor.canMerge(items) and ImGui.MenuItem(style.resolveActionLabelNoIconOnly(IconGlyphs.VectorUnion, "Merge into one"), "CTRL-M") then
            run = function() navmeshEditor.merge(items) end
        end
        if ImGui.MenuItem(style.resolveActionLabelNoIconOnly(IconGlyphs.FolderMultiplePlusOutline, "Move to new group"), "CTRL-G") then run = function() navmeshEditor.moveToNewGroup(items) end end
        if item.object.group and ImGui.MenuItem(style.resolveActionLabelNoIconOnly(IconGlyphs.FolderRemoveOutline, "Take out of group")) then
            run = function()
                local group = document.group(item.object.group)
                document.setGroup(items, group and group.parent)
                document.note()
            end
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

local function drawGroupMenu(group, items)
    local run = nil
    local x, y = ImGui.GetMousePos()
    ImGui.SetNextWindowPos(x + 10 * style.viewSize, y + 10 * style.viewSize, ImGuiCond.Appearing)
    if ImGui.BeginPopupContextItem("##navmeshGroupMenu", ImGuiPopupFlags.MouseButtonRight) then
        style.mutedText(group.name)
        ImGui.Separator()

        ImGui.BeginDisabled(navmeshEditor.editing ~= nil)
        if ImGui.MenuItem(style.resolveActionLabelNoIconOnly(IconGlyphs.FormTextbox, "Rename"), "Double click") then run = function() navmeshEditor.renameGroup = group end end
        if ImGui.MenuItem(style.resolveActionLabelNoIconOnly(IconGlyphs.FolderPlusOutline, "New group inside")) then
            run = function()
                group.closed = nil
                navmeshEditor.renameGroup = document.addGroup("New Group", group.id)
                document.note()
            end
        end
        if group.parent and ImGui.MenuItem(style.resolveActionLabelNoIconOnly(IconGlyphs.FolderRemoveOutline, "Take out of group")) then
            run = function()
                local outer = document.group(group.parent)
                group.parent = outer and outer.parent
                document.note()
            end
        end
        if ImGui.MenuItem(style.resolveActionLabelNoIconOnly(IconGlyphs.Ungroup, "Ungroup")) then
            run = function()
                document.removeGroup(group)
                document.note()
            end
        end
        local off = items[1] and items[1].object.off
        if ImGui.MenuItem(style.resolveActionLabelNoIconOnly(off and IconGlyphs.EyeOutline or IconGlyphs.EyeOffOutline, off and "Show" or "Hide")) then
            run = function() navmeshEditor.toggleHidden(items) end
        end
        if ImGui.MenuItem(style.resolveActionLabelNoIconOnly(IconGlyphs.DeleteOutline, "Delete")) then run = function() navmeshEditor.deleteGroup(group) end end
        ImGui.EndDisabled()
        ImGui.EndPopup()
    end
    return run
end

---The buttons of a group's row, in the columns of the same buttons of an item's.
local function drawGroupButtons(group, items)
    local run = nil
    local off = items[1] ~= nil and items[1].object.off == true
    ImGui.BeginDisabled(navmeshEditor.editing ~= nil)
    for slot = 1, SLOTS do
        if slot > 1 then ImGui.SameLine() end
        if slot == 5 then
            if rowButton({ icon = off and IconGlyphs.EyeOffOutline or IconGlyphs.EyeOutline, id = "eye", muted = off,
                tooltip = off and "Show: build all of it again" or "Hide: leave all of it out of what is built and exported" }) then
                run = function() navmeshEditor.toggleHidden(items) end
            end
        elseif slot == 6 then
            if rowButton({ icon = IconGlyphs.DeleteOutline, id = "delete", tooltip = "Delete the group and everything in it" }) then
                run = function() navmeshEditor.deleteGroup(group) end
            end
        else
            ImGui.Dummy(buttonWidth(), 1)
        end
    end
    ImGui.EndDisabled()
    return run
end

---Draws one row: an item, or a group.
---@param rows table[] Each { item } or { group }, and how many groups it is in as `depth`.
---@return function? run What a button asked for, to be done when no row is being drawn.
local function drawRow(rows, row, rowHeight, cellPadding)
    local entry = rows[row]
    local item, group = entry.item, entry.group
    local object = item and item.object or nil
    local inside = group and document.itemsIn(group.id) or nil
    local run, done = nil, nil

    ImGui.TableNextRow(ImGuiTableRowFlags.None, rowHeight)
    local isEditing = item ~= nil and navmeshEditor.editing ~= nil and navmeshEditor.editing.object == object
    local isLanding = dragged ~= nil and group ~= nil and landed == group.id
    if isEditing or isLanding then
        ImGui.TableSetBgColor(ImGuiTableBgTarget.RowBg0, 0.16, 0.45, 0.16, 0.6)
    elseif row % 2 == 0 then
        ImGui.TableSetBgColor(ImGuiTableBgTarget.RowBg0, 0.2, 0.2, 0.2, 0.3)
    else
        ImGui.TableSetBgColor(ImGuiTableBgTarget.RowBg0, 0.3, 0.3, 0.3, 0.3)
    end
    ImGui.TableNextColumn()

    local left = ImGui.GetCursorPosX() + entry.depth * INDENT * style.viewSize
    local selected = item ~= nil and navmeshEditor.isSelected(object)
    ImGui.PushStyleVar(ImGuiStyleVar.ItemSpacing, 15, cellPadding * 2 + style.viewSize)
    ImGui.Selectable("##navmeshRow", selected, ImGuiSelectableFlags.SpanAllColumns + ImGuiSelectableFlags.AllowOverlap)
    local hovered = ImGui.IsItemHovered()
    if ImGui.IsItemClicked(ImGuiMouseButton.Left) and not navmeshEditor.editing then
        if group then clickGroup(group) else clickRow(rows, row) end
    end
    dragRow(entry, hovered)
    if hovered and item then navmeshEditor.hoveredRows[object] = true end
    for _, other in ipairs(hovered and inside or {}) do navmeshEditor.hoveredRows[other.object] = true end
    if selected and navmeshEditor.scrollToSelected then
        ImGui.SetScrollHereY(0.5)
        navmeshEditor.scrollToSelected = false
    end
    if group then run = drawGroupMenu(group, inside) else run = drawContextMenu(item) end
    ImGui.PopStyleVar()

    ImGui.SameLine()
    local paddingX, paddingY = ImGui.GetStyle().FramePadding.x, ImGui.GetStyle().FramePadding.y
    ImGui.PushStyleColor(ImGuiCol.Button, 0)
    ImGui.PushStyleColor(ImGuiCol.ButtonHovered, 1, 1, 1, 0.2)
    ImGui.PushStyleVar(ImGuiStyleVar.FramePadding, 0, 0)
    ImGui.PushStyleVar(ImGuiStyleVar.ButtonTextAlign, 0.5, 0.5)
    ImGui.SetCursorPosY(ImGui.GetCursorPosY() + style.viewSize)

    local issue = item and issueOf(item)
    local muted
    if group then muted = inside[1] ~= nil and inside[1].object.off == true else muted = object.off == true end
    if muted then
        ImGui.PushStyleColor(ImGuiCol.Text, style.mutedColor)
    elseif issue then
        ImGui.PushStyleColor(ImGuiCol.Text, style.warnColor)
    end

    ImGui.SetCursorPosX(left + 4 * style.viewSize)
    ImGui.AlignTextToFramePadding()
    local nameX = left + 29 * style.viewSize
    if group then
        ImGui.SetNextItemAllowOverlap()
        if ImGui.Button((group.closed and IconGlyphs.MenuRightOutline or IconGlyphs.MenuDownOutline) .. "##fold") then
            run = function()
                group.closed = not group.closed or nil
                document.keep()
            end
        end
        ImGui.SameLine()
        ImGui.SetCursorPosX(nameX)
        ImGui.Text(IconGlyphs.FolderOutline)
        nameX = nameX + 24 * style.viewSize
    else
        ImGui.Text(issue and IconGlyphs.AlertOutline or IconGlyphs[KINDS[item.kind].icon])
        if issue then style.tooltip(issue) end
    end
    ImGui.SameLine()

    local spacing = ImGui.GetStyle().ItemSpacing.x
    local buttonsX = ImGui.GetWindowWidth() - SLOTS * buttonWidth() - (SLOTS - 1) * spacing - 8 * style.viewSize
        - (ImGui.GetScrollMaxY() > 0 and ImGui.GetStyle().ScrollbarSize or 0)
    ImGui.SetCursorPosX(nameX)
    local textY = ImGui.GetCursorPosY()
    local name
    if group then name = group.name else name = nameOf(item) end

    if renaming == (object or group) then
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
        local fitted, clipped = editor.spawnedUI.fitTextWithEllipsis(name, math.max(20, buttonsX - nameX - spacing))
        ImGui.SetNextItemAllowOverlap()
        ImGui.AlignTextToFramePadding()
        ImGui.Text(fitted)
        if clipped then style.tooltip(name) end
        local note
        if group then note = tostring(#inside) else note = noteOf(item) end
        local width = ImGui.CalcTextSize(fitted)
        if note and not clipped and nameX + width + spacing + ImGui.CalcTextSize(note) < buttonsX - spacing then
            ImGui.SameLine()
            style.mutedText(note)
        end
    end
    if muted or issue then ImGui.PopStyleColor() end

    if hovered and not navmeshEditor.editing and ImGui.IsMouseDoubleClicked(ImGuiMouseButton.Left) then beginRename(object or group, name) end

    ImGui.SameLine()
    ImGui.SetCursorPosX(buttonsX)
    if group then run = drawGroupButtons(group, inside) or run else run = drawButtons(item) or run end

    ImGui.PopStyleVar(2)
    ImGui.PopStyleColor(2)

    if done then
        local typed = newName:match("^%s*(.-)%s*$")
        if typed ~= "" and typed ~= name then
            (object or group).name = typed
            document.note()
        end
        renaming = nil
    end
    return run
end

---The rows to show: the groups by name, each followed by what is in it, then the items.
---@param items navmeshItem[]
---@return table[] rows
local function rowsOf(items)
    local rows = {}
    if filter ~= "" then
        for _, item in ipairs(items) do rows[#rows + 1] = { item = item, depth = 0 } end
        return rows
    end

    local groups = {}
    for _, group in ipairs(document.groups) do groups[#groups + 1] = group end
    table.sort(groups, function(a, b)
        local nameA, nameB = a.name:lower(), b.name:lower()
        if nameA ~= nameB then return nameA < nameB end
        return a.id < b.id
    end)

    local function add(id, depth)
        for _, group in ipairs(groups) do
            if (document.group(group.parent) and group.parent) == id then
                rows[#rows + 1] = { group = group, depth = depth }
                if not group.closed then add(group.id, depth + 1) end
            end
        end
        for _, item in ipairs(items) do
            if (document.group(item.object.group) and item.object.group) == id then rows[#rows + 1] = { item = item, depth = depth } end
        end
    end
    add(nil, 0)
    return rows
end

---Ends a drag when the mouse is let go, and shows what is dragged until then.
local function updateDrag()
    if dragged then
        if ImGui.IsMouseDown(ImGuiMouseButton.Left) then
            local x, y = ImGui.GetMousePos()
            ImGui.SetNextWindowPos(x + 10 * style.viewSize, y + 10 * style.viewSize, ImGuiCond.Always)
            if ImGui.Begin("##navmeshDrag", ImGuiWindowFlags.NoResize + ImGuiWindowFlags.NoMove + ImGuiWindowFlags.NoTitleBar + ImGuiWindowFlags.NoBackground
                + ImGuiWindowFlags.AlwaysAutoResize + ImGuiWindowFlags.NoInputs) then
                ImGui.Text(dragged.text)
            end
            ImGui.End()
        else
            if landing then drop(landing) end
            dragged = nil
        end
    end
    if not ImGui.IsMouseDown(ImGuiMouseButton.Left) then
        if pressed and not navmeshEditor.editing then navmeshEditor.select(pressed) end
        pressed = nil
    end
end

---Draws the list, down to the bottom of the window.
function navmeshListUI.draw()
    navmeshEditor.hoveredRows = {}
    landed, landing = landing, nil
    local naming = navmeshEditor.renameGroup
    if naming then
        navmeshEditor.renameGroup, filter = nil, ""
        beginRename(naming, naming.name)
    end
    if navmeshEditor.scrollToSelected then
        -- What was picked in the world may be in a folded group.
        for _, item in ipairs(navmeshEditor.selectedItems()) do
            local group = document.group(item.object.group)
            for _ = 1, #document.groups do
                if not group then break end
                group.closed = nil
                group = document.group(group.parent)
            end
        end
    end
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
        style.styledTextWrapped("Drag a corner to move it, a side to pull a new corner out of it, or the middle to move it all. Right click a corner to remove it. Hold CTRL to snap a corner to others and to edges. CTRL-Z takes back the last change. The tick or ENTER keeps them all, the cross or ESC undoes them.", style.regularColor)
        local object = navmeshEditor.editing.object
        if object.points then
            local turning = navmeshEditor.turning and navmeshEditor.turning.mode
            local _, picked = style.toggleButton(IconGlyphs.RotateRight .. " Rotate##navmeshRotate", turning == "rotate")
            if picked then navmeshEditor.beginTurn("rotate") end
            style.tooltip("Turn it with the mouse: a click keeps it, a right click puts it back. CTRL turns in steps of 15 degrees.\nR")
            ImGui.SameLine()
            _, picked = style.toggleButton(IconGlyphs.Resize .. " Scale##navmeshScale", turning == "scale")
            if picked then navmeshEditor.beginTurn("scale") end
            style.tooltip("Size it with the mouse: a click keeps it, a right click puts it back.\nS")
        end
        if object.points and object.kind == "floor" and object.surface == navmeshEditor.DRONES then
            ImGui.SetNextItemWidth(150 * style.viewSize)
            local before = navmeshEditor.heightOf(object)
            local height, changed = ImGui.SliderFloat("Height above the ground##navmeshHeight", before, 0, 30, "%.1f m")
            if changed then raise(object, math.max(0, math.min(height, 30)) - before) end
            style.tooltip("How high the floor is, or hold SHIFT and drag it up and down in the world.")
        end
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
            local rows = rowsOf(items)
            for row = 1, #rows do
                ImGui.PushID(row)
                run = drawRow(rows, row, rowHeight, cellPadding) or run
                ImGui.PopID()
            end
            -- Below the last row is the top of the list too.
            local _, endY = ImGui.GetCursorScreenPos()
            local x, y = ImGui.GetMousePos()
            local x0, y0 = ImGui.GetWindowPos()
            local width, tall = ImGui.GetWindowSize()
            if dragged and y >= endY and y < y0 + tall and x >= x0 and x < x0 + width then landing = 0 end
            for row = #rows + 1, math.floor(height / rowHeight) do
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

    updateDrag()
    if run then run() end
end

return navmeshListUI
