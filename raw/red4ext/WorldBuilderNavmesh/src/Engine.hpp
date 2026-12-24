// The engine's live navmesh: where it is, its lock, and Detour's own tile calls.
#pragma once

#include <cstddef>
#include <cstdint>

namespace navtile {
struct Header;
struct Poly;
struct Vert;
struct Link;
struct OffMeshCon;
} // namespace navtile

namespace Engine {

// Every offset and address hash below is the same in game 2.5 and 2.51.
//
// world::RuntimeSystemNavigation (runtime scene slot 2):
//   +0x48 red::old::RWSpinLock; every query takes it shared, a tile change takes it exclusive
//   +0x50 dtNavMesh* per NavGen::AgentSize (0 Human, 1 Vehicle)
// dtNavMesh: +0x30 maxTiles, +0x50 the tile array (0x68 bytes a tile).
// dtMeshTile: +0x00 salt, +0x08 header, +0x10 polys, +0x18 verts, +0x20 links, +0x48 off-mesh
//   connections, +0x50 data, +0x58 dataSize, +0x5C flags.
// A polygon ref is salt << 48 | tile index << 20 | polygon index.
//
// dtNavMesh::addTile sets the tile's flags to 0 whatever it is passed, so Detour never frees a
// tile's buffer: the buffer belongs to the caller and must stay alive and writable while the tile
// is in the mesh (the link block inside it is filled in place).

inline constexpr int kHuman = 0;
inline constexpr int kVehicle = 1;

// Finds the addresses. False when one is missing; nothing else here may be called then.
bool Load();

// The live dtNavMesh for an agent size, or null with no world loaded.
void *Navmesh(int aAgent);

// Exclusive hold on the navigation lock for the object's lifetime. Held() is false with no world.
class ExclusiveLock {
public:
  ExclusiveLock();
  ~ExclusiveLock();
  ExclusiveLock(const ExclusiveLock &) = delete;
  ExclusiveLock &operator=(const ExclusiveLock &) = delete;
  bool Held() const { return m_lock != nullptr; }

private:
  void *m_lock = nullptr;
};

// Shared hold on the navigation lock, for reading the live mesh.
class SharedLock {
public:
  SharedLock();
  ~SharedLock();
  SharedLock(const SharedLock &) = delete;
  SharedLock &operator=(const SharedLock &) = delete;
  bool Held() const { return m_lock != nullptr; }

private:
  void *m_lock = nullptr;
};

// The navigation system, or null with no world loaded.
char *System();

// The worldStreamingWorld that says which sectors there are, or null with no world loaded.
void *StreamingWorld();

// Exclusive hold on another of the system's spin locks, by its offset, for the object's lifetime.
class SystemLock {
public:
  explicit SystemLock(size_t aOffset);
  ~SystemLock();
  SystemLock(const SystemLock &) = delete;
  SystemLock &operator=(const SystemLock &) = delete;

private:
  void *m_lock = nullptr;
};

// A live dtMeshTile, read in place. The caller holds a lock on the mesh.
struct LiveTile {
  const char *tile = nullptr;

  explicit operator bool() const { return tile && Header(); }
  const navtile::Header *Header() const;
  const navtile::Poly *Polys() const;
  const navtile::Vert *Verts() const;
  const navtile::Link *Links() const;
  const navtile::OffMeshCon *OffMeshCons() const;
  const uint8_t *Data() const;
  uint32_t Salt() const;
};

// Every layer's tile in a cell. Returns how many were written to aOut.
int TilesAt(const void *aNavmesh, int32_t aX, int32_t aY, LiveTile *aOut, int aMax);

// The tile a polygon ref names, or an empty LiveTile when the ref is stale. aPoly gets the polygon index.
LiveTile TileByRef(const void *aNavmesh, uint64_t aRef, uint32_t &aPoly);

// Detour's calls. The caller holds the exclusive lock.
// AddTile and RemoveTile also file a Human tile's links in the engine's registers and take them out.
// Status has its top bit set on failure.
uint32_t AddTile(void *aNavmesh, uint8_t *aData, int32_t aSize, uint64_t *aRef);
uint32_t RemoveTile(void *aNavmesh, uint64_t aRef);
const void *TileAt(const void *aNavmesh, int32_t aX, int32_t aY, int32_t aLayer);
uint64_t TileRef(const void *aNavmesh, const void *aTile);

// The buffer a live tile points at, and its size.
const uint8_t *TileData(const void *aTile);
int32_t TileDataSize(const void *aTile);

} // namespace Engine
