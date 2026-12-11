// The engine's registers of off-mesh links.
#include "Links.hpp"

#include "Engine.hpp"
#include "tile/Tile.hpp"

#include <RED4ext/RED4ext.hpp>
#include <RED4ext/Scripting/Natives/Generated/anim/ActionAnimDatabase.hpp>
#include <RED4ext/Scripting/Natives/Generated/game/SmartObjectDefinition.hpp>
#include <RED4ext/Scripting/Natives/Generated/game/SmartObjectResource.hpp>
#include <RED4ext/Scripting/Natives/Generated/world/OffMeshConnectionsData.hpp>
#include <RED4ext/Scripting/Natives/Generated/world/OffMeshSmartObjectUserData.hpp>
#include <RED4ext/Scripting/Natives/Generated/world/OffMeshUserData.hpp>

#include <intrin.h>

#include <cmath>
#include <map>
#include <mutex>
#include <tuple>
#include <unordered_map>
#include <utility>

namespace Links {

namespace {

// world::RuntimeSystemNavigation, beside what Engine.hpp lists:
//   +0x190 lock over the three maps below
//   +0x198 HashMap: link id -> { polygon ref, global node id, Handle<worldOffMeshUserData> }
//   +0x1C8 HashMap: polygon ref -> link id
//   +0x1F8 HashMap: polygon ref -> the link's tags
//   +0x228, +0x280 where links with one particular tag are also filed
//   +0x3B8 lock over the array below
//   +0x3C0 DynArray of 16-byte weak handles, one per loaded navmesh resource: the object, then its
//          counts, which start with the strong one (int32). An object starts with a handle to
//          its worldNavigationTileResource, whose tilesData array is at +0x60 (size at +0x6C).
// worldNavigationTileData (0xE0 bytes): +0x00 its worldOffMeshConnectionsData, +0xB4 agent size,
//   +0xB8 the live tile's ref.
// A HashMap: +0x00 buckets (node indices), +0x08 count, +0x0C bucket count, +0x10 nodes,
//   +0x1C bytes a node. A node: next index, FNV-1a 32 of the key's bytes, the key, the value.
constexpr size_t kLinksLock = 0x190, kById = 0x198, kRefToId = 0x1C8, kTags = 0x1F8, kTagged = 0x228, kTaggedGrid = 0x280;
constexpr size_t kResourcesLock = 0x3B8, kResources = 0x3C0;
constexpr size_t kResourceTiles = 0x60, kResourceTileCount = 0x6C, kTileDataSize = 0xE0, kTileDataAgent = 0xB4, kTileDataRef = 0xB8;

// The engine's own routine: files a loaded tile's off-mesh links from the tile's table.
constexpr uint32_t kRegister = 2582484492;
// Erase by key from the three maps. Each returns an iterator through its second argument, and an
// absent key is not an error.
constexpr uint32_t kEraseRefToId = 323630741;
constexpr uint32_t kEraseTags = 3996206111;
constexpr uint32_t kEraseById = 1172917951;

using Table = RED4ext::world::OffMeshConnectionsData;
using Register_t = void (*)(int32_t aX, int32_t aY, int32_t aLayer, const Table *aTable, void *aNavmesh, void *aById, void *aTags,
                            void *aRefToId, RED4ext::DynArray<uint64_t> *aIds, void *aTagged, void *aTaggedGrid);
using Erase_t = void *(*)(void *aMap, void *aIterator, const uint64_t *aKey);

Register_t s_register = nullptr;
Erase_t s_eraseRefToId = nullptr, s_eraseTags = nullptr, s_eraseById = nullptr;

struct Row {
  std::vector<RED4ext::CName> tags;
  uint64_t nodeId = 0;
  RED4ext::Handle<RED4ext::world::OffMeshUserData> userData;
};

std::mutex s_mutex;
std::unordered_map<uint64_t, Row> s_tool;                                             // the tool's links, by id
std::map<std::tuple<int32_t, int32_t, int32_t>, std::unordered_map<uint64_t, Row>> s_game; // the game's, by tile
int s_lastLinks = 0, s_lastWithData = 0;

template <typename T> T At(const char *aBase, size_t aOffset) { return *reinterpret_cast<const T *>(aBase + aOffset); }

// The value of a link id's entry in the id map, or null. The links lock is held.
const char *FindById(const char *aSystem, uint64_t aId) {
  const char *map = aSystem + kById;
  const uint32_t buckets = At<uint32_t>(map, 0x0C);
  if (At<uint32_t>(map, 0x08) == 0 || buckets == 0) {
    return nullptr;
  }
  uint32_t hash = 0x811C9DC5U;
  for (int i = 0; i < 8; ++i) {
    hash = (static_cast<uint8_t>(aId >> (8 * i)) ^ hash) * 0x01000193U;
  }
  uint32_t index = At<const uint32_t *>(map, 0x00)[hash % buckets];
  while (index != 0xFFFFFFFFU) {
    const char *node = At<const char *>(map, 0x10) + static_cast<size_t>(index) * At<uint32_t>(map, 0x1C);
    if (At<uint32_t>(node, 0x04) == hash && At<uint64_t>(node, 0x08) == aId) {
      return node + 0x10;
    }
    index = At<uint32_t>(node, 0x00);
  }
  return nullptr;
}

// Keeps what one of the engine's weak handles names alive while it is read. The handle has to be
// read under the lock on what holds it.
class Alive {
public:
  Alive() = default;
  explicit Alive(const char *aHandle) {
    auto strong = At<volatile long *>(aHandle, 8);
    for (long count = strong ? *strong : 0; count > 0;) {
      const long seen = _InterlockedCompareExchange(strong, count + 1, count);
      if (seen == count) {
        m_strong = strong;
        m_object = At<const char *>(aHandle, 0);
        return;
      }
      count = seen;
    }
  }
  // Freeing the object is the engine's work. If every other owner let go meanwhile, it is kept:
  // one small object lost, which only a resource unloaded during the read can cause.
  ~Alive() {
    for (long count = m_strong ? *m_strong : 0; count > 1;) {
      const long seen = _InterlockedCompareExchange(m_strong, count - 1, count);
      if (seen == count) {
        return;
      }
      count = seen;
    }
  }
  Alive(Alive &&aOther) noexcept : m_strong(std::exchange(aOther.m_strong, nullptr)), m_object(std::exchange(aOther.m_object, nullptr)) {}
  Alive &operator=(Alive &&aOther) noexcept {
    std::swap(m_strong, aOther.m_strong);
    std::swap(m_object, aOther.m_object);
    return *this;
  }
  const char *Get() const { return m_object; }

private:
  volatile long *m_strong = nullptr;
  const char *m_object = nullptr;
};

// The game's table for the tile with this ref, or null when no loaded resource has one. The table
// is there for as long as aOwner is.
const Table *GameTable(const char *aSystem, uint64_t aTileRef, Alive &aOwner) {
  Engine::SystemLock lock(kResourcesLock);
  const char *entries = At<const char *>(aSystem, kResources);
  const uint32_t count = At<uint32_t>(aSystem, kResources + 0x0C);
  for (uint32_t i = 0; entries && i < count; ++i) {
    Alive record(entries + 16 * static_cast<size_t>(i));
    const char *resource = record.Get() ? At<const char *>(record.Get(), 0) : nullptr;
    if (!resource) {
      continue;
    }
    const char *tiles = At<const char *>(resource, kResourceTiles);
    const uint32_t tileCount = At<uint32_t>(resource, kResourceTileCount);
    for (uint32_t j = 0; tiles && j < tileCount; ++j) {
      const char *data = tiles + kTileDataSize * static_cast<size_t>(j);
      if (At<int32_t>(data, kTileDataAgent) == Engine::kHuman && At<uint64_t>(data, kTileDataRef) == aTileRef) {
        aOwner = std::move(record);
        return reinterpret_cast<const Table *>(data);
      }
    }
  }
  return nullptr;
}

} // namespace

bool Load() {
  s_register = reinterpret_cast<Register_t>(RED4ext::UniversalRelocBase::Resolve(kRegister));
  s_eraseRefToId = reinterpret_cast<Erase_t>(RED4ext::UniversalRelocBase::Resolve(kEraseRefToId));
  s_eraseTags = reinterpret_cast<Erase_t>(RED4ext::UniversalRelocBase::Resolve(kEraseTags));
  s_eraseById = reinterpret_cast<Erase_t>(RED4ext::UniversalRelocBase::Resolve(kEraseById));
  return s_register && s_eraseRefToId && s_eraseTags && s_eraseById;
}

void Set(uint64_t aId, const Data &aData) {
  Row row;
  row.nodeId = aId;
  for (const std::string &tag : aData.tags) {
    row.tags.emplace_back(tag.c_str());
  }
  auto rtti = RED4ext::CRTTISystem::Get();
  if (!aData.smartObject.empty()) {
    auto userClass = rtti->GetClass("worldOffMeshSmartObjectUserData");
    auto definitionClass = rtti->GetClass("gameSmartObjectDefinition");
    auto user = static_cast<RED4ext::world::OffMeshSmartObjectUserData *>(userClass->CreateInstance());
    auto definition = static_cast<RED4ext::game::SmartObjectDefinition *>(definitionClass->CreateInstance());
    const auto fixed = [](float aValue) { return static_cast<int32_t>(std::lround(aValue * 131072.0)); };
    user->nodeTransform.Position.x.Bits = fixed(aData.node[0]);
    user->nodeTransform.Position.y.Bits = fixed(aData.node[1]);
    user->nodeTransform.Position.z.Bits = fixed(aData.node[2]);
    const float half = aData.node[3] * 3.14159265F / 360.0F;
    user->nodeTransform.Orientation = {0.0F, 0.0F, std::sin(half), std::cos(half)};
    user->localSpaceTrajectoryStartPoint = {aData.trajectory[0], aData.trajectory[1], aData.trajectory[2]};
    user->localSpaceTrajectoryEndPoint = {aData.trajectory[3], aData.trajectory[4], aData.trajectory[5]};
    user->type = RED4ext::world::OffMeshConnectionType::Custom;
    if (auto types = rtti->GetEnum("worldOffMeshConnectionType")) {
      const RED4ext::CName name(aData.type.c_str());
      for (uint32_t i = 0; i < types->hashList.Size() && i < types->valueList.Size(); ++i) {
        if (types->hashList[i] == name) {
          user->type = static_cast<RED4ext::world::OffMeshConnectionType>(types->valueList[i]);
        }
      }
    }
    definition->overrideGeneratedParameters = false;
    definition->enabled = true;
    definition->actions.PushBack(RED4ext::CName("CoverGetOut"));
    // The animation files are loaded here and held by the definition, as a navmesh file's are by it.
    const std::string resource = "base\\gameplay\\smart_objects\\" + aData.smartObject + ".smartobject";
    definition->resource.path = RED4ext::ResourcePath(resource.c_str());
    definition->resource.LoadAsync();
    definition->motionActionDatabase.path = RED4ext::ResourcePath("base\\animations\\anim_motion_database\\action_animation.actionanimdb");
    definition->motionActionDatabase.LoadAsync();
    user->smartObjectDefinition = RED4ext::Handle<RED4ext::game::SmartObjectDefinition>(definition);
    row.userData = RED4ext::Handle<RED4ext::world::OffMeshUserData>(user);
  } else {
    auto user = static_cast<RED4ext::world::OffMeshUserData *>(rtti->GetClass("worldOffMeshUserData")->CreateInstance());
    row.userData = RED4ext::Handle<RED4ext::world::OffMeshUserData>(user);
  }
  std::lock_guard guard(s_mutex);
  s_tool[aId] = std::move(row);
}

void Forget(void *aNavmesh, uint64_t aTileRef) {
  char *system = Engine::System();
  if (!s_register || !system || aNavmesh != Engine::Navmesh(Engine::kHuman)) {
    return;
  }
  uint32_t unused = 0;
  const Engine::LiveTile tile = Engine::TileByRef(aNavmesh, aTileRef, unused);
  if (!tile || tile.Header()->offMeshConCount <= 0) {
    return;
  }
  const navtile::Header *header = tile.Header();
  std::lock_guard guard(s_mutex);

  // A game tile's rows are copied before it goes, so a tile that takes its place can file them again.
  Alive owner;
  if (const Table *table = GameTable(system, aTileRef, owner)) {
    auto &rows = s_game[{header->x, header->y, header->layer}];
    rows.clear();
    const uint32_t count = table->ids.Size();
    for (uint32_t i = 0; i < count; ++i) {
      Row row;
      if (table->globalNodeIDs.Size() == count) {
        row.nodeId = table->globalNodeIDs[i].hash;
      }
      if (table->userData.Size() == count) {
        row.userData = table->userData[i];
      }
      if (2 * i + 1 < table->tagIntervals.Size()) {
        const uint32_t first = table->tagIntervals[2 * i], tagCount = table->tagIntervals[2 * i + 1];
        for (uint32_t t = first; t < first + tagCount && t < table->tagsX.Size(); ++t) {
          row.tags.push_back(table->tagsX[t]);
        }
      }
      rows[table->ids[i]] = std::move(row);
    }
  }

  Engine::SystemLock lock(kLinksLock);
  char iterator[64];
  for (int32_t i = 0; i < header->offMeshConCount; ++i) {
    const navtile::OffMeshCon &con = tile.OffMeshCons()[i];
    const uint64_t here = aTileRef | con.poly;
    uint64_t id = con.id;
    // The id's entry names the polygon it was filed under, which the other two maps are keyed by.
    if (const char *entry = FindById(system, id)) {
      uint64_t filed = At<uint64_t>(entry, 0);
      if (filed != here) {
        s_eraseRefToId(system + kRefToId, iterator, &filed);
        s_eraseTags(system + kTags, iterator, &filed);
      }
      s_eraseById(system + kById, iterator, &id);
    }
    s_eraseRefToId(system + kRefToId, iterator, &here);
    s_eraseTags(system + kTags, iterator, &here);
  }
}

void Register(void *aNavmesh, uint64_t aTileRef) {
  char *system = Engine::System();
  if (!s_register || !system || aNavmesh != Engine::Navmesh(Engine::kHuman)) {
    return;
  }
  uint32_t unused = 0;
  const Engine::LiveTile tile = Engine::TileByRef(aNavmesh, aTileRef, unused);
  if (!tile || tile.Header()->offMeshConCount <= 0) {
    return;
  }
  const navtile::Header *header = tile.Header();
  std::lock_guard guard(s_mutex);
  const auto game = s_game.find({header->x, header->y, header->layer});

  auto allocator = RED4ext::Memory::DefaultAllocator::Get();
  Table table{RED4ext::DynArray<float>(allocator),
              RED4ext::DynArray<float>(allocator),
              RED4ext::DynArray<uint16_t>(allocator),
              RED4ext::DynArray<uint8_t>(allocator),
              RED4ext::DynArray<uint8_t>(allocator),
              RED4ext::DynArray<uint64_t>(allocator),
              RED4ext::DynArray<uint16_t>(allocator),
              RED4ext::DynArray<RED4ext::CName>(allocator),
              RED4ext::DynArray<RED4ext::world::GlobalNodeID>(allocator),
              RED4ext::DynArray<RED4ext::Handle<RED4ext::world::OffMeshUserData>>(allocator)};
  int withData = 0;
  for (int32_t i = 0; i < header->offMeshConCount; ++i) {
    const uint64_t id = tile.OffMeshCons()[i].id;
    const Row *row = nullptr;
    if (const auto found = s_tool.find(id); found != s_tool.end()) {
      row = &found->second;
    } else if (game != s_game.end()) {
      if (const auto kept = game->second.find(id); kept != game->second.end()) {
        row = &kept->second;
      }
    }
    table.ids.PushBack(id);
    table.tagIntervals.PushBack(static_cast<uint16_t>(table.tagsX.Size()));
    table.tagIntervals.PushBack(static_cast<uint16_t>(row ? row->tags.size() : 0));
    RED4ext::world::GlobalNodeID node{};
    node.hash = row ? row->nodeId : id;
    table.globalNodeIDs.PushBack(node);
    table.userData.PushBack(row ? row->userData : RED4ext::Handle<RED4ext::world::OffMeshUserData>());
    if (row) {
      ++withData;
      for (const RED4ext::CName tag : row->tags) {
        table.tagsX.PushBack(tag);
      }
    }
  }
  s_lastLinks = header->offMeshConCount;
  s_lastWithData = withData;

  Engine::SystemLock lock(kLinksLock);
  RED4ext::DynArray<uint64_t> ids(allocator);
  s_register(header->x, header->y, header->layer, &table, aNavmesh, system + kById, system + kTags, system + kRefToId, &ids,
             system + kTagged, system + kTaggedGrid);
}

std::string Status() {
  std::lock_guard guard(s_mutex);
  return "last tile filed " + std::to_string(s_lastLinks) + " links, " + std::to_string(s_lastWithData) + " with data; " +
         std::to_string(s_tool.size()) + " of the tool's links have data";
}

} // namespace Links
