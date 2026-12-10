---Draws the loaded navmesh through the game's own debug renderer, in the world: walls hide it and
---it needs no camera maths. The renderer is only reachable through another mod's hooks, so this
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
        Game[prefix .. "_Triangles"](lifted(points), color(rgb, alpha), SECONDS, false, CHANNEL, 0)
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
        Game[prefix .. "_Lines"](lifted(points), color(rgb, alpha), SECONDS, false, CHANNEL, width)
    end
end

---@param position Vector4
---@param text string
---@param rgb integer[]
---@param scale number
function navmeshWorldDraw.text(position, text, rgb, scale)
    Game[prefix .. "_Text"](position, text, color(rgb, 255), SECONDS, CHANNEL, scale * TEXT_SCALE)
end

return navmeshWorldDraw
