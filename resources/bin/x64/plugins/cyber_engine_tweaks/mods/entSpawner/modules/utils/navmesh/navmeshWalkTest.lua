---Tests navmesh by having an NPC walk it: spawns one at a point, orders it to another, and
---records what it does. A path query says the mesh is joined; this says a character gets there.

local builder = require("modules/utils/game/entityBuilder")
local settings = require("modules/utils/core/settings")
local editor = require("modules/utils/editor/editor")

local navmeshWalkTest = {}

---@class navmeshWalkResult
---@field outcome string "arrived", "moved", "stuck", "timeout", "no path" or "failed".
---@field text string One line for the user.
---@field seconds number How long the walk took.
---@field walked number Metres the NPC covered.
---@field predicted number Metres of the route the pathfinder gave, 0 when it gave none.
---@field left number Metres from where the NPC ended to the target.
---@field rise number Metres the NPC ended above where it started, negative below.
---@field samples table[] { t, x, y, z } every SAMPLE_INTERVAL.
---@field doors integer Doors the NPC came within reach of.
---@field doorsOpened integer How many of those were seen open while it was near.

---Whether a test is running.
navmeshWalkTest.running = false
---One line on the test under way or the last one.
navmeshWalkTest.status = ""
---The last finished test.
---@type navmeshWalkResult?
navmeshWalkTest.last = nil

-- Seconds between position samples.
local SAMPLE_INTERVAL = 0.25
-- The NPC has arrived within this many metres of the target.
local ARRIVE_DISTANCE = 1.2
-- And this far up or down.
local ARRIVE_HEIGHT = 0.5
-- A drone hovers off its floor: it has arrived within this many metres on plan, and this many in height.
local DRONE_ARRIVE, DRONE_ARRIVE_HEIGHT = 1.5, 4
-- Seconds without moving this many metres before the NPC counts as stuck.
local STUCK_SECONDS, STUCK_DISTANCE = 5, 0.25
-- Covering this many metres between two samples, at this many metres a second, is the game putting
-- the character there, not it walking or flying.
local JUMP_DISTANCE, JUMP_SPEED = 2.5, 9
-- Seconds a test may take, and seconds the NPC is given to appear.
local TIMEOUT, SPAWN_TIMEOUT = 90, 15
-- A door within this many metres of the NPC is one it is passing.
local DOOR_REACH = 2.5
-- How far (metres) from the player doors are looked for.
local DOOR_SEARCH = 60
-- How far (metres) a path end may be from the point asked for.
local PATH_TOLERANCE = 1

local state = nil

local function distance(a, b)
    return math.sqrt((a.x - b.x) ^ 2 + (a.y - b.y) ^ 2 + (a.z - b.z) ^ 2)
end

---Whether the test's character, at a point, has reached the target.
local function arrived(point)
    local flat = math.sqrt((point.x - state.to.x) ^ 2 + (point.y - state.to.y) ^ 2)
    -- Right under a platform is not on it.
    if not state.drone then return flat <= ARRIVE_DISTANCE and math.abs(point.z - state.to.z) <= ARRIVE_HEIGHT end

    return flat <= DRONE_ARRIVE and math.abs(point.z - state.to.z) <= DRONE_ARRIVE_HEIGHT
end

---The route the pathfinder gives between two points, as its length in metres and its points.
---@param asked any The character it is asked for: people and drones use different floors.
---@return number length 0 when there is no route.
---@return table[] points
local function predictedRoute(from, to, asked)
    local path = Game.GetAINavigationSystem():CalculatePathForCharacter(
        Vector4.new(from.x, from.y, from.z, 1), Vector4.new(to.x, to.y, to.z, 1), PATH_TOLERANCE, asked)
    local points, length = {}, 0
    if path and path.path then
        for index, point in ipairs(path.path) do
            points[index] = { x = point.x, y = point.y, z = point.z }
            if index > 1 then length = length + distance(points[index - 1], points[index]) end
        end
    end
    return length, points
end

local function finish(outcome, text)
    local s = state
    state = nil
    navmeshWalkTest.running = false

    local walked = 0
    for index = 2, #s.samples do
        walked = walked + distance(s.samples[index - 1], s.samples[index])
    end
    local last = s.samples[#s.samples] or s.from

    navmeshWalkTest.last = {
        outcome = outcome,
        seconds = s.walkStarted and (os.clock() - s.walkStarted) or 0,
        walked = walked, predicted = s.predicted, left = distance(last, s.to),
        samples = s.samples, route = s.route, from = s.from, to = s.to, drone = s.drone
    }
    local doors, opened = 0, 0
    for _, open in pairs(s.doors or {}) do
        doors = doors + 1
        if open then opened = opened + 1 end
    end
    navmeshWalkTest.last.doors, navmeshWalkTest.last.doorsOpened = doors, opened
    if s.noRoute then
        text = text .. (s.drone and " The pathfinder gave the drone no route between these two points."
            or " The pathfinder gave no route for these two points, which it does across ladders, climbs and jumps.")
    end
    navmeshWalkTest.last.rise = last.z - s.from.z
    navmeshWalkTest.last.text = string.format("%s In %.1f s the %s went %.1f m (the pathfinder's route is %.1f m) and ended %.1f m from the target, %.1f m %s where it started.%s",
        text, navmeshWalkTest.last.seconds, s.noun, walked, s.predicted, navmeshWalkTest.last.left,
        math.abs(navmeshWalkTest.last.rise), navmeshWalkTest.last.rise >= 0 and "above" or "below",
        doors > 0 and string.format(" It came within %.1f m of %d door(s); %d opened.", DOOR_REACH, doors, opened) or "")
    navmeshWalkTest.status = navmeshWalkTest.last.text

    if s.id and not s.keep then
        Game.GetDynamicEntitySystem():DeleteEntity(s.id)
    end
end

---Starts a test. The NPC is removed when it ends unless `keep` is set.
---@param from table { x, y, z } where the NPC appears.
---@param to table { x, y, z } where it is told to go.
---@param keep boolean? Leave the NPC standing where it ended.
---@param follow boolean? Turn the view toward the NPC as it walks. Off unless asked for: a tool that
---moves the user's camera reads as a fault. It is for a test run from outside the game, where
---nobody is steering.
---@param drone boolean? Send a drone. Both points are then on a Drones floor.
function navmeshWalkTest.start(from, to, keep, follow, drone)
    navmeshWalkTest.cancel()

    local length, route = 0, {}
    if not drone then length, route = predictedRoute(from, to, GetPlayer()) end
    state = { drone = drone == true, noun = drone and "drone" or "NPC", from = from, to = to, keep = keep == true, follow = follow == true, predicted = length, route = route, samples = {}, doors = {}, started = os.clock(), nextSample = 0 }
    navmeshWalkTest.running = true
    navmeshWalkTest.status = "Spawning the " .. state.noun .. "..."

    -- No route from this query is not the end of it: the query is made as the player, and it does
    -- not take ladders, climbs or jumps. The NPC is sent anyway and what it does is the answer.
    -- A drone's route is asked for once there is a drone to ask as.
    state.noRoute = length == 0

    local spec = DynamicEntitySpec.new()
    spec.recordID = drone and settings.navmeshDroneRecord or settings.defaultAISpotNPC
    spec.position = Vector4.new(from.x, from.y, from.z, 1)
    spec.orientation = EulerAngles.new(0, 0, 0):ToQuat()
    spec.alwaysSpawned = true
    state.id = Game.GetDynamicEntitySystem():CreateEntity(spec)

    local mine = state
    builder.registerAttachCallback(state.id, function()
        if state == mine then mine.attached = os.clock() end
    end)
end

---Runs the last test again, between the same two points.
---@return boolean started False when no test has been run.
function navmeshWalkTest.replay()
    local last = navmeshWalkTest.last
    if not last then return false end

    navmeshWalkTest.start(last.from, last.to, false, false, last.drone)
    return true
end

---Stops the test under way and removes its NPC.
function navmeshWalkTest.cancel()
    if state then
        local id = state.id
        state = nil
        navmeshWalkTest.running = false
        navmeshWalkTest.status = "Stopped."
        if id then Game.GetDynamicEntitySystem():DeleteEntity(id) end
    end
end

---Turns the view toward a point: the editor camera when it is on, else V. Only for a test
---started with `follow`.
local function lookAt(point)
    local player = GetPlayer()
    local eye = player:GetWorldPosition()
    local dx, dy = point.x - eye.x, point.y - eye.y
    if dx * dx + dy * dy < 0.25 then return end
    local yaw = math.deg(math.atan2(-dx, dy))

    if editor.active and editor.camera and editor.camera.cameraTransform then
        editor.camera.cameraTransform.rotation.yaw = yaw
    else
        Game.GetTeleportationFacility():Teleport(player, eye, EulerAngles.new(0, 0, yaw))
    end
end

local function sendWalk(npc)
    local target = WorldPosition.new()
    WorldPosition.SetVector4(target, Vector4.new(state.to.x, state.to.y, state.to.z, 1))
    local spec = AIPositionSpec.new()
    AIPositionSpec.SetWorldPosition(spec, target)

    local command = AIMoveToCommand.new()
    command.movementTarget = spec
    command.movementType = moveMovementType.Walk
    command.ignoreNavigation = false
    command.useStart = true
    command.useStop = true
    command.desiredDistanceFromTarget = 0.5
    command.finishWhenDestinationReached = true
    npc:GetAIControllerComponent():SendCommand(command)
end

---Called every frame.
function navmeshWalkTest.tick()
    if not state then return end
    local now = os.clock()

    if not state.walkStarted then
        if now - state.started > SPAWN_TIMEOUT then
            finish("failed", state.drone and "The drone did not appear. Check the drone record in Settings, under Navmesh."
                or "The NPC did not appear. Check the default AI spot NPC record in Settings.")
            return
        end
        -- A moment after it attaches, so its AI is up before the order arrives.
        if state.attached and now - state.attached > 1 then
            local npc = Game.GetDynamicEntitySystem():GetEntity(state.id)
            if npc and npc:GetAIControllerComponent() then
                if state.drone then
                    state.predicted, state.route = predictedRoute(state.from, state.to, npc)
                    state.noRoute = state.predicted == 0
                end
                sendWalk(npc)
                state.walkStarted = now
                state.lastMoved = now
                navmeshWalkTest.status = state.drone and "The drone is flying..." or "The NPC is walking..."
            end
        end
        return
    end

    if now < state.nextSample then return end
    state.nextSample = now + SAMPLE_INTERVAL

    local npc = Game.GetDynamicEntitySystem():GetEntity(state.id)
    if not npc then
        finish("failed", "The " .. state.noun .. " went away during the test.")
        return
    end

    local position = npc:GetWorldPosition()
    local sample = { t = now - state.walkStarted, x = position.x, y = position.y, z = position.z }

    if state.follow then lookAt(sample) end

    -- Doors the NPC comes close to: how many it passed, and how many of those were seen open.
    -- The query is the player's: asked of the NPC it returns no doors.
    for _, entity in ipairs(GetPlayer():GetEntitiesAroundObject(DOOR_SEARCH)) do
        if entity:IsA("Door") and distance(entity:GetWorldPosition(), sample) <= DOOR_REACH then
            local key = tostring(entity:GetEntityID().hash)
            local open = entity:GetDevicePS():IsOpen()
            if state.doors[key] == nil then
                state.doors[key] = open
            else
                state.doors[key] = state.doors[key] or open
            end
        end
    end
    local previous = state.samples[#state.samples]
    table.insert(state.samples, sample)

    if not state.anchor or distance(state.anchor, sample) > STUCK_DISTANCE then
        state.anchor = sample
        state.lastMoved = now
    end

    local before = previous or { t = 0, x = state.from.x, y = state.from.y, z = state.from.z }
    local jump = distance(before, sample)
    if jump > JUMP_DISTANCE and jump > JUMP_SPEED * (sample.t - before.t) then
        finish("moved", string.format("The game moved the %s %.1f m in one go instead of letting it get there, so this is not a pass.", state.noun, jump))
    elseif arrived(sample) then
        finish("arrived", "Arrived.")
    elseif now - state.lastMoved > STUCK_SECONDS then
        finish("stuck", string.format("Stuck at %.1f, %.1f, %.1f: it has not moved for %d s.", sample.x, sample.y, sample.z, STUCK_SECONDS))
    elseif now - state.walkStarted > TIMEOUT then
        finish("timeout", string.format("Still on its way after %d s.", TIMEOUT))
    end
end

return navmeshWalkTest
