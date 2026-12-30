---Hands a navmesh document's floors, cut-outs and links to the WorldBuilderNavmesh plugin, which turns them
---into tiles, puts those in the running game's navmesh and keeps them for the next export.

local config = require("modules/utils/core/config")
local logger = require("modules/utils/core/logger")
local navmeshData = require("modules/utils/navmesh/navmeshData")

-- A navmesh resource covers this many cells each way.
local CELLS_PER_RESOURCE = 5

local resourceTable = nil

-- The flags the game gives a link's stand-in polygon, by area: elevators 2, ladders and jumps 0,
-- every other 3.
local POLY_FLAGS = { [14] = 2, [11] = 0, [12] = 0 }

local navmeshBuilder = {}

---@class navmeshBuildResult
---@field ok boolean Every tile went into the live navmesh.
---@field summary string
---@field issues string[] One line per shape or link that was left out or changed.
---@field joined string? How much drawn floor went into the game's own navmesh.

---The outcome of the last build, nil before the first.
---@type navmeshBuildResult?
navmeshBuilder.last = nil

---The 64-bit id a link in the game's navmesh is written with, in decimal: its own when it has one
---(a door's), else one made from where it is. The export finds a link's tags and animation by it.
---@param link table
---@return string
function navmeshBuilder.linkId(link)
    if link.id and link.id ~= "" then return link.id end

    local text = string.format("wbnav|%.3f|%.3f|%.3f|%.3f|%.3f|%.3f", link.from.x, link.from.y, link.from.z, link.to.x, link.to.y, link.to.z)
    return (tostring(FNV1a64(text)):gsub("ULL$", ""))
end

---Where each of the game's navmesh resources lives, keyed "resourceX_resourceY_agent": the
---navigation sector's name, the row of its node in that sector's node data, and how many rows the
---sector has. Read from `data/static/navmesh_resources.json` on first use.
---@return table<string, table>
function navmeshBuilder.resources()
    if not resourceTable then
        resourceTable = config.loadFile("data/static/navmesh_resources.json")
    end
    return resourceTable
end

---Whether a point stands on floor built from the file. A game tile this tool has edited reads as
---the tool's too, but it is still the game's floor, on layer 0; built floor is on a layer above.
function navmeshBuilder.onDrawnFloor(point)
    local text = Game.WBNavProbe(Vector4.new(point.x, point.y, point.z, 1), 0)
    return text:find("  tool  ", 1, true) ~= nil and text:find("layer 0  ", 1, true) == nil
end

-- The surfaces people walk on, and the one a floor gets with none of them beside it.
local WALKED, REGULAR = { [1] = true, [3] = true, [4] = true, [5] = true, [15] = true }, 3
-- A floor's outline is looked at this often along it, and this far either side of it, in metres.
local LOOK_STEP, LOOK_SIDES = 0.5, { -0.6, -0.3, 0.3, 0.6 }

---The surface most of the navmesh along an outline has, for a floor that is to match it.
---@param points table[]
---@return integer area
function navmeshBuilder.surfaceAround(points)
    if not navmeshBuilder.available() then return REGULAR end

    local counts = {}
    for index, a in ipairs(points) do
        local b = points[index % #points + 1]
        local dx, dy, dz = b.x - a.x, b.y - a.y, b.z - a.z
        local length = math.sqrt(dx * dx + dy * dy)
        if length > 0.01 then
            local steps = math.max(1, math.ceil(length / LOOK_STEP))
            for step = 0, steps - 1 do
                local t = (step + 0.5) / steps
                for _, side in ipairs(LOOK_SIDES) do
                    local z = a.z + dz * t
                    local text = Game.WBNavProbe(Vector4.new(a.x + dx * t - dy / length * side, a.y + dy * t + dx / length * side, z, 1), 0)
                    local area, height = text:match("  area (%d+)  .*  height (%-?[%d%.]+)")
                    area = tonumber(area)
                    if WALKED[area] and math.abs(tonumber(height) - z) <= 1 then counts[area] = (counts[area] or 0) + 1 end
                end
            end
        end
    end

    local best = REGULAR
    for area, count in pairs(counts) do
        if count > (counts[best] or 0) then best = area end
    end
    return best
end

---Whether the plugin is there to build with.
---@return boolean
function navmeshBuilder.available()
    local ok, text = pcall(function() return Game.WBNavStatus() end)
    return ok and type(text) == "string"
end

-- How far up or down (metres) a link's end finds navmesh: the height a person steps.
local REACH_HEIGHT = 0.6

---Whether a link's end at a point finds navmesh within the link's radius. The game measures a circle, and its own
---test a square: navmesh past the circle in a corner of the square does not count.
---@param point table
---@param radius number Metres.
---@return boolean
function navmeshBuilder.reaches(point, radius)
    local navigation, player = Game.GetAINavigationSystem(), GetPlayer()
    local at = Vector4.new(point.x, point.y, point.z, 1)
    local function within(half)
        return navigation:IsPointOnNavmesh(player, at, Vector4.new(half, half, REACH_HEIGHT, 1)) == true
    end
    if not within(radius) then return false end
    if within(radius * 0.7) or not navmeshBuilder.available() then return true end

    local flat = Game.WBNavBorder(at, radius + 0.5, 3, 0)
    for n = 1, #flat - 5, 6 do
        local ax, ay, az = flat[n], flat[n + 1], flat[n + 2]
        local ex, ey, ez = flat[n + 3] - ax, flat[n + 4] - ay, flat[n + 5] - az
        local t = math.max(0, math.min(1, ((point.x - ax) * ex + (point.y - ay) * ey) / math.max(1e-6, ex * ex + ey * ey)))
        local dx, dy = point.x - ax - ex * t, point.y - ay - ey * t
        if dx * dx + dy * dy <= radius * radius and math.abs(az + ez * t - point.z) <= REACH_HEIGHT then return true end
    end
    return false
end

---Cuts some of a document's cut-outs out of the game's own navmesh.
---@param shapes navmeshShape[]
---@param wanted fun(shape: navmeshShape): boolean?
---@return string? answer What the plugin said, nil when there was nothing to cut.
local function cutGame(shapes, wanted)
    local cuts = {}
    for _, shape in ipairs(shapes) do
        if shape.kind == "cut" and wanted(shape) and not shape.off and #shape.points >= 3 then
            table.insert(cuts, #shape.points)
            table.insert(cuts, shape.shrink and 1 or 0)
            for _, point in ipairs(shape.points) do
                table.insert(cuts, point.x)
                table.insert(cuts, point.y)
                table.insert(cuts, point.z)
            end
        end
    end
    return #cuts > 0 and Game.WBNavCutGame(cuts) or nil
end

---Builds tiles from a navmesh document and swaps them into the live navmesh in place of the last
---build's.
---@param document { shapes: navmeshShape[], links: navmeshLinkData[], names: table<table, string>? }
---@return navmeshBuildResult
function navmeshBuilder.build(document)
    -- The plugin reads shapes as one flat list: for each, its corner count, cut-out, surface area
    -- id and options (1 shrink edges, 2 change floor already there, 4 only that), then x, y, z for each corner. Links are nine numbers each.
    local areas, areaNames, links, linkNames = {}, {}, {}, {}
    local skipped = {}

    for index, shape in ipairs(document.shapes) do
        local name = document.names and document.names[shape] or string.format("%s %d", shape.kind == "cut" and "Cut-out" or "Floor", index)
        if shape.off or shape.under then
            -- Left out on purpose, or cut before the floors go in.
        elseif #shape.points < 3 then
            table.insert(skipped, name .. " has fewer than three corners and was left out.")
        else
            table.insert(areas, #shape.points)
            table.insert(areas, shape.kind == "cut" and 1 or 0)
            table.insert(areas, shape.surface or 3)
            -- A Drones floor is in the air: it never takes floor people walk on.
            local repaint = shape.repaint and shape.kind ~= "cut" and shape.surface ~= 16
            -- With nothing added there is no edge to keep off, and a strip left at it could be walked.
            local only = navmeshData.onlyChanges(shape)
            table.insert(areas, (shape.shrink and not only and 1 or 0) + (repaint and 2 or 0) + (only and 4 or 0))
            for _, point in ipairs(shape.points) do
                table.insert(areas, point.x)
                table.insert(areas, point.y)
                table.insert(areas, point.z)
            end
            table.insert(areaNames, name)
        end
    end

    -- A link marked for the game's navmesh goes into the game's own tile, as the game's links do;
    -- the others go into the tiles built from the floors.
    local gameLinks, removedLinks = {}, {}
    for index, link in ipairs(document.links) do
        if link.off then
            -- Left out on purpose.
        elseif link.removed then
            table.insert(removedLinks, link)
        elseif link.gameTile then
            table.insert(gameLinks, { index = index, link = link })
        else
            for _, value in ipairs({ link.from.x, link.from.y, link.from.z, link.to.x, link.to.y, link.to.z,
                link.twoWay and 1 or 0, link.radius or 0.5, link.area or 3 }) do
                table.insert(links, value)
            end
            table.insert(linkNames, document.names and document.names[link] or string.format("Link %d", index))
        end
    end

    -- The game's tiles are put back first, so floor, cuts and links are added once however often
    -- this runs. The build then puts floor into them where it can.
    Game.WBNavRestoreGame()
    local underCut = cutGame(document.shapes, function(shape) return shape.under end)
    local lines = Game.WBNavBuild(areas, areaNames, links, linkNames, "World Builder")
    local result = { ok = false, summary = lines[1] or "The plugin gave no answer.", issues = skipped }
    result.ok = result.summary:sub(1, 2) == "ok"

    for index = 2, #lines do
        -- How much floor went into the game's own navmesh is news, not a problem.
        if lines[index]:find("joined to the game's navmesh", 1, true) then
            result.joined = lines[index]
        else
            table.insert(result.issues, lines[index])
        end
    end

    -- Cut-outs marked for it are cut out of the game's own navmesh too, before the links go in.
    navmeshBuilder.lastGameCut = cutGame(document.shapes, function(shape) return shape.gameTile and not shape.under end)
    navmeshBuilder.lastUnderCut = underCut
    for _, answer in pairs({ underCut or "ok", navmeshBuilder.lastGameCut or "ok" }) do
        if answer:sub(1, 2) ~= "ok" then
            result.ok = false
            table.insert(result.issues, "The game's navmesh could not be cut: " .. answer)
        end
    end

    for _, link in ipairs(removedLinks) do
        local answer = Game.WBNavUnlinkGame(link.id, Vector4.new(link.from.x, link.from.y, link.from.z, 1), Vector4.new(link.to.x, link.to.y, link.to.z, 1))
        local name = document.names and document.names[link] or "A removed link"
        if answer == "no such link" then
            table.insert(result.issues, name .. " is no longer in the game's navmesh.")
        elseif answer ~= "ok" and not answer:find("no layer-0 tile", 1, true) then
            result.ok = false
            table.insert(result.issues, name .. " could not be taken out: " .. answer)
        end
    end

    for _, entry in ipairs(gameLinks) do
        local link = entry.link
        local area = link.area or 3
        -- Tags and the animation a link plays are filed with the link when its tile goes in.
        if link.tags or link.smartObject then
            local t, n = link.trajectory or {}, link.node or {}
            Game.WBNavLinkData(navmeshBuilder.linkId(link), table.concat(link.tags or {}, ","), link.smartObject or "", link.linkType or "Custom",
                { t[1] or 0, t[2] or 0, t[3] or 0, t[4] or 0, t[5] or 0, t[6] or 0, n.x or 0, n.y or 0, n.z or 0, n.yaw or 0 })
        end
        local answer = Game.WBNavLinkVanilla(
            Vector4.new(link.from.x, link.from.y, link.from.z, 1), Vector4.new(link.to.x, link.to.y, link.to.z, 1),
            link.radius or 1, link.twoWay == true, area, link.polyFlags or POLY_FLAGS[area] or 3, navmeshBuilder.linkId(link))
        -- A link whose tile is not loaded is somewhere else in the world: it goes in when the
        -- player gets there, and is nothing to report.
        if answer:sub(1, 2) ~= "ok" and not answer:find("no layer-0 tile", 1, true) then
            result.ok = false
            table.insert(result.issues, string.format("%s could not be put in the game's navmesh: %s",
                document.names and document.names[link] or "Link " .. entry.index, answer))
        end
    end

    navmeshBuilder.last = result
    return result
end

---Takes everything built out of the live navmesh and puts the game's own tiles back.
function navmeshBuilder.clear()
    if navmeshBuilder.available() then
        Game.WBNavRestoreGame()
        Game.WBNavRemoveBuilt()
    end
    navmeshBuilder.last = nil
end

---What was last built as an export carries it: each tile's bytes as base64. Nil when that is nothing.
---@param links navmeshLinkData[]
---@return table? navmesh `{ tiles = { { agent = 0, bytes = "..." }, ... } }`
local function exportData(links)
    local removedIds = {}
    for _, link in ipairs(links) do
        if link.removed and not link.off then removedIds[#removedIds + 1] = link.id end
    end

    local tiles = {}
    for _, bytes in ipairs(Game.WBNavBuiltTiles()) do
        table.insert(tiles, { agent = 0, bytes = bytes })
    end

    -- Edited copies of the game's own tiles go out with where each came from: the navigation sector
    -- and node that hold its resource, which the mod deletes so its copy loads in their place.
    local gameTiles = {}
    for _, line in ipairs(Game.WBNavEditedGameTiles()) do
        local agent, x, y, bytes = line:match("^(%d+)|(-?%d+)|(-?%d+)|(.+)$")
        agent, x, y = tonumber(agent), tonumber(x), tonumber(y)
        local key = string.format("%d_%d_%d", math.floor(x / CELLS_PER_RESOURCE), math.floor(y / CELLS_PER_RESOURCE), agent)
        local source = navmeshBuilder.resources()[key]
        if source then
            table.insert(gameTiles, {
                agent = agent, x = x, y = y, bytes = bytes, resource = key,
                sector = source[1], row = source[2], expectedNodes = source[3], removedIds = removedIds
            })
        else
            logger:warn("Navmesh: the game tile at cell " .. x .. ", " .. y .. " belongs to no known resource and was left out of the export.")
        end
    end

    if #tiles == 0 and #gameTiles == 0 then return nil end

    -- What the tile's bytes cannot carry about a link: its tags and the animation it plays. The
    -- import writes them into the table beside the tile, keyed by the link's id.
    local linkData = {}
    for _, link in ipairs(links) do
        if link.gameTile and not link.off and (link.tags or link.smartObject) then
            linkData[navmeshBuilder.linkId(link)] = {
                tags = link.tags or {}, smartObject = link.smartObject, linkType = link.linkType,
                trajectory = link.trajectory, node = link.node
            }
        end
    end

    return { tiles = tiles, gameTiles = gameTiles, linkData = linkData }
end

-- The game's own tiles are kept here as they were before any edit, so that a project can be exported
-- from anywhere. Side of a tile, metres.
local TILE_FILE, TILE_SIZE = "data/navmesh/tile_%d_%d_%d.json", 32.4
-- A tile this near (metres, from the player to its middle) is loaded, so one that is not there does
-- not exist.
local SEEN = 40

---Whether the game's navmesh here already has a World Builder export in it: one of an installed mod.
navmeshBuilder.exportInstalled = false

-- The tiles known to have a file.
local kept = {}

local function gameVersion()
    return Game.GetSystemRequestsHandler():GetGameVersion()
end

---Keeps the game's own tiles that the last build put edited ones in place of, for exports.
function navmeshBuilder.keepTiles()
    if not navmeshBuilder.available() then return end

    local function keep(agent, x, y, bytes)
        local path = string.format(TILE_FILE, agent, x, y)
        if kept[path] then return end
        kept[path] = true
        local known = config.fileExists(path) and config.loadFile(path) or nil
        if known and known.game == gameVersion() and (known.bytes ~= "" or bytes == "") then return end
        config.saveFile(path, { game = gameVersion(), bytes = bytes })
    end

    for index, line in ipairs(Game.WBNavOriginals()) do
        if index == 1 then
            navmeshBuilder.exportInstalled = line == "exported"
        else
            local agent, x, y, bytes = line:match("^(%d+)|(-?%d+)|(-?%d+)|(.+)$")
            if agent then keep(tonumber(agent), tonumber(x), tonumber(y), bytes) end
        end
    end

    local here = GetPlayer():GetWorldPosition()
    for _, line in ipairs(Game.WBNavMissing()) do
        local agent, x, y = line:match("^(%d+)|(-?%d+)|(-?%d+)$")
        agent, x, y = tonumber(agent), tonumber(x), tonumber(y)
        local dx, dy = (x + 0.5) * TILE_SIZE - here.x, (y + 0.5) * TILE_SIZE - here.y
        if dx * dx + dy * dy <= SEEN * SEEN then keep(agent, x, y, "") end
    end
end

---Works out what an export writes for some navmesh, wherever the player is. Nothing that is loaded
---changes.
---@param all navmeshProjectData Of every project that is exported.
---@return table? navmesh Nil when there is none.
---@return string[] problems What could not be exported, a line each.
function navmeshBuilder.export(all)
    if #all.shapes == 0 and #all.links == 0 then return nil, {} end
    if not navmeshBuilder.available() then
        return nil, { "The WorldBuilderNavmesh plugin is not loaded. It needs RED4ext and game version 2.5 or 2.51." }
    end

    -- The tiles kept for the cells it is in and those beside them.
    local asked = {}
    local function ask(point, agent)
        for dx = -1, 1 do
            for dy = -1, 1 do
                local x, y = math.floor(point.x / TILE_SIZE) + dx, math.floor(point.y / TILE_SIZE) + dy
                local path = string.format(TILE_FILE, agent, x, y)
                if not asked[path] then
                    asked[path] = true
                    local known = config.fileExists(path) and config.loadFile(path) or nil
                    if known and known.game == gameVersion() then Game.WBNavSaveTile(agent, x, y, known.bytes or "") end
                end
            end
        end
    end
    for _, shape in ipairs(all.shapes) do
        for index, a in ipairs(shape.points) do
            local b = shape.points[index % #shape.points + 1]
            local steps = math.max(1, math.ceil(math.max(math.abs(b.x - a.x), math.abs(b.y - a.y)) / TILE_SIZE))
            for step = 0, steps do ask({ x = a.x + (b.x - a.x) * step / steps, y = a.y + (b.y - a.y) * step / steps }, 0) end
        end
    end
    for _, link in ipairs(all.links) do
        ask(link.from, 0)
        if link.removed then ask(link.from, 1) end
    end

    local last, navmesh, problems = navmeshBuilder.last, nil, {}
    Game.WBNavOffline(true)
    local ok, err = pcall(function()
        local result = navmeshBuilder.build(all)
        navmesh = exportData(all.links)
        for _, issue in ipairs(result.issues) do problems[#problems + 1] = issue end
        local told = {}
        for _, line in ipairs(Game.WBNavMissing()) do
            local x, y = line:match("^%d+|(-?%d+)|(-?%d+)$")
            local isNew = not told[x .. "|" .. y]
            told[x .. "|" .. y] = true
            if isNew then problems[#problems + 1] = string.format("The navmesh round %.0f, %.0f has not been seen yet. Go there once with the project loaded, then export again.",
                (tonumber(x) + 0.5) * TILE_SIZE, (tonumber(y) + 0.5) * TILE_SIZE) end
        end
    end)
    Game.WBNavOffline(false)
    navmeshBuilder.last = last
    if not ok then
        logger:error("Navmesh export: " .. tostring(err))
        return nil, { "It could not be built: " .. tostring(err) }
    end
    return navmesh, problems
end

return navmeshBuilder
