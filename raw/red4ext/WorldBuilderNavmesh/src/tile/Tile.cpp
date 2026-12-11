// The game's navmesh tile (Detour, version 8) as data: read, check, build, write.
#include "Tile.hpp"

#include <algorithm>
#include <cmath>
#include <cstring>

namespace navtile {

namespace {

template <typename T> bool ReadBlock(std::span<const uint8_t> aBytes, size_t &aOffset, int32_t aCount, std::vector<T> &aOut) {
  if (aCount < 0) {
    return false;
  }
  const size_t size = static_cast<size_t>(aCount) * sizeof(T);
  if (aOffset + size > aBytes.size()) {
    return false;
  }
  aOut.resize(static_cast<size_t>(aCount));
  if (size != 0) {
    std::memcpy(aOut.data(), aBytes.data() + aOffset, size);
  }
  aOffset += size;
  return true;
}

template <typename T> void WriteBlock(std::vector<uint8_t> &aOut, const std::vector<T> &aBlock) {
  const size_t size = aBlock.size() * sizeof(T);
  const size_t at = aOut.size();
  aOut.resize(at + size);
  if (size != 0) {
    std::memcpy(aOut.data() + at, aBlock.data(), size);
  }
}

int32_t GroundPolyCount(const Tile &aTile) {
  int32_t n = 0;
  for (const Poly &p : aTile.polys) {
    if (p.Type() != 1) {
      ++n;
    }
  }
  return n;
}

// A detail triangle that is the whole polygon: each of its three edges lies on the polygon's outline.
constexpr uint8_t kAllEdgesOnBoundary = (1 << 0) | (1 << 2) | (1 << 4);

// Links an off-mesh connection takes in its own tile.
constexpr int32_t kLinksPerOffMeshCon = 2;

// Spare links BuildDerived adds: a connection that ends on this tile takes a link here, whichever
// tile stores it. Game tiles hold about two more per connection of their own than the minimum.
constexpr int32_t kSpareLinks = 16;
constexpr int32_t kSpareLinksPerOffMeshCon = 2;

struct BVItem {
  uint16_t bmin[3];
  uint16_t bmax[3];
  int32_t i;
};

uint16_t Quantize(float aValue, float aOrigin, float aFactor, bool aCeil) {
  const float scaled = (aValue - aOrigin) * aFactor;
  const long q = aCeil ? static_cast<long>(std::ceil(scaled)) : static_cast<long>(std::floor(scaled));
  return static_cast<uint16_t>(std::clamp<long>(q, 0, 0xFFFF));
}

void Subdivide(std::vector<BVItem> &aItems, int aMin, int aMax, std::vector<BVNode> &aNodes) {
  const int count = aMax - aMin;
  const size_t at = aNodes.size();
  aNodes.emplace_back();
  if (count == 1) {
    const BVItem &it = aItems[static_cast<size_t>(aMin)];
    std::memcpy(aNodes[at].bmin, it.bmin, sizeof(it.bmin));
    std::memcpy(aNodes[at].bmax, it.bmax, sizeof(it.bmax));
    aNodes[at].i = it.i;
    return;
  }
  uint16_t bmin[3], bmax[3];
  std::memcpy(bmin, aItems[static_cast<size_t>(aMin)].bmin, sizeof(bmin));
  std::memcpy(bmax, aItems[static_cast<size_t>(aMin)].bmax, sizeof(bmax));
  for (int i = aMin + 1; i < aMax; ++i) {
    for (int k = 0; k < 3; ++k) {
      bmin[k] = std::min(bmin[k], aItems[static_cast<size_t>(i)].bmin[k]);
      bmax[k] = std::max(bmax[k], aItems[static_cast<size_t>(i)].bmax[k]);
    }
  }
  int axis = 0;
  int longest = bmax[0] - bmin[0];
  for (int k = 1; k < 3; ++k) {
    if (bmax[k] - bmin[k] > longest) {
      axis = k;
      longest = bmax[k] - bmin[k];
    }
  }
  std::stable_sort(aItems.begin() + aMin, aItems.begin() + aMax,
                   [axis](const BVItem &a, const BVItem &b) { return a.bmin[axis] < b.bmin[axis]; });
  const int split = aMin + count / 2;
  Subdivide(aItems, aMin, split, aNodes);
  Subdivide(aItems, split, aMax, aNodes);
  std::memcpy(aNodes[at].bmin, bmin, sizeof(bmin));
  std::memcpy(aNodes[at].bmax, bmax, sizeof(bmax));
  aNodes[at].i = -static_cast<int32_t>(aNodes.size() - at);
}

} // namespace

bool Parse(std::span<const uint8_t> aBytes, Tile &aOut, std::string &aError) {
  if (aBytes.size() < sizeof(Header)) {
    aError = "shorter than a header";
    return false;
  }
  std::memcpy(&aOut.header, aBytes.data(), sizeof(Header));
  const Header &h = aOut.header;
  if (h.magic != kMagic) {
    aError = "magic is not VAND";
    return false;
  }
  if (h.version != kVersion) {
    aError = "version " + std::to_string(h.version) + ", expected " + std::to_string(kVersion);
    return false;
  }
  size_t offset = sizeof(Header);
  const bool ok = ReadBlock(aBytes, offset, h.vertCount, aOut.verts) && ReadBlock(aBytes, offset, h.polyCount, aOut.polys) &&
                  ReadBlock(aBytes, offset, h.maxLinkCount, aOut.links) &&
                  ReadBlock(aBytes, offset, h.detailMeshCount, aOut.detailMeshes) &&
                  ReadBlock(aBytes, offset, h.detailVertCount, aOut.detailVerts) &&
                  ReadBlock(aBytes, offset, h.detailTriCount, aOut.detailTris) &&
                  ReadBlock(aBytes, offset, h.bvNodeCount, aOut.bvNodes) &&
                  ReadBlock(aBytes, offset, h.offMeshConCount, aOut.offMeshCons);
  if (!ok) {
    aError = "a block runs past the end of the buffer";
    return false;
  }
  if (offset != aBytes.size()) {
    aError = std::to_string(aBytes.size() - offset) + " bytes left after the last block";
    return false;
  }
  return true;
}

std::vector<uint8_t> Serialize(const Tile &aTile) {
  Header h = aTile.header;
  h.magic = kMagic;
  h.version = kVersion;
  h.vertCount = static_cast<int32_t>(aTile.verts.size());
  h.polyCount = static_cast<int32_t>(aTile.polys.size());
  h.maxLinkCount = static_cast<int32_t>(aTile.links.size());
  h.detailMeshCount = static_cast<int32_t>(aTile.detailMeshes.size());
  h.detailVertCount = static_cast<int32_t>(aTile.detailVerts.size());
  h.detailTriCount = static_cast<int32_t>(aTile.detailTris.size());
  h.bvNodeCount = static_cast<int32_t>(aTile.bvNodes.size());
  h.offMeshConCount = static_cast<int32_t>(aTile.offMeshCons.size());

  std::vector<uint8_t> out(sizeof(Header));
  std::memcpy(out.data(), &h, sizeof(Header));
  WriteBlock(out, aTile.verts);
  WriteBlock(out, aTile.polys);
  WriteBlock(out, aTile.links);
  WriteBlock(out, aTile.detailMeshes);
  WriteBlock(out, aTile.detailVerts);
  WriteBlock(out, aTile.detailTris);
  WriteBlock(out, aTile.bvNodes);
  WriteBlock(out, aTile.offMeshCons);
  return out;
}

std::string Validate(const Tile &aTile) {
  const Header &h = aTile.header;
  const size_t vertCount = aTile.verts.size();
  const size_t polyCount = aTile.polys.size();
  if (vertCount > 0xFFFF || polyCount > 0x7FFF) {
    return "too many vertices or polygons for 16-bit indices";
  }
  if (!(h.bvQuantFactor > 0.0F)) {
    return "bvQuantFactor is not positive";
  }
  for (int k = 0; k < 3; ++k) {
    if (!(h.bmin[k] < h.bmax[k])) {
      return "bounds are empty on axis " + std::to_string(k);
    }
  }
  int32_t ground = 0;
  for (size_t i = 0; i < polyCount; ++i) {
    const Poly &p = aTile.polys[i];
    const bool offMesh = p.Type() == 1;
    if (p.vertCount != (offMesh ? 2 : 3)) {
      return "polygon " + std::to_string(i) + " has " + std::to_string(p.vertCount) + " vertices";
    }
    for (int j = 0; j < p.vertCount; ++j) {
      if (p.verts[j] >= vertCount) {
        return "polygon " + std::to_string(i) + " names vertex " + std::to_string(p.verts[j]);
      }
      const uint16_t nei = p.neis[j];
      if (nei != 0 && !(nei & kExtLink) && static_cast<size_t>(nei - 1) >= polyCount) {
        return "polygon " + std::to_string(i) + " names neighbour " + std::to_string(nei - 1);
      }
    }
    if (!offMesh) {
      if (ground != static_cast<int32_t>(i)) {
        return "an off-mesh polygon comes before ground polygon " + std::to_string(i);
      }
      ++ground;
    }
  }
  if (h.offMeshBase != ground) {
    return "offMeshBase " + std::to_string(h.offMeshBase) + " but " + std::to_string(ground) + " ground polygons";
  }
  if (polyCount - static_cast<size_t>(ground) != aTile.offMeshCons.size()) {
    return "off-mesh polygons and off-mesh connections differ in number";
  }
  for (size_t i = 0; i < aTile.offMeshCons.size(); ++i) {
    if (aTile.offMeshCons[i].poly != static_cast<uint16_t>(static_cast<size_t>(ground) + i)) {
      return "off-mesh connection " + std::to_string(i) + " names polygon " + std::to_string(aTile.offMeshCons[i].poly);
    }
  }
  if (aTile.detailMeshes.size() != static_cast<size_t>(ground)) {
    return "detail meshes and ground polygons differ in number";
  }
  for (size_t i = 0; i < aTile.detailMeshes.size(); ++i) {
    const PolyDetail &d = aTile.detailMeshes[i];
    if (d.vertBase + d.vertCount > aTile.detailVerts.size() || d.triBase + d.triCount > aTile.detailTris.size()) {
      return "detail mesh " + std::to_string(i) + " runs past its blocks";
    }
    for (uint32_t t = d.triBase; t < d.triBase + d.triCount; ++t) {
      for (uint8_t v : aTile.detailTris[t].v) {
        if (v >= aTile.polys[i].vertCount + d.vertCount) {
          return "detail triangle " + std::to_string(t) + " names vertex " + std::to_string(v);
        }
      }
    }
  }
  if (static_cast<int32_t>(aTile.links.size()) < LinkCountFor(aTile)) {
    return "link block holds " + std::to_string(aTile.links.size()) + ", needs " + std::to_string(LinkCountFor(aTile));
  }
  for (size_t i = 0; i < aTile.bvNodes.size(); ++i) {
    const BVNode &n = aTile.bvNodes[i];
    if (n.i >= 0 ? n.i >= ground : i + static_cast<size_t>(-n.i) > aTile.bvNodes.size()) {
      return "bounding-volume node " + std::to_string(i) + " points outside the tile";
    }
  }
  return {};
}

int32_t LinkCountFor(const Tile &aTile) {
  int32_t count = 0;
  for (const Poly &p : aTile.polys) {
    if (p.Type() == 1) {
      count += kLinksPerOffMeshCon;
      continue;
    }
    count += p.vertCount;
    for (int j = 0; j < p.vertCount; ++j) {
      if (p.neis[j] & kExtLink) {
        count += 2;
      }
    }
  }
  return count;
}

int32_t CutPolys(Tile &aTile, const std::function<bool(const Tile &, const Poly &)> &aRemove) {
  const size_t count = aTile.polys.size();
  std::vector<int32_t> moved(count, -1); // old index -> new index, -1 when deleted
  std::vector<Poly> kept;
  kept.reserve(count);
  for (size_t i = 0; i < count; ++i) {
    const Poly &p = aTile.polys[i];
    if (p.Type() != 1 && aRemove(aTile, p)) {
      continue;
    }
    moved[i] = static_cast<int32_t>(kept.size());
    kept.push_back(p);
  }
  const int32_t removed = static_cast<int32_t>(count - kept.size());
  if (removed == 0) {
    return 0;
  }
  for (Poly &p : kept) {
    if (p.Type() == 1) {
      continue;
    }
    for (int j = 0; j < p.vertCount; ++j) {
      const uint16_t nei = p.neis[j];
      if (nei == 0 || (nei & kExtLink)) {
        continue;
      }
      const int32_t to = moved[static_cast<size_t>(nei - 1)];
      p.neis[j] = to < 0 ? 0 : static_cast<uint16_t>(to + 1);
    }
  }
  for (OffMeshCon &con : aTile.offMeshCons) {
    con.poly = static_cast<uint16_t>(moved[con.poly]);
  }
  aTile.polys = std::move(kept);
  return removed;
}

bool MakeSlab(const SlabSpec &aSpec, Tile &aOut, std::string &aError) {
  const GamePoint &c = aSpec.center;
  const int32_t tx = static_cast<int32_t>(std::floor(c.x / kCellSize));
  const int32_t ty = static_cast<int32_t>(std::floor(c.y / kCellSize));
  const float cellX = static_cast<float>(tx) * kCellSize, cellY = static_cast<float>(ty) * kCellSize;
  const auto inCell = [&](float aX, float aY) {
    return aX > cellX && aX < cellX + kCellSize && aY > cellY && aY < cellY + kCellSize;
  };
  const float x0 = c.x - aSpec.half, x1 = c.x + aSpec.half, y0 = c.y - aSpec.half, y1 = c.y + aSpec.half;
  if (!(aSpec.half > 0.0F) || !inCell(x0, y0) || !inCell(x1, y1)) {
    aError = "the square crosses a cell border";
    return false;
  }
  if (aSpec.link && !inCell(aSpec.linkTo.x, aSpec.linkTo.y)) {
    aError = "the link end is in another cell";
    return false;
  }

  aOut = Tile{};
  Header &h = aOut.header;
  h.magic = kMagic;
  h.version = kVersion;
  h.x = tx;
  h.y = ty;
  h.walkableHeight = 1.8F;
  h.walkableRadius = 0.3F;
  h.walkableClimb = 0.6F;
  const float low = aSpec.link ? std::min(c.z, aSpec.linkTo.z) : c.z;
  const float high = aSpec.link ? std::max(c.z, aSpec.linkTo.z) : c.z;
  h.bmin[0] = cellX;
  h.bmin[1] = low - 2.0F;
  h.bmin[2] = cellY;
  h.bmax[0] = cellX + kCellSize;
  h.bmax[1] = high + 2.0F;
  h.bmax[2] = cellY + kCellSize;
  h.bvQuantFactor = 10.0F;

  // Triangles wind clockwise seen from above, as the game's do.
  aOut.verts = {{x0, c.z, y0}, {x1, c.z, y0}, {x1, c.z, y1}, {x0, c.z, y1}};
  constexpr uint16_t kWalkable = 3;
  constexpr uint8_t kAreaRegular = 3;
  Poly a{}, b{};
  a.verts[0] = 0, a.verts[1] = 2, a.verts[2] = 1;
  a.neis[0] = 2; // the diagonal, shared with the second triangle (index + 1)
  b.verts[0] = 0, b.verts[1] = 3, b.verts[2] = 2;
  b.neis[2] = 1;
  a.flags = b.flags = kWalkable;
  a.vertCount = b.vertCount = 3;
  a.areaAndType = b.areaAndType = kAreaRegular;
  aOut.polys = {a, b};

  if (aSpec.link) {
    aOut.verts.push_back({c.x, c.z, c.y});
    aOut.verts.push_back({aSpec.linkTo.x, aSpec.linkTo.z, aSpec.linkTo.y});
    Poly link{};
    link.verts[0] = 4, link.verts[1] = 5;
    link.flags = kWalkable;
    link.vertCount = 2;
    link.areaAndType = static_cast<uint8_t>(kAreaRegular | (1 << 6));
    aOut.polys.push_back(link);

    OffMeshCon con{};
    con.pos[0] = c.x, con.pos[1] = c.z, con.pos[2] = c.y;
    con.pos[3] = aSpec.linkTo.x, con.pos[4] = aSpec.linkTo.z, con.pos[5] = aSpec.linkTo.y;
    con.radius = 0.5F;
    con.poly = 2;
    con.flags = aSpec.twoWay ? 1 : 0;
    con.side = 0xFF; // the end is inside this tile's own cell
    con.id = aSpec.linkId;
    aOut.offMeshCons = {con};
  }
  return true;
}

std::vector<BVNode> BuildBVTree(const Tile &aTile) {
  const Header &h = aTile.header;
  std::vector<BVItem> items;
  for (size_t i = 0; i < aTile.polys.size(); ++i) {
    const Poly &p = aTile.polys[i];
    if (p.Type() == 1) {
      continue;
    }
    float lo[3], hi[3];
    for (int j = 0; j < p.vertCount; ++j) {
      const Vert &v = aTile.verts[p.verts[j]];
      const float c[3] = {v.x, v.up, v.y};
      for (int k = 0; k < 3; ++k) {
        lo[k] = j == 0 ? c[k] : std::min(lo[k], c[k]);
        hi[k] = j == 0 ? c[k] : std::max(hi[k], c[k]);
      }
    }
    BVItem it{};
    for (int k = 0; k < 3; ++k) {
      it.bmin[k] = Quantize(lo[k], h.bmin[k], h.bvQuantFactor, false);
      it.bmax[k] = Quantize(hi[k], h.bmin[k], h.bvQuantFactor, true);
    }
    it.i = static_cast<int32_t>(i);
    items.push_back(it);
  }
  std::vector<BVNode> nodes;
  if (!items.empty()) {
    nodes.reserve(items.size() * 2);
    Subdivide(items, 0, static_cast<int>(items.size()), nodes);
  }
  // The header counts two nodes per polygon; the tree uses one fewer, and the last stays zero.
  nodes.resize(items.size() * 2);
  return nodes;
}

void BuildDerived(Tile &aTile) {
  const int32_t ground = GroundPolyCount(aTile);
  aTile.header.offMeshBase = ground;
  aTile.detailMeshes.assign(static_cast<size_t>(ground), PolyDetail{});
  aTile.detailVerts.clear();
  aTile.detailTris.assign(static_cast<size_t>(ground), DetailTri{});
  for (int32_t i = 0; i < ground; ++i) {
    PolyDetail &d = aTile.detailMeshes[static_cast<size_t>(i)];
    d.triBase = static_cast<uint32_t>(i);
    d.triCount = 1;
    DetailTri &t = aTile.detailTris[static_cast<size_t>(i)];
    t.v[0] = 0;
    t.v[1] = 1;
    t.v[2] = 2;
    t.flags = kAllEdgesOnBoundary;
  }
  const int32_t spare = kSpareLinks + kSpareLinksPerOffMeshCon * static_cast<int32_t>(aTile.offMeshCons.size());
  aTile.links.assign(static_cast<size_t>(LinkCountFor(aTile) + spare), Link{});
  aTile.bvNodes = BuildBVTree(aTile);
}


bool RemoveConnection(Tile &aTile, uint64_t aId) {
  for (size_t i = 0; i < aTile.offMeshCons.size(); ++i) {
    if (aTile.offMeshCons[i].id != aId) {
      continue;
    }
    const uint16_t poly = aTile.offMeshCons[i].poly;
    if (poly >= aTile.polys.size()) {
      return false;
    }
    aTile.polys.erase(aTile.polys.begin() + poly);
    aTile.offMeshCons.erase(aTile.offMeshCons.begin() + static_cast<std::ptrdiff_t>(i));
    for (OffMeshCon &con : aTile.offMeshCons) {
      con.poly = static_cast<uint16_t>(con.poly > poly ? con.poly - 1 : con.poly);
    }
    return true;
  }
  return false;
}

void AddConnection(Tile &aTile, const Connection &aConnection) {
  const uint16_t at = static_cast<uint16_t>(aTile.verts.size());
  aTile.verts.push_back({aConnection.from.x, aConnection.from.z, aConnection.from.y});
  aTile.verts.push_back({aConnection.to.x, aConnection.to.z, aConnection.to.y});

  Poly poly{};
  poly.verts[0] = at, poly.verts[1] = static_cast<uint16_t>(at + 1);
  poly.flags = aConnection.polyFlags;
  poly.vertCount = 2;
  poly.areaAndType = static_cast<uint8_t>((aConnection.areaId & 0x3F) | (1 << 6));
  aTile.polys.push_back(poly);

  // The side of the cell the far end lies beyond, or 0xFF when it stays inside.
  const float x0 = static_cast<float>(aTile.header.x) * kCellSize, y0 = static_cast<float>(aTile.header.y) * kCellSize;
  const bool xp = aConnection.to.x >= x0 + kCellSize, xm = aConnection.to.x < x0;
  const bool yp = aConnection.to.y >= y0 + kCellSize, ym = aConnection.to.y < y0;
  uint8_t side = 0xFF;
  if (xp && yp) side = 1;
  else if (xm && yp) side = 3;
  else if (xm && ym) side = 5;
  else if (xp && ym) side = 7;
  else if (xp) side = 0;
  else if (yp) side = 2;
  else if (xm) side = 4;
  else if (ym) side = 6;

  OffMeshCon con{};
  con.pos[0] = aConnection.from.x, con.pos[1] = aConnection.from.z, con.pos[2] = aConnection.from.y;
  con.pos[3] = aConnection.to.x, con.pos[4] = aConnection.to.z, con.pos[5] = aConnection.to.y;
  con.radius = aConnection.radius;
  con.poly = static_cast<uint16_t>(aTile.polys.size() - 1);
  con.flags = aConnection.twoWay ? 1 : 0;
  con.side = side;
  con.id = aConnection.id;
  aTile.offMeshCons.push_back(con);

  const float low = std::min(aConnection.from.z, aConnection.to.z), high = std::max(aConnection.from.z, aConnection.to.z);
  aTile.header.bmin[1] = std::min(aTile.header.bmin[1], low - 2.0F);
  aTile.header.bmax[1] = std::max(aTile.header.bmax[1], high + 2.0F);
}

} // namespace navtile
