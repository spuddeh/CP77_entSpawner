---Drawing navmesh by clicking in the world, from first person or editor mode's free camera.
---Floors and cut-outs are outlines clicked corner by corner, each corner at the height of what was
---clicked; a link is two clicks; Suggest measures the ground round a click. Every change is built
---into the running game's navmesh straight away.

local input = require("modules/utils/core/input")
local config = require("modules/utils/core/config")
local editor = require("modules/utils/editor/editor")
local overlay = require("modules/utils/navmesh/navmeshOverlay")
local colors = require("modules/utils/navmesh/navmeshColors")
local document = require("modules/utils/navmesh/navmeshDocument")
local builder = require("modules/utils/navmesh/navmeshBuilder")
local suggest = require("modules/utils/navmesh/navmeshSuggest")
local viewer = require("modules/utils/navmesh/navmeshViewer")
local walkTest = require("modules/utils/navmesh/navmeshWalkTest")
local settings = require("modules/utils/core/settings")
local style = require("modules/ui/style")

local navmeshEditor = {}

---Tools of the editor.
navmeshEditor.tools = { select = "select", floor = "floor", cut = "cut", link = "link", suggest = "suggest", walk = "walk", door = "door", ladder = "ladder" }

---Whether the viewport belongs to the navmesh editor.
navmeshEditor.enabled = false
---@type string One of `navmeshEditor.tools`.
navmeshEditor.tool = navmeshEditor.tools.select
---Whether the loaded navmesh is shown while the editor is on.
navmeshEditor.showLoaded = true
---Corners of the outline being drawn.
---@type table[]
navmeshEditor.pending = {}
---The first end of the link being drawn.
---@type table?
navmeshEditor.linkStart = nil
---What is selected: `{ shape = index, point = index? }` or `{ link = index, endName = "from"|"to"? }`.
---@type table?
navmeshEditor.selected = nil
---The world point under the cursor, nil off the viewport or over nothing.
---@type table?
navmeshEditor.cursor = nil

-- A corner or link end within this many pixels of the cursor is the one clicked.
local HANDLE_PICK_PIXELS = 12
-- Shapes are drawn this far above their points, so they do not sink into the ground they follow.
local LIFT = 0.05
-- Seconds between rebuilds while a corner is being dragged.
local DRAG_REBUILD_INTERVAL = 0.15
-- A click this close in height (metres) to a shape's corners counts as being on it.
local SHAPE_PICK_HEIGHT = 2

local PENDING_COLOR = { 0, 255, 178 }
local SELECTED_COLOR = { 255, 255, 255 }
-- A link that does nothing because an end has no navmesh in reach.
local DEAD_LINK_COLOR = { 255, 64, 64 }

---What is wrong with each link, by its index in the file: an end with no navmesh in reach does
---nothing in game and gives no error. Checked after every build.
---@type table<integer, string>
navmeshEditor.linkIssues = {}

-- Links further than this (metres) from the player are not checked.
local LINK_CHECK_RANGE = 120
-- How far up or down (metres) a link's end finds navmesh: the height a person steps.
local LINK_REACH_HEIGHT = 0.6

---Whether a link's end has navmesh within the link's radius.
local function endLands(point, radius)
    return Game.GetAINavigationSystem():IsPointOnNavmesh(GetPlayer(), Vector4.new(point.x, point.y, point.z, 1),
        Vector4.new(radius, radius, LINK_REACH_HEIGHT, 1)) == true
end

---Checks every link of the file against the navmesh as it is now.
function navmeshEditor.checkLinks()
    local issues = {}
    local here = GetPlayer():GetWorldPosition()
    for index, link in ipairs(document.links) do
        local radius = link.radius or 0.5
        -- Navmesh is only loaded near the player: a link further off cannot be judged from here.
        local near = math.sqrt((link.from.x - here.x) ^ 2 + (link.from.y - here.y) ^ 2) <= LINK_CHECK_RANGE
        local from, to = endLands(link.from, radius), endLands(link.to, radius)
        if not near then
            issues[index] = nil
        elseif not from and not to then
            issues[index] = string.format("Neither end has navmesh within %.1f m, so this link does nothing.", radius)
        elseif not from or not to then
            issues[index] = string.format("Its %s end has no navmesh within %.1f m, so this link does nothing. Move that end onto or next to navmesh.",
                from and "second" or "first", radius)
        end
    end
    navmeshEditor.linkIssues = issues
end

---The tools in toolbar order, with what each one's clicks do.
navmeshEditor.toolList = {
    { id = "door", icon = "DoorOpen", label = "Door",
      hint = "Click a door. It gets the link the game gives its own doors, in the middle of the doorway, so NPCs can walk through and the door opens for them. Right click removes the last one." },
    { id = "ladder", icon = "Ladder", label = "Ladder",
      hint = "Click the ground where an NPC stands to start climbing, facing the ladder, then the floor at the top where it steps off. It places the game's two ladder links: one up, one down. Right click undoes the first click, or removes the last ladder." },
    { id = "floor", icon = "VectorPolygon", label = "Floor",
      hint = "Click the corners of a floor. Right click undoes the last corner. Enter, or a click on the first corner, finishes." },
    { id = "cut", icon = "ContentCut", label = "Cut-out",
      hint = "Click the corners of an area NPCs should not walk: it is cut out of the game's navmesh and out of floor you drew. Right click undoes the last corner. Enter, or a click on the first corner, finishes." },
    { id = "link", icon = "TransitConnectionVariant", label = "Link",
      hint = "Click where the link starts, then where it ends: either side of a doorway, the top and bottom of a ladder or a drop. Right click undoes the first click." },
    { id = "walk", icon = "Walk", label = "Test walk",
      hint = "Click where an NPC should start, then where it should go. It is spawned, sent, watched and removed, and you are told whether it got there. Right click stops the test or clears the first click." },
    { id = "select", icon = "CursorDefault", label = "Edit",
      hint = "Click a shape, a corner or a link end. Drag a corner to move it. Delete removes it. Right click clears the selection." }
}

local dragging = false
local toolbarHovered = false
-- Set when the editor turns on: the toolbar is put back clear of World Builder's window.
local placeToolbar = 0
local dragRebuildAt = 0
local builtRevision = -1
local builtAt = nil
local retryAt = 0
-- Seconds between checks of whether the file needs building again, and how far (metres) the
-- player moves before it is.
local RETRY_SECONDS, REBUILD_DISTANCE = 3, 25
local opened = false

---@return boolean
function navmeshEditor.isActive()
    return navmeshEditor.enabled
end

---Turns the navmesh editor on or off. It works from first person and from editor mode's free
---camera alike.
---@param state boolean
function navmeshEditor.setEnabled(state)
    navmeshEditor.enabled = state == true
    placeToolbar = navmeshEditor.enabled and 2 or 0
    navmeshEditor.pending = {}
    navmeshEditor.linkStart = nil
    dragging = false
    suggest.cancel()
end

---@param tool string One of `navmeshEditor.tools`.
function navmeshEditor.setTool(tool)
    navmeshEditor.tool = tool
    navmeshEditor.toolStatus = ""
    navmeshEditor.pending = {}
    navmeshEditor.linkStart = nil
    navmeshEditor.walkStart = nil
    navmeshEditor.ladderStart = nil
    dragging = false
    suggest.cancel()
end

---Finishes the outline being drawn, when it has at least three corners.
function navmeshEditor.commitPending()
    if #navmeshEditor.pending < 3 then return end

    local kind = navmeshEditor.tool == navmeshEditor.tools.cut and "cut" or "floor"
    local index = document.addShape(kind, navmeshEditor.pending, settings.navmeshNewSurface, settings.navmeshNewShrink)
    -- A cut-out takes away whatever navmesh is there, the game's own included.
    if kind == "cut" then
        document.shapes[index].gameTile = true
    end
    navmeshEditor.pending = {}
    navmeshEditor.selected = { shape = index }
end

---Removes what is selected: one corner of a shape with more than three, else the whole shape or link.
function navmeshEditor.deleteSelected()
    local selected = navmeshEditor.selected
    if not selected then return end

    if selected.link then
        document.removeLink(selected.link)
    elseif selected.shape then
        local shape = document.shapes[selected.shape]
        if shape and selected.point and #shape.points > 3 then
            table.remove(shape.points, selected.point)
            document.touch()
            navmeshEditor.selected = { shape = selected.shape }
            return
        end
        document.removeShape(selected.shape)
    end

    navmeshEditor.selected = nil
end

local function pixelDistance(ctx, point, mouseX, mouseY)
    local sx, sy = overlay.project(ctx, point.x, point.y, point.z)
    if not sx then return math.huge end

    return math.sqrt((sx - mouseX) ^ 2 + (sy - mouseY) ^ 2)
end

---Whether a point is inside a shape's outline seen from above, at about its height.
local function insideShape(shape, point)
    local inside, height = false, 0
    local count = #shape.points

    for i = 1, count do
        local a, b = shape.points[i], shape.points[i % count + 1]
        height = height + a.z / count
        if (a.y > point.y) ~= (b.y > point.y) and point.x < (b.x - a.x) * (point.y - a.y) / (b.y - a.y) + a.x then
            inside = not inside
        end
    end

    return inside and math.abs(height - point.z) <= SHAPE_PICK_HEIGHT
end

---What the cursor is on: the nearest corner or link end within reach, else the shape under it.
---@return table? selection
local function pick(ctx, mouseX, mouseY)
    local best, bestDistance = nil, HANDLE_PICK_PIXELS

    for shapeIndex, shape in ipairs(document.shapes) do
        for pointIndex, point in ipairs(shape.points) do
            local distance = pixelDistance(ctx, point, mouseX, mouseY)
            if distance < bestDistance then
                best, bestDistance = { shape = shapeIndex, point = pointIndex }, distance
            end
        end
    end

    for linkIndex, link in ipairs(document.links) do
        for _, endName in ipairs({ "from", "to" }) do
            local distance = pixelDistance(ctx, link[endName], mouseX, mouseY)
            if distance < bestDistance then
                best, bestDistance = { link = linkIndex, endName = endName }, distance
            end
        end
    end

    if best or not navmeshEditor.cursor then return best end

    for shapeIndex, shape in ipairs(document.shapes) do
        if insideShape(shape, navmeshEditor.cursor) then
            return { shape = shapeIndex }
        end
    end

    return nil
end

---The point the selection names, when it names one.
---@return table? point
local function selectedPoint()
    local selected = navmeshEditor.selected
    if not selected then return nil end

    if selected.shape and selected.point and document.shapes[selected.shape] then
        return document.shapes[selected.shape].points[selected.point]
    end
    if selected.link and selected.endName and document.links[selected.link] then
        return document.links[selected.link][selected.endName]
    end

    return nil
end

local function updateOutlineTool(ctx, clicked, undo, mouseX, mouseY)
    local pending = navmeshEditor.pending

    if undo then
        table.remove(pending)
    end

    if clicked and navmeshEditor.cursor then
        -- A click back on the first corner closes the outline.
        if #pending >= 3 and pixelDistance(ctx, pending[1], mouseX, mouseY) <= HANDLE_PICK_PIXELS then
            navmeshEditor.commitPending()
        else
            table.insert(pending, navmeshEditor.cursor)
        end
    end

    if ImGui.IsKeyPressed(ImGuiKey.Enter, false) then
        navmeshEditor.commitPending()
    elseif ImGui.IsKeyPressed(ImGuiKey.Backspace, false) then
        table.remove(pending)
    elseif ImGui.IsKeyPressed(ImGuiKey.Escape, false) then
        navmeshEditor.pending = {}
    end
end

---Whether a point stands on floor built from the file. A game tile this tool has edited reads as
---the tool's too, but it is still the game's floor, on layer 0; built floor is on a layer above.
local function onDrawnFloor(point)
    local text = Game.WBNavProbe(Vector4.new(point.x, point.y, point.z, 1), 0)
    return text:find("  tool  ", 1, true) ~= nil and text:find("layer 0  ", 1, true) == nil
end

local function updateLinkTool(clicked, undo)
    if undo then
        navmeshEditor.linkStart = nil
    end

    if clicked and navmeshEditor.cursor then
        if not navmeshEditor.linkStart then
            navmeshEditor.linkStart = navmeshEditor.cursor
        else
            -- A link with neither end on drawn floor has no tile of this file to live in: it goes
            -- into the game's own, as the game's links do.
            local start, finish = navmeshEditor.linkStart, navmeshEditor.cursor
            local index = document.addLink(start, finish, settings.navmeshNewTwoWay, settings.navmeshNewLinkArea,
                not (onDrawnFloor(start) or onDrawnFloor(finish)))
            navmeshEditor.linkStart = nil
            navmeshEditor.selected = { link = index }
        end
    end

    if ImGui.IsKeyPressed(ImGuiKey.Escape, false) then
        navmeshEditor.linkStart = nil
    end
end

---One line from the tool in use about what the last click did.
navmeshEditor.toolStatus = ""

-- Where each kind of door's link sits, from the game's own doors: keyed by the door template's
-- hash, { right, forward, up, length, name } in the door's axes and metres.
local doorTable = nil
-- A door further than this (metres) from the click is not the one meant.
local DOOR_PICK = 3
-- How far (metres) each side of a door a path is asked for, to see whether it is already joined.
local DOOR_PROBE = 1.2
-- The game's door link: this long when the door's kind is not known, this radius, area Door.
local DOOR_LENGTH, DOOR_RADIUS, DOOR_AREA = 0.4, 1, 10

local function doorKinds()
    if not doorTable then
        doorTable = config.loadFile("data/static/navmesh_doors.json")
    end
    return doorTable
end

---The door nearest a point, within DOOR_PICK.
local function doorNear(point)
    local best, bestDistance = nil, DOOR_PICK
    for _, entity in ipairs(GetPlayer():GetEntitiesAroundObject(80)) do
        if entity:IsA("Door") then
            local position = entity:GetWorldPosition()
            local distance = math.sqrt((position.x - point.x) ^ 2 + (position.y - point.y) ^ 2 + (position.z - point.z) ^ 2)
            if distance < bestDistance then best, bestDistance = entity, distance end
        end
    end
    return best
end

---The NodeRef of the World Builder element that stands where a door entity is, "" when the door
---is not one of World Builder's or has none.
local function doorNodeRef(origin)
    for _, entry in pairs(editor.spawnedUI.paths) do
        local spawnable = entry.ref and entry.ref.spawnable
        local position = spawnable and spawnable.position
        if position and type(spawnable.nodeRef) == "string" and spawnable.nodeRef ~= ""
            and math.abs(position.x - origin.x) < 0.1 and math.abs(position.y - origin.y) < 0.1 and math.abs(position.z - origin.z) < 0.1 then
            return spawnable.nodeRef
        end
    end
    return ""
end

---The id a door looks its link up by. The door's entity names the link `~/../offMeshConnection`:
---the door's own NodeRef with its last part replaced. The id is that path's hash.
---@param nodeRef string The door's NodeRef.
---@return string id Decimal.
local function doorLinkId(nodeRef)
    local parent = nodeRef:match("^(.*)/[^/]*$") or nodeRef
    return (tostring(FNV1a64(parent .. "/offMeshConnection")):gsub("ULL$", ""))
end

local function updateDoorTool(clicked, undo)
    if undo then
        for index = #document.links, 1, -1 do
            if document.links[index].door then
                document.removeLink(index)
                navmeshEditor.selected = nil
                navmeshEditor.toolStatus = "Removed the last door link."
                return
            end
        end
        return
    end
    if not clicked or not navmeshEditor.cursor then return end

    local door = doorNear(navmeshEditor.cursor)
    if not door then
        navmeshEditor.toolStatus = string.format("No door within %d m of that click.", DOOR_PICK)
        return
    end

    local origin, forward, right = door:GetWorldPosition(), door:GetWorldForward(), door:GetWorldRight()
    local template = door:GetTemplatePath()
    local hash = tostring(template.resource and template.resource.hash or template.hash):gsub("ULL$", "")
    local kind = doorKinds()[hash]
    local offRight, offForward, offUp, length = 0, 0, 0, DOOR_LENGTH
    if kind then offRight, offForward, offUp, length = kind[1], kind[2], kind[3], kind[4] end

    local cx = origin.x + right.x * offRight + forward.x * offForward
    local cy = origin.y + right.y * offRight + forward.y * offForward
    local z = origin.z + offUp

    local player = GetPlayer()
    local front = Vector4.new(cx + forward.x * DOOR_PROBE, cy + forward.y * DOOR_PROBE, z, 1)
    local back = Vector4.new(cx - forward.x * DOOR_PROBE, cy - forward.y * DOOR_PROBE, z, 1)
    if AINavigationSystem.HasPathFromAtoB(player, front, back) then
        navmeshEditor.toolStatus = "NPCs can already get through this door, so nothing was added."
        return
    end

    local from = { x = cx + forward.x * length / 2, y = cy + forward.y * length / 2, z = z }
    local to = { x = cx - forward.x * length / 2, y = cy - forward.y * length / 2, z = z }
    local index = document.addLink(from, to, true, DOOR_AREA, not (onDrawnFloor(front) or onDrawnFloor(back)))
    local link = document.links[index]
    link.radius = DOOR_RADIUS
    link.door = true
    navmeshEditor.selected = { link = index }

    local notes = { kind and string.format("Door link added (%s).", kind[5])
        or "Door link added at the door's origin. This kind of door is not one the tool knows, so check the link sits in the doorway." }

    -- The door only switches its link when the link carries the id the door looks for.
    local nodeRef = doorNodeRef(origin)
    if nodeRef == "" then
        table.insert(notes, "This door has no NodeRef in World Builder, so the link stays on when the door is locked. Give the door a NodeRef and place the link again to tie them together.")
    else
        link.id = doorLinkId(nodeRef)
        local shared = false
        for other, existing in ipairs(document.links) do
            shared = shared or (other ~= index and existing.id == link.id)
        end
        table.insert(notes, shared
            and "Another door's link has the same id, because the two doors' NodeRefs share everything but the last part. Each would switch both links: put each door under its own name in its NodeRef."
            or "The link is tied to this door: locking the door closes it.")
    end
    document.touch()
    navmeshEditor.toolStatus = table.concat(notes, " ")
end

---The first click of a ladder: where the climb starts.
---@type table?
navmeshEditor.ladderStart = nil

-- A ladder as the game lays one out, in metres. The ladder stands LADDER_FOOT in front of where
-- the climber starts. The way up ends LADDER_TOP beyond it; the way down starts LADDER_TOP_DOWN
-- beyond it and ends LADDER_FOOT_DOWN in front of it.
local LADDER_FOOT, LADDER_TOP, LADDER_TOP_DOWN, LADDER_FOOT_DOWN = 0.4, 0.74, 1.2, 0.45
-- The animation's node sits this far under the ground for the way up and over it for the way down.
local LADDER_NODE_UP, LADDER_NODE_DOWN = -0.7, 0.3
local LADDER_AREA = 11
local LADDER_TAGS = { "Ladder", "CrowdNotAllowed" }
-- A ladder shorter than this (metres) is a step, not a ladder.
local LADDER_MIN_HEIGHT = 1.5

local function addLadder(bottom, top)
    local dx, dy = top.x - bottom.x, top.y - bottom.y
    local length = math.sqrt(dx * dx + dy * dy)
    local height = top.z - bottom.z
    if height < LADDER_MIN_HEIGHT then
        navmeshEditor.toolStatus = string.format("The second click is only %.1f m above the first. Click the bottom first, then the floor at the top.", height)
        return
    end
    if length < 0.2 then
        navmeshEditor.toolStatus = "The two clicks are straight above each other, so the ladder has no direction. Click the top a step beyond the ladder."
        return
    end

    local fx, fy = dx / length, dy / length
    local yaw = math.deg(math.atan2(-fx, fy))
    -- The ladder itself, on plan.
    local lx, ly = bottom.x + fx * LADDER_FOOT, bottom.y + fy * LADDER_FOOT

    local pair = 1
    for _, link in ipairs(document.links) do pair = math.max(pair, (link.pair or 0) + 1) end

    local function add(from, to, smartObject, nodeZ, trajectory)
        local index = document.addLink(from, to, false, LADDER_AREA, true)
        local link = document.links[index]
        link.radius = 1
        link.polyFlags = 0
        link.tags = LADDER_TAGS
        link.smartObject = smartObject
        link.linkType = "Ladder"
        link.node = { x = lx, y = ly, z = nodeZ, yaw = yaw }
        link.trajectory = trajectory
        link.pair = pair
        return index
    end

    add(bottom, { x = lx + fx * LADDER_TOP, y = ly + fy * LADDER_TOP, z = top.z },
        "ladder_up", bottom.z + LADDER_NODE_UP, { 0, 0, 1.1, 0, 0, math.max(1.15, height - 0.9) })
    local last = add({ x = lx + fx * LADDER_TOP_DOWN, y = ly + fy * LADDER_TOP_DOWN, z = top.z + 0.05 },
        { x = lx - fx * LADDER_FOOT_DOWN, y = ly - fy * LADDER_FOOT_DOWN, z = bottom.z },
        "ladder_down", bottom.z + LADDER_NODE_DOWN, { 0, 0, math.max(0.1, height - 1.85), 0, 0, 0.1 })

    document.touch()
    navmeshEditor.selected = { link = last }
    navmeshEditor.toolStatus = string.format("Ladder added: %.1f m high, a link up and a link down. NPCs only use a ladder after an export and a restart: the game turns ladder, climb and jump links on when it loads them from a file.%s", height,
        math.abs(length - (LADDER_FOOT + LADDER_TOP)) > 0.7
            and string.format(" The game's ladders have their two ends about %.1f m apart on plan; these clicks were %.1f m apart, so the top end was put where the game would put it.", LADDER_FOOT + LADDER_TOP, length)
            or "")
end

---Places a ladder between a bottom and a top point, as the Ladder tool's two clicks do.
navmeshEditor.addLadder = addLadder

local function updateLadderTool(clicked, undo)
    if undo then
        if navmeshEditor.ladderStart then
            navmeshEditor.ladderStart = nil
            return
        end
        -- The last ladder: every link of the highest pair.
        local pair = 0
        for _, link in ipairs(document.links) do
            if link.linkType == "Ladder" then pair = math.max(pair, link.pair or 0) end
        end
        if pair > 0 then
            for index = #document.links, 1, -1 do
                if document.links[index].pair == pair then table.remove(document.links, index) end
            end
            document.touch()
            navmeshEditor.selected = nil
            navmeshEditor.toolStatus = "Removed the last ladder."
        end
        return
    end
    if not clicked or not navmeshEditor.cursor then return end

    if not navmeshEditor.ladderStart then
        navmeshEditor.ladderStart = navmeshEditor.cursor
        navmeshEditor.toolStatus = "Now click the floor at the top, where the NPC steps off."
    else
        addLadder(navmeshEditor.ladderStart, navmeshEditor.cursor)
        navmeshEditor.ladderStart = nil
    end
end

---The first click of a walk test.
---@type table?
navmeshEditor.walkStart = nil

-- How far (metres) a clicked point may be from navmesh and still start or end a walk test.
local WALK_SNAP = 1

local function updateWalkTool(clicked, undo)
    if undo then
        if walkTest.running then walkTest.cancel() end
        navmeshEditor.walkStart = nil
        return
    end
    if not clicked or not navmeshEditor.cursor or walkTest.running then return end

    local point = navmeshEditor.cursor
    if not endLands(point, WALK_SNAP) then
        walkTest.status = string.format("That spot has no navmesh within %d m, so an NPC cannot stand there. Click on or beside navmesh.", WALK_SNAP)
        return
    end

    if not navmeshEditor.walkStart then
        navmeshEditor.walkStart = point
        walkTest.status = "Now click where the NPC should go."
    else
        walkTest.start(navmeshEditor.walkStart, point, false)
        navmeshEditor.walkStart = nil
    end
end

local function updateSuggestTool(clicked, undo)
    if clicked and navmeshEditor.cursor and not suggest.running then
        suggest.start(navmeshEditor.cursor)
    elseif undo then
        if suggest.running then
            suggest.cancel()
        elseif document.removeLastBatch() then
            navmeshEditor.selected = nil
            suggest.status = "Removed the last suggestion."
        end
    end
end

---After an end of a ladder link was moved: lays the whole ladder out again from that link's two
---ends, so its other link, its animation path and its node follow.
local function relayLadder()
    local selected = navmeshEditor.selected
    local link = selected and selected.link and document.links[selected.link]
    if not link or link.linkType ~= "Ladder" or not link.pair then return end

    -- The way up runs bottom to top, the way down top to bottom.
    local bottom, top = link.from, link.to
    if link.smartObject == "ladder_down" then bottom, top = link.to, link.from end
    bottom, top = { x = bottom.x, y = bottom.y, z = bottom.z }, { x = top.x, y = top.y, z = top.z }

    for index = #document.links, 1, -1 do
        if document.links[index].pair == link.pair then table.remove(document.links, index) end
    end
    navmeshEditor.selected = nil
    navmeshEditor.addLadder(bottom, top)
end

local function updateSelectTool(ctx, clicked, undo, mouseX, mouseY)
    if undo then
        navmeshEditor.selected = nil
    end

    if clicked then
        navmeshEditor.selected = pick(ctx, mouseX, mouseY)
        dragging = selectedPoint() ~= nil
    end

    if dragging then
        local point = selectedPoint()
        if not point or not ImGui.IsMouseDown(ImGuiMouseButton.Left) then
            dragging = false
            relayLadder()
            document.touch()
        elseif navmeshEditor.cursor then
            point.x, point.y, point.z = navmeshEditor.cursor.x, navmeshEditor.cursor.y, navmeshEditor.cursor.z
            if os.clock() >= dragRebuildAt then
                document.touch()
                dragRebuildAt = os.clock() + DRAG_REBUILD_INTERVAL
            end
        end
    end

    if ImGui.IsKeyPressed(ImGuiKey.Delete, false) then
        navmeshEditor.deleteSelected()
    elseif ImGui.IsKeyPressed(ImGuiKey.Escape, false) then
        navmeshEditor.selected = nil
    end
end

---Reads the cursor and the mouse for the current tool.
local function update()
    local hovered = input.context.viewport.hovered == true and not toolbarHovered
    navmeshEditor.cursor = nil

    if hovered then
        local hit = editor.getCursorSceneHit(nil, true)
        if hit and hit.hit and hit.result and hit.result.position then
            local position = hit.result.position
            navmeshEditor.cursor = { x = position.x, y = position.y, z = position.z }
        end
    end

    local ctx = overlay.begin(1, 2)
    if not ctx then return end

    local mouseX, mouseY = ImGui.GetMousePos()
    local free = hovered and not input.isUIInputActive()
    local clicked = free and ImGui.IsMouseClicked(ImGuiMouseButton.Left)
    local undo = free and ImGui.IsMouseClicked(ImGuiMouseButton.Right)

    if not hovered and not dragging then return end

    if navmeshEditor.tool == navmeshEditor.tools.link then
        updateLinkTool(clicked, undo)
    elseif navmeshEditor.tool == navmeshEditor.tools.select then
        updateSelectTool(ctx, clicked, undo, mouseX, mouseY)
    elseif navmeshEditor.tool == navmeshEditor.tools.suggest then
        updateSuggestTool(clicked, undo)
    elseif navmeshEditor.tool == navmeshEditor.tools.walk then
        updateWalkTool(clicked, undo)
    elseif navmeshEditor.tool == navmeshEditor.tools.door then
        updateDoorTool(clicked, undo)
    elseif navmeshEditor.tool == navmeshEditor.tools.ladder then
        updateLadderTool(clicked, undo)
    else
        updateOutlineTool(ctx, clicked, undo, mouseX, mouseY)
    end
end

---The bar of tools at the top of the screen, with the way out of the editor on it.
local function drawToolbar()
    if placeToolbar > 0 then
        -- Centred over the part of the screen World Builder's own window leaves free, whichever
        -- side of it that is. Done on two frames: the first has no size to centre by yet.
        placeToolbar = placeToolbar - 1
        local width = GetDisplayResolution()
        local left, right = 0, width
        local panel = editor.baseUI and editor.baseUI.mainWindowPosition
        if panel and settings.mainWindowWidth then
            local panelLeft, panelRight = panel[1], panel[1] + settings.mainWindowWidth
            if panelLeft > width - panelRight then right = panelLeft else left = panelRight end
        end
        ImGui.SetNextWindowPos((left + right) / 2, 40 * style.viewSize, ImGuiCond.Always, 0.5, 0)
    end

    toolbarHovered = false
    if ImGui.Begin("Navmesh editor##wbNavmeshToolbar", ImGuiWindowFlags.AlwaysAutoResize + ImGuiWindowFlags.NoCollapse) then
        toolbarHovered = ImGui.IsWindowHovered(ImGuiHoveredFlags.ChildWindows + ImGuiHoveredFlags.AllowWhenBlockedByActiveItem)

        local hint = ""
        for _, tool in ipairs(navmeshEditor.toolList) do
            local _, picked = style.toggleButton(IconGlyphs[tool.icon] .. " " .. tool.label .. "##wbNavmeshTool", navmeshEditor.tool == tool.id)
            if picked then
                navmeshEditor.setTool(tool.id)
            end
            style.tooltip(tool.hint)
            ImGui.SameLine()
            if navmeshEditor.tool == tool.id then hint = tool.hint end
        end

        local _, camera = style.toggleButton(IconGlyphs.CameraControl .. " Free camera##wbNavmeshCamera", editor.active)
        if camera then
            editor.toggle(not editor.active)
        end
        style.tooltip("On: fly round with World Builder's editor camera.\nOff: draw from first person, where V stands.")
        ImGui.SameLine()

        local _, shown = style.toggleButton(IconGlyphs.EyeOutline .. " Show navmesh##wbNavmeshShow", navmeshEditor.showLoaded)
        if shown then
            navmeshEditor.showLoaded = not navmeshEditor.showLoaded
        end
        style.tooltip("Draw the navmesh the game has loaded round you, so the gaps are easy to see. What you drew is always drawn.")
        ImGui.SameLine()

        if ImGui.Button(IconGlyphs.ExitToApp .. " Exit##wbNavmeshExit") then
            navmeshEditor.setEnabled(false)
        end
        style.tooltip("Leave the navmesh editor. What you drew stays, saved and built.")

        style.styledTextWrapped(hint, style.mutedColor)
        if (navmeshEditor.tool == navmeshEditor.tools.door or navmeshEditor.tool == navmeshEditor.tools.ladder) and navmeshEditor.toolStatus ~= "" then
            style.styledTextWrapped(navmeshEditor.toolStatus, style.regularColor)
        end
        if navmeshEditor.tool == navmeshEditor.tools.walk and walkTest.last then
            ImGui.BeginDisabled(walkTest.running)
            if ImGui.Button(IconGlyphs.Replay .. " Replay##wbNavmeshReplay") then
                walkTest.replay()
            end
            ImGui.EndDisabled()
            style.tooltip("Run the last test again, between the same two points. Use it after changing the navmesh to see what the change did.", ImGuiHoveredFlags.AllowWhenDisabled)
        end
        if navmeshEditor.tool == navmeshEditor.tools.walk and walkTest.status ~= "" then
            local failed = walkTest.last and not walkTest.running and walkTest.last.outcome ~= "arrived"
            style.styledTextWrapped(walkTest.status, failed and style.warnColor or style.regularColor)
        end
        if navmeshEditor.tool == navmeshEditor.tools.suggest and suggest.status ~= "" then
            style.styledTextWrapped(suggest.status, style.regularColor)
        end
    end
    ImGui.End()
end

---Line pairs round a list of points, closed when `closed` is set.
local function outline(points, closed)
    local flat = {}
    local count = #points

    for i = 1, closed and count or count - 1 do
        local a, b = points[i], points[i % count + 1]
        local n = #flat
        flat[n + 1], flat[n + 2], flat[n + 3], flat[n + 4], flat[n + 5], flat[n + 6] = a.x, a.y, a.z + LIFT, b.x, b.y, b.z + LIFT
    end

    return flat
end

local function drawDocument(ctx)
    local selected = navmeshEditor.selected

    for shapeIndex, shape in ipairs(document.shapes) do
        local rgb = shape.kind == "cut" and colors.get("cutOut") or colors.surface(shape.surface)
        local isSelected = selected ~= nil and selected.shape == shapeIndex

        overlay.lines(ctx, outline(shape.points, true), rgb, 255, isSelected and 3 or 2)
        for pointIndex, point in ipairs(shape.points) do
            local ring = isSelected and (selected.point == nil or selected.point == pointIndex) and SELECTED_COLOR or nil
            overlay.dot(ctx, point.x, point.y, point.z + LIFT, rgb, 4, ring)
        end
    end

    for linkIndex, link in ipairs(document.links) do
        local rgb = navmeshEditor.linkIssues[linkIndex] and DEAD_LINK_COLOR or colors.get("link")
        local isSelected = selected ~= nil and selected.link == linkIndex

        overlay.lines(ctx, outline({ link.from, link.to }, false), rgb, 255, isSelected and 3 or 2)
        overlay.dot(ctx, link.from.x, link.from.y, link.from.z + LIFT, rgb, 4, isSelected and SELECTED_COLOR or nil)
        overlay.dot(ctx, link.to.x, link.to.y, link.to.z + LIFT, rgb, 4, isSelected and SELECTED_COLOR or nil)
    end
end

local WALKED_COLOR = { 90, 220, 255 }

---The walk test's marks: the first click, and the way the NPC went on the last test.
local function drawWalk(ctx)
    local foot = navmeshEditor.ladderStart
    if foot then
        overlay.dot(ctx, foot.x, foot.y, foot.z + LIFT, PENDING_COLOR, 6, SELECTED_COLOR)
        if navmeshEditor.cursor then
            overlay.lines(ctx, outline({ foot, navmeshEditor.cursor }, false), PENDING_COLOR, 255, 2)
        end
    end

    local start = navmeshEditor.walkStart
    if start then
        overlay.dot(ctx, start.x, start.y, start.z + LIFT, WALKED_COLOR, 6, SELECTED_COLOR)
        if navmeshEditor.cursor then
            overlay.lines(ctx, outline({ start, navmeshEditor.cursor }, false), WALKED_COLOR, 255, 2)
        end
    end

    local last = walkTest.last
    if last and navmeshEditor.tool == navmeshEditor.tools.walk then
        if #last.samples >= 2 then
            overlay.lines(ctx, outline(last.samples, false), WALKED_COLOR, 255, 3)
        end
        overlay.dot(ctx, last.from.x, last.from.y, last.from.z + LIFT, WALKED_COLOR, 5, SELECTED_COLOR)
        overlay.dot(ctx, last.to.x, last.to.y, last.to.z + LIFT, last.outcome == "arrived" and PENDING_COLOR or DEAD_LINK_COLOR, 6, SELECTED_COLOR)
    end
end

local function drawPending(ctx)
    local cursor = navmeshEditor.cursor
    local pending = navmeshEditor.pending

    if #pending > 0 then
        local points = {}
        for _, point in ipairs(pending) do table.insert(points, point) end
        -- The edge to the cursor, and back to the first corner once the outline could close.
        if cursor then table.insert(points, cursor) end

        overlay.lines(ctx, outline(points, #points >= 3), PENDING_COLOR, 255, 2)
        for index, point in ipairs(pending) do
            overlay.dot(ctx, point.x, point.y, point.z + LIFT, PENDING_COLOR, index == 1 and 6 or 4, index == 1 and SELECTED_COLOR or nil)
        end
    end

    if navmeshEditor.linkStart then
        local start = navmeshEditor.linkStart
        if cursor then
            overlay.lines(ctx, outline({ start, cursor }, false), PENDING_COLOR, 255, 2)
        end
        overlay.dot(ctx, start.x, start.y, start.z + LIFT, PENDING_COLOR, 5, SELECTED_COLOR)
    end

    if cursor and navmeshEditor.tool ~= navmeshEditor.tools.select then
        overlay.dot(ctx, cursor.x, cursor.y, cursor.z + LIFT, PENDING_COLOR, 3, nil)
    end
end

---Called every frame in the world. Builds a changed file into the game's navmesh, and while the
---editor is on draws the file and, with the CET overlay open, takes the mouse.
---@param overlayOpen boolean Whether the CET overlay is open.
local function frame(overlayOpen)
    if not opened then
        -- The file is read on the first frame in the world, so what was drawn last session is built again.
        opened = true
        document.open(document.name)
    end

    document.tick()
    suggest.tick()
    walkTest.tick()

    -- The game's tiles come and go as the player moves, and a link can only be put in one that is
    -- loaded: a build that could not place everything is tried again, and so is one made far from here.
    local now = os.clock()
    if builtRevision == document.revision and now >= retryAt and #document.links > 0 then
        retryAt = now + RETRY_SECONDS
        local position = GetPlayer():GetWorldPosition()
        local moved = builtAt and math.sqrt((position.x - builtAt.x) ^ 2 + (position.y - builtAt.y) ^ 2) or 0
        if (builder.last and not builder.last.ok) or moved > REBUILD_DISTANCE then
            builtRevision = -1
        end
    end

    if document.revision ~= builtRevision and builder.available() then
        builtRevision = document.revision
        local position = GetPlayer():GetWorldPosition()
        builtAt = { x = position.x, y = position.y }
        if #document.shapes > 0 or #document.links > 0 or builder.last then
            builder.build(document)
            if navmeshEditor.onBuilt then navmeshEditor.onBuilt() end
        end
        navmeshEditor.checkLinks()
    end

    viewer.forceShown = navmeshEditor.enabled and navmeshEditor.showLoaded
    if not navmeshEditor.enabled then return end

    if overlayOpen then
        drawToolbar()
        if navmeshEditor.enabled then update() end
    else
        navmeshEditor.cursor = nil
    end

    local ctx = overlay.begin(1e6, 2e6)
    if not ctx then return end

    drawDocument(ctx)
    drawPending(ctx)
    drawWalk(ctx)
    overlay.finish(ctx)
end

---Runs the editor for one frame. An error in it turns the editor off instead of stopping every
---World Builder draw after it.
---@param overlayOpen boolean Whether the CET overlay is open.
function navmeshEditor.onDraw(overlayOpen)
    local ok, err = pcall(frame, overlayOpen)
    if not ok then
        navmeshEditor.enabled = false
        viewer.forceShown = false
        suggest.cancel()
        suggest.status = "The navmesh editor stopped on an error: " .. tostring(err)
        print("[World Builder] navmesh editor: " .. tostring(err))
    end
end

editor.viewportTool = navmeshEditor

return navmeshEditor
