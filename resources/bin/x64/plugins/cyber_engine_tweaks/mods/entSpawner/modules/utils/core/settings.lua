local config = require("modules/utils/core/config")

---@class settingsData
---@field public spawnPos integer
---@field public spawnDist number
---@field public posSteps number
---@field public precisionMultiplier number
---@field public coarsePrecisionMultiplier number
---@field public rotSteps number
---@field public rotationShiftClickStep number
---@field public applyRotationWhenDropped boolean Default "Apply Rotation When Dropped" state for newly created elements.
---@field public dropToFloorMode integer Where a dropped element lands: 0 = asset origin on the surface, 1 = bounding box bottom on the surface.
---@field public despawnOnReload boolean
---@field public deleteConfirm boolean
---@field public moveCloneToParent integer
---@field public spawnUIOnlyNames boolean
---@field public spawnUIHierarchyTree boolean
---@field public posePreviewTree boolean Animations (preview only): hierarchy tree instead of a flat list.
---@field public posePreviewOrigins table<string, boolean> Animations (preview only): shown origins (`base`, `plDlc`, `modded`).
---@field public posePreviewLoop boolean Animations (preview only): loop the previewed clip.
---@field public colliderColor integer
---@field public selectedType string
---@field public lastVariants table
---@field public spawnUIFilter string
---@field public savedUIFilter string
---@field public windowStates table
---@field public editorBottomSize integer
---@field public gizmoOnHover boolean
---@field public gizmoOnSelected boolean
---@field public arrowScaleWithDistance boolean
---@field public arrowSizeMultiplier number
---@field public gizmoRingMode string Rotation rings: "combined" with the arrows, "split" (G and R switch between them) or "off"
---@field public gizmoRingQuarters boolean Rotation rings show only the quarter facing the camera
---@field public gizmoRingSize number Rotation ring radius as a multiple of the arrow length
---@field public rotationSnapStep number Degrees a rotation snaps to while Shift is held
---@field public outlineSelected boolean
---@field public componentParentChain boolean
---@field public componentKindsOpen boolean
---@field public componentHelpersDefault boolean
---@field public componentRadiusHelpersDefault boolean
---@field public selectedVisualizersEnabled boolean
---@field public outlineColor integer
---@field public editorWidth integer
---@field public mainWindowWidth integer
---@field public mainWindowHeight integer
---@field public resetSpawnPopupSearch boolean
---@field public spawnAtCursor boolean
---@field public defaultAISpotNPC string
---@field public defaultAISpotAppearance string
---@field public defaultAISpotSpeed number
---@field public defaultLightColor number[] Default RGB color for newly spawned static lights.
---@field public defaultSplineCurveQuality number
---@field public staticMarkerShowName boolean Default "Show Name" state for newly created Static Markers.
---@field public staticMarkerNameMode integer Static Marker label content: 0 = element name, 1 = simplified NodeRef, 2 = full NodeRef.
---@field public nodeRefPrefix string
---@field public cacheExclusions table
---@field public assetPreviewEnabled table
---@field public prefabsAssetPreviewEnabled boolean Master switch for hover previews in the Prefabs sub-tab.
---@field public prefabPreviewMaxAssets number
---@field public spawnNewVisualizerEnabledByModule table<string, boolean>
---@field public filterTags table
---@field public favoritesFilter string
---@field public favoritesTagsAND boolean
---@field public favoritesGroupingState table
---@field public assetFavoritesFilter string
---@field public assetFavoritesFilterTags table
---@field public assetFavoritesTagsAND boolean
---@field public assetFavoritesGroupOpen table
---@field public mainWindowName string
---@field public draggingThreshold number
---@field public cameraMovementSpeed number
---@field public cameraRotateSpeed number
---@field public cameraZoomSpeed number
---@field public setLoadedGroupAsSpawnNew boolean
---@field public groupLoadSpeedPreset integer
---@field public exportTemplatesHeight number
---@field public skipLossyConversionWarning boolean
---@field public skipTemplateDeleteConfirm boolean
---@field public editorDockLeft boolean
---@field public groupWireframeEnabled boolean
---@field public wireframeColorStyle integer
---@field public spawnedUIPerfEnabled boolean
---@field public spawnedUIPerfShowPanel boolean
---@field public colorPickerStyle integer
---@field public rhtAddonReplacerMode string
---@field public rhtAddonMeshTargetType string
---@field public previewTimelineDockBottom boolean
---@field public previewTimelineDockHeight number
---@field public previewTimelineZoom number
---@field public previewTimelineSnapEnabled boolean
---@field public previewTimelineSnapSec number
---@field public actionLabelDisplayMode integer
---@field public stickyRowsEnabled boolean
---@field public underscoreNames boolean Replace spaces with `_` in element names when edited, added or generated.
---@field public speedUnit integer
---@field public speedTimelineDockBottom boolean
---@field public speedTimelineDockHeight number
---@field public speedTimelineZoom number
---@field public speedTimelineSnapEnabled boolean
---@field public speedTimelineSnapMeters number
---@field public defaultColliderMaterial integer
---@field public defaultGroupProject table? Default project tag ({name, icon, color}) assigned to new groups, or nil for none.
---@field public defaultStreamingPreset integer Default streaming distance preset index (0 = Interior) for new spawnables.
---@field public defaultExportFormat integer Default export XL format (0 = JSON, 1 = YAML).
---@field public defaultArchivePath string Default export archive path, relative to the WolvenKit project's `archive` folder. Empty = export name.
---@field public defaultVariantOn boolean Default visible state applied when an export variant receives a non-default name.
---@field public previewBindings table<string, string> ImGuiKey names bound to the asset preview controls, keyed by action id. Empty until first resolved from the game language.
---@field public autoSaveEnabled boolean Periodically write modified root groups back to their project file.
---@field public autoSaveIntervalMinutes number Minutes between auto-save passes.
---@field public autoSaveShowToasts boolean Show a toast when a group is auto-saved.
---@field public sessionRestoreEnabled boolean Keep a crash-recovery snapshot of the Spawned tab.
---@field public autoSaveQuietSeconds number Idle time required after the last edit before a group is processed.
---@field public persistenceBudgetMs number Per-frame time budget for the persistence pipeline.
---@field public autoSaveVerifyEvery integer Verify every Nth auto-save against a cache-free rebuild (0 = never).
---@field public autoSaveCacheEnabled boolean Reuse cached per-node JSON. Disable to fall back to full rebuilds.
---@field public validateAssetTypes boolean Refuse to spawn an asset whose resource type the node cannot spawn.
---@field public savedSortMode integer Order of the Projects tab: 1 = alphabetically, 2 = last loaded first.
---@field public savedLoadOrder table<string, integer> Load rank per project file, higher is more recent. Only used by the "last loaded" sort mode.
---@field public navmeshShow boolean Spawned tab: draw the navmesh round the player, loaded and drawn.
---@field public navmeshAgent integer Navmesh tab: 0 = the mesh people walk, 1 = the mesh vehicles drive.
---@field public navmeshRadius number Navmesh tab: metres round the player that are drawn.
---@field public navmeshHeight number Navmesh tab: metres above and below the player that are drawn.
---@field public navmeshColorBy integer Navmesh tab: 0 = area, 1 = layer, 2 = tile, 3 = island.
---@field public navmeshFill boolean Navmesh tab: fill each polygon as well as outlining the mesh.
---@field public navmeshInnerEdges boolean Navmesh tab: draw the edges between polygons.
---@field public navmeshLabels boolean Navmesh tab: name each tile and each off-mesh connection.
---@field public navmeshLinks boolean Navmesh tab: draw off-mesh connections.
---@field public navmeshRefresh number Navmesh tab: seconds between reads of the mesh while the player stands still.
---@field public navmeshLineWidth number Navmesh tab: outline width in pixels.
---@field public navmeshFillOpacity number Navmesh tab: fill opacity, 0 to 1.
---@field public navmeshInnerOpacity number Navmesh tab: opacity of the edges between polygons, 0 to 1.
---@field public navmeshLabelScale number Navmesh tab: size of the labels.
---@field public navmeshDrawFlat boolean Navmesh view: it shows through walls.
---@field public navmeshWorldLineWidth number Navmesh view drawn in the world: outline width in metres, 0 for the thinnest line.
---@field public navmeshFloorSurface integer Navmesh editor: navmesh area id drawn floors get, 0 to match what is round them.
---@field public navmeshNewExisting integer Navmesh editor: what drawn floors do where there is floor already: 0 fill gaps, 1 replace and fill, 2 replace only.
---@field public navmeshDroneHeight number Navmesh editor: metres a drawn Drones floor is above its first corner.
---@field public navmeshTestDrone boolean Navmesh editor: a walk test sends a drone instead of a person.
---@field public navmeshDroneRecord string Navmesh editor: TweakDB record of the drone a test sends.
---@field public navmeshKeepGap boolean Navmesh editor: drawn floors and stairs keep a person's width from their outline.
---@field public navmeshCutKeepGap boolean Navmesh editor: drawn cut-outs are pushed out by a person's width.
---@field public navmeshStairCollision boolean Navmesh editor: new stairs get a Collision Shape too.
---@field public navmeshNewLinkArea integer Navmesh editor: navmesh area id drawn links get.
---@field public navmeshNewTwoWay boolean Navmesh editor: drawn links run both ways.
---@field public navmeshScanReach number Navmesh editor: metres round the player a scan looks.
---@field public navmeshScanMinHeight number Navmesh editor: things on the navmesh lower than this are not suggested as blocked, metres.
---@field public savedLoadCounter integer Rank handed to the next loaded entry, so every load orders after all earlier ones.
local settingsData = {
    spawnPos = 1,
    spawnDist = 4,
    posSteps = 0.002,
    precisionMultiplier = 0.2,
    coarsePrecisionMultiplier = 5,
    rotSteps = 0.050,
    rotationShiftClickStep = 90,
    applyRotationWhenDropped = true,
    dropToFloorMode = 0,
    despawnOnReload = true,
    deleteConfirm = true,
    moveCloneToParent = 2,
    spawnUIOnlyNames = false,
    spawnUIHierarchyTree = false,
    posePreviewTree = false,
    posePreviewOrigins = { base = true, plDlc = true, modded = true },
    posePreviewLoop = true,
    colliderColor = 0,
    selectedType = "Entity",
    lastVariants = { Entity = "Template", Lighting = "Static Light", Mesh = "Mesh", Collision = "Collision Shape", ["Deco"] = "Particles", ["Meta"] = "Occluder", ["Area"] = "Outline Marker", ["AI"] = "AI Spot" },
    spawnUIFilter = "",
    savedUIFilter = "",
    windowStates = {},
    editorBottomSize = 200,
    gizmoOnHover = true,
    gizmoOnSelected = true,
    arrowScaleWithDistance = true,
    arrowSizeMultiplier = 1.0,
    gizmoRingMode = "combined",
    gizmoRingQuarters = true,
    gizmoRingSize = 1.05,
    rotationSnapStep = 15,
    outlineSelected = true,
    componentParentChain = true,
    componentKindsOpen = false,
    componentHelpersDefault = false,
    componentRadiusHelpersDefault = false,
    selectedVisualizersEnabled = true,
    outlineColor = 0,
    editorWidth = 0,
    mainWindowWidth = 0,
    mainWindowHeight = 0,
    resetSpawnPopupSearch = true,
    spawnAtCursor = true,
    defaultAISpotNPC = "Character.Judy",
    defaultAISpotAppearance = "default",
    defaultAISpotSpeed = 3,
    defaultLightColor = { 1, 0.99595707654953, 0.6502890586853 },
    defaultSplineCurveQuality = 12,
    staticMarkerShowName = false,
    staticMarkerNameMode = 1, -- Simplified NodeRef
    nodeRefPrefix = "mod",
    cacheExclusions = {},
    assetPreviewEnabled = {},
    prefabsAssetPreviewEnabled = true,
    prefabPreviewMaxAssets = 300,
    spawnNewVisualizerEnabledByModule = {},
    mainWindowName = "World Builder",
    draggingThreshold = 5,
    cameraMovementSpeed = 4,
    cameraRotateSpeed = 0.4,
    cameraZoomSpeed = 2.75,
    setLoadedGroupAsSpawnNew = false,
    groupLoadSpeedPreset = 1,
    exportTemplatesHeight = 160,
    skipLossyConversionWarning = false,
    skipTemplateDeleteConfirm = false,
    editorDockLeft = false,
    groupWireframeEnabled = false,
    wireframeColorStyle = 1,
    spawnedUIPerfEnabled = false,
    spawnedUIPerfShowPanel = false,
    colorPickerStyle = 2,
    rhtAddonReplacerMode = "clone",
    rhtAddonMeshTargetType = "Auto",
    previewTimelineDockBottom = false,
    previewTimelineDockHeight = 320,
    previewTimelineZoom = 90,
    previewTimelineSnapEnabled = true,
    previewTimelineSnapSec = 0.1,
    actionLabelDisplayMode = 2,
    stickyRowsEnabled = false,
    underscoreNames = false,
    speedUnit = 1,
    speedTimelineDockBottom = false,
    speedTimelineDockHeight = 300,
    speedTimelineZoom = 12, -- pixels per meter
    speedTimelineSnapEnabled = true,
    speedTimelineSnapMeters = 0.5,

    filterTags = {},
    favoritesFilter = "",
    favoritesTagsAND = false,
    favoritesGroupingState = {},

    assetFavoritesFilter = "",
    assetFavoritesFilterTags = {},
    assetFavoritesTagsAND = false,
    assetFavoritesGroupOpen = {},

    defaultColliderMaterial = 12,
    -- defaultGroupProject is intentionally omitted (nil) so "none" is the default.
    defaultStreamingPreset = 0, -- Interior
    defaultExportFormat = 0, -- JSON
    defaultArchivePath = "",
    defaultVariantOn = false, -- Hidden

    -- Saving & recovery
    autoSaveEnabled = false,
    autoSaveIntervalMinutes = 5,
    autoSaveShowToasts = true,
    sessionRestoreEnabled = true,
    -- Advanced (Debug section)
    autoSaveQuietSeconds = 2,
    persistenceBudgetMs = 4,
    autoSaveVerifyEvery = 4,
    autoSaveCacheEnabled = true,
    validateAssetTypes = true,

    -- Projects tab ordering
    savedSortMode = 1, -- Alphabetically
    savedLoadOrder = {},
    savedLoadCounter = 0,

    -- Resolved from the game language on first use, see previewControls.getBindings
    previewBindings = {},

    -- Navmesh tab
    navmeshShow = false,
    navmeshAgent = 0, -- People
    navmeshRadius = 30,
    navmeshHeight = 12,
    navmeshColorBy = 0, -- Area
    navmeshFill = true,
    navmeshInnerEdges = true,
    navmeshLabels = true,
    navmeshLinks = true,
    navmeshRefresh = 2,
    navmeshLineWidth = 1.5,
    navmeshFillOpacity = 0.09,
    navmeshInnerOpacity = 0.2,
    navmeshLabelScale = 1,
    navmeshDrawFlat = false,
    navmeshWorldLineWidth = 0.006,
    navmeshFloorSurface = 0, -- Match
    navmeshNewExisting = 1, -- Replace and fill
    navmeshDroneHeight = 3,
    navmeshTestDrone = false,
    navmeshDroneRecord = "Character.mq001_nomad_drone_bombus",
    navmeshKeepGap = false,
    navmeshCutKeepGap = true,
    navmeshStairCollision = true,
    navmeshNewLinkArea = 3, -- Join
    navmeshNewTwoWay = true,
    navmeshScanReach = 12,
    navmeshScanMinHeight = 0.45,
}

local settingsFNs = {}

function settingsFNs.load()
    config.tryCreateConfig("data/config.json", settingsData)

    local data = config.loadFile("data/config.json")
    if data.gizmoOnHover == nil and data.gizmoActive ~= nil then
        data.gizmoOnHover = data.gizmoActive
        data.gizmoActive = nil
        config.saveFile("data/config.json", data)
    end

    if data.cacheExlusions ~= nil then
        local hasNewValue = type(data.cacheExclusions) == "table" and next(data.cacheExclusions) ~= nil
        if not hasNewValue then
            data.cacheExclusions = data.cacheExlusions
        end

        data.cacheExlusions = nil
        config.saveFile("data/config.json", data)
    end

    data.tabSizes = nil
    settingsData.tabSizes = nil

    config.backwardComp("data/config.json", settingsData)

    data = config.loadFile("data/config.json")
    data.tabSizes = nil
    data.headerState = nil
    data.ignoreHiddenDuringExport = nil
    data.exportGroupsHeight = nil
    for k, v in pairs(data) do
        settingsData[k] = v
    end
    -- On only for the session it is turned on in.
    settingsData.navmeshShow = false
end

function settingsFNs.save()
    config.saveFile("data/config.json", settingsData)
end

-- Display units for speed, matching the `speedUnit` setting (1 = km/h, 2 = mph).
local speedUnitLabels = { "km/h", "mph" }
local speedUnitFactors = { 3.6, 2.2369363 } -- m/s -> unit

---Formats a speed (m/s) using the unit chosen in the appearance settings.
---@param speedMetersPerSecond number
---@return string
function settingsFNs.formatSpeed(speedMetersPerSecond)
    local unit = tonumber(settingsData.speedUnit) or 1
    if unit ~= 1 and unit ~= 2 then
        unit = 1
    end
    return string.format("%.0f %s", speedMetersPerSecond * speedUnitFactors[unit], speedUnitLabels[unit])
end

local settings = {
    load = settingsFNs.load,
    save = settingsFNs.save,
    formatSpeed = settingsFNs.formatSpeed,
    -- Real key on the proxy rather than on `settingsData`, so the labels are not written to disk.
    dropToFloorModes = { "Asset origin", "Bounding box bottom" }
}

settings = setmetatable(settings, {
    __index = settingsData,
    __newindex = settingsData
})

return settings
