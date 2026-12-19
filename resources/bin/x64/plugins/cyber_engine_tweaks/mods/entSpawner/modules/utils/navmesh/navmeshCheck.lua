---Looks over the navmesh that is drawn for what keeps NPCs from using it: floor they cannot get to or
---that did not come out, links that end nowhere, and cut-outs that close a place off.

local document = require("modules/utils/navmesh/navmeshDocument")
local navmeshData = require("modules/utils/navmesh/navmeshData")
local builder = require("modules/utils/navmesh/navmeshBuilder")
local polygon = require("modules/utils/navmesh/navmeshPolygon")

local navmeshCheck = {}

---@class navmeshProblem
---@field element navmeshElement? What it is about, nil when that is not known.
---@field kind string? One of `navmeshElement.kinds`.
---@field text string
---@field spots table[] Where it is wrong, for the marks in the world.

---@type navmeshProblem[]
navmeshCheck.problems = {}
---One line for the user.
navmeshCheck.status = ""
---Index of the problem whose row the mouse is on, nil for none. Set by the tab on each frame.
---@type integer?
navmeshCheck.hovered = nil

-- Pieces further than this (metres) from the player are not checked, because the game only keeps the
-- navmesh near the player loaded, and what is joined up is looked at this far out.
local RANGE, JOINED_RANGE = 100, 250
-- How far above or below a point (metres) its navmesh is looked for.
local HEIGHT = 1.5
-- Floor is cut off when what it is joined to is smaller than this share of the largest piece of
-- navmesh round here, and than this many square metres.
local CUT_OFF_SHARE, CUT_OFF_AREA = 0.1, 1000
-- How much of a floor may be missing before it is a problem, and when its outline is pulled in.
local MISSING_SHARE, MISSING_SHARE_SHRUNK = 0.25, 0.6
-- Floor narrower than this (metres) is a problem unless navmesh lies along it.
local NARROW = 0.3
-- A place closed off by a cut-out is mentioned from this size up, in square metres.
local LEAST_POCKET = 2
local CRAWL, DRONES = 2, 16
-- Samples across a floor each way, and how far apart and how far off an outline those round it are.
local ACROSS, LEAST_STEP, ROUND_STEP, ROUND_OFF = 14, 0.2, 0.5, 0.4
-- Most spots marked for one problem.
local MOST_SPOTS = 40

---The height of an outline at a point, from its corners.
local function heightAt(points, x, y)
    local sum, weights = 0, 0
    for _, point in ipairs(points) do
        local weight = 1 / ((point.x - x) ^ 2 + (point.y - y) ^ 2 + 0.01)
        sum, weights = sum + point.z * weight, weights + weight
    end
    return sum / weights
end

---How far a point is from the nearest side.
local function edgeDistance(points, x, y)
    local best = math.huge
    for index, a in ipairs(points) do
        local b = points[index % #points + 1]
        local dx, dy = b.x - a.x, b.y - a.y
        local t = math.max(0, math.min(1, ((x - a.x) * dx + (y - a.y) * dy) / math.max(dx * dx + dy * dy, 1e-9)))
        best = math.min(best, math.sqrt((a.x + dx * t - x) ^ 2 + (a.y + dy * t - y) ^ 2))
    end
    return best
end

---Points spread over a floor, those in a cut-out left out.
---@return table[] points, number width, integer cutOut How many were left out.
local function inside(points, cuts)
    local x0, x1, y0, y1 = math.huge, -math.huge, math.huge, -math.huge
    for _, point in ipairs(points) do
        x0, x1, y0, y1 = math.min(x0, point.x), math.max(x1, point.x), math.min(y0, point.y), math.max(y1, point.y)
    end
    local step = math.max(LEAST_STEP, math.max(x1 - x0, y1 - y0) / ACROSS)

    local found, width, cutOut = {}, 0, 0
    local x = x0 + step / 2
    while x < x1 do
        local y = y0 + step / 2
        while y < y1 do
            if polygon.contains(points, x, y) then
                local z = heightAt(points, x, y)
                width = math.max(width, 2 * edgeDistance(points, x, y))
                local isCut = false
                for _, cut in ipairs(cuts) do
                    isCut = isCut or (polygon.contains(cut, x, y) and math.abs(heightAt(cut, x, y) - z) < HEIGHT)
                end
                if isCut then cutOut = cutOut + 1 else found[#found + 1] = { x = x, y = y, z = z } end
            end
            y = y + step
        end
        x = x + step
    end
    return found, width, cutOut
end

---Points just outside an outline, all the way round.
local function round(points)
    local found = {}
    for index, a in ipairs(points) do
        local b = points[index % #points + 1]
        local dx, dy = b.x - a.x, b.y - a.y
        local length = math.sqrt(dx * dx + dy * dy)
        if length > 0.05 then
            local steps = math.max(1, math.ceil(length / ROUND_STEP))
            for step = 0, steps - 1 do
                local t = (step + 0.5) / steps
                for _, side in ipairs({ -ROUND_OFF, ROUND_OFF }) do
                    local x, y = a.x + dx * t - dy / length * side, a.y + dy * t + dx / length * side
                    if not polygon.contains(points, x, y) then found[#found + 1] = { x = x, y = y, z = a.z + (b.z - a.z) * t } end
                end
            end
        end
    end
    return found
end

---@param points table[]
---@return boolean
local function isNear(points, here)
    for _, point in ipairs(points) do
        if (point.x - here.x) ^ 2 + (point.y - here.y) ^ 2 <= RANGE * RANGE then return true end
    end
    return false
end

---Forgets what was found.
function navmeshCheck.clear()
    navmeshCheck.problems, navmeshCheck.status = {}, ""
end

---Checks everything that is drawn and shown.
---@param linkIssues table<integer, string> What is wrong with links, by their place in `document.links`.
function navmeshCheck.run(linkIssues)
    navmeshCheck.clear()
    if not builder.available() then
        navmeshCheck.status = "The WorldBuilderNavmesh plugin is not loaded, so nothing can be checked."
        return
    end

    local problems = navmeshCheck.problems
    local function add(item, text, spots)
        problems[#problems + 1] = { element = item and item.element, kind = item and item.kind, text = text, spots = spots or {} }
    end

    -- What the build said, by the piece it is about.
    local said, lines = {}, {}
    for _, line in ipairs(builder.last and builder.last.issues or {}) do lines[#lines + 1] = line end
    local function take(object, name)
        for index = #lines, 1, -1 do
            local after = lines[index]:sub(#name + 1, #name + 1)
            if lines[index]:sub(1, #name) == name and (after == " " or after == ":" or after == "'" or after == ",") then
                said[object] = "It" .. table.remove(lines, index):sub(#name + 1)
            end
        end
    end

    local here = GetPlayer():GetWorldPosition()
    local items, far = {}, 0
    local cuts = {}
    for _, item in ipairs(document.items()) do
        if item.kind == "cut" and not item.object.under then cuts[#cuts + 1] = item.object.points end
        -- The longest names first, so that "Floor 1" does not take what is about "Floor 1 b".
        items[#items + 1] = item
    end
    table.sort(items, function(a, b) return #a.element.name > #b.element.name end)
    for _, item in ipairs(items) do
        if item.object.points then
            take(item.object, item.element.name)
        elseif item.kind == "removed" then
            for _, link in ipairs(item.parts) do take(link, item.element.name) end
        else
            for _, link in ipairs(item.parts) do
                local _, index = document.find(link)
                if index then take(link, "Link " .. index) end
            end
        end
    end
    table.sort(items, function(a, b) return a.element.name < b.element.name end)

    -- Everything is asked of the plugin at once.
    local flat, jobs = {}, {}
    local function ask(points)
        local first = #flat / 3
        for _, point in ipairs(points) do
            local n = #flat
            flat[n + 1], flat[n + 2], flat[n + 3] = point.x, point.y, point.z
        end
        return { first = first, points = points }
    end

    for _, item in ipairs(items) do
        local object = item.object
        if not isNear(object.points or { object.from, object.to }, here) then
            far = far + 1
        elseif (object.points or object.removed) and said[object] then
            add(item, said[object])
        elseif object.points and (navmeshData.onlyChanges(object) or object.under) or object.removed then
            -- Nothing more to ask of it.
        elseif item.kind == "floor" and object.surface ~= DRONES then
            local points, width, cutOut = inside(object.points, cuts)
            if #points == 0 and cutOut > 0 then
                add(item, "A cut-out covers all of it.")
            elseif #points > 0 then
                jobs[#jobs + 1] = { item = item, inside = ask(points), round = width < NARROW and ask(round(object.points)) or nil }
            end
        elseif item.kind == "cut" then
            jobs[#jobs + 1] = { item = item, round = ask(round(object.points)) }
        elseif not object.points then
            for _, link in ipairs(item.parts) do
                local _, index = document.find(link)
                local issue = index and linkIssues[index]
                if issue or said[link] then
                    add(item, issue or said[link], { link.from, link.to })
                    break
                end
            end
            local radius = object.radius or 0.5
            local ends = {}
            for _, point in ipairs({ object.from, object.to }) do
                for _, offset in ipairs({ { 0, 0 }, { 1, 0 }, { 0, 1 }, { -1, 0 }, { 0, -1 } }) do
                    ends[#ends + 1] = { x = point.x + offset[1] * radius, y = point.y + offset[2] * radius, z = point.z }
                end
            end
            jobs[#jobs + 1] = { item = item, ends = ask(ends) }
        end
    end
    for _, line in ipairs(lines) do add(nil, line) end

    local answers = Game.WBNavIslands(flat, here, JOINED_RANGE, HEIGHT, 0)
    local largest = answers[#answers] or 0
    -- The size of what a point is joined to, nil with no navmesh there, and which floor that is.
    local function joined(asked, index)
        local n = 2 * (asked.first + index - 1)
        if (answers[n + 2] or -1) < 0 then return nil, nil end
        return answers[n + 1], answers[n + 2]
    end
    local function isCutOff(size) return size < math.min(largest * CUT_OFF_SHARE, CUT_OFF_AREA) end

    -- A place several cut-outs close off is listed once, for the first of them.
    local listed = {}
    for _, job in ipairs(jobs) do
        local item, object = job.item, job.item.object

        if job.inside then
            local missing, cutOff, size = {}, {}, 0
            for index, point in ipairs(job.inside.points) do
                local there = joined(job.inside, index)
                if not there then
                    missing[#missing + 1] = point
                elseif isCutOff(there) then
                    cutOff[#cutOff + 1] = point
                    size = math.max(size, there)
                end
            end

            local count = #job.inside.points
            local stands = count - #missing
            if stands == 0 then
                add(item, "No floor came of it, so NPCs cannot stand on it.", missing)
            elseif #missing / count > (object.shrink and MISSING_SHARE_SHRUNK or MISSING_SHARE) then
                add(item, string.format("NPCs can stand on only %.0f%% of it.", stands / count * 100), missing)
            end
            if #cutOff > 0 and object.surface ~= CRAWL then
                add(item, string.format("NPCs cannot get to %s from anywhere else. It is joined to %.0f m2 of floor. Draw floor up to what is next to it, or add a link.",
                    #cutOff == stands and "it" or "part of it", size), cutOff)
            end

            if job.round and stands > 0 then
                local beside = 0
                for index in ipairs(job.round.points) do
                    if joined(job.round, index) then beside = beside + 1 end
                end
                if beside < #job.round.points * 0.5 then
                    add(item, string.format("It is less than %.1f m wide, too narrow for NPCs to walk along.", NARROW), job.inside.points)
                end
            end
        elseif job.ends then
            local least = nil
            for first = 1, 6, 5 do
                local best = nil
                for index = first, first + 4 do
                    local size = joined(job.ends, index)
                    if size and (not best or size > best) then best = size end
                end
                if best and (not least or best < least) then least = best end
            end
            if least and isCutOff(least) then
                add(item, string.format("NPCs cannot get to this link from anywhere else. Both ends are on %.0f m2 of floor that is joined to nothing.", least), { object.from, object.to })
            end
        else
            local pockets, found = {}, 0
            for index, point in ipairs(job.round.points) do
                local size, island = joined(job.round, index)
                if size then
                    found = found + 1
                    if size >= LEAST_POCKET and isCutOff(size) then
                        pockets[island] = pockets[island] or { size = size, spots = {} }
                        table.insert(pockets[island].spots, point)
                    end
                end
            end
            if found == 0 then add(item, "There is no navmesh round it, so it cuts nothing.", job.round.points) end
            for island, pocket in pairs(pockets) do
                if not listed[island] then
                    listed[island] = true
                    add(item, string.format("NPCs cannot get to the %.0f m2 of floor beside it.", pocket.size), pocket.spots)
                end
            end
        end
    end

    for _, problem in ipairs(problems) do
        local every = math.ceil(#problem.spots / MOST_SPOTS)
        local kept = {}
        for index = 1, #problem.spots, math.max(1, every) do kept[#kept + 1] = problem.spots[index] end
        problem.spots = kept
    end

    local checked = #items - far
    if #items == 0 then
        navmeshCheck.status = "There is nothing to check. Draw something first."
    elseif checked > 0 and #problems == 0 then
        navmeshCheck.status = string.format("%d checked, no problems found.", checked)
    else
        navmeshCheck.status = string.format("%d checked, %d problem%s found.", checked, #problems, #problems == 1 and "" or "s")
    end
    if far > 0 then
        navmeshCheck.status = navmeshCheck.status .. string.format(" %d more %s over %d m away. Go there and check again.", far, far == 1 and "is" or "are", RANGE)
    end
end

return navmeshCheck
