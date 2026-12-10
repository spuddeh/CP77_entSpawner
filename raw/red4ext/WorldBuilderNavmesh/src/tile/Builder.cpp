// Turns authored floors, cut-outs and links into navmesh tiles.
#include "Builder.hpp"

#include <algorithm>
#include <array>
#include <cmath>
#include <cstdio>
#include <map>
#include <set>
#include <tuple>

namespace navbuild {

namespace {

using navtile::GamePoint;
using navtile::kCellSize;

struct P2 {
  double x, y;
};

// A floor's height everywhere on it: z = a * x + b * y + c.
struct Plane {
  double a = 0, b = 0, c = 0;
  double Z(const P2 &aP) const { return a * aP.x + b * aP.y + c; }
};

// Counter-clockwise seen from above. The tile stores the opposite winding.
struct Tri {
  P2 p[3];
  int floor; // index into the floors
};

using Poly = std::vector<P2>;

// Triangles and polygons smaller than this (square metres) are dropped.
constexpr double kMinArea = 1e-5;
// Positions closer than this (metres) are one vertex.
constexpr double kWeld = 1e-3;
// Vertices at one spot closer in height than this (metres) are one vertex: a step an agent
// climbs without a link, so the floors either side of a kerb are joined.
constexpr double kWeldHeight = 0.45;
// A floor is one plane. A corner further than this (metres) from it gets the user told.
constexpr double kMaxOffPlane = 0.15;
// Seams joined in one cell before giving up: each pass joins one.
constexpr int kSeamPasses = 1024;
// A vertex this close to an edge (metres) lies on it.
constexpr double kOnEdge = 1.5e-3;

double Cross(const P2 &aO, const P2 &aA, const P2 &aB) {
  return (aA.x - aO.x) * (aB.y - aO.y) - (aA.y - aO.y) * (aB.x - aO.x);
}

double SignedArea(const Poly &aPoly) {
  double sum = 0;
  for (size_t i = 0; i < aPoly.size(); ++i) {
    const P2 &a = aPoly[i], &b = aPoly[(i + 1) % aPoly.size()];
    sum += a.x * b.y - b.x * a.y;
  }
  return sum / 2;
}

P2 Centroid(const Poly &aPoly) {
  P2 c{0, 0};
  for (const P2 &p : aPoly) {
    c.x += p.x / static_cast<double>(aPoly.size());
    c.y += p.y / static_cast<double>(aPoly.size());
  }
  return c;
}

// The plane closest to the corners. A level floor comes out level whatever the corners' order.
Plane FitPlane(const std::vector<GamePoint> &aCorners) {
  double mx = 0, my = 0, mz = 0;
  const double n = static_cast<double>(aCorners.size());
  for (const GamePoint &p : aCorners) {
    mx += p.x / n, my += p.y / n, mz += p.z / n;
  }
  double sxx = 0, sxy = 0, syy = 0, sxz = 0, syz = 0;
  for (const GamePoint &p : aCorners) {
    const double dx = p.x - mx, dy = p.y - my, dz = p.z - mz;
    sxx += dx * dx, sxy += dx * dy, syy += dy * dy, sxz += dx * dz, syz += dy * dz;
  }
  Plane plane;
  const double det = sxx * syy - sxy * sxy;
  if (std::fabs(det) > 1e-9) {
    plane.a = (sxz * syy - syz * sxy) / det;
    plane.b = (syz * sxx - sxz * sxy) / det;
  }
  plane.c = mz - plane.a * mx - plane.b * my;
  return plane;
}

bool SegmentsCross(const P2 &aA, const P2 &aB, const P2 &aC, const P2 &aD) {
  const double d1 = Cross(aA, aB, aC), d2 = Cross(aA, aB, aD), d3 = Cross(aC, aD, aA), d4 = Cross(aC, aD, aB);
  return ((d1 > 0) != (d2 > 0)) && ((d3 > 0) != (d4 > 0)) && d1 != 0 && d2 != 0 && d3 != 0 && d4 != 0;
}

bool IsSimple(const Poly &aPoly) {
  const size_t n = aPoly.size();
  for (size_t i = 0; i < n; ++i) {
    for (size_t j = i + 2; j < n; ++j) {
      if (i == 0 && j == n - 1) {
        continue; // neighbours round the end
      }
      if (SegmentsCross(aPoly[i], aPoly[(i + 1) % n], aPoly[j], aPoly[(j + 1) % n])) {
        return false;
      }
    }
  }
  return true;
}

// Moves every edge of a counter-clockwise polygon inward by aDistance (outward when negative).
// False when the result is no longer a sound polygon: the shape is too narrow for the move.
bool Offset(const Poly &aPoly, double aDistance, Poly &aOut) {
  const size_t n = aPoly.size();
  aOut.clear();
  for (size_t i = 0; i < n; ++i) {
    const P2 &prev = aPoly[(i + n - 1) % n], &cur = aPoly[i], &next = aPoly[(i + 1) % n];
    double e1x = cur.x - prev.x, e1y = cur.y - prev.y, e2x = next.x - cur.x, e2y = next.y - cur.y;
    const double l1 = std::hypot(e1x, e1y), l2 = std::hypot(e2x, e2y);
    if (l1 < 1e-9 || l2 < 1e-9) {
      return false;
    }
    e1x /= l1, e1y /= l1, e2x /= l2, e2y /= l2;
    // Inward normals of the two edges that meet here.
    const double n1x = -e1y, n1y = e1x, n2x = -e2y, n2y = e2x;
    // Where the two moved edges meet. A very sharp corner is cut short, not sent far away.
    const double scale = aDistance / std::max(0.25, 1.0 + n1x * n2x + n1y * n2y);
    aOut.push_back({cur.x + (n1x + n2x) * scale, cur.y + (n1y + n2y) * scale});
  }
  const double before = SignedArea(aPoly), after = SignedArea(aOut);
  if (after <= kMinArea || !IsSimple(aOut)) {
    return false;
  }
  return aDistance > 0 ? after < before : after > before;
}

bool PointInTri(const P2 &aP, const P2 &aA, const P2 &aB, const P2 &aC) {
  return Cross(aA, aB, aP) >= 0 && Cross(aB, aC, aP) >= 0 && Cross(aC, aA, aP) >= 0;
}

// Cuts a simple counter-clockwise polygon into triangles. False when no ear can be found.
bool EarClip(const Poly &aPoly, std::vector<std::array<P2, 3>> &aOut) {
  std::vector<size_t> idx(aPoly.size());
  for (size_t i = 0; i < idx.size(); ++i) {
    idx[i] = i;
  }
  size_t guard = aPoly.size() * aPoly.size() + 8;
  while (idx.size() > 3 && guard-- > 0) {
    bool clipped = false;
    for (size_t i = 0; i < idx.size(); ++i) {
      const P2 &a = aPoly[idx[(i + idx.size() - 1) % idx.size()]], &b = aPoly[idx[i]], &c = aPoly[idx[(i + 1) % idx.size()]];
      if (Cross(a, b, c) <= 1e-12) {
        continue; // a reflex or straight corner is not an ear
      }
      bool empty = true;
      for (size_t j = 0; j < idx.size() && empty; ++j) {
        const P2 &p = aPoly[idx[j]];
        const bool corner = (&p == &a) || (&p == &b) || (&p == &c);
        empty = corner || !PointInTri(p, a, b, c);
      }
      if (!empty) {
        continue;
      }
      aOut.push_back({a, b, c});
      idx.erase(idx.begin() + static_cast<std::ptrdiff_t>(i));
      clipped = true;
      break;
    }
    if (!clipped) {
      return false;
    }
  }
  if (idx.size() == 3) {
    aOut.push_back({aPoly[idx[0]], aPoly[idx[1]], aPoly[idx[2]]});
  }
  return true;
}

// The part of a convex polygon on one side of the line through aA and aB: its left with aLeft.
Poly ClipHalf(const Poly &aPoly, const P2 &aA, const P2 &aB, bool aLeft) {
  Poly out;
  const double sign = aLeft ? 1.0 : -1.0;
  for (size_t i = 0; i < aPoly.size(); ++i) {
    const P2 &p = aPoly[i], &q = aPoly[(i + 1) % aPoly.size()];
    const double dp = sign * Cross(aA, aB, p), dq = sign * Cross(aA, aB, q);
    if (dp >= 0) {
      out.push_back(p);
    }
    if ((dp > 0 && dq < 0) || (dp < 0 && dq > 0)) {
      const double t = dp / (dp - dq);
      out.push_back({p.x + (q.x - p.x) * t, p.y + (q.y - p.y) * t});
    }
  }
  return out;
}

void Fan(const Poly &aPoly, int aFloor, std::vector<Tri> &aOut) {
  for (size_t i = 1; i + 1 < aPoly.size(); ++i) {
    if (Cross(aPoly[0], aPoly[i], aPoly[i + 1]) / 2 > kMinArea) {
      aOut.push_back({{aPoly[0], aPoly[i], aPoly[i + 1]}, aFloor});
    }
  }
}

// What is left of a triangle once a second triangle is taken out of it, when the two are on the
// same floor where they overlap. Appends the pieces (the whole triangle when nothing is taken).
void Subtract(const Tri &aTri, const P2 aCut[3], const Plane &aTriPlane, const Plane &aCutPlane, std::vector<Tri> &aOut) {
  const Poly whole = {aTri.p[0], aTri.p[1], aTri.p[2]};
  Poly overlap = whole;
  for (int k = 0; k < 3 && !overlap.empty(); ++k) {
    overlap = ClipHalf(overlap, aCut[k], aCut[(k + 1) % 3], true);
  }
  if (overlap.size() < 3 || SignedArea(overlap) < kMinArea) {
    aOut.push_back(aTri);
    return;
  }
  const P2 middle = Centroid(overlap);
  if (std::fabs(aTriPlane.Z(middle) - aCutPlane.Z(middle)) >= kSameFloorHeight) {
    aOut.push_back(aTri);
    return;
  }
  Poly rest = whole;
  for (int k = 0; k < 3 && rest.size() >= 3; ++k) {
    Fan(ClipHalf(rest, aCut[k], aCut[(k + 1) % 3], false), aTri.floor, aOut);
    rest = ClipHalf(rest, aCut[k], aCut[(k + 1) % 3], true);
  }
}

struct Floor {
  Plane plane;
  uint8_t areaId;
  std::vector<std::array<P2, 3>> tris;
};

// One cell's triangles while they are being joined up. A triangle's areaId is a polygon's areaAndType
// byte: one that came out of a game tile keeps its type, and new floor is type 0.
struct Cell {
  struct V {
    double x, y, z;
  };
  struct T {
    int v[3]; // counter-clockwise
    uint8_t areaId;
  };
  std::vector<V> verts;
  std::vector<T> tris;
  std::map<std::pair<long long, long long>, std::vector<int>> index;

  // Two floors that meet along an edge each give its corners their own plane's height. Within
  // kWeldHeight they are one vertex, and the floors are joined.
  int Vertex(double aX, double aY, double aZ) {
    auto &stack = index[{std::llround(aX / kWeld), std::llround(aY / kWeld)}];
    for (const int v : stack) {
      if (std::fabs(verts[v].z - aZ) <= kWeldHeight) {
        return v;
      }
    }
    verts.push_back({aX, aY, aZ});
    stack.push_back(static_cast<int>(verts.size()) - 1);
    return stack.back();
  }
};

using EdgeMap = std::map<std::pair<int, int>, int>;

EdgeMap Edges(const Cell &aCell) {
  EdgeMap edges;
  for (size_t t = 0; t < aCell.tris.size(); ++t) {
    for (int j = 0; j < 3; ++j) {
      edges[{aCell.tris[t].v[j], aCell.tris[t].v[(j + 1) % 3]}] = static_cast<int>(t);
    }
  }
  return edges;
}

// Where one triangle's corner lies part-way along another's edge, the two share no edge and the
// mesh has a seam NPCs cannot cross. This splits the longer edge's triangle at that corner until
// every shared stretch is a shared edge.
void JoinSeams(Cell &aCell) {
  for (int pass = 0; pass < kSeamPasses; ++pass) {
    const EdgeMap edges = Edges(aCell);
    bool changed = false;
    for (size_t t = 0; t < aCell.tris.size() && !changed; ++t) {
      for (int j = 0; j < 3 && !changed; ++j) {
        const int a = aCell.tris[t].v[j], b = aCell.tris[t].v[(j + 1) % 3], c = aCell.tris[t].v[(j + 2) % 3];
        if (edges.count({b, a})) {
          continue;
        }
        const Cell::V &va = aCell.verts[static_cast<size_t>(a)], &vb = aCell.verts[static_cast<size_t>(b)];
        const double ex = vb.x - va.x, ey = vb.y - va.y, len2 = ex * ex + ey * ey;
        for (size_t i = 0; i < aCell.verts.size(); ++i) {
          if (static_cast<int>(i) == a || static_cast<int>(i) == b || static_cast<int>(i) == c) {
            continue;
          }
          const Cell::V &v = aCell.verts[i];
          const double along = ((v.x - va.x) * ex + (v.y - va.y) * ey) / len2;
          if (along <= 1e-6 || along >= 1 - 1e-6) {
            continue;
          }
          const double off = std::fabs((v.x - va.x) * ey - (v.y - va.y) * ex) / std::sqrt(len2);
          if (off > kOnEdge || std::fabs(va.z + (vb.z - va.z) * along - v.z) > kWeldHeight) {
            continue;
          }
          const uint8_t areaId = aCell.tris[t].areaId;
          aCell.tris[t] = {{a, static_cast<int>(i), c}, areaId};
          aCell.tris.push_back({{static_cast<int>(i), b, c}, areaId});
          changed = true;
          break;
        }
      }
    }
    if (!changed) {
      return;
    }
  }
}

// The side of a cell a point lies beyond, as an off-mesh connection stores it, or 0xFF inside.
uint8_t SideOf(double aX, double aY, double aMinX, double aMinY) {
  const bool xp = aX >= aMinX + kCellSize, xm = aX < aMinX, yp = aY >= aMinY + kCellSize, ym = aY < aMinY;
  if (xp && yp) return 1;
  if (xm && yp) return 3;
  if (xm && ym) return 5;
  if (xp && ym) return 7;
  if (xp) return 0;
  if (yp) return 2;
  if (xm) return 4;
  if (ym) return 6;
  return 0xFF;
}

double DistanceToSegment(const P2 &aP, const P2 &aA, const P2 &aB) {
  const double ex = aB.x - aA.x, ey = aB.y - aA.y, len2 = ex * ex + ey * ey;
  const double t = len2 > 0 ? std::clamp(((aP.x - aA.x) * ex + (aP.y - aA.y) * ey) / len2, 0.0, 1.0) : 0.0;
  return std::hypot(aP.x - (aA.x + ex * t), aP.y - (aA.y + ey * t));
}

// Whether a point is on, or within aRadius of, the cell's floor at about its own height.
bool OnFloor(const Cell &aCell, const GamePoint &aPoint, double aRadius, double aClimb) {
  const P2 p{aPoint.x, aPoint.y};
  for (const Cell::T &t : aCell.tris) {
    const Cell::V &a = aCell.verts[static_cast<size_t>(t.v[0])], &b = aCell.verts[static_cast<size_t>(t.v[1])],
                  &c = aCell.verts[static_cast<size_t>(t.v[2])];
    if (std::fabs((a.z + b.z + c.z) / 3 - aPoint.z) > aClimb + 0.5) {
      continue;
    }
    const P2 pa{a.x, a.y}, pb{b.x, b.y}, pc{c.x, c.y};
    if (PointInTri(p, pa, pb, pc) || DistanceToSegment(p, pa, pb) <= aRadius || DistanceToSegment(p, pb, pc) <= aRadius ||
        DistanceToSegment(p, pc, pa) <= aRadius) {
      return true;
    }
  }
  return false;
}

} // namespace

// The flags the game gives a ground polygon, by its area: 4 on the drones area, 2 on area 2, 3 on
// every other.
uint16_t FlagsFor(uint8_t aAreaId) {
  return aAreaId == 16 ? 4 : aAreaId == 2 ? 2 : 3;
}

// Turns one cell's triangles into a tile: seams joined, neighbours and border portals found, the
// cell's links added, the derived blocks built. Appends the tile to the result, or an issue.
void EmitCell(const std::pair<int, int> &key, Cell &cell, const std::vector<Link> &aLinks, const Settings &aSettings, Result &result) {
  JoinSeams(cell);
  if (cell.tris.empty()) {
    return;
  }
  const double x0 = key.first * static_cast<double>(kCellSize), y0 = key.second * static_cast<double>(kCellSize);
  const double x1 = x0 + kCellSize, y1 = y0 + kCellSize;
  const std::vector<Link> &links = aLinks;
  if (cell.verts.size() + links.size() * 2 > 0xFFFF || cell.tris.size() + links.size() > 0x7FFF) {
    result.issues.push_back("The navmesh in cell " + std::to_string(key.first) + ", " + std::to_string(key.second) +
                            " has too many polygons for one tile and was left out.");
    return;
  }

  navtile::Tile tile;
  navtile::Header &h = tile.header;
  h.magic = navtile::kMagic;
  h.version = navtile::kVersion;
  h.x = key.first;
  h.y = key.second;
  h.walkableHeight = aSettings.agentHeight;
  h.walkableRadius = aSettings.agentRadius;
  h.walkableClimb = aSettings.agentClimb;
  h.bvQuantFactor = 10.0F;

  double low = cell.verts[0].z, high = low;
  for (const Cell::V &v : cell.verts) {
    tile.verts.push_back({static_cast<float>(v.x), static_cast<float>(v.z), static_cast<float>(v.y)});
    low = std::min(low, v.z), high = std::max(high, v.z);
  }

  const EdgeMap edges = Edges(cell);
  constexpr uint16_t kWalkable = 3;
  for (const Cell::T &t : cell.tris) {
    // What lies across the edge from aA to aB: a polygon (index + 1), a neighbouring cell, or nothing.
    const auto across = [&](int aA, int aB) -> uint16_t {
      const auto twin = edges.find({aB, aA});
      if (twin != edges.end()) {
        return static_cast<uint16_t>(twin->second + 1);
      }
      const Cell::V &a = cell.verts[static_cast<size_t>(aA)], &b = cell.verts[static_cast<size_t>(aB)];
      if (a.x == x1 && b.x == x1) return navtile::kExtLink | 0;
      if (a.y == y1 && b.y == y1) return navtile::kExtLink | 2;
      if (a.x == x0 && b.x == x0) return navtile::kExtLink | 4;
      if (a.y == y0 && b.y == y0) return navtile::kExtLink | 6;
      return 0;
    };
    // Stored clockwise: corners 0, 2, 1 of the counter-clockwise triangle.
    navtile::Poly p{};
    p.verts[0] = static_cast<uint16_t>(t.v[0]), p.verts[1] = static_cast<uint16_t>(t.v[2]), p.verts[2] = static_cast<uint16_t>(t.v[1]);
    p.neis[0] = across(t.v[2], t.v[0]);
    p.neis[1] = across(t.v[1], t.v[2]);
    p.neis[2] = across(t.v[0], t.v[1]);
    p.flags = FlagsFor(t.areaId & 0x3F);
    p.vertCount = 3;
    p.areaAndType = t.areaId;
    tile.polys.push_back(p);
  }

  const uint16_t ground = static_cast<uint16_t>(tile.polys.size());
  for (size_t i = 0; i < links.size(); ++i) {
    const Link &link = links[i];
    const uint16_t at = static_cast<uint16_t>(tile.verts.size());
    tile.verts.push_back({link.from.x, link.from.z, link.from.y});
    tile.verts.push_back({link.to.x, link.to.z, link.to.y});
    navtile::Poly p{};
    p.verts[0] = at, p.verts[1] = static_cast<uint16_t>(at + 1);
    p.flags = kWalkable;
    p.vertCount = 2;
    p.areaAndType = static_cast<uint8_t>((link.areaId & 0x3F) | (1 << 6));
    tile.polys.push_back(p);

    navtile::OffMeshCon con{};
    con.pos[0] = link.from.x, con.pos[1] = link.from.z, con.pos[2] = link.from.y;
    con.pos[3] = link.to.x, con.pos[4] = link.to.z, con.pos[5] = link.to.y;
    con.radius = link.radius;
    con.poly = static_cast<uint16_t>(ground + i);
    con.flags = link.twoWay ? 1 : 0;
    con.side = SideOf(link.to.x, link.to.y, x0, y0);
    con.id = link.id;
    tile.offMeshCons.push_back(con);
    low = std::min({low, static_cast<double>(link.from.z), static_cast<double>(link.to.z)});
    high = std::max({high, static_cast<double>(link.from.z), static_cast<double>(link.to.z)});
  }

  h.bmin[0] = static_cast<float>(x0), h.bmin[1] = static_cast<float>(low - 2), h.bmin[2] = static_cast<float>(y0);
  h.bmax[0] = static_cast<float>(x1), h.bmax[1] = static_cast<float>(high + 2), h.bmax[2] = static_cast<float>(y1);

  navtile::BuildDerived(tile);
  const std::string fault = navtile::Validate(tile);
  if (!fault.empty()) {
    result.issues.push_back("The tile for cell " + std::to_string(key.first) + ", " + std::to_string(key.second) +
                            " is not sound (" + fault + ") and was left out.");
    return;
  }
  result.polygons += ground;
  result.links += static_cast<int>(links.size());
  result.tiles.push_back(std::move(tile));
}

// The floors as triangles per cell: shrunk, cut by the cut-outs and by each other, split on the
// cell grid and welded. Appends an issue for each area that was left out or changed.
std::map<std::pair<int, int>, Cell> MakeCells(const std::vector<Area> &aAreas, const Settings &aSettings, Result &result) {

  // Outlines, counter-clockwise, with each one's plane.
  struct Outline {
    const Area *area;
    Poly poly;
    Plane plane;
  };
  std::vector<Outline> outlines;
  for (const Area &area : aAreas) {
    if (area.corners.size() < 3) {
      result.issues.push_back(area.name + " has fewer than three corners and was left out.");
      continue;
    }
    Outline o{&area, {}, FitPlane(area.corners)};
    double offPlane = 0;
    for (const GamePoint &p : area.corners) {
      o.poly.push_back({p.x, p.y});
      offPlane = std::max(offPlane, std::fabs(o.plane.Z({p.x, p.y}) - p.z));
    }
    if (offPlane > kMaxOffPlane) {
      char text[96];
      snprintf(text, sizeof(text), " is not flat: a corner is %.2f m off the plane the others make. Split it into flat pieces.", offPlane);
      result.issues.push_back(area.name + text);
    }
    if (SignedArea(o.poly) < 0) {
      std::reverse(o.poly.begin(), o.poly.end());
    }
    if (SignedArea(o.poly) < kMinArea || !IsSimple(o.poly)) {
      result.issues.push_back(area.name + " has an outline that crosses itself and was left out.");
      continue;
    }
    // With shrinkEdges a floor loses a strip the width of a person and a cut-out gains one, so
    // NPCs keep that far from the outline. Without it the outline is where NPC centres may go.
    if (area.shrinkEdges) {
      Poly moved;
      if (Offset(o.poly, area.cutOut ? -aSettings.agentRadius : aSettings.agentRadius, moved)) {
        o.poly = moved;
      } else if (!area.cutOut) {
        result.issues.push_back(area.name + " is too narrow to shrink its edges, so they were left where they are.");
      }
    }
    outlines.push_back(std::move(o));
  }

  // Cut-outs and floors as triangles.
  struct Cut {
    std::array<P2, 3> tri;
    Plane plane;
  };
  std::vector<Cut> cuts;
  std::vector<Floor> floors;
  for (const Outline &o : outlines) {
    std::vector<std::array<P2, 3>> tris;
    if (!EarClip(o.poly, tris)) {
      result.issues.push_back(o.area->name + " could not be cut into triangles and was left out.");
      continue;
    }
    if (o.area->cutOut) {
      for (const auto &t : tris) {
        cuts.push_back({t, o.plane});
      }
    } else {
      floors.push_back({o.plane, o.area->areaId, tris});
    }
  }

  // Each floor less the cut-outs and less every floor before it, so no ground is covered twice.
  std::vector<Tri> soup;
  for (size_t f = 0; f < floors.size(); ++f) {
    std::vector<Tri> current;
    for (const auto &t : floors[f].tris) {
      current.push_back({{t[0], t[1], t[2]}, static_cast<int>(f)});
    }
    const auto take = [&](const std::array<P2, 3> &aCut, const Plane &aPlane) {
      std::vector<Tri> next;
      for (const Tri &t : current) {
        Subtract(t, aCut.data(), floors[f].plane, aPlane, next);
      }
      current = std::move(next);
    };
    for (const Cut &cut : cuts) {
      take(cut.tri, cut.plane);
    }
    for (size_t e = 0; e < f; ++e) {
      for (const auto &t : floors[e].tris) {
        take(t, floors[e].plane);
      }
    }
    soup.insert(soup.end(), current.begin(), current.end());
  }

  // Split on the cell grid.
  std::map<std::pair<int, int>, Cell> cells;
  for (const Tri &tri : soup) {
    double minX = tri.p[0].x, maxX = minX, minY = tri.p[0].y, maxY = minY;
    for (const P2 &p : tri.p) {
      minX = std::min(minX, p.x), maxX = std::max(maxX, p.x), minY = std::min(minY, p.y), maxY = std::max(maxY, p.y);
    }
    const Floor &floor = floors[static_cast<size_t>(tri.floor)];
    for (int cy = static_cast<int>(std::floor(minY / kCellSize)); cy <= static_cast<int>(std::floor(maxY / kCellSize)); ++cy) {
      for (int cx = static_cast<int>(std::floor(minX / kCellSize)); cx <= static_cast<int>(std::floor(maxX / kCellSize)); ++cx) {
        const double x0 = cx * static_cast<double>(kCellSize), y0 = cy * static_cast<double>(kCellSize);
        const double x1 = x0 + kCellSize, y1 = y0 + kCellSize;
        const P2 box[4] = {{x0, y0}, {x1, y0}, {x1, y1}, {x0, y1}};
        Poly piece = {tri.p[0], tri.p[1], tri.p[2]};
        for (int k = 0; k < 4 && piece.size() >= 3; ++k) {
          piece = ClipHalf(piece, box[k], box[(k + 1) % 4], true);
        }
        if (piece.size() < 3) {
          continue;
        }
        Cell &cell = cells[{cx, cy}];
        std::vector<Tri> parts;
        Fan(piece, tri.floor, parts);
        for (const Tri &part : parts) {
          Cell::T t{};
          for (int j = 0; j < 3; ++j) {
            // A corner the clip put on a cell line is set exactly on it, so both cells agree.
            double x = part.p[j].x, y = part.p[j].y;
            if (std::fabs(x - x0) < kOnEdge) x = x0;
            if (std::fabs(x - x1) < kOnEdge) x = x1;
            if (std::fabs(y - y0) < kOnEdge) y = y0;
            if (std::fabs(y - y1) < kOnEdge) y = y1;
            t.v[j] = cell.Vertex(x, y, floor.plane.Z({x, y}));
          }
          t.areaId = floor.areaId;
          if (t.v[0] != t.v[1] && t.v[1] != t.v[2] && t.v[2] != t.v[0]) {
            cell.tris.push_back(t);
          }
        }
      }
    }
  }

  return cells;
}

Result Build(const std::vector<Area> &aAreas, const std::vector<Link> &aLinks, const Settings &aSettings,
             const std::set<std::pair<int, int>> *aSkip) {
  Result result;
  std::map<std::pair<int, int>, Cell> cells = MakeCells(aAreas, aSettings, result);
  if (aSkip) {
    for (const auto &key : *aSkip) {
      cells.erase(key);
    }
  }

  // Which tile each link starts in. A two-way link whose start is off the floor is turned round.
  std::map<std::pair<int, int>, std::vector<Link>> cellLinks;
  for (Link link : aLinks) {
    bool placed = false;
    for (int attempt = 0; attempt < (link.twoWay ? 2 : 1) && !placed; ++attempt) {
      const std::pair<int, int> key = {static_cast<int>(std::floor(link.from.x / kCellSize)),
                                       static_cast<int>(std::floor(link.from.y / kCellSize))};
      const auto it = cells.find(key);
      if (it != cells.end() && OnFloor(it->second, link.from, link.radius, aSettings.agentClimb)) {
        cellLinks[key].push_back(link);
        placed = true;
      } else {
        std::swap(link.from, link.to);
      }
    }
    if (!placed) {
      result.issues.push_back(link.name + (link.twoWay ? " has neither end on a navmesh area and was left out."
                                                       : " does not start on a navmesh area and was left out."));
    }
  }

  for (auto &[key, cell] : cells) {
    EmitCell(key, cell, cellLinks[key], aSettings, result);
  }
  return result;
}

// Turns an edited cell back into the tile it came from: built as a tile, then given the
// original's layer, agent sizes, bounds and links. Returns "" and replaces aTile, or why not.
std::string FinishEdited(navtile::Tile &aTile, Cell &cell, const Settings &aSettings) {
  const std::pair<int, int> key = {aTile.header.x, aTile.header.y};
  Result result;
  EmitCell(key, cell, {}, aSettings, result);
  if (result.tiles.empty()) {
    return result.issues.empty() ? "the cut tile could not be built" : result.issues[0];
  }
  navtile::Tile out = std::move(result.tiles[0]);
  out.header.layer = aTile.header.layer;
  out.header.userId = aTile.header.userId;
  out.header.walkableHeight = aTile.header.walkableHeight;
  out.header.walkableRadius = aTile.header.walkableRadius;
  out.header.walkableClimb = aTile.header.walkableClimb;
  out.header.bvQuantFactor = aTile.header.bvQuantFactor;
  for (int k = 0; k < 3; ++k) {
    out.header.bmin[k] = aTile.header.bmin[k];
    out.header.bmax[k] = aTile.header.bmax[k];
  }
  // The tile's links stay as they were.
  for (const navtile::OffMeshCon &con : aTile.offMeshCons) {
    const navtile::Poly &standIn = aTile.polys[con.poly];
    navtile::Connection link;
    link.from = {con.pos[0], con.pos[2], con.pos[1]};
    link.to = {con.pos[3], con.pos[5], con.pos[4]};
    link.radius = con.radius;
    link.twoWay = (con.flags & 1) != 0;
    link.areaId = standIn.Area();
    link.polyFlags = standIn.flags;
    link.id = con.id;
    navtile::AddConnection(out, link);
  }
  navtile::BuildDerived(out);
  const std::string fault = navtile::Validate(out);
  if (!fault.empty()) {
    return "the cut tile is not sound: " + fault;
  }
  aTile = std::move(out);
  return "";
}

// The tile's ground polygons as counter-clockwise triangles with their own planes, and their
// corners' own heights.
struct TileTri {
  Tri tri;
  Plane plane;
  double z[3];
  uint8_t areaId;
};
std::vector<TileTri> GroundOf(const navtile::Tile &aTile) {
  std::vector<TileTri> out;
  for (const navtile::Poly &p : aTile.polys) {
    if (p.Type() == 1 || p.vertCount != 3) {
      continue;
    }
    // Stored clockwise; the builder works counter-clockwise.
    const navtile::Vert *v[3] = {&aTile.verts[p.verts[0]], &aTile.verts[p.verts[2]], &aTile.verts[p.verts[1]]};
    TileTri t{};
    t.tri = Tri{{{v[0]->x, v[0]->y}, {v[1]->x, v[1]->y}, {v[2]->x, v[2]->y}}, 0};
    if (Cross(t.tri.p[0], t.tri.p[1], t.tri.p[2]) < 0) {
      std::swap(t.tri.p[1], t.tri.p[2]);
      std::swap(v[1], v[2]);
    }
    for (int j = 0; j < 3; ++j) {
      t.z[j] = v[j]->up;
    }
    const double ux = t.tri.p[1].x - t.tri.p[0].x, uy = t.tri.p[1].y - t.tri.p[0].y, uz = t.z[1] - t.z[0];
    const double wx = t.tri.p[2].x - t.tri.p[0].x, wy = t.tri.p[2].y - t.tri.p[0].y, wz = t.z[2] - t.z[0];
    const double det = ux * wy - uy * wx;
    if (std::fabs(det) > 1e-9) {
      t.plane.a = (uz * wy - uy * wz) / det;
      t.plane.b = (ux * wz - uz * wx) / det;
    }
    t.plane.c = t.z[0] - t.plane.a * t.tri.p[0].x - t.plane.b * t.tri.p[0].y;
    t.areaId = p.areaAndType;
    out.push_back(t);
  }
  return out;
}

std::string CutTile(navtile::Tile &aTile, const std::vector<Area> &aCuts, const Settings &aSettings, double &aRemoved) {
  struct Cut {
    std::array<P2, 3> tri;
    Plane plane;
  };
  std::vector<Cut> cuts;
  for (const Area &area : aCuts) {
    if (area.corners.size() < 3) {
      continue;
    }
    Poly poly;
    for (const GamePoint &p : area.corners) {
      poly.push_back({p.x, p.y});
    }
    if (SignedArea(poly) < 0) {
      std::reverse(poly.begin(), poly.end());
    }
    if (SignedArea(poly) < kMinArea || !IsSimple(poly)) {
      continue;
    }
    if (area.shrinkEdges) {
      Poly moved;
      if (Offset(poly, -aSettings.agentRadius, moved)) {
        poly = moved;
      }
    }
    std::vector<std::array<P2, 3>> tris;
    if (!EarClip(poly, tris)) {
      continue;
    }
    const Plane plane = FitPlane(area.corners);
    for (const auto &t : tris) {
      cuts.push_back({t, plane});
    }
  }
  if (cuts.empty()) {
    return "no cut-out with a usable outline";
  }

  const std::pair<int, int> key = {aTile.header.x, aTile.header.y};
  const double x0 = key.first * static_cast<double>(kCellSize), y0 = key.second * static_cast<double>(kCellSize);
  const double x1 = x0 + kCellSize, y1 = y0 + kCellSize;
  const auto areaOf = [](const P2 &a, const P2 &b, const P2 &c) { return std::fabs(Cross(a, b, c)) / 2; };

  Cell cell;
  double before = 0, after = 0;
  bool changed = false;
  for (const navtile::Poly &p : aTile.polys) {
    if (p.Type() == 1 || p.vertCount != 3) {
      continue;
    }
    // Stored clockwise; the builder works counter-clockwise.
    const navtile::Vert *v[3] = {&aTile.verts[p.verts[0]], &aTile.verts[p.verts[2]], &aTile.verts[p.verts[1]]};
    Tri tri{{{v[0]->x, v[0]->y}, {v[1]->x, v[1]->y}, {v[2]->x, v[2]->y}}, 0};
    if (Cross(tri.p[0], tri.p[1], tri.p[2]) < 0) {
      std::swap(tri.p[1], tri.p[2]);
      std::swap(v[1], v[2]);
    }
    before += areaOf(tri.p[0], tri.p[1], tri.p[2]);

    // The triangle's own plane, for the height of the corners a cut adds.
    Plane plane;
    const double ux = tri.p[1].x - tri.p[0].x, uy = tri.p[1].y - tri.p[0].y, uz = static_cast<double>(v[1]->up) - v[0]->up;
    const double wx = tri.p[2].x - tri.p[0].x, wy = tri.p[2].y - tri.p[0].y, wz = static_cast<double>(v[2]->up) - v[0]->up;
    const double det = ux * wy - uy * wx;
    if (std::fabs(det) > 1e-9) {
      plane.a = (uz * wy - uy * wz) / det;
      plane.b = (ux * wz - uz * wx) / det;
    }
    plane.c = v[0]->up - plane.a * tri.p[0].x - plane.b * tri.p[0].y;

    std::vector<Tri> current{tri};
    for (const Cut &cut : cuts) {
      std::vector<Tri> next;
      for (const Tri &t : current) {
        Subtract(t, cut.tri.data(), plane, cut.plane, next);
      }
      current = std::move(next);
    }
    const bool whole = current.size() == 1 && current[0].p[0].x == tri.p[0].x && current[0].p[0].y == tri.p[0].y &&
                       current[0].p[1].x == tri.p[1].x && current[0].p[1].y == tri.p[1].y && current[0].p[2].x == tri.p[2].x &&
                       current[0].p[2].y == tri.p[2].y;
    changed = changed || !whole;

    for (const Tri &piece : current) {
      if (areaOf(piece.p[0], piece.p[1], piece.p[2]) < kMinArea) {
        continue;
      }
      Cell::T t{};
      for (int j = 0; j < 3; ++j) {
        double x = piece.p[j].x, y = piece.p[j].y, z = plane.Z(piece.p[j]);
        // A corner the tile already had keeps its own height.
        for (int k = 0; k < 3; ++k) {
          if (std::fabs(x - tri.p[k].x) < 1e-9 && std::fabs(y - tri.p[k].y) < 1e-9) {
            z = v[k]->up;
          }
        }
        if (std::fabs(x - x0) < kOnEdge) x = x0;
        if (std::fabs(x - x1) < kOnEdge) x = x1;
        if (std::fabs(y - y0) < kOnEdge) y = y0;
        if (std::fabs(y - y1) < kOnEdge) y = y1;
        t.v[j] = cell.Vertex(x, y, z);
      }
      t.areaId = p.areaAndType;
      if (t.v[0] != t.v[1] && t.v[1] != t.v[2] && t.v[2] != t.v[0]) {
        cell.tris.push_back(t);
        after += areaOf(piece.p[0], piece.p[1], piece.p[2]);
      }
    }
  }
  if (!changed) {
    return "nothing to cut there";
  }
  if (cell.tris.empty()) {
    return "the cut would take all of this tile's floor, which is not supported";
  }

  const std::string fault = FinishEdited(aTile, cell, aSettings);
  if (!fault.empty()) {
    return fault;
  }
  aRemoved = before - after;
  return "";
}


std::map<std::pair<int, int>, std::vector<FloorTri>> FloorsByCell(const std::vector<Area> &aAreas, const Settings &aSettings,
                                                                  std::vector<std::string> &aIssues) {
  Result result;
  std::map<std::pair<int, int>, Cell> cells = MakeCells(aAreas, aSettings, result);
  aIssues.insert(aIssues.end(), result.issues.begin(), result.issues.end());
  std::map<std::pair<int, int>, std::vector<FloorTri>> out;
  for (const auto &[key, cell] : cells) {
    for (const Cell::T &t : cell.tris) {
      FloorTri tri{};
      for (int j = 0; j < 3; ++j) {
        const Cell::V &v = cell.verts[static_cast<size_t>(t.v[j])];
        tri.x[j] = v.x, tri.y[j] = v.y, tri.z[j] = v.z;
      }
      tri.areaId = t.areaId;
      out[key].push_back(tri);
    }
  }
  return out;
}

std::string MergeFloor(navtile::Tile &aTile, const std::vector<FloorTri> &aFloor, const Settings &aSettings, double &aAdded) {
  const double x0 = aTile.header.x * static_cast<double>(kCellSize), y0 = aTile.header.y * static_cast<double>(kCellSize);
  const double x1 = x0 + kCellSize, y1 = y0 + kCellSize;
  const auto areaOf = [](const P2 &a, const P2 &b, const P2 &c) { return std::fabs(Cross(a, b, c)) / 2; };
  const auto snap = [&](double &x, double &y) {
    if (std::fabs(x - x0) < kOnEdge) x = x0;
    if (std::fabs(x - x1) < kOnEdge) x = x1;
    if (std::fabs(y - y0) < kOnEdge) y = y0;
    if (std::fabs(y - y1) < kOnEdge) y = y1;
  };

  // The tile's own floor goes in first and untouched.
  const std::vector<TileTri> ground = GroundOf(aTile);
  Cell cell;
  for (const TileTri &g : ground) {
    Cell::T t{};
    for (int j = 0; j < 3; ++j) {
      double x = g.tri.p[j].x, y = g.tri.p[j].y;
      snap(x, y);
      t.v[j] = cell.Vertex(x, y, g.z[j]);
    }
    t.areaId = g.areaId;
    if (t.v[0] != t.v[1] && t.v[1] != t.v[2] && t.v[2] != t.v[0]) {
      cell.tris.push_back(t);
    }
  }

  // The new floor goes in only where the tile has none at its height, so no ground is covered twice.
  aAdded = 0;
  for (const FloorTri &f : aFloor) {
    Tri tri{{{f.x[0], f.y[0]}, {f.x[1], f.y[1]}, {f.x[2], f.y[2]}}, 0};
    double z[3] = {f.z[0], f.z[1], f.z[2]};
    if (Cross(tri.p[0], tri.p[1], tri.p[2]) < 0) {
      std::swap(tri.p[1], tri.p[2]);
      std::swap(z[1], z[2]);
    }
    Plane plane;
    const double ux = tri.p[1].x - tri.p[0].x, uy = tri.p[1].y - tri.p[0].y, uz = z[1] - z[0];
    const double wx = tri.p[2].x - tri.p[0].x, wy = tri.p[2].y - tri.p[0].y, wz = z[2] - z[0];
    const double det = ux * wy - uy * wx;
    if (std::fabs(det) > 1e-9) {
      plane.a = (uz * wy - uy * wz) / det;
      plane.b = (ux * wz - uz * wx) / det;
    }
    plane.c = z[0] - plane.a * tri.p[0].x - plane.b * tri.p[0].y;

    double minX = std::min({tri.p[0].x, tri.p[1].x, tri.p[2].x}), maxX = std::max({tri.p[0].x, tri.p[1].x, tri.p[2].x});
    double minY = std::min({tri.p[0].y, tri.p[1].y, tri.p[2].y}), maxY = std::max({tri.p[0].y, tri.p[1].y, tri.p[2].y});
    std::vector<Tri> current{tri};
    for (const TileTri &g : ground) {
      const double gMinX = std::min({g.tri.p[0].x, g.tri.p[1].x, g.tri.p[2].x}), gMaxX = std::max({g.tri.p[0].x, g.tri.p[1].x, g.tri.p[2].x});
      const double gMinY = std::min({g.tri.p[0].y, g.tri.p[1].y, g.tri.p[2].y}), gMaxY = std::max({g.tri.p[0].y, g.tri.p[1].y, g.tri.p[2].y});
      if (gMaxX < minX || gMinX > maxX || gMaxY < minY || gMinY > maxY) {
        continue;
      }
      std::vector<Tri> next;
      for (const Tri &t : current) {
        Subtract(t, g.tri.p, plane, g.plane, next);
      }
      current = std::move(next);
    }
    for (const Tri &piece : current) {
      if (areaOf(piece.p[0], piece.p[1], piece.p[2]) < kMinArea) {
        continue;
      }
      Cell::T t{};
      for (int j = 0; j < 3; ++j) {
        double x = piece.p[j].x, y = piece.p[j].y;
        snap(x, y);
        t.v[j] = cell.Vertex(x, y, plane.Z({x, y}));
      }
      t.areaId = f.areaId;
      if (t.v[0] != t.v[1] && t.v[1] != t.v[2] && t.v[2] != t.v[0]) {
        cell.tris.push_back(t);
        aAdded += areaOf(piece.p[0], piece.p[1], piece.p[2]);
      }
    }
  }
  if (aAdded < kMinArea) {
    return "the tile already has floor everywhere this one would go";
  }
  return FinishEdited(aTile, cell, aSettings);
}

std::string PaintTile(navtile::Tile &aTile, const std::vector<FloorTri> &aPaint, const Settings &aSettings, double &aPainted) {
  struct Paint {
    P2 p[3];
    Plane plane;
    uint8_t areaId;
    double minX, maxX, minY, maxY;
  };
  std::vector<Paint> paints;
  bool mixed = false;
  for (const FloorTri &f : aPaint) {
    Paint paint{{{f.x[0], f.y[0]}, {f.x[1], f.y[1]}, {f.x[2], f.y[2]}}, {}, f.areaId, 0, 0, 0, 0};
    double z[3] = {f.z[0], f.z[1], f.z[2]};
    if (Cross(paint.p[0], paint.p[1], paint.p[2]) < 0) {
      std::swap(paint.p[1], paint.p[2]);
      std::swap(z[1], z[2]);
    }
    const double ux = paint.p[1].x - paint.p[0].x, uy = paint.p[1].y - paint.p[0].y, uz = z[1] - z[0];
    const double wx = paint.p[2].x - paint.p[0].x, wy = paint.p[2].y - paint.p[0].y, wz = z[2] - z[0];
    const double det = ux * wy - uy * wx;
    if (std::fabs(det) > 1e-9) {
      paint.plane.a = (uz * wy - uy * wz) / det;
      paint.plane.b = (ux * wz - uz * wx) / det;
    }
    paint.plane.c = z[0] - paint.plane.a * paint.p[0].x - paint.plane.b * paint.p[0].y;
    paint.minX = std::min({paint.p[0].x, paint.p[1].x, paint.p[2].x}), paint.maxX = std::max({paint.p[0].x, paint.p[1].x, paint.p[2].x});
    paint.minY = std::min({paint.p[0].y, paint.p[1].y, paint.p[2].y}), paint.maxY = std::max({paint.p[0].y, paint.p[1].y, paint.p[2].y});
    mixed = mixed || (!paints.empty() && paints[0].areaId != paint.areaId);
    paints.push_back(paint);
  }

  const double x0 = aTile.header.x * static_cast<double>(kCellSize), y0 = aTile.header.y * static_cast<double>(kCellSize);
  const double x1 = x0 + kCellSize, y1 = y0 + kCellSize;
  Cell cell;
  aPainted = 0;
  for (const navtile::Poly &p : aTile.polys) {
    if (p.Type() == 1 || p.vertCount != 3) {
      continue;
    }
    // Stored clockwise; the builder works counter-clockwise.
    const navtile::Vert *v[3] = {&aTile.verts[p.verts[0]], &aTile.verts[p.verts[2]], &aTile.verts[p.verts[1]]};
    Tri tri{{{v[0]->x, v[0]->y}, {v[1]->x, v[1]->y}, {v[2]->x, v[2]->y}}, 0};
    if (Cross(tri.p[0], tri.p[1], tri.p[2]) < 0) {
      std::swap(tri.p[1], tri.p[2]);
      std::swap(v[1], v[2]);
    }
    Plane plane;
    const double ux = tri.p[1].x - tri.p[0].x, uy = tri.p[1].y - tri.p[0].y, uz = static_cast<double>(v[1]->up) - v[0]->up;
    const double wx = tri.p[2].x - tri.p[0].x, wy = tri.p[2].y - tri.p[0].y, wz = static_cast<double>(v[2]->up) - v[0]->up;
    const double det = ux * wy - uy * wx;
    if (std::fabs(det) > 1e-9) {
      plane.a = (uz * wy - uy * wz) / det;
      plane.b = (ux * wz - uz * wx) / det;
    }
    plane.c = v[0]->up - plane.a * tri.p[0].x - plane.b * tri.p[0].y;

    const auto put = [&](const Tri &aPiece, uint8_t aAreaAndType) {
      Cell::T t{};
      for (int j = 0; j < 3; ++j) {
        double x = aPiece.p[j].x, y = aPiece.p[j].y, z = plane.Z(aPiece.p[j]);
        // A corner the tile already had keeps its own height.
        for (int k = 0; k < 3; ++k) {
          if (std::fabs(x - tri.p[k].x) < 1e-9 && std::fabs(y - tri.p[k].y) < 1e-9) {
            z = v[k]->up;
          }
        }
        if (std::fabs(x - x0) < kOnEdge) x = x0;
        if (std::fabs(x - x1) < kOnEdge) x = x1;
        if (std::fabs(y - y0) < kOnEdge) y = y0;
        if (std::fabs(y - y1) < kOnEdge) y = y1;
        t.v[j] = cell.Vertex(x, y, z);
      }
      t.areaId = aAreaAndType;
      if (t.v[0] != t.v[1] && t.v[1] != t.v[2] && t.v[2] != t.v[0]) {
        cell.tris.push_back(t);
      }
    };

    const double minX = std::min({tri.p[0].x, tri.p[1].x, tri.p[2].x}), maxX = std::max({tri.p[0].x, tri.p[1].x, tri.p[2].x});
    const double minY = std::min({tri.p[0].y, tri.p[1].y, tri.p[2].y}), maxY = std::max({tri.p[0].y, tri.p[1].y, tri.p[2].y});
    std::vector<Tri> bare{tri};
    for (const Paint &paint : paints) {
      if (paint.maxX < minX || paint.minX > maxX || paint.maxY < minY || paint.minY > maxY) {
        continue;
      }
      // Floor that already has this surface is left whole, unless another paint could take it.
      if (!mixed && paint.areaId == p.Area()) {
        continue;
      }
      std::vector<Tri> next;
      for (const Tri &t : bare) {
        Poly overlap = {t.p[0], t.p[1], t.p[2]};
        for (int k = 0; k < 3 && overlap.size() >= 3; ++k) {
          overlap = ClipHalf(overlap, paint.p[k], paint.p[(k + 1) % 3], true);
        }
        std::vector<Tri> inside;
        if (overlap.size() >= 3 && std::fabs(plane.Z(Centroid(overlap)) - paint.plane.Z(Centroid(overlap))) < kSameFloorHeight) {
          Fan(overlap, 0, inside);
        }
        if (inside.empty()) {
          next.push_back(t);
          continue;
        }
        for (const Tri &piece : inside) {
          put(piece, static_cast<uint8_t>((p.areaAndType & 0xC0) | (paint.areaId & 0x3F)));
          if (paint.areaId != p.Area()) {
            aPainted += std::fabs(Cross(piece.p[0], piece.p[1], piece.p[2])) / 2;
          }
        }
        Subtract(t, paint.p, plane, paint.plane, next);
      }
      bare = std::move(next);
    }
    for (const Tri &piece : bare) {
      put(piece, p.areaAndType);
    }
  }
  if (aPainted < kMinArea) {
    return "no floor there to change";
  }
  return FinishEdited(aTile, cell, aSettings);
}

} // namespace navbuild
