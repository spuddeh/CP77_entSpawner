// The game's navmesh tile (Detour, version 8) as data: read, check, build, write.
#pragma once

#include <cstdint>
#include <functional>
#include <span>
#include <string>
#include <vector>

namespace navtile {

// The bytes "VAND" read as a little-endian integer.
inline constexpr int32_t kMagic = 0x444E4156;
inline constexpr int32_t kVersion = 8;

// A neighbour value with this bit set is a portal on a tile border; the low bits are the side.
inline constexpr uint16_t kExtLink = 0x8000;

// Axis order in every position is x, up, y: the game's (x, y, z) is stored as (x, z, y).
struct Header {
  int32_t magic;
  int32_t version;
  int32_t x;
  int32_t y;
  int32_t layer;
  uint32_t userId;
  int32_t polyCount;
  int32_t vertCount;
  int32_t maxLinkCount;
  int32_t detailMeshCount;
  int32_t detailVertCount;
  int32_t detailTriCount;
  int32_t bvNodeCount;
  int32_t offMeshConCount;
  int32_t offMeshBase;
  float walkableHeight;
  float walkableRadius;
  float walkableClimb;
  float bmin[3];
  float bmax[3];
  float bvQuantFactor;
};
static_assert(sizeof(Header) == 100);

struct Vert {
  float x, up, y;
};
static_assert(sizeof(Vert) == 12);

// A polygon is a triangle, or the two-point stand-in of an off-mesh connection.
struct Poly {
  uint32_t firstLink;
  uint16_t verts[3];
  uint16_t neis[3];
  uint16_t flags;
  uint8_t vertCount;
  uint8_t areaAndType; // area in the low 6 bits, type in the high 2

  uint8_t Area() const { return areaAndType & 0x3F; }
  uint8_t Type() const { return areaAndType >> 6; }
};
static_assert(sizeof(Poly) == 20);

struct Link {
  uint64_t ref;
  uint32_t next;
  uint8_t edge, side, bmin, bmax;
};
static_assert(sizeof(Link) == 16);

struct PolyDetail {
  uint32_t vertBase;
  uint32_t triBase;
  uint8_t vertCount;
  uint8_t triCount;
  uint16_t pad;
};
static_assert(sizeof(PolyDetail) == 12);

struct DetailTri {
  uint8_t v[3];
  uint8_t flags;
};
static_assert(sizeof(DetailTri) == 4);

struct BVNode {
  uint16_t bmin[3];
  uint16_t bmax[3];
  int32_t i; // a leaf's polygon index, or minus the count of nodes to skip
};
static_assert(sizeof(BVNode) == 16);

struct OffMeshCon {
  float pos[6]; // start then end
  float radius;
  uint16_t poly;
  uint8_t flags; // bit 0: two-way
  uint8_t side;
  uint64_t id; // the connection's node id; a navigation sector lists the same number beside the tile
};
static_assert(sizeof(OffMeshCon) == 40);

struct Tile {
  Header header{};
  std::vector<Vert> verts;
  std::vector<Poly> polys;
  std::vector<Link> links;
  std::vector<PolyDetail> detailMeshes;
  std::vector<Vert> detailVerts;
  std::vector<DetailTri> detailTris;
  std::vector<BVNode> bvNodes;
  std::vector<OffMeshCon> offMeshCons;
};

// Reads one tile buffer. On failure returns false and says why.
bool Parse(std::span<const uint8_t> aBytes, Tile &aOut, std::string &aError);

// The tile as the bytes the game loads. Counts in the header are taken from the vectors.
std::vector<uint8_t> Serialize(const Tile &aTile);

// Every index and count a loader follows, checked. Empty when the tile is sound.
std::string Validate(const Tile &aTile);

// The fewest links a tile can hold: one per ground polygon edge, two more per portal edge,
// two per off-mesh connection.
int32_t LinkCountFor(const Tile &aTile);

// Fills the blocks that follow from verts and polys alone: one detail mesh and one detail
// triangle per ground polygon, a zeroed link block with spare room, the bounding-volume tree, and offMeshBase.
void BuildDerived(Tile &aTile);

// Deletes each ground polygon aRemove says yes to. Neighbours that pointed at a deleted polygon
// become outer edges, and off-mesh connections follow their polygons to the new indices. Vertices
// stay. Returns how many went; call BuildDerived after.
int32_t CutPolys(Tile &aTile, const std::function<bool(const Tile &, const Poly &)> &aRemove);

// The navmesh grid: square cells this wide, cell index = floor(position / width).
inline constexpr float kCellSize = 32.4F;

// A point in game space (the tile stores it as x, up, y).
struct GamePoint {
  float x, y, z;
};

// An off-mesh connection to add to a tile.
struct Connection {
  GamePoint from{}, to{};
  float radius = 1.0F;
  bool twoWay = true;
  uint8_t areaId = 3;
  uint16_t polyFlags = 3; // the game gives 3 to doors and joins, 2 to elevators, 0 to jumps and ladders
  uint64_t id = 0;
};

// Adds an off-mesh connection to a tile that may already hold ground and connections: its two
// end points, its stand-in polygon after every other polygon, and its record. The start must lie
// in the tile's own cell. Call BuildDerived after.
void AddConnection(Tile &aTile, const Connection &aConnection);

// Takes the off-mesh connection with an id out of a tile, with its stand-in polygon. Vertices stay.
// False when the tile has none. Call BuildDerived after.
bool RemoveConnection(Tile &aTile, uint64_t aId);

// What MakeSlab builds.
struct SlabSpec {
  GamePoint center;       // the square's middle, at its height
  float half = 0.0F;      // half its side, in metres
  bool link = false;      // add an off-mesh connection from the centre to linkTo
  GamePoint linkTo{};
  bool twoWay = false;
  uint64_t linkId = 0;
};

// A flat square of two triangles in one cell, with an optional off-mesh connection, for the
// people's mesh. The header's layer is left at 0 and the derived blocks are not built. Returns
// false when the square or the link end leaves the cell.
bool MakeSlab(const SlabSpec &aSpec, Tile &aOut, std::string &aError);

// The bounding-volume tree over the ground polygons, as BuildDerived writes it.
std::vector<BVNode> BuildBVTree(const Tile &aTile);

} // namespace navtile
