---Looks at the ground round the player and suggests changes to the navmesh: floor where there is
---none, cut-outs where something solid stands on it, and links for doors and ladders with none.
---Nothing is changed until a suggestion is accepted. The measuring is spread over frames.

local document = require("modules/utils/navmesh/navmeshDocument")
local doors = require("modules/utils/navmesh/navmeshDoors")
local ladders = require("modules/utils/navmesh/navmeshLadders")
local measure = require("modules/utils/navmesh/navmeshMeasure")
local settings = require("modules/utils/core/settings")
local shapes = require("modules/utils/navmesh/navmeshShapes")
local navmeshData = require("modules/utils/navmesh/navmeshData")
local switched = require("modules/utils/navmesh/navmeshSwitched")
local saveState = require("modules/utils/project/saveState")

local navmeshScan = {}

---@class navmeshSuggestion
---@field kind string "floor", "stairs", "cut", "door", "ladder" or "building".
---@field built boolean? It is on something loaded in World Builder.
---@field x number Its middle.
---@field y number
---@field z number
---@field area number Square metres, 0 for a door or a ladder.
---@field distance number Metres from where the scan was made.
---@field floors table[]? Outlines of new floor, each { points, surface }, and on what is built { stairs, boxes }.
---@field cuts table[]? Outlines to cut out, each { points }, { shrink } when a person's width is not in it yet, and { under } when it is only for the game's navmesh.
---@field low number? The least height of stairs, and the most as `high`.
---@field switched string? What the game can switch on in this gap, so it was left on purpose. Nil when nothing can be.
---@field door navmeshDoorLayout?
---@field ladder navmeshLadderLayout?
---@field doors navmeshDoorLayout[]? The doors of a building.

---Whether a scan is under way.
navmeshScan.running = false
---One line for the user.
navmeshScan.status = ""
---@type navmeshSuggestion[]
navmeshScan.suggestions = {}
---Whether a scan was started and its place is fixed. Before that its ring follows the player.
navmeshScan.placed = false
---Index of the suggestion picked, nil for none.
---@type integer?
navmeshScan.selected = nil
---Index of the suggestion whose row the mouse is on, nil for none. Set by the tab on each frame.
---@type integer?
navmeshScan.hovered = nil

-- Seconds of measuring per frame.
local FRAME_BUDGET = 0.01
-- A suggestion this close (metres) to a rejected one of its kind is the same one.
local SAME_SPOT = { floor = 3, stairs = 1, cut = 1.5, door = 1, ladder = 1, building = 5 }

-- Where the last scan was made.
local centre = nil
-- What was accepted: each suggestion, and a shape or link it was made into. Then those undone since.
local accepted, undone = {}, {}
-- The navmesh as those were last compared with it.
local comparedRevision = -1

local function isRejected(item)
    for _, entry in ipairs(document.rejected) do
        if entry.kind == item.kind and (entry.x - item.x) ^ 2 + (entry.y - item.y) ^ 2 + (entry.z - item.z) ^ 2
            <= SAME_SPOT[item.kind] ^ 2 then
            return true
        end
    end
    return false
end

---@param fresh boolean? Straight after a scan.
local function describe(fresh)
    local count = #navmeshScan.suggestions
    if count == 0 and not fresh then
        navmeshScan.status = "Nothing left on the list."
    elseif count == 0 then
        navmeshScan.status = string.format("Nothing to suggest within %.0f m of you.", settings.navmeshScanReach)
    else
        navmeshScan.status = string.format("%d suggestion%s within %.0f m of you.", count, count == 1 and "" or "s", settings.navmeshScanReach)
    end
    local warned = 0
    for _, item in ipairs(navmeshScan.suggestions) do warned = warned + (item.switched and 1 or 0) end
    if warned > 0 then
        navmeshScan.status = navmeshScan.status .. string.format(" %d should stay empty: the game can put objects there.", warned)
    end
    if fresh and switched.unknown then
        navmeshScan.status = navmeshScan.status .. " Could not check for gaps that should stay empty, so look before you accept."
    elseif fresh and switched.partly then
        navmeshScan.status = navmeshScan.status .. " Some of the world's files could not be read, so a gap that should stay empty may not be marked."
    end
    if fresh and measure.clipped then
        navmeshScan.status = navmeshScan.status .. " A building at the edge of the ring is only partly in it. To replace the navmesh under that one, stand in its middle and scan again."
    end
    if fresh and (measure.lost or 0) > 0 then
        navmeshScan.status = navmeshScan.status .. string.format(" %d floor%s with no way up left out: use Make walkable for those.", measure.lost, measure.lost == 1 and "" or "s")
    end
end

measure.isRejected = isRejected

-- What was found, while its gaps are looked up.
---@type navmeshSuggestion[]?
local waiting = nil

---@param found navmeshSuggestion[]
local function finish(found)
    local kept = {}
    for _, item in ipairs(found) do
        if not isRejected(item) then kept[#kept + 1] = item end
    end
    table.sort(kept, function(a, b) return a.distance < b.distance end)
    waiting = kept
    switched.start(kept)
end

---Shows what was found, once it is known which gaps are there on purpose.
local function show()
    local kept = waiting
    waiting = nil
    navmeshScan.running = false
    navmeshScan.suggestions = kept
    navmeshScan.selected = nil
    describe(true)
end

---Starts a scan round the player, in place of the last one's suggestions.
function navmeshScan.start()
    local position = GetPlayer():GetWorldPosition()
    centre = { x = position.x, y = position.y, z = position.z }
    accepted, undone = {}, {}
    navmeshScan.placed = true

    switched.stop()
    waiting = nil
    measure.start(centre, settings.navmeshScanReach, settings.navmeshScanMinHeight)

    navmeshScan.running = true
    navmeshScan.suggestions = {}
    navmeshScan.selected = nil
    navmeshScan.status = "Looking round you..."
end

---Stops a scan and forgets its suggestions.
function navmeshScan.cancel()
    measure.stop()
    switched.stop()
    waiting = nil
    centre, accepted, undone = nil, {}, {}
    navmeshScan.placed = false
    navmeshScan.running = false
    navmeshScan.suggestions = {}
    navmeshScan.selected = nil
    navmeshScan.status = ""
end

-- Sides of the ring that shows how far a scan looks.
local RING_SIDES = 96

---A flat ring at the player's feet: round the scan, or round the player until there is one.
---@param share number Its size, as a share of how far the scan looks.
---@return table[] points
function navmeshScan.ring(share)
    local middle = navmeshScan.placed and centre or GetPlayer():GetWorldPosition()
    local radius = settings.navmeshScanReach * share
    local points = {}
    for side = 1, RING_SIDES do
        local angle = 2 * math.pi * side / RING_SIDES
        points[side] = { x = middle.x + radius * math.cos(angle), y = middle.y + radius * math.sin(angle), z = middle.z }
    end

    return points
end

---Whether an element is still in the Spawned tab.
local function isThere(element)
    while element.parent do element = element.parent end
    return element == saveState.spawnedUI.root
end

---Puts a suggestion back on the list when what it was made into is gone, and takes it off again when
---that is back.
local function followUndo()
    for index = #accepted, 1, -1 do
        local entry = accepted[index]
        local element = document.elementOf(entry.object)
        if element and not isThere(element) then
            undone[#undone + 1] = table.remove(accepted, index)
            local listed = false
            for _, other in ipairs(navmeshScan.suggestions) do listed = listed or other == entry.item end
            if not listed then table.insert(navmeshScan.suggestions, entry.item) end
            describe()
        end
    end

    local function first(object) return object.points and object.points[1] or object.from end
    for index = #undone, 1, -1 do
        local entry = undone[index]
        local was = first(entry.object)
        for _, list in ipairs({ document.shapes, document.links }) do
            for _, object in ipairs(list) do
                local is = first(object)
                if undone[index] == entry and is.x == was.x and is.y == was.y and is.z == was.z then
                    entry.object = object
                    accepted[#accepted + 1] = table.remove(undone, index)
                    for place = #navmeshScan.suggestions, 1, -1 do
                        if navmeshScan.suggestions[place] == entry.item then table.remove(navmeshScan.suggestions, place) end
                    end
                    navmeshScan.selected = nil
                    describe()
                end
            end
        end
    end
end

---Called every frame in the world.
function navmeshScan.tick()
    if comparedRevision ~= document.revision then
        comparedRevision = document.revision
        followUndo()
    end
    if not navmeshScan.running then return end

    if not waiting then
        local found = measure.run(FRAME_BUDGET)
        if found then finish(found) end
    elseif not switched.isWaiting() or switched.poll() then
        show()
    end
end

---Takes a suggestion off the list. The one after it is picked, so a list can be gone through.
local function take(index)
    local item = table.remove(navmeshScan.suggestions, index)
    navmeshScan.selected = #navmeshScan.suggestions > 0 and math.min(index, #navmeshScan.suggestions) or nil
    return item
end

---Makes a suggestion into navmesh.
---@param index integer
function navmeshScan.accept(index)
    if not navmeshScan.suggestions[index] then return end
    local item = take(index)

    local function shape(kind, points, shrink, gameTile, surface)
        local at = document.addShape(kind, points, surface or 3, shrink)
        document.shapes[at].gameTile = gameTile
        accepted[#accepted + 1] = { item = item, object = document.shapes[at] }
    end

    -- A suggestion's outline has a person's width in it already.
    local building = item.kind == "building"
    local together = building and { name = "Building navmesh" }
        or item.built and #item.floors + #item.cuts > 1 and { name = item.kind == "stairs" and "Stairs" or "Floor" } or nil
    local names = { floor = 0, cut = 0 }
    local function own(kind)
        local made = document.shapes[#document.shapes]
        names[kind] = names[kind] + 1
        if together then made.together, made.name = together, (kind == "cut" and "Cut-out " or building and "Floor " or together.name .. " ") .. names[kind] end
        return made
    end
    for _, floor in ipairs(item.floors or {}) do
        shape("floor", floor.points, false, nil, floor.surface)
        if item.built then
            local made = own("floor")
            if floor.stairs then made.repaint = true else navmeshData.setExisting(made, settings.navmeshNewExisting) end
            if settings.navmeshStairCollision and not shapes.hasCollision(floor) then made.boxes = floor.boxes end
        elseif building then
            own("floor")
        end
    end
    for _, cut in ipairs(item.cuts or {}) do
        shape("cut", cut.points, cut.shrink == true, item.kind == "cut")
        if cut.under then
            local made = document.shapes[#document.shapes]
            made.under, made.together, made.name = true, together, "Old navmesh"
        elseif item.built or building then
            own("cut")
        end
    end
    for _, door in ipairs(item.doors or {}) do
        local link = document.links[(doors.add(door))]
        link.together = together
        accepted[#accepted + 1] = { item = item, object = link }
    end
    if item.door then accepted[#accepted + 1] = { item = item, object = document.links[(doors.add(item.door))] } end
    if item.ladder then
        for _, at in ipairs(ladders.add(item.ladder.bottom, item.ladder.top) or {}) do
            accepted[#accepted + 1] = { item = item, object = document.links[at] }
        end
    end
    describe()
end

---Takes a suggestion off the list for good: later scans leave it out.
---@param index integer
function navmeshScan.reject(index)
    if not navmeshScan.suggestions[index] then return end
    local item = take(index)
    document.reject({ kind = item.kind, x = item.x, y = item.y, z = item.z })
    describe()
end

function navmeshScan.acceptAll()
    while #navmeshScan.suggestions > 0 do navmeshScan.accept(1) end
end

function navmeshScan.rejectAll()
    while #navmeshScan.suggestions > 0 do navmeshScan.reject(1) end
end

---Forgets every rejection: the next scan suggests them again.
function navmeshScan.forgetRejected()
    document.forgetRejected()
end

---For checks from the console.
navmeshScan.measure = measure
navmeshScan.switched = switched

return navmeshScan
