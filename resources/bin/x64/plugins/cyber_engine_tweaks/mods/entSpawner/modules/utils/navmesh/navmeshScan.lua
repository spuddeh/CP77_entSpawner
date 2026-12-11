---Looks at the ground round the player and suggests changes to the navmesh: floor where there is
---none, cut-outs where something solid stands on it, and links for doors NPCs cannot get through.
---Nothing is changed until a suggestion is accepted. The measuring is spread over frames.

local document = require("modules/utils/navmesh/navmeshDocument")
local doors = require("modules/utils/navmesh/navmeshDoors")
local measure = require("modules/utils/navmesh/navmeshMeasure")
local settings = require("modules/utils/core/settings")

local navmeshScan = {}

---@class navmeshSuggestion
---@field kind string "floor", "cut" or "door".
---@field x number Its middle.
---@field y number
---@field z number
---@field area number Square metres, 0 for a door.
---@field distance number Metres from where the scan was made.
---@field floors table[]? Outlines of new floor, each { points, surface }.
---@field cuts table[]? Outlines to cut out, each { points }.
---@field door navmeshDoorLayout?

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
local SAME_SPOT = { floor = 3, cut = 1.5, door = 1 }

-- Where the last scan was made, and for which opening of which project.
local centre, fileName = nil, nil
-- Which scan this is, so that an undo does not bring back another's suggestions.
local scanId = 0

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
end

---@param found navmeshSuggestion[]
local function finish(found)
    local kept = {}
    for _, item in ipairs(found) do
        if not isRejected(item) then kept[#kept + 1] = item end
    end
    table.sort(kept, function(a, b) return a.distance < b.distance end)

    navmeshScan.running = false
    navmeshScan.suggestions = kept
    navmeshScan.selected = nil
    describe(true)
end

---Starts a scan round the player, in place of the last one's suggestions.
function navmeshScan.start()
    fileName = document.opened

    local position = GetPlayer():GetWorldPosition()
    centre = { x = position.x, y = position.y, z = position.z }
    scanId = scanId + 1
    navmeshScan.placed = true

    measure.start(centre, settings.navmeshScanReach, settings.navmeshScanMinHeight)

    navmeshScan.running = true
    navmeshScan.suggestions = {}
    navmeshScan.selected = nil
    navmeshScan.status = "Looking round you..."
end

---Stops a scan and forgets its suggestions.
function navmeshScan.cancel()
    measure.stop()
    centre = nil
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

---Called every frame in the world.
function navmeshScan.tick()
    if fileName ~= document.opened then
        navmeshScan.cancel()
        fileName = document.opened
    end
    if not navmeshScan.running then return end

    local found = measure.run(FRAME_BUDGET)
    if found then finish(found) end
end

---Takes a suggestion off the list. The one after it is picked, so a list can be gone through.
local function take(index)
    local item = table.remove(navmeshScan.suggestions, index)
    navmeshScan.selected = #navmeshScan.suggestions > 0 and math.min(index, #navmeshScan.suggestions) or nil
    return item
end

---Puts a suggestion into the open file.
---@param index integer
function navmeshScan.accept(index)
    if not navmeshScan.suggestions[index] then return end
    local item = take(index)

    local function shape(kind, points, shrink, gameTile, surface)
        local at = document.addShape(kind, points, surface or 3, shrink)
        document.shapes[at].gameTile = gameTile
    end

    -- A suggestion's outline has a person's width in it already.
    for _, floor in ipairs(item.floors or {}) do shape("floor", floor.points, false, nil, floor.surface) end
    for _, cut in ipairs(item.cuts or {}) do
        if item.kind == "cut" then shape("cut", cut.points, false, true) else shape("cut", cut.points, false, false) end
    end
    if item.door then doors.add(item.door) end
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

---What an undo needs to put the suggestions back.
function navmeshScan.capture()
    local list = {}
    for index, item in ipairs(navmeshScan.suggestions) do list[index] = item end
    return { id = scanId, list = list }
end

---Puts captured suggestions back, when they are this scan's.
function navmeshScan.restore(captured)
    if captured.id ~= scanId or not navmeshScan.placed or navmeshScan.running then return end
    navmeshScan.suggestions = {}
    for index, item in ipairs(captured.list) do navmeshScan.suggestions[index] = item end
    navmeshScan.selected = nil
    describe()
end

---Forgets every rejection in the open file: the next scan suggests them again.
function navmeshScan.forgetRejected()
    document.rejected = {}
    document.note()
end

---For checks from the console.
navmeshScan.measure = measure

return navmeshScan
