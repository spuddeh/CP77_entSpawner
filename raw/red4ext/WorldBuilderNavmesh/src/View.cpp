// The live navmesh round a point, sorted into groups a viewer can draw.
#include "View.hpp"

#include "Engine.hpp"
#include "LiveTiles.hpp"
#include "tile/Tile.hpp"

#include <algorithm>
#include <cmath>
#include <cstdio>
#include <map>
#include <numeric>
#include <set>
#include <unordered_map>

namespace View {

namespace {

constexpr float kTileSize = 32.4F;
constexpr int kMaxLayers = 32;
constexpr uint32_t kNullLink = 0xFFFFFFFF;

// Lines and fills sit this far above the surface they outline.
constexpr float kLift = 0.03F;

struct Seen {
  Engine::LiveTile tile;
  uint32_t poly;
  int group = -1;
};

P3 Game(const navtile::Vert &aV, float aLift = kLift) { return {aV.x, aV.y, aV.up + aLift}; }

uint64_t Key(const Engine::LiveTile &aTile, uint32_t aPoly) {
  return (reinterpret_cast<uint64_t>(aTile.tile) << 20) ^ aPoly;
}

struct UnionFind {
  std::vector<int> parent;
  explicit UnionFind(size_t aSize) : parent(aSize) { std::iota(parent.begin(), parent.end(), 0); }
  int Find(int aX) {
    while (parent[static_cast<size_t>(aX)] != aX) {
      parent[static_cast<size_t>(aX)] = parent[static_cast<size_t>(parent[static_cast<size_t>(aX)])];
      aX = parent[static_cast<size_t>(aX)];
    }
    return aX;
  }
  void Join(int aA, int aB) { parent[static_cast<size_t>(Find(aA))] = Find(aB); }
};

std::string TileName(const navtile::Header &aH) {
  char text[48];
  snprintf(text, sizeof(text), "%d,%d,%d", aH.x, aH.y, aH.layer);
  return text;
}

// Whether a point lies inside a triangle seen from above.
bool Inside(const navtile::Vert &aA, const navtile::Vert &aB, const navtile::Vert &aC, float aX, float aY) {
  const auto side = [&](const navtile::Vert &p, const navtile::Vert &q) {
    return (q.x - p.x) * (aY - p.y) - (q.y - p.y) * (aX - p.x);
  };
  const float d0 = side(aA, aB), d1 = side(aB, aC), d2 = side(aC, aA);
  return !((d0 < 0 || d1 < 0 || d2 < 0) && (d0 > 0 || d1 > 0 || d2 > 0));
}

constexpr int kCrouchable = 2, kDrones = 16;

// Whether only the player's GPS goes over a polygon.
bool Crawl(const Engine::LiveTile &aTile, uint32_t aPoly) { return aTile.Polys()[aPoly].Area() == kCrouchable; }

// Every ground polygon in range, where each sits in the list, and the tiles they are in. With
// aPeople the layers drones fly along are left out.
void Gather(const void *aNavmesh, const P3 &aCenter, float aRadius, float aHeight, bool aPeople, std::vector<Seen> &aSeen,
            std::unordered_map<uint64_t, int> &aIndex, std::vector<Engine::LiveTile> &aTiles) {
  const int tx0 = static_cast<int>(std::floor((aCenter.x - aRadius) / kTileSize));
  const int tx1 = static_cast<int>(std::floor((aCenter.x + aRadius) / kTileSize));
  const int ty0 = static_cast<int>(std::floor((aCenter.y - aRadius) / kTileSize));
  const int ty1 = static_cast<int>(std::floor((aCenter.y + aRadius) / kTileSize));
  const float r2 = aRadius * aRadius;

  for (int ty = ty0; ty <= ty1; ++ty) {
    for (int tx = tx0; tx <= tx1; ++tx) {
      Engine::LiveTile found[kMaxLayers];
      const int n = Engine::TilesAt(aNavmesh, tx, ty, found, kMaxLayers);
      for (int t = 0; t < n; ++t) {
        const Engine::LiveTile &tile = found[t];
        if (!tile || !tile.Polys() || !tile.Verts()) {
          continue;
        }
        const navtile::Header &h = *tile.Header();
        bool any = false;
        for (int32_t i = 0; i < h.polyCount; ++i) {
          const navtile::Poly &p = tile.Polys()[i];
          if (p.Type() == 1 || (aPeople && p.Area() == kDrones) || p.vertCount != 3) {
            continue;
          }
          bool isNear = false;
          for (int j = 0; j < 3 && !isNear; ++j) {
            if (p.verts[j] >= h.vertCount) {
              break;
            }
            const navtile::Vert &v = tile.Verts()[p.verts[j]];
            const float dx = v.x - aCenter.x, dy = v.y - aCenter.y;
            isNear = dx * dx + dy * dy <= r2 && std::fabs(v.up - aCenter.z) <= aHeight;
          }
          if (isNear) {
            aIndex[Key(tile, static_cast<uint32_t>(i))] = static_cast<int>(aSeen.size());
            aSeen.push_back({tile, static_cast<uint32_t>(i)});
            any = true;
          }
        }
        if (any) {
          aTiles.push_back(tile);
        }
      }
    }
  }
}

// Joins polygons with any link between them, off-mesh connections included. With aPeople, not over
// ground only the player's GPS takes.
void JoinIslands(const void *aNavmesh, const std::vector<Seen> &aSeen, const std::unordered_map<uint64_t, int> &aIndex, bool aPeople,
                 UnionFind &aIslands) {
  for (size_t s = 0; s < aSeen.size(); ++s) {
    const Engine::LiveTile &tile = aSeen[s].tile;
    // A walk over this polygon's links, and over the far side of any off-mesh connection it meets.
    std::vector<std::pair<Engine::LiveTile, uint32_t>> from = {{tile, aSeen[s].poly}};
    for (size_t f = 0; f < from.size() && f < 8; ++f) {
      const Engine::LiveTile ft = from[f].first; // a copy: the list grows below
      const navtile::Header &fh = *ft.Header();
      uint32_t link = ft.Polys()[from[f].second].firstLink;
      for (int guard = 0; link != kNullLink && link < static_cast<uint32_t>(fh.maxLinkCount) && guard < 64; ++guard) {
        const navtile::Link &l = ft.Links()[link];
        link = l.next;
        uint32_t poly = 0;
        const Engine::LiveTile to = Engine::TileByRef(aNavmesh, l.ref, poly);
        if (!to || poly >= static_cast<uint32_t>(to.Header()->polyCount)) {
          continue;
        }
        if (to.Polys()[poly].Type() == 1) {
          if (f == 0) {
            from.push_back({to, poly}); // cross the connection: its other links are where it lands
          }
          continue;
        }
        const auto it = aIndex.find(Key(to, poly));
        if (it != aIndex.end() && !(aPeople && (Crawl(tile, aSeen[s].poly) || Crawl(to, poly)))) {
          aIslands.Join(static_cast<int>(s), it->second);
        }
      }
    }
  }
}

} // namespace

Build Make(const P3 &aCenter, float aRadius, float aHeight, int aAgent, Mode aMode, const P3 &aEye, float aBias) {
  Build out;
  // Read before the navigation lock is taken: LiveTiles takes its own lock first, then that one.
  const std::set<const uint8_t *> owned = LiveTiles::OwnedBuffers();
  Engine::SharedLock lock;
  const void *navmesh = lock.Held() ? Engine::Navmesh(aAgent) : nullptr;
  if (!navmesh) {
    out.summary = "no navmesh: no world is loaded";
    return out;
  }
  aRadius = std::clamp(aRadius, 1.0F, 150.0F);
  const float r2 = aRadius * aRadius;

  std::vector<Seen> seen;
  std::unordered_map<uint64_t, int> index;
  std::vector<Engine::LiveTile> tiles;
  Gather(navmesh, aCenter, aRadius, aHeight, false, seen, index, tiles);

  UnionFind islands(seen.size());
  if (aMode == Mode::Island) {
    JoinIslands(navmesh, seen, index, false, islands);
  }

  // Sort into groups.
  std::map<std::string, int> groupOf;
  std::map<int, int> islandSize;
  if (aMode == Mode::Island) {
    for (size_t s = 0; s < seen.size(); ++s) {
      ++islandSize[islands.Find(static_cast<int>(s))];
    }
  }
  // Islands are named by size: island:1 is the largest.
  std::map<int, int> islandRank;
  {
    std::vector<std::pair<int, int>> bySize(islandSize.begin(), islandSize.end());
    std::sort(bySize.begin(), bySize.end(), [](const auto &a, const auto &b) { return a.second > b.second; });
    for (size_t i = 0; i < bySize.size(); ++i) {
      islandRank[bySize[i].first] = static_cast<int>(i) + 1;
    }
  }
  for (size_t s = 0; s < seen.size(); ++s) {
    const Engine::LiveTile &tile = seen[s].tile;
    const navtile::Header &h = *tile.Header();
    const navtile::Poly &p = tile.Polys()[seen[s].poly];
    const bool tool = (owned.count(tile.Data()) != 0);
    std::string key;
    switch (aMode) {
    case Mode::Area:
      key = "area:" + std::to_string(p.Area());
      break;
    case Mode::Layer:
      key = tool ? "tool:" + std::to_string(h.layer) : "layer:" + std::to_string(h.layer);
      break;
    case Mode::Tile:
      key = "tile:" + TileName(h);
      break;
    case Mode::Island:
      key = "island:" + std::to_string(islandRank[islands.Find(static_cast<int>(s))]);
      break;
    }
    auto it = groupOf.find(key);
    if (it == groupOf.end()) {
      it = groupOf.emplace(key, static_cast<int>(out.groups.size())).first;
      out.groups.push_back({key});
    }
    seen[s].group = it->second;
    Group &g = out.groups[static_cast<size_t>(it->second)];
    ++g.polys;
    const navtile::Vert *v[3];
    bool sound = true;
    for (int j = 0; j < 3; ++j) {
      sound = sound && p.verts[j] < h.vertCount;
      v[j] = &tile.Verts()[sound ? p.verts[j] : 0];
    }
    if (!sound) {
      continue;
    }
    for (int j = 0; j < 3; ++j) {
      g.fill.push_back(Game(*v[j], kLift / 2));
      const uint16_t nei = p.neis[j];
      const bool shared = nei != 0;
      // An edge two polygons of one tile share is drawn from the lower index only.
      if (shared && !(nei & navtile::kExtLink) && static_cast<uint32_t>(nei - 1) < seen[s].poly) {
        continue;
      }
      auto &lines = shared ? g.inner : g.outer;
      lines.push_back(Game(*v[j]));
      lines.push_back(Game(*v[(j + 1) % 3]));
    }
  }

  // Tile labels, at the middle of what was read of each tile.
  for (const Engine::LiveTile &tile : tiles) {
    const navtile::Header &h = *tile.Header();
    double x = 0, y = 0, z = 0;
    int n = 0;
    for (const Seen &s : seen) {
      if (s.tile.tile == tile.tile) {
        const navtile::Vert &v = tile.Verts()[tile.Polys()[s.poly].verts[0]];
        x += v.x, y += v.y, z += v.up;
        ++n;
      }
    }
    if (n == 0) {
      continue;
    }
    out.labels.push_back({static_cast<float>(x / n), static_cast<float>(y / n), static_cast<float>(z / n) + 1.5F});
    char text[96];
    snprintf(text, sizeof(text), "tile %d, %d  layer %d  %s  %d polys", h.x, h.y, h.layer,
             (owned.count(tile.Data()) != 0) ? "tool" : "game", h.polyCount);
    out.labelTexts.emplace_back(text);
  }

  // Off-mesh connections of the tiles in range.
  for (const Engine::LiveTile &tile : tiles) {
    const navtile::Header &h = *tile.Header();
    for (int32_t i = 0; i < h.offMeshConCount; ++i) {
      const navtile::OffMeshCon &c = tile.OffMeshCons()[i];
      const float dx = c.pos[0] - aCenter.x, dy = c.pos[2] - aCenter.y;
      if (dx * dx + dy * dy > r2 || std::fabs(c.pos[1] - aCenter.z) > aHeight || c.poly >= h.polyCount) {
        continue;
      }
      const navtile::Poly &p = tile.Polys()[c.poly];
      out.links.push_back({c.pos[0], c.pos[2], c.pos[1] + kLift});
      out.links.push_back({c.pos[3], c.pos[5], c.pos[4] + kLift});
      char text[128];
      snprintf(text, sizeof(text), "%s  area %d  flags %d  radius %.1f  tile %s%s", (c.flags & 1) ? "two-way" : "one-way",
               p.Area(), p.flags, c.radius, TileName(h).c_str(), p.flags == 0 ? "  off" : "");
      out.linkTexts.emplace_back(text);
    }
  }

  if (aBias > 0.0F) {
    const auto toEye = [&](std::vector<P3> &aPoints) {
      for (P3 &p : aPoints) {
        const float dx = aEye.x - p.x, dy = aEye.y - p.y, dz = aEye.z - p.z;
        const float dist = std::sqrt(dx * dx + dy * dy + dz * dz);
        if (dist < 0.05F) {
          continue;
        }
        const float move = std::max(0.01F, aBias * dist) / dist;
        p.x += dx * move, p.y += dy * move, p.z += dz * move;
      }
    };
    for (Group &g : out.groups) {
      toEye(g.outer);
      toEye(g.inner);
      toEye(g.fill);
    }
  }

  char text[160];
  snprintf(text, sizeof(text), "ok %zu tiles, %zu polygons, %zu groups, %zu links", tiles.size(), seen.size(),
           out.groups.size(), out.links.size() / 2);
  out.summary = text;
  return out;
}

std::vector<float> Islands(const std::vector<P3> &aPoints, const P3 &aCenter, float aRadius, float aReach, int aAgent) {
  std::vector<float> out(aPoints.size() * 2 + 1, 0.0F);
  for (size_t n = 0; n < aPoints.size(); ++n) {
    out[n * 2 + 1] = -1.0F;
  }
  Engine::SharedLock lock;
  const void *navmesh = lock.Held() ? Engine::Navmesh(aAgent) : nullptr;
  if (!navmesh) {
    return out;
  }
  std::vector<Seen> seen;
  std::unordered_map<uint64_t, int> index;
  std::vector<Engine::LiveTile> tiles;
  Gather(navmesh, aCenter, std::clamp(aRadius, 1.0F, 300.0F), 1000.0F, true, seen, index, tiles);
  UnionFind islands(seen.size());
  JoinIslands(navmesh, seen, index, true, islands);

  // How big each island is, and which polygons each square of the plan holds.
  constexpr float kSquare = 4.0F;
  const auto square = [](float aX) { return static_cast<int>(std::floor(aX / kSquare)); };
  std::vector<float> size(seen.size(), 0.0F);
  std::map<std::pair<int, int>, std::vector<int>> at;
  for (size_t s = 0; s < seen.size(); ++s) {
    const navtile::Header &h = *seen[s].tile.Header();
    const navtile::Poly &p = seen[s].tile.Polys()[seen[s].poly];
    if (p.verts[0] >= h.vertCount || p.verts[1] >= h.vertCount || p.verts[2] >= h.vertCount) {
      continue;
    }
    const navtile::Vert *verts = seen[s].tile.Verts();
    const navtile::Vert &a = verts[p.verts[0]], &b = verts[p.verts[1]], &c = verts[p.verts[2]];
    float &total = size[static_cast<size_t>(islands.Find(static_cast<int>(s)))];
    total += std::fabs((b.x - a.x) * (c.y - a.y) - (c.x - a.x) * (b.y - a.y)) / 2;
    out.back() = std::max(out.back(), total);
    for (int x = square(std::min({a.x, b.x, c.x})); x <= square(std::max({a.x, b.x, c.x})); ++x) {
      for (int y = square(std::min({a.y, b.y, c.y})); y <= square(std::max({a.y, b.y, c.y})); ++y) {
        at[{x, y}].push_back(static_cast<int>(s));
      }
    }
  }

  for (size_t n = 0; n < aPoints.size(); ++n) {
    const P3 &p = aPoints[n];
    const auto here = at.find({square(p.x), square(p.y)});
    if (here == at.end()) {
      continue;
    }
    float best = aReach;
    for (const int s : here->second) {
      const Seen &polygon = seen[static_cast<size_t>(s)];
      const navtile::Poly &poly = polygon.tile.Polys()[polygon.poly];
      const navtile::Vert *verts = polygon.tile.Verts();
      const navtile::Vert &a = verts[poly.verts[0]], &b = verts[poly.verts[1]], &c = verts[poly.verts[2]];
      if (!Inside(a, b, c, p.x, p.y)) {
        continue;
      }
      const float area = (b.x - a.x) * (c.y - a.y) - (c.x - a.x) * (b.y - a.y);
      if (std::fabs(area) < 1e-6F) {
        continue;
      }
      const float u = ((p.x - a.x) * (c.y - a.y) - (c.x - a.x) * (p.y - a.y)) / area;
      const float v = ((b.x - a.x) * (p.y - a.y) - (p.x - a.x) * (b.y - a.y)) / area;
      const float off = std::fabs(a.up + u * (b.up - a.up) + v * (c.up - a.up) - p.z);
      if (off <= best) {
        best = off;
        const int island = islands.Find(s);
        out[n * 2] = size[static_cast<size_t>(island)];
        out[n * 2 + 1] = static_cast<float>(island);
      }
    }
  }
  return out;
}

std::vector<float> Heights(const std::vector<P3> &aPoints, int aAgent) {
  std::vector<float> out(aPoints.size() * 2, kNoHeight);
  Engine::SharedLock lock;
  const void *navmesh = lock.Held() ? Engine::Navmesh(aAgent) : nullptr;
  if (!navmesh) {
    return out;
  }
  // A tile's ground, by the metre its triangles are in.
  struct Ground {
    struct T {
      navtile::Vert a, b, c;
      uint8_t area;
    };
    std::vector<T> tris;
    std::map<std::pair<int, int>, std::vector<int>> at;
  };
  std::map<std::pair<int, int>, Ground> tiles;
  for (size_t n = 0; n < aPoints.size(); ++n) {
    const P3 &p = aPoints[n];
    const std::pair<int, int> key = {static_cast<int>(std::floor(p.x / kTileSize)), static_cast<int>(std::floor(p.y / kTileSize))};
    auto there = tiles.find(key);
    if (there == tiles.end()) {
      there = tiles.emplace(key, Ground{}).first;
      Ground &ground = there->second;
      Engine::LiveTile found[kMaxLayers];
      const int count = Engine::TilesAt(navmesh, key.first, key.second, found, kMaxLayers);
      for (int t = 0; t < count; ++t) {
        const Engine::LiveTile &tile = found[t];
        if (!tile || !tile.Polys() || !tile.Verts()) {
          continue;
        }
        const navtile::Header &h = *tile.Header();
        for (int32_t i = 0; i < h.polyCount; ++i) {
          const navtile::Poly &poly = tile.Polys()[i];
          if (poly.Type() == 1 || poly.vertCount != 3 || poly.verts[0] >= h.vertCount || poly.verts[1] >= h.vertCount ||
              poly.verts[2] >= h.vertCount) {
            continue;
          }
          const navtile::Vert &a = tile.Verts()[poly.verts[0]], &b = tile.Verts()[poly.verts[1]], &c = tile.Verts()[poly.verts[2]];
          const int index = static_cast<int>(ground.tris.size());
          ground.tris.push_back({a, b, c, static_cast<uint8_t>(poly.Area())});
          const int x0 = static_cast<int>(std::floor(std::min({a.x, b.x, c.x}))), x1 = static_cast<int>(std::floor(std::max({a.x, b.x, c.x})));
          const int y0 = static_cast<int>(std::floor(std::min({a.y, b.y, c.y}))), y1 = static_cast<int>(std::floor(std::max({a.y, b.y, c.y})));
          for (int x = x0; x <= x1; ++x) {
            for (int y = y0; y <= y1; ++y) {
              ground.at[{x, y}].push_back(index);
            }
          }
        }
      }
    }
    const Ground &ground = there->second;
    const auto here = ground.at.find({static_cast<int>(std::floor(p.x)), static_cast<int>(std::floor(p.y))});
    if (here == ground.at.end()) {
      continue;
    }
    float best = 2.0F;
    for (const int i : here->second) {
      const Ground::T &t = ground.tris[static_cast<size_t>(i)];
      if (!Inside(t.a, t.b, t.c, p.x, p.y)) {
        continue;
      }
      const float nx = (t.b.y - t.a.y) * (t.c.up - t.a.up) - (t.b.up - t.a.up) * (t.c.y - t.a.y);
      const float ny = (t.b.up - t.a.up) * (t.c.x - t.a.x) - (t.b.x - t.a.x) * (t.c.up - t.a.up);
      const float nz = (t.b.x - t.a.x) * (t.c.y - t.a.y) - (t.b.y - t.a.y) * (t.c.x - t.a.x);
      const float height = std::fabs(nz) < 1e-6F ? (t.a.up + t.b.up + t.c.up) / 3.0F : t.a.up - (nx * (p.x - t.a.x) + ny * (p.y - t.a.y)) / nz;
      const float off = std::fabs(height - p.z);
      if (off < best) {
        best = off;
        out[n * 2] = height, out[n * 2 + 1] = static_cast<float>(t.area);
      }
    }
  }
  return out;
}

std::vector<P3> Border(const P3 &aCenter, float aRadius, float aHeight, int aAgent) {
  std::vector<P3> out;
  Engine::SharedLock lock;
  const void *navmesh = lock.Held() ? Engine::Navmesh(aAgent) : nullptr;
  if (!navmesh) {
    return out;
  }
  const int x0 = static_cast<int>(std::floor((aCenter.x - aRadius) / kTileSize)), x1 = static_cast<int>(std::floor((aCenter.x + aRadius) / kTileSize));
  const int y0 = static_cast<int>(std::floor((aCenter.y - aRadius) / kTileSize)), y1 = static_cast<int>(std::floor((aCenter.y + aRadius) / kTileSize));
  for (int ty = y0; ty <= y1; ++ty) {
    for (int tx = x0; tx <= x1; ++tx) {
      Engine::LiveTile found[kMaxLayers];
      const int count = Engine::TilesAt(navmesh, tx, ty, found, kMaxLayers);
      for (int t = 0; t < count; ++t) {
        const Engine::LiveTile &tile = found[t];
        if (!tile || !tile.Polys() || !tile.Verts()) {
          continue;
        }
        const navtile::Header &h = *tile.Header();
        for (int32_t i = 0; i < h.polyCount; ++i) {
          const navtile::Poly &poly = tile.Polys()[i];
          for (int j = 0; poly.Type() != 1 && poly.vertCount == 3 && j < 3; ++j) {
            const uint16_t va = poly.verts[j], vb = poly.verts[(j + 1) % 3];
            if (poly.neis[j] != 0 || va >= h.vertCount || vb >= h.vertCount) {
              continue;
            }
            const P3 a = Game(tile.Verts()[va], 0), b = Game(tile.Verts()[vb], 0);
            // The edge's nearest point to the middle, on plan.
            const float ex = b.x - a.x, ey = b.y - a.y, length2 = ex * ex + ey * ey;
            const float along = length2 > 0 ? std::clamp(((aCenter.x - a.x) * ex + (aCenter.y - a.y) * ey) / length2, 0.0F, 1.0F) : 0;
            const float dx = a.x + ex * along - aCenter.x, dy = a.y + ey * along - aCenter.y;
            if (dx * dx + dy * dy <= aRadius * aRadius && std::fabs(a.z - aCenter.z) <= aHeight) {
              out.push_back(a);
              out.push_back(b);
            }
          }
        }
      }
    }
  }
  return out;
}

std::string LinkNear(const P3 &aPoint, float aRadius, int aArea, int aAgent) {
  Engine::SharedLock lock;
  const void *navmesh = lock.Held() ? Engine::Navmesh(aAgent) : nullptr;
  if (!navmesh) {
    return "none";
  }
  float best = aRadius;
  std::string out = "none";
  const int x0 = static_cast<int>(std::floor((aPoint.x - aRadius) / kTileSize)), x1 = static_cast<int>(std::floor((aPoint.x + aRadius) / kTileSize));
  const int y0 = static_cast<int>(std::floor((aPoint.y - aRadius) / kTileSize)), y1 = static_cast<int>(std::floor((aPoint.y + aRadius) / kTileSize));
  for (int ty = y0; ty <= y1; ++ty) {
    for (int tx = x0; tx <= x1; ++tx) {
      Engine::LiveTile found[kMaxLayers];
      const int n = Engine::TilesAt(navmesh, tx, ty, found, kMaxLayers);
      for (int t = 0; t < n; ++t) {
        const Engine::LiveTile &tile = found[t];
        if (!tile || !tile.Polys() || !tile.OffMeshCons()) {
          continue;
        }
        const navtile::Header &h = *tile.Header();
        for (int32_t i = 0; i < h.offMeshConCount; ++i) {
          const navtile::OffMeshCon &c = tile.OffMeshCons()[i];
          if (c.poly >= h.polyCount) {
            continue;
          }
          const navtile::Poly &p = tile.Polys()[c.poly];
          const float dx = (c.pos[0] + c.pos[3]) / 2 - aPoint.x, dy = (c.pos[2] + c.pos[5]) / 2 - aPoint.y;
          const float dz = (c.pos[1] + c.pos[4]) / 2 - aPoint.z, off = std::sqrt(dx * dx + dy * dy);
          if ((aArea >= 0 && p.Area() != aArea) || std::fabs(dz) > 1.5F || off > best) {
            continue;
          }
          best = off;
          char text[120];
          snprintf(text, sizeof(text), "area %d  flags %d  id %llu", p.Area(), p.flags, static_cast<unsigned long long>(c.id));
          out = text;
        }
      }
    }
  }
  return out;
}

std::vector<std::string> LinksNear(const P3 &aPoint, float aRadius, int aAgent) {
  Engine::SharedLock lock;
  const void *navmesh = lock.Held() ? Engine::Navmesh(aAgent) : nullptr;
  if (!navmesh) {
    return {};
  }
  std::vector<std::pair<float, std::string>> found;
  // A link is kept in the tile it starts in, and may reach into the next one.
  const int cx = static_cast<int>(std::floor(aPoint.x / kTileSize)), cy = static_cast<int>(std::floor(aPoint.y / kTileSize));
  for (int ty = cy - 1; ty <= cy + 1; ++ty) {
    for (int tx = cx - 1; tx <= cx + 1; ++tx) {
      Engine::LiveTile tiles[kMaxLayers];
      const int n = Engine::TilesAt(navmesh, tx, ty, tiles, kMaxLayers);
      for (int t = 0; t < n; ++t) {
        const Engine::LiveTile &tile = tiles[t];
        if (!tile || !tile.Polys() || !tile.OffMeshCons() || tile.Header()->layer != 0) {
          continue;
        }
        const navtile::Header &h = *tile.Header();
        for (int32_t i = 0; i < h.offMeshConCount; ++i) {
          const navtile::OffMeshCon &c = tile.OffMeshCons()[i];
          if (c.poly >= h.polyCount) {
            continue;
          }
          const P3 from{c.pos[0], c.pos[2], c.pos[1]}, to{c.pos[3], c.pos[5], c.pos[4]};
          const float ex = to.x - from.x, ey = to.y - from.y, ez = to.z - from.z;
          const float length = ex * ex + ey * ey + ez * ez;
          const float along = length > 0 ? ((aPoint.x - from.x) * ex + (aPoint.y - from.y) * ey + (aPoint.z - from.z) * ez) / length : 0.0F;
          const float at = std::clamp(along, 0.0F, 1.0F);
          const float dx = from.x + ex * at - aPoint.x, dy = from.y + ey * at - aPoint.y, dz = from.z + ez * at - aPoint.z;
          const float off = std::sqrt(dx * dx + dy * dy + dz * dz);
          if (off > aRadius) {
            continue;
          }
          char text[200];
          snprintf(text, sizeof(text), "%llu|%d|%d|%.3f|%.3f|%.3f|%.3f|%.3f|%.3f", static_cast<unsigned long long>(c.id),
                   tile.Polys()[c.poly].Area(), c.flags & 1, from.x, from.y, from.z, to.x, to.y, to.z);
          found.emplace_back(off, text);
        }
      }
    }
  }
  std::sort(found.begin(), found.end());
  std::vector<std::string> out;
  for (auto &entry : found) {
    out.push_back(std::move(entry.second));
  }
  return out;
}

std::string Probe(const P3 &aPoint, int aAgent) {
  const std::set<const uint8_t *> owned = LiveTiles::OwnedBuffers();
  Engine::SharedLock lock;
  const void *navmesh = lock.Held() ? Engine::Navmesh(aAgent) : nullptr;
  if (!navmesh) {
    return "no navmesh";
  }
  const int tx = static_cast<int>(std::floor(aPoint.x / kTileSize)), ty = static_cast<int>(std::floor(aPoint.y / kTileSize));
  Engine::LiveTile found[kMaxLayers];
  const int n = Engine::TilesAt(navmesh, tx, ty, found, kMaxLayers);
  float best = 2.0F; // the polygon nearest in height within this many metres
  std::string out = "none";
  for (int t = 0; t < n; ++t) {
    const Engine::LiveTile &tile = found[t];
    if (!tile || !tile.Polys() || !tile.Verts()) {
      continue;
    }
    const navtile::Header &h = *tile.Header();
    for (int32_t i = 0; i < h.polyCount; ++i) {
      const navtile::Poly &p = tile.Polys()[i];
      if (p.Type() == 1 || p.vertCount != 3 || p.verts[0] >= h.vertCount || p.verts[1] >= h.vertCount ||
          p.verts[2] >= h.vertCount) {
        continue;
      }
      const navtile::Vert &a = tile.Verts()[p.verts[0]], &b = tile.Verts()[p.verts[1]], &c = tile.Verts()[p.verts[2]];
      if (!Inside(a, b, c, aPoint.x, aPoint.y)) {
        continue;
      }
      // The triangle's height under the point, from its plane.
      const float nx = (b.y - a.y) * (c.up - a.up) - (b.up - a.up) * (c.y - a.y);
      const float ny = (b.up - a.up) * (c.x - a.x) - (b.x - a.x) * (c.up - a.up);
      const float nz = (b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x);
      const float height = std::fabs(nz) < 1e-6F ? (a.up + b.up + c.up) / 3.0F
                                                 : a.up - (nx * (aPoint.x - a.x) + ny * (aPoint.y - a.y)) / nz;
      const float off = std::fabs(height - aPoint.z);
      if (off < best) {
        best = off;
        char text[160];
        snprintf(text, sizeof(text), "tile %d, %d  layer %d  %s  poly %d  area %d  flags %d  type %d  height %.2f", h.x, h.y,
                 h.layer, (owned.count(tile.Data()) != 0) ? "tool" : "game", i, p.Area(), p.flags, p.Type(), height);
        out = text;
      }
    }
  }
  return out;
}

} // namespace View