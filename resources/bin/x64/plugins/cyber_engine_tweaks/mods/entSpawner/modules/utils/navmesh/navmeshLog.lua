---Writes down all that the navmesh tools do, for the test builds: the calls, what they answered, how long they
---took, every error, and what each scan measured. It wraps the tools from outside. To take it out of a build,
---delete this file, its two lines in `modules/ui/navmeshUI.lua` and `data/navmesh/logs`.

local about = require("modules/utils/core/about")
local config = require("modules/utils/core/config")
local document = require("modules/utils/navmesh/navmeshDocument")
local logger = require("modules/utils/core/logger")
local outline = require("modules/utils/navmesh/navmeshOutline")
local settings = require("modules/utils/core/settings")
local style = require("modules/ui/style")

local navmeshLog = {}

local FOLDER = "data/navmesh/logs"
-- Written when a test build is packed: { test, commit }.
local STAMP_FILE = "data/static/navmesh_test_build.json"
-- Files of each kind that are kept, the newest. Reports are never deleted.
local KEPT = { session = 20, scan = 25 }
-- A step longer than this is written down, seconds.
local SLOW = 0.03
-- Seconds between the lines about frame rate and memory.
local PULSE = 30
-- Seconds the navmesh must stay the same before what changed in it is written down.
local SETTLE = 1
-- Cells, or other lines, written to a file in one frame.
local CHUNK = 2500
-- Metres round V, and up and down, that a report takes the loaded navmesh of.
local REPORT_REACH, REPORT_HEIGHT = 30, 12

local stamp, file, tools = nil, nil, nil
local scans, reports, builds = 0, 0, 0
local note, answer = "", ""

-- The settings themselves: the module only passes reads on to this table.
local values = (getmetatable(settings) or {}).__index or {}

-- Text ---------------------------------------------------------------------------------------------

---Windows' folders have the user's name in them.
local function clean(text)
    return (text:gsub("([Uu][Ss][Ee][Rr][Ss][\\/]+)[^\\/\"']+", "%1<user>"))
end

---Any value as one line of text.
---@param value any
---@param depth integer? How many tables deep it goes.
---@return string
local function write(value, depth)
    depth = depth or 6
    local kind = type(value)
    if kind == "number" then
        if value ~= value or value == math.huge or value == -math.huge then return tostring(value) end
        return value == math.floor(value) and string.format("%.0f", value) or (string.format("%.3f", value):gsub("0+$", ""))
    elseif kind == "string" then
        return (string.format("%q", clean(value)):gsub("\\\n", "\\n"))
    elseif kind == "userdata" then
        local ok, text = pcall(function()
            if value.x then return string.format("(%.3f, %.3f, %.3f)", value.x, value.y, value.z) end
            if value.yaw then return string.format("(roll %.2f, pitch %.2f, yaw %.2f)", value.roll, value.pitch, value.yaw) end
        end)
        return ok and text or "<userdata>"
    elseif kind ~= "table" then
        return kind == "function" and "<function>" or tostring(value)
    elseif depth == 0 then
        return "{...}"
    end

    local fields = 0
    for _ in pairs(value) do fields = fields + 1 end
    if fields == 3 and type(value.x) == "number" and type(value.y) == "number" and type(value.z) == "number" then
        return string.format("(%.3f, %.3f, %.3f)", value.x, value.y, value.z)
    end
    local parts, count = {}, #value
    for index = 1, count do parts[index] = write(value[index], depth - 1) end
    local names = {}
    for name in pairs(value) do
        if type(name) ~= "number" or name < 1 or name > count or name ~= math.floor(name) then names[#names + 1] = name end
    end
    table.sort(names, function(a, b) return tostring(a) < tostring(b) end)
    for _, name in ipairs(names) do parts[#parts + 1] = tostring(name) .. "=" .. write(value[name], depth - 1) end
    return "{" .. table.concat(parts, ", ") .. "}"
end

---Writes a line to the log. It is in the file at once, so that a crash does not take it.
---@param tag string
---@param text string?
local function line(tag, text)
    if not file then return end
    pcall(function()
        file:write(string.format("%s %9.3f %-9s %s\n", os.date("%H:%M:%S"), os.clock(), tag, clean(text or "")))
        file:flush()
    end)
end
navmeshLog.line = line

---Where the player is and looks.
local function place()
    local ok, text = pcall(function()
        local player = GetPlayer()
        if not player then return "no player" end
        local position, look = player:GetWorldPosition(), Game.GetCameraSystem():GetActiveCameraForward()
        return string.format("at %.3f, %.3f, %.3f looking %.3f, %.3f, %.3f", position.x, position.y, position.z, look.x, look.y, look.z)
    end)
    return ok and text or "place not known"
end

local function memory() return collectgarbage("count") / 1024 end

-- Files --------------------------------------------------------------------------------------------

---Deletes the oldest files of each kind.
local function tidy()
    local ok, entries = pcall(dir, FOLDER)
    if not ok or type(entries) ~= "table" then return end

    for kind, most in pairs(KEPT) do
        local names = {}
        for _, entry in pairs(entries) do
            if type(entry.name) == "string" and entry.name:sub(1, #kind + 1) == kind .. "-" then names[#names + 1] = entry.name end
        end
        table.sort(names)
        for index = 1, #names - most do os.remove(FOLDER .. "/" .. names[index]) end
    end
end

-- Files that are being written, each { file, name, next }: `next` gives the next text, nil at the end.
local writing = {}

---Writes a file over some frames.
---@param name string
---@param parts (fun(): string?)[] Each is asked until it has no more.
local function save(name, parts)
    local out, err = config.openFile(FOLDER .. "/" .. name, "w")
    if not out then
        line("ERROR", "could not write " .. name .. ": " .. tostring(err))
        return
    end
    writing[#writing + 1] = { file = out, name = name, parts = parts, at = 1 }
end

local function writeSome()
    local job = writing[1]
    if not job then return end

    local ok, err = pcall(function()
        local part = job.parts[job.at]
        local text = part and part()
        if text then
            job.file:write(text)
        elseif part then
            job.at = job.at + 1
        else
            job.file:close()
            table.remove(writing, 1)
            line("saved", job.name)
        end
    end)
    if not ok then
        line("ERROR", "writing " .. job.name .. ": " .. tostring(err))
        config.closeFileQuietly(job.file)
        table.remove(writing, 1)
    end
end

---A part of a file that is one text.
local function once(make)
    local done = false
    return function()
        if done then return nil end
        done = true
        return make()
    end
end

---A part of a file with a line for each entry of a list.
---@param list table[]
---@param format fun(entry: any): string
local function each(list, format)
    local at = 1
    return function()
        if at > #list then return nil end
        local lines = {}
        for index = at, math.min(at + CHUNK - 1, #list) do lines[#lines + 1] = format(list[index]) end
        at = at + CHUNK
        return table.concat(lines, "\n") .. "\n"
    end
end

---What a test build is, the game and the settings.
local function about_()
    local lines = {}
    local function add(name, get)
        local ok, value = pcall(get)
        lines[#lines + 1] = "# " .. name .. ": " .. (ok and write(value) or "not known, " .. clean(tostring(value)))
    end
    add("test build", function() return stamp or "not packed" end)
    add("World Builder", function() return about.version end)
    add("game", function() return Game.GetSystemRequestsHandler():GetGameVersion() end)
    add("CET", function() return GetVersion() end)
    add("navmesh plugin", function() return Game.WBNavStatus() end)
    add("window", function() return { GetDisplayResolution() } end)
    add("needs", function()
        local found = {}
        for _, entry in pairs(about.getDependencies()) do found[#found + 1] = entry.name .. " " .. tostring(entry.detectedVersion) .. " " .. tostring(entry.state) end
        return found
    end)
    add("settings", function()
        local found = {}
        for name, value in pairs(values) do
            if type(value) == "number" or type(value) == "boolean" or type(value) == "string" then found[name] = value end
        end
        return found
    end)
    return table.concat(lines, "\n") .. "\n"
end

---The outlines and points of suggestions, as the test tools read them.
local function suggestionLines(list)
    local lines = {}
    for index, item in ipairs(list) do
        lines[#lines + 1] = string.format("S %d %s %.2f", index, item.kind, item.area or 0)
        for _, kind in ipairs({ "floors", "cuts" }) do
            for _, piece in ipairs(item[kind] or {}) do
                local points = {}
                for _, point in ipairs(piece.points) do points[#points + 1] = string.format("%.3f,%.3f,%.3f", point.x, point.y, point.z) end
                lines[#lines + 1] = kind .. " " .. table.concat(points, ";")
            end
        end
        local rest = {}
        for name, value in pairs(item) do
            if name ~= "floors" and name ~= "cuts" then rest[name] = value end
        end
        lines[#lines + 1] = "I " .. write(rest, 4)
    end
    return lines
end

---All that a scan measured. The fine floor is in rows: `f i j`, then for each cell on along j its height in
---millimetres, its normal's x and y, what it is, and the height of the navmesh on it. "=" is the same as the one before.
local function scanParts(state, list, measure)
    local timing, roofs = measure.timing, measure.roofs
    local head = string.format("P %.3f %.3f %.3f %.4f %.4f 0\nV reach=%.2f minHeight=%.2f rays=%s clipped=%s lost=%s longest=%s\nT normal %s ls=%s\n",
        state.x, state.y, state.z, state.ox, state.oy, state.reach, state.minHeight, tostring(state.rays), tostring(measure.clipped),
        tostring(measure.lost), write(timing.longest or 0), (function()
            local parts = {}
            for name, value in pairs(timing) do parts[#parts + 1] = string.format("%s=%.5f", name, value) end
            table.sort(parts)
            return table.concat(parts, "|")
        end)(), tostring(measure.longestStep))

    local order, at = nil, 1
    local function floorRows()
        if not order then order = outline.inOrder(state.floor) end
        if at > #order then return nil end
        local lines, row, lastKey, last = {}, nil, nil, nil
        for index = at, math.min(at + CHUNK - 1, #order) do
            local k = order[index]
            local cell = state.floor[k]
            local raw = cell.raw or { cell.z, cell.nx, cell.ny, cell.nz }
            local flags = (cell.void and 1 or 0) + (state.solid[k] and 2 or 0) + (cell.topped and 4 or 0) + 8 * ((state.by or {})[k] or 0)
            local text = string.format("%.0f,%.3f,%.3f,%d,%s", raw[1] * 1000, raw[2], raw[3], flags, cell.height and string.format("%.0f", cell.height * 1000) or "")
            if lastKey ~= k - 1 or not row then
                row, last = { string.format("f %d %d", cell.i, cell.j) }, nil
                lines[#lines + 1] = row
            end
            row[#row + 1] = text == last and "=" or text
            lastKey, last = k, text
        end
        at = at + CHUNK
        for index, entry in ipairs(lines) do lines[index] = table.concat(entry, " ") end
        return table.concat(lines, "\n") .. "\n"
    end

    ---A map of cells, with what is known of each.
    local function cells(letter, map)
        local keys = nil
        local from = 1
        return function()
            if not keys then
                keys = {}
                for k in pairs(map or {}) do keys[#keys + 1] = k end
                table.sort(keys)
            end
            if from > #keys then return nil end
            local lines = {}
            for index = from, math.min(from + CHUNK / 2, #keys) do
                local cell = map[keys[index]]
                if type(cell) == "table" and cell.i then
                    local known = {}
                    for name, value in pairs(cell) do
                        if name ~= "i" and name ~= "j" and type(value) ~= "table" then known[#known + 1] = name .. "=" .. write(value) end
                    end
                    table.sort(known)
                    lines[#lines + 1] = string.format("%s %d %d %s", letter, cell.i, cell.j, table.concat(known, " "))
                end
            end
            from = from + math.floor(CHUNK / 2) + 1
            return table.concat(lines, "\n") .. "\n"
        end
    end

    return {
        once(about_), once(function() return head end),
        each(suggestionLines(list), function(text) return text end),
        each(roofs or {}, function(roof)
            return string.format("R %.1f %.1f %.1f %.1f %s %s %.2f %.2f", roof.area, roof.navmesh, roof.walls, roof.open, tostring(roof.isBuilding),
                tostring(roof.clipped), roof.x, roof.y)
        end),
        each(state.doors or {}, function(door) return "D " .. write(door, 3) end),
        each(state.movers or {}, function(mover) return "M " .. write(mover) end),
        each(state.elements or {}, function(element)
            local spawnable = element.spawnable or {}
            return "E " .. write({ name = element.name, kind = spawnable.modulePath, resource = spawnable.spawnData, position = spawnable.position,
                rotation = spawnable.rotation, scale = spawnable.scale }, 3)
        end),
        -- Ground, navmesh, what is blocked and roofed, in cells of three; then what stands on the navmesh, in fine ones.
        cells("G", state.ground), cells("NAV", state.nav), cells("BLOCKED", state.blocked), cells("ROOF", state.roofed),
        cells("MARK", state.marks), cells("LOW", state.lows),
        floorRows,
        once(function() return "END\n" end)
    }
end

-- Wrapping -----------------------------------------------------------------------------------------

local function packed(...) return { n = select("#", ...), ... } end

---Writes down every call of a function.
---@param module table
---@param name string
---@param title string
---@param options { args: (fun(...): string)?, after: (fun(took: number, ...): string?)?, quiet: boolean? }? `quiet` is for what runs on each frame: only errors and slow calls.
local function wrap(module, name, title, options)
    local original = module[name]
    options = options or {}
    if type(original) ~= "function" then
        line("ERROR", "there is no " .. title .. " to log")
        return
    end

    module[name] = function(...)
        if not options.quiet then
            local ok, text = pcall(options.args or function(...)
                local parts = {}
                for index = 1, select("#", ...) do parts[index] = write((select(index, ...)), 3) end
                return table.concat(parts, ", ")
            end, ...)
            line("call", title .. "(" .. (ok and text or "?") .. ")")
        end
        local began = os.clock()
        local results = packed(pcall(original, ...))
        local took = os.clock() - began
        if not results[1] then
            line("ERROR", title .. ": " .. tostring(results[2]) .. " " .. place())
            error(results[2], 0)
        end
        if options.after then
            local ok, text = pcall(options.after, took, unpack(results, 2, results.n))
            if not ok then line("ERROR", "logging " .. title .. ": " .. tostring(text)) elseif text then line("done", title .. " " .. text) end
        elseif took > SLOW then
            line("slow", string.format("%s %.0f ms", title, took * 1000))
        end
        return unpack(results, 2, results.n)
    end
end

-- What changed -------------------------------------------------------------------------------------

local written, changedAt, seenRevision = {}, nil, -1

---Writes down every piece of navmesh that is new, other than it was, or gone.
local function writeChanges()
    local there = {}
    for _, element in ipairs(document.elements) do
        if element.parent then
            there[element.id] = true
            local now = tostring(element.revision) .. tostring(element.name) .. tostring(element.visible) .. tostring(element.hiddenByParent) .. tostring(element.parent.name)
            local was = written[element.id]
            if not was or was.now ~= now then
                written[element.id] = { now = now, name = element.name }
                line(was and "changed" or "new", write({ id = element.id, name = element.name, kind = element:kind(), group = element.parent.name,
                    visible = element.visible, shape = element.shape, links = element.links }))
            end
        end
    end
    for id, was in pairs(written) do
        if not there[id] then
            line("gone", write({ id = id, name = was.name }))
            written[id] = nil
        end
    end
end

local lastSettings = nil

local function writeSettings()
    local now = {}
    for name, value in pairs(values) do
        if type(name) == "string" and name:sub(1, 7) == "navmesh" and type(value) ~= "function" and type(value) ~= "table" then now[name] = value end
    end
    for name, value in pairs(now) do
        if lastSettings and lastSettings[name] ~= value then line("setting", name .. " " .. write(lastSettings[name]) .. " -> " .. write(value)) end
    end
    lastSettings = now
end

-- Each frame ---------------------------------------------------------------------------------------

local lastFrame, frames, worst, pulseAt, secondAt = nil, 0, 0, 0, 0
local wasEnabled, lastWalk, lastTool = nil, nil, nil

local function watch()
    local now = os.clock()
    if lastFrame then frames, worst = frames + 1, math.max(worst, now - lastFrame) end
    lastFrame = now
    writeSome()

    if tools.editor.enabled ~= wasEnabled then
        wasEnabled = tools.editor.enabled
        line("tab", (wasEnabled and "opened " or "left ") .. place())
    end
    if tools.editor.tool ~= lastTool then
        lastTool = tools.editor.tool
        for name, tool in pairs(tools.editor.tools) do
            if tool == lastTool then line("tool", name) end
        end
    end
    if tools.walk.last ~= lastWalk then
        lastWalk = tools.walk.last
        line("walk", write(lastWalk))
    end
    if document.revision ~= seenRevision then seenRevision, changedAt = document.revision, now end
    if changedAt and now - changedAt >= SETTLE then
        changedAt = nil
        writeChanges()
    end
    if now >= secondAt then
        secondAt = now + 1
        writeSettings()
    end
    if now >= pulseAt then
        if pulseAt > 0 and (wasEnabled or tools.scan.running) then
            line("pulse", string.format("%.0f frames a second, longest frame %.0f ms, %.0f MB of Lua, %d pieces, %s", frames / PULSE, worst * 1000, memory(),
                #document.elements, place()))
        end
        pulseAt, frames, worst = now + PULSE, 0, 0
    end
end

-- Reports ------------------------------------------------------------------------------------------

---Saves all there is to know about where V is, with what the user has to say about it.
---@param text string
function navmeshLog.report(text)
    reports = reports + 1
    local name = string.format("report-%s-%02d.txt", navmeshLog.started, reports)
    line("REPORT", name .. " " .. write(text) .. " " .. place())

    local position = GetPlayer():GetWorldPosition()
    local lines = {}
    local function add(title, get)
        local ok, value = pcall(get)
        lines[#lines + 1] = title .. " " .. (ok and (type(value) == "string" and clean(value) or write(value)) or "ERROR " .. clean(tostring(value)))
    end
    add("NOTE", function() return write(text) end)
    add("SESSION", function() return navmeshLog.session .. ", scans " .. scans end)
    add("PLACE", place)
    add("UNDER V", function() return Game.WBNavProbe(position, 0) end)
    add("BUILD", function() return { last = tools.builder.last, cut = tools.builder.lastGameCut, under = tools.builder.lastUnderCut } end)
    add("EDITOR", function() return { tool = tools.editor.tool, error = tools.editor.error } end)
    add("SCAN", function() return { status = tools.scan.status, timing = tools.scan.measure.timing, roofs = tools.scan.measure.roofs } end)
    add("CHECK", function()
        local found = { status = tools.check.status }
        for index, problem in ipairs(tools.check.problems) do found[index] = { name = problem.element and problem.element.name, text = problem.text, spots = problem.spots } end
        return found
    end)
    add("WALK", function() return tools.walk.last end)
    for _, text_ in ipairs(suggestionLines(tools.scan.suggestions)) do lines[#lines + 1] = text_ end
    for _, element in ipairs(document.elements) do
        add("PIECE", function()
            return { id = element.id, name = element.name, kind = element:kind(), visible = element.visible, shape = element.shape, links = element.links }
        end)
    end
    for _, entry in ipairs(document.rejected) do add("REJECTED", function() return entry end) end

    -- The navmesh that is loaded, as the viewer reads it. The viewer reads its own again after.
    add("LOADED", function()
        local keys = Game.WBNavViewBuild(position, REPORT_REACH, REPORT_HEIGHT, 0, 0, position, 0)
        for index = 2, #keys do
            for kind, title in ipairs({ "OUTER", "INNER" }) do
                local parts = {}
                for at, value in ipairs(Game.WBNavViewFloats(index - 2, kind - 1)) do parts[at] = string.format("%.2f", value) end
                lines[#lines + 1] = title .. " " .. write(keys[index]) .. " " .. table.concat(parts, " ")
            end
        end
        for kind, title in pairs({ [3] = "LINK", [4] = "TILE" }) do
            local points, texts = Game.WBNavViewPoints(0, kind), Game.WBNavViewTexts(kind)
            for index, label in ipairs(texts) do
                lines[#lines + 1] = title .. " " .. write(label) .. " " .. write(kind == 3 and { points[2 * index - 1], points[2 * index] } or points[index])
            end
        end
        return keys[1] or ""
    end)
    tools.viewer.refresh()

    save(name, { once(about_), each(lines, function(entry) return entry end), once(function() return "END\n" end) })
    return name
end

---The note about logging, and the report button.
function navmeshLog.draw()
    style.styledTextWrapped(IconGlyphs.AlertOutline .. " TEST BUILD: what you do with the navmesh tools is written to log files in full, so that faults can be found and Scan can be tuned. The final version does not do this. Nothing is sent: the files stay on your computer until you send them.", style.warnColor)
    if not file then
        style.styledTextWrapped("The log could not be opened, so nothing is being logged.", style.warnColor)
        return
    end

    ImGui.SetNextItemWidth(-1)
    note = style.inputTextWithHint("##navmeshReportNote", "What is wrong here?", note, 400)
    if ImGui.Button(IconGlyphs.AlertOutline .. " Report a problem##navmeshReport") then
        local ok, name = pcall(navmeshLog.report, note)
        if ok then
            answer, note = "Saved " .. name .. ". Take a screenshot too, and send both with the rest of the logs folder.", ""
        else
            line("ERROR", "report: " .. tostring(name))
            answer = "The report could not be saved: " .. tostring(name)
        end
    end
    style.wrappedTooltip("Stand where it went wrong and look at it. This saves your note with the navmesh round V, what you drew, and what Scan and Check found, to entSpawner/" .. FOLDER .. ".")
    if answer ~= "" then style.mutedText(answer) end
end

-- Start --------------------------------------------------------------------------------------------

---Starts the log and wraps the tools.
---@param ui table `navmeshUI`, which has every tool.
function navmeshLog.install(ui)
    tools, ui.log = ui, navmeshLog
    navmeshLog.started = os.date("%Y%m%d-%H%M%S")
    navmeshLog.session = "session-" .. navmeshLog.started .. ".log"
    tidy()
    file = config.openFile(FOLDER .. "/" .. navmeshLog.session, "a")
    stamp = config.fileExists(STAMP_FILE) and config.loadFile(STAMP_FILE) or nil
    line("start", "World Builder " .. about.version .. ", test build " .. write(stamp or "not packed"))

    -- The game is not up yet when the mod loads, so what it can tell waits for the first frame.
    local told, toldRejected = false, false
    local onDraw = ui.editor.onDraw
    ui.editor.onDraw = function(...)
        if not told then
            told = true
            pcall(function()
                for text in about_():gmatch("[^\n]+") do line("about", text) end
            end)
        end
        local enabled = ui.editor.enabled
        onDraw(...)
        if not toldRejected then
            toldRejected = true
            line("rejected", write(document.rejected))
        end
        if enabled and not ui.editor.enabled and ui.editor.error then line("ERROR", "The navmesh editor stopped on an error: " .. ui.editor.error .. " " .. place()) end
        local ok, err = pcall(watch)
        if not ok then line("ERROR", "watching: " .. tostring(err)) end
    end

    for _, level in ipairs({ "info", "warn", "error" }) do
        local original = logger[level]
        logger[level] = function(self, ...)
            local parts = {}
            for index = 1, select("#", ...) do parts[index] = tostring((select(index, ...))) end
            line("wb " .. level, table.concat(parts, " "))
            return original(self, ...)
        end
    end

    local scan, measure = ui.scan, ui.scan.measure
    measure.keepState = true
    wrap(scan, "start", "scan.start", { args = function() return write({ reach = settings.navmeshScanReach, minHeight = settings.navmeshScanMinHeight }) .. " " .. place() end })
    for _, name in ipairs({ "cancel", "acceptAll", "rejectAll", "forgetRejected" }) do wrap(scan, name, "scan." .. name) end
    for _, name in ipairs({ "accept", "reject" }) do
        wrap(scan, name, "scan." .. name, { args = function(index)
            local item = scan.suggestions[index]
            return index .. (item and string.format(" %s %.2f m2 at %.2f, %.2f, %.2f", item.kind, item.area or 0, item.x, item.y, item.z) or "")
        end })
    end
    wrap(measure, "run", "scan step", { quiet = true, after = function(took)
        if took > SLOW then return string.format("took %.0f ms, longest so far %s, %.0f MB of Lua", took * 1000, tostring(measure.longestStep), memory()) end
    end })
    local tick = scan.tick
    scan.tick = function()
        local was = scan.running
        local ok, err = pcall(tick)
        if not ok then
            line("ERROR", "scan, after " .. tostring(measure.longestStep) .. ": " .. tostring(err) .. " timing " .. write(measure.timing))
            error(err, 0)
        end
        if was and not scan.running and measure.state then
            scans = scans + 1
            local name = string.format("scan-%s-%02d.txt", navmeshLog.started, scans)
            local state = measure.state
            measure.state = nil
            local counts = {}
            for _, item in ipairs(scan.suggestions) do counts[item.kind] = (counts[item.kind] or 0) + 1 end
            line("scanned", write({ file = name, found = counts, status = scan.status, timing = measure.timing, longest = measure.longestStep, clipped = measure.clipped,
                lost = measure.lost, switched = scan.switched.note, roofs = measure.roofs, loaded = #(state.elements or {}) }))
            local made, parts = pcall(scanParts, state, scan.suggestions, measure)
            if made then save(name, parts) else line("ERROR", "scan file: " .. tostring(parts)) end
        end
    end

    wrap(ui.builder, "build", "build", {
        args = function(live)
            builds = builds + 1
            return string.format("number %d, %d shapes, %d links", builds, #live.shapes, #live.links)
        end,
        after = function(took, result)
            return string.format("%.0f ms %s", took * 1000, write({ result = result, cut = ui.builder.lastGameCut, under = ui.builder.lastUnderCut }))
        end
    })
    wrap(ui.builder, "clear", "build.clear")
    wrap(ui.builder, "keepTiles", "build.keepTiles", { quiet = true })
    wrap(ui.builder, "export", "export", {
        args = function(all) return write({ shapes = all.shapes, links = all.links }) end,
        after = function(took, navmesh, problems)
            local sizes = {}
            for _, tile in ipairs(navmesh and navmesh.tiles or {}) do sizes[#sizes + 1] = #(tile.bytes or "") end
            local edited = {}
            for _, tile in ipairs(navmesh and navmesh.gameTiles or {}) do
                edited[#edited + 1] = { x = tile.x, y = tile.y, agent = tile.agent, resource = tile.resource, sector = tile.sector, row = tile.row,
                    expectedNodes = tile.expectedNodes, removed = #tile.removedIds, size = #(tile.bytes or "") }
            end
            return string.format("%.0f ms %s", took * 1000, write({ made = navmesh ~= nil, tiles = sizes, gameTiles = edited, linkData = navmesh and navmesh.linkData, problems = problems }))
        end
    })
    wrap(ui.check, "run", "check", { after = function(took)
        local found = {}
        for index, problem in ipairs(ui.check.problems) do found[index] = { name = problem.element and problem.element.name, text = problem.text, spots = problem.spots } end
        return string.format("%.0f ms %s", took * 1000, write({ status = ui.check.status, problems = found }))
    end })
    for _, name in ipairs({ "start", "replay", "cancel" }) do wrap(ui.walk, name, "walk." .. name) end
    wrap(ui.walk, "tick", "walk.tick", { quiet = true })

    for _, name in ipairs({ "merge", "splitAlong", "beginEdit", "acceptEdit", "cancelEdit", "commitPending", "addStairs", "removeLink", "undoStep", "beginTurn", "endTurn" }) do
        wrap(ui.editor, name, "editor." .. name, { args = function(...)
            local parts = {}
            for index = 1, select("#", ...) do
                local value = select(index, ...)
                parts[index] = type(value) == "table" and value.isNavmesh and write(value.name) or write(value, 2)
            end
            return table.concat(parts, ", ")
        end })
    end
    wrap(document, "reject", "document.reject")
    wrap(ui.history, "requestUndo", "undo")
    wrap(ui.history, "requestRedo", "redo")
    wrap(ui.objects, "make", "makeWalkable")
    for _, name in ipairs({ "climb", "vault" }) do wrap(ui.jumps, name, "link." .. name) end
    wrap(require("modules/utils/navmesh/navmeshDoors"), "add", "link.door")
    wrap(require("modules/utils/navmesh/navmeshLadders"), "add", "link.ladder")
    for _, name in ipairs({ "goTo", "goToProblem" }) do
        wrap(require("modules/utils/navmesh/navmeshLocate"), name, "teleport", { args = function(target)
            return write(target and (target.name or target.text))
        end })
    end
end

return navmeshLog
