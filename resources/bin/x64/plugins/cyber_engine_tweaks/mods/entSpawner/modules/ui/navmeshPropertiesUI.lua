---What can be set on a piece of navmesh: the Navmesh section of its properties, under the list.

local style = require("modules/ui/style")
local history = require("modules/utils/project/history")
local document = require("modules/utils/navmesh/navmeshDocument")
local navmeshData = require("modules/utils/navmesh/navmeshData")
local navmeshEditor = require("modules/utils/navmesh/navmeshEditor")
local options = require("modules/ui/navmeshSettingsUI")

local navmeshPropertiesUI = {}

---@param area integer
---@return string
function navmeshEditor.surfaceName(area)
    return options.surfaceLabels[options.indexOf(options.surfaceAreaIds, area) + 1]
end

---Changes something, as a step to undo.
---@param element navmeshElement
---@param run fun()
local function change(element, run)
    history.addAction(history.getElementChange(element))
    run()
    element:changed()
end

---A checkbox for a field of the shape or of every link.
local function toggle(element, field, label, tooltip)
    local parts = element.shape and { element.shape } or element.links
    local value, changed = ImGui.Checkbox(label .. "##navmesh_" .. field, parts[1][field] == true)
    if changed then
        change(element, function()
            for _, part in ipairs(parts) do part[field] = value end
        end)
    end
    style.tooltip(tooltip)
end

---A list to pick from, for a field of the shape or link.
local function choice(element, object, field, label, labels, values, tooltip)
    ImGui.SetNextItemWidth(150 * style.viewSize)
    local index, changed = ImGui.Combo(label .. "##navmesh_" .. field, options.indexOf(values, object[field]), labels, #labels)
    if changed then
        change(element, function() object[field] = values[index + 1] end)
    end
    style.tooltip(tooltip)
end

---The height of a floor in the air.
local function drawHeight(element)
    local before = navmeshEditor.heightOf(element.shape)
    ImGui.SetNextItemWidth(150 * style.viewSize)
    local height, changed = ImGui.SliderFloat("Height above the ground##navmeshHeight", before, 0, 30, "%.1f m")
    if ImGui.IsItemActivated() then history.addAction(history.getElementChange(element)) end
    if changed then
        local off = math.max(0, math.min(height, 30)) - before
        for _, point in ipairs(element.shape.points) do point.z = point.z + off end
        element:changed()
    end
    style.tooltip("How high the floor is. While editing, hold SHIFT and drag it up and down in the world.")
end

local function drawEditing(element)
    style.styledTextWrapped(element.shape
        and "Drag a corner to move it, a side to pull a new corner out of it, or the middle to move it all. Right click a corner to remove it. Hold CTRL to snap a corner to others and to edges, or SHIFT to move it up and down. CTRL-Z takes back the last change."
        or "Drag an end to move it. Hold SHIFT to move it up and down.", style.regularColor)

    local turning = navmeshEditor.turning and navmeshEditor.turning.mode
    if ImGui.Button(IconGlyphs.CheckBold .. " Keep##navmeshKeep") then
        navmeshEditor.acceptEdit()
        return
    end
    style.tooltip("Keep the changes\nENTER")
    ImGui.SameLine()
    if ImGui.Button(IconGlyphs.CloseThick .. " Undo##navmeshPutBack") then
        navmeshEditor.cancelEdit()
        return
    end
    style.tooltip("Put it back as it was\nESC")
    if not element.shape then return end

    ImGui.SameLine()
    local _, picked = style.toggleButton(IconGlyphs.RotateRight .. " Rotate##navmeshRotate", turning == "rotate")
    if picked then navmeshEditor.beginTurn("rotate") end
    style.tooltip("Turn it with the mouse: a click keeps it, a right click puts it back. CTRL turns in steps of 15 degrees.\nR")
    ImGui.SameLine()
    _, picked = style.toggleButton(IconGlyphs.Resize .. " Scale##navmeshScale", turning == "scale")
    if picked then navmeshEditor.beginTurn("scale") end
    style.tooltip("Size it with the mouse: a click keeps it, a right click puts it back.\nS")
end

---@param element navmeshElement
function navmeshPropertiesUI.draw(element)
    local editing = navmeshEditor.editing
    if editing and editing.element == element then
        drawEditing(element)
        return
    end

    if element:kind() == "removed" then
        style.styledTextWrapped("One of the game's own links, taken out. Hide or delete this to put it back.", style.regularColor)
        return
    end

    ImGui.BeginDisabled(editing ~= nil or element:isLocked())
    if ImGui.Button(IconGlyphs.Pencil .. " Edit##navmeshEdit") then
        navmeshEditor.beginEdit(element)
    end
    style.tooltip("Move its corners in the world.")

    local kind = element:kind()
    if kind == "floor" then
        choice(element, element.shape, "surface", "Surface", options.surfaceLabels, options.surfaceAreaIds, "What kind of ground it is.")
        if element.shape.surface == navmeshEditor.DRONES then
            drawHeight(element)
        else
            local existing = navmeshData.existingOf(element.shape)
            ImGui.SetNextItemWidth(150 * style.viewSize)
            local picked, changed = ImGui.Combo("Existing floor##navmeshExisting", existing, navmeshData.existingLabels, #navmeshData.existingLabels)
            if changed then
                change(element, function() navmeshData.setExisting(element.shape, picked) end)
            end
            style.tooltip(navmeshData.existingTooltips[existing + 1])
            if not navmeshData.onlyChanges(element.shape) then
                toggle(element, "shrink", "Keep a person's width from the outline", "On: the floor is pulled in by the width of a person.\nOff: NPCs can walk right up to the outline.")
            end
        end
    elseif kind == "cut" then
        toggle(element, "under", "Only the game's navmesh", "On: it takes away the game's own navmesh, and floor you drew in it stays.\nOff: it cuts floor you drew too.")
        if not element.shape.under then
            toggle(element, "gameTile", "Cut the game's navmesh", "On: it takes away the game's own navmesh, as well as floor you drew.\nOff: it only cuts floor you drew.")
        end
        toggle(element, "shrink", "Keep a person's width from the outline", "On: the cut-out is pushed out by the width of a person.\nOff: NPCs can walk right up to the outline.")
    elseif kind == "link" or kind == "door" then
        if kind == "link" then
            choice(element, element.links[1], "area", "Type", options.linkLabels, options.linkAreaIds, "What kind of way it is.")
        end
        toggle(element, "twoWay", "Both ways", "On: NPCs can take it in both directions.\nOff: only from its first end to its second, as for a drop.")
        toggle(element, "gameTile", "In the game's navmesh", "On: it joins two places the game already has navmesh.\nOff: it lives with floor you drew, so one of its ends has to be on that floor.")
    end
    ImGui.EndDisabled()

    for _, link in ipairs(element.links or {}) do
        local _, index = document.find(link)
        local issue = index and navmeshEditor.linkIssues[index]
        if issue then style.styledTextWrapped(IconGlyphs.AlertOutline .. " " .. issue, style.warnColor) end
    end
end

---What can be set on several pieces at once.
---@param entries navmeshElement[]
function navmeshPropertiesUI.drawGrouped(entries)
    local items, floors = {}, {}
    for _, element in ipairs(entries) do
        items[#items + 1] = { element = element, object = element.shape or element.links[1], kind = element:kind() }
        if element:kind() == "floor" then floors[#floors + 1] = element end
    end

    ImGui.BeginDisabled(navmeshEditor.editing ~= nil)
    ImGui.BeginDisabled(not navmeshEditor.canMerge(items))
    if ImGui.Button(IconGlyphs.VectorUnion .. " Merge into one##navmeshMerge") then navmeshEditor.merge(items) end
    ImGui.EndDisabled()
    style.tooltip("Make one floor of several floors, or one cut-out of several cut-outs. They have to overlap or share a side.\nCTRL-M", ImGuiHoveredFlags.AllowWhenDisabled)

    if #floors > 0 then
        ImGui.SetNextItemWidth(150 * style.viewSize)
        local index, changed = ImGui.Combo("Surface##navmeshSurfaces", options.indexOf(options.surfaceAreaIds, floors[1].shape.surface), options.surfaceLabels, #options.surfaceLabels)
        if changed then
            history.addAction(history.getMultiSelectChange(floors))
            for _, element in ipairs(floors) do
                element.shape.surface = options.surfaceAreaIds[index + 1]
                element:changed()
            end
        end
        style.tooltip("What kind of ground all " .. #floors .. " floors are.")
    end
    ImGui.EndDisabled()
end

return navmeshPropertiesUI
