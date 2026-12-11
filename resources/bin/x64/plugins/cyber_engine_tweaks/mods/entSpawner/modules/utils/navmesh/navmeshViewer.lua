---Reads the navmesh that is loaded round the player from the WorldBuilderNavmesh plugin and
---draws it. The plugin sorts the mesh into groups; this module colors and draws them.

local settings = require("modules/utils/core/settings")
local overlay = require("modules/utils/navmesh/navmeshOverlay")
local worldDraw = require("modules/utils/navmesh/navmeshWorldDraw")
local colors = require("modules/utils/navmesh/navmeshColors")

local navmeshViewer = {}

-- The player has to move this share of the radius before the mesh is read again early.
local MOVE_SHARE = 0.25

-- Seconds between reads of what is under the player.
local PROBE_INTERVAL = 0.25

-- Point kinds of WBNavViewPoints and WBNavViewFloats.
local KIND_OUTER, KIND_INNER, KIND_FILL, KIND_LINKS, KIND_LABELS = 0, 1, 2, 3, 4

-- navNavAreaID names.
local AREA_NAMES = {
    [0] = "Unwalkable", [1] = "Terrain", [2] = "Crouchable", [3] = "Regular", [4] = "Road", [5] = "Pavement",
    [10] = "Door", [11] = "Ladder", [12] = "Jump", [14] = "Elevator", [15] = "Stairs", [16] = "Drones",
    [17] = "Exploration"
}
local LINK_HEAD = 0.6 -- metres, the arrow head's length
local LINK_POST = 1.0 -- metres, the post at each end

---@class navmeshLegendRow
---@field name string
---@field rgb integer[]
---@field polys integer

---One row per drawn group.
---@type navmeshLegendRow[]
navmeshViewer.legend = {}
---The plugin's one-line account of the last read.
navmeshViewer.summary = ""
---What is under the player.
navmeshViewer.probe = ""
---Why nothing is drawn, or "" when the viewer works.
navmeshViewer.status = ""

local scene = { groups = {}, links = {}, labels = {} }
local lastBuild = -1e9
local lastPos = nil
local lastKey = nil
local probeAt = -1e9
local shown = false

---Whether the WorldBuilderNavmesh plugin's natives are there.
---@return boolean
function navmeshViewer.pluginReady()
    local ok, text = pcall(function() return Game.WBNavStatus() end)
    return ok and type(text) == "string"
end

---A group key from the plugin ("area:4 123") as a name, a color and a polygon count.
---@param entry string
---@param index integer
---@return navmeshLegendRow
local function describe(entry, index)
    local key, count = entry:match("^(%S+) (%d+)$")
    local kind, rest = (key or entry):match("^(%a+):(.*)$")
    local name, rgb = key or entry, colors.cycle(index)

    if kind == "area" then
        local id = tonumber(rest) or 3
        name = (AREA_NAMES[id] or "Area") .. " (" .. rest .. ")"
        rgb = colors.surface(id)
    elseif kind == "layer" then
        name = "Game, layer " .. rest
        rgb = rest == "0" and colors.get("gameLayer") or colors.cycle((tonumber(rest) or 0) + 1)
    elseif kind == "tool" then
        name = "Added, layer " .. rest
        rgb = colors.get("added")
    elseif kind == "tile" then
        name = "Tile " .. rest
    elseif kind == "island" then
        name = "Island " .. rest
    end

    return { name = name, rgb = rgb, polys = tonumber(count) or 0 }
end

---An off-mesh connection as flat line pairs: the line itself, a post at each end so it can be
---found on the ground, and a head at the end it leads to (at both ends when it runs both ways).
---@param a Vector4
---@param b Vector4
---@param twoWay boolean
---@return number[]
local function linkShape(a, b, twoWay)
    local flat = {}
    local function add(x1, y1, z1, x2, y2, z2)
        local n = #flat
        flat[n + 1], flat[n + 2], flat[n + 3], flat[n + 4], flat[n + 5], flat[n + 6] = x1, y1, z1, x2, y2, z2
    end

    add(a.x, a.y, a.z, b.x, b.y, b.z)
    add(a.x, a.y, a.z, a.x, a.y, a.z + LINK_POST)
    add(b.x, b.y, b.z, b.x, b.y, b.z + LINK_POST)

    local dx, dy, dz = b.x - a.x, b.y - a.y, b.z - a.z
    local length = math.sqrt(dx * dx + dy * dy + dz * dz)
    if length < 0.01 then return flat end
    dx, dy, dz = dx / length, dy / length, dz / length

    -- A sideways direction for the head: level, and square to the line seen from above.
    local sx, sy = -dy, dx
    local level = math.sqrt(sx * sx + sy * sy)
    if level < 0.01 then sx, sy = 1, 0 else sx, sy = sx / level, sy / level end

    local head = math.min(LINK_HEAD, length / 3)
    local function addHead(tip, sign)
        local bx, by, bz = tip.x - sign * dx * head, tip.y - sign * dy * head, tip.z - sign * dz * head
        add(tip.x, tip.y, tip.z, bx + sx * head / 2, by + sy * head / 2, bz)
        add(tip.x, tip.y, tip.z, bx - sx * head / 2, by - sy * head / 2, bz)
    end

    addHead(b, 1)
    if twoWay then addHead(a, -1) end

    return flat
end

---Whether the mesh is drawn in the world by the game's renderer, not flat on the screen.
---@return boolean
local function inWorld()
    return settings.navmeshDrawFlat ~= true and worldDraw.backend() ~= nil
end

-- How far each point is moved toward the camera when drawn in the world, as a share of its
-- distance. A line lying exactly on a surface wins and loses the depth test on alternate frames.
local WORLD_BIAS = 0.01

local function toPoints(flat)
    local points = {}
    for i = 1, #flat - 2, 3 do
        points[#points + 1] = Vector4.new(flat[i], flat[i + 1], flat[i + 2], 1)
    end
    return points
end

local function clear()
    scene = { groups = {}, links = {}, labels = {} }
    navmeshViewer.legend = {}
    worldDraw.clear()
end

---Sends the scene to the game's renderer once; it stays until the next clear.
local function sendToWorld()
    local labelText = colors.get("labelText")
    worldDraw.begin()
    for index, group in ipairs(scene.groups) do
        local id = index - 1
        if group.fill then worldDraw.triangles(Game.WBNavViewPoints(id, KIND_FILL), group.rgb, settings.navmeshFillOpacity * 255) end
        if group.inner then worldDraw.lines(Game.WBNavViewPoints(id, KIND_INNER), group.rgb, settings.navmeshInnerOpacity * 255, "inner") end
        worldDraw.lines(Game.WBNavViewPoints(id, KIND_OUTER), group.rgb, 255, "outline")
    end
    for _, link in ipairs(scene.links) do
        worldDraw.lines(toPoints(link.flat), link.rgb, 255, "link")
        if settings.navmeshLabels then
            worldDraw.text(Vector4.new(link.x, link.y, link.z, 1), link.text, labelText, settings.navmeshLabelScale)
        end
    end
    for _, label in ipairs(scene.labels) do
        worldDraw.text(Vector4.new(label.x, label.y, label.z, 1), label.text, labelText, settings.navmeshLabelScale)
    end
end

---Reads the mesh round a position and rebuilds what is drawn.
---@param pos Vector4
local function build(pos)
    local world = inWorld()
    local eye = pos
    if world then
        eye = GetPlayer():GetFPPCameraComponent():GetLocalToWorld():GetTranslation()
    end
    local keys = Game.WBNavViewBuild(pos, settings.navmeshRadius, settings.navmeshHeight, settings.navmeshAgent,
        settings.navmeshColorBy, eye, world and WORLD_BIAS or 0)
    clear()
    navmeshViewer.summary = keys[1] or ""

    for i = 2, #keys do
        local row = describe(keys[i], i - 1)
        local group = i - 2
        table.insert(scene.groups, {
            rgb = row.rgb,
            outer = Game.WBNavViewFloats(group, KIND_OUTER),
            inner = settings.navmeshInnerEdges and Game.WBNavViewFloats(group, KIND_INNER) or nil,
            fill = settings.navmeshFill and Game.WBNavViewFloats(group, KIND_FILL) or nil
        })
        table.insert(navmeshViewer.legend, row)
    end

    if settings.navmeshLinks then
        local points = Game.WBNavViewPoints(0, KIND_LINKS)
        local texts = Game.WBNavViewTexts(KIND_LINKS)
        for i = 1, #texts do
            local a, b = points[2 * i - 1], points[2 * i]
            table.insert(scene.links, {
                rgb = colors.get(texts[i]:find("  off", 1, true) and "linkOff" or "link"),
                flat = linkShape(a, b, texts[i]:find("two-way", 1, true) ~= nil),
                x = (a.x + b.x) / 2, y = (a.y + b.y) / 2, z = (a.z + b.z) / 2 + 0.3,
                text = texts[i]
            })
        end
    end

    if settings.navmeshLabels then
        local points = Game.WBNavViewPoints(0, KIND_LABELS)
        local texts = Game.WBNavViewTexts(KIND_LABELS)
        for i = 1, #texts do
            -- A tile's badge takes the color of the layer it is on: the game's, or an added one.
            local rgb = colors.get(texts[i]:find("  tool  ", 1, true) and "added" or "gameLayer")
            table.insert(scene.labels, { x = points[i].x, y = points[i].y, z = points[i].z, text = texts[i], rgb = rgb })
        end
    end

    if world then sendToWorld() end
end

---Everything a rebuild depends on, as one string: a change in it means the mesh is read again.
---@return string
local function settingsKey()
    return table.concat({
        settings.navmeshAgent, settings.navmeshRadius, settings.navmeshHeight, settings.navmeshColorBy,
        tostring(settings.wireframeColorStyle),
        tostring(settings.navmeshFill), tostring(settings.navmeshInnerEdges), tostring(settings.navmeshLabels),
        tostring(settings.navmeshLinks), tostring(settings.navmeshDrawFlat),
        -- Drawn in the world the shapes are sent once, so how they look is part of what a rebuild depends on.
        settings.navmeshWorldLineWidth, settings.navmeshLabelScale, settings.navmeshFillOpacity, settings.navmeshInnerOpacity
    }, "|")
end

---Set by the navmesh editor to show the mesh while it is on, whatever the setting says.
navmeshViewer.forceShown = false

---Makes the next frame read the mesh again.
function navmeshViewer.refresh()
    lastBuild = -1e9
end

-- Shapes of each kind one frame draws. Each kind has its own share: with one shared limit, a
-- view full of fill used it up and the outline, drawn last, went missing.
local FILL_BUDGET, INNER_BUDGET, OUTLINE_BUDGET, LINK_BUDGET = 3000, 2500, 5000, 1000

local function draw()
    -- In the world the game draws what build() sent; there is nothing to do each frame.
    if inWorld() then return end

    local ctx = overlay.begin(settings.navmeshRadius * 0.5, settings.navmeshRadius)
    if not ctx then return end

    local labelText = colors.get("labelText")

    overlay.budget(ctx, FILL_BUDGET)
    for _, group in ipairs(scene.groups) do
        if group.fill then overlay.triangles(ctx, group.fill, group.rgb, settings.navmeshFillOpacity * 255) end
    end
    overlay.budget(ctx, INNER_BUDGET)
    for _, group in ipairs(scene.groups) do
        if group.inner then overlay.lines(ctx, group.inner, group.rgb, settings.navmeshInnerOpacity * 255, 1) end
    end
    overlay.budget(ctx, OUTLINE_BUDGET)
    for _, group in ipairs(scene.groups) do
        overlay.lines(ctx, group.outer, group.rgb, 255, settings.navmeshLineWidth)
    end
    overlay.budget(ctx, LINK_BUDGET)
    for _, link in ipairs(scene.links) do
        overlay.lines(ctx, link.flat, link.rgb, 255, settings.navmeshLineWidth + 1)
        if settings.navmeshLabels then overlay.badge(ctx, link.x, link.y, link.z, link.text, link.rgb, labelText, settings.navmeshLabelScale) end
    end
    for _, label in ipairs(scene.labels) do
        overlay.badge(ctx, label.x, label.y, label.z, label.text, label.rgb, labelText, settings.navmeshLabelScale)
    end

    overlay.finish(ctx)
end

---Reads the mesh again when a setting changed, the player moved or the refresh time passed, then
---draws.
local function update()
    if not (settings.navmeshShow or navmeshViewer.forceShown) then
        if shown then
            clear()
            navmeshViewer.status = ""
        end
        shown = false
        return
    end

    local player = Game.GetPlayer()
    if not player then return end

    if not navmeshViewer.pluginReady() then
        navmeshViewer.status = "The WorldBuilderNavmesh plugin is not loaded. It needs RED4ext and game version 2.5."
        return
    end
    navmeshViewer.status = ""

    local now = os.clock()
    local pos = player:GetWorldPosition()
    local moved = lastPos and math.sqrt((pos.x - lastPos.x) ^ 2 + (pos.y - lastPos.y) ^ 2 + (pos.z - lastPos.z) ^ 2) or 1e9
    local key = settingsKey()

    if not shown or key ~= lastKey or now - lastBuild >= settings.navmeshRefresh or moved > settings.navmeshRadius * MOVE_SHARE then
        build(pos)
        lastBuild, lastPos, lastKey, shown = now, pos, key, true
    end

    if now - probeAt >= PROBE_INTERVAL then
        navmeshViewer.probe = Game.WBNavProbe(pos, settings.navmeshAgent)
        probeAt = now
    end

    draw()
end

---Called every frame, with the CET overlay open or closed. A fault in the viewer is shown in the
---Navmesh tab and switches the viewer off, so it cannot stop the rest of World Builder drawing.
---@param inWorld boolean False in a menu, on a loading screen or with no session: nothing is drawn.
function navmeshViewer.onDraw(inWorld)
    if not inWorld then
        -- The mesh read before a load belongs to a world that is gone.
        if shown then clear() end
        worldDraw.clearMarks()
        shown = false
        return
    end

    local ok, err = pcall(update)
    if not ok then
        settings.navmeshShow = false
        clear()
        shown = false
        navmeshViewer.status = "The navmesh viewer stopped: " .. tostring(err)
    end
end

return navmeshViewer
