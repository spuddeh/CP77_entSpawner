---Draws the loaded navmesh through the game's own debug renderer, in the world: walls hide it unless it
---is set to show through them, and it stays in place as the camera turns, which nothing drawn with ImGui
---does. The renderer is only reachable through another mod's hooks, so this
---uses whichever mod has them: another mod's natives. With neither, the viewer draws flat on the screen with ImGui.

local settings = require("modules/utils/core/settings")

local navmeshWorldDraw = {}

-- Natives are named <prefix>_Lines, <prefix>_Triangles, <prefix>_Text and <prefix>_Clear.
local PREFIXES = { "WBNavDraw" }
-- Shapes are tagged with this, so clearing them leaves every other mod's alone.
local CHANNEL = "wb_navmesh"
-- Shapes stay until cleared; the viewer clears and sends them again on every read of the mesh.
local SECONDS = 3600
-- World text is this many times the label size setting, which is tuned for the flat badges.
local TEXT_SCALE = 1.2
-- A link is drawn this many times as wide as the outline, so it stands out from it.
local LINK_WIDTH_RATIO = 1.5
-- Everything is drawn this far (metres) above the navmesh, which lies on the collision and so
-- sits at or just under the floor that is seen.
local LIFT = 0.05
-- How strongly (0 to 1) the parts hidden behind something still show. A floor laid over the
-- game's own hides the navmesh under it; this keeps it readable.
local XRAY = 0.35

local prefix = nil
local looked = false

---The native prefix of the mod that can draw in the world, nil when none can.
---@return string?
function navmeshWorldDraw.backend()
    if not looked then
        looked = true
        for _, name in ipairs(PREFIXES) do
            if pcall(function() Game[name .. "_Clear"](CHANNEL) end) then
                prefix = name
                break
            end
        end
    end
    return prefix
end

local function color(rgb, alpha)
    -- Fields are set one by one: a Color made from a table comes out black and clear.
    local c = Color.new()
    c.Red, c.Green, c.Blue, c.Alpha = rgb[1], rgb[2], rgb[3], math.floor(alpha + 0.5)
    return c
end

---Removes everything this module drew.
function navmeshWorldDraw.clear()
    if prefix then
        pcall(function() Game[prefix .. "_Clear"](CHANNEL) end)
    end
end

local function lifted(points)
    for _, point in ipairs(points) do
        point.z = point.z + LIFT
    end
    return points
end

---Call before sending shapes: sets how the hidden parts of this module's shapes show.
function navmeshWorldDraw.begin()
    pcall(function() Game[prefix .. "_SetXRay"](CHANNEL, XRAY) end)
end

---@param points Vector4[] Corner triples.
---@param rgb integer[]
---@param alpha number 0 to 255.
function navmeshWorldDraw.triangles(points, rgb, alpha)
    if #points >= 3 then
        Game[prefix .. "_Triangles"](lifted(points), color(rgb, alpha), SECONDS, settings.navmeshDrawFlat == true, CHANNEL, 0)
    end
end

---@param points Vector4[] Point pairs.
---@param rgb integer[]
---@param alpha number 0 to 255.
---@param kind string "outline", "inner" or "link".
function navmeshWorldDraw.lines(points, rgb, alpha, kind)
    if #points >= 2 then
        -- Widths are metres in the world; 0 is the renderer's thinnest line, one pixel at any distance.
        local outline = settings.navmeshWorldLineWidth
        local width = kind == "inner" and 0 or kind == "link" and outline * LINK_WIDTH_RATIO or outline
        Game[prefix .. "_Lines"](lifted(points), color(rgb, alpha), SECONDS, settings.navmeshDrawFlat == true, CHANNEL, width)
    end
end

---@param position Vector4
---@param text string
---@param rgb integer[]
---@param scale number
function navmeshWorldDraw.text(position, text, rgb, scale)
    Game[prefix .. "_Text"](position, text, color(rgb, 255), SECONDS, CHANNEL, scale * TEXT_SCALE)
end

-- The editor's own marks: what is drawn, selected and suggested. They show through everything.
local MARKS = "wb_navmesh_marks"
-- A line this many flat pixels wide is as wide as the loaded navmesh's outline.
local OUTLINE_PIXELS = 2
-- How big a pixel of a flat dot is in the world, metres.
local DOT_PIXEL = 0.003
local LABEL_COLOR = { 255, 255, 255 }
-- Marks are sent again after this many seconds, in case the renderer dropped them.
local MARKS_SECONDS = 10
-- Corners of a dot, as offsets: two pyramids base to base.
local DOT = { { 1, 0, 0 }, { 0, 1, 0 }, { -1, 0, 0 }, { 0, -1, 0 } }

local sentMarks, sentAt = nil, 0

---Removes the editor's marks.
function navmeshWorldDraw.clearMarks()
    if not sentMarks then return end
    sentMarks = nil
    pcall(function() Game[prefix .. "_Clear"](MARKS) end)
end

---Something to draw one frame's marks with, the same calls as the flat ones. Nil when nothing
---can draw in the world. A mark in the world does not shake as the camera turns.
---@return table?
function navmeshWorldDraw.marks()
    if not navmeshWorldDraw.backend() then return nil end

    local pen, hash = {}, 0
    local strokes, dots, labels = {}, {}, {}

    -- The marks are sent only when they differ from the last ones sent.
    local function note(value)
        hash = (hash * 1000003 + math.floor(value * 1000 + 0.5)) % 2147483647
    end
    note(settings.navmeshWorldLineWidth)
    note(settings.navmeshLabelScale)
    local function style(rgb, alpha, size)
        for _, value in ipairs({ rgb[1], rgb[2], rgb[3], alpha, size }) do note(value) end
    end
    local function bucket(map, rgb, alpha, size)
        local k = string.format("%d|%d|%d|%d|%g", rgb[1], rgb[2], rgb[3], alpha, size)
        map[k] = map[k] or { rgb = rgb, alpha = alpha, size = size, points = {} }
        return map[k].points
    end

    ---@param flat number[] x, y, z for each end, two ends a line.
    function pen.lines(flat, rgb, alpha, pixels)
        style(rgb, alpha, pixels)
        local points = bucket(strokes, rgb, alpha, pixels)
        for _, value in ipairs(flat) do
            note(value)
            points[#points + 1] = value
        end
    end

    function pen.dot(x, y, z, rgb, pixels, ring)
        rgb = ring or rgb
        style(rgb, 255, pixels)
        local points = bucket(dots, rgb, 255, pixels)
        for _, value in ipairs({ x, y, z }) do
            note(value)
            points[#points + 1] = value
        end
    end

    function pen.label(x, y, z, text, _, scale)
        -- With nothing behind it, a label in a mark's own color cannot be read.
        local rgb = LABEL_COLOR
        for _, value in ipairs({ x, y, z, #text, text:byte(-1), scale or 1 }) do note(value) end
        labels[#labels + 1] = { x = x, y = y, z = z, text = text, rgb = rgb, scale = scale or 1 }
    end

    function pen.finish()
        local now = os.clock()
        if sentMarks == hash and now - sentAt < MARKS_SECONDS then return end
        Game[prefix .. "_Clear"](MARKS)
        sentMarks, sentAt = hash, now

        for _, stroke in pairs(strokes) do
            local points, p = {}, stroke.points
            for n = 1, #p - 2, 3 do points[#points + 1] = Vector4.new(p[n], p[n + 1], p[n + 2], 1) end
            if #points >= 2 then Game[prefix .. "_Lines"](points, color(stroke.rgb, stroke.alpha), SECONDS, true, MARKS, settings.navmeshWorldLineWidth * stroke.size / OUTLINE_PIXELS) end
        end
        for _, dot in pairs(dots) do
            local points, p, size = {}, dot.points, dot.size * DOT_PIXEL
            for n = 1, #p - 2, 3 do
                local x, y, z = p[n], p[n + 1], p[n + 2]
                local function corner(offset) return Vector4.new(x + offset[1] * size, y + offset[2] * size, z + offset[3] * size, 1) end
                for side, a in ipairs(DOT) do
                    local b = DOT[side % #DOT + 1]
                    for _, offset in ipairs({ a, b, { 0, 0, 1 }, b, a, { 0, 0, -1 } }) do points[#points + 1] = corner(offset) end
                end
            end
            if #points >= 3 then Game[prefix .. "_Triangles"](points, color(dot.rgb, dot.alpha), SECONDS, true, MARKS, 0) end
        end
        for _, label in ipairs(labels) do
            Game[prefix .. "_Text"](Vector4.new(label.x, label.y, label.z, 1), label.text, color(label.rgb, 255), SECONDS, MARKS,
                settings.navmeshLabelScale * TEXT_SCALE * label.scale)
        end
    end

    return pen
end

return navmeshWorldDraw
