local style = require("modules/ui/style")
local input = require("modules/utils/core/input")
local config = require("modules/utils/core/config")

---The navmesh guide, in a window of its own. The text is `data/static/navmesh_guide.md`, which is also
---the page people read online, so a change to the guide goes there and nowhere else.
---It reads `##` and `###` headings, numbered and bulleted lists, bold and plain paragraphs.
local navmeshGuideUI = { open = false }

local GUIDE = "data/static/navmesh_guide.md"
local WIDTH, HEIGHT, LEAST_WIDTH, LEAST_HEIGHT = 560, 640, 320, 240
local LIST_INDENT, NUMBER_WIDTH = 20, 22

local sections
local laidOutFor

---Words of a line, each a list of pieces, as bold can start or stop inside a word.
local function readWords(text)
    local words, bold = {}, false
    -- A number stays on the same line as its metres.
    text = text:gsub("`", ""):gsub("(%d) m%f[%A]", "%1\194\160m")
    for word in text:gmatch("%S+") do
        local pieces, at = {}, 1
        while at <= #word do
            local from = word:find("**", at, true)
            if from ~= at then
                pieces[#pieces + 1] = { text = word:sub(at, (from or #word + 1) - 1), bold = bold }
            end
            if not from then break end
            bold = not bold
            at = from + 2
        end
        words[#words + 1] = pieces
    end
    return words
end

---@return table sections Each with a title and its items.
local function readGuide()
    local file, err = config.openFile(GUIDE, "r")
    if not file then
        return { { title = "The guide could not be read", isOpen = true,
            items = { { kind = "text", depth = 0, words = readWords(GUIDE .. ": " .. tostring(err)) } } } }
    end

    local found = {}
    for line in file:lines() do
        line = line:gsub("%s+$", "")
        local level, heading = line:match("^(#+) (.*)$")
        local spaces, number, numbered = line:match("^(%s*)(%d+%.) (.*)$")
        local bulletSpaces, bulleted = line:match("^(%s*)%- (.*)$")
        local section = found[#found]
        if level == "##" then
            found[#found + 1] = { title = heading, isOpen = #found == 0, items = {} }
        elseif line ~= "" and section then
            local item
            if heading then
                item = { kind = "heading", depth = 0, words = readWords("**" .. heading .. "**") }
            elseif number then
                item = { kind = "list", mark = number, depth = #spaces > 0 and 1 or 0, words = readWords(numbered) }
            elseif bulleted then
                item = { kind = "list", mark = "-", depth = #bulletSpaces > 0 and 1 or 0, words = readWords(bulleted) }
            else
                item = { kind = "text", depth = 0, words = readWords(line) }
            end
            section.items[#section.items + 1] = item
        end
    end
    file:close()
    return found
end

---Break an item into lines that fit, each a list of runs in one colour.
local function layOut(item, width)
    local space = ImGui.CalcTextSize(" ")
    local lines, line, used = {}, {}, 0
    for _, word in ipairs(item.words) do
        local wordWidth = 0
        for _, piece in ipairs(word) do wordWidth = wordWidth + ImGui.CalcTextSize(piece.text) end
        if used > 0 and used + space + wordWidth > width then
            lines[#lines + 1] = line
            line, used = {}, 0
        end
        for index, piece in ipairs(word) do
            local text = (index == 1 and used > 0) and " " .. piece.text or piece.text
            local last = line[#line]
            if last and last.bold == piece.bold then last.text = last.text .. text else line[#line + 1] = { text = text, bold = piece.bold } end
        end
        used = used + wordWidth + (used > 0 and space or 0)
    end
    lines[#lines + 1] = line
    item.lines = lines
end

local function itemIndent(item)
    return (item.depth * LIST_INDENT + (item.mark and NUMBER_WIDTH or 0)) * style.viewSize
end

local function drawItem(item, left)
    if item.kind == "heading" then ImGui.Spacing() end
    local indent = itemIndent(item)
    for number, line in ipairs(item.lines) do
        if number == 1 and item.mark then
            ImGui.SetCursorPosX(left + indent - NUMBER_WIDTH * style.viewSize)
            style.mutedText(item.mark)
            ImGui.SameLine()
        end
        ImGui.SetCursorPosX(left + indent)
        for index, run in ipairs(line) do
            if index > 1 then ImGui.SameLine() end
            style.styledText(run.text, run.bold and style.regularColor or style.mutedColor)
        end
    end
    ImGui.Dummy(0, 5 * style.viewSize)
end

local function setAll(isOpen)
    for _, section in ipairs(sections) do section.isOpen = isOpen end
end

local function drawSections()
    style.drawExpandCollapseButtons("navmeshGuide", function() setAll(true) end, function() setAll(false) end,
        { expandTooltip = "Open every section", collapseTooltip = "Close every section" })
    ImGui.Separator()

    -- The list scrolls on its own, so the two buttons stay in reach.
    if ImGui.BeginChild("##navmeshGuideText") then
        local width = ImGui.GetContentRegionAvail()
        local left = ImGui.GetCursorPosX()
        local fits = width .. " " .. ImGui.GetFontSize()
        if laidOutFor ~= fits then
            for _, section in ipairs(sections) do
                for _, item in ipairs(section.items) do layOut(item, width - itemIndent(item)) end
            end
            laidOutFor = fits
        end

        for index, section in ipairs(sections) do
            ImGui.SetNextItemOpen(section.isOpen)
            section.isOpen = ImGui.CollapsingHeader(section.title .. "##navmeshGuide" .. index)
            if section.isOpen then
                ImGui.Spacing()
                ImGui.PushStyleVar(ImGuiStyleVar.ItemSpacing, 0, 2 * style.viewSize)
                for _, item in ipairs(section.items) do drawItem(item, left) end
                ImGui.PopStyleVar()
            end
        end
    end
    ImGui.EndChild()
end

---The button that opens and closes the guide.
function navmeshGuideUI.drawButton()
    local state, toggled = style.toggleButton(IconGlyphs.BookOpenPageVariantOutline .. "##navmeshGuide", navmeshGuideUI.open)
    if toggled then navmeshGuideUI.open = state end
    style.wrappedTooltip("Navmesh guide: how navmesh works, and the rules for making it.")
end

---Drawn whichever tab is open, so the guide can stay beside the work.
function navmeshGuideUI.drawWindow()
    if not navmeshGuideUI.open then return end
    sections = sections or readGuide()

    local screenWidth, screenHeight = GetDisplayResolution()
    ImGui.SetNextWindowSizeConstraints(LEAST_WIDTH * style.viewSize, LEAST_HEIGHT * style.viewSize, screenWidth, screenHeight)
    ImGui.SetNextWindowSize(WIDTH * style.viewSize, HEIGHT * style.viewSize, ImGuiCond.FirstUseEver)
    ImGui.SetNextWindowPos(screenWidth * 0.5, screenHeight * 0.5, ImGuiCond.FirstUseEver, 0.5, 0.5)
    local isOpen, isDrawn = ImGui.Begin(IconGlyphs.BookOpenPageVariantOutline .. " Navmesh guide##wb-navmesh-guide-wui", true, ImGuiWindowFlags.NoCollapse)
    -- A click on the guide is not a click in the world behind it.
    input.updateContext("main")
    if isDrawn then drawSections() end
    ImGui.End()
    navmeshGuideUI.open = isOpen
end

return navmeshGuideUI
