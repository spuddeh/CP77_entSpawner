// Imports an entitySpawner json export
// @author keanuwheeze
// @version 1.0.8

//////////////// Modify this //////////////////

const inputFilePathInRawFolder = "new_project_exported.json"

///////////////////////////////////////////////

import * as Logger from 'Logger.wscript';

const version = "1.0.8"

const DEFAULT_NODE_FLAGS = "FLAG_AllowForceStreamIn, FLAG_Building"
const DEFAULT_STREAMING_PRIORITY = 50

const header = {
  "Header": {
    "WolvenKitVersion": "8.14.1",
    "WKitJsonVersion": "0.0.9",
	"GameVersion": 2500,
    "DataType": "CR2W",
  },
  "Data": {
    "Version": 195,
    "BuildVersion": 0,
    "RootChunk": {},
    "EmbeddedFiles": []
  }
}

// Helpers

const createNewFile = (type) => {
	let file = JSON.parse(JSON.stringify(header))
    file.Data.RootChunk = JSON.parse(wkit.CreateInstanceAsJSON(type))
	return file
}

const getNewSector = () => {
	let data = createNewFile("worldStreamingSector")
	data.Data.RootChunk.nodeData.Type = "WolvenKit.RED4.Archive.Buffer.worldNodeDataBuffer, WolvenKit.RED4, Version=10.0.0.0, Culture=neutral, PublicKeyToken=null"
	data.Data.RootChunk.nodeData.Data = []
	return data
}

const getNewDeviceFile = () => {
	let data = createNewFile("gameDeviceResource")
	data.Data.RootChunk.data = { "Data": { "$type": "gameDeviceResourceData", "unk1" : [], "version": 2 } }

	return data
}

const getNewPSFile = () => {
	let data = createNewFile("gamePersistentStateDataResource")
	data.Data.RootChunk.buffer = {
		"BufferId": "0",
		"Flags": 4063232,
        "Type": "WolvenKit.RED4.Archive.Buffer.RedPackage, WolvenKit.RED4, Version=8.13.0.0, Culture=neutral, PublicKeyToken=null",
        "Data": {
          "Version": 4,
          "Sections": 6,
          "CruidIndex": 0,
          "CruidDict": {},
          "Chunks": []
        }
	}

	return data
}

const getNewBlock = () => {
	return createNewFile("worldStreamingBlock")
}

const getNewWorldNodeData = () => {
	let data = {
		"$type": "worldCompiledNodeInstanceSetupInfo",
		"dataGroup": "Base",
		"externalInplaceResourceHash": {
			"DepotPath": { "$type": "ResourcePath", "$storage": "uint64", "$value": "0" },
			"Flags": "Default"
		},
		"globalNodeId": { "$type": "worldGlobalNodeID", "hash": "0" },
		"instanceIndex": 4294967295,
		"nodeFlags": "FLAG_AllowForceStreamIn, FLAG_Building",
		"nodeIdx": "0",
		"patchedNode": { "$type": "NodeRef", "$storage": "uint64", "$value": "0" },
		"preboostStreamingRefPoint": { "$type": "Vector3", "X": 0, "Y": 0, "Z": 0 },
		"proxyMeshId": { "$type": "worldGlobalNodeID", "hash": "0" },
		"scale": { "$type": "Vector3", "X": 0, "Y": 0, "Z": 0 },
		"secondaryRefPointDistance": 0,
		"secondaryRefPointPosition": { "$type": "Vector3", "X": 0, "Y": 0, "Z": 0 },
		"streamingDistance": 0,
		"streamingPriority": "1",
		"streamingRefPoint": { "$type": "Vector3", "X": 0, "Y": 0, "Z": 0 },
		"todvisMask": "0",
		"transform": {
			"$type": "Transform",
			"orientation": { "$type": "Quaternion", "i": 0, "j": 0, "k": 0, "r": 1 },
			"position": { "$type": "Vector4", "W": 0, "X": 0, "Y": 0, "Z": 0 }
		}
	}
    return JSON.parse(JSON.stringify(data))
}

const deepCopy = (origin, target) => {
    for (let key in origin) {
        if (typeof origin[key] === 'object' && origin[key] !== null) {
            if (!target[key]) {
                target[key] = Array.isArray(origin[key]) ? [] : {};
            }
            deepCopy(origin[key], target[key]);
        } else {
            target[key] = origin[key];
        }
    }
}

function fnv1a64NodeRef(value) {
	value = value.replace(/#/g, "");

    let hash = 0xcbf29ce484222325n;
    const prime = 0x100000001b3n;

    for (let i = 0; i < value.length; i++) {
        const code = value.charCodeAt(i);
        const byte = code <= 0x7f ? code : 0x3f;
        hash = BigInt.asUintN(64, (hash ^ BigInt(byte)) * prime);
    }

    return hash;
}

const insertNode = (sector, node) => {
	let nodeData = getNewWorldNodeData()
	let streamingRefPoint = node.streamingRefPoint || node.position

	nodeData.nodeIdx = sector.Data.RootChunk.nodes.length.toString()
	
	// Position
	nodeData.transform.position.X = node.position.x
	nodeData.transform.position.Y = node.position.y
	nodeData.transform.position.Z = node.position.z
	
	// Streaming values
	nodeData.secondaryRefPointDistance = node.secondaryRange
	nodeData.streamingDistance = node.primaryRange

	// Flags and priority
	nodeData.nodeFlags = node.nodeFlags ?? DEFAULT_NODE_FLAGS
	nodeData.streamingPriority = node.streamingPriority ?? DEFAULT_STREAMING_PRIORITY

	// Streaming reference points
	nodeData.secondaryRefPointPosition.X = streamingRefPoint.x
	nodeData.secondaryRefPointPosition.Y = streamingRefPoint.y
	nodeData.secondaryRefPointPosition.Z = streamingRefPoint.z

	nodeData.streamingRefPoint.X = streamingRefPoint.x
	nodeData.streamingRefPoint.Y = streamingRefPoint.y
	nodeData.streamingRefPoint.Z = streamingRefPoint.z

	nodeData.preboostStreamingRefPoint.X = node.position.x
	nodeData.preboostStreamingRefPoint.Y = node.position.y
	nodeData.preboostStreamingRefPoint.Z = node.position.z

	// Scale
	nodeData.scale.X = node.scale.x
	nodeData.scale.Y = node.scale.y
	nodeData.scale.Z = node.scale.z
	
	// Rotation
	nodeData.transform.orientation.i = node.rotation.i
	nodeData.transform.orientation.j = node.rotation.j
	nodeData.transform.orientation.k = node.rotation.k
	nodeData.transform.orientation.r = node.rotation.r
	
	// NodeRef/global node ID
	if (node.nodeRef !== undefined && node.nodeRef !== "") {
		nodeData.globalNodeId.hash = fnv1a64NodeRef(node.nodeRef).toString()
		sector.Data.RootChunk.nodeRefs.push({
			"$type": "NodeRef",
			"$storage": "string",
			"$value": node.nodeRef
		})
	} else {
		nodeData.globalNodeId.hash = wkit.HashString(JSON.stringify(nodeData), "fnv1a64").toString()
	}

	sector.Data.RootChunk.nodeData.Data.push(nodeData)
	
	let worldNode = JSON.parse(wkit.CreateInstanceAsJSON(node.type))

	// WolvenKit 10 templates pre-create some handles (filterData, Settings) with HandleId "0", which
	// resolves to the sector's first node instead of a new object
	for (const value of Object.values(worldNode)) {
		if (value !== null && typeof value === "object" && "HandleId" in value) {
			delete value.HandleId
		}
	}

	sortInstanceData(node.data)
	deepCopy(node.data, worldNode)

	// Debug name for wkit
	worldNode.debugName.$value = node.name || ""

	sector.Data.RootChunk.nodes.push({HandleId : sector.Data.RootChunk.nodes.length.toString() , Data : worldNode})
}

const createSectorFromData = (data) => {
	let sector = getNewSector()
	sector.Data.RootChunk.category = data.category
	sector.Data.RootChunk.level = data.level
	sector.Data.RootChunk.variantIndices = [0]
	sector.Data.RootChunk.version = 68
	sector.Data.RootChunk.cookingPlatform = "PLATFORM_PC"

	if (data.variantIndices !== undefined) {
		sector.Data.RootChunk.variantIndices = data.variantIndices
	}

	return sector
}

const addSectorToBlock = (block, info, root) => {
	let descriptor = JSON.parse(wkit.CreateInstanceAsJSON("worldStreamingSectorDescriptor"))
	descriptor.category = info.category
	descriptor.level = info.level

	descriptor.numNodeRanges = 1 + (info.variants !== undefined ? info.variants.length : 0)
	
	descriptor.streamingBox.Max.X = info.max.x
	descriptor.streamingBox.Max.Y = info.max.y
	descriptor.streamingBox.Max.Z = info.max.z
	
	descriptor.streamingBox.Min.X = info.min.x
	descriptor.streamingBox.Min.Y = info.min.y
	descriptor.streamingBox.Min.Z = info.min.z
	
	descriptor.data.DepotPath.$storage = "string"
	descriptor.data.DepotPath.$value = `${root}/sectors/${info.name}.streamingsector`

	if (info.prefabRef !== undefined && info.prefabRef !== "") {
		descriptor.questPrefabNodeRef.$storage = "string"
		descriptor.questPrefabNodeRef.$value = info.prefabRef
	}

	if (info.variants !== undefined) {
		info.variants.forEach((variant) => {
			let variantData = JSON.parse(wkit.CreateInstanceAsJSON("worldStreamingSectorVariant"))

			variantData.enabledByDefault = variant.defaultOn
			variantData.name.$value = variant.name
			variantData.nodeRef.$storage = "string"
			variantData.nodeRef.$value = variant.ref
			variantData.rangeIndex = variant.index
			variantData.variantId = Math.abs(~~wkit.HashString(variant.ref + variant.name, "fnv1a32"))

			descriptor.variants.push(variantData)
		})
	}

	block.Data.RootChunk.descriptors.push(descriptor)
}

const sortInstanceData = (data) => {
	if (data["instanceData"]) {
		const instanceDataSorted = []

		for (const dataEntry of data["instanceData"]["Data"]["buffer"]["Data"]["Chunks"]) {
			if (dataEntry["id"] == undefined) {
				instanceDataSorted.push(dataEntry)
			}
		}

		for (const dictKey in data["instanceData"]["Data"]["buffer"]["Data"]["CruidDict"]) {
			for (const dataEntry of data["instanceData"]["Data"]["buffer"]["Data"]["Chunks"]) {
				if (dataEntry["id"] === data["instanceData"]["Data"]["buffer"]["Data"]["CruidDict"][dictKey]) {
					instanceDataSorted.push(dataEntry)
				}
			}
		}

		data["instanceData"]["Data"]["buffer"]["Data"]["Chunks"] = instanceDataSorted
	}
}

// Navmesh

const NAVMESH_CELL_SIZE = 32.4
// A tile resource covers 5 by 5 cells, and its node sits at the middle of them
const NAVMESH_CELLS_PER_RESOURCE = 5
const NAVMESH_STREAMING_DISTANCE = 274.923126
// Height and half height every navigation node of the game uses, whatever its tiles hold
const NAVMESH_NODE_HEIGHT = -345.100006
const NAVMESH_NODE_HALF_HEIGHT = 475.899994
const NAVMESH_NODE_FLAGS = "FLAG_AllowForceStreamIn, FLAG_2DCheck, FLAG_Culling_IsCullable, FLAG_Culling_IsForceCulledAlways"
const NAVMESH_AGENT_SIZES = ["Human", "Vehicle"]
const NAVMESH_TILE_MAGIC = 0x444E4156
const NAVMESH_TILE_VERSION = 8
const NAVMESH_BUFFER_FLAGS = 7471104

const decodeBase64 = (text) => {
	const alphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
	const clean = text.replace(/[^A-Za-z0-9+/]/g, "")
	const bytes = new Uint8Array(Math.floor(clean.length * 3 / 4))
	let bits = 0
	let bitCount = 0
	let length = 0

	for (let i = 0; i < clean.length; i++) {
		bits = (bits << 6) | alphabet.indexOf(clean[i])
		bitCount += 6
		if (bitCount >= 8) {
			bitCount -= 8
			bytes[length++] = (bits >> bitCount) & 0xFF
		}
	}

	return bytes.subarray(0, length)
}

// Reads the cell and the off-mesh connections of a navmesh tile from its own bytes, so the
// sector's copy of them cannot disagree with the tile
const readNavmeshTile = (base64) => {
	const bytes = decodeBase64(base64)
	const view = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength)

	if (bytes.length < 100 || view.getInt32(0, true) !== NAVMESH_TILE_MAGIC || view.getInt32(4, true) !== NAVMESH_TILE_VERSION) {
		throw new Error("A navmesh tile in the export is not a version 8 tile.")
	}

	const count = (offset) => view.getInt32(offset, true)
	const polysAt = 100 + count(28) * 12
	const connectionsAt = polysAt + count(24) * 20 + count(32) * 16 + count(36) * 12 + count(40) * 12 + count(44) * 4 + count(48) * 16
	const connections = []

	for (let i = 0; i < count(52); i++) {
		const at = connectionsAt + i * 40
		const polyAt = polysAt + view.getUint16(at + 28, true) * 20
		const verts = []
		for (let v = 0; v < 6; v++) {
			verts.push(view.getFloat32(at + v * 4, true))
		}

		connections.push({
			verts: verts,
			radius: view.getFloat32(at + 24, true),
			twoWay: (view.getUint8(at + 30) & 1) === 1,
			id: view.getBigUint64(at + 32, true).toString(),
			flags: view.getUint16(polyAt + 16, true),
			area: view.getUint8(polyAt + 19) & 0x3F
		})
	}

	return { x: count(8), y: count(12), connections: connections }
}

// Builds the navigation sector of an export: one node and one embedded tile resource per
// 5 by 5 cells and agent size, as the game's own navigation sectors are laid out
const addNavmeshSector = (block, navmesh, root, name) => {
	const sectorName = `${name}_navigation`
	let sector = createSectorFromData({ category: "Navigation", level: 3 })
	// A new sector instance leaves these unset, and a navigation sector needs both
	sector.Data.RootChunk.localInplaceResource = []
	sector.Data.RootChunk.persistentNodes = []
	let resources = new Map()

	navmesh.tiles.forEach((tile) => {
		const info = readNavmeshTile(tile.bytes)
		const agent = tile.agent ?? 0
		const resourceX = Math.floor(info.x / NAVMESH_CELLS_PER_RESOURCE)
		const resourceY = Math.floor(info.y / NAVMESH_CELLS_PER_RESOURCE)
		const key = `${resourceX}_${resourceY}_${agent}`

		if (!resources.has(key)) {
			resources.set(key, { x: resourceX, y: resourceY, agent: agent, key: key, tiles: [] })
		}
		resources.get(key).tiles.push({ bytes: tile.bytes, info: info })
	})

	const span = NAVMESH_CELL_SIZE * NAVMESH_CELLS_PER_RESOURCE
	let min = { x: Infinity, y: Infinity, z: NAVMESH_NODE_HEIGHT - NAVMESH_STREAMING_DISTANCE }
	let max = { x: -Infinity, y: -Infinity, z: NAVMESH_NODE_HEIGHT + NAVMESH_STREAMING_DISTANCE }
	let bufferId = 1
	// Node handles come first, one per resource; connection user data handles follow them
	let handleId = resources.size

	resources.forEach((entry) => {
		const path = `${root}/navigation/navigation_${entry.key}.navmesh`
		const depotPath = { "$type": "ResourcePath", "$storage": "string", "$value": path }
		const center = { x: (entry.x + 0.5) * span, y: (entry.y + 0.5) * span, z: NAVMESH_NODE_HEIGHT }

		let resource = JSON.parse(wkit.CreateInstanceAsJSON("worldNavigationTileResource"))
		resource.agentSize = NAVMESH_AGENT_SIZES[entry.agent]
		resource.cookingPlatform = "PLATFORM_PC"
		resource.localBoundingBox.Min.X = -span / 2
		resource.localBoundingBox.Min.Y = -span / 2
		resource.localBoundingBox.Min.Z = -NAVMESH_NODE_HALF_HEIGHT
		resource.localBoundingBox.Max.X = span / 2
		resource.localBoundingBox.Max.Y = span / 2
		resource.localBoundingBox.Max.Z = NAVMESH_NODE_HALF_HEIGHT
		resource.tileBuffers = []
		resource.tilesData = []

		entry.tiles.forEach((tile, index) => {
			resource.tileBuffers.push({ "BufferId": (bufferId++).toString(), "Flags": NAVMESH_BUFFER_FLAGS, "Bytes": tile.bytes })

			let tileData = JSON.parse(wkit.CreateInstanceAsJSON("worldNavigationTileData"))
			tileData.agentSize = NAVMESH_AGENT_SIZES[entry.agent]
			tileData.bufferIndex = index
			tileData.tileIndex = index
			tileData.tileX = tile.info.x
			tileData.tileY = tile.info.y
			// The game fills this in when it loads the tile
			tileData.tileRef = "18446744073709551615"
			tileData.activeVariantIDs = []
			tileData.allVariantIDs = []

			let links = JSON.parse(wkit.CreateInstanceAsJSON("worldOffMeshConnectionsData"))
			for (const key of ["areas", "directions", "flags", "globalNodeIDs", "ids", "radii", "tagIntervals", "tagsX", "userData", "verts"]) {
				links[key] = []
			}

			tile.info.connections.forEach((connection) => {
				links.areas.push(connection.area)
				links.directions.push(connection.twoWay ? 1 : 0)
				links.flags.push(connection.flags)
				links.globalNodeIDs.push({ "$type": "worldGlobalNodeID", "hash": connection.id })
				links.ids.push(connection.id)
				links.radii.push(connection.radius)
				// Start and count of the connection's tags in tagsX: none
				links.tagIntervals.push(0, 0)
				links.userData.push({ "HandleId": (handleId++).toString(), "Data": { "$type": "worldOffMeshUserData" } })
				links.verts.push(...connection.verts)
			})

			tileData.offMeshConnections = links
			resource.tilesData.push(tileData)
		})

		sector.Data.EmbeddedFiles.push({ "FileName": depotPath, "Content": resource })
		sector.Data.RootChunk.localInplaceResource.push({ "DepotPath": depotPath, "Flags": "Embedded" })

		let nodeData = getNewWorldNodeData()
		nodeData.nodeIdx = sector.Data.RootChunk.nodes.length.toString()
		nodeData.nodeFlags = NAVMESH_NODE_FLAGS
		nodeData.streamingDistance = NAVMESH_STREAMING_DISTANCE
		nodeData.streamingPriority = "1"
		nodeData.secondaryRefPointDistance = 3.40282347e+38
		nodeData.scale = { "$type": "Vector3", "X": 1, "Y": 1, "Z": 1 }
		for (const point of [nodeData.transform.position, nodeData.streamingRefPoint, nodeData.preboostStreamingRefPoint]) {
			point.X = center.x
			point.Y = center.y
			point.Z = center.z
		}
		sector.Data.RootChunk.nodeData.Data.push(nodeData)
		sector.Data.RootChunk.persistentNodes.push(JSON.parse(JSON.stringify(nodeData)))

		let node = JSON.parse(wkit.CreateInstanceAsJSON("worldNavigationNode"))
		node.debugName.$value = `navNode_${name}_${entry.key}`
		node.navigationTileResource = { "DepotPath": depotPath, "Flags": "Embedded" }
		sector.Data.RootChunk.nodes.push({ HandleId: sector.Data.RootChunk.nodes.length.toString(), Data: node })

		min.x = Math.min(min.x, center.x - NAVMESH_STREAMING_DISTANCE)
		min.y = Math.min(min.y, center.y - NAVMESH_STREAMING_DISTANCE)
		max.x = Math.max(max.x, center.x + NAVMESH_STREAMING_DISTANCE)
		max.y = Math.max(max.y, center.y + NAVMESH_STREAMING_DISTANCE)
	})

	addSectorToBlock(block, { category: "Navigation", level: 3, name: sectorName, min: min, max: max }, root)
	wkit.SaveToProject(`${root}/sectors/${sectorName}.streamingsector`, wkit.JsonToCR2W(JSON.stringify(sector)))
}

const NAVMESH_GAME_SECTOR_FOLDER = "base\\worlds\\03_night_city\\_compiled\\default\\"

// Writes the game's own navmesh resources that the export changed. Each one becomes a sector of
// the mod holding the game's resource with the edited tiles put in, and the game's node for that
// resource is listed for deletion, so the copy loads in its place. Returns the entries for the
// .xl file's streaming.sectors
const NAVMESH_FIXED_POINT = 131072

// The user data of a link that plays an animation, as the game stores it beside the tile: the
// smart object by path, where its animation runs in the node's own space, and the node's place
// and facing. takeHandle hands out handle ids the file does not use yet
const navmeshSmartObjectUserData = (data, takeHandle) => {
	const fixed = (value) => ({ "$type": "FixedPoint", "Bits": Math.round(value * NAVMESH_FIXED_POINT) })
	const point = (x, y, z) => ({ "$type": "Vector3", "X": x, "Y": y, "Z": z })
	const depot = (path) => ({ "DepotPath": { "$type": "ResourcePath", "$storage": "string", "$value": path }, "Flags": "Default" })
	const halfYaw = data.node.yaw * Math.PI / 360
	const t = data.trajectory

	return {
		"HandleId": takeHandle(),
		"Data": {
			"$type": "worldOffMeshSmartObjectUserData",
			"localSpaceTrajectoryEndPoint": point(t[3], t[4], t[5]),
			"localSpaceTrajectoryStartPoint": point(t[0], t[1], t[2]),
			"nodeTransform": {
				"$type": "WorldTransform",
				"Orientation": { "$type": "Quaternion", "i": 0, "j": 0, "k": Math.sin(halfYaw), "r": Math.cos(halfYaw) },
				"Position": { "$type": "WorldPosition", "x": fixed(data.node.x), "y": fixed(data.node.y), "z": fixed(data.node.z) }
			},
			"smartObjectDefinition": {
				"HandleId": takeHandle(),
				"Data": {
					"$type": "gameSmartObjectDefinition",
					"actions": [{ "$type": "CName", "$storage": "string", "$value": "CoverGetOut" }],
					"enabled": 1,
					"motionActionDatabase": depot("base\\animations\\anim_motion_database\\action_animation.actionanimdb"),
					"overrideGeneratedParameters": 0,
					"resource": depot(`base\\gameplay\\smart_objects\\${data.smartObject}.smartobject`)
				}
			},
			"type": data.linkType ?? "Custom"
		}
	}
}

// What each handle in a file stands for, by its id
const collectHandles = (value, found = new Map()) => {
	if (value === null || typeof value !== "object") return found
	if (value.HandleId !== undefined && value.Data !== undefined) found.set(value.HandleId.toString(), value.Data)
	Object.values(value).forEach((child) => collectHandles(child, found))
	return found
}

// The first use of a handle in a file holds its data and the others point to it. Where the one that held
// the data was taken out, the first that is left gets it
const restoreHandles = (value, known, seen = new Set()) => {
	if (value === null || typeof value !== "object") return
	if (value.HandleRefId !== undefined && !seen.has(value.HandleRefId.toString()) && known.has(value.HandleRefId.toString())) {
		const id = value.HandleRefId.toString()
		delete value.HandleRefId
		value.HandleId = id
		value.Data = JSON.parse(JSON.stringify(known.get(id)))
	} else if (value.HandleId !== undefined && value.Data !== undefined && seen.has(value.HandleId.toString())) {
		const id = value.HandleId.toString()
		delete value.HandleId
		delete value.Data
		value.HandleRefId = id
	}
	if (value.HandleId !== undefined) seen.add(value.HandleId.toString())
	Object.values(value).forEach((child) => restoreHandles(child, known, seen))
}

const addGameNavmesh = (block, gameTiles, root, name, linkData = {}) => {
	let resources = new Map()
	gameTiles.forEach((tile) => {
		if (!resources.has(tile.resource)) {
			resources.set(tile.resource, { key: tile.resource, sector: tile.sector, row: tile.row, expectedNodes: tile.expectedNodes, tiles: [] })
		}
		resources.get(tile.resource).tiles.push(tile)
	})

	let deletions = new Map()

	resources.forEach((entry) => {
		const gamePath = `${NAVMESH_GAME_SECTOR_FOLDER}${entry.sector}.streamingsector`
		const file = wkit.GetFileFromArchive(gamePath, OpenAs.GameFile)
		if (file == null) {
			Logger.Error(`Navmesh: the game's sector ${gamePath} was not found, so its changes were left out.`)
			return
		}

		let sector = JSON.parse(wkit.GameFileToJson(file))
		let root_ = sector.Data.RootChunk
		if (root_.nodeData.Data.length !== entry.expectedNodes) {
			Logger.Error(`Navmesh: ${gamePath} has ${root_.nodeData.Data.length} nodes, the export expected ${entry.expectedNodes}. Its changes were left out.`)
			return
		}

		// Keep the one node, its row and its resource
		let row = root_.nodeData.Data[entry.row]
		let node = root_.nodes[parseInt(row.nodeIdx)]
		const gameResource = node.Data.navigationTileResource.DepotPath.$value
		let embedded = sector.Data.EmbeddedFiles.find((e) => e.FileName.$value === gameResource)
		if (embedded === undefined) {
			Logger.Error(`Navmesh: ${gamePath} does not hold ${gameResource}. Its changes were left out.`)
			return
		}

		const path = `${root}/navigation/navigation_${entry.key}.navmesh`
		const depotPath = { "$type": "ResourcePath", "$storage": "string", "$value": path }
		node.Data.navigationTileResource.DepotPath = depotPath
		node.Data.debugName.$value = `navNode_${name}_${entry.key}`
		node.Data.sourcePrefabHash = "0"
		row.nodeIdx = "0"
		row.patchedNode.$value = "0"
		root_.nodes = [node]
		root_.nodeData.Data = [row]
		root_.persistentNodes = [JSON.parse(JSON.stringify(row))]
		root_.localInplaceResource = [{ "DepotPath": depotPath, "Flags": "Embedded" }]
		embedded.FileName = depotPath
		sector.Data.EmbeddedFiles = [embedded]

		let content = embedded.Content
		const handles = collectHandles(sector)
		// Handles of the user data added below must not repeat one the file already has
		let handleId = 0
		JSON.stringify(sector).replace(/"HandleId":"(\d+)"/g, (_, id) => { handleId = Math.max(handleId, parseInt(id) + 1) })

		entry.tiles.forEach((tile) => {
			const info = readNavmeshTile(tile.bytes)
			// The game's own record of the tile: a cell with variants has several, the plain one is taken
			const datas = content.tilesData.map((handle) => handle.Data ?? handle).filter((d) => d.tileX === info.x && d.tileY === info.y)
			const tileData = datas.find((d) => d.allVariantIDs.length === 0) ?? datas[0]
			if (tileData === undefined) {
				Logger.Error(`Navmesh: ${gameResource} has no tile at cell ${info.x}, ${info.y}. That change was left out.`)
				return
			}
			if (datas.length > 1) {
				Logger.Warning(`Navmesh: cell ${info.x}, ${info.y} has variants in the game. Only its plain tile was changed.`)
			}

			content.tileBuffers[tileData.bufferIndex].Bytes = tile.bytes

			// The table beside the tile lists its connections too: drop the ones the tile lost, add the new ones
			let links = tileData.offMeshConnections
			const kept = new Set(info.connections.map((c) => c.id))
			const tagOf = (i) => links.tagsX.slice(links.tagIntervals[i * 2], links.tagIntervals[i * 2] + links.tagIntervals[i * 2 + 1])
			let next = { areas: [], directions: [], flags: [], globalNodeIDs: [], ids: [], radii: [], tagIntervals: [], tagsX: [], userData: [], verts: [] }
			let known = new Set()

			links.ids.forEach((id, i) => {
				// An id the tile never held is one of the table's extra rows, and stays
				const inTile = kept.has(id.toString())
				if (!inTile && tile.removedIds !== undefined && tile.removedIds.includes(id.toString())) return
				known.add(id.toString())
				const tags = tagOf(i)
				next.areas.push(links.areas[i])
				next.directions.push(links.directions[i])
				next.flags.push(links.flags[i])
				next.globalNodeIDs.push(links.globalNodeIDs[i])
				next.ids.push(id)
				next.radii.push(links.radii[i])
				next.tagIntervals.push(next.tagsX.length, tags.length)
				next.tagsX.push(...tags)
				next.userData.push(links.userData[i])
				next.verts.push(...links.verts.slice(i * 6, i * 6 + 6))
			})

			info.connections.forEach((connection) => {
				if (known.has(connection.id)) return
				next.areas.push(connection.area)
				next.directions.push(connection.twoWay ? 1 : 0)
				next.flags.push(connection.flags)
				next.globalNodeIDs.push({ "$type": "worldGlobalNodeID", "hash": connection.id })
				next.ids.push(connection.id)
				next.radii.push(connection.radius)
				// What the tool knows about the link beyond its bytes: its tags and the animation it plays
				const data = linkData[connection.id]
				const tags = data !== undefined && data.tags !== undefined ? data.tags : []
				next.tagIntervals.push(next.tagsX.length, tags.length)
				tags.forEach((tag) => next.tagsX.push({ "$type": "CName", "$storage": "string", "$value": tag }))
				if (data !== undefined && data.smartObject !== undefined && data.trajectory !== undefined && data.node !== undefined) {
					next.userData.push(navmeshSmartObjectUserData(data, () => (handleId++).toString()))
				} else {
					next.userData.push({ "HandleId": (handleId++).toString(), "Data": { "$type": "worldOffMeshUserData" } })
				}
				next.verts.push(...connection.verts)
			})

			for (const key of Object.keys(next)) {
				links[key] = next[key]
			}
		})

		restoreHandles(sector, handles)

		const sectorName = `${name}_navigation_${entry.key}`
		const position = row.transform.position
		addSectorToBlock(block, {
			category: "Navigation", level: 3, name: sectorName,
			min: { x: position.X - NAVMESH_STREAMING_DISTANCE, y: position.Y - NAVMESH_STREAMING_DISTANCE, z: position.Z - NAVMESH_STREAMING_DISTANCE },
			max: { x: position.X + NAVMESH_STREAMING_DISTANCE, y: position.Y + NAVMESH_STREAMING_DISTANCE, z: position.Z + NAVMESH_STREAMING_DISTANCE }
		}, root)
		wkit.SaveToProject(`${root}/sectors/${sectorName}.streamingsector`, wkit.JsonToCR2W(JSON.stringify(sector)))

		if (!deletions.has(gamePath)) {
			deletions.set(gamePath, { path: gamePath, expectedNodes: entry.expectedNodes, nodeDeletions: [] })
		}
		deletions.get(gamePath).nodeDeletions.push({ index: entry.row, type: "worldNavigationNode" })
	})

	return Array.from(deletions.values())
}

//TODO: Put these in a list
// BufferID - Flags - Type - Data

const reorderJSONByType = (data) => {
    if (Array.isArray(data)) {
        return data.map(reorderJSONByType)
    } else if (data !== null && typeof data === "object") {
        const reordered = {};
        const keys = Object.keys(data);

        if (keys.includes("$type")) {
            reordered["$type"] = data["$type"];
        }
		if (keys.includes("ShapeType")) {
            reordered["ShapeType"] = data["ShapeType"];
        }
        if (keys.includes("BufferId")) {
            reordered["BufferId"] = data["BufferId"];
        }
        if (keys.includes("Flags")) {
            reordered["Flags"] = data["Flags"];
        }
        if (keys.includes("Type")) {
            reordered["Type"] = data["Type"];
        }

        for (let key of keys) {
            if (key !== "$type" && key !== "ShapeType" && key !== "Type" && key !== "BufferId" && key !== "Flags") {
                reordered[key] = reorderJSONByType(data[key]);
            }
        }

        return reordered;
    } else {
        return data;
    }
}

// Main import logic
export function RunEntitySpawnerImport(filePath = inputFilePathInRawFolder, calledFromExternal = false) {
	if (!filePath) {
		Logger.Error("No file path provided!")
		return;
	}

	if (!calledFromExternal && (!filePath || !wkit.FileExistsInRaw(filePath))) {
		return;
	}

	if (!wkit.FileExistsInRaw(filePath)) {
		Logger.Error(`File ${filePath} does not exist! Make sure the file sits either in the root of the raw folder, or adjust the inputFilePathInRawFolder variable accordingly.`)
		return;
	}
	
	Logger.Success(`Starting to import ${filePath}`);
	let data = JSON.parse(wkit.LoadRawJsonFromProject(filePath, "json"))

	data = reorderJSONByType(data)

	if (data == null) {
		Logger.Error(`File ${filePath} does not exist / wrong format!`)
	} else {
		if (data.version && data.version > version) {
			Logger.Error(`File ${filePath} requires import script version ${data.version} or higher, but script version is ${version}.`)
			return
		}

		// The folder everything is written to, inside the project's archive folder
		const root = data.archivePath || data.name
		let block = getNewBlock()

		data.sectors.forEach((entry) => {
			addSectorToBlock(block, entry, root)
			let sector = createSectorFromData(entry)

			entry.nodes.forEach((node) => {
				insertNode(sector, node)
			})

			wkit.SaveToProject(`${root}/sectors/${entry.name}.streamingsector`, wkit.JsonToCR2W(JSON.stringify(sector)))
		})

		if (data.navmesh !== undefined && data.navmesh.tiles !== undefined && data.navmesh.tiles.length > 0) {
			addNavmeshSector(block, data.navmesh, root, data.name)
		}

		let navmeshDeletions = []
		if (data.navmesh !== undefined && data.navmesh.gameTiles !== undefined && data.navmesh.gameTiles.length > 0) {
			navmeshDeletions = addGameNavmesh(block, data.navmesh.gameTiles, root, data.name, data.navmesh.linkData ?? {})
		}

		let hasDevices = data.devices !== undefined && Object.keys(data.devices).length > 0
		let hasPS = data.psEntries !== undefined && Object.keys(data.psEntries).length > 0

		if (hasDevices) {
			let devices = getNewDeviceFile()

			for (const [hash, device] of Object.entries(data.devices)) {
				devices.Data.RootChunk.data.Data.unk1.push({
					"$type": "gameDeviceResourceData_Cls1",
					"children": device.children,
					"className": {
						"$type": "CName",
						"$storage": "string",
						"$value": device.className
					},
					"hash": device.hash,
					"nodePosition": {
						"$type": "Vector3",
						"X": device.nodePosition.x,
						"Y": device.nodePosition.y,
						"Z": device.nodePosition.z
					},
					"parents": device.parents
				})
			}
			wkit.SaveToProject(`${root}/custom_devices.devices`, wkit.JsonToCR2W(JSON.stringify(devices)))
		}

		if (hasPS) {
			let ps = getNewPSFile()
			let index = 0
			for (const [_, entry] of Object.entries(data.psEntries)) {
				ps.Data.RootChunk.buffer.Data.Chunks.push(entry.instanceData)
				ps.Data.RootChunk.buffer.Data.CruidDict[index.toString()] = entry.PSID
				index++
			}
			wkit.SaveToProject(`${root}/custom_devices.psrep`, wkit.JsonToCR2W(JSON.stringify(ps)))
		}

		let xl = {
			streaming: {
				blocks: [
					`${root}/all.streamingblock`
				]
			}
		}

		if (navmeshDeletions.length > 0) {
			xl.streaming.sectors = navmeshDeletions
		}

		if (hasDevices || hasPS) {
			xl.resource = {
				patch : {}
			}
		}
		if (hasDevices) {
			xl.resource.patch[`${root}/custom_devices.devices`] = [
				"base\\worlds\\03_night_city\\_compiled\\default\\03_night_city.devices"
			]
		}
		if (hasPS) {
			xl.resource.patch[`${root}/custom_devices.psrep`] = [
				"base\\worlds\\03_night_city\\_compiled\\default\\03_night_city.psrep"
			]
		}

		let xlBlob = JSON.stringify(xl)

		if (data.xlFormat == 1) {
			xlBlob = wkit.JsonToYaml(xlBlob)
		}

		wkit.SaveToResources(`${data.name}.xl`, xlBlob)
		wkit.SaveToProject(`${root}/all.streamingblock`, wkit.JsonToCR2W(JSON.stringify(block)))

		Logger.Success("Import finished.")
	}
}

RunEntitySpawnerImport();
