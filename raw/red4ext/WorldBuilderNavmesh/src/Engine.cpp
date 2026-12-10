// The engine's live navmesh: where it is, its lock, and Detour's own tile calls.
#include "Engine.hpp"

#include "Links.hpp"

#include "tile/Tile.hpp"

#include <RED4ext/RED4ext.hpp>

namespace Engine {

namespace {

// unsigned dtNavMesh::addTile(unsigned char* data, int dataSize, int flags, dtTileRef lastRef, dtTileRef* result)
constexpr uint32_t kAddTile = 429329681;
// unsigned dtNavMesh::removeTile(dtTileRef ref, unsigned char** data, int* dataSize)
constexpr uint32_t kRemoveTile = 1400639066;
// const dtMeshTile* dtNavMesh::getTileAt(int x, int y, int layer) const
constexpr uint32_t kGetTileAt = 2426736695;
// dtTileRef dtNavMesh::getTileRef(const dtMeshTile* tile) const
constexpr uint32_t kGetTileRef = 2468155505;
// red::ScopedLock<red::old::RWSpinLock&>: an 8-byte object holding the lock pointer.
constexpr uint32_t kScopedLock_ctor = 2588612770;
constexpr uint32_t kScopedLock_dtor = 3673821602;
// red::ScopedSharedLock<red::old::RWSpinLock&>, the read side.
constexpr uint32_t kScopedSharedLock_ctor = 1248140025;
constexpr uint32_t kScopedSharedLock_dtor = 1509364729;
// int dtNavMesh::getTilesAt(int x, int y, const dtMeshTile** tiles, int maxTiles) const
constexpr uint32_t kGetTilesAt = 3827700168;

using AddTile_t = uint32_t (*)(void *, uint8_t *, int32_t, int32_t, uint64_t, uint64_t *);
using RemoveTile_t = uint32_t (*)(void *, uint64_t, uint8_t **, int32_t *);
using GetTileAt_t = const void *(*)(const void *, int32_t, int32_t, int32_t);
using GetTileRef_t = uint64_t (*)(const void *, const void *);
using LockCtor_t = void *(*)(void *aStorage, void *aLock);
using LockDtor_t = void (*)(void *aStorage);

AddTile_t s_addTile = nullptr;
RemoveTile_t s_removeTile = nullptr;
GetTileAt_t s_getTileAt = nullptr;
GetTileRef_t s_getTileRef = nullptr;
using GetTilesAt_t = int (*)(const void *, int32_t, int32_t, const void **, int32_t);
LockCtor_t s_lockCtor = nullptr;
LockDtor_t s_lockDtor = nullptr;
LockCtor_t s_sharedCtor = nullptr;
LockDtor_t s_sharedDtor = nullptr;
GetTilesAt_t s_getTilesAt = nullptr;

constexpr size_t kNavmeshMaxTiles = 0x30;
constexpr size_t kNavmeshTiles = 0x50;
constexpr size_t kTileSize = 0x68;

template <typename T> T At(const char *aBase, size_t aOffset) { return *reinterpret_cast<const T *>(aBase + aOffset); }

// CGameEngine::framework (+0x348), CGameFramework::runtimeScene (+0x18). The scene starts with one
// Handle<IRuntimeSystem> (16 bytes) per system slot.
constexpr size_t kEngineFramework = 0x348;
constexpr size_t kFrameworkRuntimeScene = 0x18;
constexpr size_t kNavigationSlot = 2;
constexpr size_t kNavigationLock = 0x48;
constexpr size_t kNavigationNavmesh = 0x50;
constexpr size_t kTileData = 0x50;
constexpr size_t kTileDataSize = 0x58;

template <typename T> T Resolve(uint32_t aHash) {
  return reinterpret_cast<T>(RED4ext::UniversalRelocBase::Resolve(aHash));
}

char *NavigationSystem() {
  auto engine = reinterpret_cast<char *>(RED4ext::CGameEngine::Get());
  if (!engine) {
    return nullptr;
  }
  auto framework = *reinterpret_cast<char **>(engine + kEngineFramework);
  if (!framework) {
    return nullptr;
  }
  auto scene = *reinterpret_cast<char **>(framework + kFrameworkRuntimeScene);
  if (!scene) {
    return nullptr;
  }
  auto system = *reinterpret_cast<RED4ext::ISerializable **>(scene + 16 * kNavigationSlot);
  if (!system) {
    return nullptr;
  }
  auto type = system->GetType();
  if (!type || type->GetName() != RED4ext::CName("worldRuntimeSystemNavigation")) {
    return nullptr;
  }
  return reinterpret_cast<char *>(system);
}

} // namespace

bool Load() {
  s_addTile = Resolve<AddTile_t>(kAddTile);
  s_removeTile = Resolve<RemoveTile_t>(kRemoveTile);
  s_getTileAt = Resolve<GetTileAt_t>(kGetTileAt);
  s_getTileRef = Resolve<GetTileRef_t>(kGetTileRef);
  s_lockCtor = Resolve<LockCtor_t>(kScopedLock_ctor);
  s_lockDtor = Resolve<LockDtor_t>(kScopedLock_dtor);
  s_sharedCtor = Resolve<LockCtor_t>(kScopedSharedLock_ctor);
  s_sharedDtor = Resolve<LockDtor_t>(kScopedSharedLock_dtor);
  s_getTilesAt = Resolve<GetTilesAt_t>(kGetTilesAt);
  Links::Load();
  return s_addTile && s_removeTile && s_getTileAt && s_getTileRef && s_lockCtor && s_lockDtor && s_sharedCtor &&
         s_sharedDtor && s_getTilesAt;
}

void *Navmesh(int aAgent) {
  auto system = NavigationSystem();
  if (!system || aAgent < 0 || aAgent > 1) {
    return nullptr;
  }
  return *reinterpret_cast<void **>(system + kNavigationNavmesh + 8 * static_cast<size_t>(aAgent));
}

char *System() { return NavigationSystem(); }

SystemLock::SystemLock(size_t aOffset) {
  auto system = NavigationSystem();
  if (system && s_lockCtor) {
    s_lockCtor(&m_lock, system + aOffset);
  }
}

SystemLock::~SystemLock() {
  if (m_lock) {
    s_lockDtor(&m_lock);
  }
}

ExclusiveLock::ExclusiveLock() {
  auto system = NavigationSystem();
  if (system && s_lockCtor) {
    s_lockCtor(&m_lock, system + kNavigationLock);
  }
}

ExclusiveLock::~ExclusiveLock() {
  if (m_lock) {
    s_lockDtor(&m_lock);
  }
}

SharedLock::SharedLock() {
  auto system = NavigationSystem();
  if (system && s_sharedCtor) {
    s_sharedCtor(&m_lock, system + kNavigationLock);
  }
}

SharedLock::~SharedLock() {
  if (m_lock) {
    s_sharedDtor(&m_lock);
  }
}

const navtile::Header *LiveTile::Header() const { return At<const navtile::Header *>(tile, 0x08); }
const navtile::Poly *LiveTile::Polys() const { return At<const navtile::Poly *>(tile, 0x10); }
const navtile::Vert *LiveTile::Verts() const { return At<const navtile::Vert *>(tile, 0x18); }
const navtile::Link *LiveTile::Links() const { return At<const navtile::Link *>(tile, 0x20); }
const navtile::OffMeshCon *LiveTile::OffMeshCons() const { return At<const navtile::OffMeshCon *>(tile, 0x48); }
const uint8_t *LiveTile::Data() const { return At<const uint8_t *>(tile, kTileData); }
uint32_t LiveTile::Salt() const { return At<uint32_t>(tile, 0x00); }

int TilesAt(const void *aNavmesh, int32_t aX, int32_t aY, LiveTile *aOut, int aMax) {
  const void *found[32];
  const int n = s_getTilesAt(aNavmesh, aX, aY, found, aMax < 32 ? aMax : 32);
  for (int i = 0; i < n; ++i) {
    aOut[i].tile = reinterpret_cast<const char *>(found[i]);
  }
  return n;
}

LiveTile TileByRef(const void *aNavmesh, uint64_t aRef, uint32_t &aPoly) {
  auto navmesh = reinterpret_cast<const char *>(aNavmesh);
  const uint32_t index = static_cast<uint32_t>((aRef >> 20) & 0xFFFFFFF);
  const uint32_t salt = static_cast<uint32_t>(aRef >> 48);
  aPoly = static_cast<uint32_t>(aRef & 0xFFFFF);
  LiveTile out;
  if (aRef == 0 || static_cast<int32_t>(index) >= At<int32_t>(navmesh, kNavmeshMaxTiles)) {
    return out;
  }
  const char *tile = At<const char *>(navmesh, kNavmeshTiles) + static_cast<size_t>(index) * kTileSize;
  if (At<uint32_t>(tile, 0x00) != salt || !At<const void *>(tile, 0x08)) {
    return out;
  }
  out.tile = tile;
  return out;
}

uint32_t AddTile(void *aNavmesh, uint8_t *aData, int32_t aSize, uint64_t *aRef) {
  uint64_t ref = 0;
  const uint32_t status = s_addTile(aNavmesh, aData, aSize, 0, 0, &ref);
  if (!(status & 0x80000000U)) {
    Links::Register(aNavmesh, ref);
  }
  if (aRef) {
    *aRef = ref;
  }
  return status;
}

uint32_t RemoveTile(void *aNavmesh, uint64_t aRef) {
  Links::Forget(aNavmesh, aRef);
  uint8_t *data = nullptr;
  int32_t size = 0;
  return s_removeTile(aNavmesh, aRef, &data, &size);
}

const void *TileAt(const void *aNavmesh, int32_t aX, int32_t aY, int32_t aLayer) {
  return s_getTileAt(aNavmesh, aX, aY, aLayer);
}

uint64_t TileRef(const void *aNavmesh, const void *aTile) { return s_getTileRef(aNavmesh, aTile); }

const uint8_t *TileData(const void *aTile) {
  return *reinterpret_cast<const uint8_t *const *>(reinterpret_cast<const char *>(aTile) + kTileData);
}

int32_t TileDataSize(const void *aTile) {
  return *reinterpret_cast<const int32_t *>(reinterpret_cast<const char *>(aTile) + kTileDataSize);
}

} // namespace Engine
