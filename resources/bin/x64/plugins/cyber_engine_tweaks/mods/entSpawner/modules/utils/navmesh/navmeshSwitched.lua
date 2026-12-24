---Asks whether the game can switch something on in a gap Scan suggests filling, such as things that are
---there only during a quest. A gap like that was left on purpose. The WorldBuilderNavmesh plugin looks it up in
---the sectors of the running game.

local navmeshSwitched = {}

---What the last answer took, or why there was none.
navmeshSwitched.note = ""
---Whether the last gaps could not be looked up, or not in every file.
navmeshSwitched.unknown, navmeshSwitched.partly = false, false

-- An answer that takes longer than this (seconds) is not waited for.
local WAIT = 15

local number, asked, startedAt = nil, {}, 0

local function append(values, outlines)
    values[#values + 1] = #outlines
    for _, outline in ipairs(outlines) do
        values[#values + 1] = #outline.points
        for _, point in ipairs(outline.points) do
            values[#values + 1] = point.x
            values[#values + 1] = point.y
            values[#values + 1] = point.z
        end
    end
end

---Starts asking about the gaps in the game's own navmesh among some suggestions.
---@param suggestions navmeshSuggestion[]
---@return boolean started False when there is nothing to ask, or the plugin cannot be asked.
function navmeshSwitched.start(suggestions)
    number, asked, startedAt = nil, {}, os.clock()
    navmeshSwitched.note, navmeshSwitched.unknown, navmeshSwitched.partly = "no gaps", false, false
    local values = {}
    for _, item in ipairs(suggestions) do
        if item.kind == "floor" and not item.built then
            asked[#asked + 1] = item
            append(values, item.floors)
            append(values, item.cuts or {})
        end
    end
    if #asked == 0 then return false end

    local ok, answer = pcall(function() return Game.WBSwitchedFind(values) end)
    number = ok and answer or nil
    if not number then navmeshSwitched.note, navmeshSwitched.unknown = "the plugin cannot be asked", true end
    return number ~= nil
end

---Called every frame after start until it answers true. Then each suggestion where something can be switched on has what
---that is as `switched`.
---@return boolean done
function navmeshSwitched.poll()
    local values = Game.WBSwitchedAnswer(number)
    if values[1] == "0" and os.clock() - startedAt < WAIT then return false end

    number = nil
    -- "2" is an answer with a file missing from it.
    navmeshSwitched.partly = values[1] == "2"
    navmeshSwitched.unknown = values[1] ~= "1" and not navmeshSwitched.partly
    navmeshSwitched.note = values[2] or "it took too long"
    if not navmeshSwitched.unknown then
        for index, item in ipairs(asked) do
            local name = values[2 + index]
            item.switched = name and name ~= "" and name or nil
        end
    end
    asked = {}
    return true
end

---Stops waiting for an answer.
function navmeshSwitched.stop()
    number, asked = nil, {}
end

---Whether an answer is on its way.
function navmeshSwitched.isWaiting()
    return number ~= nil
end

return navmeshSwitched
