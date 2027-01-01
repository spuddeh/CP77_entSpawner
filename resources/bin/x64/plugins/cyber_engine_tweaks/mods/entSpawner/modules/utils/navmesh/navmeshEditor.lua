---Drawing navmesh by clicking in the world, from first person or editor mode's free camera.
---Floors and cut-outs are outlines clicked corner by corner, each corner at the height of what was
---clicked; a link is two clicks; Scan suggests changes to accept or reject. Every change is built
---into the running game's navmesh straight away.

local input = require("modules/utils/core/input")
local editor = require("modules/utils/editor/editor")
local overlay = require("modules/utils/navmesh/navmeshOverlay")
local colors = require("modules/utils/navmesh/navmeshColors")
local document = require("modules/utils/navmesh/navmeshDocument")
local navmeshData = require("modules/utils/navmesh/navmeshData")
local builder = require("modules/utils/navmesh/navmeshBuilder")
local scan = require("modules/utils/navmesh/navmeshScan")
local doors = require("modules/utils/navmesh/navmeshDoors")
local viewer = require("modules/utils/navmesh/navmeshViewer")
local worldDraw = require("modules/utils/navmesh/navmeshWorldDraw")
local walkTest = require("modules/utils/navmesh/navmeshWalkTest")
local ladders = require("modules/utils/navmesh/navmeshLadders")
local jumps = require("modules/utils/navmesh/navmeshJumps")
local aim = require("modules/utils/navmesh/navmeshAim")
local settings = require("modules/utils/core/settings")
local utils = require("modules/utils/core/utils")
local polygon = require("modules/utils/navmesh/navmeshPolygon")
local solids = require("modules/utils/navmesh/navmeshSolids")
local surface = require("modules/utils/navmesh/navmeshPick")
local steps = require("modules/utils/navmesh/navmeshSteps")
local gameLinks = require("modules/utils/navmesh/navmeshLinks")
local objects = require("modules/utils/navmesh/navmeshObjects")
local check = require("modules/utils/navmesh/navmeshCheck")
local history = require("modules/utils/project/history")

local navmeshEditor = {}

---Tools of the editor.
navmeshEditor.tools = { select = "select", floor = "floor", cut = "cut", link = "link", scan = "scan", walk = "walk", door = "door", split = "split", stairs = "stairs", unlink = "unlink", ladder = "ladder", climb = "climb", vault = "vault", check = "check" }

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
---What is being edited: the element, its shape or first link, what it was before, and the step on the
---undo list that goes back to it. Nil when nothing is.
---@type { element: navmeshElement, object: table, before: table, undo: table, changed: boolean? }?
navmeshEditor.editing = nil
---The outline being edited is being turned or sized with the mouse. Nil when it is not.
---@type table?
navmeshEditor.turning = nil
---What CTRL has snapped the cursor to, nil for nothing.
---@type { x: number, y: number, z: number, edge: table? }?
navmeshEditor.snapped = nil
---The world point under the cursor, nil off the viewport or over nothing.
---@type table?
navmeshEditor.cursor = nil

-- A corner or link end within this many pixels of the cursor is the one clicked.
local HANDLE_PICK_PIXELS = 20
-- The same for what is being edited, where nothing else can be clicked, and for its sides.
local EDIT_HANDLE_PIXELS, EDIT_SIDE_PIXELS = 40, 18
-- CTRL snaps to a corner or an edge within this many pixels. Edges of the navmesh are read this far
-- (metres) round the cursor, and again once it is SNAP_MOVE from there or after SNAP_SECONDS.
local SNAP_PIXELS, SNAP_REACH, SNAP_MOVE, SNAP_SECONDS = 30, 6, 2, 1
local SNAP_COLOR = { 255, 120, 255 }
-- A rectangle smaller than this (metres) is a click.
local LEAST_RECTANGLE = 0.15
-- With CTRL, a shape turns in steps of this many degrees.
local TURN_STEP = 15
-- The mouse moves this many pixels before what it holds does, so a click alone moves nothing.
local DRAG_PIXELS = 4
-- What is dragged follows the ground under the cursor while that is this near (metres) its height:
-- over anything higher or lower, such as a table, it stays level. It goes no further than DRAG_FAR.
local DRAG_STEP, DRAG_FAR = 0.35, 80
-- Seconds between rebuilds while a corner is being dragged.
local DRAG_REBUILD_INTERVAL = 0.15
-- A line this near a shape in height (metres) can split it.
local SPLIT_HEIGHT = 2
-- A click this close in height (metres) to a shape's corners counts as being on it.
local SHAPE_PICK_HEIGHT = 2

local PENDING_COLOR = { 0, 255, 178 }
local SELECTED_COLOR = { 255, 255, 255 }
-- The dots on what is being edited look like the points of a bended mesh's curve.
local HANDLE_RADIUS, HANDLE_EDGE = 6, { 0, 0, 0 }
local HANDLE_COLOR, HANDLE_HOVER, HANDLE_HELD = { 255, 204, 51 }, { 255, 255, 255 }, { 255, 139, 46 }
local HANDLE_REMOVE, HANDLE_ADD = { 255, 51, 51 }, { 102, 230, 102 }
-- The ring that sweeps out during a scan: seconds a sweep takes, rings in its trail, and how far
-- apart they are as a share of the scan's reach.
local SWEEP_SECONDS, SWEEP_TRAIL, SWEEP_GAP = 1.2, 14, 0.012
local BADGE_TEXT_COLOR = { 0, 0, 0 }
-- A link that does nothing because an end has no navmesh in reach.
local DEAD_LINK_COLOR = { 255, 64, 64 }

---What is wrong with each link, by its index in `navmeshDocument.links`: an end with no navmesh in reach does
---nothing in game and gives no error. Checked after every build.
---@type table<integer, string>
navmeshEditor.linkIssues = {}

-- Links further than this (metres) from the player are not checked.
local LINK_CHECK_RANGE = 120

---Checks every link of the file against the navmesh as it is now.
function navmeshEditor.checkLinks()
    local issues = {}
    local here = GetPlayer():GetWorldPosition()
    for index, link in ipairs(document.links) do
        local radius = link.radius or 0.5
        -- Navmesh is only loaded near the player: a link further off cannot be judged from here.
        local near = math.sqrt((link.from.x - here.x) ^ 2 + (link.from.y - here.y) ^ 2) <= LINK_CHECK_RANGE
        local from, to = builder.reaches(link.from, radius), builder.reaches(link.to, radius)
        if not near or link.removed then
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

---The tools in the order the Navmesh tab lists them, with what each one's clicks do.
navmeshEditor.toolList = {
    { id = "scan", icon = "Radar", label = "Scan",
      hint = "Press Start scan to look for missing floor, navmesh with something solid on it, and doors with no link, inside the ring round V." },
    { id = "door", icon = "DoorOpen", label = "Door",
      hint = "Point at a door to see its link, then click. It gets the link the game gives its own doors, in the middle of the doorway, so NPCs can walk through and the door opens for them." },
    { id = "ladder", icon = "Ladder", label = "Ladder",
      hint = "Point at a ladder to see its links, then click. It places the game's two ladder links: one up, one down. For a ladder that does not light up, or with ALT held: click the ground where an NPC stands to start climbing, facing the ladder, then the floor at the top where it steps off. Right click undoes the first click." },
    { id = "climb", icon = "StairsUp", label = "Climb",
      hint = "Click the ground below a ledge, then the floor on top of it. NPCs can then climb up it and drop down: up to 3.4 m up, and 6 m down. Right click undoes the first click." },
    { id = "vault", icon = "DebugStepOver", label = "Vault",
      hint = "Click the ground on one side of a barrier, then the other. NPCs can then jump over it both ways. It suits barriers about 1.1 m high. Right click undoes the first click." },
    { id = "floor", icon = "VectorPolygon", label = "Floor",
      hint = "Click the corners of a floor, or drag a rectangle. Right click undoes the last corner. Enter, or a click on the first corner, finishes. Hold CTRL to snap to corners and edges." },
    { id = "stairs", icon = "Stairs", label = "Stairs",
      hint = "Click the two ends of the bottom step, then the top step. It places a ramp over the steps, as the game's own stairs are. Click the bottom step where it meets the ground. Draw one for each flight and a floor for each landing. Right click undoes the last click. Hold CTRL to snap to corners and edges." },
    { id = "cut", icon = "ContentCut", label = "Cut-out",
      hint = "Click the corners of an area NPCs should not walk, or drag a rectangle: it is cut out of the game's navmesh and out of floor you drew. Right click undoes the last corner. Enter, or a click on the first corner, finishes. Hold CTRL to snap to corners and edges." },
    { id = "split", icon = "BoxCutter", label = "Split",
      hint = "Click two spots: floors and cut-outs the line between them crosses are cut in two along it. With something selected, only that is cut, all the way across. Right click undoes the first click. Hold CTRL to snap to corners and edges." },
    { id = "link", icon = "TransitConnectionVariant", label = "Link",
      hint = "Click where the link starts, then where it ends: either side of a doorway, the top and bottom of a ladder or a drop. Right click undoes the first click." },
    { id = "unlink", icon = "LinkVariantOff", label = "Remove link",
      hint = "Click one of the game's own links, such as a door, a ladder or a jump, to take it out. A ladder's way up and way down go together. NPCs can no longer go that way." },
    { id = "walk", icon = "Walk", label = "Test walk",
      hint = "Click where an NPC should start, then where it should go. It is spawned, sent, watched and removed, and you are told whether it got there. A drone is sent along the Drones floor over the two clicks. Right click stops the test or clears the first click." },
    { id = "check", icon = "ClipboardCheckOutline", label = "Check",
      hint = "Looks over everything drawn near V and lists what NPCs cannot use: floor they cannot get to, floor that did not come out, and links that end nowhere." }
}

-- What the mouse is dragging: the `points` that move and how far each is from the cursor.
local grab = nil
-- What of the item being edited the cursor is on: `{ point = table }`, `{ side = index, at = table }` or `{ whole = true }`.
local hover = nil
-- The ImGui frame the Navmesh tab was last drawn on, and for how many frames it has been away.
local tabFrame, awayFrames = -2, 0
-- The tab has been left once it is away for this many frames with the overlay open.
local LEFT_FRAMES = 3
local dragRebuildAt = 0
-- The rectangle being dragged out: the corner it `from` and the `axis` its sides run along.
local rectangle = nil
-- The edges of the navmesh near the cursor, and where and when they were read.
local border = { flat = {}, at = nil, time = 0 }
local builtRevision = -1
local builtAt = nil
local retryAt = 0
-- Seconds between checks of whether the file needs building again, and how far (metres) the
-- player moves before it is.
local RETRY_SECONDS, REBUILD_DISTANCE = 3, 25
-- How many links were last built, and when the tiles of the last build are kept for exports: once it
-- has been left alone this long (seconds).
local builtLinks, keepAt = 0, nil
local KEEP_DELAY = 2
-- Seconds between builds while something changes on every frame.
local BUILD_INTERVAL, builtTime = 0.15, 0

---Called by the Navmesh tab on each frame it is drawn.
function navmeshEditor.tabShown()
    tabFrame = ImGui.GetFrameCount()
    navmeshEditor.enabled = true
    awayFrames = 0
end

---Whether the editor takes the viewport's clicks: while the Navmesh tab, which holds its tools, is on
---screen, and while something is edited. The tab draws after the editor, so last frame's draw counts.
---@return boolean
function navmeshEditor.isActive()
    return navmeshEditor.editing ~= nil or (navmeshEditor.enabled and ImGui.GetFrameCount() - tabFrame <= 1)
end

---Turns the navmesh editor on or off. Opening the Navmesh tab turns it on and going to another tab
---turns it off; closing the overlay leaves it as it is, so the world can be walked with it on.
---@param state boolean
function navmeshEditor.setEnabled(state)
    navmeshEditor.enabled = state == true
    grab, hover = nil, nil
end

---Picks a tool, or puts it down when it is the one in use.
---@param tool string One of `navmeshEditor.tools`.
function navmeshEditor.setTool(tool)
    if navmeshEditor.editing then return end
    if tool == navmeshEditor.tool then tool = navmeshEditor.tools.select end

    navmeshEditor.tool = tool
    navmeshEditor.toolStatus = ""
    navmeshEditor.error = nil
    navmeshEditor.pending = {}
    navmeshEditor.linkStart = nil
    navmeshEditor.walkStart = nil
    navmeshEditor.firstClick = nil
    navmeshEditor.stairClicks = {}
    navmeshEditor.aimed = nil
    aim.forget()
    rectangle = nil
    grab, hover = nil, nil
    navmeshEditor.checkAgain()
end

-- The navmesh as it was last checked.
local checkedRevision = -1

---Has the Check tool look again.
function navmeshEditor.checkAgain()
    checkedRevision = -1
    check.clear()
end

---@return boolean
function navmeshEditor.isSelected(object)
    local element = document.elementOf(object)
    return element ~= nil and element.selected
end

---Selects what a shape or link is in.
---@param object table? Nil for nothing.
---@param add boolean? Keep what is selected, and put this down when it is selected already.
function navmeshEditor.select(object, add)
    local element = object and document.elementOf(object)
    if not add or not element then
        -- What is new is selected once it is in the tree.
        if element or not object then document.selectElements({ element }) end
        return
    end
    element:setSelected(not element.selected)
end

---The items that are selected.
---@return navmeshItem[]
function navmeshEditor.selectedItems()
    local items = {}
    for _, item in ipairs(document.items()) do
        if item.element.selected then items[#items + 1] = item end
    end
    return items
end

---Whether the keys of the Spawned tab are to be left alone.
---@return boolean
function navmeshEditor.isBusy()
    return navmeshEditor.editing ~= nil or #navmeshEditor.pending > 0 or rectangle ~= nil
        or (navmeshEditor.tool == navmeshEditor.tools.scan and scan.selected ~= nil)
end

---Says something in the corner of the screen.
local function toast(text, kind)
    ImGui.ShowToast(ImGui.Toast.new(ImGui.ToastType[kind or "Info"], 5000, text))
end

---Whether items can be made one: two or more floors, or two or more cut-outs.
---@param items navmeshItem[]
---@return boolean
function navmeshEditor.canMerge(items)
    if #items < 2 then return false end
    for _, item in ipairs(items) do
        if not item.object.points or item.kind ~= items[1].kind then return false end
        if navmeshData.onlyChanges(item.object) ~= navmeshData.onlyChanges(items[1].object) then return false end
        -- A floor in the air and one on the ground are never one.
        if (item.object.surface == navmeshEditor.DRONES) ~= (items[1].object.surface == navmeshEditor.DRONES) then return false end
    end
    return true
end

---Makes one floor or cut-out of several, with what the first of them is set to.
---@param items navmeshItem[]
function navmeshEditor.merge(items)
    if navmeshEditor.editing or not navmeshEditor.canMerge(items) then return end
    local list = {}
    for index, item in ipairs(items) do list[index] = item.object.points end
    local outlines, holes = polygon.union(list)
    if #outlines ~= 1 then
        toast("They do not all touch, so they cannot be merged. Move them until they overlap or share a side.", "Error")
        return
    end
    if #holes > 0 then
        toast("There is a gap in the middle of them, and an outline cannot have a hole. Fill the gap first.", "Error")
        return
    end

    local rest = {}
    for index = 2, #items do rest[#rest + 1] = items[index].element end
    local first = items[1].element
    local steps = { history.getElementChange(first), history.getRemove(rest) }
    first.shape.points = outlines[1]
    first:changed()
    for _, element in ipairs(rest) do element:remove() end
    history.addAction(history.getComposite(steps))
    document.selectElements({ first })
end

---Cuts floors and cut-outs in two along a line: what is selected, or what the line runs across.
---@param from table
---@param to table
function navmeshEditor.splitAlong(from, to)
    local targets = {}
    for _, item in ipairs(navmeshEditor.selectedItems()) do
        if item.object.points then targets[#targets + 1] = item.object end
    end
    if #targets == 0 then
        for _, shape in ipairs(document.shapes) do
            local crossed, b = 0, shape.points[#shape.points]
            for _, a in ipairs(shape.points) do
                local function side(p, q, r) return (q.x - p.x) * (r.y - p.y) - (q.y - p.y) * (r.x - p.x) end
                -- Corners that lie on the line count with those on its left.
                if (side(from, to, a) >= 0) ~= (side(from, to, b) >= 0) and (side(a, b, from) >= 0) ~= (side(a, b, to) >= 0) then crossed = crossed + 1 end
                b = a
            end
            local level = math.abs(polygon.middle(shape.points).z - (from.z + to.z) / 2) <= SPLIT_HEIGHT or shape.surface == navmeshEditor.DRONES
            if crossed >= 2 and level then targets[#targets + 1] = shape end
        end
    end

    local steps, made = {}, {}
    for _, shape in ipairs(targets) do
        local pieces = polygon.split(shape.points, from, to)
        local element = document.elementOf(shape)
        if #pieces > 1 and element and not element:isLocked() then
            steps[#steps + 1] = history.getElementChange(element)
            local index = utils.indexValue(element.parent.childs, element)
            for n = 2, #pieces do
                local copy = utils.deepcopy(shape)
                copy.points = pieces[n]
                made[#made + 1] = document.make({ shape = copy }, element.name, element.parent, index + n - 1)
            end
            shape.points = pieces[1]
            element:changed()
        end
    end
    if #steps > 0 then
        steps[#steps + 1] = history.getInsert(made)
        history.addAction(history.getComposite(steps))
        document.selectElements({})
        navmeshEditor.toolStatus = ""
    else
        navmeshEditor.toolStatus = #targets > 0 and "That line does not cross what is selected." or "That line does not run all the way across a floor or a cut-out."
    end
end

---Starts editing an element. Until it is accepted or given up, nothing else can be touched.
---@param element navmeshElement
function navmeshEditor.beginEdit(element)
    if navmeshEditor.editing or element:isLocked() or element:kind() == "removed" then return end
    navmeshEditor.tool = navmeshEditor.tools.scan
    navmeshEditor.setTool(navmeshEditor.tools.select)
    if not element.visible then element:setVisible(true) end

    navmeshEditor.editing = {
        element = element, object = element.shape or element.links[1],
        before = utils.deepcopy({ shape = element.shape, links = element.links }), undo = history.getElementChange(element)
    }
    document.selectElements({ element })
end

---Ends editing and keeps what was changed.
function navmeshEditor.acceptEdit()
    local editing = navmeshEditor.editing
    navmeshEditor.turning = nil
    navmeshEditor.editing, grab, hover = nil, nil, nil
    if editing and editing.changed then history.addAction(editing.undo) end
end

---Ends editing and puts the element back as it was.
function navmeshEditor.cancelEdit()
    local editing = navmeshEditor.editing
    if not editing then return end

    editing.changed = nil
    navmeshEditor.acceptEdit()
    editing.element:setNavmesh(editing.before)
end

---Says that what is being edited changed.
local function edited()
    navmeshEditor.editing.changed = true
    navmeshEditor.editing.element:changed()
end

---The surface that is a layer in the air.
navmeshEditor.DRONES = 16

---Where a corner clicked for the outline being drawn ends up. A Drones floor is flat and in the
---air: every corner goes the set height above the first one.
local function placed(point)
    local first = navmeshEditor.pending[1]
    if navmeshEditor.tool ~= navmeshEditor.tools.floor or settings.navmeshFloorSurface ~= navmeshEditor.DRONES then
        return point
    end

    return { x = point.x, y = point.y, z = (first or point).z + settings.navmeshDroneHeight }
end

---Finishes the outline being drawn, when it has at least three corners.
function navmeshEditor.commitPending()
    if #navmeshEditor.pending < 3 then return end

    local kind = navmeshEditor.tool == navmeshEditor.tools.cut and "cut" or "floor"
    local points = {}
    for index, point in ipairs(navmeshEditor.pending) do points[index] = placed(point) end

    local surface = settings.navmeshFloorSurface
    if surface == 0 then surface = kind == "floor" and builder.surfaceAround(points) or 3 end

    local keepsGap = settings.navmeshKeepGap
    if kind == "cut" then keepsGap = settings.navmeshCutKeepGap end
    local index = document.addShape(kind, points, surface, keepsGap)
    -- A cut-out takes away whatever navmesh is there, the game's own included.
    if kind == "cut" then
        document.shapes[index].gameTile = true
    else
        navmeshData.setExisting(document.shapes[index], settings.navmeshNewExisting)
    end
    navmeshEditor.pending = {}
end

local function pixelDistance(ctx, point, mouseX, mouseY)
    local sx, sy = overlay.project(ctx, point.x, point.y, point.z)
    if not sx then return math.huge end

    return math.sqrt((sx - mouseX) ^ 2 + (sy - mouseY) ^ 2)
end

-- Where the points of finished outlines are drawn: at the height of the navmesh there, which lies a
-- little over the ground: how far up each is. What is being edited is drawn where its points are,
-- under the cursor.
local shownHeights = setmetatable({}, { __mode = "k" })

---Whether a shape is a floor in the air.
local function isFlying(shape)
    return shape.surface == navmeshEditor.DRONES and shape.kind == "floor"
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

    -- A floor in the air is over the ground that is clicked.
    return inside and (isFlying(shape) or math.abs(height - point.z) <= SHAPE_PICK_HEIGHT)
end

---The item the cursor is on: the one with the nearest corner or link end within reach, else the
---shape under it.
---@return table? object
local function pick(ctx, mouseX, mouseY)
    local best, bestDistance = nil, HANDLE_PICK_PIXELS

    for _, item in ipairs(document.items()) do
        for _, part in ipairs(item.element:isLocked() and {} or item.parts) do
            for _, point in ipairs(part.points or { part.from, part.to }) do
                local shown = { x = point.x, y = point.y, z = point.z + (shownHeights[point] or 0) }
                local distance = pixelDistance(ctx, shown, mouseX, mouseY)
                if distance < bestDistance then best, bestDistance = item.object, distance end
            end
        end
    end
    if best or not navmeshEditor.cursor then return best end

    -- What is on the ground comes before what flies over it.
    for _, flying in ipairs({ false, true }) do
        for _, shape in ipairs(document.shapes) do
            local element = document.elementOf(shape)
            if element and not element:isLocked() and isFlying(shape) == flying and insideShape(shape, navmeshEditor.cursor) then return shape end
        end
    end
    return nil
end

---The way the sides of a rectangle run: along the edge it starts on, else the way the camera faces.
---@return { x: number, y: number }
local function rectangleAxis()
    local edge = navmeshEditor.snapped and navmeshEditor.snapped.edge
    local x, y
    if edge then
        x, y = edge[2].x - edge[1].x, edge[2].y - edge[1].y
    else
        local right = Game.GetCameraSystem():GetActiveCameraRight()
        x, y = right.x, right.y
    end
    local length = math.max(1e-6, math.sqrt(x * x + y * y))
    return { x = x / length, y = y / length }
end

---The corners of the rectangle being dragged out, nil while it is too small to be one.
local function rectangleCorners(to)
    local from, axis = rectangle.from, rectangle.axis
    local dx, dy = to.x - from.x, to.y - from.y
    local along, across = dx * axis.x + dy * axis.y, dy * axis.x - dx * axis.y
    if math.abs(along) < LEAST_RECTANGLE or math.abs(across) < LEAST_RECTANGLE then return nil end

    local function corner(x, y)
        local z = (from.z + to.z) / 2
        local ok, hit = Game.GetSpatialQueriesSystem():SyncRaycastByCollisionGroup(Vector4.new(x, y, math.max(from.z, to.z) + 0.5, 1),
            Vector4.new(x, y, math.min(from.z, to.z) - 1, 1), "PlayerBlocker", false, false)
        if ok and hit.normal.z > 0.6 then z = hit.position.z end
        return { x = x, y = y, z = z }
    end
    return { from, corner(from.x + axis.x * along, from.y + axis.y * along), to, corner(from.x - axis.y * across, from.y + axis.x * across) }, math.abs(along), math.abs(across)
end

local function updateOutlineTool(ctx, clicked, undo, mouseX, mouseY)
    local pending = navmeshEditor.pending

    if undo then
        table.remove(pending)
    end

    if rectangle then
        if undo or ImGui.IsKeyPressed(ImGuiKey.Escape, false) then
            rectangle = nil
        elseif not ImGui.IsMouseDown(ImGuiMouseButton.Left) then
            local corners = navmeshEditor.cursor and rectangleCorners(navmeshEditor.cursor)
            if corners then
                navmeshEditor.pending = corners
                navmeshEditor.commitPending()
            else
                table.insert(pending, rectangle.from)
            end
            rectangle = nil
        end
        return
    end

    if clicked and navmeshEditor.cursor and #pending == 0 then
        -- The first corner, or the start of a rectangle: which one shows when the mouse is let go.
        rectangle = { from = navmeshEditor.cursor, axis = rectangleAxis() }
    elseif clicked and navmeshEditor.cursor then
        -- A click back on the first corner closes the outline.
        local first = pending[1]
        if #pending >= 3 and math.min(pixelDistance(ctx, placed(first), mouseX, mouseY), pixelDistance(ctx, first, mouseX, mouseY)) <= HANDLE_PICK_PIXELS then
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
            document.addLink(start, finish, settings.navmeshNewTwoWay, settings.navmeshNewLinkArea,
                not (builder.onDrawnFloor(start) or builder.onDrawnFloor(finish)))
            navmeshEditor.linkStart = nil
        end
    end

    if ImGui.IsKeyPressed(ImGuiKey.Escape, false) then
        navmeshEditor.linkStart = nil
    end
end

---One line from the tool in use about what the last click did.
navmeshEditor.toolStatus = ""

---The ladder or door the mouse is on, while its tool is in use.
---@type navmeshAimed?
navmeshEditor.aimed = nil

local function updateDoorTool(clicked)
    navmeshEditor.aimed = aim.at("door", navmeshEditor.cursor)
    if not clicked then return end

    local door = navmeshEditor.aimed
    if not door then
        navmeshEditor.toolStatus = "No door there. Point at one, and click when it lights up."
    elseif door.state == "joined" then
        navmeshEditor.toolStatus = "NPCs can already get through this door, so nothing was added."
    elseif door.state == "linked" then
        navmeshEditor.toolStatus = "This door already has a link, so nothing was added. If NPCs cannot take it, the door is locked, or one side of it has no floor."
    else
        local _, text = doors.add(door.layout)
        navmeshEditor.toolStatus = text
        aim.forget()
    end
end

---The first click of a ladder, climb or vault.
---@type table?
navmeshEditor.firstClick = nil

local function addLadder(bottom, top)
    local _, text = ladders.add(bottom, top)
    navmeshEditor.toolStatus = text
end

---Places a ladder between a bottom and a top point, as the Ladder tool's two clicks do.
navmeshEditor.addLadder = addLadder

---Places a climb or a vault between two clicked points.
---@param tool string "climb" or "vault".
local function addJump(tool, first, second)
    local links, text = jumps[tool](first, second)
    navmeshEditor.toolStatus = text
    if not links then return end

    local pair = document.nextPair()
    for _, made in ipairs(links) do
        local index = document.addLink(made.from, made.to, false, made.area, true)
        local link = document.links[index]
        link.radius = 1
        link.polyFlags = 0
        link.tags, link.smartObject, link.linkType = made.tags, made.smartObject, made.linkType
        link.node, link.trajectory = made.node, made.trajectory
        link.pair, link.prefab = pair, tool
    end
end

---Places a climb or a vault, as their tools' two clicks do.
navmeshEditor.addJump = addJump

-- What each tool that takes two clicks says after the first, and calls what it places.
local TWO_CLICKS = {
    ladder = { name = "ladder", second = "Now click the floor at the top, where the NPC steps off.", add = addLadder },
    climb = { name = "climb", second = "Now click the floor on top of the ledge.", add = function(a, b) addJump("climb", a, b) end },
    vault = { name = "vault", second = "Now click the ground on the other side.", add = function(a, b) addJump("vault", a, b) end }
}

---Which of those tools a link came from, or nil.
local function prefabOf(link)
    if not link.pair then return nil end
    return link.prefab or (link.linkType == "Ladder" and "ladder" or nil)
end

local function updateTwoClickTool(clicked, undo)
    local tool = TWO_CLICKS[navmeshEditor.tool]

    if undo then
        navmeshEditor.firstClick = nil
        return
    end

    -- A ladder that lights up takes one click. One being placed by hand is left to its second.
    navmeshEditor.aimed = nil
    if navmeshEditor.tool == navmeshEditor.tools.ladder and not navmeshEditor.firstClick
        and not (ImGui.IsKeyDown(ImGuiKey.LeftAlt) or ImGui.IsKeyDown(ImGuiKey.RightAlt)) then
        navmeshEditor.aimed = aim.at("ladder", navmeshEditor.cursor)
        local ladder = navmeshEditor.aimed
        if ladder and clicked then
            if ladder.state == "linked" then
                navmeshEditor.toolStatus = "This ladder already has its links, so nothing was added. Hold ALT to place one by hand."
            elseif ladder.state == "floorless" then
                navmeshEditor.toolStatus = "No floor was found at one end of this ladder. Hold ALT to place it by hand."
            else
                addLadder(ladder.layout.bottom, ladder.layout.top)
                aim.forget()
            end
        end
        if ladder then return end
    end
    if not clicked or not navmeshEditor.cursor then return end

    if not navmeshEditor.firstClick then
        navmeshEditor.firstClick = navmeshEditor.cursor
        navmeshEditor.toolStatus = tool.second
    else
        tool.add(navmeshEditor.firstClick, navmeshEditor.cursor)
        navmeshEditor.firstClick = nil
    end
end

local function updateSplitTool(clicked, undo)
    if undo then
        navmeshEditor.firstClick = nil
    elseif clicked and navmeshEditor.cursor then
        if not navmeshEditor.firstClick then
            navmeshEditor.firstClick, navmeshEditor.toolStatus = navmeshEditor.cursor, "Now click where the line ends."
        else
            navmeshEditor.splitAlong(navmeshEditor.firstClick, navmeshEditor.cursor)
            navmeshEditor.firstClick = nil
        end
    end
end

---The clicks so far of the Stairs tool.
---@type table[]
navmeshEditor.stairClicks = {}

-- Nearly all of the game's own stairs are flatter than this, degrees.
local STEEP = 36
-- How far (metres) stairs stay off the walls at their sides: the width of a person.
local STAIR_GAP = 0.3

---The corners of stairs: the two ends of the bottom step, then the top ones, straight up from them.
---@param a table
---@param b table
---@param top table Anywhere on the top step.
---@return table[]? corners Nil when they have no length or no width.
---@return number run Metres on plan.
---@return number width
local function stairCorners(a, b, top)
    local ex, ey = b.x - a.x, b.y - a.y
    local width = math.sqrt(ex * ex + ey * ey)
    if width < 0.3 then return nil, 0, width end

    ex, ey = ex / width, ey / width
    local run = (top.y - a.y) * ex - (top.x - a.x) * ey
    if math.abs(run) < 0.3 then return nil, 0, width end

    local gap = settings.navmeshKeepGap and width > STAIR_GAP * 3 and STAIR_GAP or 0
    local p = { x = a.x + ex * gap, y = a.y + ey * gap, z = a.z }
    local q = { x = b.x - ex * gap, y = b.y - ey * gap, z = b.z }
    return { p, q, { x = q.x - ey * run, y = q.y + ex * run, z = top.z }, { x = p.x - ey * run, y = p.y + ex * run, z = top.z } }, math.abs(run), width - gap * 2
end

local STAIRS = 15

-- Collision of stairs, metres: how thick it is, and how far it runs on past the bottom step, into the ground, so that it has
-- no edge to step over.
local STAIR_THICK, STAIR_SUNK = 0.2, 0.5
-- Heights are read this often (metres) along stairs, from this far over the line between the clicks, and this far past both.
local STAIR_LOOK, STAIR_OVER, STAIR_PAST = 0.02, 0.8, 0.4
-- How high one step is on nearly all of the game's stairs, for those whose shape cannot be read.
local STEP_HEIGHT = 0.2

---Where the slope of stairs starts and ends, along the way they go up from their lower edge.
---@param foot table The middle of the lower edge.
---@param fx number The way up, on plan.
---@param fy number
---@param run number
---@param high number
---@return number from
---@return number low Its height there.
---@return number to
local function stairSlope(foot, fx, fy, run, high)
    local heights, ground = {}, foot.z
    for t = -STAIR_PAST, run + STAIR_PAST, STAIR_LOOK do
        local along = math.max(0, math.min(1, t / run))
        local z = foot.z + (high - foot.z) * along + STAIR_OVER
        local point = surface.along(Vector4.new(foot.x + fx * t, foot.y + fy * t, z, 1), Vector4.new(0, 0, -1, 0))
        if point then
            heights[#heights + 1] = { t = t, z = point.z }
            -- The first click can be on the bottom step, and not on the ground before it.
            if t < 0 and foot.z - point.z < STAIR_PAST then ground = math.min(ground, point.z) end
        end
    end
    local from, to = steps.slope(heights, ground, high)
    if from and math.abs(from) < 1 + STAIR_PAST and math.abs(to - run) < 1 + STAIR_PAST then return from, ground, to end

    -- The clicks give the line through the inner corners of the steps. Half a step further out is their middle.
    local mesh = solids.meshAt({ x = foot.x + fx * run / 2, y = foot.y + fy * run / 2, z = (foot.z + high) / 2 })
    local count = math.max(1, math.floor((high - foot.z) / (STEP_HEIGHT * (mesh and math.abs(mesh.scale.z) or 1)) + 0.5))
    return -run / count / 2, foot.z, run - run / count / 2
end

---The box for the collision of stairs: as wide as the clicks, with its top through the middle of each step, as on the game's
---own.
---@param a table
---@param b table
---@param top table
---@return navmeshBox
local function stairBox(a, b, top)
    local ex, ey = b.x - a.x, b.y - a.y
    local width = math.sqrt(ex * ex + ey * ey)
    ex, ey = ex / width, ey / width
    local run = (top.y - a.y) * ex - (top.x - a.x) * ey
    -- The way the stairs run from the clicked edge, on plan.
    local side = run < 0 and -1 or 1
    local fx, fy = -ey * side, ex * side
    run = math.abs(run)

    local foot, high = { x = (a.x + b.x) / 2, y = (a.y + b.y) / 2, z = (a.z + b.z) / 2 }, top.z
    if high < foot.z then
        -- Drawn from the top down.
        foot, high = { x = foot.x + fx * run, y = foot.y + fy * run, z = high }, foot.z
        fx, fy = -fx, -fy
    end

    local from, low, to = stairSlope(foot, fx, fy, run, high)
    local length = math.sqrt((to - from) ^ 2 + (high - low) ^ 2)
    local across, up = (to - from) / length, (high - low) / length
    -- The middle of the top side, along the slope from where it starts.
    local along = (length - STAIR_SUNK) / 2
    local half = STAIR_THICK / 2
    return {
        position = {
            x = foot.x + fx * (from + across * along + up * half),
            y = foot.y + fy * (from + across * along + up * half),
            z = low + up * along - across * half
        },
        pitch = math.deg(math.atan2(up, across)),
        yaw = math.deg(math.atan2(-fx, fy)),
        extents = { x = width / 2, y = (length + STAIR_SUNK) / 2, z = half },
        stairs = true
    }
end

---Places stairs.
---@param a table One end of the bottom step.
---@param b table Its other end.
---@param top table Anywhere on the top step.
function navmeshEditor.addStairs(a, b, top)
    local corners, run, width = stairCorners(a, b, top)
    if not corners then
        navmeshEditor.toolStatus = "Those three clicks make no stairs. Click the two ends of the bottom step, then the top step."
        return
    end

    local shape = document.shapes[document.addShape("floor", corners, STAIRS, false)]
    shape.repaint = true
    if settings.navmeshStairCollision then shape.boxes = { stairBox(a, b, top) } end
    local rise = math.abs(top.z - (a.z + b.z) / 2)
    local slope = math.deg(math.atan2(rise, run))
    navmeshEditor.toolStatus = string.format("Stairs added: %.1f m high, %.1f m wide, %.0f degrees steep.%s", rise, width, slope,
        slope > STEEP and " That is steeper than nearly all of the game's own stairs, so check the clicks and send an NPC up with Test walk." or "")
end

local function updateStairsTool(clicked, undo)
    local clicks = navmeshEditor.stairClicks
    if undo then
        table.remove(clicks)
    elseif clicked and navmeshEditor.cursor then
        if #clicks == 2 then
            navmeshEditor.stairClicks = {}
            navmeshEditor.addStairs(clicks[1], clicks[2], navmeshEditor.cursor)
            return
        end
        table.insert(clicks, navmeshEditor.cursor)
        navmeshEditor.toolStatus = #clicks == 1 and "Now click the other end of the bottom step." or "Now click the top step."
    end
end

---Takes out the game's link at a place, as a click of the Remove link tool does.
---@param point table
function navmeshEditor.removeLink(point)
    navmeshEditor.toolStatus = gameLinks.remove(point, document.nextPair())
end

-- The link under the cursor of the Remove link tool, and when it was looked for.
local linkUnder, linkUnderAt = {}, 0

---The first click of a walk test.
---@type table?
navmeshEditor.walkStart = nil

-- How far (metres) a clicked point may be from navmesh and still start or end a walk test.
local WALK_SNAP = 1

-- How far up (metres) from a click a Drones floor is looked for, and the steps it is looked for in.
local DRONE_SEARCH, DRONE_STEP = 40, 1.5

---The lowest Drones floor over a point, drawn or the game's own.
---@return table? point On that floor, nil when there is none.
local function droneFloorOver(point)
    for up = 0, DRONE_SEARCH, DRONE_STEP do
        local text = Game.WBNavProbe(Vector4.new(point.x, point.y, point.z + up, 1), 0)
        local area, height = text:match("  area (%d+)  .*  height (%-?[%d%.]+)")
        if tonumber(area) == navmeshEditor.DRONES then
            return { x = point.x, y = point.y, z = tonumber(height) }
        end
    end

    return nil
end

local function updateWalkTool(clicked, undo)
    if undo then
        if walkTest.running then walkTest.cancel() end
        navmeshEditor.walkStart = nil
        return
    end
    if not clicked or not navmeshEditor.cursor or walkTest.running then return end

    local point = navmeshEditor.cursor
    if settings.navmeshTestDrone then
        point = droneFloorOver(point)
        if not point then
            walkTest.status = "There is no Drones floor over that spot. Draw one with the Floor tool, with Drones picked as its surface."
            return
        end
    elseif not builder.reaches(point, WALK_SNAP) then
        walkTest.status = string.format("That spot has no navmesh within %d m, so an NPC cannot stand there. Click on or beside navmesh.", WALK_SNAP)
        return
    end

    if not navmeshEditor.walkStart then
        navmeshEditor.walkStart = point
        walkTest.status = settings.navmeshTestDrone and "Now click under where the drone should go." or "Now click where the NPC should go."
    else
        walkTest.start(navmeshEditor.walkStart, point, false, false, settings.navmeshTestDrone)
        navmeshEditor.walkStart = nil
    end
end

-- A click within this many pixels of a suggestion's number picks it.
local SCAN_PICK_PIXELS = 24

---The outlines of a suggestion: its floors, then what it cuts out.
local function suggestionShapes(item)
    local list = {}
    for _, shape in ipairs(item.floors or {}) do list[#list + 1] = shape end
    for _, shape in ipairs(item.cuts or {}) do list[#list + 1] = shape end
    return list
end

---The suggestion whose number the cursor is on.
local function suggestionMarked(ctx, mouseX, mouseY)
    local best, bestDistance = nil, SCAN_PICK_PIXELS
    for index, item in ipairs(scan.suggestions) do
        local distance = pixelDistance(ctx, item, mouseX, mouseY)
        if distance < bestDistance then best, bestDistance = index, distance end
    end
    return best
end

---The suggestion whose outline the cursor is inside.
local function suggestionUnder()
    if not navmeshEditor.cursor then return nil end
    for index, item in ipairs(scan.suggestions) do
        for _, shape in ipairs(suggestionShapes(item)) do
            if insideShape(shape, navmeshEditor.cursor) then return index end
        end
    end
    return nil
end

---After an end of a ladder, climb or vault link was moved: lays the whole of it out again from
---that link's two ends, so its other link, its animation path and its node follow.
---@param link table
---@return table object The item's object, which the new layout may have replaced.
local function relayPrefab(link)
    local prefab = prefabOf(link)
    if not prefab then return link end

    -- A way up runs bottom to top, a way down top to bottom.
    local first, second = link.from, link.to
    if prefab ~= "vault" and first.z > second.z then first, second = second, first end
    first, second = { x = first.x, y = first.y, z = first.z }, { x = second.x, y = second.y, z = second.z }

    local count = #document.links
    TWO_CLICKS[prefab].add(first, second)

    -- When it does not go there, the old one does, with the end where it was dragged to.
    local made = {}
    for index = count + 1, #document.links do made[#made + 1] = document.links[index] end
    if #made == 0 then return link end
    document.replaceLinks(navmeshEditor.editing.element, made)
    return made[1]
end

---The points of the item being edited that can be dragged.
---@return table[]
local function editPoints()
    local object = navmeshEditor.editing.object
    return object.points or { object.from, object.to }
end

---Where the mouse drags something to.
---@param z number The height of what is dragged.
---@param level boolean? It keeps that height.
---@return table? point Nil when the mouse is on nothing in reach.
local function dragTarget(z, level)
    local cursor = navmeshEditor.cursor
    if cursor and not level and math.abs(cursor.z - z) <= DRAG_STEP then return cursor end

    local origin = GetPlayer():GetFPPCameraComponent():GetLocalToWorld():GetTranslation()
    local ray = editor.getScreenToWorldRay()
    if math.abs(ray.z) < 0.01 then return nil end
    local far = (z - origin.z) / ray.z
    if far <= 0 or far > DRAG_FAR then return nil end
    return { x = origin.x + ray.x * far, y = origin.y + ray.y * far, z = z }
end

---The ground under a point, nil where there is none near.
local function groundUnder(point)
    local ok, hit = Game.GetSpatialQueriesSystem():SyncRaycastByCollisionGroup(Vector4.new(point.x, point.y, point.z + 0.1, 1),
        Vector4.new(point.x, point.y, point.z - DRONE_SEARCH, 1), "PlayerBlocker", true, false)
    return ok and hit.position.z or nil
end

-- A point this far (metres) over the ground is in the air.
local IN_AIR = 0.5

---Whether points are in the air, so that dragging them keeps their height.
local function areInAir(points)
    for _, point in ipairs(points) do
        local ground = groundUnder(point)
        if ground and point.z - ground < IN_AIR then return false end
    end
    return true
end

---The spot of the shape being edited that the mouse is on, also where nothing solid is under it.
---@param object navmeshShape
---@return table? point
local function spotOn(object)
    local cursor = navmeshEditor.cursor
    if cursor and not isFlying(object) and insideShape(object, cursor) then return cursor end

    local spot = dragTarget(polygon.middle(object.points).z, true)
    return spot and insideShape(object, spot) and spot or nil
end

---What of the item being edited the cursor is on.
local function findHover(ctx, mouseX, mouseY)
    local object = navmeshEditor.editing.object
    local best, bestDistance = nil, EDIT_HANDLE_PIXELS
    for _, point in ipairs(editPoints()) do
        local distance = pixelDistance(ctx, point, mouseX, mouseY)
        if distance < bestDistance then best, bestDistance = { point = point }, distance end
    end
    if not object.points then return best end

    -- The two sides at a corner run through it, so near one they would always be nearer than it is.
    if bestDistance <= HANDLE_PICK_PIXELS then return best end

    -- A side is only reached for where no corner is as near.
    local sideDistance = math.min(EDIT_SIDE_PIXELS, bestDistance)
    for index, a in ipairs(object.points) do
        local b = object.points[index % #object.points + 1]
        local ax, ay = overlay.project(ctx, a.x, a.y, a.z)
        local bx, by = overlay.project(ctx, b.x, b.y, b.z)
        if ax and bx then
            local ex, ey = bx - ax, by - ay
            local length = ex * ex + ey * ey
            local t = length > 0 and math.max(0, math.min(1, ((mouseX - ax) * ex + (mouseY - ay) * ey) / length)) or 0
            local distance = math.sqrt((ax + ex * t - mouseX) ^ 2 + (ay + ey * t - mouseY) ^ 2)
            if distance < sideDistance then
                -- The same spot in the world, where halfway on the screen is not halfway along.
                local wa, wb = overlay.depth(ctx, a.x, a.y, a.z), overlay.depth(ctx, b.x, b.y, b.z)
                local along = t * wa / math.max(1e-6, wb + (wa - wb) * t)
                best, sideDistance = { side = index, ends = { a, b }, at = { x = a.x + (b.x - a.x) * along, y = a.y + (b.y - a.y) * along, z = a.z + (b.z - a.z) * along } }, distance
            end
        end
    end
    if best then return best end

    return spotOn(object) and { whole = true } or nil
end

---Keeps the outline being edited as it is, for Ctrl+Z to go back to.
local function keepStep()
    local editing = navmeshEditor.editing
    if not editing.object.points then return end

    local points = {}
    for index, point in ipairs(editing.object.points) do points[index] = { x = point.x, y = point.y, z = point.z } end
    editing.steps = editing.steps or {}
    table.insert(editing.steps, points)
end

---Takes back the last change of the edit under way.
function navmeshEditor.undoStep()
    local editing = navmeshEditor.editing
    if navmeshEditor.turning then
        navmeshEditor.endTurn(false)
        return
    end
    local points = editing and editing.steps and table.remove(editing.steps)
    if not points then return end

    grab, hover = nil, nil
    editing.object.points = points
    edited()
end

---Takes hold of points with the mouse.
---@param points table[]
---@param side table? The spot on the side they are the ends of, when it is a side that is held.
local function take(points, side)
    local first = points[1]
    local from = side or #points > 1 and spotOn(navmeshEditor.editing.object) or dragTarget(first.z, true) or first

    -- One corner goes where the cursor is; many keep their places round it.
    local anchor = #points > 1 and from or first
    grab = { points = {}, isSide = side ~= nil, z = anchor.z, anchor = { x = anchor.x, y = anchor.y, z = anchor.z }, inAir = areInAir(points) }
    for index, point in ipairs(points) do
        local alone = #points == 1
        grab.points[index] = { point = point, dx = alone and 0 or point.x - from.x, dy = alone and 0 or point.y - from.y, dz = alone and 0 or point.z - from.z }
    end
end

---How high a floor in the air is over the ground.
---@param object navmeshShape
---@return number
function navmeshEditor.heightOf(object)
    local lowest = nil
    for _, point in ipairs(object.points) do
        local ground = groundUnder(point)
        if ground and (not lowest or point.z - ground < lowest) then lowest = point.z - ground end
    end
    return lowest or 0
end

---The height of the spot straight over or under a point that the mouse is nearest to.
local function heightAtMouse(point)
    local origin = GetPlayer():GetFPPCameraComponent():GetLocalToWorld():GetTranslation()
    local ray = editor.getScreenToWorldRay()
    local flat = ray.x * ray.x + ray.y * ray.y
    if flat < 0.001 then return point.z end
    local far = ((point.x - origin.x) * ray.x + (point.y - origin.y) * ray.y) / flat
    if far <= 0 then return point.z end
    return math.max(point.z - 5, math.min(point.z + 5, origin.z + ray.z * far))
end

---Moves what is held up or down with the mouse. A floor in the air stays flat.
---@param object table
local function raiseHeld(object)
    local off = heightAtMouse(grab.anchor) - grab.anchor.z
    if math.abs(off) < 0.001 then return end

    local points = {}
    for _, held in ipairs(grab.points) do points[#points + 1] = held.point end
    for _, point in ipairs(isFlying(object) and object.points or points) do point.z = point.z + off end
    grab.z, grab.anchor.z, grab.inAir = grab.z + off, grab.anchor.z + off, true
    if os.clock() >= dragRebuildAt then
        edited()
        dragRebuildAt = os.clock() + DRAG_REBUILD_INTERVAL
    end
end

---Starts turning or sizing the outline being edited: it follows the mouse until the next click.
---@param mode string "rotate" or "scale".
function navmeshEditor.beginTurn(mode)
    local editing = navmeshEditor.editing
    if not editing or not editing.object.points or grab then return end
    if navmeshEditor.turning then navmeshEditor.endTurn(false) end
    keepStep()
    local points = utils.deepcopy(editing.object.points)
    navmeshEditor.turning = { mode = mode, from = points, about = polygon.middle(points), angle = 0, size = 1 }
end

---Ends turning.
---@param keep boolean Whether the outline stays as it was turned.
function navmeshEditor.endTurn(keep)
    local turning, editing = navmeshEditor.turning, navmeshEditor.editing
    navmeshEditor.turning = nil
    if not turning or not editing then return end
    if not keep then
        polygon.turn(editing.object.points, turning.from, turning.about, 0, 1)
        if editing.steps then table.remove(editing.steps) end
    end
    edited()
end

---Turns the outline with the mouse.
local function updateTurn(clicked, undo)
    if clicked or undo then
        navmeshEditor.endTurn(clicked == true)
        return
    end

    local turning = navmeshEditor.turning
    local at = dragTarget(turning.about.z, true)
    if not at then return end
    local x, y = at.x - turning.about.x, at.y - turning.about.y
    local angle, far = math.atan2(y, x), math.sqrt(x * x + y * y)
    -- It starts from where the mouse first is, so nothing jumps.
    if not turning.start then
        turning.start = { angle = angle, far = math.max(far, 0.1) }
        return
    end

    if turning.mode == "rotate" then
        turning.angle = angle - turning.start.angle
        if ImGui.IsKeyDown(ImGuiKey.LeftCtrl) or ImGui.IsKeyDown(ImGuiKey.RightCtrl) then
            local step = math.rad(TURN_STEP)
            turning.angle = math.floor(turning.angle / step + 0.5) * step
        end
    else
        turning.size = math.max(0.05, far / turning.start.far)
    end
    polygon.turn(navmeshEditor.editing.object.points, turning.from, turning.about, turning.angle, turning.size)
    if os.clock() >= dragRebuildAt then
        edited()
        dragRebuildAt = os.clock() + DRAG_REBUILD_INTERVAL
    end
end

local function isDown(...)
    for _, key in ipairs({ ... }) do
        if ImGui.IsKeyDown(key) then return true end
    end
    return false
end

---How the keys held change a drag: "raise", "x", "y", or nil for freely over the ground.
local function dragMode()
    if isDown(ImGuiKey.LeftShift, ImGuiKey.RightShift) then return "raise" end
    -- With CTRL these letters are other shortcuts.
    if isDown(ImGuiKey.LeftCtrl, ImGuiKey.RightCtrl) then return nil end
    return isDown(ImGuiKey.Z) and "raise" or isDown(ImGuiKey.X) and "x" or isDown(ImGuiKey.Y) and "y" or nil
end

---Whether the outline being edited can lose a corner.
local function canRemoveCorner()
    local points = navmeshEditor.editing.object.points
    return points ~= nil and #points > 3
end

---Takes a corner out of the outline being edited.
local function removeCorner(corner)
    keepStep()
    local points = navmeshEditor.editing.object.points
    for index, point in ipairs(points) do
        if point == corner then
            table.remove(points, index)
            break
        end
    end
    hover = nil
    edited()
end

---Editing one item: its corners, sides and middle are the only things the mouse reaches.
local function updateEdit(ctx, clicked, undo, mouseX, mouseY)
    local object = navmeshEditor.editing.object

    if navmeshEditor.turning then
        hover = nil
        updateTurn(clicked, undo)
        return
    end

    if grab then
        if not ImGui.IsMouseDown(ImGuiMouseButton.Left) then
            -- A click that moved nothing and added no corner is no step.
            local steps = navmeshEditor.editing.steps
            if steps and not grab.moving and #steps > 0 and #steps[#steps] == #object.points then table.remove(steps) end
            grab = nil
            if object.from then
                navmeshEditor.editing.object = relayPrefab(object)
            end
            edited()
        elseif grab.moving or ImGui.IsMouseDragging(ImGuiMouseButton.Left, DRAG_PIXELS) then
            grab.moving = true
            local mode = dragMode()
            if mode == "raise" then
                raiseHeld(object)
                return
            end
            -- What is under the cursor is the ground: what is in the air keeps its height.
            local to = #grab.points == 1 and not isFlying(object) and navmeshEditor.snapped or dragTarget(grab.z, mode ~= nil or isFlying(object) or grab.inAir)
            if not to then return end
            if mode then to = { x = mode == "y" and grab.anchor.x or to.x, y = mode == "x" and grab.anchor.y or to.y, z = to.z } end
            grab.z = to.z
            for _, held in ipairs(grab.points) do
                held.point.x, held.point.y, held.point.z = to.x + held.dx, to.y + held.dy, to.z + held.dz
            end
            if os.clock() >= dragRebuildAt then
                edited()
                dragRebuildAt = os.clock() + DRAG_REBUILD_INTERVAL
            end
        end
        return
    end

    hover = findHover(ctx, mouseX, mouseY)
    local alt = isDown(ImGuiKey.LeftAlt, ImGuiKey.RightAlt)
    if clicked and alt and hover and hover.point then
        if canRemoveCorner() then removeCorner(hover.point) end
    elseif clicked and alt and hover and hover.side then
        -- Held on, the new corner is dragged.
        keepStep()
        table.insert(object.points, hover.side + 1, hover.at)
        take({ hover.at })
        edited()
    elseif clicked and hover then
        keepStep()
        if hover.point then
            take({ hover.point })
        elseif hover.side then
            take(hover.ends, hover.at)
        else
            take(object.points)
        end
    end
end

---No tool: a click selects what it is on, as it does in the Spawned tab.
local function updateSelect(ctx, clicked, undo, mouseX, mouseY)
    if clicked then
        local ctrl = ImGui.IsKeyDown(ImGuiKey.LeftCtrl) or ImGui.IsKeyDown(ImGuiKey.RightCtrl)
        local object = pick(ctx, mouseX, mouseY)
        if object or not ctrl then navmeshEditor.select(object, ctrl) end
    elseif undo then
        navmeshEditor.select(nil)
    end
end

---Scan: a click picks a suggestion.
local function updateScan(ctx, clicked, undo, mouseX, mouseY)
    if clicked then
        scan.selected = suggestionMarked(ctx, mouseX, mouseY) or suggestionUnder()
    elseif undo then
        scan.selected = nil
    end
end

local hotkeysReady = false

---The keys of the Navmesh tab.
local function registerHotkeys()
    hotkeysReady = true

    local function ready() return navmeshEditor.isActive() and not input.isUIInputActive() end
    local function idle() return ready() and not navmeshEditor.editing end
    local function ctrl(key, run, condition)
        input.registerImGuiHotkey({ key, ImGuiKey.LeftCtrl }, run, condition)
        input.registerImGuiHotkey({ key, ImGuiKey.RightCtrl }, run, condition)
    end
    local function scanning() return navmeshEditor.tool == navmeshEditor.tools.scan and scan.selected ~= nil end

    -- The rest of the keys are the Spawned tab's own.
    ctrl(ImGuiKey.Z, function() if navmeshEditor.editing then navmeshEditor.undoStep() end end, ready)
    ctrl(ImGuiKey.M, function() navmeshEditor.merge(navmeshEditor.selectedItems()) end, idle)
    local function editing() return ready() and navmeshEditor.editing ~= nil end
    input.registerImGuiHotkey({ ImGuiKey.R }, function() navmeshEditor.beginTurn("rotate") end, editing)
    input.registerImGuiHotkey({ ImGuiKey.S }, function()
        if not (ImGui.IsKeyDown(ImGuiKey.LeftCtrl) or ImGui.IsKeyDown(ImGuiKey.RightCtrl)) then navmeshEditor.beginTurn("scale") end
    end, editing)
    input.registerImGuiHotkey({ ImGuiKey.Delete }, function()
        if scanning() then scan.reject(scan.selected) end
    end, idle)
    input.registerImGuiHotkey({ ImGuiKey.Enter }, function()
        if navmeshEditor.turning then
            navmeshEditor.endTurn(true)
        elseif navmeshEditor.editing then
            navmeshEditor.acceptEdit()
        elseif scanning() then
            scan.accept(scan.selected)
        end
    end, ready)
    input.registerImGuiHotkey({ ImGuiKey.Escape }, function()
        if navmeshEditor.turning then
            navmeshEditor.endTurn(false)
        elseif navmeshEditor.editing then
            navmeshEditor.cancelEdit()
        else
            navmeshEditor.select(nil)
            scan.selected = nil
        end
    end, ready)
end

---With CTRL held, puts the cursor on the corner or edge it is nearest to: of what is drawn, or of the
---navmesh.
local function updateSnap(ctx, hovered, mouseX, mouseY)
    navmeshEditor.snapped = nil
    local tool, tools = navmeshEditor.tool, navmeshEditor.tools
    local drawing = not navmeshEditor.editing and (tool == tools.floor or tool == tools.cut or tool == tools.split or tool == tools.stairs or tool == tools.link)
    local dragging = grab ~= nil and #grab.points == 1
    if not hovered or not (drawing or dragging) then return end
    if not (ImGui.IsKeyDown(ImGuiKey.LeftCtrl) or ImGui.IsKeyDown(ImGuiKey.RightCtrl)) then return end

    local held = dragging and grab.points[1].point or nil
    local near = navmeshEditor.cursor or held
    if not near then return end

    local now = os.clock()
    if not border.at or now - border.time > SNAP_SECONDS or (border.at.x - near.x) ^ 2 + (border.at.y - near.y) ^ 2 > SNAP_MOVE * SNAP_MOVE then
        border.at, border.time = { x = near.x, y = near.y }, now
        border.flat = builder.available() and Game.WBNavBorder(Vector4.new(near.x, near.y, near.z, 1), SNAP_REACH, 3, 0) or {}
    end

    local corner, cornerDistance, edge, edgeDistance = nil, SNAP_PIXELS, nil, SNAP_PIXELS
    local function try(a, b)
        if a == held or b == held then return end
        local ax, ay = overlay.project(ctx, a.x, a.y, a.z)
        local bx, by = overlay.project(ctx, b.x, b.y, b.z)
        for _, point in ipairs({ { a, ax, ay }, { b, bx, by } }) do
            local distance = point[2] and math.sqrt((point[2] - mouseX) ^ 2 + (point[3] - mouseY) ^ 2) or math.huge
            if distance < cornerDistance then corner, cornerDistance = point[1], distance end
        end
        if not ax or not bx then return end

        local ex, ey = bx - ax, by - ay
        local length = ex * ex + ey * ey
        local t = length > 0 and math.max(0, math.min(1, ((mouseX - ax) * ex + (mouseY - ay) * ey) / length)) or 0
        local distance = math.sqrt((ax + ex * t - mouseX) ^ 2 + (ay + ey * t - mouseY) ^ 2)
        if distance < edgeDistance then
            -- The same spot in the world, where halfway on the screen is not halfway along.
            local wa, wb = overlay.depth(ctx, a.x, a.y, a.z), overlay.depth(ctx, b.x, b.y, b.z)
            local along = t * wa / math.max(1e-6, wb + (wa - wb) * t)
            edge, edgeDistance = { x = a.x + (b.x - a.x) * along, y = a.y + (b.y - a.y) * along, z = a.z + (b.z - a.z) * along, edge = { a, b } }, distance
        end
    end

    for _, shape in ipairs(document.shapes) do
        for index, a in ipairs(shape.points) do try(a, shape.points[index % #shape.points + 1]) end
    end
    local pending = navmeshEditor.pending
    for index = 1, #pending - 1 do try(pending[index], pending[index + 1]) end
    local flat = border.flat
    for n = 1, #flat - 5, 6 do
        try({ x = flat[n], y = flat[n + 1], z = flat[n + 2] }, { x = flat[n + 3], y = flat[n + 4], z = flat[n + 5] })
    end

    -- A corner is reached for before the edges that run to it.
    local to = corner and { x = corner.x, y = corner.y, z = corner.z, edge = edge and edge.edge } or edge
    if not to then return end
    navmeshEditor.snapped = to
    navmeshEditor.cursor = { x = to.x, y = to.y, z = to.z }
end

---Reads the cursor and the mouse for the current tool.
local function update()
    local hovered = input.context.viewport.hovered == true
    navmeshEditor.cursor, navmeshEditor.aimed = nil, nil

    if hovered then
        navmeshEditor.cursor = surface.cursor()
    end

    local ctx = overlay.begin(1, 2)
    if not ctx then return end

    local mouseX, mouseY = ImGui.GetMousePos()
    updateSnap(ctx, hovered, mouseX, mouseY)
    local free = hovered and not input.isUIInputActive()
    local clicked = free and ImGui.IsMouseClicked(ImGuiMouseButton.Left)
    local undo = free and ImGui.IsMouseClicked(ImGuiMouseButton.Right)

    if not hovered and not grab and not rectangle and not navmeshEditor.turning then
        hover = nil
        return
    end

    if navmeshEditor.editing then
        updateEdit(ctx, clicked, undo, mouseX, mouseY)
    elseif navmeshEditor.tool == navmeshEditor.tools.link then
        updateLinkTool(clicked, undo)
    elseif navmeshEditor.tool == navmeshEditor.tools.select or navmeshEditor.tool == navmeshEditor.tools.check then
        updateSelect(ctx, clicked, undo, mouseX, mouseY)
    elseif navmeshEditor.tool == navmeshEditor.tools.scan then
        updateScan(ctx, clicked, undo, mouseX, mouseY)
    elseif navmeshEditor.tool == navmeshEditor.tools.walk then
        updateWalkTool(clicked, undo)
    elseif navmeshEditor.tool == navmeshEditor.tools.door then
        updateDoorTool(clicked)
    elseif navmeshEditor.tool == navmeshEditor.tools.split then
        updateSplitTool(clicked, undo)
    elseif navmeshEditor.tool == navmeshEditor.tools.stairs then
        updateStairsTool(clicked, undo)
    elseif navmeshEditor.tool == navmeshEditor.tools.unlink then
        if clicked and navmeshEditor.cursor then navmeshEditor.removeLink(navmeshEditor.cursor) end
    elseif TWO_CLICKS[navmeshEditor.tool] then
        updateTwoClickTool(clicked, undo)
    else
        updateOutlineTool(ctx, clicked, undo, mouseX, mouseY)
    end
end

---Line pairs round a list of points, closed when `closed` is set.
local function outline(points, closed)
    local flat = {}
    local count = #points

    for i = 1, closed and count or count - 1 do
        local a, b = points[i], points[i % count + 1]
        local n = #flat
        flat[n + 1], flat[n + 2], flat[n + 3], flat[n + 4], flat[n + 5], flat[n + 6] = a.x, a.y, a.z, b.x, b.y, b.z
    end

    return flat
end

-- New floor further than this (metres) from the player is not labelled.
local LABEL_RANGE = 30

---The middle of a list of points.
local function middle(points)
    local x, y, z = 0, 0, 0
    for _, point in ipairs(points) do
        x, y, z = x + point.x / #points, y + point.y / #points, z + point.z / #points
    end
    return { x = x, y = y, z = z }
end

---Draws marks flat on the screen, with the calls of the ones in the world.
local function flatPen(ctx)
    return {
        lines = function(...) overlay.lines(ctx, ...) end,
        dot = function(...) overlay.dot(ctx, ...) end,
        label = function(x, y, z, text, rgb, scale) overlay.badge(ctx, x, y, z, text, rgb, BADGE_TEXT_COLOR, scale or 1) end,
        finish = function() end
    }
end

local SHOWN_SECONDS, shownAt, shownRevision = 3, 0, -1
-- Navmesh is looked for at a corner and this far (metres) round it, and is its own within these.
local SHOWN_REACH, SHOWN_BELOW, SHOWN_ABOVE = 0.15, 0.3, 1.2
-- Navmesh further up than this (metres) is only a corner's own when nothing solid is between them.
local SHOWN_CLEAR = 0.15
-- The ground under the corners of floors in the air, by corner: where it was looked for, and its height.
local postFeet = setmetatable({}, { __mode = "k" })

---Whether something solid is between a corner and the navmesh over it, as with a corner under the ground.
---@param point table
---@param off number How far up the navmesh is.
---@return boolean
local function isCovered(point, off)
    local hit = Game.GetSpatialQueriesSystem():SyncRaycastByCollisionGroup(Vector4.new(point.x, point.y, point.z + off + 0.05, 1),
        Vector4.new(point.x, point.y, point.z + 0.05, 1), "PlayerBlocker", true, false)
    return hit == true
end

---Reads the navmesh's height at the corners of everything that lies on the ground.
local function readShownHeights()
    local now = os.clock()
    if shownRevision == document.revision and now - shownAt < SHOWN_SECONDS then return end
    shownRevision, shownAt = document.revision, now

    local corners, flat = {}, {}
    for _, shape in ipairs(document.shapes) do
        if not isFlying(shape) then
            for _, point in ipairs(shape.points) do
                corners[#corners + 1] = { point = point, shape = shape }
                for _, offset in ipairs({ { 0, 0 }, { 1, 0 }, { 0, 1 }, { -1, 0 }, { 0, -1 } }) do
                    local n = #flat
                    flat[n + 1], flat[n + 2], flat[n + 3] = point.x + offset[1] * SHOWN_REACH, point.y + offset[2] * SHOWN_REACH, point.z
                end
            end
        end
    end
    if #flat == 0 or not builder.available() then return end

    local heights = Game.WBNavHeights(flat, 0)
    local sums = {}
    for index, corner in ipairs(corners) do
        local best = nil
        for side = 0, 4 do
            local n = 2 * ((index - 1) * 5 + side)
            local off = heights[n + 1] - corner.point.z
            if heights[n + 2] ~= navmeshEditor.DRONES and off >= -SHOWN_BELOW and off <= SHOWN_ABOVE and not best then best = off end
        end
        local covered = best ~= nil and best > SHOWN_CLEAR and isCovered(corner.point, best)
        if covered then best = 0 end
        corner.off = best
        local sum = sums[corner.shape] or { 0, 0 }
        if best and not covered then sum[1], sum[2] = sum[1] + best, sum[2] + 1 end
        sums[corner.shape] = sum
    end
    -- A corner with no navmesh by it goes as far up as the others of its outline.
    for _, corner in ipairs(corners) do
        local sum = sums[corner.shape]
        shownHeights[corner.point] = corner.off or (sum[2] > 0 and sum[1] / sum[2]) or 0
    end
end

local function shownPoints(points)
    local out = {}
    for index, point in ipairs(points) do out[index] = { x = point.x, y = point.y, z = point.z + (shownHeights[point] or 0) } end
    return out
end

---The spots on the ground under the corners of a floor in the air.
local function feetOf(points)
    local feet = {}
    for index, point in ipairs(points) do
        local known = postFeet[point]
        if not known or math.abs(known.x - point.x) + math.abs(known.y - point.y) > 0.05 then
            known = { x = point.x, y = point.y, z = groundUnder(point) or point.z }
            postFeet[point] = known
        end
        feet[index] = known
    end
    return feet
end

---@param onlyMarked boolean? Leave out what is neither selected nor under the mouse in the list.
local function drawDocument(pen, onlyMarked)
    readShownHeights()
    local here = GetPlayer():GetWorldPosition()
    local editing = navmeshEditor.editing

    for _, item in ipairs(document.items()) do
        local object = item.object
        local isEditing = editing ~= nil and editing.element == item.element
        local isSelected = item.element.selected
        -- What the mouse is on in the list is ringed, or a group it is in.
        local isHovered, above = false, item.element
        while above and not isHovered do isHovered, above = above.hovered, above.parent end
        if onlyMarked and not isSelected and not isHovered then goto continue end

        -- While one thing is edited the rest stands back.
        local alpha = editing and not isEditing and 90 or 255
        local width, radius = isSelected and 4 or 2, isSelected and 5 or 4
        local ring = isSelected and SELECTED_COLOR or nil

        for _, part in ipairs(isHovered and item.parts or {}) do
            pen.lines(outline(part.points and (isEditing and part.points or shownPoints(part.points)) or { part.from, part.to }, part.points ~= nil), SELECTED_COLOR, 255, 6)
        end
        for _, part in ipairs(item.parts) do
            local points, rgb = part.points, nil
            if points then
                if isFlying(part) then
                    local feet = feetOf(points)
                    for index, foot in ipairs(feet) do pen.lines(outline({ foot, points[index] }, false), colors.get("added"), math.min(alpha, 110), 1) end
                    pen.lines(outline(feet, true), colors.get("added"), math.min(alpha, 110), 1)
                end
                if not isEditing then points = shownPoints(points) end
                -- New floor has the color of things added, whatever its surface: the dots carry that.
                rgb = item.kind == "cut" and colors.get("cutOut") or colors.get("added")
                pen.lines(outline(points, true), rgb, alpha, width)
                if item.kind == "floor" then
                    local centre = middle(points)
                    if (centre.x - here.x) ^ 2 + (centre.y - here.y) ^ 2 <= LABEL_RANGE * LABEL_RANGE then
                        pen.label(centre.x, centre.y, centre.z, (navmeshData.onlyChanges(part) and "Change to: " or "New: ") .. (navmeshEditor.surfaceName(part.surface)), isSelected and SELECTED_COLOR or rgb)
                    end
                    rgb = colors.surface(part.surface)
                end
            else
                points = { part.from, part.to }
                local _, index = document.find(part)
                rgb = part.removed and colors.get("cutOut") or navmeshEditor.linkIssues[index] and DEAD_LINK_COLOR or colors.get("link")
                if part.removed and part == item.object then
                    pen.label((points[1].x + points[2].x) / 2, (points[1].y + points[2].y) / 2, (points[1].z + points[2].z) / 2, "Removed", isSelected and SELECTED_COLOR or rgb)
                end
                pen.lines(outline(points, false), rgb, alpha, width)
            end
            -- What is being edited has its dots on the screen, over everything.
            if not (isEditing and part == editing.object) then
                for _, point in ipairs(points) do pen.dot(point.x, point.y, point.z, rgb, radius, ring) end
            end
        end
        ::continue::
    end
end

---What the mouse does to the spot of the edited item it is on, for the box beside it.
---@return string title
---@return string text
---@return integer[]? rgb
local function describeHandle(alt)
    local object = navmeshEditor.editing.object
    local isLink = object.points == nil
    if grab then
        local what = grab.isSide and "a side" or #grab.points > 1 and "the whole shape" or isLink and "an end of the link" or "a corner"
        local how = ({ raise = " up or down", x = " along X", y = " along Y" })[dragMode()] or ""
        return "Moving " .. what .. how, "Hold X or Y: keep to one axis\nHold Shift or Z: up and down"
            .. (#grab.points == 1 and "\nHold Ctrl: snap to corners and edges" or ""), HANDLE_HELD
    end

    if hover.point then
        if isLink then return "End of the link", "Drag: move" end
        local number = 0
        for index, point in ipairs(object.points) do
            if point == hover.point then number = index end
        end
        local text = canRemoveCorner() and "Drag: move\nAlt+click: remove" or "Drag: move"
        if not alt then return "Corner " .. number, text end
        if canRemoveCorner() then return "Remove corner " .. number, text, HANDLE_REMOVE end
        return "A shape keeps at least 3 corners", text
    elseif hover.side then
        local text = "Drag: move the side\nAlt+click: add a corner"
        if alt then return "Add a corner", text, HANDLE_ADD end
        return "Side", text
    end
    return "Whole shape", "Drag: move\nR: rotate\nS: scale"
end

---The dots of what is being edited, and what the mouse does to the one it is on.
local function drawHandles(ctx)
    local alt = isDown(ImGuiKey.LeftAlt, ImGuiKey.RightAlt)
    local held = {}
    for _, one in ipairs(grab and grab.points or {}) do held[one.point] = true end
    local side = not grab and not alt and hover and hover.ends
    if side then overlay.lines(ctx, outline(side, false), HANDLE_HOVER, 255, 4) end

    for _, point in ipairs(editPoints()) do
        local rgb = HANDLE_COLOR
        if held[point] then
            rgb = HANDLE_HELD
        elseif not grab and hover and (hover.point == point or hover.whole or side and (side[1] == point or side[2] == point)) then
            rgb = hover.point and alt and canRemoveCorner() and HANDLE_REMOVE or HANDLE_HOVER
        end
        overlay.dot(ctx, point.x, point.y, point.z, rgb, rgb == HANDLE_COLOR and HANDLE_RADIUS or HANDLE_RADIUS + 2, HANDLE_EDGE)
    end
    if not grab and alt and hover and hover.side then
        overlay.dot(ctx, hover.at.x, hover.at.y, hover.at.z, HANDLE_ADD, HANDLE_RADIUS, HANDLE_EDGE)
    end

    if (grab or hover) and not navmeshEditor.turning then
        local mouseX, mouseY = ImGui.GetMousePos()
        local title, text, rgb = describeHandle(alt)
        overlay.hint(ctx, mouseX, mouseY, title, text, rgb or HANDLE_COLOR)
    end
end

---The name of a navmesh surface. The Navmesh tab fills it in.
---@param area integer
---@return string
function navmeshEditor.surfaceName(area)
    return "area " .. area
end

-- Metres between the stripes of a gap that is there on purpose. A big one has them further apart, so there are never more than so many.
local STRIPE_GAP, MOST_STRIPES = 0.35, 60

---Slanted stripes over a suggestion's floors, broken where something is cut out of them.
---@return number[] flat x, y, z for each end, two ends a line.
local function stripesOf(item)
    local flat = {}
    for _, floor in ipairs(item.floors) do
        local rings = { floor.points }
        for _, cut in ipairs(item.cuts or {}) do rings[#rings + 1] = cut.points end
        -- A stripe is where x + y is the same all along it.
        local from, to = math.huge, -math.huge
        for _, point in ipairs(floor.points) do from, to = math.min(from, point.x + point.y), math.max(to, point.x + point.y) end
        local gap = math.max(STRIPE_GAP * math.sqrt(2), (to - from) / MOST_STRIPES)
        for at = from + gap / 2, to, gap do
            local met = {}
            for _, points in ipairs(rings) do
                local b = points[#points]
                for _, a in ipairs(points) do
                    local before, after = b.x + b.y - at, a.x + a.y - at
                    if (before > 0) ~= (after > 0) then
                        local share = before / (before - after)
                        met[#met + 1] = { b.x + (a.x - b.x) * share, b.y + (a.y - b.y) * share, b.z + (a.z - b.z) * share }
                    end
                    b = a
                end
            end
            table.sort(met, function(a, b) return a[1] < b[1] end)
            for index = 1, #met - 1, 2 do
                for side = index, index + 1 do
                    for axis = 1, 3 do flat[#flat + 1] = met[side][axis] end
                end
            end
        end
    end
    return flat
end

---What the scan suggests, numbered as the Navmesh tab lists it.
local function drawScan(pen)
    -- How far the scan looks. While it does, a ring sweeps out to there with its trail fading behind.
    if navmeshEditor.tool ~= navmeshEditor.tools.scan then return end

    pen.lines(outline(scan.ring(1), true), PENDING_COLOR, 200, 2)
    if scan.running then
        local head = os.clock() / SWEEP_SECONDS % 1
        for n = 0, SWEEP_TRAIL do
            local share = head - n * SWEEP_GAP
            if share > 0 then
                pen.lines(outline(scan.ring(share), true), PENDING_COLOR, 220 * (1 - n / (SWEEP_TRAIL + 1)) ^ 2, n == 0 and 4 or 2)
            end
        end
    end

    for index, item in ipairs(scan.suggestions) do
        local picked = index == scan.selected or index == scan.hovered
        local rgb = item.kind == "cut" and colors.get("cutOut") or item.kind == "door" and colors.surface(10) or item.kind == "ladder" and colors.surface(11) or PENDING_COLOR
        if item.switched then
            rgb = colors.get("switched")
            item.stripes = item.stripes or stripesOf(item)
            pen.lines(item.stripes, rgb, 255, picked and 3 or 2)
        end
        for _, floor in ipairs(item.floors or {}) do
            pen.lines(outline(floor.points, true), rgb, 255, picked and 4 or 2)
        end
        for _, cut in ipairs(item.cuts or {}) do
            pen.lines(outline(cut.points, true), colors.get("cutOut"), 255, picked and 4 or 2)
        end
        for _, door in ipairs(item.doors or {}) do
            pen.lines(outline({ door.front, door.back }, false), colors.surface(10), 255, picked and 5 or 3)
        end
        if item.door then
            pen.lines(outline({ item.door.front, item.door.back }, false), rgb, 255, picked and 5 or 3)
        end
        if item.ladder then
            pen.lines(outline({ item.ladder.bottom, item.ladder.top }, false), rgb, 255, picked and 5 or 3)
        end
        pen.label(item.x, item.y, item.z + 0.3, " " .. index .. " ", picked and SELECTED_COLOR or rgb, picked and 2.2 or 1.6)
    end
end

---What the check found wrong.
local function drawCheck(pen)
    if navmeshEditor.tool ~= navmeshEditor.tools.check then return end

    for index, problem in ipairs(check.problems) do
        local picked = index == check.hovered or (problem.element and problem.element.selected)
        for _, spot in ipairs(problem.spots) do
            pen.dot(spot.x, spot.y, spot.z + 0.2, DEAD_LINK_COLOR, picked and 6 or 4, picked and SELECTED_COLOR or nil)
        end
    end
end

local WALKED_COLOR = { 90, 220, 255 }

---The walk test's marks: the first click, and the way the NPC went on the last test.
local function drawWalk(ctx, pen)
    local foot = navmeshEditor.firstClick
    if foot then
        pen.dot(foot.x, foot.y, foot.z, PENDING_COLOR, 6, SELECTED_COLOR)
        if navmeshEditor.cursor then
            overlay.lines(ctx, outline({ foot, navmeshEditor.cursor }, false), PENDING_COLOR, 255, 2)
        end
    end

    local start = navmeshEditor.walkStart
    if start then
        pen.dot(start.x, start.y, start.z, WALKED_COLOR, 6, SELECTED_COLOR)
        if navmeshEditor.cursor then
            overlay.lines(ctx, outline({ start, navmeshEditor.cursor }, false), WALKED_COLOR, 255, 2)
        end
    end

    local last = walkTest.last
    if last and navmeshEditor.tool == navmeshEditor.tools.walk then
        if #last.samples >= 2 then
            pen.lines(outline(last.samples, false), WALKED_COLOR, 255, 3)
        end
        pen.dot(last.from.x, last.from.y, last.from.z, WALKED_COLOR, 5, SELECTED_COLOR)
        pen.dot(last.to.x, last.to.y, last.to.z, last.outcome == "arrived" and PENDING_COLOR or DEAD_LINK_COLOR, 6, SELECTED_COLOR)
    end
end

---Posts between the ground and the corners of something in the air, so it can be told where that is.
local function drawPosts(pen, ground, corners)
    for index, below in ipairs(ground) do
        pen.lines(outline({ below, corners[index] }, false), PENDING_COLOR, 110, 1)
    end
end

-- Half as wide as a ladder, and how far it stands in front of where the climber starts, metres.
local LADDER_HALF, LADDER_AHEAD = 0.25, 0.6

---Lights up the ladder or door the mouse is on, with where NPCs get on and off, and says what a click does.
local function drawAimed(ctx)
    local aimed = navmeshEditor.aimed
    local layout = aimed.layout
    local rgb = aimed.state and HANDLE_HOVER or aimed.bare and HANDLE_HELD or HANDLE_ADD
    local title, text

    if aimed.kind == "door" then
        overlay.lines(ctx, outline({ layout.front, layout.back }, false), rgb, 255, 4)
        for _, point in ipairs({ layout.front, layout.back }) do overlay.dot(ctx, point.x, point.y, point.z, rgb, HANDLE_RADIUS, HANDLE_EDGE) end
        if aimed.state == "joined" then
            title, text = "Door", "NPCs can already get through"
        elseif aimed.state then
            title, text = "Door", "It already has a link"
        else
            title, text = "Door", "Click: add its link"
        end
    elseif aimed.state == "floorless" then
        title, text = "Ladder", "No floor found at one end\nHold Alt: place it by hand"
    else
        local bottom, top, landing = layout.bottom, layout.top, layout.landing
        local dx, dy = top.x - bottom.x, top.y - bottom.y
        local length = math.sqrt(dx * dx + dy * dy)
        local fx, fy = dx / length, dy / length
        local x, y = bottom.x + fx * LADDER_AHEAD, bottom.y + fy * LADDER_AHEAD
        local rx, ry = fy * LADDER_HALF, -fx * LADDER_HALF
        overlay.lines(ctx, outline({ { x = x - rx, y = y - ry, z = bottom.z }, { x = x + rx, y = y + ry, z = bottom.z }, { x = x + rx, y = y + ry, z = top.z }, { x = x - rx, y = y - ry, z = top.z } }, true), rgb, 255, 4)
        for _, point in ipairs({ bottom, landing }) do overlay.dot(ctx, point.x, point.y, point.z, rgb, HANDLE_RADIUS, HANDLE_EDGE) end

        title = string.format("Ladder, %.1f m", top.z - bottom.z)
        if aimed.state then
            title, text = "Ladder", "It already has its links\nHold Alt: place one by hand"
        else
            text = "Click: add its links\nHold Alt: place it by hand"
            if aimed.bare then
                text = (aimed.bare == "both" and "No navmesh at either end: draw floor there" or "No navmesh at the " .. aimed.bare .. ": draw floor there") .. "\n" .. text
            end
        end
    end

    local mouseX, mouseY = ImGui.GetMousePos()
    overlay.hint(ctx, mouseX, mouseY, title, text, rgb)
end

---What the Ladder, Door, Stairs and Remove link tools are about to do.
local function drawToolPreview(ctx, pen)
    local cursor, tool, tools = navmeshEditor.cursor, navmeshEditor.tool, navmeshEditor.tools
    if navmeshEditor.aimed then drawAimed(ctx) end

    if tool == tools.stairs then
        local clicks = navmeshEditor.stairClicks
        for _, point in ipairs(clicks) do pen.dot(point.x, point.y, point.z, PENDING_COLOR, 5, SELECTED_COLOR) end
        if not cursor or not clicks[1] then return end
        local corners, run = nil, 0
        if clicks[2] then corners, run = stairCorners(clicks[1], clicks[2], cursor) end
        overlay.lines(ctx, outline(corners or { clicks[1], clicks[2] or cursor }, corners ~= nil), PENDING_COLOR, 255, 2)
        if corners then
            local rise = math.abs(corners[3].z - (corners[1].z + corners[2].z) / 2)
            overlay.badge(ctx, cursor.x, cursor.y, cursor.z, string.format("%.1f m up, %.0f deg", rise, math.deg(math.atan2(rise, run))), PENDING_COLOR, BADGE_TEXT_COLOR, 1)
        end
    elseif tool == tools.unlink then
        local now = os.clock()
        if not cursor then
            linkUnder = {}
        elseif now - linkUnderAt >= 0.1 and builder.available() then
            linkUnder, linkUnderAt = gameLinks.at(cursor), now
        end
        for _, link in ipairs(linkUnder) do overlay.lines(ctx, outline({ link.from, link.to }, false), DEAD_LINK_COLOR, 255, 5) end
    end
end

-- What follows the cursor is drawn flat, so that it is exactly on it.
local function drawPending(ctx, pen)
    local cursor = navmeshEditor.cursor
    local pending = navmeshEditor.pending
    drawToolPreview(ctx, pen)

    if #pending > 0 then
        local points = {}
        for _, point in ipairs(pending) do table.insert(points, placed(point)) end

        pen.lines(outline(points, false), PENDING_COLOR, 255, 2)
        for index, point in ipairs(points) do
            pen.dot(point.x, point.y, point.z, PENDING_COLOR, index == 1 and 6 or 4, index == 1 and SELECTED_COLOR or nil)
        end
        if points[1].z ~= pending[1].z then
            pen.lines(outline(pending, #pending >= 3), PENDING_COLOR, 110, 1)
            drawPosts(pen, pending, points)
        end
        -- The edge to the cursor, and back to the first corner once the outline could close.
        if cursor then
            local at = placed(cursor)
            overlay.lines(ctx, outline({ points[#points], at }, false), PENDING_COLOR, 255, 2)
            if #points >= 2 then overlay.lines(ctx, outline({ at, points[1] }, false), PENDING_COLOR, 255, 2) end
        end
    end
    if rectangle then
        local corners, along, across = nil, 0, 0
        if cursor then corners, along, across = rectangleCorners(cursor) end
        if corners then
            local lift = placed(corners[1]).z - corners[1].z
            for index, corner in ipairs(corners) do corners[index] = { x = corner.x, y = corner.y, z = lift > 0 and corners[1].z + lift or corner.z } end
            overlay.lines(ctx, outline(corners, true), PENDING_COLOR, 255, 2)
            overlay.badge(ctx, cursor.x, cursor.y, cursor.z, string.format("%.1f x %.1f m", along, across), PENDING_COLOR, BADGE_TEXT_COLOR, 1)
        end
        pen.dot(rectangle.from.x, rectangle.from.y, rectangle.from.z, PENDING_COLOR, 6, SELECTED_COLOR)
    end
    if cursor and navmeshEditor.tool == navmeshEditor.tools.floor then
        local at = placed(cursor)
        if settings.navmeshFloorSurface == navmeshEditor.DRONES then
            overlay.lines(ctx, outline({ cursor, at }, false), PENDING_COLOR, 160, 2)
            overlay.dot(ctx, at.x, at.y, at.z, PENDING_COLOR, 5, SELECTED_COLOR)
        end
    end

    if navmeshEditor.linkStart then
        local start = navmeshEditor.linkStart
        if cursor then
            overlay.lines(ctx, outline({ start, cursor }, false), PENDING_COLOR, 255, 2)
        end
        pen.dot(start.x, start.y, start.z, PENDING_COLOR, 5, SELECTED_COLOR)
    end

    if cursor and not navmeshEditor.aimed and navmeshEditor.tool ~= navmeshEditor.tools.select and navmeshEditor.tool ~= navmeshEditor.tools.scan then
        overlay.dot(ctx, cursor.x, cursor.y, cursor.z, PENDING_COLOR, 3, nil)
    end

    local snapped, turning = navmeshEditor.snapped, navmeshEditor.turning
    if snapped then
        if snapped.edge then overlay.lines(ctx, outline(snapped.edge, false), SNAP_COLOR, 200, 3) end
        overlay.dot(ctx, snapped.x, snapped.y, snapped.z, SNAP_COLOR, 6, SELECTED_COLOR)
    end
    if turning then
        local about = turning.about
        local text = turning.mode == "rotate" and string.format("%.0f deg", math.deg(turning.angle)) or string.format("%.0f %%", turning.size * 100)
        overlay.dot(ctx, about.x, about.y, about.z, PENDING_COLOR, 5, SELECTED_COLOR)
        overlay.badge(ctx, about.x, about.y, about.z + 0.2, text, PENDING_COLOR, BADGE_TEXT_COLOR, 1.2)
    end
end

-- Whether what a build before a reload left in the navmesh has been taken out.
local cleared = false

---Called every frame in the world. Builds a changed file into the game's navmesh, and while the
---editor is on draws the file and, with the CET overlay open, takes the mouse.
---@param overlayOpen boolean Whether the CET overlay is open.
local function frame(overlayOpen)
    document.sync()
    local editing = navmeshEditor.editing
    if editing and (not editing.element.parent or (editing.element.shape or (editing.element.links or {})[1]) ~= editing.object) then
        -- It was deleted, or an undo replaced it.
        navmeshEditor.editing, navmeshEditor.turning = nil, nil
        grab, hover = nil, nil
    end

    if not hotkeysReady then registerHotkeys() end

    walkTest.tick()
    objects.tick()

    -- The game's tiles come and go as the player moves, and a link can only be put in one that is
    -- loaded: a build that could not place everything is tried again, and so is one made far from here.
    local now = os.clock()
    if builtRevision == document.revision and now >= retryAt and builtLinks > 0 then
        retryAt = now + RETRY_SECONDS
        local position = GetPlayer():GetWorldPosition()
        local moved = builtAt and math.sqrt((position.x - builtAt.x) ^ 2 + (position.y - builtAt.y) ^ 2) or 0
        if (builder.last and not builder.last.ok) or moved > REBUILD_DISTANCE then
            builtRevision = -1
        end
    end

    -- The plugin keeps what it built when CET reloads its mods, and the Spawned tab does not.
    if not cleared and builder.available() then
        cleared = true
        builder.clear()
    end

    if document.revision ~= builtRevision and now - builtTime >= BUILD_INTERVAL and builder.available() then
        builtTime = now
        builtRevision = document.revision
        local position = GetPlayer():GetWorldPosition()
        builtAt = { x = position.x, y = position.y }
        local live = document.live()
        builtLinks = #live.links
        if #live.shapes > 0 or #live.links > 0 or builder.last then
            builder.build(live)
            keepAt = now + KEEP_DELAY
            if navmeshEditor.onBuilt then navmeshEditor.onBuilt() end
        end
        navmeshEditor.checkLinks()
    end

    if navmeshEditor.tool == navmeshEditor.tools.check and checkedRevision ~= document.revision
        and (builtRevision == document.revision or not builder.available()) then
        checkedRevision = document.revision
        navmeshEditor.checkLinks()
        check.run(navmeshEditor.linkIssues)
    end

    if keepAt and now >= keepAt then
        keepAt = nil
        builder.keepTiles()
    end

    -- Going to another tab turns it off.
    if overlayOpen and ImGui.GetFrameCount() - tabFrame > 1 then
        awayFrames = awayFrames + 1
        if awayFrames == LEFT_FRAMES then navmeshEditor.setEnabled(false) end
    end

    scan.tick()
    local isWorking = navmeshEditor.enabled or navmeshEditor.editing ~= nil
    viewer.forceShown = isWorking and navmeshEditor.showLoaded
    local showsAll = isWorking or settings.navmeshShow
    if not showsAll and not overlayOpen then
        worldDraw.clearMarks()
        return
    end

    if overlayOpen and navmeshEditor.isActive() then
        update()
    else
        navmeshEditor.cursor, navmeshEditor.snapped, navmeshEditor.aimed = nil, nil, nil
        grab, hover, rectangle = nil, nil, nil
        if navmeshEditor.turning then navmeshEditor.endTurn(false) end
    end

    local ctx = overlay.begin(1e6, 2e6)
    if not ctx then return end

    local pen = worldDraw.marks() or flatPen(ctx)
    -- With navmesh not shown, only what is picked or pointed at in the Spawned tab.
    drawDocument(pen, not showsAll)
    if navmeshEditor.editing then drawHandles(ctx) end
    if isWorking then
        drawPending(ctx, pen)
        drawWalk(ctx, pen)
        drawScan(pen)
        drawCheck(pen)
    end
    pen.finish()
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
        scan.cancel()
        navmeshEditor.error = tostring(err)
        print("[World Builder] navmesh editor: " .. tostring(err))
    end
end

objects.onMade = function(shapes)
    if #shapes == 0 then
        toast("Nothing selected in the Spawned tab has a size or an outline to use.", "Warning")
        return
    end
end

editor.viewportTool = navmeshEditor

return navmeshEditor
