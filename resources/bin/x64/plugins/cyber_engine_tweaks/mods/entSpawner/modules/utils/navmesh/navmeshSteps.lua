---Finds the slope of stairs from the heights along them.

local navmeshSteps = {}

-- Heights this near (metres) the bottom or the top are the ground or the landing, and not steps between them.
local LEVEL = 0.03
-- Heights next to each other are one step while they differ by less than this, metres.
local SAME_STEP = 0.02
-- Steps are no further (metres) off the slope than this, as a share of how high the stairs are, and never more than MOST_OFF.
local OFF_SHARE, MOST_OFF = 0.3, 0.6
-- Anything flatter than this, as rise over run, is no stairs.
local LEAST_RISE = 0.05

---The straight line through the middle of the steps.
---@param heights { t: number, z: number }[] How far along each is, and its height, in order.
---@param low number The ground at the bottom.
---@param high number The landing at the top.
---@return number? from How far along the line is at the bottom's height.
---@return number? to How far along it is at the top's. Nil when the heights are not those of stairs.
function navmeshSteps.slope(heights, low, high)
    -- The middle of each step between the ground and the landing.
    local middles, first, last = {}, nil, nil
    local function close()
        if first then middles[#middles + 1] = { t = (first.t + last.t) / 2, z = (first.z + last.z) / 2 } end
        first, last = nil, nil
    end
    for _, at in ipairs(heights) do
        if at.z <= low + LEVEL or at.z >= high - LEVEL then
            close()
        else
            if first and math.abs(at.z - first.z) >= SAME_STEP then close() end
            first, last = first or at, at
        end
    end
    close()
    if #middles < 2 then return nil, nil end

    local count, t, z, tt, tz = #middles, 0, 0, 0, 0
    for _, at in ipairs(middles) do t, z, tt, tz = t + at.t, z + at.z, tt + at.t * at.t, tz + at.t * at.z end
    local spread = tt - t * t / count
    if spread < 1e-6 then return nil, nil end
    local rise = (tz - t * z / count) / spread
    if rise < LEAST_RISE then return nil, nil end
    local base = (z - rise * t) / count

    local most = math.min(MOST_OFF, math.max(0.1, (high - low) * OFF_SHARE))
    for _, at in ipairs(middles) do
        if math.abs(at.z - base - rise * at.t) > most then return nil, nil end
    end
    return (low - base) / rise, (high - base) / rise
end

return navmeshSteps
