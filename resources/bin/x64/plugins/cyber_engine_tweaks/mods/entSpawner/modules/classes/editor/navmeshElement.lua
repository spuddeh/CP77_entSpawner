local utils = require("modules/utils/core/utils")
local saveState = require("modules/utils/project/saveState")
local element = require("modules/classes/editor/element")
local positionable = require("modules/classes/editor/positionable")
local navmeshData = require("modules/utils/navmesh/navmeshData")

---A piece of navmesh: a floor, a cut-out, or the links of one door, ladder or jump. It is not a node
---of its own: the export puts all of a project's navmesh together.
---@class navmeshElement : positionable
---@field shape navmeshShape? A floor's or cut-out's.
---@field links navmeshLinkData[]? Anything else's.
---@field isNavmesh boolean
---@field revision integer Counts its changes.
local navmeshElement = setmetatable({}, { __index = positionable })

---What each kind is called, and its icon.
navmeshElement.kinds = {
	floor = { name = "Floor", icon = IconGlyphs.VectorPolygon },
	cut = { name = "Cut-out", icon = IconGlyphs.ContentCut },
	door = { name = "Door link", icon = IconGlyphs.DoorOpen },
	ladder = { name = "Ladder", icon = IconGlyphs.Ladder },
	climb = { name = "Climb", icon = IconGlyphs.StairsUp },
	vault = { name = "Vault", icon = IconGlyphs.DebugStepOver },
	link = { name = "Link", icon = IconGlyphs.TransitConnectionVariant },
	stairs = { name = "Stairs", icon = IconGlyphs.Stairs },
	removed = { name = "Removed link", icon = IconGlyphs.LinkVariantOff }
}

-- Loaded on first use, because they need this file themselves. Looking a module up is slow.
local navmeshEditor, propertiesUI, navmeshLocate = nil, nil, nil

local function getEditor()
	navmeshEditor = navmeshEditor or require("modules/utils/navmesh/navmeshEditor")
	return navmeshEditor
end

local function isEditing(instance)
	local editing = getEditor().editing
	return editing ~= nil and editing.element == instance
end

function navmeshElement:new(sUI)
	local o = positionable.new(self, sUI)

	o.name = "Floor"
	o.modulePath = "modules/classes/editor/navmeshElement"
	o.expandable = false
	o.isNavmesh = true
	o.shape = nil
	o.links = nil
	o.revision = 0
	-- Only how far it was turned since it was loaded: its corners are where they are.
	o.rotation = EulerAngles.new(0, 0, 0)
	o.class = utils.combine(o.class, { "navmeshElement" })
	o.quickOperations = {
		[IconGlyphs.Pencil] = {
			operation = function (instance) getEditor().beginEdit(instance) end,
			condition = function (instance) return not isEditing(instance) and instance:kind() ~= "removed" end,
			tooltip = "Edit"
		},
		[IconGlyphs.RunFast] = {
			operation = function (instance) instance:teleportTo() end,
			condition = function (instance) return not isEditing(instance) end,
			tooltip = "Teleport to it",
			allowWhenLocked = true
		},
		[IconGlyphs.CheckBold] = {
			operation = function () getEditor().acceptEdit() end,
			condition = isEditing,
			tooltip = "Keep the changes\nENTER"
		},
		[IconGlyphs.CloseThick] = {
			operation = function () getEditor().cancelEdit() end,
			condition = isEditing,
			tooltip = "Put it back as it was\nESC"
		}
	}

	setmetatable(o, { __index = self })
	return o
end

---What it is, by its part in `navmeshElement.kinds`.
---@return string
function navmeshElement:kind()
	if self.shape then return self.shape.kind == "cut" and "cut" or "floor" end

	local link = self.links and self.links[1] or {}
	return (link.removed and "removed") or link.prefab or (link.linkType == "Ladder" and "ladder") or (link.door and "door") or "link"
end

---What it is called and shown as, by its part in `navmeshElement.kinds`: a floor can be stairs.
---@return string
function navmeshElement:look()
	local shape = self.shape
	if shape and shape.kind ~= "cut" then return shape.surface == 15 and not navmeshData.onlyChanges(shape) and "stairs" or "floor" end
	return self:kind()
end

---Takes a shape or links. They are kept, not copied.
---@param data { shape: navmeshShape?, links: navmeshLinkData[]? }
function navmeshElement:setNavmesh(data)
	self.shape, self.links = data.shape, data.links
	-- Links that belong together are told by a number they share.
	for _, link in ipairs(self.links or {}) do link.pair = #self.links > 1 and self.id or nil end
	self:changed()
end

---Says that the shape or links changed.
function navmeshElement:changed()
	self.revision = self.revision + 1
	self.icon = navmeshElement.kinds[self:look()].icon
	saveState.markDirty(self)
	if self.parent and self.parent.invalidateAutoCenterCache then self.parent:invalidateAutoCenterCache(true) end
	-- A selection of several is not their parent, and is told this way.
	element.bumpWireframeEpoch(self)
end

function navmeshElement:load(data, silent)
	positionable.load(self, data, silent)
	self:setNavmesh(utils.deepcopy(data.navmesh or {}))
end

---@param ctx serializeContext?
function navmeshElement:serialize(ctx)
	local data = positionable.serialize(self, ctx)
	data.navmesh = { shape = utils.deepcopy(self.shape), links = utils.deepcopy(self.links) }
	return data
end

function navmeshElement:getProperties()
	-- What is being edited is moved in the world.
	local properties = isEditing(self) and {} or positionable.getProperties(self)

	table.insert(properties, 1, {
		id = "navmesh",
		name = "Navmesh",
		defaultHeader = true,
		draw = function ()
			propertiesUI = propertiesUI or require("modules/ui/navmeshPropertiesUI")
			propertiesUI.draw(self)
		end
	})
	return properties
end

-- Navmesh only turns about the vertical.
local AXES = { x = true, y = true, z = true }
local TURNS = { roll = false, pitch = false, yaw = true }

function navmeshElement:drawTransform()
	self.controlsHovered = false
	self:drawPosition(self:getPosition(), AXES)
	self:drawRelativePosition(AXES)
	self:drawRotation(self:getRotation(), TURNS)
end

---What can be set on several at once.
function navmeshElement:getGroupedProperties()
	local properties = positionable.getGroupedProperties(self)

	properties.navmesh = {
		id = "navmesh",
		name = "Navmesh",
		draw = function (_, entries)
			propertiesUI = propertiesUI or require("modules/ui/navmeshPropertiesUI")
			propertiesUI.drawGrouped(entries)
		end
	}
	return properties
end

---Takes the player onto a floor, and beside anything else.
function navmeshElement:teleportTo()
	navmeshLocate = navmeshLocate or require("modules/utils/navmesh/navmeshLocate")
	navmeshLocate.goTo(self)
end

---Every point that makes it up.
---@return table[]
function navmeshElement:getPoints()
	if self.shape then return self.shape.points end

	local points = {}
	for _, link in ipairs(self.links or {}) do
		points[#points + 1] = link.from
		points[#points + 1] = link.to
	end
	return points
end

---@return Vector4 min
---@return Vector4 max
function navmeshElement:getBounds()
	local points = self:getPoints()
	if #points == 0 then return Vector4.new(0, 0, 0, 0), Vector4.new(0, 0, 0, 0) end

	local min, max = Vector4.new(math.huge, math.huge, math.huge, 0), Vector4.new(-math.huge, -math.huge, -math.huge, 0)
	for _, point in ipairs(points) do
		min.x, min.y, min.z = math.min(min.x, point.x), math.min(min.y, point.y), math.min(min.z, point.z)
		max.x, max.y, max.z = math.max(max.x, point.x), math.max(max.y, point.y), math.max(max.z, point.z)
	end
	return min, max
end

function navmeshElement:getSize()
	local min, max = self:getBounds()
	return utils.subVector(max, min)
end

function navmeshElement:getCenter()
	local min, max = self:getBounds()
	return utils.multVector(utils.addVector(min, max), 0.5)
end

---The middle of its points, which turning it leaves where it is.
function navmeshElement:getPosition()
	local points = self:getPoints()
	local x, y, z = 0, 0, 0
	for _, point in ipairs(points) do x, y, z = x + point.x / #points, y + point.y / #points, z + point.z / #points end
	return Vector4.new(x, y, z, 0)
end

function navmeshElement:setPosition(position)
	self:setPositionDelta(utils.subVector(position, self:getPosition()))
end

function navmeshElement:setPositionDelta(delta)
	-- One of the game's own links is where the game has it.
	if (delta.x == 0 and delta.y == 0 and delta.z == 0) or self:kind() == "removed" then return end

	local function shift(point)
		point.x, point.y, point.z = point.x + delta.x, point.y + delta.y, point.z + delta.z
	end
	for _, point in ipairs(self:getPoints()) do shift(point) end
	for _, link in ipairs(self.links or {}) do
		if link.node then shift(link.node) end
	end
	self:changed()
end

function navmeshElement:getRotation()
	return self.rotation
end

---Navmesh only turns about the vertical.
function navmeshElement:setRotation(rotation)
	if self.rotationLocked or self:kind() == "removed" then return end

	local yaw = rotation.yaw - self.rotation.yaw
	self.rotation = EulerAngles.new(0, 0, rotation.yaw)
	if yaw == 0 then return end

	local middle = self:getPosition()
	local c, s = math.cos(math.rad(yaw)), math.sin(math.rad(yaw))
	local function turn(point)
		local x, y = point.x - middle.x, point.y - middle.y
		point.x, point.y = middle.x + x * c - y * s, middle.y + x * s + y * c
	end
	for _, point in ipairs(self:getPoints()) do turn(point) end
	for _, link in ipairs(self.links or {}) do
		if link.node then
			turn(link.node)
			link.node.yaw = (link.node.yaw or 0) + yaw
		end
	end
	self:changed()
end

function navmeshElement:setRotationDelta(delta)
	self:setRotation(EulerAngles.new(0, 0, self.rotation.yaw + delta.yaw))
end

return navmeshElement
