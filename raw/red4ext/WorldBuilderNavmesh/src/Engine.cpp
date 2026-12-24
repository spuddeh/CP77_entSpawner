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
// Detour's tile lookups and the scoped locks' constructors are inlined out of some builds, so the
// lookups are done here and the locks are taken with the lock's own functions.
// void red::old::RWSpinLock::Acquire() and AcquireShared()
constexpr uint32_t kAcquire = 4056026290;
constexpr uint32_t kAcquireShared = 1301483273;
// The destructors of red::ScopedLock and red::ScopedSharedLock over that lock: 8-byte objects that
// hold the lock's address.
constexpr uint32_t kScopedLock_dtor = 3673821602;
constexpr uint32_t kScopedSharedLock_dtor = 1509364729;

using AddTile_t = uint32_t (*)(void *, uint8_t *, int32_t, int32_t, uint64_t, uint64_t *);
using RemoveTile_t = uint32_t (*)(void *, uint64_t, uint8_t **, int32_t *);
using Acquire_t = void (*)(void *aLock);
using LockDtor_t = void (*)(void *aStorage);

AddTile_t s_addTile = nullptr;
RemoveTile_t s_removeTile = nullptr;
Acquire_t s_acquire = nullptr;
LockDtor_t s_lockDtor = nullptr;
Acquire_t s_acquireShared = nullptr;
LockDtor_t s_sharedDtor = nullptr;

constexpr size_t kNavmeshMaxTiles = 0x30;
constexpr size_t kNavmeshBucketMask = 0x38;
constexpr size_t kNavmeshBuckets = 0x40;
constexpr size_t kNavmeshTiles = 0x50;
constexpr size_t kTileSize = 0x68;
constexpr size_t kTileNext = 0x60;

template <typename T> T At(const char *aBase, size_t aOffset) { return *reinterpret_cast<const T *>(aBase + aOffset); }

// CGameEngine::framework (+0x348), CGameFramework::runtimeScene (+0x18). The scene starts with one
// Handle<IRuntimeSystem> (16 bytes) per system slot.
constexpr size_t kEngineFramework = 0x348;
constexpr size_t kFrameworkRuntimeScene = 0x18;
constexpr size_t kNavigationSlot = 2;
constexpr size_t kStreamingSlot = 27;
// world::RuntimeSystemWorldStreaming: the Handle of its worldStreamingWorld.
constexpr size_t kStreamingWorld = 0x270;
constexpr size_t kNavigationLock = 0x48;
constexpr size_t kNavigationNavmesh = 0x50;
constexpr size_t kTileData = 0x50;
constexpr size_t kTileDataSize = 0x58;

template <typename T> T Resolve(uint32_t aHash) {
  return reinterpret_cast<T>(RED4ext::UniversalRelocBase::Resolve(aHash));
}

// The tiles of a cell, one after another, as Detour's own lookups find them: the cell's bucket
// holds a tile, and each tile the next in its bucket. Pass null for the first.
const char *NextTileIn(const void *aNavmesh, int32_t aX, int32_t aY, const char *aAfter) {
  auto navmesh = reinterpret_cast<const char *>(aNavmesh);
  const char *tile;
  const char *last = aAfter;
  if (aAfter) {
    tile = At<const char *>(aAfter, kTileNext);
  } else {
    const uint32_t hash = static_cast<uint32_t>(aX) * 0x8da6b343U - static_cast<uint32_t>(aY) * 0x27e9c7bfU;
    const uint32_t bucket = hash & At<uint32_t>(navmesh, kNavmeshBucketMask);
    tile = At<const char *const *>(navmesh, kNavmeshBuckets)[bucket];
  }
  // A tile that is its own next ends the bucket, as in the engine.
  while (tile && tile != last) {
    auto header = At<const navtile::Header *>(tile, 0x08);
    if (header && header->x == aX && header->y == aY) {
      return tile;
    }
    last = tile;
    tile = At<const char *>(tile, kTileNext);
  }
  return nullptr;
}

char *SystemIn(size_t aSlot, const char *aType) {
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
  auto system = *reinterpret_cast<RED4ext::ISerializable **>(scene + 16 * aSlot);
  if (!system) {
    return nullptr;
  }
  auto type = system->GetType();
  if (!type || type->GetName() != RED4ext::CName(aType)) {
    return nullptr;
  }
  return reinterpret_cast<char *>(system);
}

char *NavigationSystem() { return SystemIn(kNavigationSlot, "worldRuntimeSystemNavigation"); }

} // namespace

bool Load() {
  s_addTile = Resolve<AddTile_t>(kAddTile);
  s_removeTile = Resolve<RemoveTile_t>(kRemoveTile);
  s_acquire = Resolve<Acquire_t>(kAcquire);
  s_lockDtor = Resolve<LockDtor_t>(kScopedLock_dtor);
  s_acquireShared = Resolve<Acquire_t>(kAcquireShared);
  s_sharedDtor = Resolve<LockDtor_t>(kScopedSharedLock_dtor);
  Links::Load();
  return s_addTile && s_removeTile && s_acquire && s_lockDtor && s_acquireShared && s_sharedDtor;
}

void *Navmesh(int aAgent) {
  auto system = NavigationSystem();
  if (!system || aAgent < 0 || aAgent > 1) {
    return nullptr;
  }
  return *reinterpret_cast<void **>(system + kNavigationNavmesh + 8 * static_cast<size_t>(aAgent));
}

char *System() { return NavigationSystem(); }

void *StreamingWorld() {
  auto system = SystemIn(kStreamingSlot, "worldRuntimeSystemWorldStreaming");
  auto world = system ? *reinterpret_cast<RED4ext::ISerializable **>(system + kStreamingWorld) : nullptr;
  auto type = world ? world->GetType() : nullptr;
  return type && type->GetName() == RED4ext::CName("worldStreamingWorld") ? world : nullptr;
}

SystemLock::SystemLock(size_t aOffset) {
  auto system = NavigationSystem();
  if (system && s_acquire) {
    s_acquire(system + aOffset);
    m_lock = system + aOffset;
  }
}

SystemLock::~SystemLock() {
  if (m_lock) {
    s_lockDtor(&m_lock);
  }
}

ExclusiveLock::ExclusiveLock() {
  auto system = NavigationSystem();
  if (system && s_acquire) {
    s_acquire(system + kNavigationLock);
    m_lock = system + kNavigationLock;
  }
}

ExclusiveLock::~ExclusiveLock() {
  if (m_lock) {
    s_lockDtor(&m_lock);
  }
}

SharedLock::SharedLock() {
  auto system = NavigationSystem();
  if (system && s_acquireShared) {
    s_acquireShared(system + kNavigationLock);
    m_lock = system + kNavigationLock;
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
  int n = 0;
  for (const char *tile = NextTileIn(aNavmesh, aX, aY, nullptr); tile && n < aMax; tile = NextTileIn(aNavmesh, aX, aY, tile)) {
    aOut[n++].tile = tile;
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
  for (const char *tile = NextTileIn(aNavmesh, aX, aY, nullptr); tile; tile = NextTileIn(aNavmesh, aX, aY, tile)) {
    if (At<const navtile::Header *>(tile, 0x08)->layer == aLayer) {
      return tile;
    }
  }
  return nullptr;
}

uint64_t TileRef(const void *aNavmesh, const void *aTile) {
  if (!aTile) {
    return 0;
  }
  auto tile = reinterpret_cast<const char *>(aTile);
  const char *first = At<const char *>(reinterpret_cast<const char *>(aNavmesh), kNavmeshTiles);
  const uint64_t index = static_cast<uint64_t>(tile - first) / kTileSize;
  return static_cast<uint64_t>(At<uint32_t>(tile, 0x00)) << 48 | index << 20;
}

const uint8_t *TileData(const void *aTile) {
  return *reinterpret_cast<const uint8_t *const *>(reinterpret_cast<const char *>(aTile) + kTileData);
}

int32_t TileDataSize(const void *aTile) {
  return *reinterpret_cast<const int32_t *>(reinterpret_cast<const char *>(aTile) + kTileDataSize);
}

} // namespace Engine
