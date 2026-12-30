---World shapes drawn with ImGui by projecting them to the screen, in the look of
---`projectedWireframe`. That module asks the game to project each point, which suits a box or a
---spline; a navmesh view has thousands of points, so this one reads the camera once a frame and
---projects with arithmetic.

local navmeshOverlay = {}

-- projectedWireframe's defaults, so the navmesh reads like every other World Builder overlay.
local LINE_THICKNESS = 1.5
local FADE_LIMIT = 0.8
local MIN_LINE_ALPHA = 0x44
local MIN_FILL_ALPHA = 0x08
local BADGE_FONT_RATIO = 0.8
local BADGE_PAD_X, BADGE_PAD_Y, BADGE_ROUNDING = 5, 2, 4

-- Anything nearer the camera plane than this is clipped away, in metres.
local NEAR = 0.08

-- Shapes one frame draws without a budget set by `navmeshOverlay.budget`.
local MAX_SHAPES = 9000

-- Metres ahead of the camera of the point that measures the projection's scale.
local CALIBRATION_DEPTH = 6

---How many shapes the last frame drew.
navmeshOverlay.lastShapes = 0

---@class navmeshOverlayContext
---@field m table Camera eye, axes and scales.
---@field list table ImGui draw list.
---@field cx number Half the screen width.
---@field cy number Half the screen height.
---@field fadeNear number Depth where fading starts.
---@field fadeSpan number Depth over which fading reaches its limit.
---@field fontSize number
---@field shapes integer Shapes drawn so far this frame.

local function clamp(v, lo, hi)
    if v < lo then return lo end
    if v > hi then return hi end
    return v
end

---Packs a color the way ImGui expects it (alpha, blue, green, red from the top byte down).
---@param r integer
---@param g integer
---@param b integer
---@param a number
---@return integer
local function pack(r, g, b, a)
    return clamp(math.floor(a + 0.5), 0, 255) * 0x1000000 + b * 0x10000 + g * 0x100 + r
end

---Reads the active camera as an eye point, three axes and two scales. `ProjectPoint` answers
---after its perspective divide, so it cannot be sampled into a matrix; one call on a point one
---metre right and one metre up at a known depth gives the horizontal and vertical scale.
---@return table?
local function readCamera()
    local cam = Game.GetCameraSystem()
    if not cam then return nil end

    local transform = Transform.new()
    if not cam:GetActiveCameraWorldTransform(transform) then return nil end

    local e = Transform.GetPosition(transform)
    local f, r, u = cam:GetActiveCameraForward(), cam:GetActiveCameraRight(), cam:GetActiveCameraUp()
    local d = CALIBRATION_DEPTH
    local c = cam:ProjectPoint(Vector4.new(e.x + d * f.x + r.x + u.x, e.y + d * f.y + r.y + u.y, e.z + d * f.z + r.z + u.z, 1))
    if not c or c.w <= 0 then return nil end

    return {
        ex = e.x, ey = e.y, ez = e.z,
        fx = f.x, fy = f.y, fz = f.z,
        rx = r.x, ry = r.y, rz = r.z,
        ux = u.x, uy = u.y, uz = u.z,
        sx = c.x * d, sy = c.y * d
    }
end

---A world point in camera terms: x and y still to be divided by w, and w its depth in metres.
local function clip(m, x, y, z)
    local dx, dy, dz = x - m.ex, y - m.ey, z - m.ez
    return m.sx * (dx * m.rx + dy * m.ry + dz * m.rz),
        m.sy * (dx * m.ux + dy * m.uy + dz * m.uz),
        dx * m.fx + dy * m.fy + dz * m.fz
end

---How much alpha is left at a depth: 1 up close, `1 - FADE_LIMIT` at the far end.
local function fade(ctx, w)
    return 1 - FADE_LIMIT * clamp((w - ctx.fadeNear) / ctx.fadeSpan, 0, 1)
end

---Starts a frame of drawing.
---@param fadeNear number Depth in metres where shapes start to fade.
---@param fadeFar number Depth in metres where they have faded the most.
---@return navmeshOverlayContext? ctx Nil when there is no camera to project through.
function navmeshOverlay.begin(fadeNear, fadeFar)
    local m = readCamera()
    if not m then return nil end

    local width, height = GetDisplayResolution()
    return {
        m = m,
        list = ImGui.GetBackgroundDrawList(),
        cx = width / 2,
        cy = height / 2,
        fadeNear = fadeNear,
        fadeSpan = math.max(fadeFar - fadeNear, 0.01),
        fontSize = ImGui.GetFontSize(),
        shapes = 0,
        limit = MAX_SHAPES
    }
end

---Lets the calls that follow draw up to `count` more shapes. Each kind of shape gets its own
---share, so a screen full of one kind cannot use up the frame and leave the next kind undrawn.
---@param ctx navmeshOverlayContext
---@param count integer
function navmeshOverlay.budget(ctx, count)
    ctx.limit = ctx.shapes + count
end

---Ends the frame started by `begin`.
---@param ctx navmeshOverlayContext
function navmeshOverlay.finish(ctx)
    navmeshOverlay.lastShapes = ctx.shapes
end

---Draws line pairs.
---@param ctx navmeshOverlayContext
---@param flat number[] x, y, z for each end, two ends a line.
---@param rgb integer[] { r, g, b }
---@param alpha number 0 to 255.
---@param thickness number? Pixels.
function navmeshOverlay.lines(ctx, flat, rgb, alpha, thickness)
    local m, list, cx, cy = ctx.m, ctx.list, ctx.cx, ctx.cy
    local r, g, b = rgb[1], rgb[2], rgb[3]
    thickness = thickness or LINE_THICKNESS

    for i = 1, #flat - 5, 6 do
        if ctx.shapes >= ctx.limit then return end

        local x1, y1, w1 = clip(m, flat[i], flat[i + 1], flat[i + 2])
        local x2, y2, w2 = clip(m, flat[i + 3], flat[i + 4], flat[i + 5])
        if w1 >= NEAR or w2 >= NEAR then
            -- One end behind the camera plane: cut the line where it crosses.
            if w1 < NEAR then
                local t = (NEAR - w1) / (w2 - w1)
                x1, y1, w1 = x1 + (x2 - x1) * t, y1 + (y2 - y1) * t, NEAR
            elseif w2 < NEAR then
                local t = (NEAR - w2) / (w1 - w2)
                x2, y2, w2 = x2 + (x1 - x2) * t, y2 + (y1 - y2) * t, NEAR
            end

            local sx1, sy1, sx2, sy2 = x1 / w1, y1 / w1, x2 / w2, y2 / w2
            local off = (sx1 < -1 and sx2 < -1) or (sx1 > 1 and sx2 > 1) or (sy1 < -1 and sy2 < -1) or (sy1 > 1 and sy2 > 1)
            if not off then
                local a = math.max(alpha * fade(ctx, math.min(w1, w2)), math.min(alpha, MIN_LINE_ALPHA))
                ImGui.ImDrawListAddLine(list, cx + sx1 * cx, cy - sy1 * cy, cx + sx2 * cx, cy - sy2 * cy, pack(r, g, b, a), thickness)
                ctx.shapes = ctx.shapes + 1
            end
        end
    end
end

---Draws filled triangles. One that reaches behind the camera plane is cut along it, so the part
---in front still shows: the floor under the camera always reaches behind it.
---@param ctx navmeshOverlayContext
---@param flat number[] x, y, z for each corner, three corners a triangle.
---@param rgb integer[] { r, g, b }
---@param alpha number 0 to 255.
function navmeshOverlay.triangles(ctx, flat, rgb, alpha)
    local m, list, cx, cy = ctx.m, ctx.list, ctx.cx, ctx.cy
    local r, g, b = rgb[1], rgb[2], rgb[3]
    -- Corners of the cut shape: three, or four when one corner was behind.
    local px, py, pw = {}, {}, {}

    for i = 1, #flat - 8, 9 do
        if ctx.shapes >= ctx.limit then return end

        px[1], py[1], pw[1] = clip(m, flat[i], flat[i + 1], flat[i + 2])
        px[2], py[2], pw[2] = clip(m, flat[i + 3], flat[i + 4], flat[i + 5])
        px[3], py[3], pw[3] = clip(m, flat[i + 6], flat[i + 7], flat[i + 8])

        local count = 3
        if pw[1] < NEAR or pw[2] < NEAR or pw[3] < NEAR then
            if pw[1] < NEAR and pw[2] < NEAR and pw[3] < NEAR then
                count = 0
            else
                -- Walk the three edges, keeping corners in front and adding a point where an edge crosses the plane.
                local ox, oy, ow = { px[1], px[2], px[3] }, { py[1], py[2], py[3] }, { pw[1], pw[2], pw[3] }
                count = 0
                for j = 1, 3 do
                    local k = j % 3 + 1
                    if ow[j] >= NEAR then
                        count = count + 1
                        px[count], py[count], pw[count] = ox[j], oy[j], ow[j]
                    end
                    if (ow[j] >= NEAR) ~= (ow[k] >= NEAR) then
                        local t = (NEAR - ow[j]) / (ow[k] - ow[j])
                        count = count + 1
                        px[count], py[count], pw[count] = ox[j] + (ox[k] - ox[j]) * t, oy[j] + (oy[k] - oy[j]) * t, NEAR
                    end
                end
            end
        end

        if count >= 3 then
            local sx1, sy1 = px[1] / pw[1], py[1] / pw[1]
            local sx2, sy2 = px[2] / pw[2], py[2] / pw[2]
            local sx3, sy3 = px[3] / pw[3], py[3] / pw[3]
            local sx4, sy4 = sx3, sy3
            if count == 4 then sx4, sy4 = px[4] / pw[4], py[4] / pw[4] end

            local off = (sx1 < -1 and sx2 < -1 and sx3 < -1 and sx4 < -1) or (sx1 > 1 and sx2 > 1 and sx3 > 1 and sx4 > 1)
                or (sy1 < -1 and sy2 < -1 and sy3 < -1 and sy4 < -1) or (sy1 > 1 and sy2 > 1 and sy3 > 1 and sy4 > 1)
            if not off then
                local nearest = math.min(pw[1], pw[2], pw[3])
                local color = pack(r, g, b, math.max(alpha * fade(ctx, nearest), math.min(alpha, MIN_FILL_ALPHA)))
                ImGui.ImDrawListAddTriangleFilled(list, cx + sx1 * cx, cy - sy1 * cy, cx + sx2 * cx, cy - sy2 * cy,
                    cx + sx3 * cx, cy - sy3 * cy, color)
                if count == 4 then
                    ImGui.ImDrawListAddTriangleFilled(list, cx + sx1 * cx, cy - sy1 * cy, cx + sx3 * cx, cy - sy3 * cy,
                        cx + sx4 * cx, cy - sy4 * cy, color)
                end
                ctx.shapes = ctx.shapes + 1
            end
        end
    end
end

---Where a world point lands on the screen.
---@param ctx navmeshOverlayContext
---@param x number
---@param y number
---@param z number
---@return number? sx Pixels from the left, nil when the point is behind the camera.
---@return number? sy Pixels from the top.
function navmeshOverlay.project(ctx, x, y, z)
    local px, py, w = clip(ctx.m, x, y, z)
    if w < NEAR then return nil, nil end

    return ctx.cx + px / w * ctx.cx, ctx.cy - py / w * ctx.cy
end

---How far in front of the camera a world point is, metres.
function navmeshOverlay.depth(ctx, x, y, z)
    local _, _, w = clip(ctx.m, x, y, z)
    return w
end

---Draws a filled dot at a world point, a ring round it when `ring` is set.
---@param ctx navmeshOverlayContext
---@param x number
---@param y number
---@param z number
---@param rgb integer[] { r, g, b }
---@param radius number Pixels.
---@param ring integer[]? Color of a ring round the dot.
function navmeshOverlay.dot(ctx, x, y, z, rgb, radius, ring)
    local sx, sy = navmeshOverlay.project(ctx, x, y, z)
    if not sx then return end

    if ring then
        ImGui.ImDrawListAddCircleFilled(ctx.list, sx, sy, radius + 2, pack(ring[1], ring[2], ring[3], 255))
    end
    ImGui.ImDrawListAddCircleFilled(ctx.list, sx, sy, radius, pack(rgb[1], rgb[2], rgb[3], 255))
    ctx.shapes = ctx.shapes + 1
end

---Draws a text badge centred on a world point.
---@param ctx navmeshOverlayContext
---@param x number
---@param y number
---@param z number
---@param text string
---@param rgb integer[] Badge color, { r, g, b }.
---@param textRgb integer[] Text color, { r, g, b }.
---@param scale number? Size multiplier.
function navmeshOverlay.badge(ctx, x, y, z, text, rgb, textRgb, scale)
    local px, py, w = clip(ctx.m, x, y, z)
    if w < NEAR then return end

    local sx, sy = px / w, py / w
    if sx < -1 or sx > 1 or sy < -1 or sy > 1 then return end

    local ratio = BADGE_FONT_RATIO * (scale or 1)
    local textWidth, textHeight = ImGui.CalcTextSize(text)
    textWidth, textHeight = textWidth * ratio, textHeight * ratio

    local left, top = ctx.cx + sx * ctx.cx - textWidth / 2, ctx.cy - sy * ctx.cy - textHeight / 2
    local a = 255 * fade(ctx, w)
    ImGui.ImDrawListAddRectFilled(ctx.list, left - BADGE_PAD_X, top - BADGE_PAD_Y, left + textWidth + BADGE_PAD_X,
        top + textHeight + BADGE_PAD_Y, pack(rgb[1], rgb[2], rgb[3], a), BADGE_ROUNDING)
    ImGui.ImDrawListAddText(ctx.list, ctx.fontSize * ratio, left, top, pack(textRgb[1], textRgb[2], textRgb[3], a), text)
    ctx.shapes = ctx.shapes + 2
end

---Draws a box beside the mouse: a title, a blank line, then what the mouse and keys do.
---@param ctx navmeshOverlayContext
---@param x number Pixels.
---@param y number Pixels.
---@param title string
---@param text string
---@param rgb integer[] Color of the title.
function navmeshOverlay.hint(ctx, x, y, title, text, rgb)
    local body = "\n\n" .. text
    local width, height = ImGui.CalcTextSize(title .. body)
    ImGui.ImDrawListAddRectFilled(ctx.list, x + 14, y + 14, x + 22 + width, y + 20 + height, pack(20, 20, 20, 180), 4)
    ImGui.ImDrawListAddText(ctx.list, ctx.fontSize, x + 18, y + 17, pack(rgb[1], rgb[2], rgb[3], 255), title)
    ImGui.ImDrawListAddText(ctx.list, ctx.fontSize, x + 18, y + 17, pack(232, 232, 232, 255), body)
    ctx.shapes = ctx.shapes + 3
end

return navmeshOverlay
