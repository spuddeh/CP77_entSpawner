---Colors of everything navmesh draws, in the two variants the global "Wireframe color style"
---setting picks between: 1 = darker shapes with near-white text, 2 = lighter shapes with black text.

local settings = require("modules/utils/core/settings")

local navmeshColors = {}

-- Each entry is { darker, lighter }, each { r, g, b }.
local surfaces = {
    [1] = { { 120, 85, 50 }, { 190, 150, 100 } },   -- Terrain
    [2] = { { 150, 70, 150 }, { 225, 140, 225 } },  -- Crouchable
    [3] = { { 45, 140, 60 }, { 95, 220, 95 } },     -- Regular
    [4] = { { 30, 105, 170 }, { 70, 190, 235 } },   -- Road
    [5] = { { 180, 100, 20 }, { 245, 165, 45 } },   -- Pavement
    [10] = { { 160, 60, 60 }, { 240, 120, 120 } },  -- Door
    [11] = { { 170, 50, 110 }, { 245, 120, 180 } }, -- Ladder
    [12] = { { 20, 130, 130 }, { 80, 220, 220 } },  -- Jump
    [14] = { { 90, 70, 170 }, { 160, 140, 245 } },  -- Elevator
    [15] = { { 120, 60, 170 }, { 190, 130, 240 } }, -- Stairs
    [16] = { { 90, 110, 130 }, { 170, 200, 225 } }  -- Drones
}

-- For groups with no meaning of their own (one color per tile, per island).
local cycle = {
    { { 45, 140, 60 }, { 95, 220, 95 } },
    { { 30, 105, 170 }, { 70, 190, 235 } },
    { { 180, 100, 20 }, { 245, 165, 45 } },
    { { 170, 50, 110 }, { 245, 120, 180 } },
    { { 20, 130, 130 }, { 80, 220, 220 } },
    { { 120, 60, 170 }, { 190, 130, 240 } },
    { { 160, 60, 60 }, { 240, 120, 120 } },
    { { 120, 85, 50 }, { 190, 150, 100 } }
}

local named = {
    gameLayer = { { 0, 45, 153 }, { 0, 127, 255 } },   -- the group wireframe blue
    added = { { 0, 150, 105 }, { 0, 255, 178 } },      -- tiles this tool added
    cutOut = { { 178, 0, 0 }, { 255, 80, 80 } },
    link = { { 190, 140, 20 }, { 255, 204, 51 } },
    linkOff = { { 110, 110, 110 }, { 165, 165, 165 } },
    switched = { { 215, 110, 0 }, { 255, 150, 0 } },   -- a gap that is there on purpose
    labelText = { { 220, 216, 209 }, { 0, 0, 0 } },
    worldText = { { 220, 216, 209 }, { 220, 216, 209 } } -- text in the world has a black edge, so it is always light
}

---@return integer 1 or 2
local function variant()
    return tonumber(settings.wireframeColorStyle) == 2 and 2 or 1
end

---@param name string One of gameLayer, added, cutOut, link, linkOff, switched, labelText, worldText.
---@return integer[] rgb
function navmeshColors.get(name)
    return named[name][variant()]
end

---@param areaId integer Navmesh area id.
---@return integer[] rgb
function navmeshColors.surface(areaId)
    return (surfaces[areaId] or surfaces[3])[variant()]
end

---@param index integer Any positive integer; colors repeat.
---@return integer[] rgb
function navmeshColors.cycle(index)
    return cycle[(index - 1) % #cycle + 1][variant()]
end

---Packs a color for an ImGui draw list (0xAABBGGRR).
---@param rgb integer[]
---@param alpha integer? 0 to 255, default 255.
---@return integer
function navmeshColors.pack(rgb, alpha)
    return (alpha or 255) * 0x1000000 + rgb[3] * 0x10000 + rgb[2] * 0x100 + rgb[1]
end

return navmeshColors
