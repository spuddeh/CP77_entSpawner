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
// The size (metres) of the squares vertices are found by.
constexpr double kWeld = 1e-3;
// Positions closer than this (metres, and in those squares) are one vertex. More than kOnEdge, or a
// vertex could be on an edge and beside its end at once.
constexpr double kWeldReach = 3e-3;
constexpr long long kWeldCells = 3;
// Vertices at one spot closer in height than this (metres) are one vertex: a step an agent
// climbs without a link, so the floors either side of a kerb are joined.
constexpr double kWeldHeight = 0.45;
// A floor is one plane. A corner further than this (metres) from it gets the user told.
constexpr double kMaxOffPlane = 0.15;
// A cut-out takes floor up to kSameFloorHeight from its plane, so only one further off than this can miss some.
constexpr double kMaxOffPlaneCut = 0.8;
// Edges split in one cell before giving up.
constexpr size_t kSeamSplits = 8192;
// New floor takes its height from where it meets the game's within this reach (metres).
constexpr double kBlendReach = 8;
// A vertex this close to an edge (metres) lies on it.
constexpr double kOnEdge = 2e-3;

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

// The part of a convex polygon where aOver is at least aLevel above aUnder, or with aAbove false less.
Poly ClipLevel(const Poly &aPoly, const Plane &aOver, const Plane &aUnder, double aLevel, bool aAbove) {
  Poly out;
  const auto off = [&](const P2 &p) { return (aAbove ? 1.0 : -1.0) * (aOver.Z(p) - aUnder.Z(p) - aLevel); };
  for (size_t i = 0; i < aPoly.size(); ++i) {
    const P2 &p = aPoly[i], &q = aPoly[(i + 1) % aPoly.size()];
    const double dp = off(p), dq = off(q);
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

// What is left of a triangle once the part of it under or over a second one is taken out, where the second is
// from aFrom up to aTo above it. Appends the pieces (the whole triangle when nothing is taken).
void SubtractBand(const Tri &aTri, const P2 aCut[3], const Plane &aTriPlane, const Plane &aCutPlane, double aFrom, double aTo, std::vector<Tri> &aOut) {
  const Poly whole = {aTri.p[0], aTri.p[1], aTri.p[2]};
  Poly overlap = whole;
  for (int k = 0; k < 3 && !overlap.empty(); ++k) {
    overlap = ClipHalf(overlap, aCut[k], aCut[(k + 1) % 3], true);
  }
  const Poly taken = overlap.size() < 3 ? Poly{} : ClipLevel(ClipLevel(overlap, aCutPlane, aTriPlane, aFrom, true), aCutPlane, aTriPlane, aTo, false);
  if (taken.size() < 3 || SignedArea(taken) < kMinArea) {
    aOut.push_back(aTri);
    return;
  }
  Poly rest = whole;
  for (int k = 0; k < 3 && rest.size() >= 3; ++k) {
    Fan(ClipHalf(rest, aCut[k], aCut[(k + 1) % 3], false), aTri.floor, aOut);
    rest = ClipHalf(rest, aCut[k], aCut[(k + 1) % 3], true);
  }
  Fan(ClipLevel(rest, aCutPlane, aTriPlane, aFrom, false), aTri.floor, aOut);
  Fan(ClipLevel(rest, aCutPlane, aTriPlane, aTo, true), aTri.floor, aOut);
}

struct Floor {
  Plane plane;
  uint8_t areaId;
  bool raised;
  std::vector<std::array<P2, 3>> tris;
};

// Whether a polygon's areaAndType byte, or an area id, is of the layer drones fly along.
bool InAir(uint8_t aArea) { return (aArea & 0x3F) == 16; }

// One cell's triangles while they are being joined up. A triangle's areaId is a polygon's areaAndType
// byte: one that came out of a game tile keeps its type, and new floor is type 0.
struct Cell {
  struct V {
    double x, y, z;
    bool air; // of a drone floor, which is never joined to one people walk on
  };
  struct T {
    int v[3]; // counter-clockwise
    uint8_t areaId;
    bool raised = false; // drawn over the floor that was there, see IsRaised
  };
  std::vector<V> verts;
  std::vector<T> tris;
  std::map<std::pair<long long, long long>, std::vector<int>> index;

  // What was in the tile before it was edited: its corners, and its triangles by theirs. Tidy
  // leaves these alone.
  using Spot = std::pair<long long, long long>;
  std::set<Spot> ownSpots;
  std::set<std::array<Spot, 3>> ownTris;

  static Spot SpotOf(double aX, double aY) { return {std::llround(aX / kWeld), std::llround(aY / kWeld)}; }
  Spot SpotOf(int aVert) const { return SpotOf(verts[static_cast<size_t>(aVert)].x, verts[static_cast<size_t>(aVert)].y); }
  bool OwnTri(const T &aTri) const {
    std::array<Spot, 3> spots = {SpotOf(aTri.v[0]), SpotOf(aTri.v[1]), SpotOf(aTri.v[2])};
    std::sort(spots.begin(), spots.end());
    return ownTris.count(spots) != 0;
  }

  // Two floors that meet along an edge each give its corners their own plane's height. Within
  // kWeldHeight they are one vertex, and the floors are joined.
  int Vertex(double aX, double aY, double aZ, bool aAir = false) {
    const Spot spot = SpotOf(aX, aY);
    int best = -1;
    double bestOff = kWeldReach;
    for (long long dx = -kWeldCells; dx <= kWeldCells; ++dx) {
      for (long long dy = -kWeldCells; dy <= kWeldCells; ++dy) {
        const auto stack = index.find({spot.first + dx, spot.second + dy});
        if (stack == index.end()) {
          continue;
        }
        for (const int v : stack->second) {
          const double off = std::hypot(verts[static_cast<size_t>(v)].x - aX, verts[static_cast<size_t>(v)].y - aY);
          if (off <= bestOff && verts[static_cast<size_t>(v)].air == aAir && std::fabs(verts[static_cast<size_t>(v)].z - aZ) <= kWeldHeight) {
            best = v, bestOff = off;
          }
        }
      }
    }
    if (best >= 0) {
      return best;
    }
    verts.push_back({aX, aY, aZ, aAir});
    index[spot].push_back(static_cast<int>(verts.size()) - 1);
    return static_cast<int>(verts.size()) - 1;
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
// mesh has a seam NPCs cannot cross. This splits the longer edge's triangle at that corner, so that
// every shared stretch is a shared edge.
void JoinSeams(Cell &aCell) {
  // A triangle with a corner on its own far edge is no floor, and splitting it makes two more like
  // it, over and over. Without it the triangles on its sides meet at that corner.
  aCell.tris.erase(std::remove_if(aCell.tris.begin(), aCell.tris.end(),
                                  [&](const Cell::T &aTri) {
                                    const Cell::V &a = aCell.verts[static_cast<size_t>(aTri.v[0])], &b = aCell.verts[static_cast<size_t>(aTri.v[1])],
                                                  &c = aCell.verts[static_cast<size_t>(aTri.v[2])];
                                    const double longest = std::max({std::hypot(b.x - a.x, b.y - a.y), std::hypot(c.x - b.x, c.y - b.y),
                                                                     std::hypot(a.x - c.x, a.y - c.y)});
                                    return std::fabs(Cross({a.x, a.y}, {b.x, b.y}, {c.x, c.y})) <= kOnEdge * longest;
                                  }),
                   aCell.tris.end());

  // The vertices by the metre they are in, so that an edge only looks at those beside it.
  std::map<std::pair<int, int>, std::vector<int>> near;
  for (size_t i = 0; i < aCell.verts.size(); ++i) {
    near[{static_cast<int>(std::floor(aCell.verts[i].x)), static_cast<int>(std::floor(aCell.verts[i].y))}].push_back(static_cast<int>(i));
  }
  // The vertex on the edge from aA to aB that is nearest to aA, or -1.
  const auto on = [&](int aA, int aB, int aC) {
    const Cell::V &va = aCell.verts[static_cast<size_t>(aA)], &vb = aCell.verts[static_cast<size_t>(aB)];
    const double ex = vb.x - va.x, ey = vb.y - va.y, len2 = ex * ex + ey * ey;
    const int x0 = static_cast<int>(std::floor(std::min(va.x, vb.x) - kOnEdge)), x1 = static_cast<int>(std::floor(std::max(va.x, vb.x) + kOnEdge));
    const int y0 = static_cast<int>(std::floor(std::min(va.y, vb.y) - kOnEdge)), y1 = static_cast<int>(std::floor(std::max(va.y, vb.y) + kOnEdge));
    int best = -1;
    double bestAlong = 1 - 1e-6;
    for (int x = x0; x <= x1; ++x) {
      for (int y = y0; y <= y1; ++y) {
        const auto here = near.find({x, y});
        if (here == near.end()) {
          continue;
        }
        for (const int i : here->second) {
          if (i == aA || i == aB || i == aC) {
            continue;
          }
          const Cell::V &v = aCell.verts[static_cast<size_t>(i)];
          const double along = ((v.x - va.x) * ex + (v.y - va.y) * ey) / len2;
          if (along <= 1e-6 || along >= bestAlong) {
            continue;
          }
          const double off = std::fabs((v.x - va.x) * ey - (v.y - va.y) * ex) / std::sqrt(len2);
          if (off <= kOnEdge && v.air == va.air && std::fabs(va.z + (vb.z - va.z) * along - v.z) <= kWeldHeight) {
            best = i, bestAlong = along;
          }
        }
      }
    }
    return best;
  };

  std::set<std::pair<int, int>> edges;
  for (const Cell::T &t : aCell.tris) {
    for (int j = 0; j < 3; ++j) {
      edges.insert({t.v[j], t.v[(j + 1) % 3]});
    }
  }
  // Splitting an edge no triangle shares changes nothing for the others, so each is looked at
  // until it has no such edge left, and then never again.
  const size_t most = aCell.tris.size() + kSeamSplits;
  for (size_t t = 0; t < aCell.tris.size() && aCell.tris.size() < most; ++t) {
    for (int j = 0; j < 3; ++j) {
      const int a = aCell.tris[t].v[j], b = aCell.tris[t].v[(j + 1) % 3], c = aCell.tris[t].v[(j + 2) % 3];
      if (edges.count({b, a})) {
        continue;
      }
      const int i = on(a, b, c);
      if (i < 0) {
        continue;
      }
      const uint8_t areaId = aCell.tris[t].areaId;
      edges.erase({a, b});
      for (const auto &edge : {std::pair<int, int>{a, i}, {i, c}, {i, b}, {c, i}}) {
        edges.insert(edge);
      }
      aCell.tris[t] = {{a, i, c}, areaId};
      aCell.tris.push_back({{i, b, c}, areaId});
      j = -1; // this triangle's edges are new ones
    }
  }
}

// A corner may be taken out when the floor that replaces it passes this close to it in height, and a
// diagonal turned when the two pass this close (metres).
constexpr double kTidyHeight = 0.05, kTurnHeight = 0.1;
// How far (metres) off a straight edge a corner on it may be.
constexpr double kTidyEdge = 1e-3;

P2 At(const Cell &aCell, int aVert) {
  const Cell::V &v = aCell.verts[static_cast<size_t>(aVert)];
  return {v.x, v.y};
}

// The smallest angle of a triangle, as a sine-like measure that grows with it: 0 when flat.
double Roundness(const P2 &aA, const P2 &aB, const P2 &aC) {
  const double area = Cross(aA, aB, aC);
  const double ab = std::hypot(aB.x - aA.x, aB.y - aA.y), bc = std::hypot(aC.x - aB.x, aC.y - aB.y), ca = std::hypot(aA.x - aC.x, aA.y - aC.y);
  const double longest = std::max({ab, bc, ca}), product = ab * bc * ca;
  // Twice the area over the two longest sides is the sine of the smallest angle.
  return product < 1e-12 ? 0 : area * std::min({ab, bc, ca}) / product * (longest > 0 ? 1 : 0);
}

// Cuts a polygon of vertices into triangles, the roundest first. False when it cannot be.
bool ClipRing(const Cell &aCell, std::vector<int> aRing, uint8_t aAreaId, std::vector<Cell::T> &aOut) {
  while (aRing.size() > 3) {
    double best = 0;
    size_t bestAt = 0;
    for (size_t i = 0; i < aRing.size(); ++i) {
      const size_t n = aRing.size();
      const int ia = aRing[(i + n - 1) % n], ib = aRing[i], ic = aRing[(i + 1) % n];
      const P2 a = At(aCell, ia), b = At(aCell, ib), c = At(aCell, ic);
      if (Cross(a, b, c) / 2 <= kMinArea) {
        continue;
      }
      bool empty = true;
      for (size_t j = 0; j < n && empty; ++j) {
        const int v = aRing[j];
        empty = v == ia || v == ib || v == ic || !PointInTri(At(aCell, v), a, b, c);
      }
      const double round = empty ? Roundness(a, b, c) : 0;
      if (round > best) {
        best = round, bestAt = i;
      }
    }
    if (best <= 0) {
      return false;
    }
    const size_t n = aRing.size();
    aOut.push_back({{aRing[(bestAt + n - 1) % n], aRing[bestAt], aRing[(bestAt + 1) % n]}, aAreaId});
    aRing.erase(aRing.begin() + static_cast<std::ptrdiff_t>(bestAt));
  }
  if (aRing.size() < 3 || Cross(At(aCell, aRing[0]), At(aCell, aRing[1]), At(aCell, aRing[2])) / 2 <= kMinArea) {
    return false;
  }
  aOut.push_back({{aRing[0], aRing[1], aRing[2]}, aAreaId});
  return true;
}

// The height of some triangles at a point, or aElse when none of them is there.
double HeightIn(const Cell &aCell, const std::vector<Cell::T> &aTris, const P2 &aP, double aElse) {
  for (const Cell::T &t : aTris) {
    const P2 a = At(aCell, t.v[0]), b = At(aCell, t.v[1]), c = At(aCell, t.v[2]);
    const double whole = Cross(a, b, c), u = Cross(b, c, aP) / whole, v = Cross(c, a, aP) / whole, w = 1 - u - v;
    if (u >= -1e-6 && v >= -1e-6 && w >= -1e-6) {
      return u * aCell.verts[static_cast<size_t>(t.v[0])].z + v * aCell.verts[static_cast<size_t>(t.v[1])].z + w * aCell.verts[static_cast<size_t>(t.v[2])].z;
    }
  }
  return aElse;
}

std::map<uint8_t, double> AreasOf(const Cell &aCell) {
  std::map<uint8_t, double> out;
  for (const Cell::T &t : aCell.tris) {
    out[t.areaId] += Cross(At(aCell, t.v[0]), At(aCell, t.v[1]), At(aCell, t.v[2])) / 2;
  }
  return out;
}

// Takes out one corner that edits left in the middle of floor, or in the middle of a straight edge
// of it, and fills in what was round it. False when the corner has to stay.
bool TakeOut(Cell &aCell, EdgeMap &aEdges, int aVert) {
  std::vector<int> around;                // triangles with the corner
  std::map<int, std::pair<int, int>> next; // the ring round it: from a vertex to the next, and the triangle between
  std::set<int> starts, ends;
  for (size_t t = 0; t < aCell.tris.size(); ++t) {
    for (int j = 0; j < 3; ++j) {
      if (aCell.tris[t].v[j] == aVert) {
        const int from = aCell.tris[t].v[(j + 1) % 3], to = aCell.tris[t].v[(j + 2) % 3];
        if (next.count(from)) {
          return false;
        }
        next[from] = {to, static_cast<int>(t)};
        starts.insert(from), ends.insert(to);
        around.push_back(static_cast<int>(t));
      }
    }
  }
  if (around.size() < 2) {
    return false;
  }

  // Where two triangles have an edge the same way round, one lies on the other: leave it be.
  for (const int t : around) {
    for (int j = 0; j < 3; ++j) {
      const auto there = aEdges.find({aCell.tris[static_cast<size_t>(t)].v[j], aCell.tris[static_cast<size_t>(t)].v[(j + 1) % 3]});
      if (there == aEdges.end() || there->second != t) {
        return false;
      }
    }
  }

  // Walk the ring: from its open end, or from where the surface changes, or from anywhere.
  std::vector<int> open;
  for (const int s : starts) {
    if (!ends.count(s)) {
      open.push_back(s);
    }
  }
  if (open.size() > 1) {
    return false;
  }
  std::vector<int> ring, kinds;
  int at = open.empty() ? *starts.begin() : open[0];
  const int first = at;
  while (next.count(at)) {
    ring.push_back(at);
    kinds.push_back(aCell.tris[static_cast<size_t>(next[at].second)].areaId);
    at = next[at].first;
    if (at == first || ring.size() > around.size()) {
      break;
    }
  }
  if (ring.size() != around.size()) {
    return false;
  }
  const bool closed = at == first;
  if (!closed) {
    ring.push_back(at);
  }

  // The polygons to fill, and the straight edge the corner is on when it is on one.
  std::vector<std::pair<std::vector<int>, uint8_t>> fills;
  int p = -1, q = -1;
  std::vector<size_t> changes;
  for (size_t i = closed ? 0 : 1; i < kinds.size(); ++i) {
    if (kinds[i] != kinds[(i + kinds.size() - 1) % kinds.size()]) {
      changes.push_back(i);
    }
  }
  if (closed && changes.empty()) {
    fills.push_back({ring, static_cast<uint8_t>(kinds[0])});
  } else if (closed && changes.size() == 2) {
    p = ring[changes[0]], q = ring[changes[1]];
    std::vector<int> one, two;
    for (size_t i = changes[0]; i <= changes[1]; ++i) {
      one.push_back(ring[i]);
    }
    for (size_t i = changes[1]; i <= changes[0] + ring.size(); ++i) {
      two.push_back(ring[i % ring.size()]);
    }
    fills.push_back({one, static_cast<uint8_t>(kinds[changes[0]])});
    fills.push_back({two, static_cast<uint8_t>(kinds[changes[1]])});
  } else if (!closed && changes.empty()) {
    p = ring.front(), q = ring.back();
    fills.push_back({ring, static_cast<uint8_t>(kinds[0])});
  } else {
    return false;
  }

  const Cell::V &v = aCell.verts[static_cast<size_t>(aVert)];
  if (p >= 0) {
    const Cell::V &vp = aCell.verts[static_cast<size_t>(p)], &vq = aCell.verts[static_cast<size_t>(q)];
    const double ex = vq.x - vp.x, ey = vq.y - vp.y, length = std::hypot(ex, ey);
    if (length < kWeld) {
      return false;
    }
    const double along = ((v.x - vp.x) * ex + (v.y - vp.y) * ey) / (length * length);
    if (along <= 0 || along >= 1 || std::fabs((v.x - vp.x) * ey - (v.y - vp.y) * ex) / length > kTidyEdge ||
        std::fabs(vp.z + (vq.z - vp.z) * along - v.z) > kTidyHeight) {
      return false;
    }
  }

  std::vector<Cell::T> made;
  for (const auto &[poly, areaId] : fills) {
    // Where the corner was on the edge itself, what is on that side of it can be nothing.
    if (poly.size() < 3 || !ClipRing(aCell, poly, areaId, made)) {
      return false;
    }
  }
  if (p < 0 && std::fabs(HeightIn(aCell, made, {v.x, v.y}, v.z + 1) - v.z) > 2 * kTidyHeight) {
    return false;
  }
  double before = 0, after = 0;
  for (const int t : around) {
    const Cell::T &tri = aCell.tris[static_cast<size_t>(t)];
    before += Cross(At(aCell, tri.v[0]), At(aCell, tri.v[1]), At(aCell, tri.v[2])) / 2;
  }
  for (const Cell::T &t : made) {
    after += Cross(At(aCell, t.v[0]), At(aCell, t.v[1]), At(aCell, t.v[2])) / 2;
  }
  if (std::fabs(before - after) > 2e-3 || made.size() > around.size()) {
    return false;
  }

  // An edge runs one way in one triangle at most.
  const std::set<int> gone(around.begin(), around.end());
  std::set<std::pair<int, int>> used;
  for (const Cell::T &t : made) {
    for (int j = 0; j < 3; ++j) {
      const std::pair<int, int> edge = {t.v[j], t.v[(j + 1) % 3]};
      const auto there = aEdges.find(edge);
      if (!used.insert(edge).second || (there != aEdges.end() && !gone.count(there->second))) {
        return false;
      }
    }
  }

  const auto unlink = [&](size_t aTri) {
    for (int j = 0; j < 3; ++j) {
      aEdges.erase({aCell.tris[aTri].v[j], aCell.tris[aTri].v[(j + 1) % 3]});
    }
  };
  const auto link = [&](size_t aTri) {
    for (int j = 0; j < 3; ++j) {
      aEdges[{aCell.tris[aTri].v[j], aCell.tris[aTri].v[(j + 1) % 3]}] = static_cast<int>(aTri);
    }
  };
  for (const int t : gone) {
    unlink(static_cast<size_t>(t));
  }
  // The new triangles take the old ones' places; what places are left over are filled from the end.
  std::vector<int> places(gone.begin(), gone.end());
  for (size_t i = 0; i < made.size(); ++i) {
    aCell.tris[static_cast<size_t>(places[i])] = made[i];
    link(static_cast<size_t>(places[i]));
  }
  for (size_t i = places.size(); i-- > made.size();) {
    const size_t place = static_cast<size_t>(places[i]), last = aCell.tris.size() - 1;
    if (place != last) {
      unlink(last);
      aCell.tris[place] = aCell.tris[last];
      link(place);
    }
    aCell.tris.pop_back();
  }
  return true;
}

// Turns the edge two triangles share where that makes both rounder.
void TurnEdges(Cell &aCell) {
  EdgeMap edges = Edges(aCell);
  std::vector<bool> own;
  for (const Cell::T &t : aCell.tris) {
    own.push_back(aCell.OwnTri(t));
  }
  for (int pass = 0; pass < 8; ++pass) {
    bool changed = false;
    for (size_t t = 0; t < aCell.tris.size(); ++t) {
      for (int j = 0; j < 3; ++j) {
        const int a = aCell.tris[t].v[j], b = aCell.tris[t].v[(j + 1) % 3], c = aCell.tris[t].v[(j + 2) % 3];
        const auto twin = edges.find({b, a});
        if (twin == edges.end()) {
          continue;
        }
        const size_t o = static_cast<size_t>(twin->second);
        bool alone = true;
        for (const size_t i : {t, o}) {
          for (int k = 0; k < 3; ++k) {
            const auto there = edges.find({aCell.tris[i].v[k], aCell.tris[i].v[(k + 1) % 3]});
            alone = alone && there != edges.end() && there->second == static_cast<int>(i);
          }
        }
        if (!alone || o == t || aCell.tris[o].areaId != aCell.tris[t].areaId || (own[t] && own[o])) {
          continue;
        }
        int d = -1;
        for (int k = 0; k < 3; ++k) {
          if (aCell.tris[o].v[k] != a && aCell.tris[o].v[k] != b) {
            d = aCell.tris[o].v[k];
          }
        }
        if (d < 0 || d == c || edges.count({c, d}) || edges.count({d, c})) {
          continue;
        }
        const P2 pa = At(aCell, a), pb = At(aCell, b), pc = At(aCell, c), pd = At(aCell, d);
        if (Cross(pa, pd, pc) / 2 <= kMinArea || Cross(pd, pb, pc) / 2 <= kMinArea) {
          continue;
        }
        const double was = std::min(Roundness(pa, pb, pc), Roundness(pb, pa, pd));
        const double now = std::min(Roundness(pa, pd, pc), Roundness(pd, pb, pc));
        if (now < was * 1.02 + 1e-4) {
          continue;
        }
        // How far apart the two diagonals pass in height.
        const double s = Cross(pd, pc, pa) / (Cross(pd, pc, pa) - Cross(pd, pc, pb)), r = Cross(pa, pb, pd) / (Cross(pa, pb, pd) - Cross(pa, pb, pc));
        const auto z = [&](int aV) { return aCell.verts[static_cast<size_t>(aV)].z; };
        if (std::fabs(z(a) + (z(b) - z(a)) * s - (z(d) + (z(c) - z(d)) * r)) > kTurnHeight) {
          continue;
        }
        for (const size_t i : {t, o}) {
          for (int k = 0; k < 3; ++k) {
            edges.erase({aCell.tris[i].v[k], aCell.tris[i].v[(k + 1) % 3]});
          }
        }
        const uint8_t areaId = aCell.tris[t].areaId;
        aCell.tris[t] = {{a, d, c}, areaId};
        aCell.tris[o] = {{d, b, c}, areaId};
        own[t] = aCell.OwnTri(aCell.tris[t]), own[o] = aCell.OwnTri(aCell.tris[o]);
        for (const size_t i : {t, o}) {
          for (int k = 0; k < 3; ++k) {
            edges[{aCell.tris[i].v[k], aCell.tris[i].v[(k + 1) % 3]}] = static_cast<int>(i);
          }
        }
        changed = true;
        break;
      }
    }
    if (!changed) {
      return;
    }
  }
}

// Undoes what cutting floor up triangle by triangle leaves behind: corners in the middle of floor or
// of a straight edge, and long thin triangles. The floor's outline, its surfaces and the corners
// the tile had stay as they are.
void Tidy(Cell &aCell) {
  const std::vector<Cell::T> was = aCell.tris;
  const std::map<uint8_t, double> areas = AreasOf(aCell);

  EdgeMap edges = Edges(aCell);
  for (int pass = 0; pass < 6; ++pass) {
    bool changed = false;
    for (size_t i = 0; i < aCell.verts.size(); ++i) {
      if (aCell.ownSpots.count(aCell.SpotOf(static_cast<int>(i)))) {
        continue;
      }
      changed = TakeOut(aCell, edges, static_cast<int>(i)) || changed;
    }
    if (!changed) {
      break;
    }
  }
  TurnEdges(aCell);

  // It only rearranges: were any floor gained or lost, the mesh stays as it was.
  const std::map<uint8_t, double> now = AreasOf(aCell);
  for (const auto &[areaId, area] : areas) {
    const auto it = now.find(areaId);
    if (it == now.end() || std::fabs(it->second - area) > 0.02) {
      aCell.tris = was;
      return;
    }
  }

  std::vector<int> moved(aCell.verts.size(), -1);
  std::vector<Cell::V> verts;
  for (Cell::T &t : aCell.tris) {
    for (int &v : t.v) {
      if (moved[static_cast<size_t>(v)] < 0) {
        moved[static_cast<size_t>(v)] = static_cast<int>(verts.size());
        verts.push_back(aCell.verts[static_cast<size_t>(v)]);
      }
      v = moved[static_cast<size_t>(v)];
    }
  }
  aCell.verts = std::move(verts);
  aCell.index.clear();
}

// Fills the slits three triangles leave between them where their corners were a hair apart: too thin
// to see, and a wall to anyone walking.
void FillSlits(Cell &aCell) {
  constexpr double kSlit = 0.03; // metres across
  const EdgeMap edges = Edges(aCell);
  std::map<int, std::vector<int>> open; // from a vertex to those an edge with nothing across it leads to
  for (const auto &[edge, tri] : edges) {
    if (!edges.count({edge.second, edge.first})) {
      open[edge.first].push_back(edge.second);
    }
  }
  std::vector<Cell::T> made;
  for (const auto &[a, nexts] : open) {
    for (const int b : nexts) {
      const auto after = open.find(b);
      if (after == open.end()) {
        continue;
      }
      for (const int c : after->second) {
        const auto back = open.find(c);
        // Each slit is met from all three of its corners: the lowest takes it.
        if (a > b || a > c || c == a || back == open.end() || std::find(back->second.begin(), back->second.end(), a) == back->second.end()) {
          continue;
        }
        const P2 pa = At(aCell, a), pb = At(aCell, b), pc = At(aCell, c);
        const double area = Cross(pc, pb, pa);
        const double longest = std::max({std::hypot(pb.x - pa.x, pb.y - pa.y), std::hypot(pc.x - pb.x, pc.y - pb.y), std::hypot(pa.x - pc.x, pa.y - pc.y)});
        if (area > 1e-9 && area / longest < kSlit) {
          made.push_back({{c, b, a}, aCell.tris[static_cast<size_t>(edges.at({a, b}))].areaId});
        }
      }
    }
  }
  aCell.tris.insert(aCell.tris.end(), made.begin(), made.end());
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
  if (aSettings.tidy) {
    Tidy(cell);
    JoinSeams(cell);
    FillSlits(cell);
    // A scrap that joins nothing is no floor.
    const EdgeMap all = Edges(cell);
    cell.tris.erase(std::remove_if(cell.tris.begin(), cell.tris.end(),
                                   [&](const Cell::T &aTri) {
                                     bool joined = Cross(At(cell, aTri.v[0]), At(cell, aTri.v[1]), At(cell, aTri.v[2])) / 2 > 1e-3;
                                     for (int j = 0; j < 3; ++j) {
                                       joined = joined || all.count({aTri.v[(j + 1) % 3], aTri.v[j]}) != 0;
                                     }
                                     return !joined;
                                   }),
                    cell.tris.end());
  }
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
    if (offPlane > (area.cutOut ? kMaxOffPlaneCut : kMaxOffPlane)) {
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
      floors.push_back({o.plane, o.area->areaId, o.area->raised, tris});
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
    // Of two on the same floor the first keeps the ground they share. Where one is over the other, the lower one
    // goes when a person has no room under the higher.
    for (size_t e = 0; e < floors.size(); ++e) {
      if (e == f || InAir(floors[e].areaId) != InAir(floors[f].areaId)) {
        continue; // A low drone floor and the ground under it each keep all of their own.
      }
      for (const auto &t : floors[e].tris) {
        if (InAir(floors[f].areaId)) {
          if (e < f) {
            take(t, floors[e].plane);
          }
          continue;
        }
        std::vector<Tri> next;
        for (const Tri &own : current) {
          SubtractBand(own, t.data(), floors[f].plane, floors[e].plane, e < f ? -kJoin : kJoin, aSettings.agentHeight, next);
        }
        current = std::move(next);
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
            t.v[j] = cell.Vertex(x, y, floor.plane.Z({x, y}), InAir(floor.areaId));
          }
          t.areaId = floor.areaId;
          t.raised = floor.raised;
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
  for (const navtile::Poly &p : aTile.polys) {
    if (p.Type() == 1 || p.vertCount != 3) {
      continue;
    }
    std::array<Cell::Spot, 3> spots;
    for (size_t j = 0; j < 3; ++j) {
      const navtile::Vert &v = aTile.verts[p.verts[j]];
      spots[j] = Cell::SpotOf(v.x, v.y);
      cell.ownSpots.insert(spots[j]);
    }
    std::sort(spots.begin(), spots.end());
    cell.ownTris.insert(spots);
  }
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
  bool raised;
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
        t.v[j] = cell.Vertex(x, y, z, InAir(p.areaAndType));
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
      tri.raised = t.raised;
      out[key].push_back(tri);
    }
  }
  return out;
}

std::vector<double> HeightsAt(const navtile::Tile &aTile, const navtile::GamePoint &aPoint) {
  std::vector<double> out;
  const P2 at{aPoint.x, aPoint.y};
  for (const TileTri &g : GroundOf(aTile)) {
    if (!InAir(g.areaId) && PointInTri(at, g.tri.p[0], g.tri.p[1], g.tri.p[2])) {
      out.push_back(g.plane.Z(at));
    }
  }
  return out;
}

bool IsRaised(const Area &aArea, const std::function<std::vector<double>(const navtile::GamePoint &)> &aHeights) {
  if (aArea.cutOut || InAir(aArea.areaId)) {
    return false;
  }
  for (const navtile::GamePoint &corner : aArea.corners) {
    double over = -1e9;
    for (const double height : aHeights(corner)) {
      if (std::fabs(corner.z - height) < std::fabs(over)) {
        over = corner.z - height;
      }
    }
    if (over >= kRaised) {
      return true;
    }
  }
  return false;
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

  // The new floor, counter-clockwise, with its planes.
  std::vector<TileTri> floor;
  for (const FloorTri &f : aFloor) {
    TileTri t{};
    t.tri = Tri{{{f.x[0], f.y[0]}, {f.x[1], f.y[1]}, {f.x[2], f.y[2]}}, 0};
    t.z[0] = f.z[0], t.z[1] = f.z[1], t.z[2] = f.z[2];
    if (Cross(t.tri.p[0], t.tri.p[1], t.tri.p[2]) < 0) {
      std::swap(t.tri.p[1], t.tri.p[2]);
      std::swap(t.z[1], t.z[2]);
    }
    const P2 *p = t.tri.p;
    const double ux = p[1].x - p[0].x, uy = p[1].y - p[0].y, uz = t.z[1] - t.z[0];
    const double wx = p[2].x - p[0].x, wy = p[2].y - p[0].y, wz = t.z[2] - t.z[0];
    const double det = ux * wy - uy * wx;
    if (std::fabs(det) > 1e-9) {
      t.plane.a = (uz * wy - uy * wz) / det;
      t.plane.b = (ux * wz - uz * wx) / det;
    }
    t.plane.c = t.z[0] - t.plane.a * p[0].x - t.plane.b * p[0].y;
    t.areaId = f.areaId;
    t.raised = f.raised;
    floor.push_back(t);
  }

  // The tile's own floor goes in first. It is untouched but for what raised floor leaves no room to stand on.
  const std::vector<TileTri> ground = GroundOf(aTile);
  Cell cell;
  for (const TileTri &g : ground) {
    std::vector<Tri> left{g.tri};
    for (const TileTri &f : floor) {
      if (!f.raised || InAir(g.areaId)) {
        continue;
      }
      std::vector<Tri> next;
      for (const Tri &t : left) {
        SubtractBand(t, f.tri.p, g.plane, f.plane, kJoin, aSettings.agentHeight, next);
      }
      left = std::move(next);
    }
    for (const Tri &piece : left) {
      if (areaOf(piece.p[0], piece.p[1], piece.p[2]) < kMinArea) {
        continue;
      }
      Cell::T t{};
      for (int j = 0; j < 3; ++j) {
        double x = piece.p[j].x, y = piece.p[j].y, z = g.plane.Z(piece.p[j]);
        // A corner the tile already had keeps its own height.
        for (int k = 0; k < 3; ++k) {
          if (std::fabs(x - g.tri.p[k].x) < 1e-9 && std::fabs(y - g.tri.p[k].y) < 1e-9) {
            z = g.z[k];
          }
        }
        snap(x, y);
        t.v[j] = cell.Vertex(x, y, z, InAir(g.areaId));
      }
      t.areaId = g.areaId;
      if (t.v[0] != t.v[1] && t.v[1] != t.v[2] && t.v[2] != t.v[0]) {
        cell.tris.push_back(t);
      }
    }
  }

  // The new floor goes in only where the tile has none at its height, so no ground is covered twice.
  // How far each of its corners that meets the tile's floor is from the height it was drawn at, and
  // the corners that meet nothing.
  std::map<int, double> met;
  std::set<int> loose;
  const int grounds = static_cast<int>(cell.verts.size());
  aAdded = 0;
  for (const TileTri &f : floor) {
    const Tri &tri = f.tri;
    const Plane &plane = f.plane;
    double minX = std::min({tri.p[0].x, tri.p[1].x, tri.p[2].x}), maxX = std::max({tri.p[0].x, tri.p[1].x, tri.p[2].x});
    double minY = std::min({tri.p[0].y, tri.p[1].y, tri.p[2].y}), maxY = std::max({tri.p[0].y, tri.p[1].y, tri.p[2].y});
    std::vector<Tri> current{tri};
    for (const TileTri &g : ground) {
      const double gMinX = std::min({g.tri.p[0].x, g.tri.p[1].x, g.tri.p[2].x}), gMaxX = std::max({g.tri.p[0].x, g.tri.p[1].x, g.tri.p[2].x});
      const double gMinY = std::min({g.tri.p[0].y, g.tri.p[1].y, g.tri.p[2].y}), gMaxY = std::max({g.tri.p[0].y, g.tri.p[1].y, g.tri.p[2].y});
      if (gMaxX < minX || gMinX > maxX || gMaxY < minY || gMinY > maxY || InAir(g.areaId) != InAir(f.areaId)) {
        continue;
      }
      std::vector<Tri> next;
      for (const Tri &t : current) {
        if (f.raised) {
          SubtractBand(t, g.tri.p, plane, g.plane, -kJoin, kSameFloorHeight, next);
        } else {
          Subtract(t, g.tri.p, plane, g.plane, next);
        }
      }
      current = std::move(next);
    }
    for (const Tri &piece : current) {
      if (areaOf(piece.p[0], piece.p[1], piece.p[2]) < kMinArea) {
        continue;
      }
      Cell::T t{};
      for (int j = 0; j < 3; ++j) {
        double x = piece.p[j].x, y = piece.p[j].y, at = plane.Z({x, y});
        const double drawn = at;
        bool meets = false;
        snap(x, y);
        // Where it meets the tile's floor it takes that floor's height: the two are drawn and baked
        // a little apart, and the join is level.
        for (const TileTri &g : ground) {
          for (int k = 0; k < 3 && !meets && InAir(g.areaId) == InAir(f.areaId); ++k) {
            const P2 &a = g.tri.p[k], &b = g.tri.p[(k + 1) % 3];
            const double ex = b.x - a.x, ey = b.y - a.y, along = ((x - a.x) * ex + (y - a.y) * ey) / (ex * ex + ey * ey);
            if (along < -1e-6 || along > 1 + 1e-6 || std::fabs((x - a.x) * ey - (y - a.y) * ex) / std::hypot(ex, ey) > 2 * kOnEdge) {
              continue;
            }
            const double z0 = g.z[k] + (g.z[(k + 1) % 3] - g.z[k]) * along;
            if (std::fabs(z0 - at) <= (f.raised ? kJoin + 1e-6 : kWeldHeight)) {
              at = z0, meets = true;
            }
          }
          if (meets) {
            break;
          }
        }
        t.v[j] = cell.Vertex(x, y, at, InAir(f.areaId));
        // Raised floor stays at the height it was drawn, and moves nothing beside it.
        if (meets && !f.raised) {
          met[t.v[j]] = at - drawn;
        } else if (t.v[j] >= grounds && !f.raised) {
          loose.insert(t.v[j]);
        }
      }
      t.areaId = f.areaId;
      if (t.v[0] != t.v[1] && t.v[1] != t.v[2] && t.v[2] != t.v[0]) {
        cell.tris.push_back(t);
        aAdded += areaOf(piece.p[0], piece.p[1], piece.p[2]);
      }
    }
  }
  // The rest of the new floor goes up or down with the corners near it that do meet, so the game's
  // floor and the new are one surface.
  for (const int v : loose) {
    if (met.count(v) || cell.verts[static_cast<size_t>(v)].air) {
      continue; // A drone floor stays at the height it was drawn.
    }
    Cell::V &vert = cell.verts[static_cast<size_t>(v)];
    double sum = 0, weight = 0;
    for (const auto &[other, off] : met) {
      const Cell::V &there = cell.verts[static_cast<size_t>(other)];
      const double d2 = (there.x - vert.x) * (there.x - vert.x) + (there.y - vert.y) * (there.y - vert.y);
      if (d2 < kBlendReach * kBlendReach && std::fabs(there.z - vert.z) < kSameFloorHeight) {
        const double w = 1 / (d2 + 0.01);
        sum += w * off, weight += w;
      }
    }
    if (weight > 0) {
      vert.z += sum / weight;
    }
  }
  // Corners that were too far apart in height to be one may not be any more.
  if (!met.empty()) {
    Cell joined;
    std::vector<int> now;
    for (const Cell::V &v : cell.verts) {
      now.push_back(joined.Vertex(v.x, v.y, v.z, v.air));
    }
    for (Cell::T t : cell.tris) {
      for (int &v : t.v) {
        v = now[static_cast<size_t>(v)];
      }
      if (t.v[0] != t.v[1] && t.v[1] != t.v[2] && t.v[2] != t.v[0]) {
        joined.tris.push_back(t);
      }
    }
    cell = std::move(joined);
  }
  if (aAdded < kMinArea) {
    return "the tile already has floor everywhere this one would go";
  }
  return FinishEdited(aTile, cell, aSettings);
}

namespace {

// A triangle cut up along lines, into as few triangles as the lines allow.
struct Cutter {
  static constexpr double kSame = 1e-3; // metres: points this near are one, and lie on an edge
  std::vector<P2> points;
  std::vector<std::array<int, 3>> tris; // counter-clockwise
  std::set<std::pair<int, int>> kept;   // edges that are part of a line, lowest index first

  static std::pair<int, int> Key(int aA, int aB) { return {std::min(aA, aB), std::max(aA, aB)}; }

  // How far along aA to aB a point is (0 to 1), and how far off it.
  double Along(const P2 &aP, int aA, int aB, double &aOff) const {
    const P2 &a = points[static_cast<size_t>(aA)], &b = points[static_cast<size_t>(aB)];
    const double ex = b.x - a.x, ey = b.y - a.y, length = ex * ex + ey * ey;
    const double t = length > 0 ? ((aP.x - a.x) * ex + (aP.y - a.y) * ey) / length : 0;
    aOff = length > 0 ? std::fabs((aP.x - a.x) * ey - (aP.y - a.y) * ex) / std::sqrt(length) : 1e9;
    return t;
  }

  // The vertex at a point, made when there is none. -1 when the point is outside.
  int Insert(const P2 &aP) {
    for (size_t i = 0; i < points.size(); ++i) {
      if (std::hypot(points[i].x - aP.x, points[i].y - aP.y) <= kSame) {
        return static_cast<int>(i);
      }
    }
    int a = -1, b = -1, inside = -1;
    double nearest = 5 * kSame;
    for (size_t t = 0; t < tris.size(); ++t) {
      const auto &v = tris[t];
      bool in = true;
      for (size_t j = 0; j < 3; ++j) {
        double off = 0;
        const double along = Along(aP, v[j], v[(j + 1) % 3], off);
        const bool left = Cross(points[static_cast<size_t>(v[j])], points[static_cast<size_t>(v[(j + 1) % 3])], aP) > 0;
        in = in && left;
        if (along > 0 && along < 1 && off < nearest) {
          nearest = off, a = v[j], b = v[(j + 1) % 3];
        }
      }
      if (in) {
        inside = static_cast<int>(t);
      }
    }
    if (a >= 0 && (nearest <= kSame || inside < 0)) {
      const int made = static_cast<int>(points.size());
      points.push_back(aP);
      for (size_t t = 0, count = tris.size(); t < count; ++t) {
        for (size_t j = 0; j < 3; ++j) {
          const int p = tris[t][j], q = tris[t][(j + 1) % 3], r = tris[t][(j + 2) % 3];
          if (Key(p, q) == Key(a, b)) {
            tris[t] = {p, made, r};
            tris.push_back({made, q, r});
            break;
          }
        }
      }
      if (kept.erase(Key(a, b))) {
        kept.insert(Key(a, made));
        kept.insert(Key(made, b));
      }
      return made;
    }
    if (inside < 0) {
      return -1;
    }
    const int made = static_cast<int>(points.size());
    points.push_back(aP);
    const std::array<int, 3> v = tris[static_cast<size_t>(inside)];
    tris[static_cast<size_t>(inside)] = {v[0], v[1], made};
    tris.push_back({v[1], v[2], made});
    tris.push_back({v[2], v[0], made});
    return made;
  }

  // Makes the straight way between two vertices an edge.
  void Line(int aA, int aB, int aDepth = 0) {
    if (aA < 0 || aB < 0 || aA == aB || aDepth > 60) {
      return;
    }
    // A vertex on the way splits it.
    int on = -1;
    double first = 1;
    for (size_t i = 0; i < points.size(); ++i) {
      double off = 0;
      const double along = static_cast<int>(i) == aA || static_cast<int>(i) == aB ? 2 : Along(points[i], aA, aB, off);
      if (along > 0 && along < first && off <= kSame) {
        on = static_cast<int>(i), first = along;
      }
    }
    if (on >= 0) {
      Line(aA, on, aDepth + 1);
      Line(on, aB, aDepth + 1);
      return;
    }

    const P2 a = points[static_cast<size_t>(aA)], b = points[static_cast<size_t>(aB)];
    const auto at = [&](int aV) -> const P2 & { return points[static_cast<size_t>(aV)]; };
    const auto across = [&](int aP, int aQ) {
      return aP != aA && aP != aB && aQ != aA && aQ != aB && SegmentsCross(a, b, at(aP), at(aQ));
    };
    // The triangle with an edge, that way round: its place and its third corner.
    const auto find = [&](int aP, int aQ, size_t &aTri, int &aThird) {
      for (aTri = 0; aTri < tris.size(); ++aTri) {
        for (size_t j = 0; j < 3; ++j) {
          if (tris[aTri][j] == aP && tris[aTri][(j + 1) % 3] == aQ) {
            aThird = tris[aTri][(j + 2) % 3];
            return true;
          }
        }
      }
      return false;
    };
    std::vector<std::pair<int, int>> crossing;
    for (const auto &v : tris) {
      for (size_t j = 0; j < 3; ++j) {
        if (v[j] < v[(j + 1) % 3] && across(v[j], v[(j + 1) % 3])) {
          crossing.push_back({v[j], v[(j + 1) % 3]});
        }
      }
    }
    for (const auto &[p, q] : crossing) {
      if (kept.count(Key(p, q))) {
        // Two lines cross: there is a corner where they do.
        const double dp = Cross(a, b, at(p)), dq = Cross(a, b, at(q)), s = dp / (dp - dq);
        const int middle = Insert({at(p).x + (at(q).x - at(p).x) * s, at(p).y + (at(q).y - at(p).y) * s});
        if (middle >= 0 && middle != aA && middle != aB && middle != p && middle != q) {
          Line(aA, middle, aDepth + 1);
          Line(middle, aB, aDepth + 1);
        }
        return;
      }
    }
    // Each edge that crosses the way is turned, as often as it takes.
    for (size_t next = 0, most = crossing.size() * 20 + 20; next < crossing.size() && next < most; ++next) {
      const auto [p, q] = crossing[next];
      size_t t = 0, o = 0;
      int r = -1, d = -1;
      if (!find(p, q, t, r) || !find(q, p, o, d)) {
        continue;
      }
      if (Cross(at(p), at(d), at(r)) > 1e-12 && Cross(at(d), at(q), at(r)) > 1e-12) {
        tris[t] = {p, d, r};
        tris[o] = {d, q, r};
        if (across(d, r)) {
          crossing.push_back({d, r});
        }
      } else {
        crossing.push_back({p, q});
      }
    }
    kept.insert(Key(aA, aB));
  }
};

} // namespace

std::map<std::pair<int, int>, std::vector<FloorTri>> PaintsByCell(const std::vector<Area> &aAreas, const Settings &aSettings) {
  std::map<std::pair<int, int>, std::vector<FloorTri>> out;
  for (const bool cuts : {true, false}) {
    for (const Area &area : aAreas) {
      if (area.cutOut != cuts || area.corners.size() < 3) {
        continue;
      }
      Poly poly;
      std::map<std::pair<double, double>, double> heights;
      for (const GamePoint &p : area.corners) {
        poly.push_back({p.x, p.y});
        heights[{p.x, p.y}] = p.z;
      }
      if (SignedArea(poly) < 0) {
        std::reverse(poly.begin(), poly.end());
      }
      if (SignedArea(poly) < kMinArea || !IsSimple(poly)) {
        continue;
      }
      const Plane plane = FitPlane(area.corners);
      Poly moved;
      if (cuts && area.shrinkEdges && Offset(poly, -aSettings.agentRadius, moved)) {
        poly = moved;
      }
      std::vector<std::array<P2, 3>> tris;
      if (!EarClip(poly, tris)) {
        continue;
      }
      for (const auto &t : tris) {
        FloorTri tri{};
        double minX = t[0].x, maxX = minX, minY = t[0].y, maxY = minY;
        for (size_t j = 0; j < 3; ++j) {
          const auto own = heights.find({t[j].x, t[j].y});
          tri.x[j] = t[j].x, tri.y[j] = t[j].y, tri.z[j] = own != heights.end() ? own->second : plane.Z(t[j]);
          minX = std::min(minX, t[j].x), maxX = std::max(maxX, t[j].x), minY = std::min(minY, t[j].y), maxY = std::max(maxY, t[j].y);
        }
        tri.areaId = cuts ? kNoPaint : area.areaId;
        for (int y = static_cast<int>(std::floor(minY / kCellSize)); y <= static_cast<int>(std::floor(maxY / kCellSize)); ++y) {
          for (int x = static_cast<int>(std::floor(minX / kCellSize)); x <= static_cast<int>(std::floor(maxX / kCellSize)); ++x) {
            out[{x, y}].push_back(tri);
          }
        }
      }
    }
  }
  return out;
}

std::string PaintTile(navtile::Tile &aTile, const std::vector<FloorTri> &aPaint, const Settings &aSettings, double &aPainted) {
  struct Paint {
    P2 p[3];
    Plane plane;
    uint8_t areaId;
    double minX, maxX, minY, maxY;
  };
  std::vector<Paint> paints;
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
        t.v[j] = cell.Vertex(x, y, z, InAir(aAreaAndType));
      }
      t.areaId = aAreaAndType;
      if (t.v[0] != t.v[1] && t.v[1] != t.v[2] && t.v[2] != t.v[0]) {
        cell.tris.push_back(t);
      }
    };

    const double minX = std::min({tri.p[0].x, tri.p[1].x, tri.p[2].x}), maxX = std::max({tri.p[0].x, tri.p[1].x, tri.p[2].x});
    const double minY = std::min({tri.p[0].y, tri.p[1].y, tri.p[2].y}), maxY = std::max({tri.p[0].y, tri.p[1].y, tri.p[2].y});
    std::vector<const Paint *> here;
    bool changes = false;
    for (const Paint &paint : paints) {
      if (paint.maxX < minX || paint.minX > maxX || paint.maxY < minY || paint.minY > maxY || InAir(paint.areaId) != InAir(p.areaAndType)) {
        continue;
      }
      Poly overlap = {tri.p[0], tri.p[1], tri.p[2]};
      for (int k = 0; k < 3 && overlap.size() >= 3; ++k) {
        overlap = ClipHalf(overlap, paint.p[k], paint.p[(k + 1) % 3], true);
      }
      if (overlap.size() >= 3 && std::fabs(plane.Z(Centroid(overlap)) - paint.plane.Z(Centroid(overlap))) < kSameFloorHeight) {
        here.push_back(&paint);
        changes = changes || (paint.areaId != kNoPaint && paint.areaId != p.Area());
      }
    }
    if (!changes) {
      put(tri, p.areaAndType);
      continue;
    }

    // The sides of the outlines that cross it: those two triangles of the paint do not share.
    Cutter cutter;
    cutter.points = {tri.p[0], tri.p[1], tri.p[2]};
    cutter.tris = {{0, 1, 2}};
    using Corner = std::pair<double, double>;
    std::map<std::pair<Corner, Corner>, uint8_t> sides;
    for (const Paint *paint : here) {
      for (int k = 0; k < 3; ++k) {
        const P2 &a = paint->p[k], &b = paint->p[(k + 1) % 3];
        sides[{{a.x, a.y}, {b.x, b.y}}] = paint->areaId;
      }
    }
    for (const auto &[side, areaId] : sides) {
      const auto twin = sides.find({side.second, side.first});
      if (twin != sides.end() && twin->second == areaId) {
        continue;
      }
      P2 a{side.first.first, side.first.second}, b{side.second.first, side.second.second};
      bool outside = false;
      for (int k = 0; k < 3 && !outside; ++k) {
        const double da = Cross(tri.p[k], tri.p[(k + 1) % 3], a), db = Cross(tri.p[k], tri.p[(k + 1) % 3], b);
        if (da < 0 && db < 0) {
          outside = true;
        } else if (da < 0 || db < 0) {
          const double t = da / (da - db);
          (da < 0 ? a : b) = {a.x + (b.x - a.x) * t, a.y + (b.y - a.y) * t};
        }
      }
      if (!outside && std::hypot(b.x - a.x, b.y - a.y) > Cutter::kSame) {
        const int from = cutter.Insert(a), to = cutter.Insert(b);
        cutter.Line(from, to);
      }
    }
    for (const auto &piece : cutter.tris) {
      const Tri part{{cutter.points[static_cast<size_t>(piece[0])], cutter.points[static_cast<size_t>(piece[1])], cutter.points[static_cast<size_t>(piece[2])]}, 0};
      const double size = Cross(part.p[0], part.p[1], part.p[2]) / 2;
      if (size <= kMinArea) {
        continue;
      }
      const P2 middle = Centroid({part.p[0], part.p[1], part.p[2]});
      uint8_t area = p.Area();
      for (const Paint *paint : here) {
        if (PointInTri(middle, paint->p[0], paint->p[1], paint->p[2]) && std::fabs(plane.Z(middle) - paint->plane.Z(middle)) < kSameFloorHeight) {
          area = paint->areaId == kNoPaint ? area : paint->areaId;
          break;
        }
      }
      if (area != p.Area()) {
        aPainted += size;
      }
      put(part, static_cast<uint8_t>((p.areaAndType & 0xC0) | (area & 0x3F)));
    }
  }
  if (aPainted < kMinArea) {
    return "no floor there to change";
  }
  return FinishEdited(aTile, cell, aSettings);
}

} // namespace navbuild
